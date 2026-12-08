# Offline diagnostics and metadata-only context snapshots. PowerShell 5.1 compatible.
# Nothing here loads plugins, starts MCP, edits workspace files or calls a model by default.
$script:OcContextSnapshot = $null
$script:OcContextSink = $null

function Get-OcDiagnosticDataRoot {
    if ($script:OcDataDir) { return [string]$script:OcDataDir }
    if ($env:OPENCODE_PS_HOME) { return (Resolve-OcPath -Path $env:OPENCODE_PS_HOME -Base (Get-Location).Path) }
    $homeDirectory = $HOME
    if (-not $homeDirectory) { $homeDirectory = [Environment]::GetFolderPath('UserProfile') }
    return (Join-Path $homeDirectory '.topt')
}

function Protect-OcDiagnosticText {
    param([string]$Text, $Secrets = @(), [int]$Limit = 400)
    if ($null -eq $Text) { return '' }
    $safe = $Text.Replace("`r", ' ').Replace("`n", ' ')
    foreach ($secret in @($Secrets)) {
        if (-not [string]::IsNullOrEmpty([string]$secret)) { $safe = $safe.Replace([string]$secret, '[redacted]') }
    }
    $safe = [regex]::Replace($safe, '(?i)\bBearer\s+\S+', 'Bearer [redacted]')
    $safe = [regex]::Replace($safe, '\b(?:sk-[A-Za-z0-9_-]{6,}|gh[pousr]_[A-Za-z0-9_]{8,}|eyJ[A-Za-z0-9_-]{12,}\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)?)', '[redacted]')
    $safe = [regex]::Replace($safe, '(?i)((?:api[_-]?key|password|secret|token)\s*[:=]\s*)[^,;\s]+', '$1[redacted]')
    $safe = $safe.Replace('`', '').Replace('|', '/')
    if ($Limit -gt 0 -and $safe.Length -gt $Limit) { $safe = $safe.Substring(0, $Limit) + '...' }
    return $safe
}

function Get-OcDiagnosticLabel {
    param([string]$Key, [string]$Language = 'en')
    if ($Language -eq 'zh') {
        $dictionary = Get-OcTextDictionary
        if ($dictionary.ContainsKey($Key)) { return [string]$dictionary[$Key] }
    }
    return $Key
}

function Get-OcDoctorReport {
    param($Options = @{}, [switch]$Online, [switch]$UseCurrent)
    if ($null -eq $Options) { $Options = @{} }
    $checks = New-Object System.Collections.Generic.List[object]
    $report = @{ version = 1; kind = 'doctor'; generatedAt = Get-OcNowIso; online = [bool]$Online; language = 'en'; readyForChat = $false; checks = @() }
    $add = {
        param($id, $status, $message)
        [void]$checks.Add(@{ id = [string]$id; status = [string]$status; message = [string]$message })
    }
    $saved = @{ Config = $script:Config; ProjectRoot = $script:ProjectRoot; ModelCache = $script:ModelCache; AppOptions = $script:AppOptions; OcDataDir = $script:OcDataDir; OcDebug = $script:OcDebug; OcLogOnceKeys = $script:OcLogOnceKeys; Quiet = $script:OcDiagnosticQuiet }
    $secrets = New-Object System.Collections.Generic.List[string]
    $model = $null
    $config = $null
    try {
        $script:OcDiagnosticQuiet = $true
        $script:OcDebug = $false
        $script:OcLogOnceKeys = @{}
        $dataRoot = Get-OcDiagnosticDataRoot
        # Cache the name only: Get-OcDataDir must not create/migrate directories in a check.
        $script:OcDataDir = $dataRoot
        & $add 'runtime.powershell' $(if ($PSVersionTable.PSVersion -ge [version]'5.1') { 'ok' } else { 'error' }) ('PowerShell ' + $PSVersionTable.PSVersion.ToString())
        $edition = 'Desktop'
        if ($PSVersionTable.PSEdition) { $edition = [string]$PSVersionTable.PSEdition }
        & $add 'runtime.edition' 'ok' ('Edition: ' + $edition + '; CLR: ' + [Environment]::Version.ToString())
        & $add 'runtime.language' $(if ([string]$ExecutionContext.SessionState.LanguageMode -eq 'FullLanguage') { 'ok' } else { 'warning' }) ('Language mode: ' + [string]$ExecutionContext.SessionState.LanguageMode + '. This is not an OS sandbox.')
        if ((Test-Path -LiteralPath $dataRoot) -and (-not (Test-Path -LiteralPath $dataRoot -PathType Container))) {
            & $add 'data.path' 'error' 'The configured data path is a file, not a directory.'
        }
        & $add 'data.directory' $(if (Test-Path -LiteralPath $dataRoot -PathType Container) { 'ok' } else { 'warning' }) $(if (Test-Path -LiteralPath $dataRoot -PathType Container) { 'Data directory exists; write permissions were not probed.' } else { 'Data directory is absent; diagnostics did not create or migrate it.' })
        if ($UseCurrent -and $script:Config) {
            $config = $script:Config
            & $add 'configuration' 'ok' 'Inspecting the current effective configuration.'
        }
        else {
            $temporaryOptions = @{ Project = $Options.Project; Config = $Options.Config; Model = $Options.Model; Agent = $Options.Agent; TrustProject = $false; MaxToolOutput = -1; MaxToolOutputLines = -1 }
            $script:AppOptions = $temporaryOptions
            $project = (Get-Location).Path
            if ($temporaryOptions.Project) { $project = Resolve-OcPath -Path ([string]$temporaryOptions.Project) -Base (Get-Location).Path }
            if (-not (Test-Path -LiteralPath $project -PathType Container)) {
                & $add 'project.directory' 'error' 'Project directory is missing or is not a directory.'
            }
            else {
                & $add 'project.directory' 'ok' (Protect-OcDiagnosticText -Text $project)
                $parseable = $true
                try { $configFiles = @(Get-OcConfigFiles -ProjectRoot $project -Explicit ([string]$temporaryOptions.Config)) }
                catch { $parseable = $false; $configFiles = @(); & $add 'configuration.files' 'error' 'An explicit configuration path could not be resolved or does not exist.' }
                foreach ($file in $configFiles) {
                    try {
                        $item = Get-Item -LiteralPath $file -ErrorAction Stop
                        if ($item.PSIsContainer -or $item.Length -gt 2MB) { throw 'Unsupported diagnostic input.' }
                        $raw = Read-OcJsonFile -Path $file
                        if ($null -ne $raw -and $raw -isnot [System.Collections.IDictionary]) { throw 'Configuration root must be an object.' }
                        & $add 'configuration.file' 'ok' ('Parsed: ' + (Protect-OcDiagnosticText -Text $file))
                    }
                    catch {
                        $parseable = $false
                        # Do not echo parser text: it can contain an invalid secret value.
                        & $add 'configuration.file' 'error' ('Could not inspect: ' + (Protect-OcDiagnosticText -Text $file) + '. Check JSONC syntax, object root and the 2 MiB diagnostic limit.')
                    }
                }
                if ($parseable) {
                    try { $config = Initialize-OcConfig -Options $temporaryOptions; & $add 'configuration' 'ok' 'Configuration parsed and normalized without trusting this project.' }
                    catch { & $add 'configuration' 'error' 'Configuration normalization failed. Check model/agent references and scalar option types; raw values are intentionally omitted.' }
                }
            }
        }
        if ($config) {
            if ($config.ui.language) { $report.language = Get-OcLanguage }
            $readyProviders = 0
            foreach ($id in @($config.providers.Keys)) {
                $provider = $config.providers[$id]
                $key = Get-OcProviderApiKey -Provider $provider
                if ($key) { [void]$secrets.Add([string]$key) }
                if ($key) { $readyProviders++ }
                elseif ($provider.models.Count -gt 0 -and (Test-OcProviderAvailable -Provider $provider)) { $readyProviders++ }
            }
            & $add 'credentials' $(if ($readyProviders -gt 0) { 'ok' } else { 'warning' }) $(if ($readyProviders -gt 0) { 'At least one provider has credentials or an explicitly configured local/CLI auth mode.' } else { 'No usable credentials detected. Run /connect; key values are never printed.' })
            $reference = [string]$config.model
            $agentName = [string]$Options.Agent
            if ($UseCurrent -and $script:CurrentAgent) { $agentName = [string]$script:CurrentAgent }
            if ($agentName -and (-not $config.agents.ContainsKey($agentName))) {
                & $add 'agent' 'error' 'The selected agent is not defined in the configuration.'
            }
            if ($agentName -and $config.agents.ContainsKey($agentName) -and $config.agents[$agentName].model) { $reference = [string]$config.agents[$agentName].model }
            if ($UseCurrent -and $script:Session -and $script:Session.model) { $reference = [string]$script:Session.model }
            if ($Options.Model) { $reference = [string]$Options.Model }
            $available = @(Get-OcAvailableModels)
            if ($reference) { $model = @($available | Where-Object { $_.display -eq $reference } | Select-Object -First 1) | Select-Object -First 1 }
            elseif ($available.Count -gt 0) { $model = $available[0] }
            if ($model) {
                & $add 'model' 'ok' ('Local model definition: ' + [string]$model.display + '. Connectivity is not implied.')
                $report.readyForChat = $true
            }
            else { & $add 'model' 'warning' 'No usable local model definition. Configure a model or use /models refresh explicitly; diagnostics never discovers models automatically.' }
            & $add 'project.trust' 'ok' $(if (Test-OcProjectTrusted -ProjectRoot $config.projectRoot) { 'Project is already trusted; diagnostics did not grant new trust.' } else { 'Project is not trusted; project executable/security overrides remain filtered.' })
        }
        foreach ($command in @('git', 'rg', 'databricks')) {
            $found = @(Get-Command -Name $command -CommandType Application -ErrorAction SilentlyContinue)
            & $add ('optional.' + $command) $(if ($found.Count -gt 0) { 'ok' } else { 'skipped' }) $(if ($found.Count -gt 0) { $command + ' is on PATH.' } else { $command + ' is optional and was not installed by diagnostics.' })
        }
        & $add 'network.policy' 'skipped' 'No DNS, certificate or proxy connectivity probe unless online was explicitly requested. TLS verification and system policy are not changed.'
        if ($Online) {
            if (-not $model) { & $add 'connection' 'warning' 'Online probe skipped: select a usable local model definition first.' }
            else {
                $probeProvider = ConvertTo-OcHashtable -InputObject $model.providerConfig
                $probeModel = ConvertTo-OcHashtable -InputObject $model
                # Prevent custom request bodies from replacing probe messages, budgets or tools.
                $probeProvider.body = @{}
                $probeModel.body = @{}
                $probeModel.output = 32
                $probeModel.reasoning = $false
                $probeModel.reasoningEfforts = @()
                try {
                    $response = Invoke-OcChat -Provider $probeProvider -Model $probeModel -Messages @(@{ role = 'user'; content = 'Reply briefly with OK.' }) -Tools @() -Options @{ SkipProductBudget = $true; MaxTokens = 32; ReasoningEffort = 'none'; RequestTimeout = 15; ChunkTimeout = 15 }
                    & $add 'connection' 'ok' 'Explicit online probe completed. It sent no project files, history, skills or memories. It may incur provider charges.'
                }
                catch {
                    $code = 0
                    try { $code = [int]$_.Exception.Data['StatusCode'] } catch { }
                    $report.readyForChat = $false
                    & $add 'connection' 'error' ('Explicit online probe failed (HTTP ' + $code + '). Check authentication, endpoint, proxy and certificate trust. Raw responses are omitted; custom request-body overrides were not sent.')
                }
            }
        }
        else { & $add 'connection' 'skipped' 'Offline check only. /doctor online or -DoctorOnline is explicit consent for a small model request.' }
    }
    catch { & $add 'diagnostic' 'error' 'Diagnostics could not complete; no raw exception, configuration values or provider response was exported.' }
    finally {
        $script:Config = $saved.Config; $script:ProjectRoot = $saved.ProjectRoot; $script:ModelCache = $saved.ModelCache
        $script:AppOptions = $saved.AppOptions; $script:OcDataDir = $saved.OcDataDir; $script:OcDebug = $saved.OcDebug
        $script:OcLogOnceKeys = $saved.OcLogOnceKeys; $script:OcDiagnosticQuiet = $saved.Quiet
    }
    foreach ($check in $checks) { $check.message = Protect-OcDiagnosticText -Text $check.message -Secrets $secrets.ToArray() }
    $report.checks = $checks.ToArray()
    $report.errors = @($report.checks | Where-Object { $_.status -eq 'error' }).Count
    $report.warnings = @($report.checks | Where-Object { $_.status -eq 'warning' }).Count
    $report.ok = ($report.errors -eq 0)
    if (-not $report.ok) { $report.readyForChat = $false }
    return $report
}

function Format-OcDoctorReport {
    param($Report)
    $lang = [string]$Report.language
    $lines = @(('### ' + (Get-OcDiagnosticLabel 'Environment self-check' $lang)), '')
    $lines += (Get-OcDiagnosticLabel 'No model request is made unless online is explicitly selected.' $lang)
    $lines += ''
    $lines += '| Check | Status | Detail |'
    $lines += '| --- | --- | --- |'
    foreach ($check in @($Report.checks)) {
        $lines += ('| `' + $check.id + '` | ' + $check.status + ' | ' + (Protect-OcDiagnosticText -Text $check.message) + ' |')
    }
    $lines += ''
    $lines += ('Errors: ' + $Report.errors + '; warnings: ' + $Report.warnings + '; local model ready: ' + $Report.readyForChat)
    return ($lines -join "`n")
}

function Add-OcContextSource {
    param($Sources, [string]$Kind, [string]$Name, [string]$Status = 'included', [int]$Characters = 0, [string]$Reason = '')
    if ($null -eq $Sources) { return }
    [void]$Sources.Add(@{ kind = $Kind; name = (Protect-OcDiagnosticText -Text $Name); status = $Status; characters = [Math]::Max(0, $Characters); reason = (Protect-OcDiagnosticText -Text $Reason) })
}

function Set-OcContextSink {
    param([scriptblock]$Sink = $null)
    $script:OcContextSink = $Sink
}

function Set-OcContextSnapshot {
    param($Messages, $Sources, $Tools, $Model, [string]$AgentName, $Session)
    $roles = @{}
    $characters = 0
    $images = 0
    foreach ($message in @($Messages)) {
        if ($null -eq $message) { continue }
        $role = [string]$message.role
        if (-not $roles.ContainsKey($role)) { $roles[$role] = 0 }
        $roles[$role]++
        $characters += ([string]$message.content).Length
        $images += @($message.attachments | Where-Object { $null -ne $_ }).Count
    }
    $sourceItems = @()
    if ($null -ne $Sources) { $sourceItems = @($Sources.ToArray()) }
    $toolCount = @($Tools | Where-Object { $null -ne $_ }).Count
    $toolTokens = 0
    if ($toolCount -gt 0) { $toolTokens = Get-OcTokenEstimate -Text (ConvertTo-OcJson -InputObject $Tools) }
    $sessionId = ''
    if ($Session) { $sessionId = [string]$Session.id }
    $snapshot = @{ version = 1; kind = 'context'; mode = 'last-request'; capturedAt = Get-OcNowIso; sessionId = $sessionId; projectHash = Get-OcProjectHash -Path (Get-OcProjectRoot); model = (Protect-OcDiagnosticText -Text ([string]$Model.display)); agent = $AgentName; messageCount = @($Messages).Count; characters = $characters; images = $images; estimatedTokens = ((Get-OcMessagesTokens -Messages $Messages) + $toolTokens); toolCount = $toolCount; roles = $roles; sources = $sourceItems }
    $script:OcContextSnapshot = $snapshot
    if ($Session -is [System.Collections.IDictionary]) { $Session['context'] = $snapshot }
    if ($null -ne $script:OcContextSink) {
        try { & $script:OcContextSink $snapshot | Out-Null } catch { Write-OcLog -Level 'WARN' -Message 'Context metadata sink failed; the model request was not changed.' }
    }
}


function ConvertTo-OcContextMetadata {
    param($Snapshot)
    $clean = @{ version = 1; kind = 'context'; mode = 'last-request' }
    foreach ($field in @('capturedAt', 'sessionId', 'projectHash', 'model', 'agent')) {
        $clean[$field] = Protect-OcDiagnosticText -Text ([string]$Snapshot[$field])
    }
    foreach ($field in @('messageCount', 'characters', 'images', 'estimatedTokens', 'toolCount')) {
        $number = 0
        [void][int]::TryParse([string]$Snapshot[$field], [ref]$number)
        $clean[$field] = [Math]::Max(0, $number)
    }
    $clean.roles = @{}
    if ($Snapshot.roles -is [System.Collections.IDictionary]) {
        foreach ($role in @('system', 'user', 'assistant', 'tool')) {
            if ($Snapshot.roles.Contains($role)) {
                $number = 0; [void][int]::TryParse([string]$Snapshot.roles[$role], [ref]$number)
                $clean.roles[$role] = [Math]::Max(0, $number)
            }
        }
    }
    $sources = New-Object System.Collections.Generic.List[object]
    foreach ($item in @($Snapshot.sources | Select-Object -First 200)) {
        if ($item -isnot [System.Collections.IDictionary]) { continue }
        $number = 0; [void][int]::TryParse([string]$item.characters, [ref]$number)
        [void]$sources.Add(@{ kind = (Protect-OcDiagnosticText -Text ([string]$item.kind)); name = (Protect-OcDiagnosticText -Text ([string]$item.name)); status = (Protect-OcDiagnosticText -Text ([string]$item.status)); characters = [Math]::Max(0, $number); reason = (Protect-OcDiagnosticText -Text ([string]$item.reason)) })
    }
    $clean.sources = $sources.ToArray()
    return $clean
}

function Get-OcContextReport {
    param($Snapshot = $null)
    $config = Get-OcConfig
    $session = $script:Session
    $sessionId = ''
    if ($session) { $sessionId = [string]$session.id }
    $projectHash = Get-OcProjectHash -Path (Get-OcProjectRoot)
    foreach ($candidate in @($Snapshot, $script:OcContextSnapshot, $(if ($session) { $session.context }))) {
        if ($candidate -is [System.Collections.IDictionary] -and $candidate.sessionId -eq $sessionId -and $candidate.projectHash -eq $projectHash) {
            $report = ConvertTo-OcContextMetadata -Snapshot $candidate
            $report['language'] = Get-OcLanguage
            $report['storedMessageCount'] = $(if ($session) { @($session.messages).Count } else { 0 })
            return $report
        }
    }
    # Before the first request: inventory paths/roots, without reading their contents.
    $sources = New-Object System.Collections.Generic.List[object]
    $root = Get-OcProjectRoot
    $dataRoot = Get-OcDiagnosticDataRoot
    $seen = @{}
    foreach ($pathValue in (@($config.instructions) + @(Join-Path $dataRoot 'AGENTS.md'))) {
        if (-not $pathValue) { continue }
        try { $path = Resolve-OcPath -Path ([string]$pathValue) -Base $root } catch { continue }
        if ($seen.ContainsKey($path.ToLowerInvariant())) { continue }
        $seen[$path.ToLowerInvariant()] = $true
        $status = 'not-read'
        $reason = 'Inventory only; not yet included in a model request.'
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { $status = 'missing'; $reason = 'File is absent.' }
        elseif ((-not (Test-OcPathWithin -Path $path -Root $root)) -and (-not (Test-OcPathWithin -Path $path -Root $dataRoot))) { $status = 'excluded'; $reason = 'Outside project and data roots.' }
        elseif (Test-OcSensitivePath -Path $path -FollowLinks) { $status = 'excluded'; $reason = 'Sensitive file.' }
        Add-OcContextSource -Sources $sources -Kind 'instruction' -Name (Format-OcPath -Path $path -Root $root) -Status $status -Reason $reason
    }
    $oldDataRoot = $script:OcDataDir
    try {
        $script:OcDataDir = $dataRoot
        $skillEntries = @(Get-OcSkillSearchPaths)
    }
    finally { $script:OcDataDir = $oldDataRoot }
    foreach ($entry in $skillEntries) {
        $status = 'not-read'
        if (-not (Test-Path -LiteralPath $entry.Path)) { $status = 'missing' }
        elseif (-not (Test-OcContextRoot -Path $entry.Path -AuthorityRoot $entry.AuthorityRoot)) { $status = 'excluded' }
        Add-OcContextSource -Sources $sources -Kind 'skill-root' -Name ([string]$entry.Path) -Status $status -Reason ('Source: ' + [string]$entry.Source + '; contents were not read by this command.')
    }
    Add-OcContextSource -Sources $sources -Kind 'memory-policy' -Name 'project/global' -Status 'not-read' -Reason 'Memory selection is query-dependent; this command does not open memory contents.'
    return @{ version = 1; kind = 'context'; mode = 'inventory'; capturedAt = Get-OcNowIso; language = Get-OcLanguage; sessionId = $sessionId; projectHash = $projectHash; messageCount = 0; storedMessageCount = $(if ($session) { @($session.messages).Count } else { 0 }); estimatedTokens = 0; toolCount = 0; images = 0; sources = $sources.ToArray() }
}

function Format-OcContextReport {
    param($Report)
    $lang = [string]$Report.language
    $lines = @(('### ' + (Get-OcDiagnosticLabel 'Context source inventory' $lang)), '')
    if ($Report.mode -eq 'last-request') {
        $lines += (Get-OcDiagnosticLabel 'Metadata from the last constructed model request, not a full wire audit or a future-request guarantee.' $lang)
        $lines += ''
        $lines += ('- Captured: ' + $Report.capturedAt)
        $lines += ('- Model: `' + (Protect-OcDiagnosticText -Text ([string]$Report.model)) + '`')
        $lines += ('- Messages: ' + $Report.messageCount + '; tools: ' + $Report.toolCount + '; images: ' + $Report.images)
        $lines += ('- Estimated tokens (including tool schemas): ' + $Report.estimatedTokens)
    }
    else { $lines += (Get-OcDiagnosticLabel 'No model request snapshot yet. Paths below are inventory only; no file contents were loaded.' $lang) }
    $lines += ''
    $lines += '| Source | Name | State | Characters | Note |'
    $lines += '| --- | --- | --- | --- | --- |'
    foreach ($source in @($Report.sources)) {
        $lines += ('| ' + $source.kind + ' | `' + (Protect-OcDiagnosticText -Text ([string]$source.name)) + '` | ' + $source.status + ' | ' + $source.characters + ' | ' + (Protect-OcDiagnosticText -Text ([string]$source.reason)) + ' |')
    }
    $lines += ''
    $lines += (Get-OcDiagnosticLabel 'This report omits file bodies, memory contents, image data and credentials. Token counts are estimates; it is not DLP or an OS sandbox.' $lang)
    return ($lines -join "`n")
}
