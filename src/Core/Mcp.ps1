# Minimal MCP stdio client (JSON-RPC 2.0).

$script:McpServers = @{}

# Budgets for a misbehaving or hostile MCP server. A line, one SSE event and the whole SSE
# stream are each bounded, and the reads below split lines from fixed-size chunks instead of
# using ReadLine, so a server that never sends a newline (or floods data lines) cannot make
# the client allocate without limit. All limits are far above any real MCP message.
$script:OcMcpMaxLineChars = 1048576
$script:OcMcpMaxEventChars = 4194304
$script:OcMcpMaxStreamChars = 16777216
$script:OcMcpMaxEventCount = 512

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

    # Chunked rather than ReadLineAsync: ReadLine allocates a line of any length before the
    # caller can look at it, so a server that never sends a newline could grow that string
    # without limit inside one untimed read. A chunk can also hold more than one line, so the
    # part after the terminator is kept on the server and consumed by the next call.
    $maxLine = [int]$script:OcMcpMaxLineChars
    if ($null -eq $Server.StdOutPending) { $Server.StdOutPending = New-Object System.Text.StringBuilder }
    if ($null -eq $Server.StdOutBuffer) { $Server.StdOutBuffer = [char[]]::new(8192) }
    $pending = $Server.StdOutPending
    $buffer = $Server.StdOutBuffer
    $scan = 0

    $deadline = (Get-Date).AddMilliseconds([Math]::Max(1, $TimeoutMs))
    while ($true) {
        if ($pending.Length -gt $scan) {
            $text = $pending.ToString()
            $end = $text.IndexOf("`n", $scan)
            if ($end -ge 0) {
                $line = $text.Substring(0, $end)
                if ($line.EndsWith("`r")) { $line = $line.Substring(0, $line.Length - 1) }
                [void]$pending.Clear()
                if ($end + 1 -lt $text.Length) { [void]$pending.Append($text.Substring($end + 1)) }
                return $line
            }
            $scan = $text.Length
        }

        if ($pending.Length -ge $maxLine) {
            # No terminator within the budget: the transport can never make progress, so tear
            # it down instead of letting the line keep growing.
            $diagnostics = Get-OcMcpDiagnostics -Server $Server
            Stop-OcMcpServer -Name $Server.Name
            throw "MCP server '$($Server.Name)' sent a stdout line longer than $maxLine characters without a newline; the transport was stopped, restart it with /mcp restart. $diagnostics"
        }

        $remaining = [int][Math]::Max(1, ($deadline - (Get-Date)).TotalMilliseconds)
        $task = $Server.Process.StandardOutput.ReadAsync($buffer, 0, $buffer.Length)
        if (-not $task.Wait($remaining)) {
            # The read is still pending and cannot be cancelled safely, so this transport is
            # unusable: tear it down (deregistering its tools) instead of leaving a pending
            # read that the next call would reuse on the same StreamReader.
            $diagnostics = Get-OcMcpDiagnostics -Server $Server
            Stop-OcMcpServer -Name $Server.Name
            throw "MCP server '$($Server.Name)' timed out after $TimeoutMs ms waiting for a response; the transport was stopped, restart it with /mcp restart. $diagnostics"
        }
        $count = $task.GetAwaiter().GetResult()
        if ($count -le 0) {
            throw "MCP server '$($Server.Name)' closed its stdout."
        }
        [void]$pending.Append($buffer, 0, $count)
    }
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
        $maxLine = [int]$script:OcMcpMaxLineChars
        $maxEvent = [int]$script:OcMcpMaxEventChars
        $maxStream = [int]$script:OcMcpMaxStreamChars
        $maxEvents = [int]$script:OcMcpMaxEventCount

        # The event accumulator lives in a hashtable so the scriptblocks below can update it
        # (assigning a plain variable from inside `& { }` would only touch their own scope).
        $state = @{ lines = (New-Object System.Collections.Generic.List[string]); chars = 0 }
        $eventCount = 0
        $totalChars = [long]0

        # Chunked reads with a per-line budget instead of ReadLineAsync: ReadLine allocates a
        # line of any length before the caller can inspect it. This path used to be the one
        # uncovered by the response reader in Http.ps1, so its budgets are enforced here.
        $buffer = [char[]]::new(8192)
        $line = New-Object System.Text.StringBuilder
        $pendingCr = $false
        $deadline = (Get-Date).AddMilliseconds([Math]::Max(1000, [int]$Server.Timeout))

        $addDataLine = {
            param([string]$Value)
            $state.chars += $Value.Length
            if ($state.chars -gt $maxEvent) {
                throw "MCP '$($Server.Name)' sent an SSE event larger than $maxEvent characters."
            }
            [void]$state.lines.Add($Value)
        }

        # An event ends at the blank line, and a stream can also end without one, so both
        # places need the same handling. Returns $null unless the event is the awaited
        # response, so an unrelated notification is skipped rather than treated as the reply.
        $handleEvent = {
            $payload = ($state.lines -join "`n")
            $state.lines.Clear()
            $state.chars = 0
            $message = $null
            try { $message = ConvertFrom-OcJsonc -Text $payload } catch { $message = $null }
            if ($null -eq $message) { return $null }
            if ($null -eq $message.id) { return $null }
            if ([string]$message.id -ne [string]$RequestId) { return $null }
            if ($message.error) {
                $errorMessage = 'MCP error'
                if ($message.error.message) { $errorMessage = [string]$message.error.message }
                throw "MCP '$($Server.Name)' request failed: $errorMessage"
            }
            # Wrapped in a hashtable so a one-element array result is not unwrapped.
            return @{ matched = $true; result = $message.result }
        }

        while ((Get-Date) -lt $deadline) {
            $remaining = [int][Math]::Max(1, ($deadline - (Get-Date)).TotalMilliseconds)
            $readTask = $reader.ReadAsync($buffer, 0, $buffer.Length)
            if (-not $readTask.Wait($remaining)) {
                throw "MCP '$($Server.Name)' timed out waiting for the SSE response."
            }
            $count = $readTask.GetAwaiter().GetResult()
            if ($count -le 0) { break }

            $totalChars += $count
            if ($totalChars -gt $maxStream) {
                throw "MCP '$($Server.Name)' SSE response exceeded the $maxStream character budget."
            }

            for ($index = 0; $index -lt $count; $index++) {
                $character = $buffer[$index]
                $complete = $false
                $text = ''
                if ($character -eq "`r") {
                    # CR ends a line; a following LF belongs to the same terminator.
                    $text = $line.ToString()
                    [void]$line.Clear()
                    $pendingCr = $true
                    $complete = $true
                }
                elseif ($character -eq "`n") {
                    if ($pendingCr) { $pendingCr = $false }
                    else {
                        $text = $line.ToString()
                        [void]$line.Clear()
                        $complete = $true
                    }
                }
                else {
                    $pendingCr = $false
                    if ($line.Length -ge $maxLine) {
                        throw "MCP '$($Server.Name)' sent an SSE line longer than $maxLine characters."
                    }
                    [void]$line.Append($character)
                }
                if (-not $complete) { continue }

                if ($text.Length -eq 0) {
                    if ($state.lines.Count -eq 0) { continue }
                    $eventCount++
                    if ($eventCount -gt $maxEvents) {
                        throw "MCP '$($Server.Name)' SSE response exceeded the $maxEvents event budget."
                    }
                    $outcome = & $handleEvent
                    if ($null -ne $outcome) { return $outcome.result }
                }
                elseif ($text.StartsWith('data:')) {
                    & $addDataLine ($text.Substring(5).TrimStart())
                }
            }
        }

        # A stream can end without a trailing newline, and an event without the blank line
        # after it: both are still complete.
        if ($line.Length -gt 0) {
            $text = $line.ToString()
            [void]$line.Clear()
            if ($text.StartsWith('data:')) { & $addDataLine ($text.Substring(5).TrimStart()) }
        }
        if ($state.lines.Count -gt 0) {
            $outcome = & $handleEvent
            if ($null -ne $outcome) { return $outcome.result }
        }
        if ((Get-Date) -ge $deadline) {
            throw "MCP '$($Server.Name)' timed out waiting for the SSE response."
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
        # cmd.exe parses the /c string itself, so the argv escaping above protects nothing
        # here: without quoting, & | < > in an argument are taken as a command separator or a
        # redirection instead of being passed to the script. Build a cmd-grammar command line
        # instead, which also refuses the characters cmd cannot be made to treat literally.
        try {
            $argumentString = Join-OcCmdCommandLine -Executable $executable -Arguments $arguments
        }
        catch {
            throw "MCP server '$Name' cannot be launched: $($_.Exception.Message)"
        }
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
        # Recorded at launch: cleanup uses it to recognize this server's own descendants even after
        # the wrapper process is gone (see Get-OcMcpDescendantProcesses).
        StartedAt = (Get-Date)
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
            param($Reader, $Sink, $MaxLineChars)
            # Bounded chunk reads. ReadLine builds a line of any length before the caller can
            # truncate it, so the 8 KB buffer below did not constrain the read itself: a server
            # that never sent a newline grew the string to the size of that line first. The
            # pipe still has to be drained (a full redirected pipe blocks the server), so an
            # over-long line is discarded as it arrives instead of accumulated.
            $buffer = [char[]]::new(4096)
            $line = New-Object System.Text.StringBuilder
            $overlong = $false
            while ($true) {
                $count = 0
                try { $count = $Reader.Read($buffer, 0, $buffer.Length) } catch { break }
                if ($count -le 0) { break }
                for ($index = 0; $index -lt $count; $index++) {
                    $character = $buffer[$index]
                    if ($character -eq "`n") {
                        $text = $line.ToString()
                        [void]$line.Clear()
                        if ($text.EndsWith("`r")) { $text = $text.Substring(0, $text.Length - 1) }
                        if ($overlong) { $text += ' ...[line truncated]'; $overlong = $false }
                        $all = [string]$Sink.Text + $text + "`n"
                        if ($all.Length -gt 8192) { $all = $all.Substring($all.Length - 8192) }
                        $Sink.Text = $all
                    }
                    elseif ($line.Length -ge $MaxLineChars) {
                        $overlong = $true
                    }
                    else {
                        [void]$line.Append($character)
                    }
                }
            }
        }).AddArgument($process.StandardError).AddArgument($stdErrState).AddArgument(8192)
        $server.StdErrDrain = $drain
        $server.StdErrHandle = $drain.BeginInvoke()
    }
    catch {
        # Without a drain a chatty server fills the 4 KB stderr pipe and blocks forever, so the
        # first request would time out with no explanation. Say why instead, and do not leave the
        # half-built runspace or the process behind. The process is stopped first for the same
        # reason as in the handshake failure below: disposing a drain that is already blocked reading
        # stderr would wait for that read to return. The drain this block created is disposed even
        # when it never made it onto the server object (R07).
        try { Stop-OcMcpProcessTree -Server $server } catch { }
        Close-OcMcpDrain -Server $server
        try { if ($drain) { if ($server.StdErrHandle) { [void]$drain.EndInvoke($server.StdErrHandle) } } } catch { }
        try { if ($drain) { $drain.Dispose() } } catch { }
        $server.StdErrDrain = $null
        $server.StdErrHandle = $null
        try { $process.Dispose() } catch { }
        throw "MCP server '$Name' started but its stderr could not be drained: $($_.Exception.Message)"
    }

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
        # The server is only registered once initialize and tools/list have succeeded, so
        # Stop-OcMcpServer cannot clean it up from here: a failed handshake has to stop the whole
        # process tree and dispose the stderr drain itself, or every retry leaks both (the configured
        # command is usually a wrapper, so the real server is a child). The order matters: the drain
        # is blocked reading stderr, so it is closed only after the process is gone and its pipe has
        # closed - closing it first waits forever for a read that cannot return while the server is
        # still alive. The tree stop no longer depends on the wrapper still running: a wrapper that
        # exited on its own would otherwise leave the real server behind (R07).
        try { Stop-OcMcpProcessTree -Server $server } catch { }
        Close-OcMcpDrain -Server $server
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

function Get-OcMcpDescendantProcesses {
    # Descendants of a root pid that may already be gone. Windows keeps ParentProcessId pointing at the
    # (now dead) root, so a child can still be found after the wrapper exited - which matters because
    # the configured command is usually a wrapper and the real server is its child: with the root gone,
    # a cleanup that only stopped "the process" left that server holding the stderr pipe (R07). Only
    # processes created at or after the recorded start time are taken, so a recycled pid cannot pull
    # in something unrelated.
    param([int]$RootId, $StartedAt = $null)

    $result = @()
    if ($RootId -le 0) { return $result }
    try {
        $children = @(Get-CimInstance Win32_Process -Filter ('ParentProcessId = ' + $RootId) -ErrorAction SilentlyContinue)
    }
    catch { return $result }

    $start = $null
    try { if ($StartedAt) { $start = [datetime]$StartedAt } } catch { $start = $null }

    foreach ($child in $children) {
        if (-not $child -or -not $child.ProcessId) { continue }
        if ($start) {
            # CIM hands back a DateTime on PS 7 and a DMTF string on 5.1; a value that cannot be read
            # is not filtered on, since dropping the child would be the leak this fixes.
            $created = $null
            try {
                $rawCreated = $child.CreationDate
                if ($rawCreated -is [datetime]) { $created = $rawCreated }
                elseif ($rawCreated) {
                    try { $created = [System.Management.ManagementDateTimeConverter]::ToDateTime([string]$rawCreated) }
                    catch { try { $created = [datetime]$rawCreated } catch { $created = $null } }
                }
            }
            catch { $created = $null }
            if ($created) {
                try { $created = $created.ToLocalTime() } catch { }
                if ($created -lt ($start.AddSeconds(-5))) { continue }
            }
        }
        $name = ''
        try { $name = [System.IO.Path]::GetFileNameWithoutExtension([string]$child.Name) } catch { $name = '' }
        $result += @{ id = [int]$child.ProcessId; name = $name }
    }
    return $result
}

function Stop-OcMcpProcessTree {
    # Stops the server process and its descendants. The root is validated before its children are
    # touched, and when the root has already exited its recorded descendants are stopped instead of
    # returning early - otherwise a wrapper that died first would leak the real server.
    param($Server)

    if ($null -eq $Server -or $null -eq $Server.Process) { return }
    $process = $Server.Process
    $rootId = 0
    $rootName = ''
    try { $rootId = [int]$process.Id } catch { $rootId = 0 }
    try { $rootName = [string]$process.ProcessName } catch { $rootName = '' }
    if ($rootId -le 0) { return }

    $alive = $false
    try { $alive = -not $process.HasExited } catch { $alive = $false }
    if ($alive) {
        Stop-OcProcessTree -ProcessId $rootId -ExpectedName $rootName
        try { $process.WaitForExit(2000) | Out-Null } catch { }
        return
    }

    foreach ($child in @(Get-OcMcpDescendantProcesses -RootId $rootId -StartedAt $Server.StartedAt)) {
        Stop-OcProcessTree -ProcessId ([int]$child.id) -ExpectedName ([string]$child.name)
    }
}

function Close-OcMcpDrain {
    # Disposes the stderr drain and its async handle. Callers stop the process first: this waits on a
    # read that cannot return while the server is still alive.
    param($Server)

    if ($null -eq $Server -or -not $Server.StdErrDrain) { return }
    $drain = $Server.StdErrDrain
    try { if ($Server.StdErrHandle) { [void]$drain.EndInvoke($Server.StdErrHandle) } } catch { }
    try { $drain.Dispose() } catch { }
    $Server.StdErrDrain = $null
    $Server.StdErrHandle = $null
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
    # The configured command is often a wrapper (cmd /c npx), and the real server would survive a
    # plain Kill, so the tree is stopped - including descendants left behind by a wrapper that
    # already exited.
    try { Stop-OcMcpProcessTree -Server $server } catch { }
    try { if ($server.Process) { $server.Process.Dispose() } } catch { }
    Close-OcMcpDrain -Server $server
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
