#Requires -Version 5.1
[CmdletBinding()]
param([string]$Source=(Split-Path -Parent $PSScriptRoot),[Parameter(Mandatory=$true)][string]$Output,[string]$Version='dev',[string]$SigningThumbprint='')
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root=(Resolve-Path -LiteralPath $Source).Path
$stage=Join-Path ([IO.Path]::GetTempPath()) ('topt-release-'+[guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $stage)
try{
    foreach($name in @('True_Opencode_Powershell_Terminal.ps1','install.ps1','install-core.ps1','README.md','opencode.example.json')){Copy-Item -LiteralPath (Join-Path $root $name) -Destination $stage -ErrorAction Stop}
    $sourceQueue = New-Object Collections.Generic.Queue[string]
    $sourceQueue.Enqueue((Join-Path $root 'src')); $sourceCount=0; $sourceBytes=0L
    while($sourceQueue.Count -gt 0){
        $dir=$sourceQueue.Dequeue();if(((Get-Item -LiteralPath $dir -Force).Attributes-band[IO.FileAttributes]::ReparsePoint)-ne 0){throw 'Source contains a linked directory.'}
        foreach($item in @(Get-ChildItem -LiteralPath $dir -Force)){
            $sourceCount++;if($sourceCount -gt 5000){throw 'Release source is too large.'}
            if(($item.Attributes-band[IO.FileAttributes]::ReparsePoint)-ne 0){throw 'Release source contains a linked item.'}
            if($item.PSIsContainer){$sourceQueue.Enqueue($item.FullName)}else{$sourceBytes+=$item.Length;if($sourceBytes -gt 100MB -or $item.Name-eq'.env' -or $item.Extension -in @('.key','.pem','.pfx','.p12')){throw 'Release includes oversized or credential-like data.'}}
        }
    }
    Copy-Item -LiteralPath (Join-Path $root 'src') -Destination (Join-Path $stage 'src') -Recurse -ErrorAction Stop
    # Stamp the release with the commit it was cut from, so an installed copy can show it.
    $stampValue=''
    try{$gitExe=Get-Command git -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1;if($gitExe){$gitOut=@(& $gitExe.Source -C $root rev-parse --short HEAD 2>$null);if($LASTEXITCODE -eq 0 -and $gitOut.Count -gt 0){$stampValue=([string]$gitOut[0]).Trim()}}}catch{$stampValue=''}
    $stampFile=Join-Path (Join-Path $stage 'src\Core') 'build-version.txt'
    if($stampValue){Set-Content -LiteralPath $stampFile -Value $stampValue -Encoding ASCII -Force}
    elseif(Test-Path -LiteralPath (Join-Path $root 'src\Core\build-version.txt')){Copy-Item -LiteralPath (Join-Path $root 'src\Core\build-version.txt') -Destination $stampFile -Force}
    if($SigningThumbprint){
        $cert=Get-Item -LiteralPath ('Cert:\CurrentUser\My\'+$SigningThumbprint) -ErrorAction Stop
        foreach($file in @(Get-ChildItem -LiteralPath $stage -Recurse -File|Where-Object{$_.Extension -in @('.ps1','.psm1')})){Set-AuthenticodeSignature -FilePath $file.FullName -Certificate $cert -ErrorAction Stop|Out-Null}
    }
    $files=@()
    foreach($file in @(Get-ChildItem -LiteralPath $stage -Recurse -File)){
        if(($file.Attributes -band [IO.FileAttributes]::ReparsePoint)-ne 0){throw 'Release cannot contain linked files.'}
        $name=$file.FullName.Substring($stage.Length+1).Replace('\','/')
        $files+=@{path=$name;sha256=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}
    }
    @{version=$Version;createdAt=[DateTime]::UtcNow.ToString('o');files=$files}|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $stage 'release-manifest.json') -Encoding UTF8
    $outputFull=[IO.Path]::GetFullPath($Output)
    if(Test-Path -LiteralPath $outputFull){throw 'Output already exists; use a new versioned name.'}
    $parent=Split-Path -Parent $outputFull;if(-not(Test-Path -LiteralPath $parent)){[void](New-Item -ItemType Directory -Path $parent -Force)}
    [IO.Compression.ZipFile]::CreateFromDirectory($stage,$outputFull)
    $hash=(Get-FileHash -LiteralPath $outputFull -Algorithm SHA256).Hash.ToLowerInvariant()
    ($hash+'  '+[IO.Path]::GetFileName($outputFull))|Set-Content -LiteralPath ($outputFull+'.sha256') -Encoding ASCII
    Write-Output @{path=$outputFull;sha256=$hash;version=$Version;note='Publish hash through a trusted channel; hash alone does not authenticate the publisher.'}
}finally{Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
