#Requires -Version 5.1
# Streamable HTTP MCP server used by tests.
param(
    [int]$Port = 19400
)

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$script:SessionId = 'mock-session-1'

function Send-JsonResponse {
    param($Response, $Object)

    $text = $Object | ConvertTo-Json -Depth 20 -Compress
    $bytes = $utf8.GetBytes($text)
    $Response.StatusCode = 200
    $Response.ContentType = 'application/json'
    try { $Response.Headers.Add('Mcp-Session-Id', $script:SessionId) } catch { }
    $Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Response.Close()
}

function Send-SseResponse {
    param($Response, $Object)

    $text = $Object | ConvertTo-Json -Depth 20 -Compress
    $Response.StatusCode = 200
    $Response.ContentType = 'text/event-stream'
    try { $Response.Headers.Add('Mcp-Session-Id', $script:SessionId) } catch { }
    $writer = New-Object System.IO.StreamWriter($Response.OutputStream, $utf8)
    $writer.WriteLine('event: message')
    $writer.WriteLine('data: ' + $text)
    $writer.WriteLine('')
    $writer.Flush()
    $writer.Dispose()
    $Response.Close()
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Start()

while ($listener.IsListening) {
    $context = $null
    try { $context = $listener.GetContext() } catch { break }

    $request = $context.Request
    $response = $context.Response
    $path = $request.Url.AbsolutePath

    try {
        if ($path -eq '/health') {
            $bytes = $utf8.GetBytes('ok')
            $response.StatusCode = 200
            $response.ContentType = 'text/plain'
            $response.OutputStream.Write($bytes, 0, $bytes.Length)
            $response.Close()
            continue
        }
        if ($path -eq '/shutdown') {
            $response.StatusCode = 200
            $response.Close()
            break
        }
        if ($path -ne '/mcp' -or $request.HttpMethod -ne 'POST') {
            $response.StatusCode = 404
            $response.Close()
            continue
        }

        $body = ''
        $reader = New-Object System.IO.StreamReader($request.InputStream, $utf8)
        try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $message = $body | ConvertFrom-Json
        $id = $message.id
        $method = [string]$message.method

        if ($method -eq 'notifications/initialized') {
            $response.StatusCode = 202
            $response.Close()
            continue
        }

        if ($method -eq 'initialize') {
            Send-JsonResponse -Response $response -Object @{
                jsonrpc = '2.0'
                id      = $id
                result  = @{
                    protocolVersion = '2025-03-26'
                    capabilities    = @{ tools = @{} }
                    serverInfo      = @{ name = 'mock-mcp-http'; version = '1.0' }
                }
            }
            continue
        }

        if ($method -eq 'tools/list') {
            # Reply with SSE so the client has to parse the event stream.
            Send-SseResponse -Response $response -Object @{
                jsonrpc = '2.0'
                id      = $id
                result  = @{
                    tools = @(
                        @{
                            name        = 'echo'
                            description = 'Echo text back'
                            inputSchema = @{
                                type       = 'object'
                                properties = @{ text = @{ type = 'string' } }
                                required   = @('text')
                            }
                        }
                    )
                }
            }
            continue
        }

        if ($method -eq 'tools/call') {
            $text = ''
            if ($message.params -and $message.params.arguments -and $message.params.arguments.text) {
                $text = [string]$message.params.arguments.text
            }
            if ($text -eq 'flood') {
                # One SSE line with no terminator, far past the client's per-line budget.
                $response.StatusCode = 200
                $response.ContentType = 'text/event-stream'
                try { $response.Headers.Add('Mcp-Session-Id', $script:SessionId) } catch { }
                $floodWriter = New-Object System.IO.StreamWriter($response.OutputStream, $utf8)
                $floodWriter.Write('data: ')
                $chunk = 'X' * 4096
                for ($i = 0; $i -lt 512; $i++) { $floodWriter.Write($chunk) }
                $floodWriter.Flush()
                $floodWriter.Dispose()
                $response.Close()
                continue
            }
            if ($text -eq 'wrongid') {
                # Answer for a different request id: the client has to reject it instead of
                # accepting it as this call's result.
                Send-JsonResponse -Response $response -Object @{
                    jsonrpc = '2.0'
                    id      = ([int]$id + 1000)
                    result  = @{ content = @(@{ type = 'text'; text = 'WRONG-ID-RESULT' }) }
                }
                continue
            }
            $sessionHeader = ''
            try { $sessionHeader = [string]$request.Headers['Mcp-Session-Id'] } catch { }
            if (-not $sessionHeader) { $sessionHeader = 'none' }
            Send-JsonResponse -Response $response -Object @{
                jsonrpc = '2.0'
                id      = $id
                result  = @{
                    content = @(
                        @{ type = 'text'; text = "MCP_HTTP_ECHO: $text session=$sessionHeader" }
                    )
                }
            }
            continue
        }

        Send-JsonResponse -Response $response -Object @{
            jsonrpc = '2.0'
            id      = $id
            error   = @{ code = -32601; message = 'method not found' }
        }
    }
    catch {
        try {
            $response.StatusCode = 500
            $response.Close()
        }
        catch { }
    }
}
