#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess=$true)]
param([Parameter(Mandatory=$true)][string]$Package,[Parameter(Mandatory=$true)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$Sha256,[string]$InstallDir=(Join-Path $env:LOCALAPPDATA 'topt'),[string]$Preset='', [string]$RequiredSigner='',[switch]$AddToPath)
$ErrorActionPreference='Stop'
if(-not $PSCmdlet.ShouldProcess($InstallDir,'Download/verify and install the explicit package, preserving the previous release')){return}
Add-Type -AssemblyName System.IO.Compression.FileSystem
# Bounded inputs: a stalled transfer, an oversized archive or a flood of tiny entries has
# to fail before anything is unpacked or installed. The limits are checked against real
# bytes and entry counts, not a Content-Length header the server controls.
$maxDownloadSeconds=120
$maxCompressedBytes=250MB
$maxEntries=5000
$maxExpandedBytes=100MB
$maxManifestBytes=8MB
$temp=Join-Path ([IO.Path]::GetTempPath()) ('topt-package-'+[guid]::NewGuid().ToString('N'));[void](New-Item -ItemType Directory -Path $temp)
try{
    $zipPath=Join-Path $temp 'package.zip'
    if($Package -match '^https://'){Invoke-WebRequest -Uri $Package -UseBasicParsing -OutFile $zipPath -TimeoutSec $maxDownloadSeconds -ErrorAction Stop}
    elseif($Package -match '^\w+://'){throw 'Remote install requires HTTPS; TLS validation is never disabled.'}
    else{Copy-Item -LiteralPath $Package -Destination $zipPath -ErrorAction Stop}
    if((Get-Item -LiteralPath $zipPath).Length -gt $maxCompressedBytes){throw ('Package exceeds the '+(($maxCompressedBytes/1MB))+' MiB compressed limit.')}
    if((Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash -ne $Sha256){throw 'Package hash mismatch.'}
    $extract=Join-Path $temp 'unpacked';[void](New-Item -ItemType Directory -Path $extract)
    $zip=[IO.Compression.ZipFile]::OpenRead($zipPath);$names=@{};$bytes=0L;$count=0
    try{
        foreach($entry in $zip.Entries){
            $count++;if($count -gt $maxEntries){throw ('Package has more than '+$maxEntries+' entries.')}
            $name=$entry.FullName.Replace('/',[IO.Path]::DirectorySeparatorChar)
            if($name -match '(^[\\/]|:|(^|[\\/])\.\.([\\/]|$))'){throw 'Unsafe archive path.'}
            if($names.ContainsKey($name)){throw 'Duplicate archive entry.'};$names[$name]=$true
            if((($entry.ExternalAttributes -shr 16)-band 61440)-eq 40960){throw 'Linked archive entries are not allowed.'}
            $bytes+=$entry.Length;if($bytes -gt $maxExpandedBytes){throw ('Package exceeds '+($maxExpandedBytes/1MB)+' MiB expanded limit.')}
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
    foreach($file in @(Get-ChildItem -LiteralPath $extract -Recurse -File)){if($file.Name-ne'release-manifest.json' -and -not $approved.ContainsKey($file.FullName)){throw 'Archive contains files not covered by the manifest.'}}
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
