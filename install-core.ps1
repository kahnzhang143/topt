# Helpers for install.ps1.
#
# They live in their own file so the test suite can exercise the ownership and publish
# rules directly: these functions only touch the file system and read no module state,
# so nothing else has to be loaded to test them. install.ps1 dot-sources this file, and
# so does tests/run-tests.ps1.

$script:InstallMarkerName = '.topt-install.json'

function Get-OcInstallManifest {
    # Relative path -> SHA256 of every file of a distribution. It is stored in the install
    # marker, so an upgrade can tell "this backup is nothing but the old topt install"
    # from "the user put something inside src/". A name based whitelist was not enough:
    # the top level can be pristine while extra files hide inside src.
    param([string]$Directory)

    $manifest = @{}
    if (-not (Test-Path -LiteralPath $Directory)) { return $manifest }
    $root = Get-NormalizedDirectory -Path $Directory
    $items = @(Get-ChildItem -LiteralPath $Directory -Recurse -File -Force -ErrorAction SilentlyContinue)
    foreach ($item in $items) {
        $relative = $item.FullName.Substring($root.Length).TrimStart('\', '/')
        if ($relative -eq $script:InstallMarkerName) { continue }
        # A reparse point is not hashed through: it may point anywhere.
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            $manifest[$relative] = 'reparse-point'
            continue
        }
        try {
            $manifest[$relative] = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash
        }
        catch {
            # An unreadable file must never look like "nothing changed": the caller keeps
            # the backup when a hash is missing.
            $manifest[$relative] = 'unreadable'
        }
    }
    return $manifest
}

function Get-InstallBackupKeepReason {
    # '' when the backup is *proven* to be nothing but the topt install (so it may be
    # deleted), otherwise why it has to be kept. The comparison uses the manifest the
    # backup itself carries, so an edited distribution file and a user file inside a
    # distribution directory (src/) are both noticed.
    param([string]$Directory)

    if (-not (Test-Path -LiteralPath $Directory)) { return '' }
    $item = Get-Item -LiteralPath $Directory -Force
    if (-not $item.PSIsContainer) { return 'it is not a directory' }

    $markerPath = Join-Path $Directory $script:InstallMarkerName
    $expected = $null
    if (Test-Path -LiteralPath $markerPath) {
        try {
            $marker = Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json
            if ($null -ne $marker.manifest) {
                $expected = @{}
                foreach ($key in $marker.manifest.PSObject.Properties.Name) { $expected[$key] = [string]$marker.manifest.$key }
            }
        }
        catch {
            $expected = $null
        }
    }
    # An install from an older version has no manifest: nothing can be proven, so the
    # backup is kept (and reported) instead of being deleted on a guess.
    if ($null -eq $expected) { return 'the previous install recorded no file manifest, so it cannot be proven to be only the distribution' }

    $actual = Get-OcInstallManifest -Directory $Directory
    $changed = New-Object System.Collections.Generic.List[string]
    foreach ($key in @($actual.Keys | Sort-Object)) {
        if (-not $expected.ContainsKey($key)) {
            if ($changed.Count -lt 3) { [void]$changed.Add($key) }
            elseif ($changed.Count -eq 3) { [void]$changed.Add('...') }
            continue
        }
        if ([string]$expected[$key] -ne [string]$actual[$key]) {
            if ($changed.Count -lt 3) { [void]$changed.Add($key) }
            elseif ($changed.Count -eq 3) { [void]$changed.Add('...') }
        }
    }
    if ($changed.Count -gt 0) {
        return ('it contains files that are not part of the installed distribution or that were changed: ' + ($changed -join ', '))
    }
    return ''
}

function Test-InstallBackupHasUserContent {
    # True when the backup holds anything that was not part of the topt install, or when
    # that cannot be proven: such a backup is reported instead of deleted, so a hand made
    # or edited file is never lost.
    param([string]$Directory)

    return [bool](Get-InstallBackupKeepReason -Directory $Directory)
}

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

function Move-OcInstallDirectory {
    # Renames a directory, retrying a few times. A directory that was just written can be
    # briefly held by an antivirus or the search indexer, which surfaces as
    # 'Access to the path ... is denied' on an otherwise perfectly valid rename (measured
    # on a real install). The move is retried because it is all-or-nothing: either the
    # source is gone (moved) or nothing happened.
    #
    # -Verify is called with the destination when an attempt threw: the source being gone
    # is not proof that *this* move landed (something else could have removed it), so the
    # caller can require evidence, e.g. the install marker of a published install.
    param([string]$Source, [string]$Destination, [int]$Attempts = 5, [scriptblock]$Verify = $null)

    $last = ''
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            [System.IO.Directory]::Move($Source, $Destination)
            return @{ ok = $true; error = '' }
        }
        catch {
            $last = $_.Exception.Message
            if (-not (Test-Path -LiteralPath $Source) -and (Test-Path -LiteralPath $Destination)) {
                if (-not $Verify) { return @{ ok = $true; error = '' } }
                $proven = $false
                try { $proven = [bool](& $Verify $Destination) } catch { $proven = $false }
                if ($proven) { return @{ ok = $true; error = '' } }
            }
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
    #
    # -Mover exists so the recovery path is testable: the real one is Move-OcInstallDirectory
    # and a test can inject a mover that fails at a chosen step.
    param([string]$Staging, [string]$Target, [string]$Backup, [scriptblock]$Mover = $null)

    if (-not $Mover) {
        $Mover = { param($From, $To, $Verify) Move-OcInstallDirectory -Source $From -Destination $To -Verify $Verify }
    }

    $result = @{ ok = $false; published = $false; restored = $false; backupPath = ''; error = '' }
    $staged = $null
    if (Test-Path -LiteralPath $Staging) { $staged = Get-Item -LiteralPath $Staging -Force }
    if (-not $staged -or -not $staged.PSIsContainer) {
        $result.error = 'the staged directory is missing'
        return $result
    }

    $hadLive = Test-Path -LiteralPath $Target
    if ($hadLive) {
        $moved = & $Mover $Target $Backup $null
        if (-not $moved.ok) {
            $result.error = 'Could not move the existing install aside (a file in ' + $Target + ' is in use, so it may be running): ' + $moved.error
            return $result
        }
        $result.backupPath = $Backup
    }

    # The published directory has to prove it is a topt install: if the move reports an
    # error but the source is gone anyway, only the marker tells us what landed.
    $markerCheck = { param($Directory) Test-InstallMarker -Directory $Directory }
    $published = & $Mover $Staging $Target $markerCheck
    if ($published.ok) {
        $result.ok = $true
        $result.published = $true
        return $result
    }

    $result.error = $published.error
    if (-not $hadLive) {
        # Nothing to restore: the staging directory is still there (or was moved to a
        # target that could not be proven, which the caller is told about).
        return $result
    }
    if (-not (Test-Path -LiteralPath $Backup)) {
        $result.error = $result.error + ' (and there is no backup to restore: nothing was moved aside)'
        return $result
    }

    # A failed publish can still have left something at the target (a rename that reported
    # an error after it happened, a half written directory). It has to be out of the way
    # before the previous install can go back.
    $rejectedPath = ''
    if (Test-Path -LiteralPath $Target) {
        $rejected = $Backup + '-rejected'
        $aside = & $Mover $Target $rejected $null
        if (-not $aside.ok) {
            $result.error = $result.error + ' (and the rejected directory at ' + $Target + ' could not be moved to ' + $rejected + ': ' + $aside.error + ')'
            return $result
        }
        $rejectedPath = $rejected
    }

    $restored = & $Mover $Backup $Target $null
    if ($restored.ok) {
        $result.restored = $true
        $result.backupPath = ''
        if ($rejectedPath) {
            # Nothing was deleted: the user is told where the directory that could not be
            # verified ended up.
            $result.error = $result.error + ' (the directory that could not be verified was moved to ' + $rejectedPath + ')'
        }
    }
    else {
        # The caller has to tell the user where their previous install still is.
        $result.error = $result.error + ' (and the previous install could not be restored, it is still at ' + $Backup + ')'
    }
    return $result
}
