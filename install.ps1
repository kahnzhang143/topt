#Requires -Version 5.1
<#
.SYNOPSIS
    Installs topt into a local folder and creates a topt launcher.

.DESCRIPTION
    Copies the runtime files to InstallDir, then writes topt.cmd and
    topt.ps1, and adds InstallDir to the user PATH so the topt command works
    in a new terminal. Runtime data (config, sessions, memory) stays in
    %USERPROFILE%\.topt and is never touched by this script.

    Running it again over its own previous install (one that carries the
    install marker) is the upgrade path: the new copy is staged, verified and
    swapped in, and the old one is kept as a backup until it proves unused.
    The published install is never edited in place.

.PARAMETER NoAddToPath
    Do not touch the user PATH. The launcher still works through its full
    path; this is what unattended automation should pass.

.EXAMPLE
    .\install.ps1

.EXAMPLE
    .\install.ps1 -NoAddToPath

.EXAMPLE
    .\install.ps1 -Uninstall
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'topt'),
    # -AddToPath is kept so existing commands and docs keep working; adding to PATH is the
    # default now, so this switch is only accepted, not required.
    [switch]$AddToPath,
    [switch]$NoAddToPath,
    [switch]$Uninstall,
    [switch]$KeepBackup,
    [switch]$PassThru,
    # Overrides the safety checks around recursive removal. Only use it when the
    # directory really is a topt install you want gone.
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

# Adding the launcher directory to PATH is what makes the `topt` command exist in a new
# terminal, and a right-click "Run with PowerShell" passes no arguments at all, so making it
# opt-in left every one of those users configuring PATH by hand. It is the default now;
# -NoAddToPath opts out (-WhatIf still changes nothing: Add-UserPath gates itself).
$addToPath = -not $NoAddToPath

# The ownership and publish rules live in install-core.ps1 so the test suite can exercise
# them directly; it has to sit next to this script.
$installCorePath = Join-Path $PSScriptRoot 'install-core.ps1'
if (-not (Test-Path -LiteralPath $installCorePath)) {
    throw ('install-core.ps1 is missing next to install.ps1 (' + $installCorePath + '). Run install.ps1 from the repository root.')
}
. $installCorePath

$installMarkerName = $script:InstallMarkerName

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

    # PATH is a ';'-separated value, so a directory containing one would be split into two
    # entries: the launcher would not be found, and a directory the user never chose would end
    # up on the search path. Quotes cannot represent it either, so this is refused outright.
    if ($Directory -match '[;"\r\n]') {
        Write-InstallNote ('Not adding "' + $Directory + '" to the user PATH: the path contains a character (; " or a newline) that PATH cannot represent. The launcher still works through its full path.')
        return
    }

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
    if ($addToPath) { Remove-UserPath -Directory $InstallDir }
    Write-InstallNote 'Your data in %USERPROFILE%\.topt was not touched.'
    return
}

Write-InstallStep ('Installing topt to ' + $InstallDir)

$safety = Test-SafeInstallDir -Directory $InstallDir -SourceRoot $PSScriptRoot
if (-not $safety.Safe) {
    throw ('Refusing to install: ' + $safety.Reason + '.')
}

# What is already there decides whether this install may touch it at all:
#   missing / empty  - a fresh install, nothing to lose
#   marked           - one of our installs, an upgrade
#   unmarked         - somebody else's files: never replaced unless -Force, and then the
#                      original directory is moved aside and *kept*
$targetState = Get-InstallDirectoryState -Directory $InstallDir
if ($targetState -eq 'unmarked' -and -not $Force) {
    throw ('Refusing to install into ' + $InstallDir + ': it exists, is not empty and has no topt install marker (' + $installMarkerName + '). Point -InstallDir at a new or empty directory, or pass -Force to replace it (its content is kept in a backup directory).')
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

    # Stamp the version the installed copy will show: the short commit of the source
    # checkout. Read-only file access; a missing git (a release tree) keeps the stamp the
    # package already carries.
    $stampValue = ''
    try {
        $gitExe = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($gitExe) {
            $gitOut = @(& $gitExe.Source -C $sourceRoot rev-parse --short HEAD 2>$null)
            if ($LASTEXITCODE -eq 0 -and $gitOut.Count -gt 0) { $stampValue = ([string]$gitOut[0]).Trim() }
        }
    }
    catch { $stampValue = '' }
    if (-not $stampValue) {
        $sourceStamp = Join-Path $sourceRoot 'src\Core\build-version.txt'
        if (Test-Path -LiteralPath $sourceStamp) {
            try { $stampValue = [string]((Get-Content -LiteralPath $sourceStamp -Raw -ErrorAction Stop)).Trim() } catch { $stampValue = '' }
        }
    }
    if ($stampValue) {
        $stagedCore = Join-Path $stagingDir 'src\Core'
        if (-not (Test-Path -LiteralPath $stagedCore)) { New-Item -ItemType Directory -Force -Path $stagedCore | Out-Null }
        Set-Content -LiteralPath (Join-Path $stagedCore 'build-version.txt') -Value $stampValue -Encoding ASCII -Force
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

    # The manifest is what a later upgrade uses to prove that a backup is nothing but the
    # previous install. It has to be *complete*: a list that silently skipped what it could
    # not read would let the next upgrade delete a directory it cannot account for.
    $scan = Get-OcInstallManifest -Directory $stagingDir
    if (-not $scan.complete) {
        $sample = @($scan.problems | Select-Object -First 3) -join '; '
        throw ('The staged copy could not be listed completely, so an upgrade could not prove it is safe to remove later. Nothing was installed. ' + $sample)
    }

    $marker = @{
        product     = 'topt'
        version     = 3
        sourceRoot  = (Get-NormalizedDirectory -Path $sourceRoot)
        installedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        # The manifest lets a later upgrade prove that a backup is nothing but this
        # install before deleting it (a top level name check could not see extra files
        # inside src, and a hash list that skips unreadable entries proves nothing).
        manifestComplete = $true
        manifest    = $scan.files
    } | ConvertTo-Json -Depth 8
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

    $publish = Publish-OcInstallDirectory -Staging $stagingDir -Target $installFull -Backup $backupDir
    if (-not $publish.ok) {
        if ($publish.restored) { Write-InstallNote 'The publish failed; the previous install was restored.' }
        throw $publish.error
    }
    Write-InstallOk ('Published ' + $installFull)

    if ($targetState -eq 'unmarked') {
        # -Force replaced a directory that was not ours: its content is never deleted.
        Write-InstallNote ('The directory was not a topt install, so its previous content was kept at ' + $publish.backupPath)
    }
    elseif ($publish.backupPath -and (Test-Path -LiteralPath $publish.backupPath)) {
        $keepReason = Get-InstallBackupKeepReason -Directory $publish.backupPath
        if ($KeepBackup -or $keepReason) {
            Write-InstallNote ('Kept the previous install at ' + $publish.backupPath + ': ' + $keepReason)
        }
        else {
            try { Remove-Item -LiteralPath $publish.backupPath -Recurse -Force -ErrorAction Stop }
            catch { Write-InstallNote ('Could not remove the old install at ' + $publish.backupPath + ' (a file may be in use): ' + $_.Exception.Message) }
        }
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
    if ($PassThru) { Write-Output @{ installPath = $installFull; backupPath = $publish.backupPath } }

}
finally {
    if (Test-Path -LiteralPath $stagingDir) {
        Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($addToPath) { [void](Add-UserPath -Directory $InstallDir) }

Write-Host ''
Write-InstallOk ('topt installed at ' + $InstallDir)
Write-Host '   Run it with:' -ForegroundColor Gray
Write-Host ('     ' + (Join-Path $InstallDir 'topt.cmd')) -ForegroundColor Gray
if ($addToPath) {
    Write-Host '   or after restarting the terminal:' -ForegroundColor Gray
    Write-Host '     topt' -ForegroundColor Gray
}
else {
    Write-Host '   Add it to PATH with: .\install.ps1' -ForegroundColor Gray
}
Write-Host ''
Write-Host '   Uninstall with: .\install.ps1 -Uninstall' -ForegroundColor Gray
