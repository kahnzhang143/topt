#Requires -Version 5.1
# Redirect target for the transport tests. 127.0.0.1:Port1 answers 302 to http://localhost:Port2/landing,
# which is a different origin, and localhost:Port2 records the headers it receives before answering 200.
# The two origins live in one process so a test can assert both what happened and what was never reached.
# Ports: Port1/Port2 are what the caller would prefer. A port derived from a process id can collide
# with a listener an earlier run has not released yet, so when binding fails the helper takes an
# OS-assigned free port instead and reports the ports it really bound in the ready file.
param([int]$Port1, [int]$Port2, [string]$ReadyPath, [string]$OutPath)

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Get-OcFreeLoopbackPort {
    # Ask the stack for an unused port, then release it: the HttpListener bind below reserves it.
    $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    try {
        $probe.Start()
        return ([System.Net.IPEndPoint]$probe.LocalEndpoint).Port
    }
    finally { $probe.Stop() }
}

$first = $null
$second = $null
$bound1 = 0
$bound2 = 0
for ($attempt = 0; $attempt -lt 20; $attempt++) {
    if ($attempt -eq 0) { $try1 = $Port1; $try2 = $Port2 }
    else { $try1 = Get-OcFreeLoopbackPort; $try2 = Get-OcFreeLoopbackPort }
    $first = New-Object System.Net.HttpListener
    $second = New-Object System.Net.HttpListener
    try {
        $first.Prefixes.Add("http://127.0.0.1:$try1/")
        $first.Start()
        $second.Prefixes.Add("http://localhost:$try2/")
        $second.Start()
        $bound1 = $try1
        $bound2 = $try2
        break
    }
    catch {
        foreach ($listener in @($first, $second)) { try { $listener.Stop() } catch { }; try { $listener.Close() } catch { } }
        $first = $null; $second = $null
    }
}

$result = @{ secondRequest = $false; headers = @{}; path = ''; port1 = $bound1; port2 = $bound2 }
if ($bound1 -eq 0) {
    [System.IO.File]::WriteAllText($OutPath, (ConvertTo-Json -Compress -Depth 5 @{ secondRequest = $false; error = 'the redirect fixture could not bind a port' }), $utf8)
    return
}

try {
    [System.IO.File]::WriteAllText($ReadyPath, (ConvertTo-Json -Compress -Depth 5 @{ ready = $true; port1 = $bound1; port2 = $bound2 }), $utf8)

    $context = $first.GetContext()
    $result['firstPath'] = $context.Request.Url.AbsolutePath
    $context.Response.StatusCode = 302
    $context.Response.Headers.Add('Location', "http://localhost:$bound2/landing")
    $context.Response.Close()

    $handle = $second.BeginGetContext($null, $null)
    if ($handle.AsyncWaitHandle.WaitOne(12000)) {
        $landing = $second.EndGetContext($handle)
        $result['secondRequest'] = $true
        $result['path'] = $landing.Request.Url.AbsolutePath
        $headers = @{}
        foreach ($name in $landing.Request.Headers.AllKeys) { $headers[$name] = $landing.Request.Headers[$name] }
        $result['headers'] = $headers
        $landing.Response.StatusCode = 200
        $bytes = [System.Text.Encoding]::UTF8.GetBytes('{"ok":true}')
        $landing.Response.ContentType = 'application/json'
        $landing.Response.OutputStream.Write($bytes, 0, $bytes.Length)
        $landing.Response.Close()
    }
}
catch { $result['error'] = $_.Exception.Message }
finally {
    foreach ($listener in @($first, $second)) {
        try { $listener.Stop() } catch { }
        try { $listener.Close() } catch { }
    }
    [System.IO.File]::WriteAllText($OutPath, ($result | ConvertTo-Json -Compress -Depth 5), $utf8)
}
