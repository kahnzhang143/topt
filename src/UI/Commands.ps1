# Slash commands.

function Get-OcSlashCommandList {
    return @(
        @{ name = '/help'; description = 'Show commands and tips' },
        @{ name = '/model'; description = 'Show or switch the current model' },
        @{ name = '/models'; description = 'List models; add refresh to discover' },
        @{ name = '/connect'; description = 'Configure a provider or Databricks OAuth' },
        @{ name = '/agent'; description = 'Switch build, plan or explore agent' },
        @{ name = '/new'; description = 'Start a new session' },
        @{ name = '/sessions'; description = 'List and resume sessions' },
        @{ name = '/compact'; description = 'Compact the conversation context' },
        @{ name = '/undo'; description = 'Restore the last file change' },
        @{ name = '/todo'; description = 'Show the session todo list' },
        @{ name = '/memory'; description = 'List, search or forget memories' },
        @{ name = '/remember'; description = 'Save a memory' },
        @{ name = '/skills'; description = 'List available skills' },
        @{ name = '/skill'; description = 'Show a skill body' },
        @{ name = '/plugins'; description = 'List loaded plugins' },
        @{ name = '/mcp'; description = 'Show MCP servers; restart <name>' },
        @{ name = '/status'; description = 'Show configuration and session status' },
        @{ name = '/init'; description = 'Create an AGENTS.md template' },
        @{ name = '/export'; description = 'Export the session to Markdown' },
        @{ name = '/paste'; description = 'Enter multi-line input' },
        @{ name = '/theme'; description = 'Switch dark or light theme' },
        @{ name = '/clear'; description = 'Clear the screen' },
        @{ name = '/exit'; description = 'Exit OpenCode-PS' }
    )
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
        Write-OcColorLine -Text ("  tokens     in=" + $session.usage.input + " out=" + $session.usage.output) -Color 'muted'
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

function Connect-OcProviderInteractive {
    param([string]$ProviderId = '')

    $config = Get-OcConfig
    if (-not $ProviderId) {
        $ids = @($config.providers.Keys | Sort-Object)
        Write-OcInfo ('Providers: ' + ($ids -join ', '))
        $ProviderId = Read-Host 'Provider id'
    }
    if (-not $ProviderId) { return }
    if ($ProviderId -eq 'databricks') {
        Connect-OcDatabricks -Provider $config.providers['databricks']
        return
    }
    if (-not $config.providers.ContainsKey($ProviderId)) {
        Write-OcError "Unknown provider: $ProviderId"
        return
    }

    $provider = $config.providers[$ProviderId]
    if ($provider.requiresKey -eq $false) {
        Write-OcSuccess "$ProviderId does not require an API key."
        Write-OcInfo ("baseURL: " + $provider.baseURL)
        try {
            $count = @(Update-OcProviderModels -ProviderId $ProviderId).Count
            Write-OcSuccess "Discovered $count model(s)."
        }
        catch {
            Write-OcWarning $_.Exception.Message
        }
        return
    }

    Write-OcInfo ("Provider: " + $provider.name + "  (" + $provider.baseURL + ")")
    Write-OcInfo 'The key will be stored in your user config file in plain text.'
    Write-OcInfo 'For better security, set the provider environment variable instead.'
    $secure = Read-Host 'API key (empty to cancel)' -AsSecureString
    $key = ''
    if ($secure) {
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try { $key = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }
    if ([string]::IsNullOrWhiteSpace($key)) {
        Write-OcInfo 'Cancelled; no key saved.'
        return
    }

    $patchProvider = @{
        type    = $provider.type
        baseURL = $provider.baseURL
        apiKey  = $key
    }
    $path = Save-OcUserConfig -Patch @{ providers = @{ $ProviderId = $patchProvider } }
    Write-OcSuccess "Saved $ProviderId to $path"

    $builtin = $null
    $builtins = Get-OcBuiltinProviders
    if ($builtins.ContainsKey($ProviderId)) { $builtin = $builtins[$ProviderId] }
    $config.providers[$ProviderId] = Normalize-OcProvider -Id $ProviderId -Raw $patchProvider -Builtin $builtin

    try {
        $count = @(Update-OcProviderModels -ProviderId $ProviderId).Count
        Write-OcSuccess "Configured $ProviderId; $count model(s) available. Use /models and /model."
    }
    catch {
        Write-OcWarning ("Key saved, but model discovery failed: " + $_.Exception.Message)
    }
}

function Invoke-OcSlashCommand {
    param(
        [string]$Line,
        [string]$AgentName = 'build'
    )

    $trimmed = $Line.Trim()
    $result = @{ Handled = $false; Exit = $false; Text = $null }
    if (-not $trimmed.StartsWith('/')) { return $result }

    $space = $trimmed.IndexOf(' ')
    if ($space -lt 0) {
        $command = $trimmed.ToLowerInvariant()
        $arguments = ''
    }
    else {
        $command = $trimmed.Substring(0, $space).ToLowerInvariant()
        $arguments = $trimmed.Substring($space + 1).Trim()
    }

    switch ($command) {
        '/help' {
            Write-OcHelp
            $result.Handled = $true
        }
        '/model' {
            if (-not $arguments) {
                Write-OcModelList
                try {
                    $current = Get-OcCurrentModel -AgentName $script:CurrentAgent
                    Write-OcSuccess ("Current model: " + $current.display)
                }
                catch {
                    Write-OcWarning $_.Exception.Message
                }
            }
            else {
                try {
                    $model = Resolve-OcModel -Reference $arguments
                    $script:Config.model = $model.display
                    if ($script:Session) { $script:Session.model = $model.display; Save-OcSession }
                    Write-OcSuccess ("Model set to " + $model.display)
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
                foreach ($id in @($config.providers.Keys)) {
                    $provider = $config.providers[$id]
                    if (-not (Test-OcProviderAvailable -Provider $provider)) { continue }
                    if ($id -in @('ollama', 'lmstudio', 'vllm', 'openrouter', 'databricks') -or $provider.discover) {
                        try {
                            $found = @(Update-OcProviderModels -ProviderId $id)
                            Write-OcSuccess ("$id refreshed: " + $found.Count + " model(s)")
                        }
                        catch {
                            Write-OcWarning ("$id refresh failed: " + $_.Exception.Message)
                        }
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
                Write-OcInfo ('Agents: ' + (($config.agents.Keys | Sort-Object) -join ', '))
                Write-OcInfo ('Current agent: ' + $script:CurrentAgent)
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
            Write-OcSuccess ("New session: " + $session.id)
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
                        Write-OcSuccess ('Resumed ' + $script:Session.id)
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
        '/undo' {
            try {
                $entry = Undo-OcSnapshot
                Write-OcSuccess ('Restored ' + $entry.path)
            }
            catch {
                Write-OcError $_.Exception.Message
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
                    Write-OcSuccess ('Saved ' + $entry.id)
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
                    Write-OcInfo 'No skills found. Add SKILL.md under .opencode/skills or ~/.opencode-ps/skills.'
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
                Write-OcInfo 'No plugins loaded. Put .ps1 plugins in ~/.opencode-ps/plugins or list them in config.plugins.'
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
                    Write-OcSuccess ('Restarted MCP ' + $Matches[1])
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
        '/status' {
            Write-OcStatusCommand
            $result.Handled = $true
        }
        '/init' {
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
            try {
                $exportDir = Join-Path (Get-OcDataDir) 'exports'
                if (-not (Test-Path -LiteralPath $exportDir)) { New-Item -ItemType Directory -Force -Path $exportDir | Out-Null }
                $path = Join-Path $exportDir ($script:Session.id + '.md')
                $lines = @("# " + $script:Session.title, '', "Model: $($script:Session.model)", "Session: $($script:Session.id)", '')
                foreach ($message in @($script:Session.messages)) {
                    if ($message.role -eq 'system') { continue }
                    $lines += "## $($message.role)"
                    $lines += ''
                    if ($message.content) { $lines += [string]$message.content }
                    if ($message.tool_calls) {
                        $lines += ''
                        $lines += '```json'
                        $lines += (ConvertTo-OcJson -InputObject $message.tool_calls -Pretty)
                        $lines += '```'
                    }
                    $lines += ''
                }
                Write-OcTextFile -Path $path -Text ($lines -join [Environment]::NewLine)
                Write-OcSuccess "Exported to $path"
            }
            catch {
                Write-OcError $_.Exception.Message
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
            Write-OcWarning "Unknown command: $command. Use /help."
            $result.Handled = $true
        }
    }

    return $result
}
