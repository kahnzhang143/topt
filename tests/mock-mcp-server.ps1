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

# Configuration comes from the environment rather than a param() block: a param block makes
# PowerShell bind the forwarded arguments positionally, so they would stop reaching $args
# (which a test reads back to check how the client quoted a .cmd command line).
$FailInit = [bool]($env:OC_MOCK_FAIL_INIT)
$ChildPidFile = [string]$env:OC_MOCK_CHILD_PID_FILE

if ($ChildPidFile) {
    # A descendant process, so the client has to stop the whole tree: killing only this
    # wrapper would leave the child running. Its output is redirected and never read, but
    # cmd's own redirection means it writes nothing to block on.
    $childInfo = New-Object System.Diagnostics.ProcessStartInfo
    $childInfo.FileName = 'cmd.exe'
    $childInfo.Arguments = '/c ping -n 300 127.0.0.1 >nul 2>nul'
    $childInfo.UseShellExecute = $false
    $childInfo.CreateNoWindow = $true
    $childInfo.RedirectStandardOutput = $true
    $childInfo.RedirectStandardError = $true
    $childProcess = New-Object System.Diagnostics.Process
    $childProcess.StartInfo = $childInfo
    [void]$childProcess.Start()
    Set-Content -LiteralPath $ChildPidFile -Value ([string]$childProcess.Id) -Encoding ASCII
}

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
            if ($FailInit) {
                # A protocol-level failure: the client has to fail the handshake and reclaim
                # everything it started.
                $response = @{
                    jsonrpc = '2.0'
                    id      = $id
                    error   = @{ code = -32602; message = 'mock initialize failure' }
                }
            }
            else {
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
            if ($text -eq 'flood') {
                # A stdout line with no terminator, far past the client's per-line budget: the
                # client has to stop the transport instead of growing the string without limit.
                $chunk = 'X' * 4096
                for ($i = 0; $i -lt 512; $i++) { $writer.Write($chunk) }
                $writer.Flush()
                $response = $null
            }
            elseif ($text -eq 'stderrflood') {
                # The same on stderr. The bounded drain has to keep consuming the pipe (a full
                # redirected pipe blocks the server) without accumulating the huge line, and a
                # normal line written afterwards still has to arrive.
                $errWriter = New-Object System.IO.StreamWriter([Console]::OpenStandardError(), $utf8)
                $chunk = 'Y' * 4096
                for ($i = 0; $i -lt 64; $i++) { $errWriter.Write($chunk) }
                # The newline ends the over-long line, so what follows is a line of its own and
                # has to survive; the marker above it is part of the discarded line.
                $errWriter.Write("`nstderr-after-flood`n")
                $errWriter.Flush()
                $errWriter.Dispose()
                $response = @{
                    jsonrpc = '2.0'
                    id      = $id
                    result  = @{ content = @(@{ type = 'text'; text = 'STDERR_FLOOD_DONE' }) }
                }
            }
            elseif ($text -eq 'hang') {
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
                # The launch arguments are reported back so a test can prove the client's cmd
                # quoting delivered them literally to the wrapped command.
                $suffix = ''
                if ($args.Count -gt 0) { $suffix = ' ARGS=' + ($args -join '|') }
                $response = @{
                    jsonrpc = '2.0'
                    id      = $id
                    result  = @{
                        content = @(
                            @{ type = 'text'; text = "MCP_ECHO: $text$suffix" }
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
