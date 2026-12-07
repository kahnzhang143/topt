# Helpers for install.ps1.
#
# They live in their own file so the test suite can exercise the ownership and publish
# rules directly: these functions only touch the file system and read no module state,
# so nothing else has to be loaded to test them. install.ps1 dot-sources this file, and
# so does tests/run-tests.ps1.

$script:InstallMarkerName = '.topt-install.json'
# What a topt install is expected to contain. A backup that holds anything else came
# from the user's directory and is never deleted silently.
$script:InstallDistributionItems = @('True_Opencode_Powershell_Terminal.ps1', 'README.md', 'opencode.example.json', 'src', 'topt.cmd', 'topt.ps1', '.topt-install.json')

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
        if (($source + '\').StartsWith(($dir + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
            return @{ Safe = $false; Reason = ('the install directory contains the repository: ' + $dir) }
        }
    }
    return @{ Safe = $true; Reason = '' }
}

function Test-InstallMarker {
    # Only a directory we installed may be replaced or removed without -Force.
    param([string]$Directory)

    if (-not (Test-Path -LiteralPath $Directory)) { return $false }
    $marker = Join-Path $Directory $script:InstallMarkerName
    if (-not (Test-Path -LiteralPath $marker)) { return $false }
    try {
        $data = Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json
        return ([string]$data.product -eq 'topt')
    }
    catch {
        return $false
    }
}

function Get-InstallDirectoryState {
    # 'missing'  - nothing there, a fresh install is fine
    # 'empty'    - an empty directory, a fresh install is fine
    # 'marked'   - one of our installs (upgrade)
    # 'unmarked' - somebody else's directory: never replace it without an explicit -Force
    param([string]$Directory)

    if (-not (Test-Path -LiteralPath $Directory)) { return 'missing' }
    $item = Get-Item -LiteralPath $Directory -Force
    if (-not $item.PSIsContainer) { return 'unmarked' }
    if (@(Get-ChildItem -LiteralPath $Directory -Force -ErrorAction SilentlyContinue).Count -eq 0) { return 'empty' }
    if (Test-InstallMarker -Directory $Directory) { return 'marked' }
    return 'unmarked'
}

function Test-InstallBackupHasUserContent {
    # True when the backup holds anything outside the distribution: such a backup is
    # reported instead of deleted, so a hand made file is never lost.
    param([string]$Directory)

    if (-not (Test-Path -LiteralPath $Directory)) { return $false }
    foreach ($entry in @(Get-ChildItem -LiteralPath $Directory -Force -ErrorAction SilentlyContinue)) {
        if ($script:InstallDistributionItems -notcontains $entry.Name) { return $true }
    }
    return $false
}

function Move-OcInstallDirectory {
    # Renames a directory, retrying a few times. A directory that was just written can be
    # briefly held by an antivirus or the search indexer, which surfaces as
    # 'Access to the path ... is denied' on an otherwise perfectly valid rename (measured
    # on a real install). The move is retried because it is all-or-nothing: either the
    # source is gone (moved) or nothing happened.
    param([string]$Source, [string]$Destination, [int]$Attempts = 5)

    $last = ''
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            [System.IO.Directory]::Move($Source, $Destination)
            return @{ ok = $true; error = '' }
        }
        catch {
            if (-not (Test-Path -LiteralPath $Source)) { return @{ ok = $true; error = '' } }
            $last = $_.Exception.Message
            if ($attempt -lt $Attempts) { Start-Sleep -Milliseconds (150 * $attempt) }
        }
    }
    return @{ ok = $false; error = $last }
}

function Publish-OcInstallDirectory {
    # Swaps a verified staging directory into place. The live directory is renamed aside
    # first (a rename, not a copy: Directory.Move is atomic on one volume and fails
    # outright when a file inside is in use, where Move-Item fell back to copy-and-delete
    # and scattered the previous install across both paths). If the second move fails the
    # backup is put back.
    #
    # Returns @{ ok; published; restored; backupPath; error }.
    param([string]$Staging, [string]$Target, [string]$Backup)

    $result = @{ ok = $false; published = $false; restored = $false; backupPath = ''; error = '' }
    $staged = $null
    if (Test-Path -LiteralPath $Staging) { $staged = Get-Item -LiteralPath $Staging -Force }
    if (-not $staged -or -not $staged.PSIsContainer) {
        $result.error = 'the staged directory is missing'
        return $result
    }

    $hadLive = Test-Path -LiteralPath $Target
    if ($hadLive) {
        $moved = Move-OcInstallDirectory -Source $Target -Destination $Backup
        if (-not $moved.ok) {
            $result.error = 'Could not move the existing install aside (a file in ' + $Target + ' is in use, so it may be running): ' + $moved.error
            return $result
        }
        $result.backupPath = $Backup
    }

    $published = Move-OcInstallDirectory -Source $Staging -Destination $Target
    if ($published.ok) {
        $result.ok = $true
        $result.published = $true
        return $result
    }

    $result.error = $published.error
    if ($hadLive -and (Test-Path -LiteralPath $Backup) -and -not (Test-Path -LiteralPath $Target)) {
        $restored = Move-OcInstallDirectory -Source $Backup -Destination $Target
        if ($restored.ok) {
            $result.restored = $true
            $result.backupPath = ''
        }
        else {
            # The caller has to tell the user where their previous install still is.
            $result.error = $result.error + ' (and the previous install could not be restored, it is still at ' + $Backup + ')'
        }
    }
    return $result
}
