# Local web UI: HttpListener server that reuses the topt kernel.

function Get-OcWebRoot {
    $root = $script:ModuleRoot
    if (-not $root) { $root = Split-Path -Parent $PSScriptRoot }
    return (Join-Path $root 'Web')
}

function Send-OcWebResponse {
    param($Context, [int]$StatusCode, [string]$ContentType, [string]$Body)

    $response = $Context.Response
    $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Body)
    $response.StatusCode = $StatusCode
    $response.ContentType = $ContentType
    $response.ContentLength64 = $bytes.Length
    try {
        $response.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    finally {
        $response.Close()
    }
}

function Send-OcWebJson {
    param($Context, $Object, [int]$StatusCode = 200)

    $json = ConvertTo-OcJson -InputObject $Object
    Send-OcWebResponse -Context $Context -StatusCode $StatusCode -ContentType 'application/json; charset=utf-8' -Body $json
}

function Read-OcWebJsonBody {
    param($Context)

    $reader = New-Object System.IO.StreamReader($Context.Request.InputStream, [System.Text.Encoding]::UTF8)
    try {
        $body = $reader.ReadToEnd()
    }
    finally {
        $reader.Dispose()
    }

    if ([string]::IsNullOrWhiteSpace($body)) { return @{} }
    try {
        $parsed = ConvertFrom-OcJsonc -Text $body
        if ($null -eq $parsed) { return @{} }
        return $parsed
    }
    catch {
        return @{}
    }
}

function Send-OcWebStatic {
    param($Context, [string]$RelativePath)

    $root = Get-OcWebRoot
    $name = $RelativePath.TrimStart('/')
    if (-not $name) { $name = 'index.html' }

    # No directory traversal, no nested paths.
    if ($name -match '\.\.' -or $name -match '[/\\]') {
        Send-OcWebResponse -Context $Context -StatusCode 403 -ContentType 'text/plain; charset=utf-8' -Body 'forbidden'
        return
    }

    $path = Join-Path $root $name
    if (-not (Test-Path -LiteralPath $path)) {
        Send-OcWebResponse -Context $Context -StatusCode 404 -ContentType 'text/plain; charset=utf-8' -Body 'not found'
        return
    }

    $extension = [System.IO.Path]::GetExtension($name).ToLowerInvariant()
    $contentType = switch ($extension) {
        '.html' { 'text/html; charset=utf-8' }
        '.js' { 'application/javascript; charset=utf-8' }
        '.css' { 'text/css; charset=utf-8' }
        '.svg' { 'image/svg+xml' }
        '.png' { 'image/png' }
        '.ico' { 'image/x-icon' }
        default { 'application/octet-stream' }
    }

    $bytes = [System.IO.File]::ReadAllBytes($path)
    $response = $Context.Response
    $response.StatusCode = 200
    $response.ContentType = $contentType
    # Always revalidate so a rebuilt UI is picked up without a hard refresh.
    try { $response.Headers.Add('Cache-Control', 'no-cache, no-store, must-revalidate') } catch { }
    $response.ContentLength64 = $bytes.Length
    try {
        $response.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    finally {
        $response.Close()
    }
}

function Start-OcWebTurn {
    param($State, [string]$Text)

    $moduleRoot = $script:ModuleRoot
    if (-not $moduleRoot) { $moduleRoot = Split-Path -Parent $PSScriptRoot }
    $projectRoot = [string]$State.Project
    $sessionId = [string]$State.SessionId
    $readOnly = [bool]$State.ReadOnly
    $queue = $State.Events
    $agentName = [string]$State.AgentName
    if (-not $agentName) { $agentName = 'build' }

    $State.Busy = $true

    $powerShell = [powershell]::Create()
    [void]$powerShell.AddScript({
            param($ModuleRoot, $ProjectRoot, $SessionId, $Text, $Queue, $ReadOnly, $State, $AgentName)

            Import-Module (Join-Path $ModuleRoot 'OpenCodePS.psm1') -Force -WarningAction SilentlyContinue
            [void](Initialize-OcConfig -Options @{ Project = $ProjectRoot; Config = $null; Model = $null; Agent = $null })
            Set-OcPermissionOptions -Options @{ Yes = $true; ReadOnly = $ReadOnly; NonInteractive = $true }
            [void](Initialize-OcSession -Options @{ Project = $ProjectRoot; Session = $SessionId; Agent = $AgentName })
            $script:CurrentAgent = $AgentName
            Set-OcEventSink -Sink ({ param($event) $Queue.Enqueue($event) }.GetNewClosure())

            try {
                [void](Invoke-OcAgentTurn -Text $Text -Quiet $true -Json $true)
            }
            catch {
                $Queue.Enqueue(@{ type = 'error'; message = [string]$_.Exception.Message; at = (Get-OcNowIso) })
            }
            finally {
                $Queue.Enqueue(@{ type = 'done'; at = (Get-OcNowIso) })
                $State.Busy = $false
            }
        }).AddArgument($moduleRoot).AddArgument($projectRoot).AddArgument($sessionId).AddArgument($Text).AddArgument($queue).AddArgument($readOnly).AddArgument($State).AddArgument($agentName)

    $State.TurnPowerShell = $powerShell
    $State.TurnHandle = $powerShell.BeginInvoke()
}

function Start-OcWebSse {
    param($Context, $State)

    $response = $Context.Response
    $response.StatusCode = 200
    $response.ContentType = 'text/event-stream'
    try { $response.Headers.Add('Cache-Control', 'no-cache') } catch { }
    $response.SendChunked = $true

    $writer = New-Object System.IO.StreamWriter($response.OutputStream, (New-Object System.Text.UTF8Encoding($false)))
    $writer.AutoFlush = $true

    try {
        $writer.WriteLine('retry: 1000')
        $writer.WriteLine('')
        $pingAt = (Get-Date).AddSeconds(15)
        $deadline = (Get-Date).AddHours(4)

        while ((Get-Date) -lt $deadline) {
            $event = $null
            if ($State.Events.TryDequeue([ref]$event)) {
                $json = ConvertTo-OcJson -InputObject $event
                $writer.WriteLine('data: ' + $json)
                $writer.WriteLine('')
                if ($event.type -eq 'done') { $State.Busy = $false }
                continue
            }

            Start-Sleep -Milliseconds 50

            if ((Get-Date) -gt $pingAt) {
                $writer.WriteLine(': ping')
                $writer.WriteLine('')
                $pingAt = (Get-Date).AddSeconds(15)
            }
        }
    }
    catch {
        # Client disconnected.
    }
    finally {
        try { $writer.Dispose() } catch { }
        try { $response.Close() } catch { }
    }
}

function Invoke-OcWebRequest {
    param($Context, $State)

    $path = $Context.Request.Url.AbsolutePath
    $method = $Context.Request.HttpMethod

    if ($method -eq 'GET' -and $path -eq '/api/stream') {
        Start-OcWebSse -Context $Context -State $State
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/state') {
        $modelDisplay = $null
        try { $modelDisplay = (Get-OcCurrentModel -AgentName $script:CurrentAgent).display } catch { }

        $sessionList = @()
        foreach ($item in @(Get-OcSessionList -ProjectRoot (Get-OcProjectRoot) | Select-Object -First 30)) {
            $sessionList += @{ id = $item.id; title = $item.title; updatedAt = $item.updatedAt }
        }

        $session = $script:Session
        Send-OcWebJson -Context $Context -Object @{
            project  = (Get-OcProjectRoot)
            model    = $modelDisplay
            agent    = $State.AgentName
            readOnly = [bool]$State.ReadOnly
            busy     = [bool]$State.Busy
            tools    = @(Get-OcToolNames).Count
            session  = $(if ($session) { @{ id = $session.id; title = $session.title; messages = @($session.messages).Count; model = $session.model } } else { $null })
            sessions = $sessionList
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/chat') {
        if ($State.Busy) {
            Send-OcWebJson -Context $Context -Object @{ error = 'busy' } -StatusCode 409
            return
        }

        $body = Read-OcWebJsonBody -Context $Context
        $text = [string]$body.text
        if ([string]::IsNullOrWhiteSpace($text)) {
            Send-OcWebJson -Context $Context -Object @{ error = 'text is required' } -StatusCode 400
            return
        }

        Start-OcWebTurn -State $State -Text $text
        Send-OcWebJson -Context $Context -Object @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/cancel') {
        if ($State.TurnPowerShell) {
            try { $State.TurnPowerShell.Stop() } catch { }
        }
        $State.Events.Enqueue(@{ type = 'cancelled'; at = (Get-OcNowIso) })
        $State.Events.Enqueue(@{ type = 'done'; at = (Get-OcNowIso) })
        $State.Busy = $false
        Send-OcWebJson -Context $Context -Object @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/session/new') {
        $session = New-OcSession -ProjectRoot (Get-OcProjectRoot) -Model $script:Config.model -Agent $script:CurrentAgent
        $sessionPath = Get-OcSessionPath -ProjectRoot (Get-OcProjectRoot) -Id $session.id
        Set-OcSession -Session $session -Path $sessionPath
        Save-OcSession
        $State.SessionId = $session.id
        Send-OcWebJson -Context $Context -Object @{ ok = $true; id = $session.id }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/session/open') {
        $body = Read-OcWebJsonBody -Context $Context
        $id = [string]$body.id
        if (-not $id) {
            Send-OcWebJson -Context $Context -Object @{ error = 'id is required' } -StatusCode 400
            return
        }
        $file = Find-OcSessionFile -ProjectRoot (Get-OcProjectRoot) -IdPrefix $id
        $session = Open-OcSessionFile -Path $file
        $State.SessionId = $session.id

        $history = @()
        foreach ($message in @($session.messages)) {
            if ($null -eq $message) { continue }
            $role = [string]$message.role
            if ($role -notin @('user', 'assistant')) { continue }
            $content = [string]$message.content
            if ([string]::IsNullOrWhiteSpace($content)) { continue }
            $history += @{ role = $role; content = $content }
        }

        Send-OcWebJson -Context $Context -Object @{ ok = $true; id = $session.id; messages = $history }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/settings') {
        $config = Get-OcConfig

        $models = @()
        try {
            foreach ($item in @(Get-OcAvailableModels)) {
                $models += @{ display = $item.display; name = $item.name; context = $item.context }
            }
        }
        catch { }

        $agents = @()
        if ($config.agents) { $agents = @($config.agents.Keys | Sort-Object) }

        $currentModel = $null
        try { $currentModel = (Get-OcCurrentModel -AgentName $State.AgentName).display } catch { }

        Send-OcWebJson -Context $Context -Object @{
            model    = $currentModel
            language = (Get-OcLanguage)
            theme    = $config.ui.theme
            agent    = $State.AgentName
            agents   = $agents
            models   = $models
            readOnly = [bool]$State.ReadOnly
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/model') {
        $body = Read-OcWebJsonBody -Context $Context
        $reference = [string]$body.model
        if (-not $reference) {
            Send-OcWebJson -Context $Context -Object @{ error = 'model is required' } -StatusCode 400
            return
        }
        try {
            $model = Resolve-OcModel -Reference $reference
            $script:Config.model = $model.display
            [void](Save-OcUserConfig -Patch @{ model = $model.display })
            if ($script:Session) {
                $script:Session.model = $model.display
                Save-OcSession
            }
            Send-OcWebJson -Context $Context -Object @{ ok = $true; model = $model.display }
        }
        catch {
            Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/agent') {
        $body = Read-OcWebJsonBody -Context $Context
        $agent = [string]$body.agent
        $config = Get-OcConfig
        if (-not $agent -or -not $config.agents.ContainsKey($agent)) {
            Send-OcWebJson -Context $Context -Object @{ error = 'unknown agent' } -StatusCode 400
            return
        }
        $State.AgentName = $agent
        Send-OcWebJson -Context $Context -Object @{ ok = $true; agent = $agent }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/language') {
        $body = Read-OcWebJsonBody -Context $Context
        try {
            $language = ConvertTo-OcLanguageCode -Language ([string]$body.language)
            $script:Config.ui.language = $language
            [void](Save-OcUserConfig -Patch @{ ui = @{ language = $language } })
            Send-OcWebJson -Context $Context -Object @{ ok = $true; language = $language }
        }
        catch {
            Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400
        }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/memory') {
        $query = [string]$Context.Request.QueryString['query']
        $items = @()

        if ($query) {
            $items = @(Search-OcMemory -Query $query -Limit 50)
        }
        else {
            foreach ($scopeName in @('project', 'global')) {
                foreach ($memory in @(Read-OcMemoryStore -Scope $scopeName)) {
                    $copy = @{}
                    foreach ($key in $memory.Keys) { $copy[$key] = $memory[$key] }
                    $copy.scope = $scopeName
                    $items += $copy
                }
            }
            $items = @($items | Sort-Object -Property updatedAt -Descending)
        }

        $list = @()
        foreach ($item in $items) {
            $list += @{
                id        = [string]$item.id
                title     = [string]$item.title
                content   = [string]$item.content
                scope     = [string]$item.scope
                updatedAt = [string]$item.updatedAt
            }
        }
        Send-OcWebJson -Context $Context -Object @{ items = $list }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/memory') {
        $body = Read-OcWebJsonBody -Context $Context
        $title = [string]$body.title
        $content = [string]$body.content
        if ([string]::IsNullOrWhiteSpace($content) -and [string]::IsNullOrWhiteSpace($title)) {
            Send-OcWebJson -Context $Context -Object @{ error = 'title or content is required' } -StatusCode 400
            return
        }
        try {
            $entry = Add-OcMemory -Title $title -Content $content -Scope 'project'
            Send-OcWebJson -Context $Context -Object @{ ok = $true; id = $entry.id }
        }
        catch {
            Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/memory/forget') {
        $body = Read-OcWebJsonBody -Context $Context
        $id = [string]$body.id
        if (-not $id) {
            Send-OcWebJson -Context $Context -Object @{ error = 'id is required' } -StatusCode 400
            return
        }
        $result = Invoke-OcMemoryAction -Arguments @{ action = 'forget'; id = $id }
        Send-OcWebJson -Context $Context -Object @{ ok = $true; result = $result }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/skills') {
        $name = [string]$Context.Request.QueryString['name']
        if ($name) {
            try {
                $content = Get-OcSkillContent -Name $name
                Send-OcWebJson -Context $Context -Object @{ name = $name; content = $content }
            }
            catch {
                Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 404
            }
            return
        }

        $list = @()
        foreach ($skill in @(Get-OcSkills)) {
            $list += @{ name = [string]$skill.name; description = [string]$skill.description }
        }
        Send-OcWebJson -Context $Context -Object @{ items = $list }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/mcp') {
        Send-OcWebJson -Context $Context -Object @{ items = @($State.Mcp) }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/mcp/restart') {
        Send-OcWebJson -Context $Context -Object @{ error = 'Restart from the CLI with /mcp restart <name>.' } -StatusCode 501
        return
    }

    Send-OcWebResponse -Context $Context -StatusCode 404 -ContentType 'text/plain; charset=utf-8' -Body 'not found'
}

function Start-OcWebServer {
    param([int]$Port = 7788)

    $projectRoot = Get-OcProjectRoot
    $session = Get-OcSession

    $state = @{
        Project        = $projectRoot
        SessionId      = $(if ($session) { $session.id } else { $null })
        AgentName      = $script:CurrentAgent
        ReadOnly       = [bool]$script:PermissionOptions.ReadOnly
        Events         = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
        Busy           = $false
        TurnPowerShell = $null
        TurnHandle     = $null
        Mcp            = @()
    }

    # MCP servers live in this runspace; API workers get this snapshot.
    foreach ($server in @(Get-OcMcpStatus)) {
        $state.Mcp += @{
            name      = $server.name
            tools     = $server.tools
            running   = $server.running
            transport = $server.transport
        }
    }

    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://127.0.0.1:$Port/")
    $listener.Start()

    Write-OcBlankLine
    Write-OcSuccess ("Web UI: http://127.0.0.1:$Port/")
    Write-OcInfo 'Press Ctrl+C to stop the server.'

    $moduleRoot = $script:ModuleRoot
    if (-not $moduleRoot) { $moduleRoot = Split-Path -Parent $PSScriptRoot }
    $staticPaths = @('/', '/index.html', '/app.js', '/style.css', '/favicon.svg')

    try {
        while ($listener.IsListening) {
            $context = $null
            try {
                $context = $listener.GetContext()
            }
            catch {
                break
            }

            $path = $context.Request.Url.AbsolutePath
            if ($context.Request.HttpMethod -eq 'GET' -and $staticPaths -contains $path) {
                try { Send-OcWebStatic -Context $context -RelativePath $path } catch { }
                continue
            }

            $powerShell = [powershell]::Create()
            [void]$powerShell.AddScript({
                    param($Context, $State, $ModuleRoot)

                    try {
                        Import-Module (Join-Path $ModuleRoot 'OpenCodePS.psm1') -Force -WarningAction SilentlyContinue
                        [void](Initialize-OcConfig -Options @{ Project = $State.Project; Config = $null; Model = $null; Agent = $null })
                        Set-OcPermissionOptions -Options @{ Yes = $true; ReadOnly = [bool]$State.ReadOnly; NonInteractive = $true }
                        [void](Initialize-OcSession -Options @{ Project = $State.Project; Session = $State.SessionId })
                        Invoke-OcWebRequest -Context $Context -State $State
                    }
                    catch {
                        try {
                            $Context.Response.StatusCode = 500
                            $Context.Response.Close()
                        }
                        catch { }
                    }
                }).AddArgument($context).AddArgument($state).AddArgument($moduleRoot)
            [void]$powerShell.BeginInvoke()
        }
    }
    finally {
        try { $listener.Stop() } catch { }
        try { $listener.Close() } catch { }
        if ($state.TurnPowerShell) {
            try { $state.TurnPowerShell.Stop() } catch { }
        }
    }

    return 0
}
