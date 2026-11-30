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
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'topt'),
    [switch]$AddToPath,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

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
    if (Test-Path -LiteralPath $InstallDir) {
        Remove-Item -LiteralPath $InstallDir -Recurse -Force
        Write-InstallOk ('Removed ' + $InstallDir)
    }
    else {
        Write-InstallNote ('Nothing to remove at ' + $InstallDir)
    }
    if ($AddToPath) { Remove-UserPath -Directory $InstallDir }
    Write-InstallNote 'Your data in %USERPROFILE%\.topt was not touched.'
    return
}

Write-InstallStep ('Installing topt to ' + $InstallDir)

# Remove a previous install that lived under a different name.
$legacyInstallDir = Join-Path $env:LOCALAPPDATA 'OpenCode-PS'
if ($legacyInstallDir -ne $InstallDir -and (Test-Path -LiteralPath $legacyInstallDir)) {
    Remove-UserPath -Directory $legacyInstallDir
    Remove-Item -LiteralPath $legacyInstallDir -Recurse -Force
    Write-InstallOk ('Removed legacy install ' + $legacyInstallDir)
}

New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

$items = @($entryName, 'README.md', 'opencode.example.json', 'src')
foreach ($item in $items) {
    $sourceItem = Join-Path $sourceRoot $item
    if (-not (Test-Path -LiteralPath $sourceItem)) { continue }
    $targetItem = Join-Path $InstallDir $item
    if (Test-Path -LiteralPath $targetItem) {
        Remove-Item -LiteralPath $targetItem -Recurse -Force
    }
    Copy-Item -LiteralPath $sourceItem -Destination $targetItem -Recurse -Force
    Write-InstallOk ('Copied ' + $item)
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
