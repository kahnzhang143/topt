# Slash commands.

function Get-OcSlashCommandList {
    $commands = @(
        @{ name = '/help'; description = 'Show commands and tips' },
        @{ name = '/model'; description = 'Show or switch the current model' },
        @{ name = '/models'; description = 'List models; add refresh to discover' },
        @{ name = '/connect'; description = 'Interactive provider wizard' },
        @{ name = '/agent'; description = 'Switch build, plan or explore agent' },
        @{ name = '/workspace'; description = 'Show, create, switch or list workspaces' },
        @{ name = '/new'; description = 'Start a new session' },
        @{ name = '/sessions'; description = 'List and resume sessions' },
        @{ name = '/compact'; description = 'Compact the conversation context' },
        @{ name = '/diff'; description = 'Show session edits and the git diff' },
        @{ name = '/review'; description = 'Run the review subagent on changes or a path' },
        @{ name = '/commit'; description = 'Generate a message and commit all changes' },
    @{ name = '/undo'; description = 'Restore the last file change, or all with /undo all' },
        @{ name = '/todo'; description = 'Show the session todo list' },
        @{ name = '/memory'; description = 'List, search or forget memories' },
        @{ name = '/remember'; description = 'Save a memory' },
        @{ name = '/skills'; description = 'List available skills' },
        @{ name = '/skill'; description = 'Show a skill body' },
        @{ name = '/plugins'; description = 'List loaded plugins' },
        @{ name = '/mcp'; description = 'Show MCP servers; restart <name>' },
        @{ name = '/why'; description = 'Explain current permission decisions without execution' },
        @{ name = '/propose'; description = 'Import a file-change proposal JSON' },
        @{ name = '/proposals'; description = 'List local file proposals' },
        @{ name = '/apply'; description = 'Apply a reviewed proposal with conflict checks' },
        @{ name = '/verify'; description = 'Run native checks or an explicitly approved trusted recipe' },
        @{ name = '/deliver'; description = 'Create a local handoff report from recorded results' },
        @{ name = '/checkpoint'; description = 'Capture or restore the latest recorded user turn' },
        @{ name = '/budget'; description = 'Inspect or set cumulative task bounds' },
        @{ name = '/preset'; description = 'Import or export a no-secret team preset' },
        @{ name = '/compat'; description = 'Check a PowerShell file for target-version risks' },
        @{ name = '/index'; description = 'Build an explicit local text index' },
        @{ name = '/finddoc'; description = 'Find cited local text evidence' },
        @{ name = '/knowledge'; description = 'Use the native-file-only knowledge agent' },
        @{ name = '/doctor'; description = 'Inspect environment offline; online explicitly tests the API' },
        @{ name = '/context'; description = 'Show context metadata without exporting file contents' },
        @{ name = '/status'; description = 'Show configuration and session status' },
        @{ name = '/output'; description = 'Show or set the tool output and read limits' },
        @{ name = '/init'; description = 'Create an AGENTS.md template' },
        @{ name = '/export'; description = 'Export the session to Markdown' },
        @{ name = '/paste'; description = 'Enter multi-line input' },
        @{ name = '/theme'; description = 'Switch dark or light theme' },
        @{ name = '/language'; description = 'Switch UI language (en or zh)' },
        @{ name = '/clear'; description = 'Clear the screen' },
        @{ name = '/exit'; description = 'Exit topt' }
    )

    try {
        foreach ($custom in @(Get-OcCustomCommands)) {
            $slash = '/' + $custom.name
            if (-not ($commands | Where-Object { $_.name -eq $slash })) {
                $commands += @{ name = $slash; description = $custom.description }
            }
        }
    }
    catch { }

    return $commands
}

function Write-OcHelp {
    Write-OcBlankLine
    Write-OcColorLine -Text '  Commands' -Color 'accent' -Bold
    foreach ($command in Get-OcSlashCommandList) {
        Write-OcColor -Text ('  ' + $command.name.PadRight(12)) -Color 'prompt'
        Write-OcColorLine -Text $command.description -Color 'muted'
    }
    Write-OcBlankLine
    Write-OcColorLine -Text '  Tips' -Color 'accent' -Bold
    Write-OcColorLine -Text '  !command     run PowerShell directly, bypassing the model' -Color 'muted'
    Write-OcColorLine -Text '  @path        attach a file to your next message' -Color 'muted'
    Write-OcColorLine -Text '  Ctrl+Enter   insert a new line; Ctrl+C cancels the current turn' -Color 'muted'
    Write-OcBlankLine
}

function Write-OcStatusCommand {
    $config = Get-OcConfig
    $session = $script:Session
    $modelDisplay = 'not configured'
    try { $modelDisplay = (Get-OcCurrentModel -AgentName $script:CurrentAgent).display } catch { }

    Write-OcBlankLine
    Write-OcColorLine -Text '  Status' -Color 'accent' -Bold
    Write-OcColorLine -Text ("  model      " + $modelDisplay) -Color 'muted'
    Write-OcColorLine -Text ("  agent      " + $script:CurrentAgent) -Color 'muted'
    Write-OcColorLine -Text ("  project    " + (Get-OcProjectRoot)) -Color 'muted'
    Write-OcColorLine -Text ("  powershell " + $PSVersionTable.PSVersion.ToString()) -Color 'muted'
    Write-OcColorLine -Text ("  tools      " + (@(Get-OcToolNames).Count)) -Color 'muted'
    Write-OcColorLine -Text ("  permissions yes=" + $script:PermissionOptions.Yes + " readonly=" + $script:PermissionOptions.ReadOnly) -Color 'muted'
    if ($session) {
        Write-OcColorLine -Text ("  session    " + $session.id + "  " + $session.title) -Color 'muted'
        Write-OcColorLine -Text ("  messages   " + (@($session.messages).Count)) -Color 'muted'
        Write-OcColorLine -Text ("  tokens     in=" + $session.usage.input + " out=" + $session.usage.output + " cache=" + $session.usage.cacheRead + "/" + $session.usage.cacheWrite) -Color 'muted'
        Write-OcColorLine -Text ("  file       " + $script:SessionPath) -Color 'muted'
    }
    if ($config.configFiles.Count -gt 0) {
        Write-OcColorLine -Text ("  config     " + ($config.configFiles -join '; ')) -Color 'muted'
    }
    $plugins = @(Get-OcPluginList)
    if ($plugins.Count -gt 0) {
        Write-OcColorLine -Text ("  plugins    " + (($plugins | ForEach-Object { $_.name }) -join ', ')) -Color 'muted'
    }
    $mcp = @(Get-OcMcpStatus)
    if ($mcp.Count -gt 0) {
        Write-OcColorLine -Text ("  mcp        " + (($mcp | ForEach-Object { "$($_.name)($($_.tools))" }) -join ', ')) -Color 'muted'
    }
    Write-OcBlankLine
}

function Write-OcModelList {
    param([string]$Filter = '')

    $models = @(Get-OcAvailableModels)
    if ($models.Count -eq 0) {
        Write-OcWarning 'No models are available.'
        Write-OcInfo 'Set an API key, run /connect, or add a provider to your config.'
        return
    }
    if ($Filter) {
        $models = @($models | Where-Object { $_.display -like "$Filter*" })
    }
    $current = ''
    try { $current = (Get-OcCurrentModel -AgentName $script:CurrentAgent).display } catch { }

    Write-OcBlankLine
    foreach ($group in ($models | Group-Object provider | Sort-Object Name)) {
        Write-OcColorLine -Text ("  " + $group.Name) -Color 'accent' -Bold
        foreach ($model in $group.Group | Sort-Object name) {
            $mark = ' '
            if ($model.display -eq $current) { $mark = '*' }
            Write-OcColor -Text ("  $mark " + $model.display.PadRight(44)) -Color 'prompt'
            Write-OcColorLine -Text ($model.name + '  ctx=' + $model.context) -Color 'muted'
        }
    }
    Write-OcBlankLine
}

function Get-OcSessionChangedFiles {
    $session = Get-OcSession
    if (-not $session) { return @() }
    $files = @()
    foreach ($entry in @($session.snapshots)) {
        if ($null -eq $entry) { continue }
        if ($entry.path -and ($files -notcontains $entry.path)) { $files += [string]$entry.path }
    }
    return $files
}

function ConvertTo-OcRelativePath {
    param([string]$Path)

    $root = Get-OcProjectRoot
    if ($Path -and $root -and $Path.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $Path.Substring($root.Length).TrimStart('\', '/')
    }
    return $Path
}

function Invoke-OcGitCommand {
    param([string[]]$Arguments)

    if (-not (Test-OcCommand -Name 'git')) { throw 'git is not installed or not on PATH.' }
    $root = Get-OcProjectRoot
    $lines = Invoke-OcNativeCapture -FilePath 'git' -Arguments (@('-C', $root) + @($Arguments))
    $exitCode = $LASTEXITCODE
    return @{
        exitCode = $exitCode
        text     = (($lines -join "`n").Trim())
    }
}

function Write-OcDiffCommand {
    param([string]$Path = '')

    Write-OcBlankLine
    Write-OcColorLine -Text '  Session edits' -Color 'accent' -Bold
    $files = @(Get-OcSessionChangedFiles)
    if ($files.Count -eq 0) {
        Write-OcColorLine -Text '  (this session has not changed any file)' -Color 'muted'
    }
    else {
        foreach ($file in $files) {
            Write-OcColorLine -Text ('  ' + (ConvertTo-OcRelativePath -Path $file)) -Color 'muted' -NoTranslate
        }
    }

    if (-not (Test-OcCommand -Name 'git')) {
        Write-OcWarning 'git is not installed; showing session edits only.'
        Write-OcBlankLine
        return
    }

    $pathArguments = @()
    if ($Path) { $pathArguments = @('--', $Path) }

    $status = Invoke-OcGitCommand -Arguments (@('status', '--short') + $pathArguments)
    $stat = Invoke-OcGitCommand -Arguments (@('diff', '--stat') + $pathArguments)
    $diff = Invoke-OcGitCommand -Arguments (@('diff', '--no-color') + $pathArguments)

    Write-OcBlankLine
    Write-OcColorLine -Text '  git status' -Color 'accent' -Bold
    if (-not $status.text) {
        Write-OcColorLine -Text '  (clean)' -Color 'muted'
    }
    else {
        foreach ($line in ($status.text -split "`n")) { Write-OcColorLine -Text ('  ' + $line) -Color 'muted' }
    }

    if ($stat.text) {
        Write-OcBlankLine
        Write-OcColorLine -Text '  git diff --stat' -Color 'accent' -Bold
        foreach ($line in ($stat.text -split "`n")) { Write-OcColorLine -Text ('  ' + $line) -Color 'muted' -NoTranslate }
    }
    if ($diff.text) {
        Write-OcBlankLine
        Write-OcColorLine -Text '  git diff' -Color 'accent' -Bold
        $diffLines = @($diff.text -split "`n")
        $limit = 120
        $shown = $diffLines
        if ($diffLines.Count -gt $limit) { $shown = $diffLines[0..($limit - 1)] }
        foreach ($line in $shown) { Write-OcColorLine -Text ('  ' + $line) -Color 'muted' -NoTranslate }
        if ($diffLines.Count -gt $limit) {
            Write-OcColorLine -Text ("  ... ($($diffLines.Count - $limit) more lines)") -Color 'muted'
        }
    }
    Write-OcBlankLine
}

function Invoke-OcReviewCommand {
    param([string]$Target = '')

    $prompt = 'Review this project. Read the most important source files and report concrete bugs, security risks, regressions and missing tests with file paths and line numbers.'
    if ($Target) {
        $prompt = "Review $Target. Report concrete bugs, security risks, regressions and missing tests with file paths and line numbers."
    }
    else {
        $files = @(Get-OcSessionChangedFiles)
        if ($files.Count -gt 0) {
            $relative = @($files | ForEach-Object { ConvertTo-OcRelativePath -Path $_ })
            $prompt = 'Review the uncommitted changes in this project. Read these changed files first: ' + ($relative -join ', ') + '. Report concrete bugs, security risks, regressions and missing tests with file paths and line numbers.'
        }
    }

    Write-OcInfo 'Running the review subagent...'
    $answer = Invoke-OcSubagent -Description 'review' -Prompt $prompt -AgentName 'review'
    Write-OcColorLine -Text ('  ' + [string]$answer) -Color 'muted' -NoTranslate
    Write-OcBlankLine
}

function New-OcCommitMessage {
    param([string]$StatusText, [string]$DiffText)

    $config = Get-OcConfig
    $model = Get-OcCurrentModel -AgentName $script:CurrentAgent
    if (-not $DiffText) { $DiffText = '(no unstaged diff)' }
    $diffCap = Get-OcOptionLimit -Key 'maxDiffChars' -Default 12000
    if ($diffCap -gt 0 -and $DiffText.Length -gt $diffCap) { $DiffText = $DiffText.Substring(0, $diffCap) }

    $prompt = "Summarize these changes as a git commit message.`n`nStatus:`n$StatusText`n`nDiff:`n$DiffText"
    $messages = @(
        @{ role = 'system'; content = 'You write git commit messages. Reply with one imperative line, at most 72 characters, no quotes and no trailing period. Use a conventional prefix such as feat:, fix:, test:, docs:, refactor: or chore:.' },
        @{ role = 'user'; content = $prompt }
    )

    $result = Invoke-OcChat -Provider $model.providerConfig -Model $model -Messages $messages -Tools @() -Options @{
        RequestTimeout = [int]$config.options.requestTimeout
        ChunkTimeout   = [int]$config.options.chunkTimeout
    }

    $text = [string]$result.text
    $firstLine = ($text -split "`n")[0]
    return $firstLine.Trim().Trim('"', "'")
}

function Invoke-OcCommitCommand {
    param([string]$Message = '')

    if (-not (Test-OcCommand -Name 'git')) { throw 'git is not installed or not on PATH.' }
    # -ReadOnly promises "no writes", and a commit writes to the repository. The commands
    # are explicit user actions, but so is the -ReadOnly flag; refusing is what the flag
    # documents (use a normal session to commit).
    Assert-OcWritesAllowed -Action 'commit' -ReadOnly ([bool]$script:PermissionOptions.ReadOnly)

    $status = Invoke-OcGitCommand -Arguments @('status', '--short')
    if ($status.exitCode -ne 0) { throw "git status failed: $($status.text)" }
    if (-not $status.text) {
        Write-OcInfo 'Nothing to commit.'
        return
    }

    Write-OcBlankLine
    Write-OcColorLine -Text '  Pending changes' -Color 'accent' -Bold
    foreach ($line in ($status.text -split "`n")) { Write-OcColorLine -Text ('  ' + $line) -Color 'muted' }

    if (-not $Message) {
        Write-OcInfo 'Generating a commit message...'
        $diff = Invoke-OcGitCommand -Arguments @('diff', '--no-color')
        $Message = New-OcCommitMessage -StatusText $status.text -DiffText $diff.text
    }
    if ([string]::IsNullOrWhiteSpace($Message)) {
        throw 'Could not generate a commit message. Pass one explicitly: /commit <message>'
    }

    Write-OcBlankLine
    Write-OcColorLine -Text ('  Message: ' + $Message) -Color 'muted'

    if (-not $script:PermissionOptions.Yes) {
        $answer = Read-Host 'Stage all changes and commit? (y/N)'
        if ($answer -notmatch '^(y|yes)$') {
            Write-OcInfo 'Commit cancelled.'
            return
        }
    }

    $add = Invoke-OcGitCommand -Arguments @('add', '-A')
    if ($add.exitCode -ne 0) { throw "git add failed: $($add.text)" }
    $commit = Invoke-OcGitCommand -Arguments @('commit', '-m', $Message)
    if ($commit.exitCode -ne 0) { throw "git commit failed: $($commit.text)" }

    Write-OcSuccess 'Committed.'
    foreach ($line in ($commit.text -split "`n")) { Write-OcColorLine -Text ('  ' + $line) -Color 'muted' -NoTranslate }
}

function Undo-OcAllSnapshots {
    # Returns the outcome per snapshot: a failure stops the loop (the entries are restored
    # newest first) but the reason is kept, so a partly restored set is not reported as
    # "nothing to undo".
    $restored = 0
    $failedEntry = $null
    $failedReason = ''
    while ($true) {
        $session = Get-OcSession
        if (-not $session -or @($session.snapshots).Count -eq 0) { break }
        try {
            [void](Undo-OcSnapshot)
            $restored++
        }
        catch {
            $snapshot = @($session.snapshots)
            if ($snapshot.Count -gt 0) { $failedEntry = [string]$snapshot[$snapshot.Count - 1].path }
            $failedReason = $_.Exception.Message
            break
        }
    }
    return @{ Restored = $restored; FailedPath = $failedEntry; Reason = $failedReason }
}

function Invoke-OcSlashCommand {
    param(
        [string]$Line,
        [string]$AgentName = 'build'
    )

    $trimmed = $Line.Trim()
    $result = @{ Handled = $false; Exit = $false; Text = $null; Agent = $null; Model = $null }
    if (-not $trimmed.StartsWith('/')) { return $result }
    if ($trimmed -eq '/') {
        Write-OcHelp
        $result.Handled = $true
        return $result
    }

    $space = $trimmed.IndexOf(' ')
    if ($space -lt 0) {
        $command = $trimmed.ToLowerInvariant()
        $arguments = ''
    }
    else {
        $command = $trimmed.Substring(0, $space).ToLowerInvariant()
        $arguments = $trimmed.Substring($space + 1).Trim()
    }

    if ($command -in @('/why','/propose','/proposals','/apply','/verify','/deliver','/checkpoint','/budget','/preset','/compat','/index','/finddoc','/knowledge')) {
        try {
            $productResult = Invoke-OcProductCommand -Name $command -Arguments $arguments -ReadOnly ([bool]$script:PermissionOptions.ReadOnly)
            Write-OcColorLine -Text (Format-OcProductReport -Report $productResult) -Color 'muted' -NoTranslate
        } catch { Write-OcError $_.Exception.Message }
        $result.Handled = $true
        return $result
    }

    switch ($command) {
        '/help' {
            Write-OcHelp
            $result.Handled = $true
        }
        '/model' {
            if (-not $arguments) {
                if (@(Get-OcAvailableModels).Count -eq 0) {
                    Write-OcWarning 'No models are available. Run /connect first.'
                }
                else {
                    [void](Select-OcGlobalModel)
                }
            }
            else {
                try {
                    $model = Resolve-OcModel -Reference $arguments
                    $script:Config.model = $model.display
                    if ($script:Session) { $script:Session.model = $model.display; Save-OcSession }
                    Write-OcSuccess (Get-OcText 'Model set to {0}' $model.display)
                }
                catch {
                    Write-OcError $_.Exception.Message
                }
            }
            $result.Handled = $true
        }
        '/models' {
            $filter = ''
            if ($arguments -match '^(refresh|reload)$') {
                $config = Get-OcConfig
                foreach ($id in @((Get-OcDictionaryKeys -Dictionary $config.providers))) {
                    $provider = $config.providers[$id]
                    if (-not (Test-OcProviderAvailable -Provider $provider)) { continue }
                    # Every reachable provider is queried. The old allow-list silently skipped
                    # OpenAI-compatible gateways (a self-hosted aggregator, for instance), so
                    # /models refresh reported nothing for them and their models never showed up.
                    try {
                        $found = @(Update-OcProviderModels -ProviderId $id)
                        Write-OcSuccess (Get-OcText '{0} refreshed: {1} model(s)' @($id, $found.Count))
                    }
                    catch {
                        Write-OcWarning (Get-OcText '{0} refresh failed: {1}' @($id, $_.Exception.Message))
                    }
                }
            }
            elseif ($arguments) {
                $filter = $arguments
            }
            Write-OcModelList -Filter $filter
            $result.Handled = $true
        }
        '/connect' {
            Connect-OcProviderInteractive -ProviderId $arguments
            $result.Handled = $true
        }
        '/agent' {
            $config = Get-OcConfig
            if (-not $arguments) {
                Write-OcInfo (Get-OcText 'Agents: {0}' (((Get-OcDictionaryKeys -Dictionary $config.agents) | Sort-Object) -join ', '))
                Write-OcInfo (Get-OcText 'Current agent: {0}' $script:CurrentAgent)
            }
            elseif ($config.agents.ContainsKey($arguments)) {
                $script:CurrentAgent = $arguments
                if ($script:Session) { $script:Session.agent = $arguments; Save-OcSession }
                Write-OcSuccess "Agent set to $arguments"
            }
            else {
                Write-OcError "Unknown agent: $arguments"
            }
            $result.Handled = $true
        }
        '/workspace' {
            try {
                Invoke-OcWorkspaceCommand -Arguments $arguments
            }
            catch {
                Write-OcError $_.Exception.Message
            }
            $result.Handled = $true
        }
        '/new' {
            $modelReference = $null
            $agent = 'build'
            if ($script:Session) {
                $modelReference = $script:Session.model
                $agent = $script:Session.agent
            }
            $session = New-OcSession -ProjectRoot (Get-OcProjectRoot) -Model $modelReference -Agent $agent
            $path = Get-OcSessionPath -ProjectRoot (Get-OcProjectRoot) -Id $session.id
            Set-OcSession -Session $session -Path $path
            $script:PermissionAlways = @{}
            Save-OcSession
            Write-OcSuccess (Get-OcText 'New session: {0}' $session.id)
            $result.Handled = $true
        }
        '/sessions' {
            $sessions = @(Get-OcSessionList -ProjectRoot (Get-OcProjectRoot))
            if ($sessions.Count -eq 0) {
                Write-OcInfo 'No sessions found.'
            }
            else {
                Write-OcBlankLine
                for ($index = 0; $index -lt $sessions.Count; $index++) {
                    $item = $sessions[$index]
                    $mark = ' '
                    if ($script:Session -and $item.id -eq $script:Session.id) { $mark = '*' }
                    Write-OcColor -Text ("  $mark [$($index + 1)] ") -Color 'prompt'
                    Write-OcColorLine -Text ("$($item.title)  ($($item.id), $($item.messages) messages)") -Color 'muted'
                }
                $choice = Read-Host 'Resume session number (empty to cancel)'
                if ($choice -match '^\d+$') {
                    $selected = [int]$choice - 1
                    if ($selected -ge 0 -and $selected -lt $sessions.Count) {
                        [void](Open-OcSessionFile -Path $sessions[$selected].path)
                        $script:CurrentAgent = $script:Session.agent
                        Write-OcSuccess (Get-OcText 'Resumed session {0}' $script:Session.id)
                    }
                }
            }
            $result.Handled = $true
        }
        '/compact' {
            try {
                $messages = Invoke-OcCompaction -Messages $script:Session.messages -Force
                $script:Session.messages = $messages
                Save-OcSession
                Write-OcSuccess 'Conversation compacted.'
            }
            catch {
                Write-OcError $_.Exception.Message
            }
            $result.Handled = $true
        }
        '/diff' {
            try {
                Write-OcDiffCommand -Path $arguments
            }
            catch {
                Write-OcError $_.Exception.Message
            }
            $result.Handled = $true
        }
        '/review' {
            try {
                Invoke-OcReviewCommand -Target $arguments
            }
            catch {
                Write-OcError $_.Exception.Message
            }
            $result.Handled = $true
        }
        '/commit' {
            try {
                Invoke-OcCommitCommand -Message $arguments
            }
            catch {
                Write-OcError $_.Exception.Message
            }
            $result.Handled = $true
        }
        '/undo' {
            if ($arguments -match '^(all|everything|\*)$') {
                try {
                    # Restoring every snapshot writes files back, so -ReadOnly refuses it
                    # here as well (the single file case below already did).
                    Assert-OcWritesAllowed -Action 'undo a file change' -ReadOnly ([bool]$script:PermissionOptions.ReadOnly)
                    $undoAll = Undo-OcAllSnapshots
                    $restored = [int]$undoAll.Restored
                    if ($restored -eq 0 -and -not $undoAll.Reason) { Write-OcInfo 'There is no file change to undo in this session.' }
                    elseif ($undoAll.Reason) {
                        if ($restored -gt 0) { Write-OcSuccess ("Restored $restored file change(s).") }
                        Write-OcError ("$($undoAll.FailedPath): $($undoAll.Reason)")
                        Write-OcInfo 'The snapshot that failed was kept, so you can retry it.'
                    }
                    else { Write-OcSuccess ("Restored $restored file change(s).") }
                }
                catch {
                    Write-OcError $_.Exception.Message
                }
            }
            else {
                try {
                    Assert-OcWritesAllowed -Action 'undo a file change' -ReadOnly ([bool]$script:PermissionOptions.ReadOnly)
                    $entry = Undo-OcSnapshot
                    Write-OcSuccess (Get-OcText 'Restored {0}' $entry.path)
                }
                catch {
                    Write-OcError $_.Exception.Message
                }
            }
            $result.Handled = $true
        }
        '/todo' {
            Write-OcTodoPanel -Todos $script:Session.todos
            $result.Handled = $true
        }
        '/memory' {
            $action = 'list'
            $query = ''
            if ($arguments) {
                if ($arguments -match '^search\s+(.+)$') { $action = 'search'; $query = $Matches[1] }
                elseif ($arguments -match '^forget\s+(\S+)$') { $action = 'forget'; $query = $Matches[1] }
                elseif ($arguments -match '^get\s+(\S+)$') { $action = 'get'; $query = $Matches[1] }
                elseif ($arguments -match '^list$') { $action = 'list' }
            }
            $params = @{ action = $action }
            if ($action -eq 'search') { $params.query = $query }
            if ($action -in @('forget', 'get')) { $params.id = $query }
            Write-OcColorLine -Text (Invoke-OcMemoryAction -Arguments $params) -Color 'muted'
            $result.Handled = $true
        }
        '/remember' {
            if (-not $arguments) {
                Write-OcWarning 'Usage: /remember <text>'
            }
            else {
                try {
                    $entry = Add-OcMemory -Title $arguments -Content $arguments -Scope 'project'
                    Write-OcSuccess (Get-OcText 'Saved {0}' $entry.id)
                }
                catch {
                    Write-OcError $_.Exception.Message
                }
            }
            $result.Handled = $true
        }
        '/skills' {
            try {
                $skills = @(Get-OcSkills)
                if ($skills.Count -eq 0) {
                    Write-OcInfo 'No skills found. Add SKILL.md under .opencode/skills or ~/.topt/skills.'
                }
                else {
                    Write-OcBlankLine
                    foreach ($skill in $skills) {
                        Write-OcColor -Text ('  ' + $skill.name.PadRight(24)) -Color 'prompt'
                        Write-OcColorLine -Text $skill.description -Color 'muted'
                    }
                    Write-OcBlankLine
                }
            }
            catch {
                Write-OcError $_.Exception.Message
            }
            $result.Handled = $true
        }
        '/skill' {
            if (-not $arguments) {
                Write-OcWarning 'Usage: /skill <name>'
            }
            else {
                try {
                    $content = Get-OcSkillContent -Name $arguments
                    Write-OcColorLine -Text $content -Color 'muted'
                }
                catch {
                    Write-OcError $_.Exception.Message
                }
            }
            $result.Handled = $true
        }
        '/plugins' {
            $plugins = @(Get-OcPluginList)
            if ($plugins.Count -eq 0) {
                Write-OcInfo 'No plugins loaded. Put .ps1 plugins in ~/.topt/plugins or list them in config.plugins.'
            }
            else {
                Write-OcBlankLine
                foreach ($plugin in $plugins) {
                    Write-OcColor -Text ('  ' + $plugin.name.PadRight(20)) -Color 'prompt'
                    Write-OcColorLine -Text ("hooks=$($plugin.hooks) tools=$($plugin.tools)  $($plugin.path)") -Color 'muted'
                }
                Write-OcBlankLine
            }
            $result.Handled = $true
        }
        '/mcp' {
            if ($arguments -match '^restart\s+(\S+)$') {
                try {
                    [void](Restart-OcMcpServer -Name $Matches[1])
                    Write-OcSuccess (Get-OcText 'Restarted MCP {0}' $Matches[1])
                }
                catch {
                    Write-OcError $_.Exception.Message
                }
            }
            else {
                $servers = @(Get-OcMcpStatus)
                if ($servers.Count -eq 0) {
                    Write-OcInfo 'No MCP servers connected. Configure mcp in opencode.json.'
                }
                else {
                    Write-OcBlankLine
                    foreach ($server in $servers) {
                        Write-OcColor -Text ('  ' + $server.name.PadRight(20)) -Color 'prompt'
                        Write-OcColorLine -Text ("running=$($server.running) tools=$($server.tools)") -Color 'muted'
                    }
                    Write-OcBlankLine
                }
            }
            $result.Handled = $true
        }
        '/doctor' {
            if ($arguments -and $arguments -ne 'online') {
                Write-OcWarning 'Usage: /doctor [online]'
            }
            else {
                $report = Get-OcDoctorReport -UseCurrent -Online:($arguments -eq 'online')
                Write-OcColorLine -Text (Format-OcDoctorReport -Report $report) -Color 'muted' -NoTranslate
            }
            $result.Handled = $true
        }
        '/context' {
            Write-OcColorLine -Text (Format-OcContextReport -Report (Get-OcContextReport)) -Color 'muted' -NoTranslate
            $result.Handled = $true
        }
        '/status' {
            Write-OcStatusCommand
            $result.Handled = $true
        }
        '/init' {
            # Creating AGENTS.md writes into the project, so -ReadOnly refuses it.
            Assert-OcWritesAllowed -Action 'create AGENTS.md' -ReadOnly ([bool]$script:PermissionOptions.ReadOnly)
            $path = Join-Path (Get-OcProjectRoot) 'AGENTS.md'
            if (Test-Path -LiteralPath $path) {
                Write-OcWarning "AGENTS.md already exists: $path"
            }
            else {
                $template = @'
# AGENTS.md

## Project

Describe what this project does and where the important code lives.

## Commands

- Build:
- Test:
- Lint:

## Conventions

- Code style:
- Files and directories to avoid:
- Review and verification expectations:
'@
                Write-OcTextFile -Path $path -Text ($template + [Environment]::NewLine)
                Write-OcSuccess "Created $path"
            }
            $result.Handled = $true
        }
        '/export' {
            # The transcript goes into the workspace itself, so the next session can
            # simply read it back in (thinking, replies and tool results included).
            # /export <path> picks another file; a read-only session stays out of the
            # workspace and writes into the data directory instead.
            try {
                $exportPath = ''
                if ($arguments) {
                    $exportPath = $arguments.Trim().Trim('"', "'")
                    if ($exportPath -and -not [System.IO.Path]::IsPathRooted($exportPath)) {
                        $exportPath = Join-Path (Get-OcProjectRoot) $exportPath
                    }
                    if ($exportPath) { $exportPath = [System.IO.Path]::GetFullPath($exportPath) }
                }
                $readOnly = $false
                if ($script:PermissionOptions) { $readOnly = [bool]$script:PermissionOptions.ReadOnly }
                $path = Export-OcSessionMarkdown -Path $exportPath -ReadOnly:$readOnly
                Write-OcSuccess (Get-OcText 'Exported to {0}' @($path))
                $inWorkspace = $true
                try { $inWorkspace = Test-OcPathWithin -Path $path -Root (Get-OcProjectRoot) } catch { $inWorkspace = $false }
                if (-not $inWorkspace) {
                    Write-OcInfo (Get-OcText 'The session is read-only, so the export went to the data directory instead of the workspace.')
                }
                elseif (-not $readOnly) {
                    Write-OcInfo (Get-OcText '/commit runs git add -A, so it would include this file; add it to .gitignore if you do not want that.')
                }
            }
            catch {
                Write-OcError $_.Exception.Message
            }
            $result.Handled = $true
        }
        '/output' {
            $config = Get-OcConfig
            $currentChars = [int]$config.options.maxToolOutput
            $currentLines = [int]$config.options.maxToolOutputLines
            $currentRead = [int]$config.options.maxReadLines
            if (-not $arguments) {
                Write-OcInfo (Get-OcText 'Tool output limits: {0} chars, {1} lines, {2} read lines (0 = unlimited).' @($currentChars, $currentLines, $currentRead))
                Write-OcInfo (Get-OcText 'Usage: /output <chars> [lines] [readLines]')
            }
            else {
                $parts = @($arguments -split '\s+' | Where-Object { $_ })
                $values = @($currentChars, $currentLines, $currentRead)
                $valid = $parts.Count -ge 1 -and $parts.Count -le 3
                for ($index = 0; $index -lt $parts.Count -and $valid; $index++) {
                    $number = 0
                    if ([int]::TryParse([string]$parts[$index], [ref]$number) -and $number -ge 0) {
                        $values[$index] = $number
                    }
                    else {
                        $valid = $false
                    }
                }
                if (-not $valid) {
                    Write-OcWarning (Get-OcText 'Usage: /output <chars> [lines] [readLines]')
                }
                else {
                    $config.options.maxToolOutput = $values[0]
                    $config.options.maxToolOutputLines = $values[1]
                    $config.options.maxReadLines = $values[2]
                    [void](Save-OcUserConfig -Patch @{ options = @{ maxToolOutput = $values[0]; maxToolOutputLines = $values[1]; maxReadLines = $values[2] } })
                    Write-OcSuccess (Get-OcText 'Tool output limits set to {0} chars / {1} lines / {2} read lines (0 = unlimited).' @($values[0], $values[1], $values[2]))
                }
            }
            $result.Handled = $true
        }
        '/theme' {
            if ($arguments -in @('dark', 'light')) {
                $script:Config.ui.theme = $arguments
                Initialize-OcTheme -Theme $arguments -NoColor:(-not (Test-OcAnsiEnabled))
                Write-OcSuccess "Theme set to $arguments"
            }
            else {
                Write-OcWarning 'Usage: /theme dark|light'
            }
            $result.Handled = $true
        }
        '/language' {
            if (-not $arguments) {
                Write-OcInfo (Get-OcText 'Current language: {0}' (Get-OcLanguage))
                Write-OcInfo 'Usage: /language en|zh'
            }
            else {
                try {
                    $language = ConvertTo-OcLanguageCode -Language $arguments
                    $script:Config.ui.language = $language
                    [void](Save-OcUserConfig -Patch @{ ui = @{ language = $language } })
                    Write-OcSuccess (Get-OcText 'Language set to {0}' $language)
                }
                catch {
                    Write-OcError $_.Exception.Message
                }
            }
            $result.Handled = $true
        }
        '/paste' {
            Write-OcInfo 'Use /paste at the prompt; it enters multi-line input mode.'
            $result.Handled = $true
        }
        '/clear' {
            [Console]::Clear()
            $result.Handled = $true
        }
        '/exit' {
            $result.Handled = $true
            $result.Exit = $true
        }
        '/quit' {
            $result.Handled = $true
            $result.Exit = $true
        }
        default {
            $custom = Find-OcCustomCommand -Name $command
            if ($custom) {
                $result.Handled = $true
                $result.Text = Expand-OcCustomCommand -Command $custom -Arguments $arguments
                if ($custom.agent) { $result.Agent = $custom.agent }
                if ($custom.model) { $result.Model = $custom.model }
                return $result
            }
            Write-OcWarning "Unknown command: $command. Use /help."
            $result.Handled = $true
        }
    }

    return $result
}
