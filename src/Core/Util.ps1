# Shared helpers: JSONC, object conversion, paths, encodings, diffs, tokens.

$script:OcVersion = '0.1.0'
$script:OcVersionCache = $null
$script:OcDebug = $false
$script:OcDiagnosticQuiet = $false
$script:OcLogPath = $null
$script:OcDataDir = $null
$script:OcLogOnceKeys = @{}

function Get-OcVersion {
    # Show the version the user actually runs, not a hardcoded number: a build stamp
    # written next to this file at install/release time, or the short commit of this
    # checkout when running from a git clone. Resolved once and cached.
    if ($null -eq $script:OcVersionCache) {
        $value = ''
        $stamp = Join-Path $PSScriptRoot 'build-version.txt'
        if (Test-Path -LiteralPath $stamp) {
            try { $value = [string]((Get-Content -LiteralPath $stamp -Raw -ErrorAction Stop)).Trim() } catch { $value = '' }
        }
        if (-not $value) {
            $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
            try {
                $git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($git) {
                    $out = @(& $git.Source -C $repoRoot rev-parse --short HEAD 2>$null)
                    if ($LASTEXITCODE -eq 0 -and $out.Count -gt 0) { $value = ([string]$out[0]).Trim() }
                }
            }
            catch { $value = '' }
        }
        if (-not $value) { $value = $script:OcVersion }
        $script:OcVersionCache = $value
    }
    return $script:OcVersionCache
}

function Get-OcNowIso {
    return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function Get-OcRandomId {
    param([int]$Length = 12)
    $id = [guid]::NewGuid().ToString('N')
    if ($Length -ge $id.Length) { return $id }
    return $id.Substring(0, $Length)
}

$script:OcDictionaryKeysProperty = [Collections.IDictionary].GetProperty('Keys')
$script:OcDictionaryValuesProperty = [Collections.IDictionary].GetProperty('Values')
$script:OcDictionaryCountProperty = [Collections.ICollection].GetProperty('Count')
$script:OcDictionarySyncRootProperty = [Collections.ICollection].GetProperty('SyncRoot')

function Get-OcDictionaryKeys {
    param([Collections.IDictionary]$Dictionary)
    if ($null -eq $Dictionary) { return @() }
    $sync = $null
    try { $sync = $script:OcDictionarySyncRootProperty.GetValue($Dictionary, $null) } catch { }
    if ($sync) { [Threading.Monitor]::Enter($sync) }
    try { return @($script:OcDictionaryKeysProperty.GetValue($Dictionary, $null)) }
    finally { if ($sync) { [Threading.Monitor]::Exit($sync) } }
}

function Get-OcDictionaryValues {
    param([Collections.IDictionary]$Dictionary)
    if ($null -eq $Dictionary) { return @() }
    $sync = $null
    try { $sync = $script:OcDictionarySyncRootProperty.GetValue($Dictionary, $null) } catch { }
    if ($sync) { [Threading.Monitor]::Enter($sync) }
    try { return @($script:OcDictionaryValuesProperty.GetValue($Dictionary, $null)) }
    finally { if ($sync) { [Threading.Monitor]::Exit($sync) } }
}

function Get-OcDictionaryCount {
    param([Collections.IDictionary]$Dictionary)
    if ($null -eq $Dictionary) { return 0 }
    return [int]$script:OcDictionaryCountProperty.GetValue($Dictionary, $null)
}

function ConvertTo-OcHashtable {
    param([Parameter(ValueFromPipeline = $true)]$InputObject)

    process {
        if ($null -eq $InputObject) { return $null }
        if ($InputObject -is [string]) { return $InputObject }

        if ($InputObject -is [System.Collections.IDictionary]) {
            $result = @{}
            foreach ($key in (Get-OcDictionaryKeys -Dictionary $InputObject)) {
                $result[$key] = ConvertTo-OcHashtable -InputObject $InputObject[$key]
            }
            return $result
        }

        if ($InputObject -is [System.Collections.IEnumerable]) {
            $items = New-Object System.Collections.ArrayList
            foreach ($item in $InputObject) {
                [void]$items.Add((ConvertTo-OcHashtable -InputObject $item))
            }
            # Comma operator keeps the array intact; a bare return unrolls
            # single-element arrays into the element itself.
            return ,$items.ToArray()
        }

        if ($InputObject -is [pscustomobject]) {
            $result = @{}
            foreach ($property in $InputObject.PSObject.Properties) {
                $result[$property.Name] = ConvertTo-OcHashtable -InputObject $property.Value
            }
            return $result
        }

        return $InputObject
    }
}

function Remove-OcJsonComments {
    param([string]$Text)

    $builder = New-Object System.Text.StringBuilder
    $inString = $false
    $escaped = $false
    $index = 0

    while ($index -lt $Text.Length) {
        $character = $Text[$index]
        $next = if ($index + 1 -lt $Text.Length) { $Text[$index + 1] } else { [char]0 }

        if ($inString) {
            [void]$builder.Append($character)
            if ($escaped) {
                $escaped = $false
            }
            elseif ($character -eq '\') {
                $escaped = $true
            }
            elseif ($character -eq '"') {
                $inString = $false
            }
            $index++
            continue
        }

        if ($character -eq '"') {
            $inString = $true
            [void]$builder.Append($character)
            $index++
            continue
        }

        if ($character -eq '/' -and $next -eq '/') {
            # A line comment ends at CR or LF: a CR-only file (or a lone CR) would otherwise let the
            # comment swallow the following fields, making the config parse fail or lose data (R20).
            while ($index -lt $Text.Length -and $Text[$index] -ne "`n" -and $Text[$index] -ne "`r") { $index++ }
            continue
        }

        if ($character -eq '/' -and $next -eq '*') {
            $index += 2
            while ($index + 1 -lt $Text.Length -and -not ($Text[$index] -eq '*' -and $Text[$index + 1] -eq '/')) { $index++ }
            if ($index + 1 -ge $Text.Length) { throw 'Invalid JSON: unterminated block comment.' }
            $index += 2
            continue
        }

        [void]$builder.Append($character)
        $index++
    }

    return $builder.ToString()
}

function Remove-OcJsonTrailingCommas {
    param([string]$Text)

    $builder = New-Object System.Text.StringBuilder
    $inString = $false
    $escaped = $false

    for ($index = 0; $index -lt $Text.Length; $index++) {
        $character = $Text[$index]

        if ($inString) {
            [void]$builder.Append($character)
            if ($escaped) {
                $escaped = $false
            }
            elseif ($character -eq '\') {
                $escaped = $true
            }
            elseif ($character -eq '"') {
                $inString = $false
            }
            continue
        }

        if ($character -eq '"') {
            $inString = $true
            [void]$builder.Append($character)
            continue
        }

        if ($character -eq ',') {
            $lookahead = $index + 1
            while ($lookahead -lt $Text.Length -and [char]::IsWhiteSpace($Text[$lookahead])) { $lookahead++ }
            if ($lookahead -lt $Text.Length -and ($Text[$lookahead] -eq '}' -or $Text[$lookahead] -eq ']')) {
                $previous = $index - 1
                while ($previous -ge 0 -and [char]::IsWhiteSpace($Text[$previous])) { $previous-- }
                if ($previous -lt 0 -or $Text[$previous] -in @('{','[',':',',')) {
                    throw 'Invalid JSON: trailing comma has no preceding value.'
                }
                continue
            }
        }

        [void]$builder.Append($character)
    }

    return $builder.ToString()
}

function ConvertFrom-OcJsonc {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $clean = Remove-OcJsonComments -Text $Text
    $clean = Remove-OcJsonTrailingCommas -Text $clean
    if ([string]::IsNullOrWhiteSpace($clean)) { return $null }

    try {
        $object = $clean | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Invalid JSON: $($_.Exception.Message)"
    }
    return ConvertTo-OcHashtable -InputObject $object
}

function Read-OcBoundedFileBytes {
    param([string]$Path, [ValidateRange(1,67108864)][int]$MaxBytes = 8388608)
    $stream = $null
    $memory = New-Object System.IO.MemoryStream
    try {
        # Pin a read-only file handle. On Windows this does not grant write/delete sharing.
        $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        if ($stream.Length -gt $MaxBytes) { throw 'File exceeds the byte limit.' }
        $buffer = New-Object byte[] 65536
        while ($true) {
            # Read at most one byte past the remaining budget; never grow the memory past the cap.
            $wanted = [Math]::Min($buffer.Length, ($MaxBytes - [int]$memory.Length) + 1)
            $read = $stream.Read($buffer, 0, $wanted)
            if ($read -le 0) { break }
            if ($memory.Length + $read -gt $MaxBytes) { throw 'File exceeds the byte limit.' }
            $memory.Write($buffer, 0, $read)
        }
        return ,($memory.ToArray())
    }
    finally {
        if ($stream) { $stream.Dispose() }
        $memory.Dispose()
    }
}

function Read-OcBoundedFileText {
    param([string]$Path, [ValidateRange(1,67108864)][int]$MaxBytes = 8388608)
    $bytes = Read-OcBoundedFileBytes -Path $Path -MaxBytes $MaxBytes
    $memory = [IO.MemoryStream]::new([byte[]]$bytes)
    $reader = $null
    try {
        $reader = [IO.StreamReader]::new($memory, [Text.Encoding]::UTF8, $true)
        return $reader.ReadToEnd()
    }
    finally {
        if ($reader) { $reader.Dispose() }
        $memory.Dispose()
    }
}

function Read-OcJsonFile {
    param([string]$Path)
    $raw = Read-OcTextFile -Path $Path
    return ConvertFrom-OcJsonc -Text $raw.Text
}

function ConvertTo-OcJson {
    param($InputObject, [switch]$Pretty)
    if ($Pretty) {
        return ($InputObject | ConvertTo-Json -Depth 100)
    }
    return ($InputObject | ConvertTo-Json -Depth 100 -Compress)
}

function Merge-OcConfig {
    param($Base, $Overlay)

    if ($null -eq $Overlay) { return $Base }
    if ($null -eq $Base) { return $Overlay }
    if (-not ($Base -is [System.Collections.IDictionary]) -or -not ($Overlay -is [System.Collections.IDictionary])) {
        return $Overlay
    }

    $result = @{}
    foreach ($key in (Get-OcDictionaryKeys -Dictionary $Base)) { $result[$key] = $Base[$key] }
    foreach ($key in (Get-OcDictionaryKeys -Dictionary $Overlay)) {
        if ($result.ContainsKey($key) -and
            $result[$key] -is [System.Collections.IDictionary] -and
            $Overlay[$key] -is [System.Collections.IDictionary]) {
            $result[$key] = Merge-OcConfig -Base $result[$key] -Overlay $Overlay[$key]
        }
        else {
            $result[$key] = $Overlay[$key]
        }
    }
    return $result
}

function Get-OcValue {
    param($Object, [string]$Path, $Default = $null)

    $current = $Object
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $current) { return $Default }
        if ($current -is [System.Collections.IDictionary]) {
            if (-not $current.Contains($part)) { return $Default }
            $current = $current[$part]
        }
        elseif ($current -is [pscustomobject]) {
            $property = $current.PSObject.Properties[$part]
            if ($null -eq $property) { return $Default }
            $current = $property.Value
        }
        else {
            return $Default
        }
    }
    if ($null -eq $current) { return $Default }
    return $current
}

function ConvertTo-OcBool {
    param($Value, [bool]$Default = $false)
    if ($null -eq $Value) { return $Default }
    if ($Value -is [bool]) { return $Value }
    $text = [string]$Value
    if ($text -match '^(1|true|yes|on)$') { return $true }
    if ($text -match '^(0|false|no|off)$') { return $false }
    return $Default
}

function Resolve-OcPath {
    param([string]$Path, [string]$Base)

    if ([string]::IsNullOrEmpty($Path)) { return $null }
    if (-not $Base) { $Base = (Get-Location).Path }

    if ($Path -eq '~') { $Path = $HOME }
    elseif ($Path.StartsWith('~/') -or $Path.StartsWith('~\')) {
        $Path = Join-Path $HOME $Path.Substring(2)
    }

    if (-not [System.IO.Path]::IsPathRooted($Path)) {
        $Path = Join-Path $Base $Path
    }
    return [System.IO.Path]::GetFullPath($Path)
}

function Get-OcReparseLinkTarget {
    # Decides what a reparse point means for path containment.
    #
    # Only name surrogates (junctions and symbolic links) redirect a path; a cloud
    # placeholder from OneDrive Files On-Demand, a deduplicated file or a WCI reparse
    # point has no stored path at all, so there is nothing to follow. Treating those as
    # an unreadable link made every check under a OneDrive folder fail (the whole
    # workspace became unusable). A link we cannot read still fails closed.
    #
    # Returns @{ Redirect = $bool; Target = $string } - Target is $null when the caller
    # has to fail closed.
    param([string]$LinkType, [string]$Target)

    $type = [string]$LinkType
    $stored = [string]$Target

    # A hard link is another name for the same bytes and is not a reparse point at all,
    # so this path is not reached for one. If it ever is (a target that is also a link),
    # the name it is reached through is the only thing to check.
    if ($type -eq 'HardLink') { return @{ Redirect = $false; Target = '' } }
    if (-not $type -and -not $stored) { return @{ Redirect = $false; Target = '' } }
    if (-not $stored) { return @{ Redirect = $true; Target = $null } }
    return @{ Redirect = $true; Target = $stored }
}

function Get-OcLinkResolvedPath {
    # Replaces every NTFS junction / symbolic link along the path with its target, so a
    # link committed inside a repository cannot point a path check at a directory
    # outside it. Returns $null when a link cannot be resolved: the caller has to treat
    # that as "outside the sandbox" rather than as safe.
    #
    # Deliberately not cached globally: a cache of "this directory has no link" is a
    # time-of-check/time-of-use hole (a tool can create a junction after the check) and
    # it grows without bound in a long session. -FreeCache lets a caller that walks a
    # tree in one operation (grep, list) reuse the answer for the directories it already
    # looked at; the dictionary is owned by that single call and thrown away with it.
    param([string]$Path, [int]$MaxDepth = 8, $FreeCache = $null)

    try {
        $full = [System.IO.Path]::GetFullPath($Path)
    }
    catch {
        return $null
    }

    $visited = New-Object System.Collections.Generic.List[string]

    try {
        for ($depth = 0; $depth -lt $MaxDepth; $depth++) {
            $link = ''
            $targetPath = ''
            $unreadable = $false
            $probe = $full
            $visited.Clear()

            while ($probe) {
                if ($FreeCache -and $FreeCache.ContainsKey($probe)) {
                    # Already established (in this same call) that this directory and
                    # everything under it holds no link.
                    return $full
                }
                [void]$visited.Add($probe)
                $attributes = $null
                try { $attributes = [System.IO.File]::GetAttributes($probe) } catch { $attributes = $null }
                if ($null -ne $attributes -and ($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    $item = $null
                    try { $item = Get-Item -LiteralPath $probe -Force -ErrorAction Stop } catch { $item = $null }
                    if ($null -eq $item) {
                        # Attributes say reparse point but it cannot be inspected.
                        return $null
                    }
                    $raw = $item.Target
                    if ($raw -is [System.Collections.IEnumerable] -and $raw -isnot [string]) { $raw = @($raw)[0] }
                    $decision = Get-OcReparseLinkTarget -LinkType ([string]$item.LinkType) -Target ([string]$raw)
                    if ($decision.Redirect) {
                        if (-not $decision.Target) { $unreadable = $true }
                        else { $link = $probe; $targetPath = [string]$decision.Target }
                        break
                    }
                    # A reparse point that stores no path (cloud placeholder, dedup,
                    # WCI): it cannot redirect elsewhere, keep walking up.
                }
                $parent = [System.IO.Path]::GetDirectoryName($probe)
                if (-not $parent -or $parent -eq $probe) { break }
                $probe = $parent
            }

            if ($unreadable) { return $null }
            if (-not $link) {
                if ($FreeCache) {
                    foreach ($visitedPath in $visited) { $FreeCache[$visitedPath] = $true }
                }
                return $full
            }

            if (-not [System.IO.Path]::IsPathRooted($targetPath)) {
                $targetPath = Join-Path ([System.IO.Path]::GetDirectoryName($link)) $targetPath
            }
            # The resolved target and the part of the path after the link are combined root-aware.
            # Trimming the separator unconditionally turned a link to a drive root into "C:", which
            # .NET reads as the *current* directory on that drive, so a canonical path could land
            # somewhere else entirely (R18). With a suffix the separator comes from the suffix itself,
            # and without one the root keeps its separator.
            $targetFull = [System.IO.Path]::GetFullPath($targetPath)
            $suffix = $full.Substring($link.Length)
            $trimmedTarget = $targetFull.TrimEnd('\', '/')
            if ($suffix) { $full = $trimmedTarget + $suffix }
            elseif ($trimmedTarget -match '^[A-Za-z]:$') { $full = $trimmedTarget + '\' }
            else { $full = $trimmedTarget }
        }
    }
    catch {
        return $null
    }

    return $null
}

function Test-OcPathWithin {
    param([string]$Path, [string]$Root)
    # A folder link inside the project would otherwise escape a purely lexical check.
    $realPath = Get-OcLinkResolvedPath -Path $Path
    $realRoot = Get-OcLinkResolvedPath -Path $Root
    if ($null -eq $realPath -or $null -eq $realRoot) { return $false }

    $rootEdge = $realRoot.TrimEnd('\', '/')
    return $realPath.StartsWith(($rootEdge + [System.IO.Path]::DirectorySeparatorChar), [System.StringComparison]::OrdinalIgnoreCase) -or
        ($realPath.TrimEnd('\', '/') -eq $rootEdge)
}

function Test-OcPathLexicalWithin {
    # String-only containment, for display work: link resolution costs a few Windows
    # calls per path, which shows up when a listing or a grep fallback walks thousands
    # of files. Never use this for a permission decision.
    param([string]$Path, [string]$Root)
    try {
        $fullPath = [System.IO.Path]::GetFullPath($Path)
        $rootEdge = [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    }
    catch {
        return $false
    }
    return $fullPath.StartsWith(($rootEdge + [System.IO.Path]::DirectorySeparatorChar), [System.StringComparison]::OrdinalIgnoreCase) -or
        ($fullPath.TrimEnd('\', '/') -eq $rootEdge)
}

function Get-OcRelativePath {
    param([string]$BasePath, [string]$TargetPath)

    $baseFull = [System.IO.Path]::GetFullPath($BasePath).TrimEnd('\', '/')
    $targetFull = [System.IO.Path]::GetFullPath($TargetPath)

    $baseParts = @($baseFull -split '[\\/]')
    $targetParts = @($targetFull -split '[\\/]')

    $common = 0
    while ($common -lt $baseParts.Count -and
        $common -lt $targetParts.Count -and
        $baseParts[$common] -ieq $targetParts[$common]) {
        $common++
    }

    $segments = New-Object System.Collections.Generic.List[string]
    for ($index = $common; $index -lt $baseParts.Count; $index++) {
        if ($baseParts[$index]) { [void]$segments.Add('..') }
    }
    for ($index = $common; $index -lt $targetParts.Count; $index++) {
        if ($targetParts[$index]) { [void]$segments.Add($targetParts[$index]) }
    }

    if ($segments.Count -eq 0) { return '.' }
    return ($segments -join '\')
}

function Format-OcPath {
    param([string]$Path, [string]$Root)
    if ([string]::IsNullOrEmpty($Path)) { return '' }
    try {
        $fullPath = [System.IO.Path]::GetFullPath($Path)
        $fullRoot = [System.IO.Path]::GetFullPath($Root)
        # Display only: the link-aware check is reserved for permission decisions.
        if (Test-OcPathLexicalWithin -Path $fullPath -Root $fullRoot) {
            return Get-OcRelativePath -BasePath $fullRoot -TargetPath $fullPath
        }
        return $fullPath
    }
    catch {
        return $Path
    }
}

function Get-OcStringHash {
    param([string]$Text, [int]$Length = 12)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = [System.BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha.Dispose()
    }
    if ($Length -ge $hash.Length) { return $hash }
    return $hash.Substring(0, $Length)
}

function Get-OcFileLockMonitor {
    # The in-process lock object for $Key, identical for every caller that asks for the same key.
    #
    # The previous version kept a store inside AppDomain data and guarded it with a gate that was
    # itself created with check-then-act: two threads reaching the first call together could each see
    # "no gate", each create one, and then hold *different* gates - so the store, and with it the
    # per-key lock, could still be created twice in exactly the no-mutex case this fallback exists for
    # (T01). Adding a second gate would just move the same hole.
    #
    # Interning is the atomic primitive instead: the CLR's intern table is process-wide and returns the
    # *same* string instance for equal content, with no initialization step of our own to race over.
    # A string is a valid monitor target, and the prefix keeps this namespace to ourselves.
    param([string]$Key)

    if ([string]::IsNullOrEmpty($Key)) { $Key = '' }
    return [string]::Intern('topt.filelock|' + $Key)
}

function Invoke-OcFileTransaction {
    # Runs $Action while holding a lock for $Path: an in-process monitor, so two runspaces
    # of the same process cannot interleave a read-modify-write, plus (on Windows) a named
    # mutex so two topt processes on the same machine cannot either. The action is expected
    # to write through Write-OcTextFileAtomic. A lock that cannot be created (a platform
    # without named mutexes) degrades to in-process locking rather than failing.
    param([string]$Path, [scriptblock]$Action)

    if ([string]::IsNullOrWhiteSpace($Path)) { return (& $Action) }
    $key = [System.IO.Path]::GetFullPath($Path).ToLowerInvariant()

    # Cross-process safety comes from the named mutex below; on a platform where that cannot be
    # created (no named mutexes), only this process's runspaces are serialized - the caller must not
    # promise more than that.
    # Process-wide (the intern table is CLR-wide), so every runspace of this process locks the same
    # object, and no initialization step of ours can race.
    $monitor = Get-OcFileLockMonitor -Key $key

    $mutex = $null
    try {
        $mutex = New-Object System.Threading.Mutex($false, ('Local\topt-lock-' + (Get-OcStringHash -Text $key -Length 24)))
    }
    catch { $mutex = $null }

    $monitorTaken = $false
    $mutexTaken = $false
    try {
        [System.Threading.Monitor]::Enter($monitor)
        $monitorTaken = $true
        if ($mutex) {
            try { $mutexTaken = $mutex.WaitOne(30000) }
            catch [System.Threading.AbandonedMutexException] { $mutexTaken = $true }  # a previous holder died; we own it now
            catch { $mutexTaken = $false }
            if (-not $mutexTaken) { throw "Timed out waiting for the lock on $Path." }
        }
        return (& $Action)
    }
    finally {
        if ($mutex -and $mutexTaken) { try { $mutex.ReleaseMutex() } catch { } }
        if ($monitorTaken) { [System.Threading.Monitor]::Exit($monitor) }
        if ($mutex) { try { $mutex.Dispose() } catch { } }
    }
}

function Backup-OcCorruptFile {
    # Preserves a file that could not be parsed. Returns $true only when the content is
    # certainly preserved: a caller that would otherwise overwrite the file must not treat a
    # failed backup as "safe to proceed".
    param([string]$Path)
    try {
        if (-not (Test-Path -LiteralPath $Path)) { return $true }
        $target = $Path + '.corrupt-' + (Get-Date).ToString('yyyyMMddHHmmssfff')
        Copy-Item -LiteralPath $Path -Destination $target -Force -ErrorAction Stop
        Write-OcLog -Level 'WARN' -Message "unreadable JSON preserved at $target"
        return $true
    }
    catch {
        Write-OcLog -Level 'ERROR' -Message "could not preserve unreadable JSON at $($Path): $($_.Exception.Message)"
        return $false
    }
}

function Get-OcProjectHash {
    param([string]$Path)
    $normalized = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/').ToLowerInvariant()
    return Get-OcStringHash -Text $normalized -Length 12
}

function Copy-OcLegacyDataDir {
    param([string]$HomeDir, [string]$Target)

    # One-time migration from the old data directory. The old copy is kept as a backup.
    if (-not $HomeDir) { return $false }
    if (Test-Path -LiteralPath $Target) { return $false }
    $legacy = Join-Path $HomeDir '.opencode-ps'
    if (-not (Test-Path -LiteralPath $legacy)) { return $false }

    try {
        Copy-Item -LiteralPath $legacy -Destination $Target -Recurse -Force
        return $true
    }
    catch {
        return $false
    }
}

function Get-OcDataDir {
    if ($script:OcDataDir) { return $script:OcDataDir }
    if ($env:OPENCODE_PS_HOME) {
        $dir = $env:OPENCODE_PS_HOME
    }
    else {
        $homeDir = $HOME
        if (-not $homeDir) { $homeDir = [Environment]::GetFolderPath('UserProfile') }
        $dir = Join-Path $homeDir '.topt'
        [void](Copy-OcLegacyDataDir -HomeDir $homeDir -Target $dir)
    }
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $script:OcDataDir = $dir
    return $dir
}

function Get-OcProjectDataDir {
    param([string]$ProjectRoot)
    $hash = Get-OcProjectHash -Path $ProjectRoot
    $dir = Join-Path (Get-OcDataDir) (Join-Path 'projects' $hash)
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    return $dir
}

function Initialize-OcLogging {
    param([bool]$Enabled, [string]$ProjectRoot)

    $script:OcDebug = $Enabled
    if (-not $Enabled) { return }
    $logDir = Join-Path (Get-OcDataDir) 'logs'
    if (-not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    }
    $name = 'topt-{0}.log' -f (Get-Date).ToString('yyyyMMdd')
    $script:OcLogPath = Join-Path $logDir $name
    Write-OcLog -Level 'INFO' -Message ("session start project={0}" -f $ProjectRoot)
}

function Protect-OcJsonLogFields {
    # Redact the whole value of a credential key even when it contains nested arrays/objects or an
    # escaped key name. Work on JSON fragments inside an error line, not just a complete JSON document.
    # Either quote style counts as a key: a JavaScript-flavoured dump in a tool error uses the same
    # credential names, and treating only the double-quoted form as a key left those values in the log.
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $keyPattern = '["''](?<key>(?:[^"''\\]|\\.)*)["'']\s*:\s*'
    $secretPattern = '^(?:api[_-]?key|apikey|password|passwd|secret|token|access[_-]?token|refresh[_-]?token|authorization|client[_-]?secret|private[_-]?key|x[-_](?:[a-z0-9]+[-_])*api[-_]?key|(?:x[-_])?auth[-_]?token|proxy[-_]authorization|mcp[-_]session[-_]id|cookie|set[-_]cookie|x[-_]subscription[-_]token|ocp[-_]apim[-_]subscription[-_]key)$'
    $builder = New-Object System.Text.StringBuilder
    $cursor = 0
    $headerStart = -1; $headerEnd = -1
    $publicHeaders = @('accept','accept-language','accept-encoding','content-type','user-agent','content-length','content-encoding','date','server','retry-after','cache-control','expires','etag','last-modified','vary','connection','transfer-encoding','x-request-id','request-id','x-correlation-id','correlation-id')
    $keyOptions = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
    foreach ($match in [regex]::Matches($Text, $keyPattern)) {
        if ($match.Index -lt $cursor) { continue }
        $key = $match.Groups['key'].Value
        if ($key.IndexOf('\') -ge 0) {
            try { $key = ('"' + $key + '"') | ConvertFrom-Json -ErrorAction Stop }
            catch { continue }
        }
        $keyName = ([string]$key).ToLowerInvariant()
        $start = $match.Index + $match.Length
        $insideHeaders = ($match.Index -ge $headerStart -and $match.Index -lt $headerEnd)
        $headerMap = (-not $insideHeaders -and $keyName -eq 'headers' -and $start -lt $Text.Length -and $Text[$start] -eq '{')
        $secret = [regex]::IsMatch([string]$key, $secretPattern, $keyOptions)
        if ($insideHeaders -and $keyName -notin $publicHeaders) { $secret = $true }
        if ($keyName -eq 'headers' -and -not $headerMap) { $secret = $true }
        if (-not $secret -and -not $headerMap) { continue }
        $end = $start
        if ($start -lt $Text.Length -and ($Text[$start] -eq '"' -or $Text[$start] -eq "'")) {
            $quote = $Text[$start]
            $end++; $escaped = $false
            while ($end -lt $Text.Length) {
                $character = $Text[$end]; $end++
                if ($escaped) { $escaped = $false; continue }
                if ($character -eq '\') { $escaped = $true; continue }
                if ($character -eq $quote) {
                    # PowerShell-style doubled single quotes and JS-style backslash escapes both
                    # belong to the same value, not to a new unprotected tail.
                    if ($quote -eq "'" -and $end -lt $Text.Length -and $Text[$end] -eq $quote) { $end++; continue }
                    break
                }
            }
        }
        elseif ($start -lt $Text.Length -and ($Text[$start] -eq '[' -or $Text[$start] -eq '{')) {
            $stack = New-Object 'System.Collections.Generic.List[char]'
            $inString = $false; $escaped = $false; $quote = [char]0
            while ($end -lt $Text.Length) {
                $character = $Text[$end]; $end++
                if ($inString) {
                    if ($escaped) { $escaped = $false; continue }
                    if ($character -eq '\') { $escaped = $true; continue }
                    if ($character -eq $quote) {
                        if ($quote -eq "'" -and $end -lt $Text.Length -and $Text[$end] -eq $quote) { $end++; continue }
                        $inString = $false
                    }
                    continue
                }
                if ($character -eq '"' -or $character -eq "'") { $inString = $true; $quote = $character; continue }
                if ($character -eq '[' -or $character -eq '{') { [void]$stack.Add($character); continue }
                if ($character -eq ']' -or $character -eq '}') {
                    $expected = $(if ($character -eq ']') { '[' } else { '{' })
                    if ($stack.Count -eq 0 -or $stack[$stack.Count - 1] -ne $expected) { $end = $Text.Length; break }
                    $stack.RemoveAt($stack.Count - 1)
                    if ($stack.Count -eq 0) { break }
                }
            }
        }
        else {
            while ($end -lt $Text.Length -and $Text[$end] -notmatch '[,;}\]\s]') { $end++ }
        }
        if ($headerMap) { $headerStart = $start; $headerEnd = $end; continue }
        [void]$builder.Append($Text, $cursor, $match.Index - $cursor)
        [void]$builder.Append('"[redacted]":"[redacted]"')
        $cursor = $end
    }
    [void]$builder.Append($Text, $cursor, $Text.Length - $cursor)
    return $builder.ToString()
}

function Protect-OcLogText {
    # Redaction for the log, applied at the single entry point (Write-OcLog) instead of only where a
    # caller remembered to redact. Tool arguments were covered, but exception messages, MCP output and
    # HTTP errors were still written verbatim, so a failing call could persist a token (R03).
    #
    # Deliberately its own function rather than Protect-OcDiagnosticText: that one also strips
    # backticks and pipes because it formats markdown tables, which would mangle a logged PowerShell
    # command. Credential values are collected through a guarded call because Util is loaded before
    # the configuration layer, and the value list is only needed when a line is actually written.
    param([string]$Text, [int]$Limit = 600, [switch]$SkipConfiguredSecrets)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $safe = [string]$Text

    try {
        if (-not $SkipConfiguredSecrets -and (Get-Command Get-OcLogRedactionSecrets -ErrorAction SilentlyContinue)) {
            foreach ($secret in @(Get-OcLogRedactionSecrets)) {
                if (-not [string]::IsNullOrEmpty([string]$secret)) { $safe = $safe.Replace([string]$secret, '[redacted]') }
            }
        }
    }
    catch { }

    # HTTP credential header values can include spaces or semicolons (Basic / Cookie).
    # The two Authorization headers keep their scheme word - "authorization: Bearer [redacted]" is
    # how this log has always read, and the scheme is not the secret - while the rest are replaced
    # whole, which deliberately prefers privacy over extra prose.
    $safe = [regex]::Replace($safe, '(?im)(\b(?:authorization|proxy[-_]authorization)\s*:\s*(?:(?:basic|bearer|digest|negotiate|token|apikey)\s*)?)[^\r\n]*', '$1[redacted]', [Text.RegularExpressions.RegexOptions]::CultureInvariant)
    $safe = [regex]::Replace($safe, '(?im)(\b(?:x[-_](?:[a-z0-9]+[-_])*api[-_]?key|(?:x[-_])?auth[-_]?token|mcp[-_]session[-_]id|x[-_]subscription[-_]token|ocp[-_]apim[-_]subscription[-_]key|cookie|set[-_]cookie)\s*:\s*)[^\r\n]*', '$1[redacted]', [Text.RegularExpressions.RegexOptions]::CultureInvariant)
    $safe = [regex]::Replace($safe, '(?i)\bBearer\s+\S+', 'Bearer [redacted]')
    $safe = [regex]::Replace($safe, '\b(?:sk-[A-Za-z0-9_-]{6,}|gh[pousr]_[A-Za-z0-9_]{8,}|eyJ[A-Za-z0-9_-]{12,}\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)?)', '[redacted]')
    # The value patterns below are escape aware: `[^"]*` stopped at a backslash-escaped quote, so
    # {"token":"prefix\"SECRET_TAIL"} kept everything after the escaped quote in the log (D02).
    # `(?:[^"\\]|\\.)*` is a whole JSON string, escapes included.
    $quoted = '"(?:[^"\\]|\\.)*"'
    $singleQuoted = "'(?:[^'\\]|\\.|'')*'"
    $secretKey = '(?:api[_-]?key|apikey|password|passwd|secret|token|access[_-]?token|refresh[_-]?token|authorization|client[_-]?secret|private[_-]?key)'
    # JSON-shaped credentials: {"token":"opaque-value"} is not a `name: value` pair in the text sense,
    # so the assignment pattern below never reached it and an unknown opaque value stayed in the log
    # (T11). The value may also be a number, a literal, an array or a flat object - an array of secrets
    # used to be left completely untouched (D02), and over-redacting a log value costs nothing.
    $safe = Protect-OcJsonLogFields -Text $safe
    # A quoted value may contain spaces, and may contain escaped quotes; the old pattern stopped at the
    # first space or escaped quote, so password="correct horse battery staple" - and any value with a
    # \" in it - kept everything after that point (T11/D02).
    $safe = [regex]::Replace($safe, ('(?i)((?:api[_-]?key|apikey|password|passwd|secret|token)\s*[:=]\s*)(?:' + $quoted + '|' + $singleQuoted + '|[^,;\s]+)'), '$1[redacted]')
    # One log line per record, and a huge value (an MCP error body, a stack trace) is capped.
    $safe = $safe -replace '[\r\n]+', ' '
    if ($Limit -gt 0 -and $safe.Length -gt $Limit) { $safe = $safe.Substring(0, $Limit) + '...' }
    return $safe
}

function Write-OcLog {
    param([string]$Level, [string]$Message)
    if (-not $script:OcDebug -or -not $script:OcLogPath) { return }
    try {
        $line = '{0} [{1}] {2}{3}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff'), $Level, (Protect-OcLogText -Text $Message), [Environment]::NewLine
        [System.IO.File]::AppendAllText($script:OcLogPath, $line, (New-Object System.Text.UTF8Encoding($false)))
    }
    catch {
        # Logging must never break the agent.
    }
}

function Start-OcBoundedDrain {
    # Drains a stream that must be consumed but never accumulated: a redirected pipe fills up and
    # blocks the writer, while ReadToEnd keeps everything in memory, so this reads fixed chunks in a
    # small runspace and keeps only the last $MaxChars characters (plus a truncation flag) for
    # diagnostics. Returns a drain object that Close-OcBoundedDrain disposes.
    param($Reader, [int]$MaxChars = 8192, [int]$MaxLineChars = 8192)

    $sink = [hashtable]::Synchronized(@{ Text = ''; Truncated = $false })
    $drain = [powershell]::Create()
    [void]$drain.AddScript({
            param($Source, $Target, $KeepChars, $LineChars)
            $buffer = [char[]]::new(4096)
            $line = New-Object System.Text.StringBuilder
            $overlong = $false
            while ($true) {
                $count = 0
                try { $count = $Source.Read($buffer, 0, $buffer.Length) } catch { break }
                if ($count -le 0) { break }
                for ($index = 0; $index -lt $count; $index++) {
                    $character = $buffer[$index]
                    if ($character -eq "`n") {
                        $text = $line.ToString()
                        [void]$line.Clear()
                        if ($text.EndsWith("`r")) { $text = $text.Substring(0, $text.Length - 1) }
                        if ($overlong) { $text += ' ...[line truncated]'; $overlong = $false }
                        $all = [string]$Target.Text + $text + "`n"
                        if ($all.Length -gt $KeepChars) { $all = $all.Substring($all.Length - $KeepChars); $Target.Truncated = $true }
                        $Target.Text = $all
                    }
                    elseif ($line.Length -ge $LineChars) {
                        $overlong = $true
                    }
                    else {
                        [void]$line.Append($character)
                    }
                }
            }
            # The last, unterminated line is flushed after all: an error message that never wrote a
            # newline is exactly the diagnostic this keeps for, and dropping it made the tail lie.
            if ($line.Length -gt 0) {
                $text = $line.ToString()
                [void]$line.Clear()
                if ($overlong) { $text += ' ...[line truncated]' }
                $all = [string]$Target.Text + $text
                if ($all.Length -gt $KeepChars) { $all = $all.Substring($all.Length - $KeepChars); $Target.Truncated = $true }
                $Target.Text = $all
            }
        }).AddArgument($Reader).AddArgument($sink).AddArgument([Math]::Max(1024, $MaxChars)).AddArgument([Math]::Max(256, $MaxLineChars))

    $handle = $null
    $started = $false
    try {
        $handle = $drain.BeginInvoke()
        $started = $true
    }
    catch { $started = $false }
    if (-not $started) {
        # A drain that never started still has to be disposed here, or the runspace leaks (the caller
        # only ever sees the object it was handed).
        try { $drain.Dispose() } catch { }
        return @{ PowerShell = $null; Handle = $null; Sink = $sink; Started = $false; Reader = $Reader }
    }
    # The reader is kept so Close can dispose it: that is what actually unblocks a read that is waiting
    # on a pipe whose writer is still holding it open (D01).
    return @{ PowerShell = $drain; Handle = $handle; Sink = $sink; Started = $true; Reader = $Reader }
}

function Close-OcBoundedDrain {
    # Disposes a bounded drain without ever waiting indefinitely: the pipeline is waited for with a
    # deadline, stopped if it is still blocked (its reader cannot return while the writer still holds
    # the pipe), and EndInvoke is only called once the handle actually completed - EndInvoke on an
    # unfinished handle, or Task.Result, would block with no bound at all (T05/T08).
    param($Drain, [int]$WaitMs = 2000)

    if ($null -eq $Drain) { return }
    $powerShell = $Drain.PowerShell
    if (-not $powerShell) { return }

    $completed = $false
    if ($Drain.Handle) {
        try { $completed = $Drain.Handle.AsyncWaitHandle.WaitOne([Math]::Max(1, $WaitMs)) } catch { $completed = $false }
        if (-not $completed) {
            # Disposing the reader is what ends a read that is blocked on a pipe the writer still holds
            # open: the read throws instead of waiting for data that never comes, the drain script's own
            # catch ends it, and the handle completes. Waiting on Stop() alone was not a bound - Stop
            # runs inside PowerShell and can itself wait without a deadline (D01).
            try { if ($Drain.Reader) { $Drain.Reader.Dispose() } } catch { }
            try { $completed = $Drain.Handle.AsyncWaitHandle.WaitOne(2000) } catch { $completed = $false }
        }
        if (-not $completed) {
            # Last resort: ask the pipeline to stop, then give it a bounded moment to unwind. Nothing
            # here waits without a deadline.
            try { $powerShell.Stop() } catch { }
            try { $completed = $Drain.Handle.AsyncWaitHandle.WaitOne(1000) } catch { $completed = $false }
        }
        if ($completed) { try { [void]$powerShell.EndInvoke($Drain.Handle) } catch { } }
    }
    try { if ($Drain.Reader) { $Drain.Reader.Dispose() } } catch { }
    try { $powerShell.Dispose() } catch { }
    $Drain.PowerShell = $null
    $Drain.Handle = $null
    $Drain.Reader = $null
}

function Get-OcBoundedDrainText {
    param($Drain)

    if ($null -eq $Drain -or -not $Drain.Sink) { return '' }
    $text = ''
    try { $text = [string]$Drain.Sink.Text } catch { $text = '' }
    if ($text -and $Drain.Sink.Truncated) { return ('...[truncated] ' + $text) }
    return $text
}

function ConvertTo-OcProcessTime {
    # CIM hands back a DateTime on PS 7 and a DMTF string on 5.1; $null when it cannot be read. The
    # result is always local wall-clock time, which is the frame every caller compares in.
    param($Value)

    if ($null -eq $Value) { return $null }
    $time = $null
    try {
        if ($Value -is [datetime]) { $time = $Value }
        else {
            try { $time = [System.Management.ManagementDateTimeConverter]::ToDateTime([string]$Value) }
            catch { try { $time = [datetime]$Value } catch { $time = $null } }
        }
    }
    catch { $time = $null }
    if ($null -eq $time) { return $null }
    # Normalized to local wall-clock exactly once: a UTC value is converted, and a value with no kind is
    # taken to be the wall-clock time it looks like. Calling ToLocalTime() on the latter shifted it by the
    # machine's offset again, because the DMTF converter has already applied the offset the string itself
    # carries and handed back wall-clock time - so a Windows PowerShell 5.1 machine with a string-shaped
    # creation time compared times hours apart and could not claim its own descendants (T07).
    try {
        if ($time.Kind -eq [System.DateTimeKind]::Utc) { $time = $time.ToLocalTime() }
        elseif ($time.Kind -eq [System.DateTimeKind]::Unspecified) { $time = [datetime]::SpecifyKind($time, [System.DateTimeKind]::Local) }
    }
    catch { }
    return $time
}

function Get-OcProcessLifetime {
    # The window a process actually existed in. Read before the object is disposed, and $null when it
    # cannot be read: a cleanup that cannot prove ownership must not kill anything (T07).
    #
    # A process that is still running has no exit time yet, so its window ends "now" - an exit time
    # that cannot be read because there is none is not the same as an unreadable identity, and treating
    # the two alike made a live tree's own descendants unprovable.
    param($Process)

    $start = $null
    $end = $null
    try { $start = ConvertTo-OcProcessTime -Value $Process.StartTime } catch { $start = $null }
    try { $end = ConvertTo-OcProcessTime -Value $Process.ExitTime } catch { $end = $null }
    if ($null -eq $end) {
        $running = $false
        try { $running = -not $Process.HasExited } catch { $running = $false }
        if ($running) { $end = (Get-Date) }
    }
    return @{ Start = $start; End = $end }
}

function Select-OcOwnedProcesses {
    # The ownership rule on its own, as a pure function of the candidate list and the root's lifetime,
    # so it can be tested with synthetic entries (a recycled pid's children) instead of by killing real
    # processes. A candidate belongs to the root only when its creation time is *inside* the interval
    # the root existed; a time that cannot be read is not owned, because unprovable ownership must
    # never be settled by stopping a process (T07).
    param($Children, $WindowStart, $WindowEnd)

    $owned = @()
    $from = $null
    $to = $null
    # Both sides of the comparison go through the same normalizer, so a caller that hands in a UTC or
    # unspecified window still compares like-for-like with the candidates' times (which are localized
    # here) instead of silently agreeing on nothing.
    try { if ($WindowStart) { $from = ConvertTo-OcProcessTime -Value $WindowStart } } catch { $from = $null }
    try { if ($WindowEnd) { $to = ConvertTo-OcProcessTime -Value $WindowEnd } } catch { $to = $null }
    if (-not $from -or -not $to) { return $owned }
    # A small grace only around the root's own boundaries (scheduling jitter), never an open-ended
    # lower bound.
    $from = $from.AddSeconds(-2)
    $to = $to.AddSeconds(2)

    foreach ($child in @($Children)) {
        if (-not $child -or -not $child.ProcessId) { continue }
        $created = ConvertTo-OcProcessTime -Value $child.CreationDate
        if (-not $created) { continue }
        if ($created -lt $from -or $created -gt $to) { continue }
        $name = ''
        try { $name = [System.IO.Path]::GetFileNameWithoutExtension([string]$child.Name) } catch { $name = '' }
        $owned += @{ id = [int]$child.ProcessId; name = $name }
    }
    return $owned
}

function Stop-OcProcessTree {
    # Stops a process and its descendants. MCP servers are usually started through a
    # wrapper (cmd /c npx.cmd ...), so killing only the wrapper would leave the real
    # server (node.exe) running as an orphan.
    #
    # The root is validated before its children are touched: the process may already be
    # gone and Windows may have recycled its id, and in that case the "children" belong
    # to an unrelated program which must not be killed.
    #
    # The same rule has to hold one level down as well, which the walk did not do before (T07):
    # Windows keeps the recorded parent id of a process whose parent has already exited, so
    # querying *this* id's children also returns the system's own processes - csrss, winlogon and
    # dwm all record the (long dead, since recycled) session manager id - and the previous code
    # then tried to stop them. Only candidates created inside the root's own lifetime are its
    # children.
    param([int]$ProcessId, [string]$ExpectedName = '')

    if ($ProcessId -le 0) { return }

    $process = $null
    try { $process = Get-Process -Id $ProcessId -ErrorAction Stop }
    catch { return }
    if ($ExpectedName -and $process.ProcessName -ne $ExpectedName) { return }

    # Read while the object is still usable: a candidate outside this interval belongs to whatever
    # holds the id now. With no readable window nothing below the root can be proven to belong to it,
    # so only the root itself is stopped.
    $lifetime = $null
    try { $lifetime = Get-OcProcessLifetime -Process $process } catch { $lifetime = $null }
    if ($lifetime -and $lifetime.Start -and $lifetime.End) {
        $children = @()
        try {
            $children = @(Get-CimInstance Win32_Process -Filter ("ParentProcessId = " + $ProcessId) -ErrorAction SilentlyContinue)
        }
        catch { }
        $owned = @()
        try { $owned = @(Select-OcOwnedProcesses -Children $children -WindowStart $lifetime.Start -WindowEnd $lifetime.End) } catch { $owned = @() }
        foreach ($child in $owned) {
            if ($child -and $child.id) { Stop-OcProcessTree -ProcessId ([int]$child.id) }
        }
    }
    try { Stop-Process -Id $ProcessId -Force } catch { }
}

function ConvertTo-OcArray {
    # Returns items as a plain array whatever the source is. Neither idiom works for
    # every input: @() on a generic List throws "Argument types do not match" on both
    # engines, while a plain array has no ToArray() method at all.
    param($Items)

    if ($null -eq $Items) { return @() }
    if ($Items -is [object[]]) { return $Items }
    try {
        if ($Items.GetType().GetMethod('ToArray', [Type[]]@())) { return [object[]]$Items.ToArray() }
    }
    catch { }
    $buffer = New-Object System.Collections.Generic.List[object]
    foreach ($item in $Items) { [void]$buffer.Add($item) }
    return $buffer.ToArray()
}

function Invoke-OcNativeCapture {
    # Runs a native command and returns stdout and stderr as strings. A native
    # command's stderr becomes an error record, which aborts the whole call while
    # $ErrorActionPreference is 'Stop' (a git warning is not a failed tool), so
    # relax it for the duration and restore it afterwards.
    param([string]$FilePath, [object[]]$Arguments)

    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        return @(& $FilePath @Arguments 2>&1 | ForEach-Object { [string]$_ })
    }
    finally {
        $ErrorActionPreference = $previous
    }
}

function Write-OcLogOnce {
    <#
        Log a message at most once per key and per process. Used for failures that
        would otherwise repeat on every poll or keystroke, so the first occurrence
        is visible in the log without flooding it.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [string]$Level = 'WARN',
        [Parameter(Mandatory = $true)][string]$Message
    )

    if ($script:OcLogOnceKeys.ContainsKey($Key)) { return }
    $script:OcLogOnceKeys[$Key] = $true
    Write-OcLog -Level $Level -Message $Message
}

function Read-OcTextFile {
    param([string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $encoding = $null
    $offset = 0
    $hasBom = $false

    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $encoding = [System.Text.UTF8Encoding]::new($true)
        $offset = 3
        $hasBom = $true
    }
    # UTF-32 first: its little endian BOM starts with FF FE, which the UTF-16 branch below
    # would otherwise swallow, decoding the file as NUL/character pairs (Binary detection
    # accepts these BOMs as text, so they must be decoded correctly rather than garbled).
    elseif ($bytes.Length -ge 4 -and $bytes[0] -eq 0x00 -and $bytes[1] -eq 0x00 -and $bytes[2] -eq 0xFE -and $bytes[3] -eq 0xFF) {
        $encoding = New-Object System.Text.UTF32Encoding($true, $true)
        $offset = 4
        $hasBom = $true
    }
    elseif ($bytes.Length -ge 4 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE -and $bytes[2] -eq 0x00 -and $bytes[3] -eq 0x00) {
        $encoding = New-Object System.Text.UTF32Encoding($false, $true)
        $offset = 4
        $hasBom = $true
    }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $encoding = [System.Text.Encoding]::Unicode
        $offset = 2
        $hasBom = $true
    }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $encoding = [System.Text.Encoding]::BigEndianUnicode
        $offset = 2
        $hasBom = $true
    }
    else {
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        try {
            $null = $strict.GetString($bytes)
            $encoding = [System.Text.UTF8Encoding]::new($false)
        }
        catch {
            try {
                $encoding = [System.Text.Encoding]::GetEncoding(936)
            }
            catch {
                $encoding = [System.Text.Encoding]::Default
            }
        }
    }

    $text = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
    if ($text.Contains("`r`n")) { $newLine = "`r`n" } else { $newLine = "`n" }

    return @{
        Text       = $text
        Encoding   = $encoding
        HasBom     = $hasBom
        NewLine    = $newLine
        ByteLength = $bytes.Length
    }
}

function Write-OcTextFile {
    param(
        [string]$Path,
        [string]$Text,
        $Encoding = $null,
        [bool]$HasBom = $false
    )

    $parent = [System.IO.Path]::GetDirectoryName($Path)
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }

    if ($null -eq $Encoding) {
        # No explicit encoding, so -HasBom decides. A plain UTF8Encoding($false) has no
        # preamble and silently ignored -HasBom $true, which the parameter promises to honour.
        $Encoding = [System.Text.UTF8Encoding]::new([bool]$HasBom)
    }

    $bytes = $Encoding.GetBytes($Text)
    if ($HasBom) {
        $preamble = $Encoding.GetPreamble()
        if ($preamble.Length -eq 0) {
            # An explicit encoding without a preamble was combined with -HasBom $true: say so
            # instead of writing a file that is not the BOM-prefixed one the caller asked for.
            throw 'HasBom was requested but the supplied encoding has no byte-order mark.'
        }
        $combined = New-Object byte[] ($preamble.Length + $bytes.Length)
        [Array]::Copy($preamble, 0, $combined, 0, $preamble.Length)
        [Array]::Copy($bytes, 0, $combined, $preamble.Length, $bytes.Length)
        $bytes = $combined
    }
    [System.IO.File]::WriteAllBytes($Path, $bytes)
}

function Write-OcTextFileAtomic {
    # Writes the file through a temporary neighbour and then replaces the target, so a
    # failure can never leave a half written file behind. Used by the multi-file patch
    # commit step, where the set still is not a filesystem transaction but each single
    # file is never truncated in place.
    param(
        [string]$Path,
        [string]$Text,
        $Encoding = $null,
        [bool]$HasBom = $false
    )

    if ($null -eq $Encoding) { $Encoding = [System.Text.UTF8Encoding]::new([bool]$HasBom) }

    $directory = [System.IO.Path]::GetDirectoryName($Path)
    if (-not $directory) { $directory = '.' }
    if (-not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }

    $tempName = [System.IO.Path]::GetFileName($Path) + '.topt-' + (Get-OcRandomId -Length 6) + '.tmp'
    $tempPath = Join-Path $directory $tempName
    $backupPath = Join-Path $directory ($tempName + '.bak')
    try {
        Write-OcTextFile -Path $tempPath -Text $Text -Encoding $Encoding -HasBom $HasBom

        if (Test-Path -LiteralPath $Path) {
            # Replace keeps the target intact until the new content is in place. The
            # backup argument must be a real path: passing $null throws "path is not of
            # a legal form" on Windows PowerShell. The retry covers a transient sharing
            # violation (an indexer or antivirus holding the file for a moment).
            $attempt = 0
            while ($true) {
                try {
                    [System.IO.File]::Replace($tempPath, $Path, $backupPath)
                    break
                }
                catch {
                    if (Test-Path -LiteralPath $backupPath) {
                        # A retry after a partially applied replace: keep the newest state.
                        try { [System.IO.File]::Delete($backupPath) } catch { }
                    }
                    $attempt++
                    if ($attempt -ge 3 -or -not (Test-Path -LiteralPath $tempPath)) { throw }
                    Start-Sleep -Milliseconds 150
                }
            }
        }
        else {
            [System.IO.File]::Move($tempPath, $Path)
        }
    }
    finally {
        # A failed replace can leave a handle on the temp (or its backup) for a moment, so the
        # cleanup retries briefly: leaving the file behind would make the next write see a
        # stray neighbour, and a caller that scans the directory would report it as debris.
        foreach ($leftover in @($tempPath, $backupPath)) {
            for ($attempt = 0; $attempt -lt 3; $attempt++) {
                if (-not (Test-Path -LiteralPath $leftover)) { break }
                try { Remove-Item -LiteralPath $leftover -Force -ErrorAction Stop }
                catch { Start-Sleep -Milliseconds 50 }
            }
        }
    }
}

function Test-OcBinaryFile {
    param([string]$Path)

    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $buffer = New-Object byte[] 8192
        $read = $stream.Read($buffer, 0, $buffer.Length)

        # A UTF-16/UTF-32 BOM means text, even though the bytes contain NUL: without
        # this check every UTF-16 file was refused as binary.
        if ($read -ge 2) {
            if (($buffer[0] -eq 0xFF -and $buffer[1] -eq 0xFE) -or ($buffer[0] -eq 0xFE -and $buffer[1] -eq 0xFF)) { return $false }
            if ($read -ge 4 -and $buffer[0] -eq 0x00 -and $buffer[1] -eq 0x00 -and $buffer[2] -eq 0xFE -and $buffer[3] -eq 0xFF) { return $false }
        }

        for ($index = 0; $index -lt $read; $index++) {
            if ($buffer[$index] -eq 0) { return $true }
        }
    }
    finally {
        $stream.Dispose()
    }
    return $false
}

function Get-OcTokenEstimate {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return 0 }
    $ascii = 0
    $nonAscii = 0
    foreach ($character in $Text.ToCharArray()) {
        if ([int]$character -lt 128) { $ascii++ } else { $nonAscii++ }
    }
    return [int][Math]::Ceiling(($ascii / 4.0) + $nonAscii)
}

function Get-OcMessagesTokens {
    param($Messages)
    $total = 0
    foreach ($message in @($Messages)) {
        if ($null -eq $message) { continue }
        $total += 4
        if ($message.content) {
            $total += Get-OcTokenEstimate -Text ([string]$message.content)
        }
        if ($message.tool_calls) {
            $total += Get-OcTokenEstimate -Text (ConvertTo-OcJson -InputObject $message.tool_calls)
        }
    }
    return $total
}

function Limit-OcText {
    param(
        [string]$Text,
        [int]$MaxLength = 50000,
        [int]$MaxLines = 2000
    )

    if ($null -eq $Text) { return '' }
    $originalLength = $Text.Length
    $originalLines = @($Text -split "`r?`n").Count
    $truncated = $false
    if ($MaxLength -gt 0 -and $Text.Length -gt $MaxLength) {
        $Text = $Text.Substring(0, $MaxLength)
        $truncated = $true
    }

    $lines = @($Text -split "`r?`n")
    if ($MaxLines -gt 0 -and $lines.Count -gt $MaxLines) {
        $lines = $lines[0..($MaxLines - 1)]
        $truncated = $true
    }

    $output = ($lines -join "`n")
    if ($truncated) {
        $output += "`n[output truncated: kept $($output.Length) of $originalLength characters, $($lines.Count) of $originalLines lines]"
    }
    return $output
}

# A PS 5.1 script that casts a byte array with "[string]$r.Content" turns the
# bytes into space separated decimals ("68 65 84 65" for "HEAD"). That is not
# text, but nothing downstream can tell it apart from a real result, so the
# model keeps reasoning over megabytes of numbers. Detect the shape and say so.
function Get-OcOutputHint {
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text) -or $Text.Length -lt 200) { return $null }

    $sample = $Text
    if ($sample.Length -gt 4000) { $sample = $sample.Substring(0, 4000) }
    $tokens = @($sample -split '[\s,;]+')
    $total = 0
    $numeric = 0
    foreach ($token in $tokens) {
        if (-not $token) { continue }
        $total++
        if ($token -match '^\d{1,3}$') { $numeric++ }
    }
    if ($total -lt 100) { return $null }
    if (($numeric / $total) -lt 0.9) { return $null }

    return '[hint: this result is a byte array printed as decimal numbers (68 65 84 65 is "HEAD"), not text, so do not reason over it. Decode it instead of casting: [System.Text.Encoding]::UTF8.GetString($bytes), or use $response.RawContentStream, or save to a file with -OutFile and read it back.]'
}

function Get-OcLineDiff {
    param(
        [string]$OldText,
        [string]$NewText,
        [int]$MaxLines = 200
    )

    $oldLines = @()
    if ($null -ne $OldText) { $oldLines = @($OldText -split "`r?`n") }
    $newLines = @()
    if ($null -ne $NewText) { $newLines = @($NewText -split "`r?`n") }

    $prefix = 0
    while ($prefix -lt $oldLines.Count -and $prefix -lt $newLines.Count -and $oldLines[$prefix] -ceq $newLines[$prefix]) {
        $prefix++
    }

    $suffix = 0
    while ($suffix -lt ($oldLines.Count - $prefix) -and
        $suffix -lt ($newLines.Count - $prefix) -and
        $oldLines[$oldLines.Count - 1 - $suffix] -ceq $newLines[$newLines.Count - 1 - $suffix]) {
        $suffix++
    }

    $result = New-Object System.Collections.Generic.List[object]

    $contextStart = [Math]::Max(0, $prefix - 2)
    for ($index = $contextStart; $index -lt $prefix; $index++) {
        [void]$result.Add(@{ Type = ' '; Text = $oldLines[$index] })
    }

    for ($index = $prefix; $index -lt ($oldLines.Count - $suffix); $index++) {
        [void]$result.Add(@{ Type = '-'; Text = $oldLines[$index] })
    }
    for ($index = $prefix; $index -lt ($newLines.Count - $suffix); $index++) {
        [void]$result.Add(@{ Type = '+'; Text = $newLines[$index] })
    }

    $contextEnd = [Math]::Min($oldLines.Count, ($oldLines.Count - $suffix) + 2)
    for ($index = ($oldLines.Count - $suffix); $index -lt $contextEnd; $index++) {
        [void]$result.Add(@{ Type = ' '; Text = $oldLines[$index] })
    }

    if ($result.Count -gt $MaxLines) {
        $trimmed = $result.GetRange(0, $MaxLines)
        [void]$trimmed.Add(@{ Type = '...'; Text = 'diff truncated' })
        return $trimmed.ToArray()
    }
    return $result.ToArray()
}

function Get-OcStringOccurrences {
    param([string]$Text, [string]$Needle)

    if ([string]::IsNullOrEmpty($Needle)) {
        throw 'The search string must not be empty.'
    }

    $count = 0
    $lines = New-Object System.Collections.Generic.List[int]
    $position = 0
    while ($true) {
        $found = $Text.IndexOf($Needle, $position, [System.StringComparison]::Ordinal)
        if ($found -lt 0) { break }
        $count++
        $lineNumber = ($Text.Substring(0, $found) -split "`n").Count
        [void]$lines.Add($lineNumber)
        $position = $found + [Math]::Max(1, $Needle.Length)
    }
    return @{ Count = $count; Lines = $lines.ToArray() }
}

function ConvertTo-OcGlobRegex {
    param([string]$Pattern)

    $normalized = $Pattern.Replace('\', '/')
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('^')

    for ($index = 0; $index -lt $normalized.Length; $index++) {
        $character = $normalized[$index]
        if ($character -eq '*' -and $index + 1 -lt $normalized.Length -and $normalized[$index + 1] -eq '*') {
            if ($index + 2 -lt $normalized.Length -and $normalized[$index + 2] -eq '/') {
                [void]$builder.Append('(?:.*/)?')
                $index += 2
            }
            else {
                [void]$builder.Append('.*')
                $index++
            }
        }
        elseif ($character -eq '*') {
            [void]$builder.Append('[^/]*')
        }
        elseif ($character -eq '?') {
            [void]$builder.Append('[^/]')
        }
        else {
            [void]$builder.Append([regex]::Escape([string]$character))
        }
    }

    [void]$builder.Append('$')
    return $builder.ToString()
}

function Test-OcGlob {
    param([string]$Text, [string]$Pattern)
    $regex = ConvertTo-OcGlobRegex -Pattern $Pattern
    return [regex]::IsMatch($Text.Replace('\', '/'), $regex, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
}

function Test-OcWildcard {
    param([string]$Text, [string]$Pattern)
    if ([string]::IsNullOrEmpty($Pattern)) { return $false }
    return $Text -like $Pattern
}

function ConvertTo-OcArgString {
    param([string]$Argument)

    if ($null -eq $Argument) { return '""' }
    if ($Argument -eq '') { return '""' }
    if ($Argument -notmatch '[\s"]') { return $Argument }

    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('"')
    $backslashes = 0
    foreach ($character in $Argument.ToCharArray()) {
        if ($character -eq '\') {
            $backslashes++
            continue
        }
        if ($character -eq '"') {
            [void]$builder.Append('\' * ($backslashes * 2 + 1))
            [void]$builder.Append('"')
            $backslashes = 0
            continue
        }
        if ($backslashes -gt 0) {
            [void]$builder.Append('\' * $backslashes)
            $backslashes = 0
        }
        [void]$builder.Append($character)
    }
    if ($backslashes -gt 0) {
        [void]$builder.Append('\' * ($backslashes * 2))
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function ConvertTo-OcCmdArgument {
    param([string]$Argument)

    # ConvertTo-OcArgString produces a native argv, which is not what a .cmd or .bat needs:
    # cmd.exe parses the /c string itself, so without quoting an argument containing & | < >
    # is interpreted as a command separator or a redirection instead of reaching the script.
    # Inside double quotes cmd treats those characters literally, but % is still expanded
    # (and ! with delayed expansion) and neither ^ nor doubling makes it literal in a /c
    # string, so a value containing it is refused rather than silently altered.
    if ($null -eq $Argument) { return '""' }
    if ($Argument -match '[%"]' -or $Argument -match '[\x00-\x1f]') {
        throw ("the value '" + $Argument + "' contains a character (% or `") that cmd.exe would reinterpret; point the MCP server at its own executable instead of a .cmd or .bat wrapper")
    }
    if ($Argument -eq '' -or $Argument -match '[\s&|<>^()]') { return '"' + $Argument + '"' }
    return $Argument
}

function Join-OcCmdCommandLine {
    param([string]$Executable, [string[]]$Arguments)

    # A command line for `cmd.exe /s /d /c`. /s makes cmd strip exactly the outer pair of
    # quotes of the /c string, so the first and last quote are ours and everything between
    # them reaches cmd unmodified (this is the form the .NET runtime uses to launch a .cmd).
    # /d skips AutoRun, so a registry AutoRun entry cannot inject a command into the start.
    $parts = @('"' + $Executable + '"')
    foreach ($argument in @($Arguments)) {
        $parts += (ConvertTo-OcCmdArgument -Argument ([string]$argument))
    }
    return '/s /d /c "' + ($parts -join ' ') + '"'
}

function Get-OcTextFingerprint {
    # A short, non-reversible fingerprint of a value, for cache and identity keys: the key has to
    # change when the value does, but a key that is logged or shown must never hold the value
    # itself (a credential would otherwise end up in a cache key).
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text))
        return ([System.BitConverter]::ToString($bytes) -replace '-', '').Substring(0, 16)
    }
    finally {
        $sha.Dispose()
    }
}

function Expand-OcEnvTemplate {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return $Value }
    return [regex]::Replace($Value, '\{env:([A-Za-z_][A-Za-z0-9_]*)\}', {
            param($match)
            $name = $match.Groups[1].Value
            $resolved = [Environment]::GetEnvironmentVariable($name)
            if ($null -eq $resolved) { return '' }
            return $resolved
        })
}

function Test-OcCommand {
    param([string]$Name)
    return [bool](Get-Command -Name $Name -ErrorAction SilentlyContinue)
}

function Get-OcGitSummary {
    param([string]$Cwd)

    if (-not (Test-OcCommand 'git')) { return $null }
    try {
        $branch = (& git -C $Cwd rev-parse --abbrev-ref HEAD 2>$null | Select-Object -First 1)
        if (-not $branch) { return $null }
        $changes = @(& git -C $Cwd status --porcelain 2>$null)
        $summary = "branch=$branch"
        if ($changes.Count -gt 0) {
            $summary += "; changes=$($changes.Count) files"
        }
        else {
            $summary += '; clean'
        }
        return $summary
    }
    catch {
        return $null
    }
}

function Format-OcBytes {
    param([long]$Bytes)
    if ($Bytes -lt 1024) { return "$Bytes B" }
    if ($Bytes -lt 1048576) { return ('{0:N1} KB' -f ($Bytes / 1024.0)) }
    return ('{0:N1} MB' -f ($Bytes / 1048576.0))
}

function Format-OcDuration {
    param([double]$Seconds)
    if ($Seconds -lt 1) { return ('{0:N0} ms' -f ($Seconds * 1000)) }
    if ($Seconds -lt 60) { return ('{0:N1}s' -f $Seconds) }
    $minutes = [Math]::Floor($Seconds / 60)
    $rest = $Seconds - ($minutes * 60)
    return ('{0}m {1:N0}s' -f $minutes, $rest)
}

function Format-OcToolArgs {
    param([string]$Name, $Arguments)

    if ($null -eq $Arguments) { return '' }
    switch ($Name) {
        'read' { return [string]$Arguments.path }
        'write' { return [string]$Arguments.path }
        'edit' { return [string]$Arguments.path }
        'bash' { return [string]$Arguments.command }
        'grep' { return ('{0} in {1}' -f $Arguments.pattern, $(if ($Arguments.path) { $Arguments.path } else { '.' })) }
        'glob' { return [string]$Arguments.pattern }
        'list' { return [string]$Arguments.path }
        'webfetch' { return [string]$Arguments.url }
        'task' { return [string]$Arguments.description }
        'skill' { return [string]$Arguments.name }
        'memory' { return ('{0} {1}' -f $Arguments.action, $(if ($Arguments.title) { $Arguments.title } else { $Arguments.query })) }
        default {
            if ($Arguments -is [System.Collections.IDictionary]) {
                $pairs = @()
                foreach ($key in (Get-OcDictionaryKeys -Dictionary $Arguments)) {
                    $value = [string]$Arguments[$key]
                    if ($value.Length -gt 40) { $value = $value.Substring(0, 40) + '...' }
                    $pairs += "$key=$value"
                }
                return ($pairs -join ', ')
            }
            return ''
        }
    }
}

function Get-OcTerminalWidth {
    try {
        $width = $Host.UI.RawUI.WindowSize.Width
        if ($width -lt 40) { return 80 }
        if ($width -gt 200) { return 200 }
        return $width
    }
    catch {
        return 100
    }
}

function Get-OcTempPath {
    param([string]$Name = 'topt')
    $base = [System.IO.Path]::GetTempPath()
    $dir = Join-Path $base $Name
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    return $dir
}

function Get-OcFileLineCount {
    # Streamed in fixed chunks and decoded, not counted as raw bytes (R06/T09). The byte scan was
    # constant-memory but it broke the decoding contract: a UTF-16LE file is mostly NUL bytes, so every
    # terminator counted twice and the trailing NUL added a phantom line, and a file holding only a
    # BOM counted as one line instead of zero. A StreamReader detects the BOM and decodes to characters,
    # and counting characters in a fixed buffer neither allocates a line (which ReadLine would) nor the
    # whole file (which ReadAllLines would).
    #
    # The scan itself happens inside .NET string operations rather than in a per-character PowerShell
    # loop. That loop produced the right answer but not the promised memory profile: 20 M interpreted
    # iterations moved about 1.8 GB of transient objects, and on a CI runner the working set grew by
    # 76 MB for a 20 MB file - more than the whole-line allocation this is supposed to avoid, which is
    # how the memory assertion caught it. A cached regex over each 8 KB chunk allocates only what the
    # chunk needs.
    #
    # An unreadable file reports $null - "unknown" - instead of 0, which used to be indistinguishable
    # from a genuinely empty file.
    param([string]$Path)

    $reader = $null
    $stream = $null
    try {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        # Default StreamReader behaviour: UTF-8 unless a BOM says otherwise (UTF-8/UTF-16LE/UTF-16BE).
        $reader = New-Object System.IO.StreamReader($stream)
        $buffer = [char[]]::new(8192)
        # CRLF, a lone CR and a lone LF are each one line break, counted per chunk.
        $lineBreak = New-Object System.Text.RegularExpressions.Regex("`r`n|`r|`n", [System.Text.RegularExpressions.RegexOptions]::Compiled)
        $count = 0
        $sawAny = $false
        $lastWasCr = $false
        $last = ''
        while ($true) {
            $read = $reader.Read($buffer, 0, $buffer.Length)
            if ($read -le 0) { break }
            $sawAny = $true
            $chunk = [string]::new($buffer, 0, $read)
            $count += $lineBreak.Matches($chunk).Count
            # A CR at the very end of the previous chunk pairs with an LF at the start of this one, and the
            # previous chunk already counted that CR as a break: remove the double count.
            if ($lastWasCr -and $chunk[0] -eq "`n") { $count-- }
            $last = $chunk[$read - 1]
            $lastWasCr = ($last -eq "`r")
        }
        # A non-empty file whose last character is not a terminator has one more (unterminated) line.
        if ($sawAny -and -not $lastWasCr -and $last -ne "`n") { $count++ }
        return $count
    }
    catch {
        return $null
    }
    finally {
        if ($reader) { try { $reader.Dispose() } catch { } }
        elseif ($stream) { try { $stream.Dispose() } catch { } }
    }
}

function Protect-OcSecret {
    param([string]$PlainText, [switch]$AllowPlainText)

    if ([string]::IsNullOrEmpty($PlainText)) { return $PlainText }
    try {
        Add-Type -AssemblyName System.Security -ErrorAction Stop
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($PlainText)
        $protected = [System.Security.Cryptography.ProtectedData]::Protect(
            $bytes,
            $null,
            [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        return 'dpapi:' + [Convert]::ToBase64String($protected)
    }
    catch {
        # Failing open wrote the secret to disk in clear text while the caller had asked for
        # encryption, and a warning is not consent. The caller has to say it accepts an
        # unencrypted secret (-AllowPlainText) - which is also what the provider wizard's
        # "plain" choice does, by bypassing this function altogether.
        if (-not $AllowPlainText) {
            throw ('SECRET_PROTECTION_FAILED: DPAPI encryption is unavailable, so the value was not stored. ' + $_.Exception.Message)
        }
        Write-OcWarning ('DPAPI is unavailable; the value will be stored in plain text. ' + $_.Exception.Message)
        return $PlainText
    }
}

function Unprotect-OcSecret {
    param([string]$Value)

    if ([string]::IsNullOrEmpty($Value)) { return $Value }
    if (-not $Value.StartsWith('dpapi:')) { return $Value }

    try {
        Add-Type -AssemblyName System.Security -ErrorAction Stop
        $bytes = [Convert]::FromBase64String($Value.Substring(6))
        $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $bytes,
            $null,
            [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        return [System.Text.Encoding]::UTF8.GetString($plain)
    }
    catch {
        Write-OcWarning 'Unable to decrypt a DPAPI-protected value. Run /connect again to re-enter the key.'
        return $null
    }
}

function Test-OcSensitivePath {
    # A sensitive file must be recognized even when it is reached through a link: a
    # repository can commit a symlink or junction named notes.txt that points at .env,
    # and matching only the visible name would let the content through. The raw path is
    # tested first (cheap), then its link target. -FreeCache is for callers that walk a
    # whole tree in one operation (see Get-OcLinkResolvedPath).
    param([string]$Path, [switch]$FollowLinks, $FreeCache = $null)

    if ([string]::IsNullOrEmpty($Path)) { return $false }

    if (Test-OcSensitiveName -Path $Path) { return $true }
    if (-not $FollowLinks) { return $false }

    $lexical = $null
    try { $lexical = [System.IO.Path]::GetFullPath($Path) } catch { $lexical = $null }
    $resolved = Get-OcLinkResolvedPath -Path $Path -FreeCache $FreeCache
    if ($null -eq $resolved) {
        # The link cannot be read: fail closed, the content cannot be trusted.
        return $true
    }
    if ($lexical -and ($resolved -ieq $lexical)) { return $false }
    return (Test-OcSensitiveName -Path $resolved)
}

function Test-OcSensitiveName {
    # Pattern match on the given path only, without following links.
    param([string]$Path)

    if ([string]::IsNullOrEmpty($Path)) { return $false }
    try {
        $config = Get-OcConfig
    }
    catch {
        return $false
    }
    $patterns = @()
    if ($config.security -and $config.security.sensitivePatterns) {
        $patterns = @($config.security.sensitivePatterns)
    }
    if ($patterns.Count -eq 0) { return $false }

    try {
        $fullPath = [System.IO.Path]::GetFullPath($Path)
    }
    catch {
        return $false
    }
    $relative = (Get-OcRelativePath -BasePath (Get-OcProjectRoot) -TargetPath $fullPath).Replace('\', '/')
    $fileName = [System.IO.Path]::GetFileName($fullPath)

    foreach ($pattern in $patterns) {
        if (Test-OcGlob -Text $relative -Pattern ([string]$pattern)) { return $true }
        if (Test-OcGlob -Text $fileName -Pattern ([string]$pattern)) { return $true }
    }
    return $false
}

function Save-OcToolOutput {
    param(
        [string]$ToolName,
        [string]$Text
    )

    $outputDir = Join-Path (Get-OcDataDir) 'outputs'
    if (-not (Test-Path -LiteralPath $outputDir)) {
        New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
    }

    $safeTool = ($ToolName -replace '[^A-Za-z0-9_-]', '_')
    if (-not $safeTool) { $safeTool = 'tool' }
    $fileName = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + $safeTool + '-' + (Get-OcRandomId -Length 4) + '.txt'
    $path = Join-Path $outputDir $fileName
    Write-OcTextFile -Path $path -Text $Text -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false

    try {
        $files = @(Get-ChildItem -LiteralPath $outputDir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
        $cutoff = (Get-Date).AddDays(-7)
        for ($index = 0; $index -lt $files.Count; $index++) {
            $file = $files[$index]
            if ($file.FullName -eq $path) { continue }
            if ($file.LastWriteTime -lt $cutoff -or $index -ge 200) {
                Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
            }
        }
    }
    catch { }

    return $path
}
