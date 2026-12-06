# Session persistence, resume, usage accounting and undo snapshots.

$script:Session = $null
$script:SessionPath = $null

function Get-OcSessionRoot {
    param([string]$ProjectRoot)
    if (-not $ProjectRoot) { $ProjectRoot = Get-OcProjectRoot }
    $dir = Join-Path (Get-OcProjectDataDir -ProjectRoot $ProjectRoot) 'sessions'
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    return $dir
}

function New-OcSession {
    param(
        [string]$ProjectRoot,
        [string]$Model,
        [string]$Agent = 'build'
    )

    if (-not $ProjectRoot) { $ProjectRoot = Get-OcProjectRoot }
    $id = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + (Get-OcRandomId -Length 4)
    return @{
        version           = 1
        id                = $id
        title             = 'New session'
        cwd               = $ProjectRoot
        model             = $Model
        agent             = $Agent
        createdAt         = Get-OcNowIso
        updatedAt         = Get-OcNowIso
        messages          = @()
        todos             = @()
        usage             = @{ input = 0; output = 0 }
        snapshots         = @()
        compactions       = @()
        permissionAlways  = @{}
    }
}

function Set-OcSession {
    param($Session, [string]$Path)
    $script:Session = $Session
    $script:SessionPath = $Path
    if ($Session -and $Session.permissionAlways -is [System.Collections.IDictionary]) {
        $script:PermissionAlways = $Session.permissionAlways
    }
}

function Get-OcSession {
    if ($null -eq $script:Session) {
        throw 'No session is active.'
    }
    return $script:Session
}

function Get-OcSessionPath {
    param([string]$ProjectRoot, [string]$Id)
    if (-not $ProjectRoot) { $ProjectRoot = Get-OcProjectRoot }
    return (Join-Path (Get-OcSessionRoot -ProjectRoot $ProjectRoot) "$Id.json")
}

function Save-OcSession {
    if ($null -eq $script:Session) { return }
    if (-not $script:SessionPath) {
        $script:SessionPath = Get-OcSessionPath -ProjectRoot $script:Session.cwd -Id $script:Session.id
    }
    $script:Session.updatedAt = Get-OcNowIso
    if ($script:PermissionAlways -is [System.Collections.IDictionary]) {
        $script:Session.permissionAlways = $script:PermissionAlways
    }
    $json = ConvertTo-OcJson -InputObject $script:Session -Pretty
    $temporary = $script:SessionPath + '.tmp'
    Write-OcTextFile -Path $temporary -Text ($json + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false
    Move-Item -LiteralPath $temporary -Destination $script:SessionPath -Force
}

function Get-OcSessionList {
    param([string]$ProjectRoot)

    if (-not $ProjectRoot) { $ProjectRoot = Get-OcProjectRoot }
    $dir = Get-OcSessionRoot -ProjectRoot $ProjectRoot
    $sessions = @()
    foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
        try {
            $data = Read-OcJsonFile -Path $file.FullName
        }
        catch {
            continue
        }
        if ($null -eq $data) { continue }
        $sessions += @{
            id       = [string]$data.id
            title    = [string]$data.title
            model    = [string]$data.model
            agent    = [string]$data.agent
            updated  = [string]$data.updatedAt
            messages = @($data.messages).Count
            path     = $file.FullName
            fileTime = $file.LastWriteTime
        }
    }
    return $sessions
}

function Find-OcSessionFile {
    param([string]$ProjectRoot, [string]$IdPrefix)

    $dir = Get-OcSessionRoot -ProjectRoot $ProjectRoot
    $files = @(Get-ChildItem -LiteralPath $dir -Filter "$IdPrefix*.json" -File -ErrorAction SilentlyContinue)
    if ($files.Count -eq 0) {
        throw "Session '$IdPrefix' was not found for this project."
    }
    if ($files.Count -gt 1) {
        $ids = ($files | ForEach-Object { $_.BaseName }) -join ', '
        throw "Session prefix '$IdPrefix' matches multiple sessions: $ids"
    }
    return $files[0].FullName
}

function Open-OcSessionFile {
    param([string]$Path)

    $data = Read-OcJsonFile -Path $Path
    if ($null -eq $data) { throw "Session file is empty or invalid: $Path" }

    # Always normalize list fields to arrays. Files written before the JSON fix
    # can hold a bare object here (a single-element array was flattened on
    # load), and appending with '+=' then merges into a hashtable and throws
    # "An item with the same key has already been added".
    $data.messages = @($data.messages)
    $data.todos = @($data.todos)
    $data.snapshots = @($data.snapshots)
    $data.compactions = @($data.compactions)
    if (-not $data.usage) { $data.usage = @{ input = 0; output = 0 } }
    if (-not $data.permissionAlways) { $data.permissionAlways = @{} }

    Set-OcSession -Session $data -Path $Path
    return $data
}

function Initialize-OcSession {
    param($Options)

    $config = Get-OcConfig
    $projectRoot = Get-OcProjectRoot
    $agent = 'build'
    if ($Options.Agent) { $agent = [string]$Options.Agent }

    $session = $null
    $path = $null

    if ($Options.Session) {
        # A session id can point at a file that was deleted (or renamed) since the
        # caller recorded it. Web server state keeps such an id, so a deleted session
        # must not make every later request fail - but the CLI has to keep reporting a
        # typo or an ambiguous prefix, so only callers that opt in get a new session.
        $lookupError = $null
        try {
            $path = Find-OcSessionFile -ProjectRoot $projectRoot -IdPrefix ([string]$Options.Session)
        }
        catch {
            $lookupError = [string]$_.Exception.Message
            $path = $null
        }
        if (-not $path) {
            if (-not $Options.FallbackToNew) {
                throw $lookupError
            }
            Write-OcLogOnce -Key ("session-missing:" + [string]$Options.Session) -Message ("session '" + [string]$Options.Session + "' was not found; starting a new one: " + $lookupError)
            Write-OcWarning (Get-OcText 'Session {0} was not found; starting a new one.' @([string]$Options.Session))
        }
        else {
            $session = Open-OcSessionFile -Path $path
        }
    }
    elseif ($Options.Continue) {
        $list = @(Get-OcSessionList -ProjectRoot $projectRoot)
        if ($list.Count -eq 0) {
            Write-OcInfo 'No previous session found; starting a new one.'
        }
        else {
            $path = $list[0].path
            $session = Open-OcSessionFile -Path $path
            Write-OcInfo ("Resumed session " + $session.id + " (" + $session.title + ")")
        }
    }

    if ($null -eq $session) {
        $modelReference = $config.model
        try {
            $model = Get-OcCurrentModel -AgentName $agent
            $modelReference = $model.display
        }
        catch {
            Write-OcLogOnce -Key "session-model:$agent" -Message "new session: model resolution failed for agent '$agent': $($_.Exception.Message)"
        }

        $session = New-OcSession -ProjectRoot $projectRoot -Model $modelReference -Agent $agent
        $path = Get-OcSessionPath -ProjectRoot $projectRoot -Id $session.id
        Set-OcSession -Session $session -Path $path
        Save-OcSession
    }
    else {
        if ($Options.Model) { $session.model = [string]$Options.Model }
        if ($Options.Agent) { $session.agent = [string]$Options.Agent }
        Set-OcSession -Session $session -Path $path
    }

    if ($Options.Model) { $session.model = [string]$Options.Model }
    if ($Options.Agent) { $session.agent = [string]$Options.Agent }
    if (-not $session.agent) { $session.agent = 'build' }

    return $session
}

function Add-OcSessionMessage {
    param($Message)
    $session = Get-OcSession
    $session.messages += $Message
    $session.updatedAt = Get-OcNowIso
    return $Message
}

function Update-OcSessionTitle {
    param([string]$Text)

    $session = Get-OcSession
    if ($session.title -and $session.title -ne 'New session') { return }
    if (-not $Text) { return }

    $clean = ($Text -replace '\s+', ' ').Trim()
    if ($clean.Length -gt 60) { $clean = $clean.Substring(0, 60) }
    if ($clean) { $session.title = $clean }
}

function Add-OcSessionUsage {
    param([int]$InputTokens, [int]$OutputTokens, [int]$CacheReadTokens = 0, [int]$CacheWriteTokens = 0)

    $session = Get-OcSession
    if (-not $session.usage) { $session.usage = @{ input = 0; output = 0; cacheRead = 0; cacheWrite = 0 } }
    if ($null -eq $session.usage.cacheRead) { $session.usage.cacheRead = 0 }
    if ($null -eq $session.usage.cacheWrite) { $session.usage.cacheWrite = 0 }
    $session.usage.input = [int]$session.usage.input + [Math]::Max(0, $InputTokens)
    $session.usage.output = [int]$session.usage.output + [Math]::Max(0, $OutputTokens)
    $session.usage.cacheRead = [int]$session.usage.cacheRead + [Math]::Max(0, $CacheReadTokens)
    $session.usage.cacheWrite = [int]$session.usage.cacheWrite + [Math]::Max(0, $CacheWriteTokens)
}

function Add-OcSnapshot {
    param(
        [string]$Path,
        [string]$Tool = 'edit'
    )

    if ($null -eq $script:Session) { return $null }
    $config = Get-OcConfig
    if ($config.options -and $config.options.undo -eq $false) { return $null }

    $projectRoot = Get-OcProjectRoot
    $fullPath = Resolve-OcPath -Path $Path -Base $projectRoot
    $exists = Test-Path -LiteralPath $fullPath
    $size = 0
    if ($exists) {
        try { $size = (Get-Item -LiteralPath $fullPath).Length } catch { $size = 0 }
        if ($size -gt 5MB) { return $null }
    }

    $sequence = @($script:Session.snapshots).Count + 1
    $snapshotRoot = Join-Path (Get-OcProjectDataDir -ProjectRoot $projectRoot) (Join-Path 'snapshots' (Join-Path $script:Session.id ([string]$sequence)))
    $storedPath = $null

    if ($exists) {
        if (-not (Test-Path -LiteralPath $snapshotRoot)) {
            New-Item -ItemType Directory -Force -Path $snapshotRoot | Out-Null
        }
        $relative = Format-OcPath -Path $fullPath -Root $projectRoot
        $safeName = $relative -replace '[\\/:*?"<>|]', '_'
        $storedPath = Join-Path $snapshotRoot $safeName
        Copy-Item -LiteralPath $fullPath -Destination $storedPath -Force
    }

    $entry = @{
        seq     = $sequence
        time    = Get-OcNowIso
        tool    = $Tool
        path    = $fullPath
        existed = $exists
        stored  = $storedPath
        size    = $size
    }
    $script:Session.snapshots += $entry
    Save-OcSession
    return $entry
}

function Undo-OcSnapshot {
    $session = Get-OcSession
    $snapshots = @($session.snapshots)
    if ($snapshots.Count -eq 0) {
        throw 'There is no file change to undo in this session.'
    }

    $entry = $snapshots[$snapshots.Count - 1]
    if ($entry.existed) {
        if (-not $entry.stored -or -not (Test-Path -LiteralPath $entry.stored)) {
            throw "Snapshot data is missing for $($entry.path)."
        }
        $parent = [System.IO.Path]::GetDirectoryName($entry.path)
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Force -Path $parent | Out-Null
        }
        Copy-Item -LiteralPath $entry.stored -Destination $entry.path -Force
    }
    else {
        if (Test-Path -LiteralPath $entry.path) {
            Remove-Item -LiteralPath $entry.path -Force
        }
    }

    if ($snapshots.Count -le 1) {
        $session.snapshots = @()
    }
    else {
        $session.snapshots = $snapshots[0..($snapshots.Count - 2)]
    }
    Save-OcSession
    return $entry
}

function Format-OcTodoList {
    param($Todos)

    $items = @($Todos)
    if ($items.Count -eq 0) { return '(no todos)' }

    $lines = @()
    foreach ($todo in $items) {
        $mark = '[ ]'
        switch ([string]$todo.status) {
            'in_progress' { $mark = '[~]' }
            'completed' { $mark = '[x]' }
            'cancelled' { $mark = '[-]' }
        }
        $lines += "$mark $($todo.content)"
    }
    return ($lines -join "`n")
}
