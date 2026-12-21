# Local web UI: HttpListener server that reuses the topt kernel.

function New-OcWebStreamLease {
    # One lease per request that may hold a stream slot. The ownership lives on the lease object rather
    # than in a counter, and releasing is idempotent, so the same request cannot give its slot back
    # twice while a request that never reached the stream handler still gives it back at all (T02/T03).
    # Every path that can end a request - the worker's own finally, the listener when the worker could
    # not even start, and the reclaim sweep when a worker is force-disposed - calls the single release
    # below, and the first one to run wins.
    param($State, [bool]$Stream)

    return @{
        State    = $State
        Stream   = [bool]$Stream
        Released = $false
    }
}

function Release-OcWebStreamLease {
    # Gives a reserved stream slot back exactly once. A reject path, an initialisation failure, a
    # registration failure and a normal disconnect all end up here, and the flag makes a second call a
    # no-op - a counter that underflows (hidden by Math.Max) would silently advertise fewer live
    # streams than there are and admit more than the ceiling.
    param($Lease)

    if ($null -eq $Lease -or -not $Lease.Stream) { return }
    $state = $Lease.State
    if ($null -eq $state) { return }
    [System.Threading.Monitor]::Enter($state.PendingLock)
    try {
        if ($Lease.Released) { return }
        $Lease.Released = $true
        $state.SseCount = [Math]::Max(0, [int]$state.SseCount - 1)
    }
    finally {
        [System.Threading.Monitor]::Exit($state.PendingLock)
    }
}

function Send-OcWebBusy {
    # The 503 answer for a refused request, with the message that says which ceiling was hit.
    param($Context, [string]$Message)

    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes('{"error":"' + $Message + '"}')
        $Context.Response.StatusCode = 503
        $Context.Response.ContentType = 'application/json'
        Add-OcWebSecurityHeaders -Response $Context.Response
        $Context.Response.ContentLength64 = $bytes.Length
        $Context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    catch { }
    finally { try { $Context.Response.Close() } catch { } }
}

function Send-OcWebForbidden {
    param($Context, [string]$Reason)

    Send-OcWebResponse -Context $Context -StatusCode 403 -ContentType 'text/plain; charset=utf-8' -Body ('forbidden: ' + $Reason)
}

function Get-OcWebRoot {
    $root = $script:ModuleRoot
    if (-not $root) { $root = Split-Path -Parent $PSScriptRoot }
    return (Join-Path $root 'Web')
}

function Add-OcWebSecurityHeaders {
    # Browser-side hardening for every answer this server sends. The UI is same-origin with no CDN,
    # inline script or third-party font, so the strict policy costs nothing here, and it closes the
    # clickjacking, content-sniffing and referrer gaps the static and JSON paths left open (C03).
    # Images may be data: URLs (attachments) or remote http(s) ones from model output, which the
    # product deliberately keeps loading; markdown.js drops the referrer per image (C04).
    param($Response)

    try { $Response.Headers.Add('Content-Security-Policy', "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: https:; font-src 'self'; connect-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'") } catch { }
    try { $Response.Headers.Add('X-Content-Type-Options', 'nosniff') } catch { }
    try { $Response.Headers.Add('X-Frame-Options', 'DENY') } catch { }
    try { $Response.Headers.Add('Referrer-Policy', 'no-referrer') } catch { }
}

function Send-OcWebResponse {
    param($Context, [int]$StatusCode, [string]$ContentType, [string]$Body)

    $response = $Context.Response
    $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Body)
    $response.StatusCode = $StatusCode
    $response.ContentType = $ContentType
    $response.ContentLength64 = $bytes.Length
    # Headers have to be set before the body starts: HttpListener refuses them afterwards.
    Add-OcWebSecurityHeaders -Response $response
    try {
        $response.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    finally {
        $response.Close()
    }
}

function Send-OcWebBytes {
    # A byte[] response that is written as bytes. Send-OcWebResponse takes [string]$Body and UTF-8
    # encodes it, so handing it a byte[] silently replaced the file with the decimal text of its bytes
    # ("0 255 128 ..."): every artifact download was corrupted, not just the non-ASCII ones.
    param($Context, [int]$StatusCode, [string]$ContentType, [byte[]]$Bytes)

    $response = $Context.Response
    $response.StatusCode = $StatusCode
    $response.ContentType = $ContentType
    $response.ContentLength64 = $Bytes.Length
    # Headers have to be set before the body starts: HttpListener refuses them afterwards.
    Add-OcWebSecurityHeaders -Response $response
    try {
        $response.OutputStream.Write($Bytes, 0, $Bytes.Length)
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
    # Bounded read: the body is decoded in chunks with a character budget and a deadline, so
    # a huge or stalled body cannot allocate without limit or block the worker forever. The
    # StreamReader decodes UTF-8 across chunk boundaries correctly.
    param($Context, [int]$MaxChars = 4194304, [int]$TimeoutSeconds = 30)

    $reader = New-Object System.IO.StreamReader($Context.Request.InputStream, [System.Text.Encoding]::UTF8)
    $body = $null
    try {
        $buffer = New-Object char[] 65536
        $builder = New-Object System.Text.StringBuilder
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while ($true) {
            $readTask = $reader.ReadAsync($buffer, 0, $buffer.Length)
            $remaining = [int][Math]::Max(1, ($deadline - (Get-Date)).TotalMilliseconds)
            if (-not $readTask.Wait($remaining)) {
                Write-OcLog -Level 'WARN' -Message 'web: request body read timed out'
                return @{ __error = 'request body read timed out' }
            }
            $read = $readTask.GetAwaiter().GetResult()
            if ($read -le 0) { break }
            if ($builder.Length + $read -gt $MaxChars) {
                Write-OcLog -Level 'WARN' -Message 'web: request body exceeded the size limit'
                return @{ __error = 'request body too large' }
            }
            [void]$builder.Append($buffer, 0, $read)
        }
        $body = $builder.ToString()
    }
    finally {
        $reader.Dispose()
    }

    if ([string]::IsNullOrWhiteSpace($body)) { return @{} }
    # Everything that is not a JSON *object* is refused instead of being quietly turned into @{}: an
    # invalid or non-object body used to read as "no fields", which is a meaningful request to routes
    # that act on missing fields. POST /api/session/rewind with a body of `{` answered 200 and
    # {"remaining":0,"removed":"u1","ok":true} - it silently discarded the whole session history
    # because keepUserTurns defaulted to 0. Comments are stripped first so the documented JSONC form
    # still parses, and a body that is only comments counts as empty.
    $parsed = $null
    try {
        $clean = (Remove-OcJsonComments -Text $body).Trim()
        if (-not $clean) { return @{ __error = 'invalid JSON request body' } }
        if ($clean[0] -ne '{') { return @{ __error = 'request body must be a JSON object' } }
        $parsed = ConvertFrom-OcJsonc -Text $body
    }
    catch {
        return @{ __error = 'invalid JSON request body' }
    }
    if ($parsed -isnot [System.Collections.IDictionary]) { return @{ __error = 'request body must be a JSON object' } }
    return $parsed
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
        '.mjs' { 'application/javascript; charset=utf-8' }
        '.css' { 'text/css; charset=utf-8' }
        '.json' { 'application/json; charset=utf-8' }
        '.svg' { 'image/svg+xml' }
        '.png' { 'image/png' }
        '.jpg' { 'image/jpeg' }
        '.ico' { 'image/x-icon' }
        '.txt' { 'text/plain; charset=utf-8' }
        '.woff2' { 'font/woff2' }
        default { 'application/octet-stream' }
    }

    $bytes = [System.IO.File]::ReadAllBytes($path)
    $response = $Context.Response
    $response.StatusCode = 200
    $response.ContentType = $contentType
    # Always revalidate so a rebuilt UI is picked up without a hard refresh.
    try { $response.Headers.Add('Cache-Control', 'no-cache, no-store, must-revalidate') } catch { }
    Add-OcWebSecurityHeaders -Response $response
    $response.ContentLength64 = $bytes.Length
    try {
        $response.OutputStream.Write($bytes, 0, $bytes.Length)
    }
    finally {
        $response.Close()
    }
}

function Get-OcWebLanguageExplicit {
    # ui.language has a default ('en'), so only the user config file tells us
    # whether the user actually chose a language.
    try {
        $path = Get-OcUserConfigPath
        if (-not (Test-Path -LiteralPath $path)) { return $false }
        $data = Read-OcJsonFile -Path $path
        if ($null -eq $data -or $null -eq $data.ui) { return $false }
        return [bool]$data.ui.language
    }
    catch {
        return $false
    }
}

function Get-OcWebAllowedHosts {
    # Loopback is always allowed. Anything else (a machine name, a LAN address) has to
    # be opted into through ui.webAllowedHosts, because only loopback requests are
    # guaranteed to come from this machine - the whole point of the origin checks.
    param($State = $null)

    $hosts = New-Object System.Collections.Generic.List[string]
    foreach ($name in @('127.0.0.1', 'localhost', '::1')) { [void]$hosts.Add($name) }

    $configured = ''
    try { $configured = [string](Get-OcConfig).ui.webAllowedHosts } catch { }
    foreach ($item in @($configured -split ',')) {
        # Accept what a user would actually type: 'mybox:7788', 'http://mybox/' or
        # 'mybox'. The comparison strips the port, so a stored port would never match.
        $value = Get-OcWebAllowedHostValue -Value ([string]$item)
        if ($value) { [void]$hosts.Add($value) }
    }
    return $hosts
}

function Get-OcWebAllowedHostValue {
    # 'http://MyBox:7788/path' -> 'mybox', '[::1]:7788' -> '::1'.
    param([string]$Value)

    $text = ([string]$Value).Trim()
    if (-not $text) { return '' }
    $schemeEnd = $text.IndexOf('://')
    if ($schemeEnd -gt 0) { $text = $text.Substring($schemeEnd + 3) }
    $slash = $text.IndexOf('/')
    if ($slash -ge 0) { $text = $text.Substring(0, $slash) }
    return (Get-OcWebHostName -Value $text)
}

function Get-OcWebHostName {
    # 'example.com:7788' -> 'example.com', '[::1]:7788' -> '::1', '[::1]' -> '::1'.
    param([string]$Value)

    $text = ([string]$Value).Trim().ToLowerInvariant()
    if (-not $text) { return '' }
    if ($text.StartsWith('[')) {
        $end = $text.IndexOf(']')
        if ($end -gt 0) { return $text.Substring(1, $end - 1) }
        return $text.TrimStart('[').TrimEnd(']')
    }
    return ($text -split ':')[0]
}

function Test-OcWebLocalRequest {
    # Returns '' when the request may be served, otherwise the reason it was refused.
    # Only requests that really come from this machine are served: a malicious page can
    # otherwise drive this loopback API (CSRF / DNS rebinding) and, with
    # /api/workspace/switch plus auto-approval, turn that into code execution.
    param($Context, [int]$Port, $State = $null)

    $request = $null
    if ($Context) { $request = $Context.Request }
    if ($null -eq $request) { return '' }

    # Host/Origin are browser metadata, not the identity of the TCP peer. Enforce the
    # advertised local-only boundary on every real HttpListener request. Legacy synthetic
    # host-test objects without an endpoint retain their test seam; network requests cannot
    # manufacture those objects. A supplied synthetic endpoint is checked as well.
    $remote = $null
    try { $remote = $request.RemoteEndPoint } catch {
        if ($request -is [Net.HttpListenerRequest]) { return 'the client endpoint could not be verified' }
    }
    if ($request -is [Net.HttpListenerRequest] -and $null -eq $remote) { return 'the client endpoint could not be verified' }
    if ($null -ne $remote) {
        try {
            $address = [Net.IPAddress]$remote.Address
            if ($address.IsIPv4MappedToIPv6) { $address = $address.MapToIPv4() }
            if (-not [Net.IPAddress]::IsLoopback($address)) { return 'only loopback clients are allowed' }
        } catch { return 'the client endpoint could not be verified' }
    }

    $hosts = @(Get-OcWebAllowedHosts -State $State)

    $hostHeader = ''
    try { $hostHeader = [string]$request.Headers['Host'] } catch { }
    if (-not $hostHeader) {
        # Every browser request carries Host; a request without one is not from the page.
        return 'the Host header is missing'
    }
    # The port is not part of the decision: the same loopback server can be reached
    # through a port forward, and a configured name may carry a port or not.
    $hostName = Get-OcWebHostName -Value $hostHeader
    if ($hosts -notcontains $hostName) {
        return ("host '" + $hostHeader + "' is not allowed; open http://127.0.0.1:" + $Port + "/ instead, or add the name to ui.webAllowedHosts")
    }

    $origin = ''
    try { $origin = [string]$request.Headers['Origin'] } catch { }
    if ($origin) {
        $uri = $null
        try { $uri = [System.Uri]$origin.Trim() } catch { }
        if ($null -eq $uri) { return ("origin '" + $origin + "' is not a valid URL") }
        if ($uri.Scheme -ne 'http' -and $uri.Scheme -ne 'https') { return ("origin '" + $origin + "' must be http or https") }
        $originHost = Get-OcWebHostName -Value $uri.Host
        if ($hosts -notcontains $originHost) { return ("origin '" + $origin + "' is not allowed") }
    }

    $site = ''
    try { $site = [string]$request.Headers['Sec-Fetch-Site'] } catch { }
    if ($site) {
        $siteValue = $site.Trim().ToLowerInvariant()
        # same-site covers localhost <-> 127.0.0.1 style navigation; cross-site is what a
        # foreign page produces and is never served.
        if ($siteValue -ne 'same-origin' -and $siteValue -ne 'same-site' -and $siteValue -ne 'none') {
            return ("a " + $siteValue + " request is not allowed")
        }
    }

    # A state changing call from the page always carries a JSON body; a simple request
    # with another content type is exactly what a CSRF attempt would look like.
    $method = ''
    try { $method = [string]$request.HttpMethod } catch { }
    if ($method -eq 'POST') {
        $contentType = ''
        try { $contentType = [string]$request.ContentType } catch { }
        if (-not $contentType) { try { $contentType = [string]$request.Headers['Content-Type'] } catch { } }
        # application/json is required even when the header is missing: a form-like
        # request is exactly the shape a cross site attempt takes.
        $mediaType = (([string]$contentType -split ';', 2)[0]).Trim()
        # The media type has to *be* application/json, not merely contain it. Substring matching also
        # accepted text/plain; application/json - and text/plain is a CORS-safelisted type, so a
        # cross-site page can send that without a preflight, which is the shape this check exists to
        # refuse (R-5).
        if (-not $contentType -or $mediaType -ine 'application/json') {
            $got = $contentType
            if (-not $got) { $got = '(none)' }
            return ("POST needs application/json, got '" + $got + "'")
        }
    }

    return ''
}

function Publish-OcWebEvent {
    # Fan out to every connected SSE client. With no client attached the event is
    # dropped on purpose: the browser refetches state (and history) when it connects.
    param($State, $Event)

    $clients = $State.Clients
    if ($null -eq $clients) { return }
    foreach ($clientId in @((Get-OcDictionaryKeys -Dictionary $clients))) {
        $queue = $null
        if ($clients.TryGetValue($clientId, [ref]$queue) -and $null -ne $queue) {
            # A slow client must not make the queue grow without bound: drop the event once
            # the backlog is large (the browser refetches state/history when it catches up).
            try {
                if ($queue.Count -lt 8192) { $queue.Enqueue($Event) }
            } catch { }
        }
    }
}

function Clear-OcWebRunspaces {
    # Dispose finished runspaces. Fire-and-forget BeginInvoke used to leak one
    # runspace (and its thread) per request.
    param($State)

    $lock = $State.PendingLock
    [System.Threading.Monitor]::Enter($lock)
    try {
        $list = $State.Pending
        for ($index = $list.Count - 1; $index -ge 0; $index--) {
            $entry = $list[$index]
            $stateName = [string]$entry.PowerShell.InvocationStateInfo.State
            if ($stateName -eq 'Completed' -or $stateName -eq 'Failed' -or $stateName -eq 'Stopped') {
                try { [void]$entry.PowerShell.EndInvoke($entry.Handle) } catch { }
                try { $entry.PowerShell.Dispose() } catch { }
                # A worker stopped before its own finally could run (a force-disposed pipeline) still
                # owns its stream slot; the release is idempotent, so the normal path releases it and
                # this only catches the cases where that never happened (T02).
                try { if ($entry.Lease) { Release-OcWebStreamLease -Lease $entry.Lease } } catch { }
                $list.RemoveAt($index)
            }
        }
        if ($null -ne $State.TurnPowerShell) {
            $turnState = [string]$State.TurnPowerShell.InvocationStateInfo.State
            if ($turnState -eq 'Completed' -or $turnState -eq 'Failed' -or $turnState -eq 'Stopped') {
                try { [void]$State.TurnPowerShell.EndInvoke($State.TurnHandle) } catch { }
                try { $State.TurnPowerShell.Dispose() } catch { }
                $State.TurnPowerShell = $null
                $State.TurnHandle = $null
                # An aborted turn never runs its finally block, so any MCP child process
                # it started is reaped here. The name is checked first: a recycled pid
                # must not kill an unrelated process.
                foreach ($entry in @($State.McpProcessIds)) {
                    if (-not $entry -or -not $entry.id) { continue }
                    # Tree kill: an MCP server started through cmd/npx leaves children.
                    Stop-OcProcessTree -ProcessId ([int]$entry.id) -ExpectedName ([string]$entry.name)
                }
                $State.McpProcessIds = @()
            }
        }
    }
    finally {
        [System.Threading.Monitor]::Exit($lock)
    }
}

function Add-OcWebRunspace {
    param($State, $PowerShell, $Handle, $Lease = $null)

    [System.Threading.Monitor]::Enter($State.PendingLock)
    try {
        [void]$State.Pending.Add(@{ PowerShell = $PowerShell; Handle = $Handle; Lease = $Lease })
    }
    finally {
        [System.Threading.Monitor]::Exit($State.PendingLock)
    }
}

function Publish-OcWebFallbackSession {
    # Remembers the session a fallback created, but only while the state still holds the id that
    # worker started from. Creating the fallback happens outside the lock (a session file is
    # disk IO and the lock is shared with every other worker), so another tab can switch
    # sessions in between: writing the fallback over the newer id would drag the user back to a
    # session they have already left, and make the tab they switched to show the wrong one.
    param($State, [string]$ExpectedId, [string]$ActualId)

    if ([string]::IsNullOrEmpty($ActualId)) { return $false }
    if ([string]$ActualId -eq [string]$ExpectedId) { return $false }

    [System.Threading.Monitor]::Enter($State.SessionLock)
    try {
        if ([string]$State.SessionId -eq [string]$ExpectedId) {
            $State.SessionId = [string]$ActualId
            return $true
        }
        return $false
    }
    finally {
        [System.Threading.Monitor]::Exit($State.SessionLock)
    }
}

function Get-OcWebWorkspaceItems {
    param($State)

    $items = @()
    $index = 0
    foreach ($entry in @(Get-OcWorkspaceIndex)) {
        $index++
        $items += @{
            index   = $index
            name    = [string]$entry.name
            path    = [string]$entry.path
            current = ([string]$entry.path -eq [string]$State.Project)
            exists  = (Test-Path -LiteralPath ([string]$entry.path))
        }
    }
    if (-not (@($items | Where-Object { $_.current }).Count)) {
        $items = @(@{
                index   = 0
                name    = (Split-Path -Leaf ([string]$State.Project))
                path    = [string]$State.Project
                current = $true
                exists  = $true
            }) + $items
    }

    # Number by position, not by the index file: the current project is prepended
    # when it is not saved yet, and "switch 1" has to select the entry shown as [1].
    for ($position = 0; $position -lt $items.Count; $position++) {
        $items[$position].index = $position + 1
    }
    return $items
}

function Format-OcWebWorkspaceList {
    param($Items)

    $lines = @('### Workspaces')
    if (-not @($Items).Count) { return ($lines + '_(none)_') -join "`n" }
    foreach ($item in @($Items)) {
        $mark = ' '
        if ($item.current) { $mark = '*' }
        $state = ''
        if (-not $item.exists) { $state = '  [missing]' }
        $lines += ('- ' + $mark + ' [' + $item.index + '] ' + $item.name + '  `' + $item.path + '`' + $state)
    }
    return ($lines -join "`n")
}

function Invoke-OcWebServerCommand {
    # Runs in the server runspace, where the project root, config and MCP servers
    # actually live. API workers can only queue these and report the outcome.
    param($State, $Command)

    switch ([string]$Command.kind) {
        'mcp-restart' {
            $name = [string]$Command.name
            try {
                [void](Restart-OcMcpServer -Name $name)
                $State.Mcp = @()
                foreach ($server in @(Get-OcMcpStatus)) {
                    $State.Mcp += @{ name = $server.name; tools = $server.tools; running = $server.running; transport = $server.transport }
                }
                return @{ ok = $true; markdown = ("Restarted MCP '" + $name + "'"); kind = 'notice' }
            }
            catch {
                return @{ ok = $false; error = [string]$_.Exception.Message }
            }
        }
        'workspace-switch' {
            try {
                $target = Switch-OcWorkspace -Path ([string]$Command.path) -Create:([bool]$Command.create)
                $State.Project = $target
                if ($script:Session) {
                    $State.SessionId = $script:Session.id
                    $State.AgentName = $script:Session.agent
                }
                $State.Mcp = @()
                foreach ($server in @(Get-OcMcpStatus)) {
                    $State.Mcp += @{ name = $server.name; tools = $server.tools; running = $server.running; transport = $server.transport }
                }
                return @{ ok = $true; markdown = ("Switched workspace to `"$target`""); kind = 'notice' }
            }
            catch {
                return @{ ok = $false; error = [string]$_.Exception.Message }
            }
        }
        default {
            return @{ ok = $false; error = ("Unknown server command: " + [string]$Command.kind) }
        }
    }
}

function Get-OcWebState {
    param($State)

    $modelDisplay = $null
    $contextLimit = 0
    try {
        $resolved = Get-OcCurrentModel -AgentName $State.AgentName
        $modelDisplay = $resolved.display
        $contextLimit = [int]$resolved.context
    }
    catch {
        Write-OcLogOnce -Key 'web-state-model' -Message "web state: model resolution failed: $($_.Exception.Message)"
    }

    $sessionList = @()
    foreach ($item in @(Get-OcSessionList -ProjectRoot (Get-OcProjectRoot) | Select-Object -First 50)) {
        $sessionList += @{
            id        = [string]$item.id
            title     = [string]$item.title
            updatedAt = [string]$item.updated
            messages  = [int]$item.messages
            model     = [string]$item.model
            agent     = [string]$item.agent
        }
    }

    $session = $script:Session
    $sessionInfo = $null
    $usage = $null
    if ($session) {
        $usage = @{
            input        = [int]$session.usage.input
            output       = [int]$session.usage.output
            cacheRead    = [int]$session.usage.cacheRead
            cacheWrite   = [int]$session.usage.cacheWrite
            promptTokens = [int]$session.usage.promptTokens
        }
        $sessionInfo = @{
            id        = [string]$session.id
            title     = [string]$session.title
            messages  = @($session.messages).Count
            model     = [string]$session.model
            agent     = [string]$session.agent
            createdAt = [string]$session.createdAt
            updatedAt = [string]$session.updatedAt
        }
    }

    return @{
        project      = (Get-OcProjectRoot)
        model        = $modelDisplay
        contextLimit = $contextLimit
        agent        = $State.AgentName
        language     = (Get-OcLanguage)
        hasLanguage  = (Get-OcWebLanguageExplicit)
        theme        = (Get-OcConfig).ui.theme
        expandDetails = [bool](Get-OcConfig).ui.expandDetails
        version      = (Get-OcVersion)
        readOnly     = [bool]$State.ReadOnly
        busy         = [bool]$State.Busy
        # The turn id: a page that reloads mid-turn has to keep pinning Stop to the turn
        # that is actually running.
        turnId       = [string]$State.TurnId
        # Session mutation version: a client echoes it back on a session change so a stale
        # request (the session already changed under it) is refused.
        sessionVersion = [int]$State.SessionVersion
        question     = $State.Question
        permission   = $State.Permission
        tools        = @(Get-OcToolNames).Count
        session      = $sessionInfo
        usage        = $usage
        sessions     = $sessionList
    }
}

function Get-OcWebTurns {
    param($Session)

    $turns = @()
    if (-not $Session) { return $turns }
    $current = $null

    foreach ($message in @($Session.messages)) {
        if ($null -eq $message) { continue }
        $role = [string]$message.role
        if ($role -eq 'system') { continue }

        if ($role -eq 'user') {
            $text = [string]$message.display
            if (-not $text) { $text = [string]$message.content }
            $current = @{
                at          = [string]$message.at
                user        = $text
                images      = @($message.attachments).Count
                cancelled   = [bool]$message.cancelled
                blocks      = @()
            }
            $turns += $current
            continue
        }

        if ($null -eq $current) {
            $current = @{ at = $null; user = ''; images = 0; cancelled = $false; blocks = @() }
            $turns += $current
        }

        if ($role -eq 'assistant') {
            # The thinking is stored with the message: replay it so a reload shows the same
            # reasoning the live view streamed.
            if ($message.reasoning) { $current.blocks += @{ type = 'reasoning'; text = [string]$message.reasoning } }
            $content = [string]$message.content
            if ($content) { $current.blocks += @{ type = 'text'; text = $content } }
            foreach ($call in @($message.tool_calls)) {
                if ($null -eq $call) { continue }
                $name = ''
                $args = ''
                if ($call.function) {
                    $name = [string]$call.function.name
                    $args = [string]$call.function.arguments
                }
                $current.blocks += @{
                    type    = 'tool'
                    id      = [string]$call.id
                    name    = $name
                    args    = $args
                    result  = $null
                    ok      = $true
                    okKnown = $false
                    ms      = $null
                }
            }
            $current.cancelled = [bool]$message.cancelled
            # A turn runs several steps (one response per tool batch), so the foot shows the
            # turn's totals: the tokens add up, the model/context figures come from the last
            # step, and steps counts how many responses it took.
            if ($message.usage) {
                $usage = $current.usage
                if ($null -eq $usage) {
                    $usage = @{
                        model        = ''
                        input        = 0
                        output       = 0
                        cacheRead    = 0
                        cacheWrite   = 0
                        promptTokens = 0
                        contextUsed  = 0
                        contextLimit = 0
                        seconds      = 0.0
                        steps        = 0
                    }
                }
                $usage.input = [int]$usage.input + [int]$message.usage.input
                $usage.output = [int]$usage.output + [int]$message.usage.output
                $usage.cacheRead = [int]$usage.cacheRead + [int]$message.usage.cacheRead
                $usage.cacheWrite = [int]$usage.cacheWrite + [int]$message.usage.cacheWrite
                $usage.promptTokens = [int]$usage.promptTokens + [int]$message.usage.promptTokens
                $usage.seconds = [Math]::Round([double]$usage.seconds + [double]$message.usage.seconds, 2)
                $usage.steps = [int]$usage.steps + 1
                if ($message.usage.model) { $usage.model = [string]$message.usage.model }
                $usage.contextUsed = [int]$message.usage.contextUsed
                $usage.contextLimit = [int]$message.usage.contextLimit
                $current.usage = $usage
            }
            continue
        }

        if ($role -eq 'tool') {
            $callId = [string]$message.tool_call_id
            $name = [string]$message.name
            # A session written by this version records the executor's own verdict.
            $persistedOk = $null
            if ($null -ne $message.ok) { $persistedOk = [bool]$message.ok }
            $persistedError = ''
            if ($message.errorCode) { $persistedError = [string]$message.errorCode }
            $matched = $false
            for ($index = $current.blocks.Count - 1; $index -ge 0; $index--) {
                $block = $current.blocks[$index]
                if ($block.type -ne 'tool') { continue }
                $isMatch = $false
                if ($callId -and $block.id -eq $callId) { $isMatch = $true }
                elseif (-not $callId -and $null -eq $block.result -and $block.name -eq $name) { $isMatch = $true }
                if (-not $isMatch) { continue }
                $block.result = [string]$message.content
                if ($null -ne $persistedOk) { $block.ok = $persistedOk; $block.okKnown = $true; $block.errorCode = $persistedError }
                $matched = $true
                break
            }
            if (-not $matched) {
                $blockOk = $true
                $blockOkKnown = $false
                if ($null -ne $persistedOk) { $blockOk = $persistedOk; $blockOkKnown = $true }
                $current.blocks += @{ type = 'tool'; id = $callId; name = $name; args = ''; result = [string]$message.content; ok = $blockOk; okKnown = $blockOkKnown; errorCode = $persistedError; ms = $null }
            }
            continue
        }
    }

    foreach ($turn in $turns) {
        foreach ($block in @($turn.blocks)) {
            if ($block.type -ne 'tool') { continue }
            if ($null -eq $block.result) { $block.result = ''; continue }
            # Only a session written before the status was persisted (or a batch that
            # returned text only) is re-classified with the anchored rules the live loop
            # falls back to; a recorded verdict is authoritative.
            if ($block.okKnown) { continue }
            $status = Get-OcToolResultStatus -Result ([string]$block.result)
            if (-not $status.ok) { $block.ok = $false; $block.errorCode = [string]$status.errorCode }
        }
    }

    return $turns
}

function Get-OcWebCommands {
    $items = @()
    foreach ($command in @(Get-OcSlashCommandList)) {
        # Localize the description for the web palette, exactly like the CLI menu does, so
        # the list follows ui.language instead of always being English.
        $items += @{ name = [string]$command.name; description = (Get-OcText ([string]$command.description)) }
    }
    return $items
}

function Get-OcWebFileListing {
    # One folder of the workspace, for the file panel: name, type, size and modified time.
    # Read-only; the path is confined to the workspace before anything is listed.
    param([string]$Dir)

    $root = Get-OcProjectRoot
    $target = $root
    if ($Dir) {
        $target = Resolve-OcPath -Path $Dir -Base $root
    }
    if (-not (Test-OcPathWithin -Path $target -Root $root)) { throw 'That path is outside the workspace.' }
    if (-not (Test-Path -LiteralPath $target)) { throw 'Folder not found.' }
    if (-not (Test-Path -LiteralPath $target -PathType Container)) { throw 'That is not a folder.' }
    if (-not (Test-OcFileWithinRoot -Path $target -Root $root)) { throw 'That folder resolves outside the workspace or its links could not be verified.' }

    $relative = (Get-OcRelativePath -BasePath $root -TargetPath $target) -replace '\\', '/'
    if ($relative -eq '.') { $relative = '' }

    $parent = $null
    if ($relative) {
        $parentRelative = (Get-OcRelativePath -BasePath $root -TargetPath (Split-Path -Parent $target)) -replace '\\', '/'
        if ($parentRelative -eq '.') { $parentRelative = '' }
        $parent = $parentRelative
    }

    $items = @()
    $total = 0
    $truncated = $false
    # Enumerated lazily and stopped at the cap. @(Get-ChildItem ...) materialised the whole
    # directory before the 2000-item limit could apply, so a folder with many entries allocated
    # everything it contained and made the listing slow; the cap is what bounds the work here.
    # EnumerateFileSystemInfos returns both files and folders, hidden and system entries
    # included, which is what -Force listed.
    try {
        $directory = New-Object System.IO.DirectoryInfo($target)
        foreach ($entry in $directory.EnumerateFileSystemInfos()) {
            $total++
            if ($total -gt 2000) { $truncated = $true; break }
            if (-not (Test-OcFileWithinRoot -Path $entry.FullName -Root $root)) { continue }
            $childRelative = (Get-OcRelativePath -BasePath $root -TargetPath $entry.FullName) -replace '\\', '/'
            $isDir = $entry -is [System.IO.DirectoryInfo]
            $ext = ''
            if (-not $isDir) { $ext = ([IO.Path]::GetExtension($entry.Name)).TrimStart('.').ToLowerInvariant() }
            $items += @{
                name  = [string]$entry.Name
                path  = $childRelative
                dir   = $isDir
                ext   = $ext
                size  = $(if ($isDir) { [long]0 } else { [long]$entry.Length })
                mtime = $entry.LastWriteTimeUtc.ToString('o')
            }
        }
    }
    catch {
        # A folder that cannot be read lists as empty, which is what -ErrorAction
        # SilentlyContinue produced before.
    }
    # Folders first, then by name. Measured with a property expression: a bare -Property name
    # does not read hashtable keys on Windows PowerShell 5.1.
    $sorted = @($items | Sort-Object -Property @{ Expression = { -not $_.dir } }, @{ Expression = { ([string]$_.name).ToLowerInvariant() } })

    return @{
        path      = $relative
        parent    = $parent
        name      = $(if ($relative) { Split-Path -Leaf $target } else { Split-Path -Leaf $root })
        items     = $sorted
        truncated = $truncated
    }
}

function Get-OcWebStatus {
    param($State)

    $config = Get-OcConfig
    $session = $script:Session
    $model = $null
    $contextLimit = 0
    try {
        $resolved = Get-OcCurrentModel -AgentName $State.AgentName
        $model = $resolved.display
        $contextLimit = [int]$resolved.context
    }
    catch {
        Write-OcLogOnce -Key 'web-status-model' -Message "web status: model resolution failed: $($_.Exception.Message)"
    }

    $pairs = @()
    $pairs += 'Project: ' + (Get-OcProjectRoot)
    $pairs += 'Model: ' + $(if ($model) { $model } else { '(none)' })
    $pairs += 'Agent: ' + $State.AgentName
    $pairs += 'Language: ' + (Get-OcLanguage)
    $pairs += 'Theme: ' + $config.ui.theme
    $pairs += 'Permission: ' + $(if ($State.ReadOnly) { 'read-only' } else { 'read-write' })
    $pairs += 'Tools: ' + @(Get-OcToolNames).Count
    if ($session) {
        $pairs += 'Session: ' + [string]$session.id
        $pairs += 'Messages: ' + @($session.messages).Count
        $pairs += 'Tokens in/out: ' + ([int]$session.usage.input) + ' / ' + ([int]$session.usage.output)
        $pairs += 'Cache read/write: ' + ([int]$session.usage.cacheRead) + ' / ' + ([int]$session.usage.cacheWrite)
    }

    $md = (($pairs | ForEach-Object { '- ' + $_ }) -join "`n")
    return @{ ok = $true; kind = 'status'; markdown = ("### Status`n`n" + $md); data = @{ project = (Get-OcProjectRoot); model = $model; agent = $State.AgentName; contextLimit = $contextLimit } }
}

function Get-OcWebExport {
    param([string]$Arguments = '', $State = $null)

    $session = $script:Session
    if (-not $session) { return @{ ok = $false; error = 'No session is active.' } }

    $readOnly = $false
    if ($State) { $readOnly = [bool]$State.ReadOnly }

    $path = ''
    if ($Arguments) {
        $candidate = $Arguments.Trim().Trim('"', "'")
        if ($candidate) {
            if (-not [System.IO.Path]::IsPathRooted($candidate)) { $candidate = Join-Path (Get-OcProjectRoot) $candidate }
            try { $candidate = [System.IO.Path]::GetFullPath($candidate) } catch { $candidate = '' }
            # A browser triggered write stays inside the workspace.
            if (-not $candidate -or -not (Test-OcPathWithin -Path $candidate -Root (Get-OcProjectRoot))) {
                return @{ ok = $false; error = 'The export path has to be inside the workspace.' }
            }
            $path = $candidate
        }
    }

    # No path means the workspace, unless the session is read-only.
    try {
        $path = Export-OcSessionMarkdown -Session $session -Path $path -ReadOnly:$readOnly
    }
    catch {
        return @{ ok = $false; error = $_.Exception.Message }
    }

    $inWorkspace = $true
    try { $inWorkspace = Test-OcPathWithin -Path $path -Root (Get-OcProjectRoot) } catch { $inWorkspace = $false }
    $relative = $path
    if ($inWorkspace) {
        try { $relative = ConvertTo-OcRelativePath -Path $path } catch { $relative = $path }
    }

    $notice = New-Object System.Collections.Generic.List[string]
    $notice.Add('### Exported')
    $notice.Add('')
    $notice.Add('`' + $relative + '`')
    $notice.Add('')
    $notice.Add('Start a new session in this workspace and ask it to read that file to continue where this one stopped.')
    if (-not $inWorkspace) {
        $notice.Add('')
        $notice.Add('The session is read-only, so the file went to the data directory instead of the workspace.')
    }
    else {
        $notice.Add('')
        $notice.Add('`/commit` runs `git add -A`, so it would include this file; add it to `.gitignore` if you do not want that.')
    }

    return @{
        ok       = $true
        kind     = 'markdown'
        title    = [string]$session.title
        path     = $relative
        fullPath = $path
        markdown = ($notice -join "`n")
    }
}

function Invoke-OcWebCommand {
    param($State, [string]$Name, [string]$Arguments)

    $command = ([string]$Name).Trim().TrimStart('/').ToLowerInvariant()

    # Commands that write into the project are refused in a read-only session, the same way
    # the CLI refuses them: an explicit command is still a write, and -ReadOnly documents
    # that it denies all of them.
    if ($command -in @('init', 'commit', 'undo') -and $State.ReadOnly) {
        return @{ ok = $false; kind = 'error'; error = ('This session is read-only (-ReadOnly), so it cannot run /' + $command + '.') }
    }

    if ($command -in @('why','propose','proposals','apply','verify','deliver','checkpoint','budget','preset','compat','index','finddoc','knowledge')) {
        try {
            $result = Invoke-OcProductCommand -Name $command -Arguments $Arguments -ReadOnly ([bool]$State.ReadOnly) -BudgetLedger $State.ProductBudget
            if ($command -eq 'knowledge') { $State.AgentName = 'topt-docs' }
            if ($command -eq 'budget' -and $Arguments) { $State.ProductBudget = Get-OcProductBudgetLedger }
            if ($command -eq 'deliver') {
                $md = '### Work handoff' + "`n`n" + '[Download Markdown](/api/product/download?id=' + $result.id + '&format=md) | [Download JSON](/api/product/download?id=' + $result.id + '&format=json)' + "`n`n" + (Format-OcProductReport -Report $result)
                return @{ ok=$true; kind='product'; markdown=$md; data=$result }
            }
            return @{ ok = $true; kind = 'product'; markdown = (Format-OcProductReport -Report $result); data = $result }
        } catch { return @{ ok = $false; kind = 'error'; error = $_.Exception.Message } }
    }

    switch ($command) {
        'diff' {
            $relative = @()
            foreach ($file in @(Get-OcSessionChangedFiles)) { $relative += (ConvertTo-OcRelativePath -Path $file) }

            $statusText = ''
            $statText = ''
            $diffText = ''
            $hasGit = Test-OcCommand -Name 'git'
            if ($hasGit) {
                try { $statusText = (Invoke-OcGitCommand -Arguments @('status', '--short')).text } catch { }
                try { $statText = (Invoke-OcGitCommand -Arguments @('diff', '--stat')).text } catch { }
                try { $diffText = (Invoke-OcGitCommand -Arguments @('diff', '--no-color')).text } catch { }
            }

            $md = @()
            $md += '### Session edits'
            if ($relative.Count -eq 0) { $md += '_(no file changed in this session)_' }
            else { foreach ($item in $relative) { $md += ('- `' + $item + '`') } }

            if (-not $hasGit) {
                $md += ''
                $md += 'git is not installed; showing session edits only.'
            }
            else {
                $md += ''
                $md += '### git status'
                $md += '```'
                $md += $(if ($statusText) { $statusText } else { '(clean)' })
                $md += '```'
                if ($statText) {
                    $md += '### git diff --stat'
                    $md += '```'
                    $md += $statText
                    $md += '```'
                }
                if ($diffText) {
                    $lines = @($diffText -split "`n")
                    $limit = 400
                    if ($lines.Count -gt $limit) {
                        $md += '### git diff'
                        $md += '```diff'
                        $md += ($lines[0..($limit - 1)] -join "`n")
                        $md += '```'
                        $md += ("_($($lines.Count - $limit) more lines truncated)_")
                    }
                    else {
                        $md += '### git diff'
                        $md += '```diff'
                        $md += $diffText
                        $md += '```'
                    }
                }
            }
            return @{ ok = $true; kind = 'diff'; markdown = ($md -join "`n"); data = @{ files = $relative; status = $statusText; stat = $statText } }
        }
        'undo' {
            # The web command runs in a worker runspace that has the state, so it uses the
            # state's read-only flag (the CLI path uses its own permission options).
            try { Assert-OcWritesAllowed -Action 'undo a file change' -ReadOnly ([bool]$State.ReadOnly) }
            catch { return @{ ok = $false; kind = 'error'; error = $_.Exception.Message } }
            if ($Arguments -match '^(all|everything|\*)$') {
                $restored = Undo-OcAllSnapshots
                $count = [int]$restored.Restored
                if ($restored.Reason) {
                    return @{ ok = $false; kind = 'error'; error = ([string]$restored.FailedPath + ': ' + [string]$restored.Reason) }
                }
                $message = if ($count -eq 0) { 'There is no file change to undo in this session.' } else { "Restored $count file change(s)." }
                return @{ ok = $true; kind = 'notice'; markdown = $message; data = @{ restored = $count } }
            }
            $entry = Undo-OcSnapshot
            return @{ ok = $true; kind = 'notice'; markdown = ('Restored `' + (ConvertTo-OcRelativePath -Path $entry.path) + '`'); data = @{ path = [string]$entry.path } }
        }
        'compact' {
            # Re-read under the caller's lock (the /api/command route wraps this in
            # Invoke-OcWebSessionChange). This runspace's $script:Session is a snapshot, so
            # compacting it and saving it whole would drop a rename written since it was
            # loaded; only the messages this command owns are written.
            $sessionId = [string]$State.SessionId
            $sessionPath = $null
            try { $sessionPath = Find-OcSessionFile -ProjectRoot (Get-OcProjectRoot) -IdPrefix $sessionId } catch { }
            if (-not $sessionPath) { return @{ ok = $false; kind = 'error'; error = 'There is no session to compact.' } }
            $data = Read-OcJsonFile -Path $sessionPath
            if (-not $data) { return @{ ok = $false; kind = 'error'; error = 'The session could not be read.' } }
            $before = @($data.messages).Count
            $messages = Invoke-OcCompaction -Messages @($data.messages) -Force
            $data.messages = $messages
            $data.updatedAt = Get-OcNowIso
            Write-OcTextFileAtomic -Path $sessionPath -Text ((ConvertTo-OcJson -InputObject $data -Pretty) + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false
            if ($script:Session -and [string]$script:Session.id -eq [string]$data.id) { $script:Session.messages = @($messages) }
            $after = @($messages).Count
            Publish-OcWebEvent -State $State -Event @{ type = 'state'; at = (Get-OcNowIso) }
            return @{ ok = $true; kind = 'notice'; markdown = ("Compacted the conversation ($before -> $after messages)."); data = @{ before = $before; after = $after } }
        }
        'todo' {
            $todos = @($script:Session.todos)
            $md = @('### Todos')
            if ($todos.Count -eq 0) { $md += '_(no todos)_' }
            else {
                foreach ($todo in $todos) {
                    $mark = '[ ]'
                    switch ([string]$todo.status) {
                        'in_progress' { $mark = '[~]' }
                        'completed' { $mark = '[x]' }
                        'cancelled' { $mark = '[-]' }
                    }
                    $md += ('- ' + $mark + ' ' + [string]$todo.content)
                }
            }
            return @{ ok = $true; kind = 'todo'; markdown = ($md -join "`n"); data = @{ todos = $todos } }
        }
        'doctor' {
            if ($Arguments -and $Arguments -ne 'online') { return @{ ok = $false; error = 'Usage: /doctor [online]' } }
            if ($Arguments -eq 'online' -and $State.Busy) { return @{ ok = $false; error = 'Finish the current turn before an online connection probe.' } }
            $report = Get-OcDoctorReport -UseCurrent -Online:($Arguments -eq 'online')
            return @{ ok = $true; kind = 'doctor'; markdown = (Format-OcDoctorReport -Report $report); data = $report }
        }
        'context' {
            $report = Get-OcContextReport -Snapshot $State.ContextSnapshot
            return @{ ok = $true; kind = 'context'; markdown = (Format-OcContextReport -Report $report); data = $report }
        }
        'status' { return (Get-OcWebStatus -State $State) }
        'workspace' {
            # Split verb from argument instead of lowercasing the whole string: that
            # lowercased the path too, and "new" without a separator matched
            # "/workspace newsletter" and created a directory called "sletter".
            $parts = @(([string]$Arguments).Trim() -split '\s+', 2)
            $verb = ''
            if ($parts.Count -ge 1) { $verb = $parts[0].ToLowerInvariant() }
            $reference = ''
            if ($parts.Count -ge 2) { $reference = $parts[1].Trim().Trim('"', "'") }

            if ($verb -eq 'switch' -or $verb -eq 'new' -or $verb -match '^\d+$') {
                if ($verb -match '^\d+$') { $reference = $verb; $verb = 'switch' }
                if ($State.ReadOnly) {
                    return @{ ok = $false; error = 'Workspace switching is not available in read-only mode.' }
                }
                if ($State.Busy) {
                    return @{ ok = $false; error = 'The agent is working; switch the workspace when the turn finishes.' }
                }
                if (-not $reference) {
                    return @{ ok = $false; error = 'Usage: /workspace switch <number|path>' }
                }
                if ($reference -match '^\d+$') {
                    $items = @(Get-OcWebWorkspaceItems -State $State)
                    $index = [int]$reference - 1
                    if ($index -lt 0 -or $index -ge $items.Count) {
                        return @{ ok = $false; error = ("Unknown workspace number " + $reference) }
                    }
                    $reference = [string]$items[$index].path
                }
                $create = ($verb -eq 'new')
                # Synchronous, like POST /api/workspace/switch: the caller gets the real
                # outcome instead of a queued acknowledgement.
                $switchResult = Invoke-OcWebServerCommandSync -State $State -Command @{ kind = 'workspace-switch'; path = $reference; create = $create }
                if (-not $switchResult.ok) {
                    return @{ ok = $false; error = [string]$switchResult.error }
                }
                return @{ ok = $true; kind = 'notice'; markdown = [string]$switchResult.markdown }
            }
            $items = @(Get-OcWebWorkspaceItems -State $State)
            return @{
                ok       = $true
                kind     = 'workspace'
                markdown = (Format-OcWebWorkspaceList -Items $items)
                data     = @{ current = [string]$State.Project; items = $items }
            }
        }
        'export' { return (Get-OcWebExport -Arguments $Arguments -State $State) }
        'init' {
            $path = Join-Path (Get-OcProjectRoot) 'AGENTS.md'
            if (Test-Path -LiteralPath $path) {
                return @{ ok = $true; kind = 'notice'; markdown = ("AGENTS.md already exists: `'$path`'"); data = @{ path = $path; existed = $true } }
            }
            $template = @'
# AGENTS.md

## Project

Describe what this project does and where the important code lives.

## Commands

- Build:
- Test:
- Lint:

## Conventions

- Code style:
- Files and directories to avoid:
- Review and verification expectations:
'@
            Write-OcTextFile -Path $path -Text ($template + [Environment]::NewLine)
            return @{ ok = $true; kind = 'notice'; markdown = ('Created `AGENTS.md` at the project root.'); data = @{ path = $path } }
        }
        default {
            return @{ ok = $false; error = ("Unknown command: " + $command) }
        }
    }
}

function New-OcWebQuestionHandler {
    param($State)

    # This runspace has no console, so a question is announced to every client and
    # the handler blocks until POST /api/question fills in the answer.
    return {
        param($Request)

        $id = [string]$Request.id
        $State.Questions[$id] = @{ status = 'pending'; questions = $Request.questions; answers = $null }
        $State.Question = @{ id = $id; questions = $Request.questions }
        Publish-OcWebEvent -State $State -Event @{ type = 'question'; id = $id; questions = $Request.questions; at = (Get-OcNowIso) }

        $timeout = 600
        try { $timeout = [int](Get-OcConfig).options.questionTimeout } catch { $timeout = 600 }
        $deadline = (Get-Date).AddSeconds($timeout)

        while ($true) {
            $liveEntry = $State.Questions[$id]
            $entry = Get-OcWebPendingSnapshot -Entry $liveEntry
            if ($null -eq $entry) { return $null }
            if ($entry.status -eq 'answered') {
                $State.Questions.Remove($id)
                $State.Question = $null
                Publish-OcWebEvent -State $State -Event @{ type = 'question_done'; id = $id; at = (Get-OcNowIso) }
                return $entry.answers
            }
            if ($entry.status -eq 'cancelled') {
                $State.Questions.Remove($id)
                $State.Question = $null
                Publish-OcWebEvent -State $State -Event @{ type = 'question_done'; id = $id; cancelled = $true; at = (Get-OcNowIso) }
                return $null
            }
            if ($timeout -gt 0 -and (Get-Date) -gt $deadline) {
                if (-not (Remove-OcWebExpiredEntry -Entries $State.Questions -Id $id -Entry $liveEntry)) { continue }
                $State.Question = $null
                Publish-OcWebEvent -State $State -Event @{ type = 'question_done'; id = $id; timedOut = $true; at = (Get-OcNowIso) }
                return $null
            }
            Start-Sleep -Milliseconds 100
        }
    }.GetNewClosure()
}

function Invoke-OcWebServerCommandSync {
    # Queues an action for the server runspace and waits for its real outcome, so an
    # HTTP response never claims success before the command has actually run.
    param($State, $Command, [int]$TimeoutMs = 60000)

    $signal = New-Object System.Threading.ManualResetEventSlim($false)
    $slot = @{ ok = $false; error = ''; markdown = ''; Wait = $signal; expired = $false }
    $Command.Result = $slot
    $State.ServerCommands.Enqueue($Command)
    $completed = $signal.Wait($TimeoutMs)
    if (-not $completed) {
        # The caller is told the action failed, so mark it expired before releasing the signal:
        # the listener loop checks that flag before running one, or the workspace switch or MCP
        # restart would still be applied behind the user's back and a retry would apply it a
        # second time.
        $slot.expired = $true
    }
    try { $signal.Dispose() } catch { }
    if (-not $completed) {
        return @{
            ok    = $false
            error = ("Timed out after " + [int]($TimeoutMs / 1000) + "s waiting for the server to run the command. The action was cancelled, so it will not run unless it had already started; reload to see the current state.")
        }
    }
    return @{ ok = [bool]$slot.ok; error = [string]$slot.error; markdown = [string]$slot.markdown }
}

function New-OcWebPermissionHandler {
    param($State)

    # This runspace has no console: the card in the browser decides, and the handler
    # blocks until POST /api/permission answers it.
    return {
        param($Request)

        $id = [Guid]::NewGuid().ToString('N')
        $State.Permissions[$id] = @{ status = 'pending'; decision = $null }
        $preview = @()
        foreach ($line in @($Request.preview | Select-Object -First 40)) {
            if ($null -eq $line) { continue }
            $text = ([string]$line.Text) -replace "\x1b\[[0-9;]*m", ''
            if ($text) { $preview += $text }
        }
        $State.Permission = @{
            id        = $id
            action    = [string]$Request.action
            resource  = [string]$Request.resource
            tool      = [string]$Request.tool
            sensitive = [string]$Request.sensitive
            arguments = $Request.arguments
            preview   = $preview
        }
        Publish-OcWebEvent -State $State -Event @{
            type      = 'permission'
            id        = $id
            action    = [string]$Request.action
            resource  = [string]$Request.resource
            tool      = [string]$Request.tool
            sensitive = [string]$Request.sensitive
            arguments = $Request.arguments
            preview   = $preview
            at        = (Get-OcNowIso)
        }

        $timeout = 600
        try { $timeout = [int](Get-OcConfig).options.questionTimeout } catch { $timeout = 600 }
        $deadline = (Get-Date).AddSeconds($timeout)

        while ($true) {
            $liveEntry = $State.Permissions[$id]
            $entry = Get-OcWebPendingSnapshot -Entry $liveEntry
            if ($null -eq $entry) { return @{ allowed = $false } }
            if ($entry.status -eq 'answered') {
                $State.Permissions.Remove($id)
                $State.Permission = $null
                # The decision travels with the event: without it the card could not
                # tell a denial from a grant and always looked approved.
                Publish-OcWebEvent -State $State -Event @{
                    type    = 'permission_done'
                    id      = $id
                    allowed = [bool]$entry.decision.allowed
                    always  = [bool]$entry.decision.always
                    at      = (Get-OcNowIso)
                }
                return $entry.decision
            }
            if ($timeout -gt 0 -and (Get-Date) -gt $deadline) {
                if (-not (Remove-OcWebExpiredEntry -Entries $State.Permissions -Id $id -Entry $liveEntry)) { continue }
                $State.Permission = $null
                Publish-OcWebEvent -State $State -Event @{ type = 'permission_done'; id = $id; timedOut = $true; at = (Get-OcNowIso) }
                return @{ allowed = $false }
            }
            Start-Sleep -Milliseconds 100
        }
    }.GetNewClosure()
}

function Invoke-OcWebSessionChange {
    # One place that serializes session changes (new/open/rename/delete/rewind/model/agent
    # and the compact/undo commands) and refuses them while a turn runs. Without it the
    # turn's next save overwrites the change, a deleted session is revived by the next
    # turn save, and a rewind lands underneath the running turn. The check and the change
    # run under State.BusyLock, the same lock the chat start uses, so a turn cannot slip in
    # between them. $Action does the work and returns the payload. A version, when the
    # caller supplies one, rejects a request whose session already moved on.
    param($State, [int]$Version = -1, [scriptblock]$Action)

    if ($null -eq $State) { return @{ ok = $false; statusCode = 400; error = 'no state' } }

    $lockObject = $State.BusyLock
    $lockTaken = $false
    if ($null -ne $lockObject) {
        $attempts = 0
        while ($attempts -lt 50) {
            [System.Threading.Monitor]::TryEnter($lockObject, 0, [ref]$lockTaken) | Out-Null
            if ($lockTaken) { break }
            $attempts++
            Start-Sleep -Milliseconds 10
        }
        if (-not $lockTaken) { return @{ ok = $false; statusCode = 409; error = 'the server is busy starting a turn; retry' } }
    }
    try {
        if ($State.Busy) {
            return @{ ok = $false; statusCode = 409; error = 'a turn is running; cancel or wait before changing the session' }
        }
        if ($Version -ge 0 -and [int]$State.SessionVersion -ne $Version) {
            return @{ ok = $false; statusCode = 409; error = 'the session changed; reload and retry' }
        }
        $payload = & $Action
        $State.SessionVersion = [int]$State.SessionVersion + 1
        return @{ ok = $true; statusCode = 200; payload = $payload }
    }
    finally {
        if ($lockTaken) { [System.Threading.Monitor]::Exit($lockObject) }
    }
}

function Invoke-OcWebCancelTurn {
    # Cancel one turn, and only that turn. The work is a function (not inline in the HTTP
    # handler) because the interleaving is the whole point: stopping a turn lets its finally
    # release the lock, so the *next* turn can start before this request has finished
    # cleaning up. Everything below therefore acts on what was captured before the stop:
    #
    #   * the turn id and the execution object, read *together under the same lock the chat
    #     start uses*, so a turn that finished between the two reads cannot make this cancel
    #     stop the next turn's runspace while still publishing the previous turn's id,
    #   * the prompts that were waiting (their ids are unique per request, so a prompt of the
    #     newer turn is never cancelled),
    #   * the lock release, which only happens when the captured turn still owns the lock.
    param($State, [string]$RequestedTurn = '')

    if ($null -eq $State) { return @{ ok = $false; statusCode = 400; turnId = ''; error = 'no state' } }

    $turnId = ''
    $powerShell = $null
    $questionIds = @()
    $permissionIds = @()
    $permissionId = ''

    # Start-OcWebTurn publishes TurnId + Busy + TurnPowerShell while holding State.BusyLock,
    # so the whole tuple is captured under that lock: a new turn cannot slip in between the
    # two reads. The lock is released before Stop (which may block and must not hold up a
    # start). A bounded wait keeps a cancel from hanging if the lock is held unusually long.
    $lockObject = $State.BusyLock
    $lockTaken = $false
    if ($null -ne $lockObject) {
        $attempts = 0
        while ($attempts -lt 50) {
            [System.Threading.Monitor]::TryEnter($lockObject, 0, [ref]$lockTaken) | Out-Null
            if ($lockTaken) { break }
            $attempts++
            Start-Sleep -Milliseconds 10
        }
        if (-not $lockTaken) {
            return @{ ok = $false; statusCode = 409; turnId = [string]$State.TurnId; error = 'the server is starting a turn; retry' }
        }
    }
    try {
        $turnId = [string]$State.TurnId
        if ($RequestedTurn -and $turnId -and $RequestedTurn -ne $turnId) {
            return @{ ok = $false; statusCode = 409; turnId = $turnId; error = 'that turn is not running' }
        }
        $powerShell = $State.TurnPowerShell
        $questionIds = @((Get-OcDictionaryKeys -Dictionary $State.Questions))
        $permissionIds = @((Get-OcDictionaryKeys -Dictionary $State.Permissions))
        if ($State.Permission -and $State.Permission.id) { $permissionId = [string]$State.Permission.id }
    }
    finally {
        if ($lockTaken) { [System.Threading.Monitor]::Exit($lockObject) }
    }

    if ($powerShell) {
        try { $powerShell.Stop() } catch { }
    }

    # The entries stay in the hashtables: the handler blocked on one reads its status there.
    foreach ($key in $questionIds) {
        if (-not $State.Questions.ContainsKey($key)) { continue }
        $entry = $State.Questions[$key]
        if ($entry) { [void](Complete-OcWebPendingEntry -Entry $entry -Field answers -Value $null -Status cancelled) }
    }
    # Only the captured prompts: an empty captured set clears *nothing* (the helper treats a
    # bound -Ids as a snapshot), so a prompt the newer turn already shows is preserved.
    Clear-OcWebWaitingPermissions -State $State -Ids $permissionIds
    # Published with the captured id: a late cancel must not paint the next turn as cancelled.
    Publish-OcWebEvent -State $State -Event @{ type = 'cancelled'; at = (Get-OcNowIso); turnId = $turnId }
    Publish-OcWebEvent -State $State -Event @{ type = 'done'; at = (Get-OcNowIso); turnId = $turnId }

    # The pointer clears and the unlock are compare-then-write: the Stop above released the
    # lock, so a new turn can start in between. Run them under State.BusyLock, or a newer
    # turn could have its pointer cleared (showing no card) or its lock released by this
    # cancel. Same owner rule as the turn's own finally: only the turn that still owns the
    # lock unlocks it.
    $lockObject = $State.BusyLock
    if ($null -ne $lockObject) { [System.Threading.Monitor]::Enter($lockObject) }
    try {
        $currentPermissionId = ''
        if ($State.Permission -and $State.Permission.id) { $currentPermissionId = [string]$State.Permission.id }
        if ($permissionId -and $currentPermissionId -eq $permissionId) { $State.Permission = $null }
        $currentQuestionId = ''
        if ($State.Question -and $State.Question.id) { $currentQuestionId = [string]$State.Question.id }
        if ($currentQuestionId -and ($currentQuestionId -in @($questionIds))) { $State.Question = $null }
        if ([string]$State.TurnId -eq $turnId) { $State.Busy = $false }
    }
    finally {
        if ($null -ne $lockObject) { [System.Threading.Monitor]::Exit($lockObject) }
    }
    return @{ ok = $true; statusCode = 200; turnId = $turnId; error = '' }
}

function Clear-OcWebWaitingPermissions {
    # Denies every permission prompt that is still waiting for an answer and publishes
    # the decision per id. An id-less event would also re-resolve the cards the user
    # answered earlier in the same turn, and a prompt left behind would come back as a
    # zombie card after a reload.
    #
    # -Ids restricts the cleanup to the prompts that were waiting when the caller looked:
    # a cancel request captures them before it stops the turn, so it cannot deny a prompt
    # a newer turn is already showing. An *explicitly empty* array is "clear none", which is
    # NOT the same as omitting the argument ("clear every waiting prompt"): a cancel that
    # found nothing waiting must not fall through to a blanket cleanup of the prompt the
    # next turn already shows.
    param($State, $Ids = $null)

    if ($null -eq $State -or $null -eq $State.Permissions) { return }

    # Omitted -Ids means "the whole turn is stopping", so every waiting prompt is in scope.
    # A bound -Ids is a snapshot and only its ids may be touched, even when it is empty.
    $restricted = $PSBoundParameters.ContainsKey('Ids')
    $cleared = @{}
    $scope = @($Ids)

    foreach ($key in @((Get-OcDictionaryKeys -Dictionary $State.Permissions))) {
        if ($restricted -and ([string]$key -notin $scope)) { continue }
        $entry = $State.Permissions[$key]
        if ($null -eq $entry -or [string]$entry.status -eq 'answered') { continue }
        if (-not (Complete-OcWebPendingEntry -Entry $entry -Field decision -Value @{ allowed = $false; always = $false; editedCommand = $null } -Status answered)) { continue }
        $cleared[[string]$key] = $true
        Publish-OcWebEvent -State $State -Event @{
            type      = 'permission_done'
            id        = $key
            allowed   = $false
            always    = $false
            cancelled = $true
            at        = (Get-OcNowIso)
        }
    }

    # The visible pointer is cleared when it still belongs to what was cleaned up. A
    # whole-turn cleanup takes the turn down, so it clears the pointer outright; a snapshot
    # cleanup must leave a pointer a newer turn already replaced untouched.
    if (-not $restricted) {
        $State.Permission = $null
    }
    elseif ($State.Permission -and $State.Permission.id -and $cleared.ContainsKey([string]$State.Permission.id)) {
        $State.Permission = $null
    }
}

function Start-OcWebTurn {
    param($State, [string]$Text, $Attachments = $null)

    $moduleRoot = $script:ModuleRoot
    if (-not $moduleRoot) { $moduleRoot = Split-Path -Parent $PSScriptRoot }
    $projectRoot = [string]$State.Project
    $sessionId = [string]$State.SessionId
    $readOnly = [bool]$State.ReadOnly
    $agentName = [string]$State.AgentName
    if (-not $agentName) { $agentName = 'build' }

    # One identity per turn: it is attached to every event and it is what lets the turn's
    # own finally (and a cancel request) release the busy lock, instead of any late event.
    $turnId = 'turn-' + (Get-OcRandomId -Length 8)
    $State.TurnId = $turnId
    $State.Busy = $true

    $powerShell = [powershell]::Create()
    [void]$powerShell.AddScript({
        param($ModuleRoot, $ProjectRoot, $SessionId, $Text, $ReadOnly, $State, $AgentName, $Attachments, $ConfigPath, $TurnId)

            # Everything is inside one try: a failing setup (module import, broken config,
            # session init, MCP preparation) used to leave Busy true with no done event,
            # so the UI stayed locked and every later request was refused as busy.
            try {
                Import-Module (Join-Path $ModuleRoot 'OpenCodePS.psm1') -Force -WarningAction SilentlyContinue
                # The event sink comes first: it is what tells the browser a turn ended.
                # Without it (the sink used to be installed after the configuration step)
                # a failure on the way - a broken config, a missing project - would lock the
                # session with no done event the UI could react to.
                Set-OcEventSink -Sink ({ param($event) $event.turnId = $TurnId; Publish-OcWebEvent -State $State -Event $event }.GetNewClosure())
                [void](Initialize-OcConfig -Options @{ Project = $ProjectRoot; Config = $ConfigPath; Model = $null; Agent = $null })
                # Record the source in this runspace too: a tasks call started from here has
                # to hand the same file to its own workers.
                [void](Set-OcConfigSource -Path $ConfigPath)

                $prompt = $false
                try { $prompt = [bool](Get-OcConfig).ui.webPermissionPrompt } catch { $prompt = $false }
                if ($prompt) {
                    # Cards instead of a blanket -Yes: an ask decision waits for the browser,
                    # so a tool can never run without the user seeing it first.
                    Set-OcPermissionHandler -Handler (New-OcWebPermissionHandler -State $State)
                    Set-OcPermissionOptions -Options @{ Yes = [bool]$State.Yes; ReadOnly = $ReadOnly; NonInteractive = $true }
                }
                else {
                    Set-OcPermissionOptions -Options @{ Yes = $true; ReadOnly = $ReadOnly; NonInteractive = $true }
                }

                $session = Initialize-OcSession -Options @{ Project = $ProjectRoot; Session = $SessionId; Agent = $AgentName; FallbackToNew = $true }
                if ($session -and [string]$session.id -ne [string]$State.SessionId) { $State.SessionId = [string]$session.id }
                $script:CurrentAgent = $AgentName
                # Every event this turn publishes carries its turn id, so the browser can
                # tell a late event from the previous turn apart from this one.
                # (The sink itself is installed before the configuration is read.)
                Set-OcQuestionHandler -Handler (New-OcWebQuestionHandler -State $State)
                # The browser owns the rich view; keep the console to one readable status line.
                Set-OcConsoleEventMode -Mode 'status'

                # Builtin tools, plugins, then MCP servers - the order every host has to use
                # (see Initialize-OcHostTools). The web turn used to start MCP first: the
                # later GetToolDefinitions rebuilt the builtin registry and dropped every
                # mcp__ tool, and plugin hooks and tools were missing in this runspace.
                Initialize-OcHostTools -WithMcp
                $State.McpProcessIds = @(Get-OcMcpProcessIds)
                Initialize-OcProductBudget -Session (Get-OcSession)
                $State.ProductBudget = Get-OcProductBudgetLedger
                Set-OcContextSink -Sink ({ param($snapshot) $State.ContextSnapshot = $snapshot }.GetNewClosure())

                [void](Invoke-OcAgentTurn -Text $Text -Quiet $true -Json $true -Attachments $Attachments)
            }
            catch {
                Write-OcJsonEvent -Type 'error' -Data @{ message = [string]$_.Exception.Message }
            }
            finally {
                # Stop the servers this turn started, and tell the server runspace that
                # there is nothing left to reap.
                try { Stop-OcMcpServers } catch { }
                $State.McpProcessIds = @()
                # Through the event channel so the console status line is emitted too.
                Write-OcJsonEvent -Type 'done'
                # Only the turn that owns the lock may release it: a late finally (or a
                # cancel of an older turn) must not unlock a turn that is already running.
                # The compare and the clear run under State.BusyLock, so a turn that started
                # in between cannot be unlocked by this one's finally.
                $busyLock = $State.BusyLock
                if ($null -ne $busyLock) { [System.Threading.Monitor]::Enter($busyLock) }
                try {
                    if ([string]$State.TurnId -eq [string]$TurnId) { $State.Busy = $false }
                    # The turn appended to the session, so any change built from a version
                    # read before it is stale and must be refused rather than applied on
                    # top of the turn's writes.
                    $State.SessionVersion = [int]$State.SessionVersion + 1
                }
                finally { if ($null -ne $busyLock) { [System.Threading.Monitor]::Exit($busyLock) } }
            }
        }).AddArgument($moduleRoot).AddArgument($projectRoot).AddArgument($sessionId).AddArgument($Text).AddArgument($readOnly).AddArgument($State).AddArgument($agentName).AddArgument($Attachments).AddArgument([string]$State.ConfigPath).AddArgument($turnId)

    $State.TurnPowerShell = $powerShell
    $State.TurnHandle = $powerShell.BeginInvoke()
}

function Start-OcWebSse {
    param($Context, $State)

    $response = $Context.Response
    $response.StatusCode = 200
    $response.ContentType = 'text/event-stream'
    try { $response.Headers.Add('Cache-Control', 'no-cache') } catch { }
    Add-OcWebSecurityHeaders -Response $response
    $response.SendChunked = $true

    $writer = New-Object System.IO.StreamWriter($response.OutputStream, (New-Object System.Text.UTF8Encoding($false)))
    $writer.AutoFlush = $true

    # Each connection drains its own queue so two tabs (or a reconnect) never steal
    # each other's events.
    $clientId = [Guid]::NewGuid().ToString('N')
    $queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
    $State.Clients[$clientId] = $queue

    try {
        $writer.WriteLine('retry: 1000')
        $writer.WriteLine('')
        # Tell the client the stream is live so it can render immediately.
        $writer.WriteLine('data: ' + (ConvertTo-OcJson -InputObject @{ type = 'ready'; at = (Get-OcNowIso) }))
        $writer.WriteLine('')
        $pingAt = (Get-Date).AddSeconds(15)
        $deadline = (Get-Date).AddHours(4)
        $sweepAt = (Get-Date).AddSeconds(20)

        while ((Get-Date) -lt $deadline) {
            $event = $null
            if ($queue.TryDequeue([ref]$event)) {
                $json = ConvertTo-OcJson -InputObject $event
                $writer.WriteLine('data: ' + $json)
                $writer.WriteLine('')
                # Never touch Busy here: this consumer can dequeue a *previous* turn's done
                # long after a new turn started, and that used to clear the new turn's lock.
                # Busy is owned by the turn executor and by the cancel path.
                continue
            }

            Start-Sleep -Milliseconds 50

            if ((Get-Date) -gt $sweepAt) {
                Clear-OcWebRunspaces -State $State
                $sweepAt = (Get-Date).AddSeconds(20)
            }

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
        try { $removed = $null; [void]$State.Clients.TryRemove($clientId, [ref]$removed) } catch { }
        # The stream slot is NOT released here: the worker that called this owns the lease and
        # releases it in its own finally, so a request that never reached this handler still gives
        # its slot back, and one that did cannot give it back twice (T02/T03).
        try { $writer.Dispose() } catch { }
        try { $response.Close() } catch { }
    }
}

function ConvertTo-OcWebNonNegativeInt {
    param($Value)
    if ($null -eq $Value -or $Value -is [bool] -or $Value -is [System.Collections.IDictionary] -or $Value -is [array]) { return $null }
    if ($Value -is [decimal]) {
        if ($Value -lt 0 -or $Value -gt [int]::MaxValue -or [decimal]::Truncate($Value) -ne $Value) { return $null }
        return [int]$Value
    }
    if ($Value -is [double] -or $Value -is [single]) {
        $number = [double]$Value
        if ([double]::IsNaN($number) -or [double]::IsInfinity($number) -or $number -lt 0 -or $number -gt [int]::MaxValue -or [Math]::Floor($number) -ne $number) { return $null }
        return [int]$number
    }
    if ($Value -isnot [string] -and $Value -isnot [byte] -and $Value -isnot [sbyte] -and $Value -isnot [int16] -and $Value -isnot [uint16] -and $Value -isnot [int32] -and $Value -isnot [uint32] -and $Value -isnot [int64] -and $Value -isnot [uint64]) { return $null }
    $digits = ([string]$Value).Trim()
    if ($digits -notmatch '^[0-9]+$') { return $null }
    $parsed = 0
    if (-not [int]::TryParse($digits, [Globalization.NumberStyles]::None, [Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) { return $null }
    return $parsed
}

function Complete-OcWebPendingEntry {
    # Every writer shares the entry's CLR SyncRoot. The first completed answer/decision is final.
    param($Entry, [ValidateSet('answers','decision')][string]$Field, $Value, [ValidateSet('answered','cancelled')][string]$Status)
    if ($null -eq $Entry) { return $false }
    [Threading.Monitor]::Enter($Entry.SyncRoot)
    try {
        if ([string]$Entry.status -ne 'pending') { return $false }
        $Entry[$Field] = $Value
        $Entry.status = $Status
        return $true
    }
    finally { [Threading.Monitor]::Exit($Entry.SyncRoot) }
}

function Get-OcWebPendingSnapshot {
    param($Entry)
    if ($null -eq $Entry) { return $null }
    [Threading.Monitor]::Enter($Entry.SyncRoot)
    try { return @{ status = $Entry.status; answers = $Entry.answers; decision = $Entry.decision } }
    finally { [Threading.Monitor]::Exit($Entry.SyncRoot) }
}

function Remove-OcWebExpiredEntry {
    param($Entries, [string]$Id, $Entry)
    if ($null -eq $Entry) { return $false }
    [Threading.Monitor]::Enter($Entry.SyncRoot)
    try {
        if ([string]$Entry.status -ne 'pending') { return $false }
        $Entry.status = 'expired'
        [void]$Entries.Remove($Id)
        return $true
    }
    finally { [Threading.Monitor]::Exit($Entry.SyncRoot) }
}

function Invoke-OcWebRequest {
    param($Context, $State)

    $rejection = Test-OcWebLocalRequest -Context $Context -Port ([int]$State.Port) -State $State
    if ($rejection) {
        Write-OcLog -Level 'WARN' -Message ("web request refused: " + $rejection + " (" + [string]$Context.Request.Url.AbsolutePath + ")")
        Send-OcWebResponse -Context $Context -StatusCode 403 -ContentType 'text/plain; charset=utf-8' -Body ('forbidden: ' + $rejection)
        return
    }

    $path = $Context.Request.Url.AbsolutePath
    $method = $Context.Request.HttpMethod

    # The body is read and validated once, here, before any route runs: every POST route used to call
    # Read-OcWebJsonBody itself and had to remember to check $body.__error, so a malformed or non-object
    # body reached the routes that never checked (see Read-OcWebJsonBody). This runs after the local
    # origin/content-type gate above, so a cross-site request is still refused before anything is read.
    $parsedRequestBody = $null
    if ($method -eq 'POST') {
        try { $parsedRequestBody = Read-OcWebJsonBody -Context $Context }
        catch {
            Send-OcWebJson -Context $Context -StatusCode 400 -Object @{ error = 'Could not read request body.' }
            return
        }
        if ($parsedRequestBody -isnot [System.Collections.IDictionary] -or $parsedRequestBody.Contains('__error')) {
            $status = 400
            $errorText = 'Request body must be a JSON object.'
            if ($parsedRequestBody -is [System.Collections.IDictionary] -and $parsedRequestBody.Contains('__error')) {
                $errorText = [string]$parsedRequestBody['__error']
                if ($errorText -eq 'request body too large') { $status = 413 }
                elseif ($errorText -eq 'request body read timed out') { $status = 408 }
            }
            Send-OcWebJson -Context $Context -StatusCode $status -Object @{ error = $errorText }
            return
        }
        $versionedPaths = @('/api/command', '/api/session/new', '/api/session/open', '/api/session/rename', '/api/session/delete', '/api/session/rewind', '/api/model', '/api/agent')
        if ($path -in $versionedPaths -and $parsedRequestBody.Contains('version')) {
            $validVersion = ConvertTo-OcWebNonNegativeInt -Value $parsedRequestBody['version']
            if ($null -eq $validVersion) {
                Send-OcWebJson -Context $Context -StatusCode 400 -Object @{ error = 'version must be a non-negative integer when supplied.' }
                return
            }
            $parsedRequestBody['version'] = $validVersion
        }
    }

    if ($method -eq 'GET' -and $path -eq '/api/stream') {
        Start-OcWebSse -Context $Context -State $State
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/state') {
        Send-OcWebJson -Context $Context -Object (Get-OcWebState -State $State)
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/session/current') {
        $session = $script:Session
        # model/contextLimit let a turn that predates per-turn usage (an older session) still
        # show more than a bare token count.
        $stateContextLimit = 0
        $stateModel = ''
        if ($session) { $stateModel = [string]$session.model }
        try {
            $resolved = Get-OcCurrentModel -AgentName $State.AgentName
            if (-not $stateModel) { $stateModel = [string]$resolved.display }
            $stateContextLimit = [int]$resolved.context
        }
        catch { }
        $payload = @{
            ok           = $true
            turns        = @(Get-OcWebTurns -Session $session)
            model        = $stateModel
            contextLimit = $stateContextLimit
            usage        = $(if ($session) { @{ input = [int]$session.usage.input; output = [int]$session.usage.output; cacheRead = [int]$session.usage.cacheRead; cacheWrite = [int]$session.usage.cacheWrite; promptTokens = [int]$session.usage.promptTokens } } else { $null })
        }
        Send-OcWebJson -Context $Context -Object $payload
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/product/download') {
        try {
            $id = [string]$Context.Request.QueryString['id']
            $format = [string]$Context.Request.QueryString['format']
            if ($format -notin @('json','md')) { throw 'Only JSON/Markdown downloads are supported.' }
            [void](Read-OcProductObject -Kind 'deliveries' -Id $id)
            $file = Get-OcProductFile -Kind 'deliveries' -Id $id
            if ($format -eq 'md') { $file = [IO.Path]::ChangeExtension($file,'.md') }
            if (-not (Test-OcPathWithin -Path $file -Root (Get-OcDataDir))) { throw 'Artifact escaped its data root.' }
            if ((Get-Item -LiteralPath $file).Length -gt 8MB) { throw 'Artifact is too large.' }
            $bytes = Read-OcBoundedFileBytes -Path $file -MaxBytes 8MB
            $Context.Response.Headers['Content-Disposition'] = 'attachment; filename="topt-' + $id + '.' + $format + '"'
            Send-OcWebBytes -Context $Context -StatusCode 200 -ContentType 'application/octet-stream' -Bytes $bytes
        } catch { Send-OcWebJson -Context $Context -StatusCode 400 -Object @{error='Artifact unavailable or not allowed.'} }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/commands') {
        Send-OcWebJson -Context $Context -Object @{ commands = @(Get-OcWebCommands); tools = @(Get-OcToolNames) }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/command') {
        $body = $parsedRequestBody
        $name = [string]$body.name
        $arguments = [string]$body.args
        if (-not $name) {
            Send-OcWebJson -Context $Context -Object @{ error = 'name is required' } -StatusCode 400
            return
        }
        # Commands that change the session (compact/undo) pass through the same coordinator
        # as the session endpoints: they must not run under a running turn.
        $mutating = (([string]$name).Trim().TrimStart('/').ToLowerInvariant() -in @('compact', 'undo', 'propose', 'apply', 'verify', 'deliver', 'checkpoint', 'budget', 'preset', 'index', 'knowledge'))
        if (([string]$name).Trim().TrimStart('/').ToLowerInvariant() -eq 'budget' -and [string]::IsNullOrWhiteSpace($arguments)) { $mutating = $false }
        if ($mutating) {
            $version = -1
            if ($null -ne $body.version) { $version = [int]$body.version }
            $change = Invoke-OcWebSessionChange -State $State -Version $version -Action {
                Invoke-OcWebCommand -State $State -Name $name -Arguments $arguments
            }
            if (-not $change.ok) {
                Send-OcWebJson -Context $Context -Object @{ error = $change.error } -StatusCode ([int]$change.statusCode)
                return
            }
            $result = $change.payload
            if (-not $result.ok) { Send-OcWebJson -Context $Context -Object $result -StatusCode 400 }
            else { Send-OcWebJson -Context $Context -Object $result }
            return
        }
        try {
            $result = Invoke-OcWebCommand -State $State -Name $name -Arguments $arguments
            if (-not $result.ok) {
                Send-OcWebJson -Context $Context -Object $result -StatusCode 400
            }
            else {
                Send-OcWebJson -Context $Context -Object $result
            }
        }
        catch {
            Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400
        }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/files') {
        $query = [string]$Context.Request.QueryString['query']
        $limit = 40
        $needle = ''
        if ($query) { $needle = $query.ToLowerInvariant() }
        $items = @()
        try {
            $projectRoot = Get-OcProjectRoot
            foreach ($file in @(Get-OcProjectFiles -Root $projectRoot)) {
                if (-not (Test-OcFileWithinRoot -Path $file.FullName -Root $projectRoot)) { continue }
                $relative = (ConvertTo-OcRelativePath -Path $file.FullName) -replace '\\', '/'
                if ($needle -and -not ($relative.ToLowerInvariant().Contains($needle))) { continue }
                $items += @{ path = $relative; size = [long]$file.Length }
                if ($items.Count -ge $limit) { break }
            }
        }
        catch { }
        Send-OcWebJson -Context $Context -Object @{ items = $items }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/files/list') {
        $dir = [string]$Context.Request.QueryString['dir']
        try { Send-OcWebJson -Context $Context -Object (Get-OcWebFileListing -Dir $dir) }
        catch { Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400 }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/files/open') {
        $body = $parsedRequestBody
        $rel = [string]$body.path
        try {
            $root = Get-OcProjectRoot
            $full = Resolve-OcPath -Path $rel -Base $root
            if (-not (Test-OcPathWithin -Path $full -Root $root)) { throw 'That path is outside the workspace.' }
            if (-not (Test-Path -LiteralPath $full)) { throw 'File not found.' }
            if (Test-Path -LiteralPath $full -PathType Container) { throw 'That is a folder, not a file.' }
            if (-not (Test-OcFileWithinRoot -Path $full -Root $root)) { throw 'That file resolves outside the workspace or its links could not be verified.' }
            if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
                throw 'Opening files with the desktop default is supported on Windows only.'
            }
            # The shell's default action for the file - the same as a double-click in
            # Explorer, so an associated viewer/editor opens. Confined to the workspace above.
            Start-Process -FilePath $full -ErrorAction Stop
            Send-OcWebJson -Context $Context -Object @{ ok = $true; path = $rel }
        }
        catch { Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400 }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/chat') {
        # Requests run in separate runspaces, so the busy check and the start must be
        # atomic or two simultaneous messages both begin a turn on the same session.
        $lockTaken = $false
        try {
            [System.Threading.Monitor]::TryEnter($State.BusyLock, 0, [ref]$lockTaken) | Out-Null
            if (-not $lockTaken) {
                Send-OcWebJson -Context $Context -Object @{ error = 'busy' } -StatusCode 409
                return
            }
            if ($State.Busy) {
                Send-OcWebJson -Context $Context -Object @{ error = 'busy' } -StatusCode 409
                return
            }

            $body = $parsedRequestBody
            $text = [string]$body.text

            $attachments = @()
            foreach ($image in @($body.images)) {
                if ($null -eq $image) { continue }
                $data = [string]$image.data
                if (-not $data) { continue }
                $mediaType = [string]$image.mediaType
                if ($data -match '^data:(?<mime>[^;]+);base64,(?<payload>[\s\S]*)$') {
                    $data = $Matches['payload']
                    if (-not $mediaType) { $mediaType = $Matches['mime'] }
                }
                if (-not $mediaType) { $mediaType = 'image/png' }
                $attachments += @{
                    type      = 'image'
                    mediaType = $mediaType
                    data      = $data
                    name      = [string]$image.name
                }
            }

            if ([string]::IsNullOrWhiteSpace($text) -and $attachments.Count -eq 0) {
                Send-OcWebJson -Context $Context -Object @{ error = 'text is required' } -StatusCode 400
                return
            }

            Start-OcWebTurn -State $State -Text $text -Attachments $attachments
            Publish-OcWebEvent -State $State -Event @{ type = 'state'; at = (Get-OcNowIso) }
            # The id of the turn that was just accepted travels back with the response, so the
            # browser can pin a Stop to it immediately instead of waiting for the first event
            # of the turn (a Stop clicked during setup used to name the previous turn).
            Send-OcWebJson -Context $Context -Object @{ ok = $true; turnId = [string]$State.TurnId }
        }
        finally {
            if ($lockTaken) { [System.Threading.Monitor]::Exit($State.BusyLock) }
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/question') {
        $body = $parsedRequestBody
        $id = [string]$body.id
        if (-not $id) {
            Send-OcWebJson -Context $Context -Object @{ error = 'id is required' } -StatusCode 400
            return
        }
        if (-not $State.Questions.ContainsKey($id)) {
            Send-OcWebJson -Context $Context -Object @{ error = 'unknown or expired question' } -StatusCode 404
            return
        }

        $entry = $State.Questions[$id]
        if ($body.cancelled) {
            if (-not (Complete-OcWebPendingEntry -Entry $entry -Field answers -Value $null -Status cancelled)) {
                Send-OcWebJson -Context $Context -StatusCode 409 -Object @{ error = 'Question is already resolved.' }
                return
            }
            Send-OcWebJson -Context $Context -Object @{ ok = $true; cancelled = $true }
            return
        }

        $answers = @()
        foreach ($item in @($body.answers)) {
            $selected = @()
            foreach ($value in @(Get-OcQuestionField -Object $item -Names @('selected') -Default @())) {
                if ($null -eq $value) { continue }
                $position = 0
                if ([int]::TryParse([string]$value, [ref]$position)) { $selected += $position }
                elseif ([string]$value) { $selected += [string]$value }
            }
            $answers += @{
                selected = @($selected)
                text     = ([string](Get-OcQuestionField -Object $item -Names @('text', 'answer') -Default '')).Trim()
            }
        }

        # Answers first, then the status flip, so the waiting turn never reads a half answer.
        if (-not (Complete-OcWebPendingEntry -Entry $entry -Field answers -Value $answers -Status answered)) {
            Send-OcWebJson -Context $Context -StatusCode 409 -Object @{ error = 'Question is already resolved.' }
            return
        }
        Send-OcWebJson -Context $Context -Object @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/permission') {
        $body = $parsedRequestBody
        $id = [string]$body.id
        if (-not $id -or -not $State.Permissions.ContainsKey($id)) {
            Send-OcWebJson -Context $Context -Object @{ error = 'unknown or expired permission request' } -StatusCode 404
            return
        }
        $decisionText = ([string]$body.decision).Trim().ToLowerInvariant()
        if ($decisionText -notin @('allow', 'always', 'deny')) {
            Send-OcWebJson -Context $Context -Object @{ error = 'decision must be allow, always or deny' } -StatusCode 400
            return
        }

        $entry = $State.Permissions[$id]
        if ($body.command -and [string]$entry.request.tool -ne 'bash') {
            Send-OcWebJson -Context $Context -StatusCode 400 -Object @{ error = 'Only the builtin bash tool supports command editing.' }
            return
        }
        # Write the decision before flipping the status, so the waiting turn never
        # reads a half filled entry.
        $decision = @{
            allowed       = ($decisionText -ne 'deny')
            always        = ($decisionText -eq 'always')
            editedCommand = $(if ($body.command) { [string]$body.command } else { $null })
        }
        if (-not (Complete-OcWebPendingEntry -Entry $entry -Field decision -Value $decision -Status answered)) {
            Send-OcWebJson -Context $Context -StatusCode 409 -Object @{ error = 'Permission request is already resolved.' }
            return
        }
        Send-OcWebJson -Context $Context -Object @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/cancel') {
        $body = $parsedRequestBody
        $requestedTurn = ''
        if ($body) { $requestedTurn = [string]$body.turnId }
        # A cancel that names a different turn is a stale request (the browser may have a
        # page open from the previous turn): answering it must not disturb what runs now.
        if ($requestedTurn -and [string]$State.TurnId -and $requestedTurn -ne [string]$State.TurnId) {
            Send-OcWebJson -Context $Context -Object @{ error = 'that turn is not running'; ok = $false } -StatusCode 409
            return
        }
        $result = Invoke-OcWebCancelTurn -State $State -RequestedTurn $requestedTurn
        Send-OcWebJson -Context $Context -Object @{ ok = [bool]$result.ok; turnId = [string]$result.turnId } -StatusCode ([int]$result.statusCode)
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/session/new') {
        $body = $parsedRequestBody
        $version = -1
        if ($null -ne $body.version) { $version = [int]$body.version }
        $change = Invoke-OcWebSessionChange -State $State -Version $version -Action {
            $session = New-OcSession -ProjectRoot (Get-OcProjectRoot) -Model $script:Config.model -Agent $script:CurrentAgent
            $sessionPath = Get-OcSessionPath -ProjectRoot (Get-OcProjectRoot) -Id $session.id
            Set-OcSession -Session $session -Path $sessionPath
            Save-OcSession
            $State.SessionId = $session.id
            Publish-OcWebEvent -State $State -Event @{ type = 'state'; at = (Get-OcNowIso) }
            @{ id = $session.id }
        }
        if (-not $change.ok) { Send-OcWebJson -Context $Context -Object @{ error = $change.error } -StatusCode ([int]$change.statusCode); return }
        Send-OcWebJson -Context $Context -Object @{ ok = $true; id = [string]$change.payload.id }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/session/open') {
        $body = $parsedRequestBody
        $id = [string]$body.id
        if (-not $id) {
            Send-OcWebJson -Context $Context -Object @{ error = 'id is required' } -StatusCode 400
            return
        }
        $version = -1
        if ($null -ne $body.version) { $version = [int]$body.version }
        $change = Invoke-OcWebSessionChange -State $State -Version $version -Action {
            $file = Find-OcSessionFile -ProjectRoot (Get-OcProjectRoot) -IdPrefix $id
            $session = Open-OcSessionFile -Path $file
            $State.SessionId = $session.id
            $State.AgentName = $session.agent
            Publish-OcWebEvent -State $State -Event @{ type = 'state'; at = (Get-OcNowIso) }
            @{
                id    = $session.id
                title = $session.title
                model = $session.model
                agent = $session.agent
                turns = @(Get-OcWebTurns -Session $session)
                usage = @{ input = [int]$session.usage.input; output = [int]$session.usage.output; cacheRead = [int]$session.usage.cacheRead; cacheWrite = [int]$session.usage.cacheWrite }
            }
        }
        if (-not $change.ok) { Send-OcWebJson -Context $Context -Object @{ error = $change.error } -StatusCode ([int]$change.statusCode); return }
        $payload = $change.payload
        Send-OcWebJson -Context $Context -Object @{
            ok    = $true
            id    = [string]$payload.id
            title = [string]$payload.title
            model = [string]$payload.model
            agent = [string]$payload.agent
            turns = $payload.turns
            usage = $payload.usage
        }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/sessions') {
        $query = [string]$Context.Request.QueryString['query']
        $needle = ''
        if ($query) { $needle = $query.ToLowerInvariant() }
        $list = @()
        foreach ($item in @(Get-OcSessionList -ProjectRoot (Get-OcProjectRoot))) {
            $title = [string]$item.title
            if ($needle -and -not (($title + ' ' + [string]$item.id).ToLowerInvariant().Contains($needle))) { continue }
            $list += @{
                id        = [string]$item.id
                title     = $title
                updatedAt = [string]$item.updated
                messages  = [int]$item.messages
                model     = [string]$item.model
                agent     = [string]$item.agent
            }
            if ($list.Count -ge 100) { break }
        }
        Send-OcWebJson -Context $Context -Object @{ items = $list }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/session/rename') {
        $body = $parsedRequestBody
        $id = [string]$body.id
        $title = [string]$body.title
        if (-not $id) {
            Send-OcWebJson -Context $Context -Object @{ error = 'id is required' } -StatusCode 400
            return
        }
        $version = -1
        if ($null -ne $body.version) { $version = [int]$body.version }
        try {
            $change = Invoke-OcWebSessionChange -State $State -Version $version -Action {
                # Re-read inside the lock and update the title atomically: never save a whole
                # stale snapshot over the session a running turn has been writing.
                $file = Find-OcSessionFile -ProjectRoot (Get-OcProjectRoot) -IdPrefix $id
                $data = Read-OcJsonFile -Path $file
                $data.title = $title
                $data.updatedAt = Get-OcNowIso
                Write-OcTextFileAtomic -Path $file -Text ((ConvertTo-OcJson -InputObject $data -Pretty) + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false
                if ($script:Session -and ([string]$script:Session.id).StartsWith($id)) { $script:Session.title = $title }
                Publish-OcWebEvent -State $State -Event @{ type = 'state'; at = (Get-OcNowIso) }
                @{ id = [string]$data.id; title = $title }
            }
            if (-not $change.ok) { Send-OcWebJson -Context $Context -Object @{ error = $change.error } -StatusCode ([int]$change.statusCode); return }
            Send-OcWebJson -Context $Context -Object @{ ok = $true; id = [string]$change.payload.id; title = [string]$change.payload.title }
        }
        catch {
            Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/session/delete') {
        $body = $parsedRequestBody
        $id = [string]$body.id
        if (-not $id) {
            Send-OcWebJson -Context $Context -Object @{ error = 'id is required' } -StatusCode 400
            return
        }
        $version = -1
        if ($null -ne $body.version) { $version = [int]$body.version }
        try {
            $change = Invoke-OcWebSessionChange -State $State -Version $version -Action {
                $file = Find-OcSessionFile -ProjectRoot (Get-OcProjectRoot) -IdPrefix $id
                $wasCurrent = ($script:Session -and ([string]$script:Session.id).StartsWith($id))
                Remove-Item -LiteralPath $file -Force
                if ($wasCurrent) {
                    $session = New-OcSession -ProjectRoot (Get-OcProjectRoot) -Model $script:Config.model -Agent $script:CurrentAgent
                    $sessionPath = Get-OcSessionPath -ProjectRoot (Get-OcProjectRoot) -Id $session.id
                    Set-OcSession -Session $session -Path $sessionPath
                    Save-OcSession
                    $State.SessionId = $session.id
                }
                Publish-OcWebEvent -State $State -Event @{ type = 'state'; at = (Get-OcNowIso) }
                @{}
            }
            if (-not $change.ok) { Send-OcWebJson -Context $Context -Object @{ error = $change.error } -StatusCode ([int]$change.statusCode); return }
            Send-OcWebJson -Context $Context -Object @{ ok = $true }
        }
        catch {
            Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/session/rewind') {
        $body = $parsedRequestBody
        # keepUserTurns has to be present and be a non-negative integer. It used to default to 0, and 0
        # means "keep no turn at all" - so a body of `{}`, or one whose field name was mistyped,
        # answered 200 {"remaining":0,"removed":"u1","ok":true} and discarded the whole conversation.
        # A value that is not an integer used to throw straight out of this function, which leaves the
        # response unwritten.
        $keep = ConvertTo-OcWebNonNegativeInt -Value $body.keepUserTurns
        if ($null -eq $keep) {
            Send-OcWebJson -Context $Context -StatusCode 400 -Object @{ error = 'keepUserTurns is required and must be a non-negative integer.' }
            return
        }
        if (-not $script:Session) {
            Send-OcWebJson -Context $Context -Object @{ error = 'no session' } -StatusCode 400
            return
        }
        $version = -1
        if ($null -ne $body.version) {
            try { $version = [int]$body.version } catch { $version = -1 }
        }
        $change = Invoke-OcWebSessionChange -State $State -Version $version -Action {
            # Re-read the session under the lock (Remove-OcSessionTurns does): this runspace's
            # $script:Session is a snapshot, and saving it whole after a rewind would drop a
            # rename (or any other change) written since it was loaded.
            $sessionId = [string]$State.SessionId
            if (-not $sessionId) { return @{ removed = ''; remaining = 0 } }
            $rewound = Remove-OcSessionTurns -ProjectRoot (Get-OcProjectRoot) -SessionId $sessionId -KeepUserTurns $keep
            if ($script:Session -and (Split-Path -Leaf $rewound.path) -eq "$([string]$script:Session.id).json") {
                $script:Session.messages = @($rewound.messages)
            }
            @{ removed = $rewound.removed; remaining = $rewound.remaining }
        }
        if (-not $change.ok) { Send-OcWebJson -Context $Context -Object @{ error = $change.error } -StatusCode ([int]$change.statusCode); return }
        $payload = $change.payload
        Send-OcWebJson -Context $Context -Object @{ ok = $true; removed = [string]$payload.removed; remaining = [int]$payload.remaining }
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
        catch {
            Write-OcLogOnce -Key 'web-settings-models' -Message "web settings: model list failed: $($_.Exception.Message)"
        }

        $agents = @()
        if ($config.agents) { $agents = @((Get-OcDictionaryKeys -Dictionary $config.agents) | Sort-Object) }

        $currentModel = $null
        try { $currentModel = (Get-OcCurrentModel -AgentName $State.AgentName).display } catch { }

        # The reasoning-effort choices come from the tunable schema so the general tab, the
        # advanced form and the CLI can never drift apart.
        $reasoningEffort = 'default'
        if ($config.options.reasoningEffort) { $reasoningEffort = [string]$config.options.reasoningEffort }
        $reasoningOptions = @()
        foreach ($entry in @(Get-OcTunableOptionSchema)) {
            if ($entry.key -eq 'reasoningEffort') { $reasoningOptions = @($entry.options) }
        }

        Send-OcWebJson -Context $Context -Object @{
            model            = $currentModel
            reasoningEffort  = $reasoningEffort
            reasoningOptions = $reasoningOptions
            language         = (Get-OcLanguage)
            hasLanguage      = (Get-OcWebLanguageExplicit)
            theme            = $config.ui.theme
            version          = (Get-OcVersion)
            agent            = $State.AgentName
            agents           = $agents
            models           = $models
            readOnly         = [bool]$State.ReadOnly
            output           = @{
                chars = [int]$config.options.maxToolOutput
                lines = [int]$config.options.maxToolOutputLines
            }
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/models/refresh') {
        # Discovery costs one network round-trip per provider, so it is its own endpoint: the
        # settings panel paints the configured list first and then calls this to widen it.
        # A provider that cannot be reached is logged and skipped; the others still answer.
        $config = Get-OcConfig
        $partialIds = @()
        foreach ($id in @((Get-OcDictionaryKeys -Dictionary $config.providers))) {
            $provider = $config.providers[$id]
            if (-not (Test-OcProviderAvailable -Provider $provider)) { continue }
            try {
                [void](Update-OcProviderModels -ProviderId $id)
                # A discovery that stopped at its page cap is reported rather than silently
                # presented as the whole list (B19).
                if ($provider.type -eq 'databricks' -and (Test-OcDatabricksModelsPartial -Provider $provider)) { $partialIds += $id }
            }
            catch { Write-OcLogOnce -Key "web-models-refresh:$id" -Message "web models: '$id' refresh failed: $($_.Exception.Message)" }
        }

        $models = @()
        try {
            foreach ($item in @(Get-OcAvailableModels)) {
                $models += @{ display = $item.display; name = $item.name; context = $item.context }
            }
        }
        catch {
            Write-OcLogOnce -Key 'web-models-refresh-list' -Message "web models: listing failed: $($_.Exception.Message)"
        }

        $currentModel = $null
        try { $currentModel = (Get-OcCurrentModel -AgentName $State.AgentName).display } catch { }

        Send-OcWebJson -Context $Context -Object @{ ok = $true; model = $currentModel; models = $models; partialIds = $partialIds }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/model') {
        $body = $parsedRequestBody
        $reference = [string]$body.model
        if (-not $reference) {
            Send-OcWebJson -Context $Context -Object @{ error = 'model is required' } -StatusCode 400
            return
        }
        $version = -1
        if ($null -ne $body.version) { $version = [int]$body.version }
        try {
            $change = Invoke-OcWebSessionChange -State $State -Version $version -Action {
                $model = Resolve-OcModel -Reference $reference
                $script:Config.model = $model.display
                [void](Save-OcUserConfig -Patch @{ model = $model.display })
                # Re-read the session under the lock and patch only the model. This runspace's
                # $script:Session is a snapshot that can predate a rename (or anything else
                # written meanwhile), and saving it whole would write that snapshot back over
                # the file - a lost update. Only the one field this request owns is written.
                $sessionId = [string]$State.SessionId
                if ($sessionId) {
                    try {
                        $sessionPath = Set-OcSessionModel -ProjectRoot (Get-OcProjectRoot) -SessionId $sessionId -Model $model.display
                        if ($script:Session -and (Split-Path -Leaf $sessionPath) -eq "$([string]$script:Session.id).json") { $script:Session.model = $model.display }
                    }
                    catch {
                        Write-OcLogOnce -Key 'web-model-session' -Message "web model: session not updated: $($_.Exception.Message)"
                    }
                }
                @{ model = $model.display }
            }
            if (-not $change.ok) { Send-OcWebJson -Context $Context -Object @{ error = $change.error } -StatusCode ([int]$change.statusCode); return }
            Send-OcWebJson -Context $Context -Object @{ ok = $true; model = [string]$change.payload.model }
        }
        catch {
            Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 400
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/agent') {
        $body = $parsedRequestBody
        $agent = [string]$body.agent
        $config = Get-OcConfig
        if (-not $agent -or -not $config.agents.ContainsKey($agent)) {
            Send-OcWebJson -Context $Context -Object @{ error = 'unknown agent' } -StatusCode 400
            return
        }
        $version = -1
        if ($null -ne $body.version) { $version = [int]$body.version }
        $change = Invoke-OcWebSessionChange -State $State -Version $version -Action {
            $State.AgentName = $agent
            @{ agent = $agent }
        }
        if (-not $change.ok) { Send-OcWebJson -Context $Context -Object @{ error = $change.error } -StatusCode ([int]$change.statusCode); return }
        Send-OcWebJson -Context $Context -Object @{ ok = $true; agent = [string]$change.payload.agent }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/language') {
        $body = $parsedRequestBody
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

    if ($method -eq 'POST' -and $path -eq '/api/theme') {
        $body = $parsedRequestBody
        $theme = [string]$body.theme
        if ($theme -ne 'dark' -and $theme -ne 'light') {
            Send-OcWebJson -Context $Context -Object @{ error = 'theme must be dark or light' } -StatusCode 400
            return
        }
        $config = Get-OcConfig
        $config.ui.theme = $theme
        [void](Save-OcUserConfig -Patch @{ ui = @{ theme = $theme } })
        Publish-OcWebEvent -State $State -Event @{ type = 'state'; at = (Get-OcNowIso) }
        Send-OcWebJson -Context $Context -Object @{ ok = $true; theme = $theme }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/options') {
        Send-OcWebJson -Context $Context -Object @{
            schema    = @(Get-OcTunableOptionSchema)
            values    = (Get-OcTunableOptionValues)
            secretSet = (Get-OcTunableOptionSecretSet)
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/options') {
        $body = $parsedRequestBody

        # Accept either {"values": {...}} or a flat {"maxSteps": 10, ...} body.
        $incoming = @{}
        if ($body.values -is [System.Collections.IDictionary]) {
            foreach ($key in (Get-OcDictionaryKeys -Dictionary $body.values)) { $incoming[[string]$key] = $body.values[$key] }
        }
        else {
            foreach ($key in (Get-OcDictionaryKeys -Dictionary $body)) { $incoming[[string]$key] = $body[$key] }
        }

        $applied = @{}
        $errors = @()
        $secretKeys = @{}
        foreach ($entry in @(Get-OcTunableOptionSchema)) {
            if ($entry.type -eq 'secret') { $secretKeys[$entry.key] = $true }
        }
        foreach ($key in (Get-OcDictionaryKeys -Dictionary $incoming)) {
            $name = [string]$key
            # An empty secret field means "leave it unchanged", not "clear it".
            if ($secretKeys.ContainsKey($name) -and [string]::IsNullOrWhiteSpace([string]$incoming[$key])) { continue }
            $result = Set-OcTunableOption -Key $name -Value $incoming[$key]
            if ($result.ok) { $applied[$name] = $result.value }
            else { $errors += [string]$result.error }
        }

        if ($errors.Count -gt 0) {
            Send-OcWebJson -Context $Context -Object @{ error = ($errors -join '; '); applied = $applied } -StatusCode 400
            return
        }

        Publish-OcWebEvent -State $State -Event @{ type = 'state'; at = (Get-OcNowIso) }
        Send-OcWebJson -Context $Context -Object @{
            ok        = $true
            applied   = $applied
            values    = (Get-OcTunableOptionValues)
            secretSet = (Get-OcTunableOptionSecretSet)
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
                    foreach ($key in (Get-OcDictionaryKeys -Dictionary $memory)) { $copy[$key] = $memory[$key] }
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
        $body = $parsedRequestBody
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
        $body = $parsedRequestBody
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

    if ($method -eq 'GET' -and $path -eq '/api/workspace') {
        $items = Get-OcWebWorkspaceItems -State $State
        Send-OcWebJson -Context $Context -Object @{
            current  = [string]$State.Project
            items    = $items
            markdown = (Format-OcWebWorkspaceList -Items $items)
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/workspace/switch') {
        if ($State.ReadOnly) {
            Send-OcWebJson -Context $Context -Object @{ error = 'Workspace switching is not available in read-only mode.' } -StatusCode 403
            return
        }
        if ($State.Busy) {
            Send-OcWebJson -Context $Context -Object @{ error = 'busy' } -StatusCode 409
            return
        }
        $body = $parsedRequestBody
        $reference = [string]$body.path
        $reference = $reference.Trim().Trim('"', "'")
        if (-not $reference) {
            Send-OcWebJson -Context $Context -Object @{ error = 'path is required' } -StatusCode 400
            return
        }
        # A bare number refers to the workspace list, like the CLI.
        if ($reference -match '^\d+$') {
            $items = @(Get-OcWebWorkspaceItems -State $State)
            $index = [int]$reference - 1
            if ($index -lt 0 -or $index -ge $items.Count) {
                Send-OcWebJson -Context $Context -Object @{ error = ("Unknown workspace number " + $reference) } -StatusCode 400
                return
            }
            $reference = [string]$items[$index].path
        }
        $create = [bool]$body.create
        $result = Invoke-OcWebServerCommandSync -State $State -Command @{ kind = 'workspace-switch'; path = $reference; create = $create }
        if (-not $result.ok) {
            Send-OcWebJson -Context $Context -Object @{ error = $result.error } -StatusCode 400
            return
        }
        Send-OcWebJson -Context $Context -Object @{ ok = $true; path = $reference; message = $result.markdown }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/mcp/restart') {
        $body = $parsedRequestBody
        $name = [string]$body.name
        $config = Get-OcConfig
        if (-not $name -or -not $config.mcp -or -not $config.mcp.ContainsKey($name)) {
            Send-OcWebJson -Context $Context -Object @{ error = ("Unknown MCP server '" + $name + "'.") } -StatusCode 400
            return
        }
        $result = Invoke-OcWebServerCommandSync -State $State -Command @{ kind = 'mcp-restart'; name = $name }
        if (-not $result.ok) {
            Send-OcWebJson -Context $Context -Object @{ error = $result.error } -StatusCode 500
            return
        }
        Send-OcWebJson -Context $Context -Object @{ ok = $true; name = $name; message = $result.markdown }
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
        # The listener port is part of the allowed Host and Origin values.
        Port           = [int]$Port
        # The turn and API workers run in their own runspaces, so the explicit -Config
        # file has to travel with them: re-discovering configuration would silently lose
        # a gateway or policy file that is not in the standard locations.
        ConfigPath     = $(if ($script:AppOptions -and $script:AppOptions.Config) { [string]$script:AppOptions.Config } else { '' })
        ReadOnly       = [bool]$script:PermissionOptions.ReadOnly
        # A web turn runs in its own runspace, so it cannot see this runspace's MCP
        # child processes. It records their ids here and they are reaped when the
        # turn runspace goes away (a cancelled turn never runs its finally block).
        McpProcessIds  = @()
        # -Yes keeps its meaning in the web UI; without it, and with the permission
        # prompt setting on, tools ask through a card instead (see ui.webPermissionPrompt).
        Yes            = [bool]$script:PermissionOptions.Yes
        # One queue per SSE connection; Publish-OcWebEvent fans events out to them.
        Clients        = New-Object 'System.Collections.Concurrent.ConcurrentDictionary[string,object]'
        # Actions that must run in the server runspace (MCP restart, workspace switch).
        ServerCommands = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
        # Live SSE connections. Counted separately from the general worker list so a long lived
        # stream cannot occupy the whole request budget (R15).
        SseCount       = 0
        Busy           = $false
        BusyLock       = New-Object object
        # Bumped by every session change; a client that sends a stale version is refused.
        SessionVersion = 0
        ContextSnapshot = $null
        PendingLock    = New-Object object
        SessionLock    = New-Object object
        Pending        = New-Object System.Collections.ArrayList
        TurnPowerShell = $null
        TurnHandle     = $null
        Mcp            = @()
        # Pending question rounds: the turn waits here until the browser answers.
        Questions      = [hashtable]::Synchronized(@{})
        Question       = $null
        # Pending permission prompts (same shape, answered by POST /api/permission).
        Permissions    = [hashtable]::Synchronized(@{})
        Permission     = $null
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

    # Accept asynchronously and wait in short slices: queued server commands
    # (MCP restart, workspace switch) must run promptly instead of only when the
    # next request happens to arrive while the loop is blocked in an accept.
    $acceptWaitMs = 250
    $accept = $listener.GetContextAsync()

    Write-OcBlankLine
    Write-OcSuccess ("Web UI: http://127.0.0.1:$Port/")
    Write-OcInfo 'Press Ctrl+C to stop the server.'

    $moduleRoot = $script:ModuleRoot
    if (-not $moduleRoot) { $moduleRoot = Split-Path -Parent $PSScriptRoot }

    try {
        while ($listener.IsListening) {
            # Reclaim runspaces of finished requests/turns before taking the next one.
            Clear-OcWebRunspaces -State $state

            # Run queued server-side actions (they need this runspace's MCP/root state).
            $serverCommand = $null
            while ($state.ServerCommands.TryDequeue([ref]$serverCommand)) {
                # A worker whose HTTP request already timed out marks its command expired. The
                # caller was told the action failed, so running it now would apply the side
                # effect - a workspace switch, an MCP restart - after the response was sent, and
                # a retry would then apply it a second time.
                if ($serverCommand.Result -and [bool]$serverCommand.Result.expired) {
                    try { Write-OcLog -Level 'WARN' -Message 'web: dropping a server command whose request already timed out' } catch { }
                    continue
                }
                $result = Invoke-OcWebServerCommand -State $state -Command $serverCommand
                # An API worker can attach a slot and wait on it, so the HTTP response
                # carries the real outcome instead of a queued acknowledgement.
                if ($serverCommand.Result) {
                    $serverCommand.Result.ok = [bool]$result.ok
                    $serverCommand.Result.error = [string]$result.error
                    $serverCommand.Result.markdown = [string]$result.markdown
                    try { $serverCommand.Result.Wait.Set() } catch { }
                }
                if ($result.ok) {
                    Publish-OcWebEvent -State $state -Event @{ type = 'notice'; markdown = [string]$result.markdown; kind = 'info'; at = (Get-OcNowIso) }
                }
                else {
                    Publish-OcWebEvent -State $state -Event @{ type = 'notice'; markdown = [string]$result.error; kind = 'error'; at = (Get-OcNowIso) }
                }
                Publish-OcWebEvent -State $state -Event @{ type = 'state'; at = (Get-OcNowIso) }
            }

            $context = $null
            # Wait in short slices: a Task.Wait does not allocate the lazily created
            # kernel handle that AsyncWaitHandle would, and queued server commands
            # still run within a quarter second.
            $completed = $false
            try {
                $completed = $accept.Wait($acceptWaitMs)
            }
            catch {
                break
            }
            if (-not $completed) { continue }
            try {
                $context = $accept.GetAwaiter().GetResult()
                $accept = $listener.GetContextAsync()
            }
            catch {
                break
            }

            $path = $context.Request.Url.AbsolutePath
            # Anything that is not an API call is a static asset from the Web root.
            if ($context.Request.HttpMethod -eq 'GET' -and $path -notlike '/api/*') {
                # A failing asset has to answer and close: an exception here used to be swallowed
                # with no response at all, leaving the request hanging.
                try { Send-OcWebStatic -Context $context -RelativePath $path }
                catch { try { $context.Response.StatusCode = 500 } catch { } }
                finally { try { $context.Response.Close() } catch { } }
                continue
            }

            # Admission control: every API request forks a PowerShell runspace, and the SSE stream
            # holds one for the whole life of a page, so a burst of slow requests - or simply many
            # open tabs - would exhaust threads, memory and handles. Past the ceiling the request is
            # refused instead of queued, which keeps the requests already running responsive.
            #
            # Streams are counted against their own smaller ceiling. They live for hours, so while
            # they shared one budget a handful of open pages could consume every slot and make
            # /api/chat, /api/cancel or a workspace switch answer 503 for a perfectly healthy
            # server (R15). With sseMax at 8 the remaining 24 slots always stay available to the
            # short control requests.
            $maxWorkers = 32
            $sseMax = 8
            # Only a request that can actually become a stream may hold a stream slot: a POST to the
            # same path, or a GET from a page the origin check refuses, used to reserve one and never
            # give it back, so eight of them would leave every real stream refused until a restart
            # (T02). The origin check is the same one the worker applies.
            $isStream = ($context.Request.HttpMethod -eq 'GET' -and $path -eq '/api/stream')
            if ($isStream -and (Test-OcWebLocalRequest -Context $context -Port ([int]$state.Port) -State $state)) {
                Send-OcWebForbidden -Context $context -Reason 'the request is not from a local page'
                continue
            }
            $refuseBusy = $false
            $refuseStream = $false
            # One lease for this request; $null when it can never hold a stream slot.
            $lease = $null
            $inFlight = 0
            [System.Threading.Monitor]::Enter($state.PendingLock)
            try {
                $inFlight = $state.Pending.Count
                if ($inFlight -ge $maxWorkers) { $refuseBusy = $true }
                elseif ($isStream -and [int]$state.SseCount -ge $sseMax) { $refuseStream = $true }
                elseif ($isStream) {
                    # Reserved while the lock is held: the accept loop is serialized, so no second
                    # stream can slip in between the check and the reservation.
                    $state.SseCount = [int]$state.SseCount + 1
                    $lease = New-OcWebStreamLease -State $state -Stream $true
                }
            }
            finally { [System.Threading.Monitor]::Exit($state.PendingLock) }
            if ($refuseBusy) {
                Send-OcWebBusy -Context $context -Message 'busy: too many concurrent requests'
                continue
            }
            if ($refuseStream) {
                Send-OcWebBusy -Context $context -Message 'busy: too many open streams; close a tab and retry'
                continue
            }

            # Recorded so the lease can be released on every way this request can end.
            $workerLease = $lease
            $powerShell = [powershell]::Create()
            $registered = $false
            try {
                [void]$powerShell.AddScript({
                    param($Context, $State, $ModuleRoot, $ConfigPath, $Lease)

                    try {
                        Import-Module (Join-Path $ModuleRoot 'OpenCodePS.psm1') -Force -WarningAction SilentlyContinue
                    [void](Initialize-OcConfig -Options @{ Project = $State.Project; Config = $ConfigPath; Model = $null; Agent = $null })
                    # A workspace switch from this worker has to keep the same source.
                    [void](Set-OcConfigSource -Path $ConfigPath)
                        Set-OcPermissionOptions -Options @{ Yes = [bool]$State.Yes; ReadOnly = [bool]$State.ReadOnly; NonInteractive = $true }
                        # A recorded session can be gone (deleted by another tab): fall back
                        # to a new one here, and remember it so every request does not create
                        # another blank session file. The fallback is created outside the lock
                        # (it touches disk) and published with a compare-and-set on the id this
                        # worker started from, so a session another tab switched to meanwhile
                        # is not overwritten.
                        $expectedSessionId = [string]$State.SessionId
                        $session = Initialize-OcSession -Options @{ Project = $State.Project; Session = $expectedSessionId; FallbackToNew = $true }
                        if ($session) {
                            [void](Publish-OcWebFallbackSession -State $State -ExpectedId $expectedSessionId -ActualId ([string]$session.id))
                        }
                        Invoke-OcWebRequest -Context $Context -State $State
                    }
                    catch {
                        try {
                            Send-OcWebJson -Context $Context -Object @{ error = [string]$_.Exception.Message } -StatusCode 500
                        }
                        catch {
                            try {
                                $Context.Response.StatusCode = 500
                                $Context.Response.Close()
                            }
                            catch { }
                        }
                    }
                    finally {
                        # Releases the stream slot exactly once, on every way this request can end -
                        # the SSE handler finishing, a refusal, a 500, or an exception before the
                        # stream even started (T02). The release is idempotent, so the listener and
                        # the reclaim sweep may also call it on the paths where this finally never runs.
                        Release-OcWebStreamLease -Lease $Lease
                    }
                }).AddArgument($context).AddArgument($state).AddArgument($moduleRoot).AddArgument([string]$state.ConfigPath).AddArgument($lease)
                $handle = $powerShell.BeginInvoke()
                Add-OcWebRunspace -State $state -PowerShell $powerShell -Handle $handle -Lease $lease
                $registered = $true
            }
            catch {
                # The failure is in this loop's own plumbing - create, attach, start or register -
                # so nothing inside the worker script can have cleaned it up: Clear-OcWebRunspaces
                # only reclaims entries it knows about, and an exception escaping here would end
                # the accept loop and take the whole server down with it. Dispose the runspace,
                # answer the request, and keep serving.
                if (-not $registered) {
                    # Stop before Dispose: Dispose waits for a running pipeline to finish, and
                    # the worker is executing a request.
                    try { $powerShell.Stop() } catch { }
                    try { $powerShell.Dispose() } catch { }
                }
                if ($workerLease) { Release-OcWebStreamLease -Lease $workerLease }
                try { Write-OcLog -Level 'ERROR' -Message ("web: could not start a request worker: " + $_.Exception.Message) } catch { }
                try { $context.Response.StatusCode = 500 } catch { }
                finally { try { $context.Response.Close() } catch { } }
                continue
            }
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
