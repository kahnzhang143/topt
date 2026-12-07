#Requires -Version 5.1
# Minimal MCP stdio server used by tests.
#
# Read and write the raw standard handles instead of [Console]::In / [Console]::Out.
# The console host layer behaves differently when an ancestor process has its own
# stdin redirected (as on CI runners), and there the child can stop reading input
# altogether. The raw streams are the stdin/stdout the client actually connected.
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
try { [Console]::OutputEncoding = $utf8 } catch { }

$reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), $utf8)
$writer = New-Object System.IO.StreamWriter([Console]::OpenStandardOutput(), $utf8)
$writer.AutoFlush = $true

while ($null -ne ($line = $reader.ReadLine())) {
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
            if ($text -eq 'hang') {
                # Deliberately never answer: the client's read must time out and tear the
                # transport down instead of leaving a pending read behind.
                $response = $null
            }
            elseif ($text -eq 'error') {
                $response = @{
                    jsonrpc = '2.0'
                    id      = $id
                    result  = @{
                        isError = $true
                        content = @(
                            @{ type = 'text'; text = 'MCP_FAILED' }
                        )
                    }
                }
            }
            else {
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
        $writer.WriteLine(($response | ConvertTo-Json -Depth 20 -Compress))
    }
}
