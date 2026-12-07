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
    # A .NET call is not covered by the caller's ShouldProcess, so the gate is explicit:
    # without it -WhatIf (or a declined -Confirm) would still edit the user PATH.
    if (-not $PSCmdlet.ShouldProcess($Directory, 'Add to the user PATH')) { return }
    $updated = (@($entries) + $Directory) -join ';'
    [Environment]::SetEnvironmentVariable('Path', $updated, 'User')
    Write-InstallOk ('Added to user PATH: ' + $Directory)
    Write-InstallNote 'Restart your terminal (or log off) to use the topt command.'
}

function Remove-UserPath {
    param([string]$Directory)

    $entries = @(Get-UserPathEntries)
    if ($entries -notcontains $Directory) { return }
    if (-not $PSCmdlet.ShouldProcess($Directory, 'Remove from the user PATH')) { return }
    $updated = @($entries | Where-Object { $_ -ne $Directory }) -join ';'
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

# One gate for the whole install: with -WhatIf (or a declined -Confirm) nothing on disk
# or in the user PATH changes, and the plan is only reported.
if (-not $PSCmdlet.ShouldProcess($InstallDir, 'Install topt')) {
    Write-InstallNote 'Nothing was changed (preview or declined).'
    return
}

$installFull = Get-NormalizedDirectory -Path $InstallDir
$installParent = [System.IO.Path]::GetDirectoryName($installFull)
if (-not $installParent) { $installParent = $installFull }
$installName = [System.IO.Path]::GetFileName($installFull)
$stagingDir = Join-Path $installParent ($installName + '-staging-' + (Get-Random))
$backupDir = Join-Path $installParent ($installName + '-backup-' + (Get-Random))
$items = @($entryName, 'README.md', 'opencode.example.json', 'src')

# Stage a complete install (scripts, launchers, marker), verify it, and only then swap it
# in. The live directory is renamed aside rather than emptied, so a failure while
# publishing restores exactly what was there before.
Write-InstallStep ('Staging into ' + $stagingDir)
try {
    New-Item -ItemType Directory -Force -Path $stagingDir | Out-Null
    foreach ($item in $items) {
        $sourceItem = Join-Path $sourceRoot $item
        if (-not (Test-Path -LiteralPath $sourceItem)) { continue }
        Copy-Item -LiteralPath $sourceItem -Destination (Join-Path $stagingDir $item) -Recurse -Force
    }

    $launcherCmd = @'
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0True_Opencode_Powershell_Terminal.ps1" %*
'@
    Set-Content -LiteralPath (Join-Path $stagingDir 'topt.cmd') -Value $launcherCmd -Encoding ASCII -Force

    $launcherPs1 = @'
#requires -Version 5.1
& (Join-Path $PSScriptRoot 'True_Opencode_Powershell_Terminal.ps1') @args
'@
    Set-Content -LiteralPath (Join-Path $stagingDir 'topt.ps1') -Value $launcherPs1 -Encoding UTF8 -Force

    $marker = @{
        product     = 'topt'
        version     = 1
        sourceRoot  = (Get-NormalizedDirectory -Path $sourceRoot)
        installedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    } | ConvertTo-Json -Depth 5
    Set-Content -LiteralPath (Join-Path $stagingDir $installMarkerName) -Value $marker -Encoding UTF8 -Force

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
    if (-not (Test-Path -LiteralPath (Join-Path $stagingDir 'src'))) {
        throw 'The staged copy is missing src.'
    }
    if (-not (Test-InstallMarker -Directory $stagingDir)) {
        throw 'The staged copy is missing its install marker.'
    }
    Write-InstallOk 'Staged copy verified'

    $hadLive = Test-Path -LiteralPath $installFull
    if ($hadLive) {
        try {
            # A rename, not a copy: Directory.Move is atomic on one volume and fails
            # outright when a file inside is in use, where Move-Item silently fell back to
            # copy-and-delete and scattered the previous install across both paths.
            [System.IO.Directory]::Move($installFull, $backupDir)
        }
        catch {
            throw ('Could not move the previous install aside (a file in ' + $installFull + ' is in use, so it may be running): ' + $_.Exception.Message)
        }
        Write-InstallOk ('Moved the previous install aside: ' + $backupDir)
    }

    try {
        [System.IO.Directory]::Move($stagingDir, $installFull)
    }
    catch {
        $publishError = $_
        if ($hadLive -and (Test-Path -LiteralPath $backupDir) -and -not (Test-Path -LiteralPath $installFull)) {
            try {
                [System.IO.Directory]::Move($backupDir, $installFull)
                Write-InstallNote 'The publish failed; the previous install was restored.'
            }
            catch {
                Write-InstallNote ('The publish failed AND the previous install could not be restored automatically. It is still at ' + $backupDir)
            }
        }
        throw $publishError
    }

    Write-InstallOk ('Published ' + $installFull)
    if ($hadLive -and (Test-Path -LiteralPath $backupDir)) {
        try { Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction Stop }
        catch { Write-InstallNote ('Could not remove the old install at ' + $backupDir + ' (a file may be in use): ' + $_.Exception.Message) }
    }

    # Only now, with a verified new install in place, look at leftovers.
    foreach ($legacy in @('opencode-ps.cmd', 'opencode-ps.ps1')) {
        $legacyPath = Join-Path $installFull $legacy
        if (Test-Path -LiteralPath $legacyPath) {
            Remove-Item -LiteralPath $legacyPath -Force
            Write-InstallOk ('Removed legacy launcher ' + $legacy)
        }
    }

    $legacyInstallDir = Join-Path $env:LOCALAPPDATA 'OpenCode-PS'
    $legacyNormalized = Get-NormalizedDirectory -Path $legacyInstallDir
    if ($legacyNormalized -and $legacyNormalized -ne $installFull -and (Test-Path -LiteralPath $legacyInstallDir)) {
        $legacySafety = Test-SafeInstallDir -Directory $legacyInstallDir -SourceRoot $PSScriptRoot
        if (-not $legacySafety.Safe) {
            Write-InstallNote ('Kept legacy directory: ' + $legacySafety.Reason)
        }
        elseif (-not (Test-InstallMarker -Directory $legacyInstallDir)) {
            Write-InstallNote ('Kept ' + $legacyInstallDir + ': it has no topt install marker (remove it yourself if it is a leftover from an older version).')
        }
        elseif ($PSCmdlet.ShouldProcess($legacyInstallDir, 'Remove the legacy install directory')) {
            Remove-UserPath -Directory $legacyInstallDir
            Remove-Item -LiteralPath $legacyInstallDir -Recurse -Force
            Write-InstallOk ('Removed legacy install ' + $legacyInstallDir)
        }
    }
}
finally {
    if (Test-Path -LiteralPath $stagingDir) {
        Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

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
