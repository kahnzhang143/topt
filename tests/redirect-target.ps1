#Requires -Version 5.1
# Redirect target for the transport tests. 127.0.0.1:Port1 answers 302 to http://localhost:Port2/landing,
# which is a different origin, and localhost:Port2 records the headers it receives before answering 200.
# The two origins live in one process so a test can assert both what happened and what was never reached.
param([int]$Port1, [int]$Port2, [string]$ReadyPath, [string]$OutPath)

$ErrorActionPreference = 'Stop'
$result = @{ secondRequest = $false; headers = @{}; path = '' }
$utf8 = New-Object System.Text.UTF8Encoding($false)

$first = New-Object System.Net.HttpListener
$first.Prefixes.Add("http://127.0.0.1:$Port1/")
$second = New-Object System.Net.HttpListener
$second.Prefixes.Add("http://localhost:$Port2/")

try {
    $first.Start()
    $second.Start()
    [System.IO.File]::WriteAllText($ReadyPath, 'ok', $utf8)

    $context = $first.GetContext()
    $result['firstPath'] = $context.Request.Url.AbsolutePath
    $context.Response.StatusCode = 302
    $context.Response.Headers.Add('Location', "http://localhost:$Port2/landing")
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
