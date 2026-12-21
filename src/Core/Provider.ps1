# Provider adapters: OpenAI-compatible, Anthropic Messages, Databricks.

function Get-OcChatCompletionsUrl {
    param($Provider)

    $base = [string]$Provider.baseURL
    if ([string]::IsNullOrEmpty($base)) {
        throw "Provider '$($Provider.id)' has no baseURL. Set providers.$($Provider.id).baseURL in your config."
    }
    $base = $base.TrimEnd('/')
    if ($base -match '/chat/completions$') { return $base }
    return "$base/chat/completions"
}

function Invoke-OcChat {
    param($Provider,$Model,$Messages,$Tools,[scriptblock]$OnDelta=$null,[scriptblock]$OnReasoning=$null,$Options=$null,[Threading.CancellationToken]$CancellationToken=[Threading.CancellationToken]::None)
    if($null -eq $Options){$Options=@{}}
    $meter=-not(Get-OcValue -Object $Options -Path 'SkipProductBudget' -Default $false)
    if($meter){Enter-OcProductBudget -Kind 'request'}
    $result=$null
    switch($Provider.type){
        'anthropic'{$result=Invoke-OcAnthropicChat -Provider $Provider -Model $Model -Messages $Messages -Tools $Tools -OnDelta $OnDelta -OnReasoning $OnReasoning -Options $Options -CancellationToken $CancellationToken}
        'databricks'{
            $token=Get-OcDatabricksToken -Provider $Provider
            try{$result=Invoke-OcOpenAiChat -Provider $Provider -Model $Model -Messages $Messages -Tools $Tools -OnDelta $OnDelta -OnReasoning $OnReasoning -Options $Options -ApiKey $token -CancellationToken $CancellationToken}
            catch{if($_.Exception.Data['StatusCode'] -eq 401){$token=Get-OcDatabricksToken -Provider $Provider -ForceRefresh;$result=Invoke-OcOpenAiChat -Provider $Provider -Model $Model -Messages $Messages -Tools $Tools -OnDelta $OnDelta -OnReasoning $OnReasoning -Options $Options -ApiKey $token -CancellationToken $CancellationToken}else{throw}}
        }
        default{$result=Invoke-OcOpenAiChat -Provider $Provider -Model $Model -Messages $Messages -Tools $Tools -OnDelta $OnDelta -OnReasoning $OnReasoning -Options $Options -CancellationToken $CancellationToken}
    }
    if($meter){Add-OcProductUsage -Usage $result.usage -ProviderType ([string]$Provider.type)}
    return $result
}

function ConvertTo-OcOpenAiMessages {
    param($Messages)

    $wire = New-Object System.Collections.Generic.List[object]
    foreach ($message in @($Messages)) {
        if ($null -eq $message) { continue }
        $role = [string]$message.role
        $item = @{ role = $role }

        if ($role -eq 'assistant') {
            if ($null -ne $message.content) { $item.content = [string]$message.content }
            else { $item.content = $null }
            if ($message.tool_calls) {
                $calls = @()
                foreach ($call in @($message.tool_calls)) {
                    $calls += @{
                        id       = [string]$call.id
                        type     = 'function'
                        function = @{
                            name      = [string]$call.function.name
                            arguments = [string]$call.function.arguments
                        }
                    }
                }
                if ($calls.Count -gt 0) { $item.tool_calls = $calls }
            }
            if ($null -eq $item.content -and -not $item.ContainsKey('tool_calls')) {
                $item.content = ''
            }
        }
        elseif ($role -eq 'tool') {
            $item.content = if ($null -ne $message.content) { [string]$message.content } else { '' }
            if ($message.tool_call_id) { $item.tool_call_id = [string]$message.tool_call_id }
            if ($message.name) { $item.name = [string]$message.name }
        }
        else {
            if ($role -eq 'user' -and $message.attachments) {
                $parts = @()
                if ($null -ne $message.content -and [string]$message.content -ne '') {
                    $parts += @{ type = 'text'; text = [string]$message.content }
                }
                foreach ($attachment in @($message.attachments)) {
                    if ($null -eq $attachment -or $attachment.type -ne 'image') { continue }
                    $parts += @{
                        type      = 'image_url'
                        image_url = @{
                            url = "data:$($attachment.mediaType);base64,$($attachment.data)"
                        }
                    }
                }
                if ($parts.Count -gt 0) { $item.content = $parts }
                else { $item.content = '' }
            }
            else {
                $item.content = if ($null -ne $message.content) { [string]$message.content } else { '' }
            }
        }

        [void]$wire.Add($item)
    }
    return $wire.ToArray()
}

function ConvertTo-OcOpenAiTools {
    param($Tools)

    $result = @()
    foreach ($tool in @($Tools)) {
        if ($null -eq $tool) { continue }
        $parameters = $tool.parameters
        if ($null -eq $parameters) {
            $parameters = @{ type = 'object'; properties = @{} }
        }
        $result += @{
            type     = 'function'
            function = @{
                name        = [string]$tool.name
                description = [string]$tool.description
                parameters  = $parameters
            }
        }
    }
    return $result
}

function Merge-OcChatBody {
    param($Base, $Extra)
    if ($null -eq $Extra) { return $Base }
    if ($Extra -isnot [System.Collections.IDictionary]) { return $Base }
    return Merge-OcConfig -Base $Base -Overlay $Extra
}

function Invoke-OcOpenAiChat {
    param(
        $Provider,
        $Model,
        $Messages,
        $Tools,
        [scriptblock]$OnDelta = $null,
        [scriptblock]$OnReasoning = $null,
        $Options = @{},
        $ApiKey = $null,
        [System.Threading.CancellationToken]$CancellationToken = [System.Threading.CancellationToken]::None
    )

    $key = $ApiKey
    if ($null -eq $key) { $key = Get-OcProviderApiKey -Provider $Provider }

    $url = Get-OcChatCompletionsUrl -Provider $Provider
    # Wrapped in @() on purpose: PowerShell unwraps a one-element array on return, so the
    # single-message case (the -Doctor online probe sends exactly one) used to serialise as
    # {"messages":{...}} and a strict gateway answered HTTP 400.
    $wireMessages = @(ConvertTo-OcOpenAiMessages -Messages $Messages)
    $wireTools = @(ConvertTo-OcOpenAiTools -Tools $Tools)

    $body = @{
        model    = [string]$Model.modelID
        messages = $wireMessages
        stream   = $true
    }

    if ($wireTools.Count -gt 0 -and $Model.tools -ne $false) {
        $body.tools = $wireTools
        $body.tool_choice = 'auto'
    }

    $temperature = $Model.temperature
    if ($Options.ContainsKey('Temperature')) { $temperature = $Options.Temperature }
    if ($null -ne $temperature) {
        $body.temperature = [double]$temperature
    }
    if ($Model.output) {
        $body.max_tokens = [int]$Model.output
    }
    if ($Options.ContainsKey('MaxTokens') -and $Options.MaxTokens) {
        $body.max_tokens = [int]$Options.MaxTokens
    }

    # Reasoning effort is opt-in. 'default' (the sentinel the settings UI stores) sends
    # nothing, so a provider that rejects the parameter is never affected by the setting.
    # A model definition can still pin its own value through models.<id>.body, merged below.
    $effort = ''
    if ($Options.ContainsKey('ReasoningEffort')) { $effort = [string]$Options.ReasoningEffort }
    if ($effort -and $effort -ne 'default') { $body.reasoning_effort = $effort }

    # Request usage in the final stream chunk when the provider supports it.
    if ($Provider.id -in @('openai', 'deepseek', 'openrouter')) {
        $body.stream_options = @{ include_usage = $true }
    }

    $body = Merge-OcChatBody -Base $body -Extra $Provider.body
    $body = Merge-OcChatBody -Base $body -Extra $Model.body

    $headers = @{}
    foreach ($name in (Get-OcDictionaryKeys -Dictionary $Provider.headers)) { $headers[$name] = $Provider.headers[$name] }
    foreach ($name in (Get-OcDictionaryKeys -Dictionary $Model.headers)) { $headers[$name] = $Model.headers[$name] }
    if ($key) { $headers['Authorization'] = "Bearer $key" }

    $state = @{
        Emitted     = $false
        Completed   = $false
        Terminated  = $false
        Text        = New-Object System.Text.StringBuilder
        Reasoning   = New-Object System.Text.StringBuilder
        ToolCalls   = @{}
        Usage       = @{ input = 0; output = 0; cacheRead = 0; cacheWrite = 0 }
        FinishReason = $null
    }

    $eventHandler = {
        param($event)

        $data = $event.data
        if ([string]::IsNullOrWhiteSpace($data)) { return }
        if ($data.Trim() -eq '[DONE]') {
            # OpenAI-compatible terminal marker: the stream is complete, so the reader can
            # stop even if the gateway keeps the connection open.
            $state.Completed = $true
            $state.Terminated = $true
            return
        }

        try {
            $chunk = $data | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            return
        }

        if ($chunk.error) {
            $message = 'Provider returned an error'
            if ($chunk.error.message) { $message = [string]$chunk.error.message }
            elseif ($chunk.error -is [string]) { $message = [string]$chunk.error }
            throw $message
        }

        if ($chunk.usage) {
            $inputTokens = 0
            $outputTokens = 0
            if ($null -ne $chunk.usage.prompt_tokens) { $inputTokens = [int]$chunk.usage.prompt_tokens }
            elseif ($null -ne $chunk.usage.input_tokens) { $inputTokens = [int]$chunk.usage.input_tokens }
            if ($null -ne $chunk.usage.completion_tokens) { $outputTokens = [int]$chunk.usage.completion_tokens }
            elseif ($null -ne $chunk.usage.output_tokens) { $outputTokens = [int]$chunk.usage.output_tokens }
            if ($inputTokens -gt 0 -or $outputTokens -gt 0) {
                $state.Usage.input = $inputTokens
                $state.Usage.output = $outputTokens
            }
            # OpenAI-compatible providers report automatic prefix cache hits here.
            if ($chunk.usage.prompt_tokens_details -and $null -ne $chunk.usage.prompt_tokens_details.cached_tokens) {
                $state.Usage.cacheRead = [int]$chunk.usage.prompt_tokens_details.cached_tokens
            }
            elseif ($null -ne $chunk.usage.prompt_cache_hit_tokens) {
                $state.Usage.cacheRead = [int]$chunk.usage.prompt_cache_hit_tokens
            }
        }

        $choices = @($chunk.choices)
        if ($choices.Count -eq 0) { return }
        $choice = $choices[0]
        if ($null -eq $choice) { return }

        if ($choice.delta) {
            $content = $choice.delta.content
            if ($null -ne $content -and [string]$content -ne '') {
                [void]$state.Text.Append([string]$content)
                $state.Emitted = $true
                if ($OnDelta) { & $OnDelta ([string]$content) }
            }

            $reasoning = $choice.delta.reasoning_content
            if ($null -eq $reasoning) { $reasoning = $choice.delta.reasoning }
            if ($null -ne $reasoning -and [string]$reasoning -ne '') {
                [void]$state.Reasoning.Append([string]$reasoning)
                $state.Emitted = $true
                if ($OnReasoning) { & $OnReasoning ([string]$reasoning) }
            }

            foreach ($toolCall in @($choice.delta.tool_calls)) {
                if ($null -eq $toolCall) { continue }
                $index = 0
                if ($null -ne $toolCall.index) { $index = [int]$toolCall.index }
                if (-not $state.ToolCalls.ContainsKey($index)) {
                    $state.ToolCalls[$index] = @{ id = ''; name = ''; arguments = '' }
                }
                $slot = $state.ToolCalls[$index]
                if ($toolCall.id) { $slot.id = [string]$toolCall.id }
                if ($toolCall.function) {
                    if ($toolCall.function.name) { $slot.name += [string]$toolCall.function.name }
                    if ($null -ne $toolCall.function.arguments) { $slot.arguments += [string]$toolCall.function.arguments }
                }
            }
        }

        if ($choice.finish_reason) {
            $state.FinishReason = [string]$choice.finish_reason
            # Some gateways omit [DONE]: a finish_reason is a completion marker too.
            $state.Completed = $true
        }
    }

    $action = {
        $result = Invoke-OcHttp -Method 'POST' -Url $url -Headers $headers -Body (ConvertTo-OcJson -InputObject $body) `
            -HeaderTimeout ([int]$Options.RequestTimeout) -CancellationToken $CancellationToken
        $response = $result.Response
        try {
            Read-OcSseStream -Response $response -OnEvent $eventHandler `
                -ChunkTimeout ([int]$Options.ChunkTimeout) -CancellationToken $CancellationToken `
                -ShouldStop { $state.Terminated }
        }
        finally {
            $response.Dispose()
            if ($result.Request) { $result.Request.Dispose() }
            if ($result.Linked) { $result.Linked.Dispose() }
        }
        # A stream that ends without [DONE]/finish_reason is incomplete: the answer (or a
        # tool call) may be truncated, so it must not be executed as if it had finished.
        if (-not $state.Completed) {
            throw "The provider stream ended before a completion marker (finish_reason / [DONE]); the response may be truncated."
        }
    }

    try {
        Invoke-OcChatWithRetry -Action $action -State $state -OnRetry {
            param($attempt, $delay)
            Write-OcLog -Level 'WARN' -Message "provider retry $attempt in ${delay}s ($($Provider.id)/$($Model.id))"
            # A retried stream starts from scratch: keeping the partial text or tool call
            # fragments of the failed attempt would duplicate output and corrupt json.
            $state.Emitted = $false
            $state.Completed = $false
            $state.Terminated = $false
            $state.Text = New-Object System.Text.StringBuilder
            $state.Reasoning = New-Object System.Text.StringBuilder
            $state.ToolCalls = @{}
            $state.Usage = @{ input = 0; output = 0; cacheRead = 0; cacheWrite = 0 }
            $state.FinishReason = $null
        } | Out-Null
    }
    catch {
        # Keep the typed error. The message is formatted for the user, but the original
        # exception (Data['StatusCode'], Data['RetryAfter'], the type) is what retry
        # decisions and the Databricks 401 refresh read - throwing a bare string threw all
        # of that away, so a real 401 never refreshed the token.
        throw (New-OcProviderError -ErrorRecord $_ -Provider $Provider -Model $Model)
    }

    $toolCalls = @()
    foreach ($index in @((Get-OcDictionaryKeys -Dictionary $state.ToolCalls) | Sort-Object)) {
        $slot = $state.ToolCalls[$index]
        if (-not $slot.name) { continue }
        $arguments = $slot.arguments
        if ([string]::IsNullOrWhiteSpace($arguments)) { $arguments = '{}' }
        $id = $slot.id
        if (-not $id) { $id = "call_$index" }
        $toolCalls += @{
            id       = $id
            type     = 'function'
            function = @{
                name      = $slot.name
                arguments = $arguments
            }
        }
    }

    return @{
        text         = $state.Text.ToString()
        reasoning    = $state.Reasoning.ToString()
        toolCalls    = $toolCalls
        usage        = $state.Usage
        finishReason = $state.FinishReason
    }
}

function Add-OcAnthropicMessage {
    param($List, [string]$Role, $Blocks)

    if ($List.Count -gt 0) {
        $last = $List[$List.Count - 1]
        if ($last.role -eq $Role) {
            $combined = @($last.content) + @($Blocks)
            $last.content = $combined
            return
        }
    }
    [void]$List.Add(@{ role = $Role; content = @($Blocks) })
}

function ConvertTo-OcAnthropicPayload {
    param($Messages)

    $systemParts = New-Object System.Collections.Generic.List[string]
    $list = New-Object System.Collections.Generic.List[object]

    foreach ($message in @($Messages)) {
        if ($null -eq $message) { continue }
        switch ([string]$message.role) {
            'system' {
                if ($message.content) { [void]$systemParts.Add([string]$message.content) }
            }
            'user' {
                $blocks = @()
                if ($null -ne $message.content -and [string]$message.content -ne '') {
                    $blocks += @{ type = 'text'; text = [string]$message.content }
                }
                foreach ($attachment in @($message.attachments)) {
                    if ($null -eq $attachment -or $attachment.type -ne 'image') { continue }
                    $blocks += @{
                        type   = 'image'
                        source = @{
                            type       = 'base64'
                            media_type = [string]$attachment.mediaType
                            data       = [string]$attachment.data
                        }
                    }
                }
                if ($blocks.Count -eq 0) { $blocks += @{ type = 'text'; text = '' } }
                Add-OcAnthropicMessage -List $list -Role 'user' -Blocks $blocks
            }
            'assistant' {
                $blocks = @()
                if ($message.content) { $blocks += @{ type = 'text'; text = [string]$message.content } }
                foreach ($call in @($message.tool_calls)) {
                    if ($null -eq $call) { continue }
                    $inputObject = @{}
                    try {
                        if ($call.function.arguments) {
                            $inputObject = ConvertFrom-OcJsonc -Text ([string]$call.function.arguments)
                        }
                    }
                    catch {
                        $inputObject = @{}
                    }
                    if ($null -eq $inputObject) { $inputObject = @{} }
                    $blocks += @{
                        type  = 'tool_use'
                        id    = [string]$call.id
                        name  = [string]$call.function.name
                        input = $inputObject
                    }
                }
                if ($blocks.Count -eq 0) { $blocks += @{ type = 'text'; text = '' } }
                Add-OcAnthropicMessage -List $list -Role 'assistant' -Blocks $blocks
            }
            'tool' {
                $content = [string]$message.content
                if ([string]::IsNullOrEmpty($content)) { $content = '(no output)' }
                Add-OcAnthropicMessage -List $list -Role 'user' -Blocks @(@{
                        type        = 'tool_result'
                        tool_use_id = [string]$message.tool_call_id
                        content     = $content
                    })
            }
        }
    }

    return @{
        system   = ($systemParts -join "`n`n")
        messages = $list.ToArray()
    }
}

function ConvertTo-OcAnthropicTools {
    param($Tools)

    $result = @()
    foreach ($tool in @($Tools)) {
        if ($null -eq $tool) { continue }
        $parameters = $tool.parameters
        if ($null -eq $parameters) { $parameters = @{ type = 'object'; properties = @{} } }
        $result += @{
            name         = [string]$tool.name
            description  = [string]$tool.description
            input_schema = $parameters
        }
    }
    return $result
}

function Get-OcAnthropicMessagesUrl {
    param($Provider)

    $base = [string]$Provider.baseURL
    if ([string]::IsNullOrEmpty($base)) {
        throw "Provider '$($Provider.id)' has no baseURL."
    }
    $base = $base.TrimEnd('/')
    if ($base -match '/messages$') { return $base }
    if ($base -match '/v1$') { return "$base/messages" }
    return "$base/v1/messages"
}

function Test-OcPromptCacheEnabled {
    param($Provider, $Model, $Options)

    # Explicit override wins, then model, then provider. Prompt caching is on by default.
    if ($Options -and $Options.ContainsKey('PromptCache') -and $null -ne $Options.PromptCache) {
        return (ConvertTo-OcBool -Value $Options.PromptCache -Default $true)
    }
    if ($null -ne $Model -and $null -ne $Model.cache) {
        return (ConvertTo-OcBool -Value $Model.cache -Default $true)
    }
    if ($null -ne $Provider -and $null -ne $Provider.cache) {
        return (ConvertTo-OcBool -Value $Provider.cache -Default $true)
    }
    return $true
}

function Add-OcAnthropicCacheBreakpoint {
    param($Block)

    # Anthropic rejects cache breakpoints on empty text blocks.
    if ($null -eq $Block) { return $null }
    if ($Block -isnot [System.Collections.IDictionary]) { return $Block }
    if ([string]$Block.type -eq 'text' -and [string]::IsNullOrEmpty([string]$Block.text)) { return $Block }
    $Block['cache_control'] = @{ type = 'ephemeral' }
    return $Block
}

function Invoke-OcAnthropicChat {
    param(
        $Provider,
        $Model,
        $Messages,
        $Tools,
        [scriptblock]$OnDelta = $null,
        [scriptblock]$OnReasoning = $null,
        $Options = @{},
        [System.Threading.CancellationToken]$CancellationToken = [System.Threading.CancellationToken]::None
    )

    $key = Get-OcProviderApiKey -Provider $Provider
    if (-not $key) {
        throw "Anthropic requires an API key. Run /connect anthropic or set ANTHROPIC_API_KEY."
    }

    $url = Get-OcAnthropicMessagesUrl -Provider $Provider
    $payload = ConvertTo-OcAnthropicPayload -Messages $Messages
    $wireTools = @(ConvertTo-OcAnthropicTools -Tools $Tools)
    $cacheEnabled = Test-OcPromptCacheEnabled -Provider $Provider -Model $Model -Options $Options

    $body = @{
        model      = [string]$Model.modelID
        max_tokens = if ($Model.output) { [int]$Model.output } else { 8192 }
        messages   = $payload.messages
        stream     = $true
    }

    # Three breakpoints (system, tools, latest turn) let Anthropic reuse the whole prefix.
    if ($payload.system) {
        if ($cacheEnabled) {
            $body.system = @(@{
                    type          = 'text'
                    text          = [string]$payload.system
                    cache_control = @{ type = 'ephemeral' }
                })
        }
        else {
            $body.system = $payload.system
        }
    }
    if ($wireTools.Count -gt 0 -and $Model.tools -ne $false) {
        if ($cacheEnabled) {
            Add-OcAnthropicCacheBreakpoint -Block $wireTools[$wireTools.Count - 1] | Out-Null
        }
        $body.tools = $wireTools
    }
    if ($cacheEnabled) {
        $messageList = @($body.messages)
        if ($messageList.Count -gt 0) {
            $lastBlocks = @($messageList[$messageList.Count - 1].content)
            if ($lastBlocks.Count -gt 0) {
                Add-OcAnthropicCacheBreakpoint -Block $lastBlocks[$lastBlocks.Count - 1] | Out-Null
            }
        }
    }

    $temperature = $Model.temperature
    if ($Options.ContainsKey('Temperature')) { $temperature = $Options.Temperature }
    if ($null -ne $temperature) {
        $body.temperature = [Math]::Max(0, [Math]::Min(1, [double]$temperature))
    }
    if ($Options.ContainsKey('MaxTokens') -and $Options.MaxTokens) {
        $body.max_tokens = [int]$Options.MaxTokens
    }

    $body = Merge-OcChatBody -Base $body -Extra $Provider.body
    $body = Merge-OcChatBody -Base $body -Extra $Model.body

    $headers = @{
        'x-api-key'         = $key
        'anthropic-version' = '2023-06-01'
    }
    foreach ($name in (Get-OcDictionaryKeys -Dictionary $Provider.headers)) { $headers[$name] = $Provider.headers[$name] }
    foreach ($name in (Get-OcDictionaryKeys -Dictionary $Model.headers)) { $headers[$name] = $Model.headers[$name] }

    $state = @{
        Emitted      = $false
        Completed    = $false
        Terminated   = $false
        Text         = New-Object System.Text.StringBuilder
        Reasoning    = New-Object System.Text.StringBuilder
        ToolCalls    = @{}
        Usage        = @{ input = 0; output = 0; cacheRead = 0; cacheWrite = 0 }
        FinishReason = $null
    }

    $eventHandler = {
        param($event)

        $data = $event.data
        if ([string]::IsNullOrWhiteSpace($data)) { return }

        try {
            $chunk = $data | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            return
        }

        $type = [string]$event.event
        if (-not $type -and $chunk.type) { $type = [string]$chunk.type }

        switch ($type) {
            'message_start' {
                if ($chunk.message -and $chunk.message.usage) {
                    $startUsage = $chunk.message.usage
                    if ($null -ne $startUsage.input_tokens) {
                        $state.Usage.input = [int]$startUsage.input_tokens
                    }
                    if ($null -ne $startUsage.cache_read_input_tokens) {
                        $state.Usage.cacheRead = [int]$startUsage.cache_read_input_tokens
                    }
                    if ($null -ne $startUsage.cache_creation_input_tokens) {
                        $state.Usage.cacheWrite = [int]$startUsage.cache_creation_input_tokens
                    }
                }
            }
            'content_block_start' {
                $index = 0
                if ($null -ne $chunk.index) { $index = [int]$chunk.index }
                if ($chunk.content_block -and $chunk.content_block.type -eq 'tool_use') {
                    $state.ToolCalls[$index] = @{
                        id        = [string]$chunk.content_block.id
                        name      = [string]$chunk.content_block.name
                        arguments = ''
                    }
                }
            }
            'content_block_delta' {
                $index = 0
                if ($null -ne $chunk.index) { $index = [int]$chunk.index }
                $delta = $chunk.delta
                if ($null -eq $delta) { return }

                if ($delta.type -eq 'text_delta' -and $null -ne $delta.text) {
                    [void]$state.Text.Append([string]$delta.text)
                    $state.Emitted = $true
                    if ($OnDelta) { & $OnDelta ([string]$delta.text) }
                }
                elseif ($delta.type -eq 'thinking_delta' -and $null -ne $delta.thinking) {
                    [void]$state.Reasoning.Append([string]$delta.thinking)
                    $state.Emitted = $true
                    if ($OnReasoning) { & $OnReasoning ([string]$delta.thinking) }
                }
                elseif ($delta.type -eq 'input_json_delta' -and $null -ne $delta.partial_json) {
                    if (-not $state.ToolCalls.ContainsKey($index)) {
                        $state.ToolCalls[$index] = @{ id = ''; name = ''; arguments = '' }
                    }
                    $state.ToolCalls[$index].arguments += [string]$delta.partial_json
                }
            }
            'message_delta' {
                if ($chunk.delta -and $chunk.delta.stop_reason) {
                    $state.FinishReason = [string]$chunk.delta.stop_reason
                    $state.Completed = $true
                }
                if ($chunk.usage -and $null -ne $chunk.usage.output_tokens) {
                    $state.Usage.output = [int]$chunk.usage.output_tokens
                }
            }
            'message_stop' {
                # Anthropic's terminal event for the message stream: complete, and the reader
                # may stop even if the connection stays open.
                $state.Completed = $true
                $state.Terminated = $true
            }
            'error' {
                $message = 'Anthropic returned an error'
                if ($chunk.error -and $chunk.error.message) { $message = [string]$chunk.error.message }
                throw $message
            }
        }
    }

    $action = {
        $result = Invoke-OcHttp -Method 'POST' -Url $url -Headers $headers -Body (ConvertTo-OcJson -InputObject $body) `
            -HeaderTimeout ([int]$Options.RequestTimeout) -CancellationToken $CancellationToken
        $response = $result.Response
        try {
            Read-OcSseStream -Response $response -OnEvent $eventHandler `
                -ChunkTimeout ([int]$Options.ChunkTimeout) -CancellationToken $CancellationToken `
                -ShouldStop { $state.Terminated }
        }
        finally {
            $response.Dispose()
            if ($result.Request) { $result.Request.Dispose() }
            if ($result.Linked) { $result.Linked.Dispose() }
        }
        # Anthropic ends the message stream with message_stop; a stream that closes without
        # it (or a stop_reason) is incomplete and must not be read as a finished answer.
        if (-not $state.Completed) {
            throw "The provider stream ended before a completion marker (message_stop / stop_reason); the response may be truncated."
        }
    }

    try {
        Invoke-OcChatWithRetry -Action $action -State $state -OnRetry {
            param($attempt, $delay)
            Write-OcLog -Level 'WARN' -Message "anthropic retry $attempt in ${delay}s"
            # See the OpenAI path: a retry must not keep the fragments of the failed run.
            $state.Emitted = $false
            $state.Completed = $false
            $state.Terminated = $false
            $state.Text = New-Object System.Text.StringBuilder
            $state.Reasoning = New-Object System.Text.StringBuilder
            $state.ToolCalls = @{}
            $state.Usage = @{ input = 0; output = 0; cacheRead = 0; cacheWrite = 0 }
            $state.FinishReason = $null
        } | Out-Null
    }
    catch {
        # Keep the typed error. The message is formatted for the user, but the original
        # exception (Data['StatusCode'], Data['RetryAfter'], the type) is what retry
        # decisions and the Databricks 401 refresh read - throwing a bare string threw all
        # of that away, so a real 401 never refreshed the token.
        throw (New-OcProviderError -ErrorRecord $_ -Provider $Provider -Model $Model)
    }

    $toolCalls = @()
    foreach ($index in @((Get-OcDictionaryKeys -Dictionary $state.ToolCalls) | Sort-Object)) {
        $slot = $state.ToolCalls[$index]
        if (-not $slot.name) { continue }
        $arguments = $slot.arguments
        if ([string]::IsNullOrWhiteSpace($arguments)) { $arguments = '{}' }
        $toolCalls += @{
            id       = [string]$slot.id
            type     = 'function'
            function = @{
                name      = [string]$slot.name
                arguments = $arguments
            }
        }
    }

    return @{
        text         = $state.Text.ToString()
        reasoning    = $state.Reasoning.ToString()
        toolCalls    = $toolCalls
        usage        = $state.Usage
        finishReason = $state.FinishReason
    }
}
