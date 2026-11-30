# Minimal MCP stdio client (JSON-RPC 2.0).

$script:McpServers = @{}

function Get-OcMcpTimeout {
    param($Config)
    if ($Config -and $Config.timeout) { return [int]$Config.timeout }
    return 30000
}

function Read-OcMcpLine {
    param($Server, [int]$TimeoutMs)

    if ($Server.Process.HasExited) {
        throw "MCP server '$($Server.Name)' exited with code $($Server.Process.ExitCode)."
    }

    $task = $Server.Process.StandardOutput.ReadLineAsync()
    if (-not $task.Wait([Math]::Max(1, $TimeoutMs))) {
        throw "MCP server '$($Server.Name)' timed out after $TimeoutMs ms."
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

function Send-OcMcpRequest {
    param(
        $Server,
        [string]$Method,
        $Params = @{}
    )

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
                error   = @{ code = -32601; message = 'Method not supported by OpenCode-PS' }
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

function Start-OcMcpServer {
    param(
        [string]$Name,
        $Config
    )

    if ($null -eq $Config) { throw "MCP server '$Name' has no configuration." }
    if ($Config.enabled -eq $false) { return $null }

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
        Name    = $Name
        Process = $process
        NextId  = 1
        Timeout = (Get-OcMcpTimeout -Config $Config)
        Tools   = @()
    }

    try {
        $initialize = Send-OcMcpRequest -Server $server -Method 'initialize' -Params @{
            protocolVersion = '2024-11-05'
            capabilities    = @{}
            clientInfo      = @{ name = 'opencode-ps'; version = $script:OcVersion }
        }
        Send-OcMcpRaw -Server $server -Object @{
            jsonrpc = '2.0'
            method  = 'notifications/initialized'
        }

        $toolsResult = Send-OcMcpRequest -Server $server -Method 'tools/list' -Params @{}
        $tools = @()
        if ($toolsResult -and $toolsResult.tools) { $tools = @($toolsResult.tools) }

        foreach ($tool in $tools) {
            if (-not $tool.name) { continue }
            $toolName = ConvertTo-OcMcpToolName -ServerName $Name -ToolName ([string]$tool.name)
            $parameters = $tool.inputSchema
            if ($null -eq $parameters) { $parameters = @{ type = 'object'; properties = @{} } }
            $description = [string]$tool.description
            if (-not $description) { $description = "$($tool.name) (MCP server $Name)" }

            $serverName = $Name
            $mcpToolName = [string]$tool.name
            $handler = {
                param($arguments)
                Invoke-OcMcpTool -ServerName $serverName -ToolName $mcpToolName -Arguments $arguments
            }.GetNewClosure()

            Register-OcTool -Name $toolName -Description ("[MCP:$Name] " + $description) `
                -Parameters $parameters -Handler $handler -Permission $toolName -Source 'mcp'
            $server.Tools += $toolName
        }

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

    if ($null -eq $result) { return '(no result)' }
    if ($result.isError) {
        $prefix = 'MCP tool error: '
    }
    else {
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
    try {
        if (-not $server.Process.HasExited) {
            $server.Process.Kill()
            $server.Process.WaitForExit(2000) | Out-Null
        }
    }
    catch { }
    try { $server.Process.Dispose() } catch { }
    $script:McpServers.Remove($Name)
}

function Stop-OcMcpServers {
    foreach ($name in @($script:McpServers.Keys)) {
        Stop-OcMcpServer -Name $name
    }
}

function Initialize-OcMcpServers {
    $config = Get-OcConfig
    if (-not $config.mcp) { return }
    foreach ($name in @($config.mcp.Keys)) {
        $serverConfig = $config.mcp[$name]
        if ($serverConfig.enabled -eq $false) { continue }
        try {
            Write-OcInfo "Connecting MCP server: $name"
            [void](Start-OcMcpServer -Name $name -Config $serverConfig)
            Write-OcSuccess "MCP ${name}: $($script:McpServers[$name].Tools.Count) tool(s)"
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
        $result += @{
            name     = $name
            tools    = @($server.Tools).Count
            running  = -not $server.Process.HasExited
            toolList = $server.Tools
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
