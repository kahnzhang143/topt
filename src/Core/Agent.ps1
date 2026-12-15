# Agent loop, compaction, REPL and non-interactive entry point.

$script:AppOptions = $null
$script:CancelSource = $null
$script:OcLastTurnStatus = 'running'
$script:OcLastTurnMessage = ''
$script:OcEventSink = $null
$script:OcConsoleEventMode = 'json'
$script:OcStatusPhase = ''

function Set-OcEventSink {
    param([scriptblock]$Sink = $null)
    $script:OcEventSink = $Sink
}

# 'json' keeps the JSONL stream that `-Json` and the tests rely on; 'status' prints
# a short human line per event instead, which is what `-Web` shows in the console.
function Set-OcConsoleEventMode {
    param([string]$Mode)
    if ($Mode -eq 'status' -or $Mode -eq 'json') { $script:OcConsoleEventMode = $Mode }
}

function Format-OcEventStatus {
    param($Event)

    $stamp = (Get-Date).ToString('HH:mm:ss')
    $type = [string]$Event.type

    switch ($type) {
        'user' {
            $text = ([string]$Event.text -replace '\s+', ' ').Trim()
            if ($text.Length -gt 70) { $text = $text.Substring(0, 70) + '...' }
            if (-not $text) { $text = '(empty)' }
            $script:OcStatusPhase = ''
            return "[$stamp] >> $text"
        }
        'reasoning' {
            if ($script:OcStatusPhase -eq 'thinking') { return '' }
            $script:OcStatusPhase = 'thinking'
            return "[$stamp] .. thinking"
        }
        'text' {
            if ($script:OcStatusPhase -eq 'generating') { return '' }
            $script:OcStatusPhase = 'generating'
            return "[$stamp] .. generating"
        }
        'tool' {
            $name = [string]$Event.name
            if (-not $name) { $name = 'tool' }
            $preview = ''
            $argsText = [string]$Event.arguments
            if ($argsText -match '"(?:path|command|query|pattern|url)"\s*:\s*"([^"]{1,60})') { $preview = '  ' + $Matches[1] }
            $script:OcStatusPhase = 'tool'
            return "[$stamp] +- $name running$preview"
        }
        'tool_result' {
            $name = [string]$Event.name
            if (-not $name) { $name = 'tool' }
            $ok = $true
            if ($null -ne $Event.ok) { $ok = [bool]$Event.ok }
            $mark = if ($ok) { 'ok' } else { 'FAILED' }
            if (-not $ok -and [string]$Event.errorCode) { $mark = [string]$Event.errorCode }
            $suffix = ''
            if ($null -ne $Event.ms) { $suffix = ' (' + [int]$Event.ms + ' ms)' }
            $script:OcStatusPhase = 'tool-done'
            return "[$stamp] +- $name $mark$suffix"
        }
        'usage' {
            $parts = @()
            if ($Event.model) { $parts += [string]$Event.model }
            if ($null -ne $Event.input -or $null -ne $Event.output) {
                $parts += ('tok ' + [int]$Event.input + '/' + [int]$Event.output)
            }
            if ($Event.cacheRead) { $parts += ('cache ' + [int]$Event.cacheRead) }
            if ($Event.contextLimit -and $null -ne $Event.contextUsed) {
                $percent = [Math]::Min(100, [Math]::Round(([double]$Event.contextUsed / [int]$Event.contextLimit) * 100))
                $parts += ('ctx ' + $percent + '%')
            }
            if ($Event.seconds) { $parts += ([Math]::Round([double]$Event.seconds, 1).ToString() + 's') }
            if (-not $parts.Count) { return '' }
            return "[$stamp] == " + ($parts -join '  ')
        }
        'error' {
            $message = ([string]$Event.message -replace '\s+', ' ').Trim()
            $script:OcStatusPhase = 'error'
            return "[$stamp] !! $message"
        }
        'cancelled' {
            $script:OcStatusPhase = 'cancelled'
            return "[$stamp] -- cancelled by the user"
        }
        'done' {
            $line = "[$stamp] == turn finished"
            if ($script:OcStatusPhase -eq 'error') { $line = "[$stamp] == turn finished with an error" }
            elseif ($script:OcStatusPhase -eq 'cancelled') { $line = "[$stamp] == turn cancelled" }
            $script:OcStatusPhase = ''
            return $line
        }
        default { return '' }
    }
}

function Write-OcEventStatus {
    param($Event)
    $line = Format-OcEventStatus -Event $Event
    if ($line) { [Console]::Out.WriteLine($line) }
}

function Write-OcJsonEvent {
    param([string]$Type, $Data = $null)

    $payload = @{
        type = $Type
        at   = Get-OcNowIso
    }
    if ($Data -is [System.Collections.IDictionary]) {
        foreach ($key in $Data.Keys) { $payload[$key] = $Data[$key] }
    }
    elseif ($null -ne $Data) {
        $payload.data = $Data
    }

    if ($script:OcEventSink) {
        try { & $script:OcEventSink $payload }
        catch {
            Write-OcLogOnce -Key 'event-sink' -Message "event sink failed: $($_.Exception.Message)"
        }
    }

    if ($script:OcConsoleEventMode -eq 'status') {
        Write-OcEventStatus -Event $payload
    }
    else {
        [Console]::Out.WriteLine((ConvertTo-OcJson -InputObject $payload))
    }
}

function Start-OpenCode {
    param($Options)

    $script:AppOptions = $Options
    [void](Set-OcConfigSource -Path ([string]$Options.Config))
    $projectRoot = (Get-Location).Path
    if ($Options.Project) {
        $projectRoot = Resolve-OcPath -Path $Options.Project -Base (Get-Location).Path
    }

    Initialize-OcLogging -Enabled ([bool]$Options.Debug) -ProjectRoot $projectRoot
    [void](Initialize-OcConfig -Options $Options)

    $colorDisabled = [bool]$Options.NoColor
    if ($Options.Run) { $colorDisabled = $true }
    Initialize-OcTheme -Theme $script:Config.ui.theme -NoColor $colorDisabled

    if ($Options.Run) {
        if ($Options.Json) { Set-OcOutputMode -Mode 'json' } else { Set-OcOutputMode -Mode 'run' }
    }
    else {
        Set-OcOutputMode -Mode 'interactive'
    }

    Set-OcPermissionOptions -Options @{
        Yes            = [bool]$Options.Yes
        ReadOnly       = [bool]$Options.ReadOnly
        NonInteractive = [bool]$Options.Run
    }

    [void](Initialize-OcSession -Options $Options)

    $script:CurrentAgent = $script:Session.agent
    if ($Options.Agent) { $script:CurrentAgent = [string]$Options.Agent }
    if (-not $script:CurrentAgent) { $script:CurrentAgent = 'build' }

    # Computer use (screenshot + mouse/keyboard) is opt-in. The interactive CLI and the web
    # host register it; a one-shot -Run and every subagent runspace never do. The web turn
    # sets its own flag from the server state (see Start-OcWebServer).
    $enableHost = (-not $Options.Run)
    $wantComputer = [bool]$Options.ComputerUse
    if (-not $wantComputer) { $wantComputer = [bool](Get-OcValue -Object $script:Config -Path 'computer.enabled' -Default $false) }
    Set-OcComputerUse -Enabled ($enableHost -and $wantComputer)
    # Computer use was asked for but the module never loaded (an AV/AMSI policy blocking
    # Computer.ps1 is the usual cause). Said here, once, instead of on every module import:
    # a locked-down host is the normal case, so the import itself stays silent.
    if ($enableHost -and $wantComputer -and -not (Test-OcComputerAvailable)) {
        Write-OcWarning (Get-OcText 'Computer use is enabled but unavailable: {0}' (Get-OcComputerUnavailableReason))
    }

    # Builtin tools then plugins, in the one place every host uses (see
    # Initialize-OcHostTools). MCP servers come later in this host, inside the try below.
    Initialize-OcHostTools
    Invoke-OcPluginHook -Name 'OnSessionStart' -Arguments @($script:Session) | Out-Null

    if (-not $Options.Run -and -not $Options.Web) {
        Initialize-OcInput
        Invoke-OcFirstRunSetup
    }

    $exitCode = 1
    try {
        if ($script:Config.mcp -and $script:Config.mcp.Count -gt 0) {
            Initialize-OcMcpServers
        }

        if ($Options.Web) {
            $port = 7788
            if ($Options.WebPort) { $port = [int]$Options.WebPort }
            $exitCode = Start-OcWebServer -Port $port
        }
        elseif ($Options.Run) {
            $exitCode = Invoke-OcRun -Text $Options.Run -Json ([bool]$Options.Json)
        }
        else {
            $exitCode = Invoke-OcRepl
        }
    }
    finally {
        if (-not $Options.Run -and -not $Options.Web) { Restore-OcInput }
        try { Stop-OcMcpServers } catch { }
        Invoke-OcPluginHook -Name 'OnShutdown' -Arguments @($script:Session) | Out-Null
        try { Save-OcSession } catch { }
    }

    return $exitCode
}

function Invoke-OcRun {
    param([string]$Text, [bool]$Json = $false)

    try {
        $model = Get-OcCurrentModel -AgentName $script:CurrentAgent
    }
    catch {
        # The status has to say what happened: the exit code alone leaves a stale "running"
        # (or the previous turn's "completed") behind for anything that reads the status.
        [void](Set-OcTurnStatus -Status 'error' -Message $_.Exception.Message)
        if ($Json) { Write-OcJsonEvent -Type 'error' -Data @{ message = $_.Exception.Message; status = 'error' } }
        else { [Console]::Error.WriteLine('error: ' + $_.Exception.Message) }
        return 1
    }

    if ($Json) {
        Write-OcJsonEvent -Type 'start' -Data @{
            session = $script:Session.id
            model   = $model.display
            agent   = $script:CurrentAgent
            project = Get-OcProjectRoot
        }
    }

    try {
        $result = Invoke-OcAgentTurn -Text $Text -Quiet $true -Json $Json
        $turn = Get-OcTurnStatus
        if ($turn.status -ne 'completed') {
            # A step limit or a cancellation is not a successful run: the exit code has to
            # say so, and automation must not read it as "answered".
            $message = $turn.message
            if (-not $message) { $message = ('The turn ended as: ' + $turn.status) }
            if ($Json) { Write-OcJsonEvent -Type 'error' -Data @{ message = $message; status = $turn.status } }
            else { [Console]::Error.WriteLine('error: ' + $message) }
            if ($turn.status -eq 'limit') { return 2 }
            if ($turn.status -eq 'cancelled') { return 3 }
            return 1
        }
        if ($Json) {
            Write-OcJsonEvent -Type 'result' -Data @{ text = $result }
        }
        return 0
    }
    catch {
        $message = $_.Exception.Message
        Write-OcLog -Level 'ERROR' -Message "run failed: $message"
        if ([string](Get-OcTurnStatus).status -eq 'running') { [void](Set-OcTurnStatus -Status 'error' -Message $message) }
        if ($Json) { Write-OcJsonEvent -Type 'error' -Data @{ message = $message; status = [string](Get-OcTurnStatus).status } }
        else { [Console]::Error.WriteLine('error: ' + $message) }
        return 1
    }
}

function Invoke-OcRepl {
    $modelDisplay = ''
    try { $modelDisplay = (Get-OcCurrentModel -AgentName $script:CurrentAgent).display } catch { }
    Write-OcBanner -ModelDisplay $modelDisplay -ProjectRoot (Get-OcProjectRoot)

    while ($true) {
        try {
            $line = Read-OcUserInput -Prompt '>'
            if ($null -eq $line) { break }
            $line = $line.Trim()
            if (-not $line) { continue }

            if ($line -eq '/paste') {
                $line = Read-OcPasteInput
                if (-not $line) { continue }
            }

            if ($line.StartsWith('!')) {
                $command = $line.Substring(1).Trim()
                if ($command) {
                    Write-OcInfo (Get-OcText 'Running: {0}' $command)
                    $timeoutMs = Get-OcOptionLimit -Key 'bashTimeout' -Default 120000
                    if ($timeoutMs -le 0) { $timeoutMs = 120000 }
                    $output = Invoke-OcPowerShellCommand -Command $command -Cwd (Get-OcProjectRoot) -TimeoutMs $timeoutMs
                    Write-OcColorLine -Text $output -Color 'assistant'
                }
                continue
            }

            if ($line.StartsWith('/')) {
                $commandResult = Invoke-OcSlashCommand -Line $line -AgentName $script:CurrentAgent
                if ($commandResult.Exit) { break }
                if ($commandResult.Text) {
                    $previousAgent = $script:CurrentAgent
                    $previousModel = $null
                    if ($script:Session) { $previousModel = $script:Session.model }
                    try {
                        if ($commandResult.Agent) { $script:CurrentAgent = [string]$commandResult.Agent }
                        if ($commandResult.Model -and $script:Session) {
                            $script:Session.model = [string]$commandResult.Model
                        }
                        [void](Invoke-OcAgentTurn -Text ([string]$commandResult.Text))
                    }
                    finally {
                        $script:CurrentAgent = $previousAgent
                        if ($script:Session) {
                            $script:Session.model = $previousModel
                            Save-OcSession
                        }
                    }
                }
                continue
            }

            [void](Invoke-OcAgentTurn -Text $line)
        }
        catch [System.Management.Automation.PipelineStoppedException] {
            Write-OcBlankLine
            Write-OcWarning 'Cancelled.'
        }
        catch {
            Write-OcError $_.Exception.Message
            Write-OcLog -Level 'ERROR' -Message ("repl: " + $_.Exception.Message)
        }
    }

    Write-OcInfo 'Bye.'
    return 0
}

function Initialize-OcConsoleCancelHook {
    if ('ToptConsoleCancel' -as [type]) { return $true }

    try {
        Add-Type -TypeDefinition @'
using System;
using System.Threading;

public static class ToptConsoleCancel
{
    private static CancellationTokenSource _source;

    public static void Attach(CancellationTokenSource source)
    {
        Detach();
        _source = source;
        Console.CancelKeyPress += OnCancelKeyPress;
    }

    public static void Detach()
    {
        Console.CancelKeyPress -= OnCancelKeyPress;
        _source = null;
    }

    private static void OnCancelKeyPress(object sender, ConsoleCancelEventArgs args)
    {
        args.Cancel = true;
        var source = _source;
        if (source == null) { return; }
        try { source.Cancel(); } catch { }
    }
}
'@ -ErrorAction Stop
        return $true
    }
    catch {
        return $false
    }
}

function Start-OcCancelWatcher {
    param([System.Threading.CancellationTokenSource]$CancellationSource)

    # Ctrl+C comes from a .NET handler instead of a background ReadKey poller:
    # polling raced with PSReadLine and could block Stop() forever, which left
    # the REPL stuck after a while.
    if (-not (Initialize-OcConsoleCancelHook)) { return $null }
    try {
        [ToptConsoleCancel]::Attach($CancellationSource)
        return @{ Attached = $true }
    }
    catch {
        return $null
    }
}

function Stop-OcCancelWatcher {
    param($Watcher)

    if ($null -eq $Watcher) { return }
    try { [ToptConsoleCancel]::Detach() } catch { }
}

function Set-OcTurnStatus {
    # How the last turn ended: completed | limit | cancelled | error. -Run maps anything
    # other than completed to a non-zero exit code, so automation cannot mistake a step
    # limit or a cancellation for a successful answer.
    param([string]$Status, [string]$Message = '')

    $script:OcLastTurnStatus = [string]$Status
    $script:OcLastTurnMessage = [string]$Message
    return @{ status = $script:OcLastTurnStatus; message = $script:OcLastTurnMessage }
}

function Get-OcTurnStatus {
    return @{ status = [string]$script:OcLastTurnStatus; message = [string]$script:OcLastTurnMessage }
}

function Invoke-OcAgentTurn {
    param(
        [string]$Text,
        [bool]$Quiet = $false,
        [bool]$Json = $false,
        $Attachments = $null
    )

    # The status is established before anything that can fail, so a failure on the way is
    # recorded instead of leaving "running" (or the previous turn's "completed") behind.
    [void](Set-OcTurnStatus -Status 'running')

    # Everything after the "running" status runs under one try/catch, not only the model
    # loop: the setup (mention expansion, the first save, the prompt, the tool definitions,
    # the renderer, the cancellation source) belongs to the turn too. It used to sit between
    # two try blocks, so an exception there (a failed SaveSession, a failed BuildPrompt) left
    # the stored status at "running" for a direct Invoke-OcAgentTurn caller. The exception is
    # re-thrown, so callers keep their behavior.
    $config = $null
    $session = $null
    $model = $null
    $renderer = $null
    $partialText = $null
    $partialThinking = $null
    $cancelSource = $null
    try {
        $config = Get-OcConfig
        $session = Get-OcSession
        Initialize-OcProductBudget -Session $session
        $model = Get-OcCurrentModel -AgentName $script:CurrentAgent

        $processedText = Invoke-OcPluginUserMessage -Text $Text
        if (-not $processedText) { $processedText = $Text }

        $expanded = Expand-OcFileMentions -Text $processedText
        $displayText = $expanded.Original
        $wireText = $expanded.Text
        $turnAttachments = @($expanded.Attachments)
        if ($Attachments) { $turnAttachments += @($Attachments) }

        $userMessage = @{
            role        = 'user'
            content     = $wireText
            display     = $displayText
            attachments = $turnAttachments
            at          = Get-OcNowIso
        }
        Add-OcSessionMessage -Message $userMessage | Out-Null
        Update-OcSessionTitle -Text $displayText
        Save-OcSession

        if ($Json) {
            Write-OcJsonEvent -Type 'user' -Data @{ text = $displayText; files = @($expanded.Files); images = $turnAttachments.Count }
        }

        $contextSources = New-Object System.Collections.Generic.List[object]
        $systemPrompt = Build-OcSystemPrompt -AgentName $script:CurrentAgent -UserQuery $wireText -ContextSources $contextSources
        $summaryMessages = @($session.messages | Where-Object {
                $_.role -eq 'system' -and ([string]$_.content) -match '^<conversation_summary>'
            })
        $nonSystem = @($session.messages | Where-Object { $_.role -ne 'system' })
        $messages = @(@{ role = 'system'; content = $systemPrompt }) + $summaryMessages + $nonSystem

        $tools = @(Get-OcToolDefinitions)
        $startTime = Get-Date
        $maxSteps = 40
        if ($config.options.maxSteps) { $maxSteps = [int]$config.options.maxSteps }
        if ($maxSteps -le 0) { $maxSteps = 40 }

        $renderer = $null
        if (-not $Quiet) {
            Write-OcBlankLine
            $renderer = New-OcStreamRenderer -ShowThinking ([bool]$config.ui.showThinking)
        }
        # Interactive only: a moving line proves a blocking wait is still alive.
        $spinnerEnabled = (-not $Quiet -and -not $Json -and (Test-OcSpinnerTerminal))

        $partialText = New-Object System.Text.StringBuilder
        # Thinking chunks are kept too: the session export has to show what the model was
        # thinking, and the provider only streams it.
        $partialThinking = New-Object System.Text.StringBuilder
        $cancelSource = New-Object System.Threading.CancellationTokenSource

        # The loop below is the first statement inside this single try now; the old nested
        # try that used to start here has been merged in.

        for ($step = 0; $step -lt $maxSteps; $step++) {
            $messages = @(Invoke-OcCompaction -Messages $messages -Model $model)
            $history = @($messages | Where-Object {
                    $_.role -ne 'system' -or ([string]$_.content) -match '^<conversation_summary>'
                })
            $session.messages = $history
            Save-OcSession
            [void]$partialText.Clear()
            [void]$partialThinking.Clear()

            $onDelta = {
                param($chunk)
                if ([string]::IsNullOrEmpty($chunk)) { return }
                # Clear the waiting line before the first byte of answer.
                Stop-OcSpinner -Spinner $waitSpinner
                [void]$partialText.Append($chunk)
                if ($Json) {
                    Write-OcJsonEvent -Type 'text' -Data @{ text = $chunk }
                }
                elseif ($Quiet) {
                    Write-OcRaw $chunk
                }
                else {
                    Write-OcStreamDelta -Renderer $renderer -Text $chunk
                }
            }

            $onReasoning = {
                param($chunk)
                Stop-OcSpinner -Spinner $waitSpinner
                [void]$partialThinking.Append($chunk)
                if ($Json) {
                    Write-OcJsonEvent -Type 'reasoning' -Data @{ text = $chunk }
                }
                elseif (-not $Quiet) {
                    Write-OcStreamReasoning -Renderer $renderer -Text $chunk
                }
            }

            $response = $null
            $requestWatcher = $null
            $waitSpinner = $null
            $originalTreatControlC = $null
            if (-not $Quiet) {
                try {
                    $originalTreatControlC = [Console]::TreatControlCAsInput
                    # Keep Ctrl+C as a console signal so CancelKeyPress fires.
                    # With TreatControlCAsInput=true the key was swallowed by a
                    # background poller that could block PSReadLine.
                    [Console]::TreatControlCAsInput = $false
                    $requestWatcher = Start-OcCancelWatcher -CancellationSource $cancelSource
                    if ($null -eq $requestWatcher) {
                        [Console]::TreatControlCAsInput = $originalTreatControlC
                        $originalTreatControlC = $null
                    }
                }
                catch {
                    $requestWatcher = $null
                    if ($null -ne $originalTreatControlC) {
                        try { [Console]::TreatControlCAsInput = $originalTreatControlC } catch { }
                        $originalTreatControlC = $null
                    }
                }
            }

            try {
                try {
                    if ($spinnerEnabled) { $waitSpinner = Start-OcSpinner -Label 'waiting for model' }
                    Set-OcContextSnapshot -Messages $messages -Sources $contextSources -Tools $tools -Model $model -AgentName $script:CurrentAgent -Session $session
                    $response = Invoke-OcChat -Provider $model.providerConfig -Model $model -Messages $messages -Tools $tools `
                        -OnDelta $onDelta -OnReasoning $onReasoning `
                        -Options @{
                            RequestTimeout  = [int]$config.options.requestTimeout
                            ChunkTimeout    = [int]$config.options.chunkTimeout
                            ReasoningEffort = [string]$config.options.reasoningEffort
                        } -CancellationToken $cancelSource.Token
                }
                catch {
                    $cancelled = $false
                    $exception = $_.Exception
                    while ($exception.InnerException) { $exception = $exception.InnerException }
                    # Type first (a real cancellation), then the framework's own message
                    # shapes. A broad "contains cancel" match used to call unrelated errors
                    # a user cancellation.
                    if ($exception -is [System.OperationCanceledException]) { $cancelled = $true }
                    elseif ($exception.Message -match 'operation was canceled|operation cancelled') { $cancelled = $true }
                    elseif ($exception.Message -match '\u5DF2\u53D6\u6D88') { $cancelled = $true }
                    if ($cancelled) {
                        if ($renderer) { Complete-OcStreamRenderer -Renderer $renderer }
                        $partial = $partialText.ToString()
                        if ($partial) {
                            $message = @{
                                role       = 'assistant'
                                content    = $partial
                                tool_calls = @()
                                cancelled  = $true
                                at         = Get-OcNowIso
                            }
                            $partialReasoning = $partialThinking.ToString()
                            if ($partialReasoning) { $message.reasoning = $partialReasoning }
                            Add-OcSessionMessage -Message $message | Out-Null
                            Save-OcSession
                        }
                        if ($Json) { Write-OcJsonEvent -Type 'cancelled' -Data @{ text = $partial } }
                        elseif (-not $Quiet) { Write-OcWarning 'Cancelled.' }
                        [void](Set-OcTurnStatus -Status 'cancelled' -Message 'cancelled by the user')
                        return $partial
                    }
                    throw
                }
            }
            finally {
                Stop-OcSpinner -Spinner $waitSpinner
                if ($requestWatcher) {
                    Stop-OcCancelWatcher -Watcher $requestWatcher
                }
                if ($null -ne $originalTreatControlC) {
                    try { [Console]::TreatControlCAsInput = $originalTreatControlC } catch { }
                }
            }

            # Per-turn usage: a reloaded transcript has to show that turn's own model, context,
            # tokens and cache hit, not just the session total. promptTokens is resolved per
            # provider family here, where the semantics are known (Anthropic reports the
            # uncached input separately from the cache read/write; OpenAI-compatible providers
            # already fold the cached part into the prompt count).
            $promptTokens = [int]$response.usage.input
            if ([string]$model.providerConfig.type -eq 'anthropic') {
                $promptTokens = [int]$response.usage.input + [int]$response.usage.cacheRead + [int]$response.usage.cacheWrite
            }
            $assistantMessage = @{
                role       = 'assistant'
                content    = $response.text
                tool_calls = @($response.toolCalls)
                at         = Get-OcNowIso
                usage      = @{
                    model        = $model.display
                    input        = [int]$response.usage.input
                    output       = [int]$response.usage.output
                    cacheRead    = [int]$response.usage.cacheRead
                    cacheWrite   = [int]$response.usage.cacheWrite
                    promptTokens = $promptTokens
                    contextUsed  = 0
                    contextLimit = [int]$model.context
                    seconds      = [Math]::Round(((Get-Date) - $startTime).TotalSeconds, 2)
                }
            }
            # Keep the thinking with the message: the export is the only place where the
            # user can read it again (it is streamed, never stored by the provider).
            if ($response.reasoning) { $assistantMessage.reasoning = [string]$response.reasoning }
            $messages += $assistantMessage
            # The same figure the live usage event reports, so live and reloaded agree.
            $assistantMessage.usage.contextUsed = (Get-OcMessagesTokens -Messages $messages)
            Add-OcSessionMessage -Message $assistantMessage | Out-Null
            Add-OcSessionUsage -InputTokens ([int]$response.usage.input) -OutputTokens ([int]$response.usage.output) `
                -CacheReadTokens ([int]$response.usage.cacheRead) -CacheWriteTokens ([int]$response.usage.cacheWrite) `
                -PromptTokens $promptTokens
            Save-OcSession

            if ($Json) {
                Write-OcJsonEvent -Type 'usage' -Data @{
                    model              = $model.display
                    input              = [int]$response.usage.input
                    output             = [int]$response.usage.output
                    cacheRead          = [int]$response.usage.cacheRead
                    cacheWrite         = [int]$response.usage.cacheWrite
                    promptTokens       = $promptTokens
                    contextUsed        = (Get-OcMessagesTokens -Messages $messages)
                    contextLimit       = [int]$model.context
                    seconds            = [Math]::Round(((Get-Date) - $startTime).TotalSeconds, 2)
                    sessionInput       = [int]$session.usage.input
                    sessionOutput      = [int]$session.usage.output
                    sessionCacheRead   = [int]$session.usage.cacheRead
                    sessionCacheWrite  = [int]$session.usage.cacheWrite
                    sessionPromptTokens = [int]$session.usage.promptTokens
                }
            }

            if (-not $response.toolCalls -or @($response.toolCalls).Count -eq 0) {
                if ($renderer) { Complete-OcStreamRenderer -Renderer $renderer }
                if ($Quiet -and -not $Json) {
                    Write-OcRaw ([Environment]::NewLine)
                }
                if ($Json) {
                    Write-OcJsonEvent -Type 'assistant' -Data @{ text = $response.text }
                }
                if (-not $Quiet -and $config.ui.showUsage -ne $false) {
                    Write-OcStatusLine -Model $model.display -ContextUsed (Get-OcMessagesTokens -Messages $messages) `
                        -ContextLimit ([int]$model.context) -Seconds (((Get-Date) - $startTime).TotalSeconds) `
                        -InputTokens ([int]$response.usage.input) -OutputTokens ([int]$response.usage.output) `
                        -CacheReadTokens ([int]$response.usage.cacheRead) -SessionId $session.id
                }
                [void](Set-OcTurnStatus -Status 'completed')
                return $response.text
            }

            $parallelResults = @{}
            if (-not $Json -and @($response.toolCalls).Count -gt 1) {
                $parallelResults = Get-OcParallelToolResults -Calls @($response.toolCalls) -AgentName $script:CurrentAgent
            }
            # Images (a computer screenshot) produced during this step. They are appended once,
            # after every tool message, so the one-tool-result-per-call ordering is preserved.
            $stepImages = @()

            foreach ($call in @($response.toolCalls)) {
                $toolName = [string]$call.function.name
                $tool = Get-OcTool -Name $toolName
                $source = 'builtin'
                if ($tool -and $tool.source) { $source = $tool.source }

                if ($Json) {
                    Write-OcJsonEvent -Type 'tool' -Data @{ name = $toolName; arguments = $call.function.arguments; id = [string]$call.id; step = $step }
                }

                $toolStarted = Get-Date
                $toolArguments = @{}
                $argumentError = $null
                try {
                    if ($call.function.arguments) {
                        $toolArguments = ConvertFrom-OcJsonc -Text ([string]$call.function.arguments)
                    }
                    if ($null -eq $toolArguments) { $toolArguments = @{} }
                }
                catch {
                    $argumentError = $_.Exception.Message
                }

                $parallelStatus = $null
                if ($argumentError) {
                    if (-not $Quiet) { Write-OcToolStart -Name $toolName -Arguments $null -Source $source }
                    $toolResult = "Invalid JSON arguments for tool '$toolName': $argumentError"
                }
                else {
                    if (-not $Quiet) {
                        Write-OcToolStart -Name $toolName -Arguments $toolArguments -Source $source
                    }
                    $callId = [string]$call.id
                    if ($parallelResults.ContainsKey($callId)) {
                        $toolResult = $parallelResults[$callId]
                        if ($script:OcParallelToolStatus -and $script:OcParallelToolStatus.ContainsKey($callId)) { $parallelStatus = $script:OcParallelToolStatus[$callId] }
                    }
                    else {
                        # The plugin hooks and the permission check live in Invoke-OcTool, so
                        # every path (CLI, subagent, web turn, parallel worker) runs them
                        # exactly once.
                        $toolSpinner = ($spinnerEnabled -and $toolName -ne 'question')
                        $toolResult = Invoke-OcTool -Name $toolName -Arguments $toolArguments -Spinner:$toolSpinner
                    }
                }

                # A reported status is authoritative (success or failure). A parallel batch
                # carries its own reported status back; text classification is only the last
                # resort for a result that arrived as bare text.
                $toolStatus = Get-OcLastToolStatus
                if ($argumentError) { $toolStatus = @{ ok = $false; errorCode = 'ARGUMENT_ERROR' } }
                elseif ($parallelStatus) { $toolStatus = $parallelStatus }
                elseif (-not $toolStatus.reported) { $toolStatus = Get-OcToolResultStatus -Result ([string]$toolResult) }
                $toolOk = [bool]$toolStatus.ok
                $toolErrorCode = [string]$toolStatus.errorCode
                # Read the images before the status reset clears them.
                $callImages = @(Get-OcLastToolImages)
                [void](Reset-OcLastToolStatus)
                $toolMs = [Math]::Round(((Get-Date) - $toolStarted).TotalMilliseconds)

                if (-not $Quiet) {
                    Write-OcToolResult -Text $toolResult -ToolName $toolName
                }
                elseif ($Json) {
                    $eventData = @{
                        name      = $toolName
                        text      = $toolResult
                        id        = [string]$call.id
                        step      = $step
                        ok        = $toolOk
                        errorCode = $toolErrorCode
                        ms        = $toolMs
                    }
                    # A computer screenshot rides along so the browser can show what the model
                    # saw, not only the "Screenshot WxH" line.
                    if ($callImages.Count -gt 0) {
                        $eventData.images = @($callImages | ForEach-Object { @{ mediaType = [string]$_.mediaType; data = [string]$_.data } })
                    }
                    Write-OcJsonEvent -Type 'tool_result' -Data $eventData
                }
                else {
                    [Console]::Error.WriteLine("[tool] ${toolName}: " + ([string]$toolResult).Split("`n")[0])
                }

                $toolMessage = @{
                    role         = 'tool'
                    tool_call_id = [string]$call.id
                    name         = $toolName
                    content      = [string]$toolResult
                    # Persist the executor's own verdict: a reload replays the real status
                    # instead of re-classifying the text (which turns a failure green).
                    ok           = [bool]$toolOk
                    errorCode    = [string]$toolErrorCode
                    ms           = $toolMs
                    at           = Get-OcNowIso
                }
                $messages += $toolMessage
                Add-OcSessionMessage -Message $toolMessage | Out-Null
                Save-OcSession

                if ($callImages.Count -gt 0) { $stepImages += $callImages }
            }

            if ($stepImages.Count -gt 0) {
                # Show the screenshot to the model as an image on a user turn: the OpenAI and
                # Anthropic converters already turn a user attachment into an image part, so
                # this needs no provider change. It is deliberately not saved to the session
                # (base64 screenshots would bloat it) and only the newest is kept in context, so
                # a long loop cannot grow without bound.
                $messages = @($messages | Where-Object { -not ($_ -is [System.Collections.IDictionary] -and $_.Contains('screenshot')) })
                $shot = $script:OcComputerLastShot
                $size = ''
                if ($shot) { $size = (' {0}x{1}' -f $shot.imageWidth, $shot.imageHeight) }
                $messages += @{
                    role        = 'user'
                    content     = ('[Screenshot' + $size + ' attached. Image pixel coordinates are what the computer actions expect.]')
                    attachments = @($stepImages)
                    screenshot  = $true
                }
            }
        }

        if ($renderer) { Complete-OcStreamRenderer -Renderer $renderer }
        $limitMessage = (Get-OcText 'Stopped after {0} steps without a final answer.' $maxSteps)
        if ($Json) { Write-OcJsonEvent -Type 'error' -Data @{ message = $limitMessage } }
        elseif (-not $Quiet) { Write-OcWarning $limitMessage }
        else { [Console]::Error.WriteLine($limitMessage) }
        [void](Set-OcTurnStatus -Status 'limit' -Message $limitMessage)
        return ''
    }
    catch {
        # Only a turn that is still "running" failed; a cancellation records its own status
        # before it returns. The setup above is covered too, so a direct Invoke-OcAgentTurn
        # caller sees "error" even when the failure happened before the model loop.
        if ([string](Get-OcTurnStatus).status -eq 'running') {
            [void](Set-OcTurnStatus -Status 'error' -Message $_.Exception.Message)
        }
        throw
    }
    finally {
        # Each resource is created inside the try, so it may still be $null when the turn
        # failed before it reached that line.
        if ($cancelSource) { try { $cancelSource.Dispose() } catch { } }
        if ($session) {
            try { Invoke-OcPluginHook -Name 'OnTurnEnd' -Arguments @($session) | Out-Null } catch { }
        }
    }
}

function Get-OcCompactionFacts {
    param($Messages)

    $lines = New-Object System.Collections.Generic.List[string]
    $session = Get-OcSession

    if ($session) {
        $files = @()
        $projectRoot = Get-OcProjectRoot
        foreach ($entry in @($session.snapshots)) {
            if ($null -eq $entry -or -not $entry.path) { continue }
            $relative = Format-OcPath -Path $entry.path -Root $projectRoot
            if ($files -notcontains $relative) { $files += $relative }
        }
        if ($files.Count -gt 0) {
            [void]$lines.Add('Files changed this session:')
            foreach ($file in $files) { [void]$lines.Add("- $file") }
        }

        $todos = @($session.todos)
        if ($todos.Count -gt 0) {
            [void]$lines.Add('Todo state:')
            foreach ($todo in $todos) {
                if ($null -eq $todo) { continue }
                $status = 'pending'
                if ($todo.status) { $status = [string]$todo.status }
                [void]$lines.Add("- [$status] $($todo.content)")
            }
        }
    }

    # The latest user requests are the most reliable statement of intent.
    $requests = @()
    $items = @($Messages)
    for ($index = $items.Count - 1; $index -ge 0; $index--) {
        if ($items[$index].role -ne 'user') { continue }
        $content = [string]$items[$index].content
        if (-not $content) { continue }
        if ($content.Length -gt 200) { $content = $content.Substring(0, 200) + '...' }
        $requests = @($content) + $requests
        if ($requests.Count -ge 3) { break }
    }
    if ($requests.Count -gt 0) {
        [void]$lines.Add('Recent user requests:')
        foreach ($request in $requests) { [void]$lines.Add("- $request") }
    }

    return ($lines -join "`n")
}

function Invoke-OcCompaction {
    param(
        $Messages,
        $Model = $null,
        [switch]$Force
    )

    $config = Get-OcConfig
    $items = @($Messages)
    if ($items.Count -eq 0) { return $items }

    if (-not $Model) {
        try { $Model = Get-OcCurrentModel -AgentName $script:CurrentAgent } catch { return $items }
    }

    $limit = [int]$Model.context
    if ($limit -le 0) { return $items }
    $threshold = 0.85
    if ($config.options.compactionThreshold) { $threshold = [double]$config.options.compactionThreshold }

    $beforeTokens = Get-OcMessagesTokens -Messages $items
    if (-not $Force -and $beforeTokens -lt ($limit * $threshold)) { return $items }

    # Stage 1: shrink old tool results.
    $working = @($items)
    $toolIndexes = New-Object System.Collections.Generic.List[int]
    for ($index = 0; $index -lt $working.Count; $index++) {
        if ($working[$index].role -eq 'tool') { [void]$toolIndexes.Add($index) }
    }
    $keepToolResults = 6
    $shrinkCount = [Math]::Max(0, $toolIndexes.Count - $keepToolResults)
    for ($index = 0; $index -lt $shrinkCount; $index++) {
        $target = $toolIndexes[$index]
        $message = $working[$target]
        $content = [string]$message.content
        if ($content.Length -gt 2000) {
            $copy = @{}
            foreach ($key in $message.Keys) { $copy[$key] = $message[$key] }
            $copy.content = $content.Substring(0, 2000) + "`n[earlier tool output compacted]"
            $working[$target] = $copy
        }
    }

    $afterShrinkTokens = Get-OcMessagesTokens -Messages $working
    if (-not $Force -and $afterShrinkTokens -lt ($limit * $threshold)) {
        if ($script:Session) {
            $script:Session.compactions = @($script:Session.compactions) + @{ time = Get-OcNowIso; method = 'tool-output'; before = $beforeTokens; after = $afterShrinkTokens }
            Save-OcSession
        }
        return $working
    }

    # The prior summary is an input to the next one: facts that only exist in the old summary
    # would otherwise be dropped on the second compaction (and the fallback would lose them).
    # Capture it from the working set BEFORE the system messages are filtered, because the
    # filter removes exactly the summary messages - searching the filtered array finds nothing.
    $priorSummary = ''
    foreach ($message in $working) {
        if ($message.role -eq 'system' -and ([string]$message.content) -match '^(<conversation_summary>|\[Earlier conversation)') {
            $priorSummary = [string]$message.content
            break
        }
    }

    $systemMessages = @($working | Where-Object {
            $_.role -eq 'system' -and ([string]$_.content) -notmatch '^(<conversation_summary>|\[Earlier conversation)'
        })
    $nonSystem = @($working | Where-Object { $_.role -ne 'system' })
    $recentCount = 12
    if ($nonSystem.Count -le $recentCount) {
        # There is no older turn to cut: if what remains already exceeds the model window
        # (a single oversized user message), say so instead of sending an oversized request.
        if ($afterShrinkTokens -gt $limit) {
            throw "This conversation already exceeds the model's $limit-token context (about $afterShrinkTokens tokens) and has no older turn to compact. Start a new session, or use a model with a larger context window."
        }
        return $working
    }

    $cut = $nonSystem.Count - $recentCount
    # The kept tail must start at a user turn. A leading 'tool' result would lose the
    # assistant tool_calls message that produced it, and a leading 'assistant' message
    # is rejected by the Anthropic Messages API ("first message must use the user
    # role"), because the system messages travel in a separate field there.
    while ($cut -gt 0 -and ([string]$nonSystem[$cut].role) -ne 'user') { $cut-- }
    if ($cut -le 0) {
        # A single turn that cannot be cut at a user boundary: if it already exceeds the
        # model window, say so instead of sending an oversized request (or looping).
        if ($afterShrinkTokens -gt $limit) {
            throw "This conversation is one turn that cannot be compacted: about $afterShrinkTokens tokens exceed the model's $limit-token context. Start a new session, or use a model with a larger context window."
        }
        return $working
    }
    $older = @($nonSystem[0..($cut - 1)])
    $recent = @($nonSystem[$cut..($nonSystem.Count - 1)])

    $summaryInput = New-Object System.Text.StringBuilder
    foreach ($message in $older) {
        $content = [string]$message.content
        if ($content.Length -gt 1200) { $content = $content.Substring(0, 1200) + '...' }
        [void]$summaryInput.AppendLine("$($message.role): $content")
        if ($message.tool_calls) {
            foreach ($call in @($message.tool_calls)) {
                [void]$summaryInput.AppendLine("  tool_call $($call.function.name): $($call.function.arguments)")
            }
        }
        if ($summaryInput.Length -gt 24000) { break }
    }

    $facts = Get-OcCompactionFacts -Messages $working

    $summary = ''
    try {
        $summarySystem = @'
You compact a coding session so work can continue with less context.
Reply with exactly these sections and short concrete bullets:

## Goal
## Decisions
## Files changed
## Commands and errors
## Open tasks

Rules: keep file paths, command names and error text verbatim; keep unresolved problems; do not invent new work; do not paste raw tool output.
'@
        $summaryContent = $summaryInput.ToString()
        if ($facts) { $summaryContent = "<known_facts>`n$facts`n</known_facts>`n`n" + $summaryContent }
        if ($priorSummary) { $summaryContent = "<previous_summary>`n$priorSummary`n</previous_summary>`n`n" + $summaryContent }
        $summaryMessages = @(
            @{ role = 'system'; content = $summarySystem },
            @{ role = 'user'; content = $summaryContent }
        )
        $summaryResult = Invoke-OcChat -Provider $Model.providerConfig -Model $Model -Messages $summaryMessages -Tools @() `
            -Options @{
                Temperature    = 0
                MaxTokens      = 1500
                RequestTimeout = [int]$config.options.requestTimeout
                ChunkTimeout   = [int]$config.options.chunkTimeout
            }
        $summary = [string]$summaryResult.text
    }
    catch {
        $summary = ''
    }

    if ($summary) {
        $compacted = New-Object System.Collections.Generic.List[object]
        foreach ($message in $systemMessages) { [void]$compacted.Add($message) }
        $summaryBody = "<conversation_summary>`n$summary`n</conversation_summary>"
        if ($facts) { $summaryBody += "`n`n<session_facts>`n$facts`n</session_facts>" }
        [void]$compacted.Add(@{ role = 'system'; content = $summaryBody })
        foreach ($message in $recent) { [void]$compacted.Add($message) }
        $result = $compacted.ToArray()
        $afterTokens = Get-OcMessagesTokens -Messages $result
        if ($script:Session) {
            $script:Session.compactions = @($script:Session.compactions) + @{ time = Get-OcNowIso; method = 'summary'; before = $beforeTokens; after = $afterTokens }
            Save-OcSession
        }
        if (-not $script:PermissionOptions.NonInteractive) {
            Write-OcInfo (Get-OcText 'Compacted context: {0} -> {1} tokens.' @($beforeTokens, $afterTokens))
        }
        return $result
    }

    $fallback = New-Object System.Collections.Generic.List[object]
    foreach ($message in $systemMessages) { [void]$fallback.Add($message) }
    # Same persisted type as a real summary (the next turn restores <conversation_summary>
    # system messages), and it carries the prior summary's facts, so a failed summary does
    # not drop the free text the old summary held.
    $priorInner = $priorSummary
    if ($priorInner -match '<conversation_summary>\s*(.*?)\s*</conversation_summary>') { $priorInner = $Matches[1] }
    elseif ($priorInner -match '^\[Earlier conversation') { $priorInner = '' }
    $truncatedLines = @()
    if ($priorInner) { $truncatedLines += $priorInner }
    $truncatedLines += '[Earlier conversation was truncated to fit the context window. Details remain in the session export.]'
    $truncatedBody = "<conversation_summary>`n" + ($truncatedLines -join "`n") + "`n</conversation_summary>"
    if ($facts) { $truncatedBody += "`n`n<session_facts>`n$facts`n</session_facts>" }
    [void]$fallback.Add(@{ role = 'system'; content = $truncatedBody })
    foreach ($message in $recent) { [void]$fallback.Add($message) }
    $result = $fallback.ToArray()
    $afterTokens = Get-OcMessagesTokens -Messages $result
    if ($script:Session) {
        $script:Session.compactions = @($script:Session.compactions) + @{ time = Get-OcNowIso; method = 'truncate'; before = $beforeTokens; after = $afterTokens }
        Save-OcSession
    }
    return $result
}

function Get-OcParallelToolResults {
    param(
        [object[]]$Calls,
        [string]$AgentName = 'build'
    )

    # Only side-effect free, path-scoped tools are safe to run concurrently.
    $allowedNames = @('read', 'grep', 'glob', 'list', 'lint')
    $results = @{}; $statuses = @{}
    # The worker's structured status travels out of band; the returned values stay the tool
    # text so existing callers are unchanged.
    $script:OcParallelToolStatus = @{}
    if ($Calls.Count -lt 2 -or $Calls.Count -gt 4) { return $results }

    # Plugin hooks are script blocks and cannot cross runspace boundaries safely.
    if (@(Get-OcPluginList).Count -gt 0) { return $results }

    $items = @()
    foreach ($call in $Calls) {
        $toolName = [string]$call.function.name
        if ($toolName -notin $allowedNames) { return @{} }
        if ($null -eq (Get-OcTool -Name $toolName)) { return @{} }

        $arguments = @{}
        try {
            if ($call.function.arguments) {
                $arguments = ConvertFrom-OcJsonc -Text ([string]$call.function.arguments)
            }
            if ($null -eq $arguments) { $arguments = @{} }
        }
        catch {
            return @{}
        }

        # Permission is settled before any worker starts, so no prompt can appear
        # mid-batch. Anything that could need one (a sensitive path, or a path outside
        # the project) is left to the normal sequential path instead of being run
        # unattended here. The plan is the same one the sequential call uses, over *all*
        # the resources the call involves: checking only the first sensitive resource used
        # to miss a deny on the resolved target of a link (notes.txt -> .env).
        $plan = Get-OcToolPermissionPlan -ToolName $toolName -Arguments $arguments
        if (-not (Test-OcToolArgumentsInProject -Arguments $arguments)) { return @{} }
        if ([string]$plan.decision -ne 'allow') { return @{} }

        $items += @{ id = [string]$call.id; name = $toolName; arguments = $arguments }
    }

    $moduleRoot = $script:ModuleRoot
    if (-not $moduleRoot) { $moduleRoot = Split-Path -Parent $PSScriptRoot }
    $projectRoot = Get-OcProjectRoot

    $jobs = @()
    $parentOptions = $script:PermissionOptions
    $readOnly = $false
    $autoYes = $false
    $nonInteractive = $true
    if ($parentOptions) {
        $readOnly = [bool]$parentOptions.ReadOnly
        $autoYes = [bool]$parentOptions.Yes
        $nonInteractive = [bool]$parentOptions.NonInteractive
    }
    $configPath = Get-OcConfigSourcePath
    try {
        foreach ($item in $items) {
            $powerShell = [powershell]::Create()
            [void]$powerShell.AddScript({
                    param($ModuleRoot, $ProjectRoot, $AgentName, $ToolName, $ToolArguments, $ReadOnly, $Yes, $NonInteractive, $ConfigPath, $ProductBudget)
                    Import-Module (Join-Path $ModuleRoot 'OpenCodePS.psm1') -Force -WarningAction SilentlyContinue
                    # The parent's -Config file is carried over: re-discovering the
                    # configuration would drop a gateway or policy file that is not in
                    # the standard locations.
                    [void](Initialize-OcConfig -Options @{ Project = $ProjectRoot; Config = $ConfigPath; Model = $null; Agent = $AgentName })
                    [void](Set-OcConfigSource -Path $ConfigPath)
                    # Keep the parent's real permission state: forcing Yes/ReadOnly=$false
                    # here used to turn an unattended batch into an unfiltered one.
                    Set-OcPermissionOptions -Options @{ Yes = $Yes; ReadOnly = $ReadOnly; NonInteractive = $NonInteractive }
                    $script:CurrentAgent = $AgentName
                    Initialize-OcHostTools
                    Set-OcProductBudgetLedger -Ledger $ProductBudget
                    # Return the tool text *and* the reported status. A budget refusal or a
                    # deny is a real failure; returning only the text let the parent guess
                    # from the message and record a refused call as ok.
                    $text = [string](Invoke-OcTool -Name $ToolName -Arguments $ToolArguments -SkipPermission)
                    $status = Get-OcLastToolStatus
                    return @{ text = $text; ok = [bool]$status.ok; errorCode = [string]$status.errorCode }
                }).AddArgument($moduleRoot).AddArgument($projectRoot).AddArgument($AgentName).AddArgument($item.name).AddArgument($item.arguments).AddArgument($readOnly).AddArgument($autoYes).AddArgument($nonInteractive).AddArgument($configPath).AddArgument((Get-OcProductBudgetLedger))
            $handle = $powerShell.BeginInvoke()
            $jobs += @{ powerShell = $powerShell; handle = $handle; item = $item }
        }

        foreach ($job in $jobs) {
            try {
                $output = $job.powerShell.EndInvoke($job.handle)
            }
            catch {
                $output = "Tool '$($job.item.name)' failed: $($_.Exception.Message)"
            }
            $last = $null
            if ($null -ne $output) { $last = @($output) | Select-Object -Last 1 }
            if ($last -is [Collections.IDictionary] -and $last.Contains('text')) {
                $results[$job.item.id] = [string]$last.text
                $statuses[$job.item.id] = @{ ok = [bool]$last.ok; errorCode = [string]$last.errorCode; reported = $true }
            }
            elseif ($null -eq $output) {
                $results[$job.item.id] = ''
            }
            else {
                $results[$job.item.id] = (@($output) | ForEach-Object { [string]$_ }) -join "`n"
            }
        }
    }
    finally {
        foreach ($job in $jobs) {
            try { $job.powerShell.Dispose() } catch { }
        }
    }

    $script:OcParallelToolStatus = $statuses
    return $results
}
