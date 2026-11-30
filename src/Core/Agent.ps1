# Agent loop, compaction, REPL and non-interactive entry point.

$script:AppOptions = $null
$script:CancelSource = $null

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
    [Console]::Out.WriteLine((ConvertTo-OcJson -InputObject $payload))
}

function Start-OpenCode {
    param($Options)

    $script:AppOptions = $Options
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

    Initialize-OcTools
    Initialize-OcPlugins
    Invoke-OcPluginHook -Name 'OnSessionStart' -Arguments @($script:Session) | Out-Null

    if (-not $Options.Run) {
        Initialize-OcInput
        Invoke-OcFirstRunSetup
    }

    $exitCode = 1
    try {
        if ($script:Config.mcp -and $script:Config.mcp.Count -gt 0) {
            Initialize-OcMcpServers
        }

        if ($Options.Run) {
            $exitCode = Invoke-OcRun -Text $Options.Run -Json ([bool]$Options.Json)
        }
        else {
            $exitCode = Invoke-OcRepl
        }
    }
    finally {
        if (-not $Options.Run) { Restore-OcInput }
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
        if ($Json) { Write-OcJsonEvent -Type 'error' -Data @{ message = $_.Exception.Message } }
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
        if ($Json) {
            Write-OcJsonEvent -Type 'result' -Data @{ text = $result }
        }
        return 0
    }
    catch {
        $message = $_.Exception.Message
        Write-OcLog -Level 'ERROR' -Message "run failed: $message"
        if ($Json) { Write-OcJsonEvent -Type 'error' -Data @{ message = $message } }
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
                    Write-OcInfo "Running: $command"
                    $output = Invoke-OcPowerShellCommand -Command $command -Cwd (Get-OcProjectRoot) -TimeoutMs 120000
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

function Start-OcCancelWatcher {
    param([System.Threading.CancellationTokenSource]$CancellationSource)

    $powerShell = $null
    try {
        $powerShell = [powershell]::Create()
        [void]$powerShell.AddScript({
                param($cts)
                try {
                    while (-not $cts.IsCancellationRequested) {
                        if ([Console]::KeyAvailable) {
                            $key = [Console]::ReadKey($true)
                            if ($key.Key -eq [System.ConsoleKey]::C -and
                                (($key.Modifiers -band [System.ConsoleModifiers]::Control) -ne 0)) {
                                $cts.Cancel()
                                break
                            }
                        }
                        else {
                            [System.Threading.Thread]::Sleep(40)
                        }
                    }
                }
                catch { }
            })
        [void]$powerShell.AddArgument($CancellationSource)
        $handle = $powerShell.BeginInvoke()
        return @{ PowerShell = $powerShell; Handle = $handle }
    }
    catch {
        if ($powerShell) { try { $powerShell.Dispose() } catch { } }
        return $null
    }
}

function Stop-OcCancelWatcher {
    param($Watcher)

    if ($null -eq $Watcher) { return }
    try { $Watcher.PowerShell.Stop() } catch { }
    try { $Watcher.PowerShell.Dispose() } catch { }
}

function Invoke-OcAgentTurn {
    param(
        [string]$Text,
        [bool]$Quiet = $false,
        [bool]$Json = $false
    )

    $config = Get-OcConfig
    $session = Get-OcSession
    $model = Get-OcCurrentModel -AgentName $script:CurrentAgent

    $processedText = Invoke-OcPluginUserMessage -Text $Text
    if (-not $processedText) { $processedText = $Text }

    $expanded = Expand-OcFileMentions -Text $processedText
    $displayText = $expanded.Original
    $wireText = $expanded.Text

    $userMessage = @{
        role        = 'user'
        content     = $wireText
        display     = $displayText
        attachments = @($expanded.Attachments)
        at          = Get-OcNowIso
    }
    Add-OcSessionMessage -Message $userMessage | Out-Null
    Update-OcSessionTitle -Text $displayText
    Save-OcSession

    if ($Json) {
        Write-OcJsonEvent -Type 'user' -Data @{ text = $displayText; files = @($expanded.Files); images = @($expanded.Attachments).Count }
    }

    $systemPrompt = Build-OcSystemPrompt -AgentName $script:CurrentAgent -UserQuery $wireText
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

    $partialText = New-Object System.Text.StringBuilder
    $cancelSource = New-Object System.Threading.CancellationTokenSource

    try {
        for ($step = 0; $step -lt $maxSteps; $step++) {
            $messages = @(Invoke-OcCompaction -Messages $messages -Model $model)
            $history = @($messages | Where-Object {
                    $_.role -ne 'system' -or ([string]$_.content) -match '^<conversation_summary>'
                })
            $session.messages = $history
            Save-OcSession
            [void]$partialText.Clear()

            $onDelta = {
                param($chunk)
                if ([string]::IsNullOrEmpty($chunk)) { return }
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
                if ($Json) {
                    Write-OcJsonEvent -Type 'reasoning' -Data @{ text = $chunk }
                }
                elseif (-not $Quiet) {
                    Write-OcStreamReasoning -Renderer $renderer -Text $chunk
                }
            }

            $response = $null
            $requestWatcher = $null
            $originalTreatControlC = $null
            if (-not $Quiet) {
                try {
                    $originalTreatControlC = [Console]::TreatControlCAsInput
                    [Console]::TreatControlCAsInput = $true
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
                    $response = Invoke-OcChat -Provider $model.providerConfig -Model $model -Messages $messages -Tools $tools `
                        -OnDelta $onDelta -OnReasoning $onReasoning `
                        -Options @{
                            RequestTimeout = [int]$config.options.requestTimeout
                            ChunkTimeout   = [int]$config.options.chunkTimeout
                        } -CancellationToken $cancelSource.Token
                }
                catch {
                    $cancelled = $false
                    $exception = $_.Exception
                    while ($exception.InnerException) { $exception = $exception.InnerException }
                    if ($exception -is [System.OperationCanceledException]) { $cancelled = $true }
                    elseif ($_.Exception.Message -match 'cancel') { $cancelled = $true }
                    elseif ($exception.Message -match 'cancel') { $cancelled = $true }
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
                            Add-OcSessionMessage -Message $message | Out-Null
                            Save-OcSession
                        }
                        if ($Json) { Write-OcJsonEvent -Type 'cancelled' -Data @{ text = $partial } }
                        elseif (-not $Quiet) { Write-OcWarning 'Cancelled.' }
                        return $partial
                    }
                    throw
                }
            }
            finally {
                if ($requestWatcher) {
                    Stop-OcCancelWatcher -Watcher $requestWatcher
                }
                if ($null -ne $originalTreatControlC) {
                    try { [Console]::TreatControlCAsInput = $originalTreatControlC } catch { }
                }
            }

            $assistantMessage = @{
                role       = 'assistant'
                content    = $response.text
                tool_calls = @($response.toolCalls)
                at         = Get-OcNowIso
            }
            $messages += $assistantMessage
            Add-OcSessionMessage -Message $assistantMessage | Out-Null
            Add-OcSessionUsage -InputTokens ([int]$response.usage.input) -OutputTokens ([int]$response.usage.output)
            Save-OcSession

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
                        -InputTokens ([int]$response.usage.input) -OutputTokens ([int]$response.usage.output) -SessionId $session.id
                }
                return $response.text
            }

            foreach ($call in @($response.toolCalls)) {
                $toolName = [string]$call.function.name
                $tool = Get-OcTool -Name $toolName
                $source = 'builtin'
                if ($tool -and $tool.source) { $source = $tool.source }

                if ($Json) {
                    Write-OcJsonEvent -Type 'tool' -Data @{ name = $toolName; arguments = $call.function.arguments }
                }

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

                if ($argumentError) {
                    if (-not $Quiet) { Write-OcToolStart -Name $toolName -Arguments $null -Source $source }
                    $toolResult = "Invalid JSON arguments for tool '$toolName': $argumentError"
                }
                else {
                    if (-not $Quiet) {
                        Write-OcToolStart -Name $toolName -Arguments $toolArguments -Source $source
                    }
                    $allowed = Invoke-OcPluginToolBefore -ToolName $toolName -Arguments $toolArguments
                    if (-not $allowed) {
                        $toolResult = 'Blocked by a plugin.'
                    }
                    else {
                        $toolResult = Invoke-OcTool -Name $toolName -Arguments $toolArguments
                    }
                    Invoke-OcPluginToolAfter -ToolName $toolName -Arguments $toolArguments -Result $toolResult
                }

                if (-not $Quiet) {
                    Write-OcToolResult -Text $toolResult -ToolName $toolName
                }
                elseif ($Json) {
                    Write-OcJsonEvent -Type 'tool_result' -Data @{ name = $toolName; text = $toolResult }
                }
                else {
                    [Console]::Error.WriteLine("[tool] ${toolName}: " + ([string]$toolResult).Split("`n")[0])
                }

                $toolMessage = @{
                    role         = 'tool'
                    tool_call_id = [string]$call.id
                    name         = $toolName
                    content      = [string]$toolResult
                    at           = Get-OcNowIso
                }
                $messages += $toolMessage
                Add-OcSessionMessage -Message $toolMessage | Out-Null
                Save-OcSession
            }
        }

        if ($renderer) { Complete-OcStreamRenderer -Renderer $renderer }
        $limitMessage = "Stopped after $maxSteps steps without a final answer."
        if ($Json) { Write-OcJsonEvent -Type 'error' -Data @{ message = $limitMessage } }
        elseif (-not $Quiet) { Write-OcWarning $limitMessage }
        else { [Console]::Error.WriteLine($limitMessage) }
        return ''
    }
    finally {
        $cancelSource.Dispose()
        try { Invoke-OcPluginHook -Name 'OnTurnEnd' -Arguments @($session) | Out-Null } catch { }
    }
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
            $script:Session.compactions += @{ time = Get-OcNowIso; method = 'tool-output'; before = $beforeTokens; after = $afterShrinkTokens }
            Save-OcSession
        }
        return $working
    }

    $systemMessages = @($working | Where-Object {
            $_.role -eq 'system' -and ([string]$_.content) -notmatch '^(<conversation_summary>|\[Earlier conversation)'
        })
    $nonSystem = @($working | Where-Object { $_.role -ne 'system' })
    $recentCount = 12
    if ($nonSystem.Count -le $recentCount) { return $working }

    $older = @($nonSystem[0..($nonSystem.Count - $recentCount - 1)])
    $recent = @($nonSystem[($nonSystem.Count - $recentCount)..($nonSystem.Count - 1)])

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

    $summary = ''
    try {
        $summaryMessages = @(
            @{ role = 'system'; content = 'You summarize a coding session for continuation. Preserve user goals, decisions, file paths changed, commands run, errors, and open tasks. Be concise and concrete. Do not add new work.' },
            @{ role = 'user'; content = $summaryInput.ToString() }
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
        [void]$compacted.Add(@{ role = 'system'; content = "<conversation_summary>`n$summary`n</conversation_summary>" })
        foreach ($message in $recent) { [void]$compacted.Add($message) }
        $result = $compacted.ToArray()
        $afterTokens = Get-OcMessagesTokens -Messages $result
        if ($script:Session) {
            $script:Session.compactions += @{ time = Get-OcNowIso; method = 'summary'; before = $beforeTokens; after = $afterTokens }
            Save-OcSession
        }
        if (-not $script:PermissionOptions.NonInteractive) {
            Write-OcInfo "Compacted context: $beforeTokens -> $afterTokens tokens."
        }
        return $result
    }

    $fallback = New-Object System.Collections.Generic.List[object]
    foreach ($message in $systemMessages) { [void]$fallback.Add($message) }
    [void]$fallback.Add(@{ role = 'system'; content = '[Earlier conversation was truncated to fit the context window.]' })
    foreach ($message in $recent) { [void]$fallback.Add($message) }
    $result = $fallback.ToArray()
    $afterTokens = Get-OcMessagesTokens -Messages $result
    if ($script:Session) {
        $script:Session.compactions += @{ time = Get-OcNowIso; method = 'truncate'; before = $beforeTokens; after = $afterTokens }
        Save-OcSession
    }
    return $result
}
