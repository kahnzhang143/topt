#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess=$true)]
param([Parameter(Mandatory=$true)][string]$Package,[Parameter(Mandatory=$true)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$Sha256,[string]$InstallDir=(Join-Path $env:LOCALAPPDATA 'topt'),[string]$Preset='', [string]$RequiredSigner='',[switch]$AddToPath,
    # Resource bounds, overridable for controlled tests. The compressed cap is enforced
    # *during* an HTTPS transfer (see Receive-OcPackageDownload), not only afterwards.
    [int]$MaxDownloadSeconds=120,[int]$MaxCompressedMiB=250,[int]$MaxExpandedMiB=100,[int]$MaxEntries=5000,[int]$MaxManifestMiB=8)
$ErrorActionPreference='Stop'
if(-not $PSCmdlet.ShouldProcess($InstallDir,'Download/verify and install the explicit package, preserving the previous release')){return}
Add-Type -AssemblyName System.IO.Compression.FileSystem
# Bounded inputs: a stalled transfer, an oversized archive or a flood of tiny entries has
# to fail before anything is unpacked or installed. The byte and entry counts are checked
# against the real stream, not a Content-Length header the server controls.
$maxDownloadSeconds=$MaxDownloadSeconds
$maxCompressedBytes=[long]$MaxCompressedMiB*1MB
$maxEntries=$MaxEntries
$maxExpandedBytes=[long]$MaxExpandedMiB*1MB
$maxManifestBytes=[long]$MaxManifestMiB*1MB

function Read-OcArchiveEntryBudget {
    # Read and validate before unpacking. Declared ZIP lengths are not themselves a byte budget.
    # The caller owns Stream and disposes it even when this check fails.
    param($Stream, [long]$ExpectedBytes, [long]$RemainingBytes, [byte[]]$Buffer = $null)
    if ($ExpectedBytes -lt 0 -or $RemainingBytes -lt 0 -or $ExpectedBytes -gt $RemainingBytes) { throw 'Archive entry exceeds the expanded byte budget.' }
    if ($null -eq $Buffer -or $Buffer.Length -lt 1) { $Buffer = New-Object byte[] 81920 }
    $actual = 0L
    while ($true) {
        $remaining = [Math]::Min($ExpectedBytes - $actual, $RemainingBytes - $actual)
        $wanted = [int][Math]::Min($Buffer.Length, $remaining + 1)
        $read = $Stream.Read($Buffer, 0, $wanted)
        if ($read -le 0) { break }
        $actual += $read
        if ($actual -gt $ExpectedBytes -or $actual -gt $RemainingBytes) { throw 'Archive entry actual bytes exceed its declared length or the expanded byte budget.' }
    }
    if ($actual -ne $ExpectedBytes) { throw 'Archive entry actual bytes do not match its declared length.' }
    return $actual
}

function Get-OcPackageReadBudgetMs {
    # What a single read may wait for: never more than what is left of the whole-download budget.
    # Timeout and ReadWriteTimeout each limit one IO only, so without this a server that dribbles
    # bytes could keep the transfer alive far past MaxDownloadSeconds (B11). 0 means the budget is
    # spent and the transfer has to stop.
    param([int]$TimeoutSec, [double]$ElapsedSeconds)

    $remaining = [int](($TimeoutSec - $ElapsedSeconds) * 1000)
    if ($remaining -le 0) { return 0 }
    return $remaining
}

# Streams the response through a fixed buffer and stops the moment more than $MaxBytes has
# arrived, so an oversized or endless source cannot first fill the disk and only then be
# rejected. TLS validation is left to the .NET default; only the protocol floor is raised.
function Receive-OcPackageDownload {
    param([string]$Url,[string]$Destination,[int]$TimeoutSec,[long]$MaxBytes)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

    # Redirects are followed by hand. AllowAutoRedirect would take the request wherever a 302
    # pointed - including down to plain HTTP - which is exactly the transport guarantee the
    # remote-install path promises, so every hop is required to stay on https and the count is
    # bounded (S08).
    #
    # A stopwatch bounds the whole transfer, not just each read: Timeout and ReadWriteTimeout
    # only limit one IO, so a server that dribbles bytes could keep the download alive far past
    # MaxDownloadSeconds (B11).
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $target = $Url
    $response = $null
    $location = $null
    $hops = 0
    $maxHops = 5
    while ($null -eq $response) {
        if ($target -notmatch '^https://') {
            throw ('The package URL resolved to a non-HTTPS address (' + $target + '); refusing the downgrade.')
        }
        # The whole-transfer budget covers the hop and the response wait too, not only the body read:
        # five slow HTTPS hops plus the final header wait could otherwise far exceed MaxDownloadSeconds
        # before the body budget ever got a chance to object (R04).
        $remainingMs = Get-OcPackageReadBudgetMs -TimeoutSec $TimeoutSec -ElapsedSeconds $watch.Elapsed.TotalSeconds
        if ($remainingMs -le 0) {
            throw ('Package download exceeded the ' + $TimeoutSec + ' second limit while following redirects; the transfer was stopped.')
        }
        $request = [Net.HttpWebRequest]::Create($target)
        $request.Method = 'GET'
        $request.AllowAutoRedirect = $false
        # Never longer than what is left of the budget, and no floor above it: a 1000 ms floor meant
        # the last hop could take up to a second past the deadline (P03). The floor is 1 ms so the
        # budget itself is what ends the transfer.
        $hopTimeoutMs = [Math]::Max(1, [Math]::Min($remainingMs, $TimeoutSec * 1000))
        $request.Timeout = $hopTimeoutMs
        $request.ReadWriteTimeout = $hopTimeoutMs
        $location = $null
        $answer = $null
        try {
            $answer = $request.GetResponse()
        }
        catch [Net.WebException] {
            # A redirect can also surface as an error; take the Location when it is one, and
            # rethrow anything else (a 4xx/5xx has no Location to follow).
            if ($_.Exception.Response) {
                try { $location = [string]$_.Exception.Response.Headers['Location'] } catch { $location = $null }
                try { $_.Exception.Response.Close() } catch { }
            }
            if (-not $location) { throw }
        }
        if ($null -ne $answer) {
            $status = 0
            try { $status = [int]$answer.StatusCode } catch { $status = 0 }
            if ($status -ge 300 -and $status -lt 400) {
                try { $location = [string]$answer.Headers['Location'] } catch { $location = $null }
                try { $answer.Close() } catch { }
            }
            else {
                $response = $answer
            }
        }
        if ($null -eq $response) {
            if (-not $location) { throw 'The package URL answered with a redirect that carried no Location.' }
            $hops++
            if ($hops -gt $maxHops) { throw ('The package URL redirected more than ' + $maxHops + ' times.') }
            $target = (New-Object System.Uri([System.Uri]$target, $location)).AbsoluteUri
        }
    }

    try{
        if($response.ContentLength -gt 0 -and $response.ContentLength -gt $MaxBytes){throw ('Package declares '+[int]($response.ContentLength/1MB)+' MiB, above the '+$MaxBytes/1MB+' MiB compressed limit.')}
        $stream=$response.GetResponseStream()
        try{
            $file=[IO.File]::Create($Destination)
            try{
                $buffer=New-Object byte[] 81920;$total=0L
                $readTimeoutMs=[Math]::Max(1,$TimeoutSec*1000)
                while($true){
                    # Each read may only wait for what is left of the whole-download budget, so a
                    # source that keeps answering slowly cannot extend the transfer (B11).
                    $remainingMs = Get-OcPackageReadBudgetMs -TimeoutSec $TimeoutSec -ElapsedSeconds $watch.Elapsed.TotalSeconds
                    if ($remainingMs -le 0) { throw ('Package download exceeded the '+$TimeoutSec+' second limit; the transfer was stopped.') }
                    if ($remainingMs -lt $readTimeoutMs) { $readTimeoutMs = $remainingMs }
                    try { $stream.ReadTimeout = $readTimeoutMs } catch { }
                    $read=$stream.Read($buffer,0,$buffer.Length)
                    if($read -le 0){break}
                    $total+=$read
                    if($total -gt $MaxBytes){throw ('Package exceeded the '+($MaxBytes/1MB)+' MiB compressed limit while downloading; the transfer was stopped.')}
                    $file.Write($buffer,0,$read)
                }
                return $total
            }finally{$file.Dispose()}
        }finally{$stream.Dispose()}
    }finally{$response.Close()}
}

$temp=Join-Path ([IO.Path]::GetTempPath()) ('topt-package-'+[guid]::NewGuid().ToString('N'));[void](New-Item -ItemType Directory -Path $temp)
try{
    $zipPath=Join-Path $temp 'package.zip'
    if($Package -match '^https://'){Receive-OcPackageDownload -Url $Package -Destination $zipPath -TimeoutSec $maxDownloadSeconds -MaxBytes $maxCompressedBytes | Out-Null}
    elseif($Package -match '^\w+://'){throw 'Remote install requires HTTPS; TLS validation is never disabled.'}
    else{Copy-Item -LiteralPath $Package -Destination $zipPath -ErrorAction Stop}
    if((Get-Item -LiteralPath $zipPath).Length -gt $maxCompressedBytes){throw ('Package exceeds the '+($maxCompressedBytes/1MB)+' MiB compressed limit.')}
    if((Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash -ne $Sha256){throw 'Package hash mismatch.'}
    $extract=Join-Path $temp 'unpacked';[void](New-Item -ItemType Directory -Path $extract)
    $zip=[IO.Compression.ZipFile]::OpenRead($zipPath);$names=@{};$bytes=0L;$actualBytes=0L;$count=0;$scanBuffer=New-Object byte[] 81920
    try{
        foreach($entry in $zip.Entries){
            $count++;if($count -gt $maxEntries){throw ('Package has more than '+$maxEntries+' entries.')}
            $name=$entry.FullName.Replace('/',[IO.Path]::DirectorySeparatorChar)
            if($name -match '(^[\\/]|:|(^|[\\/])\.\.([\\/]|$))'){throw 'Unsafe archive path.'}
            if($names.ContainsKey($name)){throw 'Duplicate archive entry.'};$names[$name]=$true
            if((($entry.ExternalAttributes -shr 16)-band 61440)-eq 40960){throw 'Linked archive entries are not allowed.'}
            $bytes+=$entry.Length;if($bytes -gt $maxExpandedBytes){throw ('Package exceeds '+($maxExpandedBytes/1MB)+' MiB expanded limit.')}
            $entryStream=$entry.Open()
            try{$actualBytes+=Read-OcArchiveEntryBudget -Stream $entryStream -ExpectedBytes $entry.Length -RemainingBytes ($maxExpandedBytes-$actualBytes) -Buffer $scanBuffer}finally{$entryStream.Dispose()}
        }
    }finally{$zip.Dispose()}
    [IO.Compression.ZipFile]::ExtractToDirectory($zipPath,$extract)
    $manifestPath=Join-Path $extract 'release-manifest.json'
    if((Get-Item -LiteralPath $manifestPath).Length -gt $maxManifestBytes){throw 'Release manifest exceeds the 8 MiB limit.'}
    $manifest=Get-Content -LiteralPath $manifestPath -Raw|ConvertFrom-Json
    $approved=@{}
    foreach($item in $manifest.files){
        if($item.path -match '(^[\\/]|:|(^|[\\/])\.\.([\\/]|$))'){throw 'Unsafe manifest path.'}
        $file=Join-Path $extract $item.path
        if((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $item.sha256){throw ('Release file mismatch: '+$item.path)}
        $approved[[IO.Path]::GetFullPath($file)]=$true
        if($RequiredSigner -and [IO.Path]::GetExtension($file)-in @('.ps1','.psm1')){
            $sig=Get-AuthenticodeSignature -FilePath $file
            if($sig.Status-ne'Valid' -or $sig.SignerCertificate.Thumbprint-ne$RequiredSigner){throw 'Release signature/trust mismatch.'}
        }
    }
    foreach($file in @(Get-ChildItem -LiteralPath $extract -Recurse -File)){if($file.FullName-ne$manifestPath -and -not $approved.ContainsKey($file.FullName)){throw 'Archive contains files not covered by the manifest.'}}
    # Validate the preset against the packaged code *now*, while nothing on this machine has
    # changed: a bad preset must not be discovered after the runtime is already published.
    $presetClean=$null
    if($Preset){
        if((Get-Item -LiteralPath $Preset).Length -gt 2MB){throw 'Preset exceeds 2 MiB.'}
        Import-Module (Join-Path $extract 'src\OpenCodePS.psm1') -Force
        $presetClean=ConvertTo-OcTeamPreset -Raw (ConvertFrom-OcJsonc -Text ([IO.File]::ReadAllText((Resolve-Path -LiteralPath $Preset).Path)))
    }
    $result=& (Join-Path $extract 'install.ps1') -InstallDir $InstallDir -KeepBackup -PassThru -AddToPath:$AddToPath
    $result=@($result|Where-Object{$_ -is [Collections.IDictionary] -and $_.Contains('installPath')}|Select-Object -Last 1)
    if($result.Count -ne 1){throw 'Installer did not return a successful receipt.'}
    # The runtime is live from here on. A failure below is a *partial success* with a usable
    # backup path, never "nothing was installed": the receipt still names the new install
    # and the previous one so the user can restore.
    $receipt=@{installPath=$result[0].installPath;backupPath=$result[0].backupPath;runtimeInstalled=$true;presetApplied=$false;error=''}
    try{
        Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $InstallDir 'release-manifest.json') -Force
        @{previous=$receipt.backupPath;current=[IO.Path]::GetFullPath($InstallDir);at=[DateTime]::UtcNow.ToString('o')}|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $InstallDir 'previous-release.json') -Encoding UTF8
        if($presetClean){
            Import-Module (Join-Path $InstallDir 'src\OpenCodePS.psm1') -Force
            Save-OcUserConfig -Patch $presetClean|Out-Null
            $receipt.presetApplied=$true
        }
    }
    catch{
        $receipt.error=('Runtime was installed to '+$receipt.installPath+' but a post-install step failed: '+$_.Exception.Message+' Restore the previous release from '+$receipt.backupPath+' if needed.')
        Write-Warning $receipt.error
    }
    Write-Output $receipt
}finally{Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue}
