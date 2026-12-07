# Minimal MCP stdio client (JSON-RPC 2.0).

$script:McpServers = @{}

function Get-OcMcpTimeout {
    param($Config)
    if ($Config -and $Config.timeout) { return [int]$Config.timeout }
    return 30000
}

function Get-OcMcpDiagnostics {
    param($Server)

    $parts = @()
    try {
        if ($Server.Process.HasExited) {
            $parts += "process exited with code $($Server.Process.ExitCode)"
        }
        else {
            $parts += 'process still running'
        }
    }
    catch {
        $parts += 'process state unavailable'
    }

    try {
        $stderrText = ''
        if ($Server.StdErrState) { $stderrText = [string]$Server.StdErrState.Text }
        if ($stderrText) {
            $oneLine = ($stderrText -replace '\s+', ' ').Trim()
            if ($oneLine.Length -gt 400) { $oneLine = $oneLine.Substring(0, 400) + '...' }
            $parts += "stderr: $oneLine"
        }
    }
    catch {
        $parts += 'stderr unreadable'
    }

    if (-not $parts.Count) { return '' }
    return ' (' + ($parts -join '; ') + ')'
}

function Read-OcMcpLine {
    param($Server, [int]$TimeoutMs)

    if ($Server.Process.HasExited) {
        throw "MCP server '$($Server.Name)' exited with code $($Server.Process.ExitCode)."
    }

    $task = $Server.Process.StandardOutput.ReadLineAsync()
    if (-not $task.Wait([Math]::Max(1, $TimeoutMs))) {
        # The read is still pending and cannot be cancelled safely, so this transport is
        # unusable: tear it down (deregistering its tools) instead of leaving a pending
        # read that the next call would reuse on the same StreamReader.
        $diagnostics = Get-OcMcpDiagnostics -Server $Server
        Stop-OcMcpServer -Name $Server.Name
        throw "MCP server '$($Server.Name)' timed out after $TimeoutMs ms waiting for a response; the transport was stopped, restart it with /mcp restart. $diagnostics"
    }
    $line = $task.GetAwaiter().GetResult()
    if ($null -eq $line) {
        throw "MCP server '$($Server.Name)' closed its stdout."
    }
    return $line
}

function Send-OcMcpRaw {
    param($Server, $Object)
    $json = ConvertTo-OcJson -InputObject $Object
    $Server.Process.StandardInput.WriteLine($json)
    $Server.Process.StandardInput.Flush()
}

function Read-OcMcpSseResult {
    param($Response, [int]$RequestId, $Server)

    $stream = $Response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
    try {
        $dataLines = New-Object System.Collections.Generic.List[string]
        $deadline = (Get-Date).AddMilliseconds([Math]::Max(1000, [int]$Server.Timeout))

        while ((Get-Date) -lt $deadline) {
            $readTask = $reader.ReadLineAsync()
            $remaining = [int][Math]::Max(500, ($deadline - (Get-Date)).TotalMilliseconds)
            if (-not $readTask.Wait($remaining)) {
                throw "MCP '$($Server.Name)' timed out waiting for the SSE response."
            }
            $line = $readTask.GetAwaiter().GetResult()
            if ($null -eq $line) { break }

            if ($line.Length -eq 0) {
                if ($dataLines.Count -eq 0) { continue }
                $payload = ($dataLines -join "`n")
                $dataLines.Clear()
                $message = $null
                try { $message = ConvertFrom-OcJsonc -Text $payload } catch { $message = $null }
                if ($null -eq $message) { continue }
                if ($null -eq $message.id) { continue }
                if ([string]$message.id -ne [string]$RequestId) { continue }
                if ($message.error) {
                    $errorMessage = 'MCP error'
                    if ($message.error.message) { $errorMessage = [string]$message.error.message }
                    throw "MCP '$($Server.Name)' request failed: $errorMessage"
                }
                return $message.result
            }
            if ($line.StartsWith('data:')) {
                $dataLines.Add($line.Substring(5).TrimStart())
            }
        }
        throw "MCP '$($Server.Name)' SSE stream ended without a matching response."
    }
    finally {
        $reader.Dispose()
        $stream.Dispose()
    }
}

function Send-OcMcpHttpRequest {
    param(
        $Server,
        [string]$Method,
        $Params = @{},
        [switch]$Notification
    )

    $request = @{
        jsonrpc = '2.0'
        method  = $Method
    }
    $requestId = $null
    if (-not $Notification) {
        $requestId = $Server.NextId
        $Server.NextId = [int]$Server.NextId + 1
        $request.id = $requestId
    }
    if ($null -ne $Params) { $request.params = $Params }

    $headers = @{
        'Accept'       = 'application/json, text/event-stream'
        'Content-Type' = 'application/json'
    }
    foreach ($key in @($Server.Headers).Keys) { $headers[$key] = $Server.Headers[$key] }
    if ($Server.SessionId) { $headers['Mcp-Session-Id'] = $Server.SessionId }

    $timeoutSeconds = [int][Math]::Max(5, [Math]::Ceiling([int]$Server.Timeout / 1000))
    $result = Invoke-OcHttp -Method 'POST' -Url $Server.Url -Headers $headers -Body (ConvertTo-OcJson -InputObject $request) `
        -HeaderTimeout $timeoutSeconds
    $response = $result.Response

    try {
        if ($response.Headers.Contains('Mcp-Session-Id')) {
            $values = @($response.Headers.GetValues('Mcp-Session-Id'))
            if ($values.Count -gt 0) { $Server.SessionId = [string]$values[0] }
        }

        $mediaType = ''
        if ($response.Content.Headers.ContentType -and $response.Content.Headers.ContentType.MediaType) {
            $mediaType = [string]$response.Content.Headers.ContentType.MediaType
        }

        if ($Notification) { return $null }

        if ($mediaType -match 'text/event-stream') {
            return Read-OcMcpSseResult -Response $response -RequestId ([int]$requestId) -Server $Server
        }

        $text = [string](Read-OcHttpText -Response $response -MaxBytes 4194304 -TimeoutSeconds 60 -ThrowOnTimeout -ThrowOnTruncated).Text
        if ([string]::IsNullOrWhiteSpace($text)) {
            throw "MCP '$($Server.Name)' $Method returned an empty response."
        }
        $message = ConvertFrom-OcJsonc -Text $text
        if ($null -eq $message) { throw "MCP '$($Server.Name)' $Method returned invalid JSON." }
        if ($message.error) {
            $errorMessage = 'MCP error'
            if ($message.error.message) { $errorMessage = [string]$message.error.message }
            throw "MCP '$($Server.Name)' $Method failed: $errorMessage"
        }
        # The JSON-RPC response must answer *this* request (the SSE path already matches
        # ids): a mismatched (or missing) id belongs to another call and must be rejected,
        # not executed as this call's result.
        if ([string]$message.jsonrpc -ne '2.0' -or [string]$message.id -ne [string]$requestId) {
            throw "MCP '$($Server.Name)' $Method returned a response for id '$($message.id)' (expected '$requestId')."
        }
        return $message.result
    }
    finally {
        $response.Dispose()
        if ($result.Request) { $result.Request.Dispose() }
        if ($result.Linked) { $result.Linked.Dispose() }
    }
}

function Send-OcMcpRequest {
    param(
        $Server,
        [string]$Method,
        $Params = @{},
        [switch]$Notification
    )

    if ($Server.Transport -eq 'http') {
        return Send-OcMcpHttpRequest -Server $Server -Method $Method -Params $Params -Notification:$Notification
    }

    $id = $Server.NextId
    $Server.NextId = [int]$Server.NextId + 1

    $request = @{
        jsonrpc = '2.0'
        id      = $id
        method  = $Method
    }
    if ($null -ne $Params) { $request.params = $Params }

    Send-OcMcpRaw -Server $Server -Object $request

    $deadline = (Get-Date).AddMilliseconds($Server.Timeout)
    while ((Get-Date) -lt $deadline) {
        $remaining = [int][Math]::Max(250, ($deadline - (Get-Date)).TotalMilliseconds)
        $line = Read-OcMcpLine -Server $Server -TimeoutMs $remaining
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        try {
            $message = ConvertFrom-OcJsonc -Text $line
        }
        catch {
            Write-OcLog -Level 'WARN' -Message "MCP '$($Server.Name)' non-JSON output: $line"
            continue
        }
        if ($null -eq $message) { continue }

        if ($message.id -eq $id) {
            if ($message.error) {
                $errorMessage = 'MCP error'
                if ($message.error.message) { $errorMessage = [string]$message.error.message }
                throw "MCP '$($Server.Name)' $Method failed: $errorMessage"
            }
            return $message.result
        }

        # Server-initiated request: answer politely so it does not hang.
        if ($message.method -and $null -ne $message.id) {
            Send-OcMcpRaw -Server $Server -Object @{
                jsonrpc = '2.0'
                id      = $message.id
                error   = @{ code = -32601; message = 'Method not supported by topt' }
            }
        }
    }

    throw "MCP '$($Server.Name)' timed out waiting for '$Method'."
}

function ConvertTo-OcMcpToolName {
    param([string]$ServerName, [string]$ToolName)
    $safeServer = ($ServerName -replace '[^A-Za-z0-9_]', '_')
    $safeTool = ($ToolName -replace '[^A-Za-z0-9_]', '_')
    return "mcp__${safeServer}__${safeTool}"
}

function Register-OcMcpToolSet {
    param($Server, [string]$Name, $Tools)

    foreach ($tool in @($Tools)) {
        if ($null -eq $tool) { continue }
        if (-not $tool.name) { continue }
        $baseName = ConvertTo-OcMcpToolName -ServerName $Name -ToolName ([string]$tool.name)
        $toolName = $baseName
        if ($script:Tools.ContainsKey($toolName)) {
            # Cleaning replaces punctuation, so a-b and a_b (or two servers whose names clean
            # to the same string) collide. Disambiguate with a stable hash of the real
            # identity, then RE-CHECK: a legal name can equal the generated one (raw
            # "a_b__<hash>"), so keep looking until the name is truly free, and refuse
            # (never overwrite) when none is. This is independent of registration order.
            $suffix = '__' + (Get-OcStringHash -Text ($Name + '/' + [string]$tool.name) -Length 8)
            $toolName = $baseName + $suffix
            $attempt = 1
            while ($script:Tools.ContainsKey($toolName)) {
                if ($attempt -ge 16) { break }
                $toolName = $baseName + $suffix + '_' + $attempt
                $attempt++
            }
            if ($script:Tools.ContainsKey($toolName)) {
                Write-OcWarning "MCP tool '$($tool.name)' on server '$Name' could not get a unique name; skipped."
                continue
            }
        }
        $parameters = $tool.inputSchema
        if ($null -eq $parameters) { $parameters = @{ type = 'object'; properties = @{} } }
        $description = [string]$tool.description
        if (-not $description) { $description = "$($tool.name) (MCP server $Name)" }

        $serverName = $Name
        $mcpToolName = [string]$tool.name
        # Capture the command object instead of calling it by name: a GetNewClosure()
        # scriptblock executes in a detached scope where module/script functions are
        # not resolvable by name (fails on some PowerShell 7 builds).
        $invokeMcpTool = Get-Command -Name Invoke-OcMcpTool -CommandType Function -ErrorAction Stop
        $handler = {
            param($arguments)
            & $invokeMcpTool -ServerName $serverName -ToolName $mcpToolName -Arguments $arguments
        }.GetNewClosure()

        Register-OcTool -Name $toolName -Description ("[MCP:$Name] " + $description) `
            -Parameters $parameters -Handler $handler -Permission $toolName -Source 'mcp'
        $Server.Tools += $toolName
    }
}

function Start-OcMcpHttpServer {
    param([string]$Name, $Config)

    $url = [string]$Config.url
    if (-not $url) { $url = [string]$Config.serverUrl }
    if (-not $url) { throw "MCP server '$Name' is missing url." }
    if ($url -notmatch '^https?://') { throw "MCP server '$Name' url must start with http:// or https://." }

    $headers = @{}
    if ($Config.headers -is [System.Collections.IDictionary]) {
        foreach ($key in $Config.headers.Keys) {
            $headers[[string]$key] = (Expand-OcEnvTemplate -Value ([string]$Config.headers[$key]))
        }
    }

    $server = @{
        Name      = $Name
        Transport = 'http'
        Url       = $url
        Headers   = $headers
        SessionId = $null
        NextId    = 1
        Timeout   = (Get-OcMcpTimeout -Config $Config)
        Tools     = @()
        Process   = $null
    }

    [void](Send-OcMcpRequest -Server $server -Method 'initialize' -Params @{
            protocolVersion = '2025-03-26'
            capabilities    = @{}
            clientInfo      = @{ name = 'topt'; version = $script:OcVersion }
        })
    [void](Send-OcMcpRequest -Server $server -Method 'notifications/initialized' -Params $null -Notification)

    $toolsResult = Send-OcMcpRequest -Server $server -Method 'tools/list' -Params @{}
    $tools = @()
    if ($toolsResult -and $toolsResult.tools) { $tools = @($toolsResult.tools) }
    Register-OcMcpToolSet -Server $server -Name $Name -Tools $tools

    $script:McpServers[$Name] = $server
    Write-OcLog -Level 'INFO' -Message "MCP $Name connected over http ($($server.Tools.Count) tools)"
    return $server
}

function Start-OcMcpServer {
    param(
        [string]$Name,
        $Config
    )

    if ($null -eq $Config) { throw "MCP server '$Name' has no configuration." }
    if ($Config.enabled -eq $false) { return $null }

    $transport = 'stdio'
    if ($Config.type) { $transport = ([string]$Config.type).ToLowerInvariant() }
    if ($Config.url -or $Config.serverUrl) { $transport = 'http' }
    if ($transport -eq 'sse') {
        throw "MCP server '$Name' uses the legacy SSE transport, which topt does not support. Point url at the streamable HTTP endpoint instead (often /mcp)."
    }
    if ($transport -in @('http', 'streamable', 'streamable-http')) {
        return Start-OcMcpHttpServer -Name $Name -Config $Config
    }

    $command = [string]$Config.command
    if (-not $command) { throw "MCP server '$Name' is missing command." }

    $arguments = @()
    if ($Config.args) { $arguments = @($Config.args) }

    $resolved = Get-Command -Name $command -ErrorAction SilentlyContinue
    $executable = $command
    if ($resolved -and $resolved.Source) { $executable = $resolved.Source }

    $argumentString = (@($arguments | ForEach-Object { ConvertTo-OcArgString -Argument ([string]$_) }) -join ' ')

    if ($executable -match '\.(cmd|bat)$') {
        $argumentString = '/c "' + $executable + '" ' + $argumentString
        $executable = 'cmd.exe'
    }

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $executable
    $startInfo.Arguments = $argumentString
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    if ($Config.cwd) {
        $startInfo.WorkingDirectory = Resolve-OcPath -Path ([string]$Config.cwd) -Base (Get-OcProjectRoot)
    }
    else {
        $startInfo.WorkingDirectory = Get-OcProjectRoot
    }

    if ($Config.env -is [System.Collections.IDictionary]) {
        foreach ($key in $Config.env.Keys) {
            $startInfo.EnvironmentVariables[[string]$key] = [string]$Config.env[$key]
        }
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo

    try {
        [void]$process.Start()
    }
    catch {
        throw "Failed to start MCP server '$Name': $($_.Exception.Message)"
    }

    $server = @{
        Name      = $Name
        Transport = 'stdio'
        Process   = $process
        NextId    = 1
        Timeout   = (Get-OcMcpTimeout -Config $Config)
        Tools     = @()
    }

    # Keep draining stderr, but bounded. A redirected but unread pipe fills up (4 KB) and
    # then blocks the server, which hangs the first request; ReadToEndAsync kept the whole
    # stderr in memory, so a chatty server grew without bound. A small runspace drains it
    # into a capped buffer (the last ~8 KB is what diagnostics needs).
    try {
        $stdErrState = [hashtable]::Synchronized(@{ Text = '' })
        $server.StdErrState = $stdErrState
        $drain = [powershell]::Create()
        [void]$drain.AddScript({
            param($Reader, $Sink)
            while ($true) {
                $line = $null
                try { $line = $Reader.ReadLine() } catch { break }
                if ($null -eq $line) { break }
                $text = [string]$Sink.Text + $line + "`n"
                if ($text.Length -gt 8192) { $text = $text.Substring($text.Length - 8192) }
                $Sink.Text = $text
            }
        }).AddArgument($process.StandardError).AddArgument($stdErrState)
        $server.StdErrDrain = $drain
        try { [void]$drain.BeginInvoke() } catch { }
    }
    catch { }

    try {
        $initialize = Send-OcMcpRequest -Server $server -Method 'initialize' -Params @{
            protocolVersion = '2024-11-05'
            capabilities    = @{}
            clientInfo      = @{ name = 'topt'; version = $script:OcVersion }
        }
        Send-OcMcpRaw -Server $server -Object @{
            jsonrpc = '2.0'
            method  = 'notifications/initialized'
        }

        $toolsResult = Send-OcMcpRequest -Server $server -Method 'tools/list' -Params @{}
        $tools = @()
        if ($toolsResult -and $toolsResult.tools) { $tools = @($toolsResult.tools) }
        Register-OcMcpToolSet -Server $server -Name $Name -Tools $tools

        $script:McpServers[$Name] = $server
        Write-OcLog -Level 'INFO' -Message "MCP $Name connected ($($server.Tools.Count) tools)"
        return $server
    }
    catch {
        try { $process.Kill() } catch { }
        try { $process.Dispose() } catch { }
        throw
    }
}

function Invoke-OcMcpTool {
    param(
        [string]$ServerName,
        [string]$ToolName,
        $Arguments
    )

    $server = $script:McpServers[$ServerName]
    if ($null -eq $server) { throw "MCP server '$ServerName' is not running." }

    $result = Send-OcMcpRequest -Server $server -Method 'tools/call' -Params @{
        name      = $ToolName
        arguments = $Arguments
    }

    if ($null -eq $result) {
        [void](Set-OcLastToolStatus -Ok $true)
        return '(no result)'
    }
    if ($result.isError) {
        # MCP reports the failure in-band; the executor has to say so, or the agent loop's
        # outer success marking turns a failing tool green.
        [void](Set-OcLastToolStatus -Ok $false -ErrorCode 'TOOL_ERROR')
        $prefix = 'MCP tool error: '
    }
    else {
        [void](Set-OcLastToolStatus -Ok $true)
        $prefix = ''
    }

    $parts = @()
    foreach ($block in @($result.content)) {
        if ($null -eq $block) { continue }
        if ($block.type -eq 'text' -and $null -ne $block.text) {
            $parts += [string]$block.text
        }
        elseif ($block.type -eq 'image') {
            $parts += '[image content omitted]'
        }
        elseif ($block.type -eq 'resource') {
            if ($block.resource -and $block.resource.text) { $parts += [string]$block.resource.text }
            else { $parts += '[resource content omitted]' }
        }
        else {
            $parts += ($block | ConvertTo-Json -Depth 20 -Compress)
        }
    }

    if ($parts.Count -eq 0 -and $result.structuredContent) {
        $parts += (ConvertTo-OcJson -InputObject $result.structuredContent -Pretty)
    }
    if ($parts.Count -eq 0) { $parts += '(no content)' }

    return ($prefix + ($parts -join "`n"))
}

function Stop-OcMcpServer {
    param([string]$Name)

    if (-not $script:McpServers.ContainsKey($Name)) { return }
    $server = $script:McpServers[$Name]
    # Deregister the tools this server owns. Leaving them registered makes a stopped server
    # (or a restarted one whose tools/list shrank) advertise stale schema whose handler
    # points at a transport that is gone.
    foreach ($toolName in @($server.Tools)) {
        if (-not $toolName) { continue }
        $existing = $script:Tools[[string]$toolName]
        if ($existing -and $existing.source -eq 'mcp') { $script:Tools.Remove([string]$toolName) }
    }
    $server.Tools = @()
    if ($server.Process) {
        try {
            if (-not $server.Process.HasExited) {
                # Kill the tree: the configured command is often a wrapper (cmd /c npx)
                # and the real server would survive a plain Kill.
                Stop-OcProcessTree -ProcessId ([int]$server.Process.Id) -ExpectedName ([string]$server.Process.ProcessName)
                $server.Process.WaitForExit(2000) | Out-Null
            }
        }
        catch { }
        try { $server.Process.Dispose() } catch { }
    }
    if ($server.StdErrDrain) { try { $server.StdErrDrain.Dispose() } catch { } }
    $script:McpServers.Remove($Name)
}

function Stop-OcMcpServers {
    foreach ($name in @($script:McpServers.Keys)) {
        Stop-OcMcpServer -Name $name
    }
}

function Get-OcMcpProcessIds {
    # Live MCP child processes started in this runspace. The web turn runspace hands
    # these to the server runspace, which reaps anything left by an aborted turn.
    $result = @()
    foreach ($name in @($script:McpServers.Keys)) {
        $server = $script:McpServers[$name]
        if (-not $server.Process) { continue }
        try {
            if (-not $server.Process.HasExited) {
                $result += @{ name = [string]$server.Process.ProcessName; id = [int]$server.Process.Id }
            }
        }
        catch { }
    }
    return $result
}

function Initialize-OcMcpServers {
    param([switch]$Quiet)

    $config = Get-OcConfig
    if (-not $config.mcp) { return }
    foreach ($name in @($config.mcp.Keys)) {
        $serverConfig = $config.mcp[$name]
        if ($serverConfig.enabled -eq $false) { continue }
        try {
            if (-not $Quiet) { Write-OcInfo "Connecting MCP server: $name" }
            [void](Start-OcMcpServer -Name $name -Config $serverConfig)
            if (-not $Quiet) { Write-OcSuccess "MCP ${name}: $($script:McpServers[$name].Tools.Count) tool(s)" }
        }
        catch {
            Write-OcWarning "MCP $name failed: $($_.Exception.Message)"
            Write-OcLog -Level 'ERROR' -Message "MCP $name failed: $($_.Exception.Message)"
        }
    }
}

function Get-OcMcpStatus {
    $result = @()
    foreach ($name in @($script:McpServers.Keys | Sort-Object)) {
        $server = $script:McpServers[$name]
        $running = $true
        if ($server.Process) { $running = -not $server.Process.HasExited }
        $transport = 'stdio'
        if ($server.Transport) { $transport = [string]$server.Transport }
        $result += @{
            name      = $name
            tools     = @($server.Tools).Count
            running   = $running
            transport = $transport
            toolList  = $server.Tools
        }
    }
    return $result
}

function Restart-OcMcpServer {
    param([string]$Name)

    $config = Get-OcConfig
    if (-not $config.mcp -or -not $config.mcp.ContainsKey($Name)) {
        throw "Unknown MCP server '$Name'."
    }
    Stop-OcMcpServer -Name $Name
    return Start-OcMcpServer -Name $Name -Config $config.mcp[$Name]
}
