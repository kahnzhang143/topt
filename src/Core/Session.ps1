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
    # A unique temp + replace: two writers cannot fight over the same fixed ".tmp" name, and
    # a failed write cannot leave a half-written session.
    Write-OcTextFileAtomic -Path $script:SessionPath -Text ($json + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false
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
    $files = @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue |
        Where-Object { ([string]$_.BaseName).StartsWith([string]$IdPrefix, [StringComparison]::OrdinalIgnoreCase) })
    if ($files.Count -eq 0) {
        throw "Session '$IdPrefix' was not found for this project."
    }
    if ($files.Count -gt 1) {
        $ids = ($files | ForEach-Object { $_.BaseName }) -join ', '
        throw "Session prefix '$IdPrefix' matches multiple sessions: $ids"
    }
    return $files[0].FullName
}

function Set-OcSessionModel {
    # Patch one field of the session file. The caller holds the session lock (see
    # Invoke-OcWebSessionChange); the file is re-read here so a change another runspace
    # already wrote - a rename, a new turn - is never overwritten by a stale snapshot.
    param([string]$ProjectRoot, [string]$SessionId, [string]$Model)

    if (-not $ProjectRoot) { $ProjectRoot = Get-OcProjectRoot }
    $path = Find-OcSessionFile -ProjectRoot $ProjectRoot -IdPrefix $SessionId
    $data = Read-OcJsonFile -Path $path
    if (-not $data) { throw "Session '$SessionId' could not be read." }
    $data.model = $Model
    $data.updatedAt = Get-OcNowIso
    Write-OcTextFileAtomic -Path $path -Text ((ConvertTo-OcJson -InputObject $data -Pretty) + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false
    return $path
}

function Remove-OcSessionTurns {
    # Drop every turn from the Nth user turn on, in the file, and report what went. The caller
    # holds the session lock, and the file is re-read here for the same reason as
    # Set-OcSessionModel: a rewind built on a snapshot must not resurrect what a rename (or a
    # finished turn) has since replaced.
    param([string]$ProjectRoot, [string]$SessionId, [int]$KeepUserTurns)

    if (-not $ProjectRoot) { $ProjectRoot = Get-OcProjectRoot }
    $path = Find-OcSessionFile -ProjectRoot $ProjectRoot -IdPrefix $SessionId
    $data = Read-OcJsonFile -Path $path
    if (-not $data) { throw "Session '$SessionId' could not be read." }
    $messages = @($data.messages)
    $userIndexes = @()
    for ($index = 0; $index -lt $messages.Count; $index++) {
        if ([string]$messages[$index].role -eq 'user') { $userIndexes += $index }
    }
    $removedText = ''
    if ($KeepUserTurns -lt $userIndexes.Count) {
        $cut = $userIndexes[$KeepUserTurns]
        $removed = $messages[$cut]
        $removedText = [string]$removed.display
        if (-not $removedText) { $removedText = [string]$removed.content }
        if ($cut -le 0) { $data.messages = @() }
        else { $data.messages = @($messages[0..($cut - 1)]) }
        $data.updatedAt = Get-OcNowIso
        Write-OcTextFileAtomic -Path $path -Text ((ConvertTo-OcJson -InputObject $data -Pretty) + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false
    }
    return @{ path = $path; removed = $removedText; remaining = @($data.messages).Count; messages = @($data.messages) }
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

function New-OcMarkdownFence {
    # A fence longer than any fence inside the text: a message that itself contains a
    # code block must not be able to close the fence and swallow the rest of the file.
    param([string]$Text)

    $longest = 3
    foreach ($match in [regex]::Matches([string]$Text, '(`{3,}|~{3,})')) {
        if ($match.Value.Length -ge $longest) { $longest = $match.Value.Length + 1 }
    }
    return ((New-Object string ([char]96, $longest)))
}

function Test-OcMarkdownUnbalancedFence {
    # True when the text leaves a code block open: everything the export writes next
    # would land inside that block, so such a message gets fenced instead.
    #
    # Pairing follows the CommonMark rules (same fence character, closing run at least
    # as long as the opener, nothing but whitespace after it). Counting fence lines
    # instead would misjudge a ~~~ block that contains a ``` line.
    param([string]$Text)

    $openChar = ''
    $openLength = 0
    foreach ($line in @([string]$Text -split "`n")) {
        $trimmed = $line.TrimStart()
        if (-not $trimmed) { continue }
        if ($line.Length - $trimmed.Length -gt 3) { continue }
        $char = $trimmed[0]
        if ($char -ne '`' -and $char -ne '~') { continue }
        $run = 0
        while ($run -lt $trimmed.Length -and $trimmed[$run] -eq $char) { $run++ }
        if ($run -lt 3) { continue }
        $rest = $trimmed.Substring($run).Trim()

        if (-not $openChar) {
            $openChar = $char
            $openLength = $run
            continue
        }
        if ($char -eq $openChar -and $run -ge $openLength -and -not $rest) {
            $openChar = ''
            $openLength = 0
        }
    }
    return ($openChar -ne '')
}

function Get-OcSessionExportPath {
    # The export lands inside the workspace (not in the data directory) so a following
    # session can simply read it.
    param([string]$ProjectRoot, [string]$Id = '')

    if (-not $ProjectRoot) { $ProjectRoot = Get-OcProjectRoot }
    if (-not $Id) {
        $session = $script:Session
        if ($session) { $Id = [string]$session.id }
    }
    $name = 'session-' + (Get-OcSessionExportId -Id $Id) + '.md'
    return (Join-Path $ProjectRoot $name)
}

function Get-OcSessionExportId {
    # The id comes out of a session file, so it is sanitized: a hand edited (or hostile)
    # id must not be able to walk out of the workspace.
    param([string]$Id)

    $safe = ([string]$Id -replace '[^A-Za-z0-9._-]', '_').Trim('.')
    if (-not $safe) { $safe = 'session' }
    return $safe
}

function Get-OcSessionExportMarkdown {
    # Renders a whole session as one self contained Markdown document: every user
    # request, every model reply, the model's thinking and the tool calls with their
    # results, in the order they happened. It is meant to be handed to the next session
    # as context, so nothing is summarized away here.
    param(
        $Session,
        [int]$ToolResultLimit = 1200,
        [int]$ThinkingLimit = 4000
    )

    if ($null -eq $Session) { return '' }
    $messages = @($Session.messages)
    $lines = New-Object System.Collections.Generic.List[string]
    $projectRoot = ''
    try { $projectRoot = Get-OcProjectRoot } catch { $projectRoot = [string]$Session.cwd }

    $lines.Add('# ' + [string]$Session.title)
    $lines.Add('')
    $lines.Add('- Workspace: `' + $projectRoot + '`')
    $lines.Add('- Model: `' + [string]$Session.model + '`')
    $lines.Add('- Agent: `' + [string]$Session.agent + '`')
    $lines.Add('- Session: `' + [string]$Session.id + '`')
    $lines.Add('- Exported: ' + (Get-OcNowIso))
    $lines.Add('')
    $lines.Add('This is one conversation, in order: what the user asked, what the model answered, what it was thinking and which tools it ran. To continue the work, start a new session in this workspace and ask the model to read this file (for example `read ' + (Split-Path -Leaf (Get-OcSessionExportPath -ProjectRoot $projectRoot -Id ([string]$Session.id))) + '`, or mention it as `@<that file>`), or add it to `AGENTS.md`.')
    $lines.Add('')
    $lines.Add('---')
    $lines.Add('')

    $turn = 0
    foreach ($message in $messages) {
        if ($null -eq $message) { continue }
        $role = [string]$message.role
        if ($role -eq 'system') { continue }

        if ($role -eq 'user') {
            $turn++
            $body = [string]$message.display
            if (-not $body) { $body = [string]$message.content }
            $lines.Add('## Turn ' + $turn + ' - user')
            $lines.Add('')
            if (Test-OcMarkdownUnbalancedFence -Text $body) {
                $fence = New-OcMarkdownFence -Text $body
                $lines.Add($fence + 'text')
                $lines.Add($body)
                $lines.Add($fence)
            }
            else {
                foreach ($bodyLine in @($body -split "`n")) { $lines.Add($bodyLine.TrimEnd()) }
            }
            $attachments = @($message.attachments)
            if ($attachments.Count -gt 0) {
                $lines.Add('')
                $lines.Add('_[{0} image attachment(s) are not part of this text export.]_' -f $attachments.Count)
            }
            $lines.Add('')
            continue
        }

        if ($role -eq 'tool') {
            $name = [string]$message.name
            if (-not $name) { $name = 'tool' }
            $text = Limit-OcText -Text ([string]$message.content) -MaxLength $ToolResultLimit -MaxLines 60
            $lines.Add('')
            $lines.Add('- result from `' + $name + '`:')
            $lines.Add('')
            $fence = New-OcMarkdownFence -Text $text
            $lines.Add('  ' + $fence + 'text')
            foreach ($resultLine in @($text -split "`n")) { $lines.Add('  ' + $resultLine.TrimEnd()) }
            $lines.Add('  ' + $fence)
            $lines.Add('')
            continue
        }

        if ($role -ne 'assistant') { continue }

        if ($turn -eq 0) {
            $turn = 1
            $lines.Add('## Turn 1 - assistant (before the first request)')
            $lines.Add('')
        }

        $text = [string]$message.content
        if ($text) {
            if (Test-OcMarkdownUnbalancedFence -Text $text) {
                $fence = New-OcMarkdownFence -Text $text
                $lines.Add($fence + 'text')
                $lines.Add($text)
                $lines.Add($fence)
            }
            else {
                foreach ($textLine in @($text -split "`n")) { $lines.Add($textLine.TrimEnd()) }
            }
            if ([bool]$message.cancelled) { $lines.Add(''); $lines.Add('_[the user stopped this reply after the text above.]_') }
            $lines.Add('')
        }

        $thinking = [string]$message.reasoning
        if ($thinking) {
            $lines.Add('### Thinking')
            $lines.Add('')
            $fence = New-OcMarkdownFence -Text $thinking
            $lines.Add($fence + 'text')
            foreach ($thinkingLine in @((Limit-OcText -Text $thinking -MaxLength $ThinkingLimit -MaxLines 200) -split "`n")) {
                $lines.Add($thinkingLine.TrimEnd())
            }
            $lines.Add($fence)
            $lines.Add('')
        }

        $calls = @($message.tool_calls)
        if ($calls.Count -gt 0) {
            $lines.Add('### Tool calls')
            $lines.Add('')
            foreach ($call in $calls) {
                if ($null -eq $call) { continue }
                $callName = [string]$call.function.name
                if (-not $callName) { $callName = [string]$call.name }
                $arguments = [string]$call.function.arguments
                if (-not $arguments) { $arguments = [string]$call.arguments }
                $arguments = ($arguments -replace '\s+', ' ').Trim()
                if ($arguments.Length -gt 400) { $arguments = $arguments.Substring(0, 400) + '...' }
                $lines.Add('- `' + $callName + '` `' + $arguments + '`')
            }
            $lines.Add('')
        }
    }

    if ($turn -eq 0) { $lines.Add('_(no messages in this session yet)_') }
    return ($lines -join "`n")
}

function Export-OcSessionMarkdown {
    # Writes the session document and returns the path.
    # -Path is honoured as given (the user asked for that file). Otherwise the export
    # goes into the workspace, except in a read-only session: -ReadOnly promises that
    # nothing is written there, so the data directory is used instead.
    param($Session, [string]$Path = '', [switch]$ReadOnly)

    $session = $Session
    if ($null -eq $session) { $session = $script:Session }
    if ($null -eq $session) { throw 'No session is active.' }

    if (-not $Path) {
        if ($ReadOnly) {
            $Path = Join-Path (Join-Path (Get-OcDataDir) 'exports') ('session-' + (Get-OcSessionExportId -Id ([string]$session.id)) + '.md')
        }
        else {
            $Path = Get-OcSessionExportPath -Id ([string]$session.id)
        }
    }
    $markdown = Get-OcSessionExportMarkdown -Session $session
    $directory = Split-Path -Parent $Path
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }
    Write-OcTextFile -Path $Path -Text ($markdown + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) | Out-Null
    return $Path
}

function Add-OcSessionUsage {
    param([int]$InputTokens, [int]$OutputTokens, [int]$CacheReadTokens = 0, [int]$CacheWriteTokens = 0, [int]$PromptTokens = -1)

    $session = Get-OcSession
    if (-not $session.usage) { $session.usage = @{ input = 0; output = 0; cacheRead = 0; cacheWrite = 0; promptTokens = 0 } }
    if ($null -eq $session.usage.cacheRead) { $session.usage.cacheRead = 0 }
    if ($null -eq $session.usage.cacheWrite) { $session.usage.cacheWrite = 0 }
    if ($null -eq $session.usage.promptTokens) { $session.usage.promptTokens = 0 }
    $session.usage.input = [int]$session.usage.input + [Math]::Max(0, $InputTokens)
    $session.usage.output = [int]$session.usage.output + [Math]::Max(0, $OutputTokens)
    $session.usage.cacheRead = [int]$session.usage.cacheRead + [Math]::Max(0, $CacheReadTokens)
    $session.usage.cacheWrite = [int]$session.usage.cacheWrite + [Math]::Max(0, $CacheWriteTokens)
    # The true prompt size, which differs from `input` per provider family (see the caller).
    # Callers that do not know it leave -1 and the input count is used.
    $addPrompt = if ($PromptTokens -ge 0) { $PromptTokens } else { [Math]::Max(0, $InputTokens) }
    $session.usage.promptTokens = [int]$session.usage.promptTokens + $addPrompt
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

    $sequence = 1
    # Hashtable keys are not properties to Measure-Object on Windows PowerShell 5.1, so the
    # next sequence is computed by hand rather than with -Property seq.
    foreach ($existing in @($script:Session.snapshots)) { if ([int]$existing.seq -ge $sequence) { $sequence = [int]$existing.seq + 1 } }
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
        turn    = @($script:Session.messages | Where-Object { $_.role -eq 'user' }).Count
        completed = $false
        afterHash = ''
        afterExists = $false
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

function Assert-OcWritesAllowed {
    # The single gate for a write that is not a tool call: a command (/init, /commit), an
    # undo restore, or a web API request. -ReadOnly promises "deny all writes", and these
    # paths used to go around the tool permission check.
    #
    # The caller passes the read-only flag it knows: a CLI command reads it from the
    # permission options, a web API request from its state.
    param([string]$Action = 'write', [bool]$ReadOnly = $false)

    if ($ReadOnly) {
        throw ("This session is read-only (-ReadOnly), so it cannot $Action. Start a normal session to do it.")
    }
    return $true
}

function Undo-OcSnapshot {
    $session = Get-OcSession
    $snapshots = @($session.snapshots)
    if ($snapshots.Count -eq 0) {
        throw 'There is no file change to undo in this session.'
    }

    $entry = $snapshots[$snapshots.Count - 1]
    # The restore has to fail loudly: with Continue as the error action (the web runspace)
    # a failed copy used to fall through, the snapshot was popped and the API still said
    # "restored", so the change was lost twice. The snapshot is only removed after the
    # file was verified.
    if ($entry.existed) {
        if (-not $entry.stored -or -not (Test-Path -LiteralPath $entry.stored)) {
            throw "Snapshot data is missing for $($entry.path)."
        }
        $parent = [System.IO.Path]::GetDirectoryName($entry.path)
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Force -Path $parent | Out-Null
        }
        $storedBytes = [System.IO.File]::ReadAllBytes($entry.stored)
        Copy-Item -LiteralPath $entry.stored -Destination $entry.path -Force -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $entry.path)) {
            throw "Restoring $($entry.path) failed: the file is not there."
        }
        # Byte comparison, not just "the file exists": a partial copy must not be reported
        # as a successful restore.
        $restoredBytes = [System.IO.File]::ReadAllBytes($entry.path)
        if ($restoredBytes.Length -ne $storedBytes.Length) {
            throw "Restoring $($entry.path) failed: the file is shorter than the snapshot."
        }
        for ($index = 0; $index -lt $storedBytes.Length; $index++) {
            if ($storedBytes[$index] -ne $restoredBytes[$index]) {
                throw "Restoring $($entry.path) failed: the content does not match the snapshot."
            }
        }
    }
    else {
        if (Test-Path -LiteralPath $entry.path) {
            Remove-Item -LiteralPath $entry.path -Force -ErrorAction Stop
            if (Test-Path -LiteralPath $entry.path) {
                throw "Restoring $($entry.path) failed: the created file could not be removed."
            }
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
