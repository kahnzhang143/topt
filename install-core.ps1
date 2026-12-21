# Helpers for install.ps1.
#
# They live in their own file so the test suite can exercise the ownership and publish
# rules directly: these functions only touch the file system and read no module state,
# so nothing else has to be loaded to test them. install.ps1 dot-sources this file, and
# so does tests/run-tests.ps1.

$script:InstallMarkerName = '.topt-install.json'

function Get-InstallDictionaryKeys {
    param([Collections.IDictionary]$Dictionary)
    if ($null -eq $Dictionary) { return @() }
    return [Collections.IDictionary].GetProperty('Keys').GetValue($Dictionary, $null)
}

function Get-OcFileSha256 {
    # SHA256 as hex, without the Get-FileHash cmdlet: a Windows PowerShell child started
    # with Start-Process from a PowerShell 7 parent inherits the PS 7 module path, so the
    # Utility module cannot be autoloaded there and Get-FileHash is "not recognized"
    # (measured). The .NET API is always available and needs no module.
    param([string]$Path)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = $null
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        $bytes = $sha.ComputeHash($stream)
    }
    finally {
        if ($stream) { $stream.Dispose() }
        $sha.Dispose()
    }
    return ([System.BitConverter]::ToString($bytes) -replace '-', '')
}

function Get-OcInstallManifest {
    # Walks a directory and returns @{ files; complete; problems }:
    #   files    - relative path -> SHA256 for files, 'directory' for directories, and
    #              'reparse-point' / 'unreadable' where nothing can be proven
    #   complete - $false when anything could not be listed or hashed, so the caller must
    #              not treat the result as proof of anything
    #   problems - what went wrong, for the message shown to the user
    #
    # It is stored in the install marker so an upgrade can tell "this backup is nothing but
    # the old topt install" from "the user put something inside src/". A name based
    # whitelist was not enough (the top level can be pristine while extra files hide in
    # src), and neither is a hash list that silently skips what it could not read.
    #
    # The walk is explicit and never follows a reparse point: a junction inside an install
    # can point anywhere, and hashing through it would hash files that are not part of the
    # backup. -ErrorAction Stop turns a listing failure into a caught error instead of a
    # silently skipped subtree.
    param([string]$Directory)

    $result = @{ files = @{}; complete = $true; problems = @() }
    if (-not (Test-Path -LiteralPath $Directory)) {
        $result.complete = $false
        $result.problems = @($Directory + ' does not exist')
        return $result
    }
    $item = Get-Item -LiteralPath $Directory -Force
    if (-not $item.PSIsContainer) {
        $result.complete = $false
        $result.problems = @($Directory + ' is not a directory')
        return $result
    }

    $root = Get-NormalizedDirectory -Path $Directory
    $problems = New-Object System.Collections.Generic.List[string]
    $pending = New-Object System.Collections.Generic.Queue[string]
    $pending.Enqueue($root)

    while ($pending.Count -gt 0) {
        $current = $pending.Dequeue()
        $children = @()
        try {
            $children = @(Get-ChildItem -LiteralPath $current -Force -ErrorAction Stop)
        }
        catch {
            [void]$problems.Add('could not list ' + $current + ': ' + $_.Exception.Message)
            continue
        }

        foreach ($child in $children) {
            $relative = $child.FullName.Substring($root.Length).TrimStart('\', '/')
            if ($relative -eq $script:InstallMarkerName) { continue }
            $isLink = [bool]($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint)

            if ($child.PSIsContainer) {
                if ($isLink) {
                    $result.files[$relative] = 'reparse-point'
                    [void]$problems.Add($relative + ' is a reparse point')
                    continue
                }
                # Directories are recorded too: an empty directory the user created is part
                # of what the backup holds.
                $result.files[$relative] = 'directory'
                $pending.Enqueue($child.FullName)
                continue
            }

            if ($isLink) {
                $result.files[$relative] = 'reparse-point'
                [void]$problems.Add($relative + ' is a reparse point')
                continue
            }

            try {
                $result.files[$relative] = Get-OcFileSha256 -Path $child.FullName
            }
            catch {
                $result.files[$relative] = 'unreadable'
                [void]$problems.Add('could not read ' + $relative + ': ' + $_.Exception.Message)
            }
        }
    }

    $result.problems = $problems.ToArray()
    if ($result.problems.Count -gt 0) { $result.complete = $false }
    return $result
}

function Get-InstallBackupKeepReason {
    # '' when the backup is *proven* to be nothing but the topt install (so it may be
    # deleted), otherwise why it has to be kept. The comparison uses the manifest the
    # backup itself carries, so an edited distribution file and a user file inside a
    # distribution directory (src/) are both noticed - and anything that could not be
    # scanned keeps the backup instead of being treated as "nothing changed".
    #
    # -Scanner exists so the scan failure paths are testable: it is Get-OcInstallManifest.
    param([string]$Directory, [scriptblock]$Scanner = $null)

    if (-not (Test-Path -LiteralPath $Directory)) { return '' }
    $item = Get-Item -LiteralPath $Directory -Force
    if (-not $item.PSIsContainer) { return 'it is not a directory' }
    if (-not $Scanner) { $Scanner = { param($Path) Get-OcInstallManifest -Directory $Path } }

    $markerPath = Join-Path $Directory $script:InstallMarkerName
    $expected = $null
    $manifestComplete = $true
    # A manifest written before directories were recorded (no manifestComplete flag) has no
    # directory entries: for those, directories are ignored in the comparison instead of
    # being reported as content that is not part of the distribution.
    $legacyManifest = $true
    if (Test-Path -LiteralPath $markerPath) {
        try {
            $marker = Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json
            if ($null -ne $marker.manifest) {
                $expected = @{}
                foreach ($key in $marker.manifest.PSObject.Properties.Name) { $expected[$key] = [string]$marker.manifest.$key }
            }
            if ($null -ne $marker.manifestComplete) {
                $manifestComplete = [bool]$marker.manifestComplete
                $legacyManifest = $false
            }
        }
        catch {
            $expected = $null
        }
    }
    # An install from an older version has no manifest: nothing can be proven, so the
    # backup is kept (and reported) instead of being deleted on a guess.
    if ($null -eq $expected) { return 'the previous install recorded no file manifest, so it cannot be proven to be only the distribution' }
    if (-not $manifestComplete) { return 'the previous install recorded an incomplete file manifest, so it cannot be proven to be only the distribution' }

    # A recorded entry that is not a hash is not proof either.
    foreach ($key in @((Get-InstallDictionaryKeys -Dictionary $expected))) {
        if ([string]$expected[$key] -in @('unreadable', 'reparse-point')) {
            return ('the recorded manifest is incomplete (' + $key + '), so the backup cannot be proven to be only the distribution')
        }
    }

    $scan = & $Scanner $Directory
    if ($null -eq $scan -or $null -eq $scan.files) {
        return 'the directory could not be scanned, so it cannot be proven to be only the distribution'
    }
    # A scan that could not read everything proves nothing: what it skipped is exactly
    # where a user file could hide.
    if (-not [bool]$scan.complete) {
        $sample = @($scan.problems | Select-Object -First 3) -join '; '
        if (-not $sample) { $sample = 'an unknown error' }
        return ('the directory could not be listed completely, so it cannot be proven to be only the distribution: ' + $sample)
    }
    $actual = $scan.files

    $changed = New-Object System.Collections.Generic.List[string]
    foreach ($key in @((Get-InstallDictionaryKeys -Dictionary $actual) | Sort-Object)) {
        if ($legacyManifest -and [string]$actual[$key] -eq 'directory') { continue }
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
    # A file the manifest lists but the backup no longer has is a difference too.
    foreach ($key in @((Get-InstallDictionaryKeys -Dictionary $expected) | Sort-Object)) {
        if (-not $actual.ContainsKey($key)) {
            if ($changed.Count -lt 3) { [void]$changed.Add($key + ' (missing)') }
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

function Get-RealDirectoryPath {
    # Follows NTFS junctions and symbolic links along the path, so a link cannot stand in for a
    # protected directory: the checks below compare strings, and a junction named ...\topt can point
    # into a system or user directory while its own path looks harmless (C05). Components are walked
    # from the root down and the resolved path is re-walked, so a link inside the target of a link is
    # followed too. An unreadable link, or too many nests, returns '' and the caller treats that as
    # unsafe. A path that does not exist yet resolves to itself, which is the install case.
    param([string]$Path, [int]$MaxDepth = 8)

    try { $full = [System.IO.Path]::GetFullPath($Path) } catch { return '' }
    if (-not $full) { return '' }
    for ($depth = 0; $depth -lt $MaxDepth; $depth++) {
        $rootPart = [System.IO.Path]::GetPathRoot($full).TrimEnd('\', '/')
        if ($rootPart -match '^[A-Za-z]:$') { $rootPart = $rootPart + '\' }
        $rest = $full.Substring($rootPart.Length).TrimStart('\', '/')
        $resolved = $rootPart
        $followed = $null
        foreach ($part in @($rest -split '[\\/]')) {
            if (-not $part) { continue }
            $candidate = $resolved.TrimEnd('\', '/') + '\' + $part
            $linkType = ''
            $target = ''
            try {
                $item = Get-Item -LiteralPath $candidate -Force -ErrorAction Stop
                if ($item) {
                    try { $linkType = [string]$item.LinkType } catch { $linkType = '' }
                    $targets = @($item.Target)
                    if ($targets.Count -gt 0) { $target = [string]$targets[0] }
                }
            }
            catch { }
            if ($linkType -eq 'Junction' -or $linkType -eq 'SymbolicLink') {
                if (-not $target) { return '' }
                # A relative target is relative to the directory holding the link, not to the process's
                # current directory: without the join, a relative symlink resolved to a different place
                # than the one the guard then checked (R19).
                if (-not [System.IO.Path]::IsPathRooted($target)) {
                    $target = Join-Path ([System.IO.Path]::GetDirectoryName($candidate)) $target
                }
                $followed = Get-NormalizedDirectory -Path $target
                if (-not $followed) { return '' }
                # Restart the walk from the target, so the target's own ancestors are checked too.
                if ($followed -match '^[A-Za-z]:$') { $followed = $followed + '\' }
                $resolved = $followed
            }
            else {
                $resolved = $candidate
            }
        }
        if (-not $followed) {
            $trimmed = $resolved.TrimEnd('\', '/')
            # A drive root trims to "C:", which GetFullPath would read as the current directory on
            # that drive, so the separator is kept for exactly that case.
            if ($trimmed -match '^[A-Za-z]:$') { return $trimmed + '\' }
            if (-not $trimmed) { return $rootPart }
            return $trimmed
        }
        $full = $resolved
    }
    return ''
}

function Test-SafeInstallDir {
    # A recursive delete or a copy over the source is destructive, so the target has to
    # be an ordinary directory that is neither a drive root, a well known user directory
    # nor the repository that is being installed from (or one of its parents).
    param([string]$Directory, [string]$SourceRoot)

    $dir = Get-NormalizedDirectory -Path $Directory
    $source = Get-NormalizedDirectory -Path $SourceRoot
    if (-not $dir) { return @{ Safe = $false; Reason = 'the install directory is empty' } }

    # Judge the target by what it really is, not by the name it is reached through (C05). The
    # resolver is given the original path: "C:" alone would be read as the current directory on that
    # drive by GetFullPath, so trimming it before resolving moved a drive root onto whatever
    # directory the installer happened to start in.
    $realDir = Get-RealDirectoryPath -Path $Directory
    if (-not $realDir) { return @{ Safe = $false; Reason = 'the install directory could not be resolved through its links' } }
    $realSource = ''
    if ($source) {
        $realSource = Get-RealDirectoryPath -Path $SourceRoot
        if (-not $realSource) { $realSource = $source }
    }

    $root = [System.IO.Path]::GetPathRoot($realDir).TrimEnd('\', '/')
    if ($realDir.TrimEnd('\', '/') -eq $root -or -not [System.IO.Path]::GetFileName($realDir)) {
        return @{ Safe = $false; Reason = 'a drive root cannot be an install directory' }
    }

    $protected = @()
    foreach ($candidate in @($env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA, $env:WINDIR, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        $normalized = Get-NormalizedDirectory -Path $candidate
        if ($normalized) {
            $realCandidate = Get-RealDirectoryPath -Path $normalized
            if ($realCandidate) { $protected += $realCandidate } else { $protected += $normalized }
        }
    }
    if ($protected -contains $realDir) {
        return @{ Safe = $false; Reason = ('the install directory is a well known user or system directory: ' + $dir) }
    }

    if ($realSource) {
        if ($realDir -eq $realSource) {
            return @{ Safe = $false; Reason = 'the install directory is the repository itself; installing there would delete the sources' }
        }
        if (($realSource + '\').StartsWith(($realDir + '\'), [System.StringComparison]::OrdinalIgnoreCase)) {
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
