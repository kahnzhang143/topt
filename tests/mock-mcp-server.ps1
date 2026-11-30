#Requires -Version 5.1
# Minimal MCP stdio server used by tests.
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
try { [Console]::OutputEncoding = $utf8 } catch { }

while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try {
        $message = $line | ConvertFrom-Json
    }
    catch {
        continue
    }
    if (-not $message.method) { continue }

    $id = $message.id
    $response = $null
    switch ($message.method) {
        'initialize' {
            $response = @{
                jsonrpc = '2.0'
                id      = $id
                result  = @{
                    protocolVersion = '2024-11-05'
                    capabilities    = @{ tools = @{} }
                    serverInfo      = @{ name = 'mock-mcp'; version = '1.0' }
                }
            }
        }
        'tools/list' {
            $response = @{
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
        }
        'tools/call' {
            $text = ''
            if ($message.params -and $message.params.arguments -and $message.params.arguments.text) {
                $text = [string]$message.params.arguments.text
            }
            $response = @{
                jsonrpc = '2.0'
                id      = $id
                result  = @{
                    content = @(
                        @{ type = 'text'; text = "MCP_ECHO: $text" }
                    )
                }
            }
        }
        default {
            if ($null -ne $id) {
                $response = @{
                    jsonrpc = '2.0'
                    id      = $id
                    error   = @{ code = -32601; message = 'method not found' }
                }
            }
        }
    }

    if ($null -ne $response) {
        [Console]::Out.WriteLine(($response | ConvertTo-Json -Depth 20 -Compress))
        [Console]::Out.Flush()
    }
}
