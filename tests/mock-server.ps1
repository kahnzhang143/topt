#Requires -Version 5.1
# Local mock LLM server for integration tests.
param(
    [int]$Port = 18080,
    [string]$LogPath = ''
)

$ErrorActionPreference = 'Stop'
if (-not $LogPath) {
    $LogPath = Join-Path ([System.IO.Path]::GetTempPath()) "topt-mock-$Port.log"
}
$script:LogPath = $LogPath
$script:Counts = @{}
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-MockLog {
    param([string]$Text)
    [System.IO.File]::AppendAllText($script:LogPath, $Text + [Environment]::NewLine, $script:Utf8)
}

function Read-RequestBody {
    param($Context)
    $reader = New-Object System.IO.StreamReader($Context.Request.InputStream, $Context.Request.ContentEncoding)
    try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    try { return ($text | ConvertFrom-Json) } catch { return $null }
}

function Send-JsonResponse {
    param($Context, [int]$StatusCode, $Object)
    $json = $Object | ConvertTo-Json -Depth 30 -Compress
    $bytes = $script:Utf8.GetBytes($json)
    $Context.Response.StatusCode = $StatusCode
    $Context.Response.ContentType = 'application/json; charset=utf-8'
    $Context.Response.ContentLength64 = $bytes.Length
    $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Context.Response.Close()
}

function Start-SseResponse {
    param($Context)
    $Context.Response.StatusCode = 200
    $Context.Response.ContentType = 'text/event-stream; charset=utf-8'
    $Context.Response.Headers.Add('Cache-Control', 'no-cache')
    $Context.Response.Headers.Add('Connection', 'keep-alive')
    $Context.Response.SendChunked = $true
    $writer = New-Object System.IO.StreamWriter($Context.Response.OutputStream, $script:Utf8)
    $writer.NewLine = "`n"
    $writer.AutoFlush = $true
    return $writer
}

function Send-Sse {
    param($Writer, $Data, [string]$EventName = '')
    if ($EventName) { $Writer.WriteLine("event: $EventName") }
    $json = if ($Data -is [string]) { $Data } else { $Data | ConvertTo-Json -Depth 30 -Compress }
    foreach ($line in ($json -split "`n")) {
        $Writer.WriteLine("data: $line")
    }
    $Writer.WriteLine('')
    $Writer.Flush()
    Start-Sleep -Milliseconds 3
}

function Get-ToolResultText {
    param($Messages)
    $last = ''
    foreach ($message in @($Messages)) {
        if ($message -and $message.role -eq 'tool' -and $message.content) {
            $last = [string]$message.content
        }
    }
    return $last
}

function Test-AnthropicToolResult {
    param($Messages)
    foreach ($message in @($Messages)) {
        foreach ($block in @($message.content)) {
            if ($block -and $block.type -eq 'tool_result') { return $true }
        }
    }
    return $false
}

function Get-NoteText {
    try {
        return [System.IO.File]::ReadAllText((Join-Path (Get-Location).Path 'note.txt'))
    }
    catch {
        return 'missing'
    }
}

function Handle-OpenAiChat {
    param($Context)

    $body = Read-RequestBody -Context $Context
    Write-MockLog -Text ("OPENAI " + ($body | ConvertTo-Json -Depth 40 -Compress))

    $model = [string]$body.model
    if (-not $script:Counts.ContainsKey($model)) { $script:Counts[$model] = 0 }
    $script:Counts[$model]++

    if ($model -eq 'mock-500' -and $script:Counts[$model] -le 2) {
        $Context.Response.StatusCode = 500
        Send-JsonResponse -Context $Context -StatusCode 500 -Object @{ error = @{ message = 'mock transient failure' } }
        return
    }

    # A non retryable failure. Used to prove a provider error keeps its status code and its
    # original exception instead of degrading into a plain string.
    if ($model -eq 'mock-401') {
        Send-JsonResponse -Context $Context -StatusCode 401 -Object @{ error = @{ message = 'mock unauthorized' } }
        return
    }

    $messages = @($body.messages)
    $toolResult = Get-ToolResultText -Messages $messages
    $hasToolResult = $toolResult -ne ''
    $hasTools = $false
    if ($null -ne $body.tools) { $hasTools = @($body.tools).Count -gt 0 }

    # A *non retryable* failure (400), and only once a tool result is in play: this is how
    # a subagent can succeed on its inner tool call and still fail afterwards.
    if ($model -eq 'mock-bad-request' -and $hasToolResult) {
        Send-JsonResponse -Context $Context -StatusCode 400 -Object @{ error = @{ message = 'mock bad request' } }
        return
    }

    $writer = Start-SseResponse -Context $Context
    try {
        if ($model -eq 'mock-slow') {
            try {
                for ($index = 0; $index -lt 20; $index++) {
                    Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ content = "slow-$index " }; finish_reason = $null }) }
                    Start-Sleep -Milliseconds 300
                }
                Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{}; finish_reason = 'stop' }) }
                Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(); usage = @{ prompt_tokens = 11; completion_tokens = 20 } }
            }
            catch { }
        }
        elseif ($model -eq 'mock-reasoning') {
            # A model that streams its thinking first: the session must keep it so the
            # export can show it again.
            foreach ($chunk in @('Let', ' me', ' think.')) {
                Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ reasoning_content = $chunk }; finish_reason = $null }) }
            }
            foreach ($chunk in @('Answer', ' ready', '.')) {
                Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ content = $chunk }; finish_reason = $null }) }
            }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{}; finish_reason = 'stop' }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(); usage = @{ prompt_tokens = 11; completion_tokens = 5 } }
        }
        elseif ($model -eq 'mock-refusal' -and -not $hasToolResult) {
            # Calls bash with a command whose *output* is the exact framework refusal
            # sentence: the call itself succeeds, so the status must stay ok.
            $arguments = '{"command":"Write-Output \"Permission denied by user for tool ''read''.\""}'
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ role = 'assistant'; tool_calls = @(@{ index = 0; id = 'call_refusal_1'; type = 'function'; function = @{ name = 'bash'; arguments = $arguments } }) }; finish_reason = $null }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{}; finish_reason = 'tool_calls' }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(); usage = @{ prompt_tokens = 11; completion_tokens = 7 } }
        }
        elseif ($model -eq 'mock-throwing' -and -not $hasToolResult) {
            # Calls bash with a command that fails with a terminating error: the child
            # runspace has to report that as a failure, not as successful output.
            $arguments = '{"command":"throw \"probe failure\""}'
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ role = 'assistant'; tool_calls = @(@{ index = 0; id = 'call_throwing_1'; type = 'function'; function = @{ name = 'bash'; arguments = $arguments } }) }; finish_reason = $null }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{}; finish_reason = 'tool_calls' }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(); usage = @{ prompt_tokens = 11; completion_tokens = 7 } }
        }
        elseif ($model -eq 'mock-bad-request' -and $hasTools -and -not $hasToolResult) {
            # First turn: a read tool call, successfully executed by the subagent. The
            # second turn is refused with a non retryable 400, so the subagent fails
            # *after* a successful inner tool call.
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ role = 'assistant'; tool_calls = @(@{ index = 0; id = 'call_bad_1'; type = 'function'; function = @{ name = 'read'; arguments = '{"path":"note.txt"}' } }) }; finish_reason = $null }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{}; finish_reason = 'tool_calls' }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(); usage = @{ prompt_tokens = 11; completion_tokens = 7 } }
        }
        elseif ($model -eq 'mock-tools' -and $hasTools -and -not $hasToolResult) {
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ role = 'assistant'; tool_calls = @(@{ index = 0; id = 'call_mock_1'; type = 'function'; function = @{ name = 'read'; arguments = '{"path":"' } }) }; finish_reason = $null }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ tool_calls = @(@{ index = 0; function = @{ arguments = 'note.txt"}' } }) }; finish_reason = $null }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{}; finish_reason = 'tool_calls' }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(); usage = @{ prompt_tokens = 11; completion_tokens = 7 } }
        }
        elseif ($model -eq 'mock-unterminated') {
            # A complete tool call, then the connection closes without finish_reason/[DONE]:
            # the client must call this an incomplete stream and must not execute the call.
            $arguments = '{"path":"note.txt"}'
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ role = 'assistant'; tool_calls = @(@{ index = 0; id = 'call_unterminated'; type = 'function'; function = @{ name = 'read'; arguments = $arguments } }) }; finish_reason = $null }) }
            # No finish_reason and no [DONE]: the response ends here.
        }
        else {
            $text = 'Hello from mock.'
            if ($hasToolResult) {
                $text = "MOCK_TOOL_OK: $toolResult"
            }
            $chunks = @('Hello', ' from', ' mock', '.')
            if ($hasToolResult) { $chunks = @('MOCK_TOOL_OK: ', $toolResult) }
            foreach ($chunk in $chunks) {
                Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{ content = $chunk }; finish_reason = $null }) }
            }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(@{ index = 0; delta = @{}; finish_reason = 'stop' }) }
            Send-Sse -Writer $writer -Data @{ id = 'mock-1'; object = 'chat.completion.chunk'; choices = @(); usage = @{ prompt_tokens = 11; completion_tokens = 5 } }
        }
        if ($model -ne 'mock-unterminated') {
            Send-Sse -Writer $writer -Data '[DONE]'
        }
    }
    finally {
        $writer.Dispose()
        try { $Context.Response.Close() } catch { }
    }
}

function Handle-AnthropicMessages {
    param($Context)

    $body = Read-RequestBody -Context $Context
    Write-MockLog -Text ("ANTHROPIC " + ($body | ConvertTo-Json -Depth 40 -Compress))

    $hasToolResult = Test-AnthropicToolResult -Messages $body.messages
    $hasTools = $false
    if ($null -ne $body.tools) { $hasTools = @($body.tools).Count -gt 0 }

    # Count prompt-cache breakpoints so tests can assert the client sends them.
    $cacheBreakpoints = 0
    if ($null -ne $body.system -and -not ($body.system -is [string])) {
        foreach ($block in @($body.system)) {
            if ($null -ne $block -and $null -ne $block.cache_control) { $cacheBreakpoints++ }
        }
    }
    foreach ($tool in @($body.tools)) {
        if ($null -ne $tool -and $null -ne $tool.cache_control) { $cacheBreakpoints++ }
    }
    foreach ($message in @($body.messages)) {
        foreach ($block in @($message.content)) {
            if ($null -ne $block -and $null -ne $block.cache_control) { $cacheBreakpoints++ }
        }
    }

    $writer = Start-SseResponse -Context $Context

    try {
        Send-Sse -Writer $writer -EventName 'message_start' -Data @{
            type    = 'message_start'
            message = @{
                id = 'msg_mock'; type = 'message'; role = 'assistant'
                usage = @{
                    input_tokens                = 10
                    output_tokens               = 0
                    cache_read_input_tokens     = 7
                    cache_creation_input_tokens = 3
                }
            }
        }

        if ($hasTools -and -not $hasToolResult) {
            Send-Sse -Writer $writer -EventName 'content_block_start' -Data @{
                type = 'content_block_start'; index = 0
                content_block = @{ type = 'tool_use'; id = 'toolu_mock_1'; name = 'read'; input = @{} }
            }
            Send-Sse -Writer $writer -EventName 'content_block_delta' -Data @{
                type = 'content_block_delta'; index = 0
                delta = @{ type = 'input_json_delta'; partial_json = ('{"path":"note.txt","cache":' + $cacheBreakpoints + '}') }
            }
            Send-Sse -Writer $writer -EventName 'content_block_stop' -Data @{ type = 'content_block_stop'; index = 0 }
            Send-Sse -Writer $writer -EventName 'message_delta' -Data @{
                type = 'message_delta'; delta = @{ stop_reason = 'tool_use' }; usage = @{ output_tokens = 7 }
            }
        }
        else {
            $text = 'Hello from Anthropic mock.'
            if ($hasToolResult) { $text = 'MOCK_ANTHROPIC_TOOL_OK: ' + (Get-NoteText) }
            elseif ($cacheBreakpoints -gt 0 -and $null -ne $body.system) { $text = "MOCK_ANTHROPIC_CACHE_OK: $cacheBreakpoints" }
            Send-Sse -Writer $writer -EventName 'content_block_start' -Data @{
                type = 'content_block_start'; index = 0
                content_block = @{ type = 'text'; text = '' }
            }
            Send-Sse -Writer $writer -EventName 'content_block_delta' -Data @{
                type = 'content_block_delta'; index = 0
                delta = @{ type = 'text_delta'; text = $text }
            }
            Send-Sse -Writer $writer -EventName 'content_block_stop' -Data @{ type = 'content_block_stop'; index = 0 }
            Send-Sse -Writer $writer -EventName 'message_delta' -Data @{
                type = 'message_delta'; delta = @{ stop_reason = 'end_turn' }; usage = @{ output_tokens = 5 }
            }
        }

        Send-Sse -Writer $writer -EventName 'message_stop' -Data @{ type = 'message_stop' }
    }
    finally {
        $writer.Dispose()
        try { $Context.Response.Close() } catch { }
    }
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
try {
    $listener.Start()
}
catch {
    Write-Host "FAILED $($_.Exception.Message)"
    exit 1
}

Write-Host "READY $Port"
[System.IO.File]::WriteAllText($script:LogPath, '', $script:Utf8)

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        try {
            $path = $context.Request.Url.AbsolutePath
            $method = $context.Request.HttpMethod

            if ($path -eq '/health') {
                Send-JsonResponse -Context $context -StatusCode 200 -Object @{ ok = $true }
            }
            elseif ($path -eq '/shutdown') {
                Send-JsonResponse -Context $context -StatusCode 200 -Object @{ ok = $true }
                break
            }
            elseif ($path -eq '/api/2.0/serving-endpoints' -and $method -eq 'GET') {
                Send-JsonResponse -Context $context -StatusCode 200 -Object @{
                    endpoints = @(
                        @{
                            name   = 'db-chat'
                            state  = @{ ready = 'READY' }
                            task   = 'llm/v1/chat'
                            config = @{ served_entities = @(@{ max_context_window_size = 64000 }) }
                        },
                        @{
                            name  = 'db-embed'
                            state = @{ ready = 'READY' }
                            task  = 'llm/v1/embeddings'
                        }
                    )
                }
            }
            elseif ($path -eq '/v1/models' -and $method -eq 'GET') {
                Send-JsonResponse -Context $context -StatusCode 200 -Object @{
                    object = 'list'
                    data   = @(
                        @{ id = 'mock-text'; object = 'model' },
                        @{ id = 'mock-tools'; object = 'model' }
                    )
                }
            }
            elseif ($path -eq '/v1/chat/completions' -and $method -eq 'POST') {
                Handle-OpenAiChat -Context $context
            }
            elseif ($path -eq '/v1/messages' -and $method -eq 'POST') {
                Handle-AnthropicMessages -Context $context
            }
            else {
                Send-JsonResponse -Context $context -StatusCode 404 -Object @{ error = @{ message = "no route: $method $path" } }
            }
        }
        catch {
            try {
                Send-JsonResponse -Context $context -StatusCode 500 -Object @{ error = @{ message = $_.Exception.Message } }
            }
            catch { }
        }
    }
}
finally {
    try { $listener.Stop() } catch { }
    try { $listener.Close() } catch { }
}
