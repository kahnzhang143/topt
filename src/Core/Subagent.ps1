# Read-only subagent used by the task tool.

$script:SubagentDepth = 0

function Invoke-OcSubagent {
    param(
        [string]$Description,
        [string]$Prompt,
        [string]$AgentName = 'explore'
    )

    if (-not $Prompt) { throw 'Subagent prompt is required.' }

    # Every exit path reports whether the delegation produced an answer: the `task` tool
    # uses the status directly, and the parallel `tasks` workers read it after this
    # function returns (each worker has its own runspace). The slot is reset first, so a
    # stale status can never be mistaken for this run's result; when this runs inside the
    # task tool the outer frame restores its own status afterwards.
    [void](Reset-OcLastToolStatus)

    if ($script:SubagentDepth -ge 2) {
        [void](Set-OcLastToolStatus -ErrorCode 'TOOL_ERROR' -Ok $false)
        return 'Subagent nesting limit reached.'
    }

    $config = Get-OcConfig
    if (-not $config.agents.ContainsKey($AgentName)) {
        [void](Set-OcLastToolStatus -ErrorCode 'TOOL_ERROR' -Ok $false)
        return "Unknown subagent '$AgentName'."
    }

    $agentConfig = Get-OcAgentConfig -Name $AgentName
    $allowedTools = @('read', 'grep', 'glob', 'list')
    if ($agentConfig.tools) {
        $allowedTools = @($agentConfig.tools | Where-Object { $_ -in @('read', 'grep', 'glob', 'list') })
    }

    $previousAgent = $script:CurrentAgent
    $script:CurrentAgent = $AgentName
    $script:SubagentDepth++

    try {
        $model = Get-OcCurrentModel -AgentName $AgentName
        $systemPrompt = Build-OcSystemPrompt -AgentName $AgentName -UserQuery $Prompt
        $messages = @(
            @{ role = 'system'; content = $systemPrompt },
            @{ role = 'user'; content = $Prompt }
        )

        $allDefinitions = @(Get-OcToolDefinitions)
        $toolDefinitions = @($allDefinitions | Where-Object { $_.name -in $allowedTools })

        $maxSteps = 15
        if ($config.options -and $config.options.maxSubagentSteps) {
            $maxSteps = [int]$config.options.maxSubagentSteps
        }

        Write-OcLog -Level 'INFO' -Message "subagent $AgentName start: $Description"

        for ($step = 0; $step -lt $maxSteps; $step++) {
            $result = Invoke-OcChat -Provider $model.providerConfig -Model $model -Messages $messages `
                -Tools $toolDefinitions -Options @{
                    RequestTimeout = [int]$config.options.requestTimeout
                    ChunkTimeout   = [int]$config.options.chunkTimeout
                }

            $assistantMessage = @{
                role       = 'assistant'
                content    = $result.text
                tool_calls = $result.toolCalls
            }
            $messages += $assistantMessage

            if (-not $result.toolCalls -or @($result.toolCalls).Count -eq 0) {
                $answer = [string]$result.text
                if (-not $answer) { $answer = '(subagent produced no answer)' }
                [void](Set-OcLastToolStatus -ErrorCode '' -Ok $true)
                return $answer
            }

            foreach ($call in @($result.toolCalls)) {
                $name = [string]$call.function.name
                if ($name -notin $allowedTools) {
                    $messages += @{
                        role         = 'tool'
                        tool_call_id = [string]$call.id
                        name         = $name
                        content      = "Tool '$name' is not available to this subagent."
                    }
                    continue
                }

                $arguments = @{}
                try {
                    if ($call.function.arguments) {
                        $arguments = ConvertFrom-OcJsonc -Text ([string]$call.function.arguments)
                    }
                    if ($null -eq $arguments) { $arguments = @{} }
                }
                catch {
                    $messages += @{
                        role         = 'tool'
                        tool_call_id = [string]$call.id
                        name         = $name
                        content      = "Invalid JSON arguments: $($_.Exception.Message)"
                    }
                    continue
                }

                # No -SkipPermission: the subagent only gets read only tools, but a
                # sensitive file or a path outside the project still needs the parent's
                # decision instead of being read silently.
                $toolResult = Invoke-OcTool -Name $name -Arguments $arguments
                $messages += @{
                    role         = 'tool'
                    tool_call_id = [string]$call.id
                    name         = $name
                    content      = [string]$toolResult
                }
            }
        }

        # It did not finish, so the delegation is not a success.
        [void](Set-OcLastToolStatus -ErrorCode 'TOOL_ERROR' -Ok $false)
        return 'Subagent stopped after reaching the step limit.'
    }
    catch {
        # The caller (the task tool) reports this as a failed call: a subagent that ended
        # with an error is not a successful delegation.
        [void](Set-OcLastToolStatus -ErrorCode 'TOOL_ERROR' -Ok $false)
        return "Subagent failed: $($_.Exception.Message)"
    }
    finally {
        $script:SubagentDepth--
        $script:CurrentAgent = $previousAgent
    }
}
