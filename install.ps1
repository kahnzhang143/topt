#Requires -Version 5.1
<#
.SYNOPSIS
    Installs topt into a local folder and creates a topt launcher.

.DESCRIPTION
    Copies the runtime files to InstallDir, then writes topt.cmd and
    topt.ps1. Runtime data (config, sessions, memory) stays in
    %USERPROFILE%\.topt and is never touched by this script.

.EXAMPLE
    .\install.ps1

.EXAMPLE
    .\install.ps1 -AddToPath

.EXAMPLE
    .\install.ps1 -Uninstall
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'topt'),
    [switch]$AddToPath,
    [switch]$Uninstall,
    # Overrides the safety checks around recursive removal. Only use it when the
    # directory really is a topt install you want gone.
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$installMarkerName = '.topt-install.json'

function Get-NormalizedDirectory {
    param([string]$Path)
    if (-not $Path) { return '' }
    try { return [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/') } catch { return '' }
}

function Test-SafeInstallDir {
    # A recursive delete or a copy over the source is destructive, so the target has to
    # be an ordinary directory that is neither a drive root, a well known user directory
    # nor the repository that is being installed from (or one of its parents).
    param([string]$Directory, [string]$SourceRoot)

    $dir = Get-NormalizedDirectory -Path $Directory
    $source = Get-NormalizedDirectory -Path $SourceRoot
    if (-not $dir) { return @{ Safe = $false; Reason = 'the install directory is empty' } }

    $root = [System.IO.Path]::GetPathRoot($dir).TrimEnd('\', '/')
    if ($dir -eq $root -or -not [System.IO.Path]::GetFileName($dir)) {
        return @{ Safe = $false; Reason = 'a drive root cannot be an install directory' }
    }

    $protected = @()
    foreach ($candidate in @($env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA, $env:WINDIR, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        $normalized = Get-NormalizedDirectory -Path $candidate
        if ($normalized) { $protected += $normalized }
    }
    if ($protected -contains $dir) {
        return @{ Safe = $false; Reason = ('the install directory is a well known user or system directory: ' + $dir) }
    }

    if ($source) {
        if ($dir -eq $source) {
            return @{ Safe = $false; Reason = 'the install directory is the repository itself; installing there would delete the sources' }
        }
        # A parent of the repository is just as destructive: removing it takes the repo.
        if (($source + '\').StartsWith(($dir + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
            return @{ Safe = $false; Reason = ('the install directory contains the repository: ' + $dir) }
        }
    }
    return @{ Safe = $true; Reason = '' }
}

function Test-InstallMarker {
    # Only a directory we installed (or one the user explicitly forces) may be removed.
    param([string]$Directory)

    if (-not (Test-Path -LiteralPath $Directory)) { return $false }
    $marker = Join-Path $Directory $installMarkerName
    if (-not (Test-Path -LiteralPath $marker)) { return $false }
    try {
        $data = Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json
        return ([string]$data.product -eq 'topt')
    }
    catch {
        return $false
    }
}

function Remove-InstallDirectory {
    param([string]$Directory, [string]$Reason = '')

    if (-not (Test-Path -LiteralPath $Directory)) { return }
    if ($Reason) { Write-InstallNote $Reason }
    if ($PSCmdlet.ShouldProcess($Directory, 'Remove the topt install directory')) {
        Remove-Item -LiteralPath $Directory -Recurse -Force
        Write-InstallOk ('Removed ' + $Directory)
    }
}

function Write-InstallStep {
    param([string]$Text)
    Write-Host ('== ' + $Text) -ForegroundColor Cyan
}

function Write-InstallOk {
    param([string]$Text)
    Write-Host ('+  ' + $Text) -ForegroundColor Green
}

function Write-InstallNote {
    param([string]$Text)
    Write-Host ('!  ' + $Text) -ForegroundColor Yellow
}

function Get-UserPathEntries {
    $value = [Environment]::GetEnvironmentVariable('Path', 'User')
    if ([string]::IsNullOrEmpty($value)) { return @() }
    return @($value -split ';' | Where-Object { $_ })
}

function Add-UserPath {
    param([string]$Directory)

    $entries = @(Get-UserPathEntries)
    if ($entries -contains $Directory) {
        Write-InstallOk ('PATH already contains ' + $Directory)
        return
    }
    $updated = (@($entries) + $Directory) -join ';'
    [Environment]::SetEnvironmentVariable('Path', $updated, 'User')
    Write-InstallOk ('Added to user PATH: ' + $Directory)
    Write-InstallNote 'Restart your terminal (or log off) to use the topt command.'
}

function Remove-UserPath {
    param([string]$Directory)

    $entries = @(Get-UserPathEntries | Where-Object { $_ -ne $Directory })
    $updated = $entries -join ';'
    [Environment]::SetEnvironmentVariable('Path', $updated, 'User')
    Write-InstallOk ('Removed from user PATH: ' + $Directory)
}

$sourceRoot = $PSScriptRoot
$entryName = 'True_Opencode_Powershell_Terminal.ps1'
$entryPath = Join-Path $sourceRoot $entryName
if (-not (Test-Path -LiteralPath $entryPath)) {
    throw "Cannot find $entryName next to install.ps1. Run install.ps1 from the repository root."
}

if ($Uninstall) {
    Write-InstallStep ('Uninstalling topt from ' + $InstallDir)
    $safety = Test-SafeInstallDir -Directory $InstallDir -SourceRoot $PSScriptRoot
    if (-not $safety.Safe) {
        if (-not $Force) {
            throw ('Refusing to uninstall: ' + $safety.Reason + '. Pass -Force if you are sure.')
        }
        Write-InstallNote ('Overriding the safety check with -Force: ' + $safety.Reason)
    }
    if (Test-Path -LiteralPath $InstallDir) {
        if (-not (Test-InstallMarker -Directory $InstallDir) -and -not $Force) {
            throw ('Refusing to remove ' + $InstallDir + ': it has no topt install marker (' + $installMarkerName + '). Pass -Force to remove it anyway.')
        }
        Remove-InstallDirectory -Directory $InstallDir
    }
    else {
        Write-InstallNote ('Nothing to remove at ' + $InstallDir)
    }
    if ($AddToPath) { Remove-UserPath -Directory $InstallDir }
    Write-InstallNote 'Your data in %USERPROFILE%\.topt was not touched.'
    return
}

Write-InstallStep ('Installing topt to ' + $InstallDir)

$safety = Test-SafeInstallDir -Directory $InstallDir -SourceRoot $PSScriptRoot
if (-not $safety.Safe) {
    throw ('Refusing to install: ' + $safety.Reason + '.')
}

# Remove a previous install that lived under a different name.
$legacyInstallDir = Join-Path $env:LOCALAPPDATA 'OpenCode-PS'
$legacyNormalized = Get-NormalizedDirectory -Path $legacyInstallDir
if ($legacyNormalized -ne (Get-NormalizedDirectory -Path $InstallDir) -and (Test-Path -LiteralPath $legacyInstallDir)) {
    $legacySafety = Test-SafeInstallDir -Directory $legacyInstallDir -SourceRoot $PSScriptRoot
    if ($legacySafety.Safe) {
        Remove-UserPath -Directory $legacyInstallDir
        Remove-InstallDirectory -Directory $legacyInstallDir
    }
    else {
        Write-InstallNote ('Kept legacy directory: ' + $legacySafety.Reason)
    }
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

$items = @($entryName, 'README.md', 'opencode.example.json', 'src')

# Stage first, verify, then publish: the live install is only touched once the copy is
# complete, so a failed copy cannot leave a half updated (unusable) directory behind.
$stagingDir = Join-Path ([System.IO.Path]::GetDirectoryName((Get-NormalizedDirectory -Path $InstallDir))) ([System.IO.Path]::GetFileName((Get-NormalizedDirectory -Path $InstallDir)) + '-staging-' + (Get-Random))
Write-InstallStep ('Staging into ' + $stagingDir)
try {
    New-Item -ItemType Directory -Force -Path $stagingDir | Out-Null
    foreach ($item in $items) {
        $sourceItem = Join-Path $sourceRoot $item
        if (-not (Test-Path -LiteralPath $sourceItem)) { continue }
        Copy-Item -LiteralPath $sourceItem -Destination (Join-Path $stagingDir $item) -Recurse -Force
    }

    $stagedEntry = Join-Path $stagingDir $entryName
    if (-not (Test-Path -LiteralPath $stagedEntry)) {
        throw ('The staged copy is missing ' + $entryName + '.')
    }
    $parseErrors = $null
    $parseTokens = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($stagedEntry, [ref]$parseTokens, [ref]$parseErrors)
    if ($parseErrors -and @($parseErrors).Count -gt 0) {
        throw ('The staged entry script has ' + @($parseErrors).Count + ' syntax error(s); nothing was installed.')
    }
    Write-InstallOk 'Staged copy verified'

    foreach ($item in $items) {
        $stagedItem = Join-Path $stagingDir $item
        if (-not (Test-Path -LiteralPath $stagedItem)) { continue }
        $targetItem = Join-Path $InstallDir $item
        if (Test-Path -LiteralPath $targetItem) {
            Remove-Item -LiteralPath $targetItem -Recurse -Force
        }
        Copy-Item -LiteralPath $stagedItem -Destination $targetItem -Recurse -Force
        Write-InstallOk ('Copied ' + $item)
    }

    $markerPath = Join-Path $InstallDir $installMarkerName
    $marker = @{
        product     = 'topt'
        version     = 1
        sourceRoot  = (Get-NormalizedDirectory -Path $sourceRoot)
        installedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    } | ConvertTo-Json -Depth 5
    Set-Content -LiteralPath $markerPath -Value $marker -Encoding UTF8 -Force
    Write-InstallOk ('Wrote ' + $markerPath)
}
finally {
    if (Test-Path -LiteralPath $stagingDir) {
        Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Remove launchers written by older installs.
foreach ($legacy in @('opencode-ps.cmd', 'opencode-ps.ps1')) {
    $legacyPath = Join-Path $InstallDir $legacy
    if (Test-Path -LiteralPath $legacyPath) {
        Remove-Item -LiteralPath $legacyPath -Force
        Write-InstallOk ('Removed legacy launcher ' + $legacy)
    }
}

$launcherCmd = @'
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0True_Opencode_Powershell_Terminal.ps1" %*
'@
$cmdPath = Join-Path $InstallDir 'topt.cmd'
Set-Content -LiteralPath $cmdPath -Value $launcherCmd -Encoding ASCII -Force
Write-InstallOk ('Wrote ' + $cmdPath)

$launcherPs1 = @'
#requires -Version 5.1
& (Join-Path $PSScriptRoot 'True_Opencode_Powershell_Terminal.ps1') @args
'@
$ps1Path = Join-Path $InstallDir 'topt.ps1'
Set-Content -LiteralPath $ps1Path -Value $launcherPs1 -Encoding UTF8 -Force
Write-InstallOk ('Wrote ' + $ps1Path)

if ($AddToPath) { [void](Add-UserPath -Directory $InstallDir) }

Write-Host ''
Write-InstallOk ('topt installed at ' + $InstallDir)
Write-Host '   Run it with:' -ForegroundColor Gray
Write-Host ('     ' + (Join-Path $InstallDir 'topt.cmd')) -ForegroundColor Gray
if ($AddToPath) {
    Write-Host '   or after restarting the terminal:' -ForegroundColor Gray
    Write-Host '     topt' -ForegroundColor Gray
}
else {
    Write-Host '   Add it to PATH with: .\install.ps1 -AddToPath' -ForegroundColor Gray
}
Write-Host ''
Write-Host '   Uninstall with: .\install.ps1 -Uninstall' -ForegroundColor Gray
