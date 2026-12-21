# Second-pass review regression tests for baseline 5989f60da318.
# Loaded after static-review-tests.ps1 so its real fake-HttpListener context helpers are available.
Run-Test 'review2: integer fields reject fractions, bools, collections and overflow' {
    foreach ($value in @(0, 1, [long]2147483647, '0', '12', 2.0, [decimal]3)) {
        Assert-True ($null -ne (ConvertTo-OcWebNonNegativeInt -Value $value)) ('valid integer: ' + $value)
    }
    $bad = @(
        @{value=$null}, @{value=$false}, @{value=$true}, @{value=0.5}, @{value=1.5},
        @{value=-0.1}, @{value=-1}, @{value=[double]::NaN}, @{value=[double]::PositiveInfinity},
        @{value=''}, @{value='abc'}, @{value='1.5'}, @{value='1e0'}, @{value=[long]2147483648},
        # A decimal with a fraction is refused. The literal has to be short enough that both engines
        # parse it the same way: 29 significant digits round to a whole number on .NET Core, which
        # made an earlier version of this case assert about a value that was already 1.
        @{value=@()}, @{value=@(1)}, @{value=@{}}, @{value=[decimal]'2.5'}
    )
    foreach ($case in $bad) { Assert-True ($null -eq (ConvertTo-OcWebNonNegativeInt -Value $case.value)) ('invalid integer: ' + [string]$case.value) }
}

Run-Test 'review2: invalid rewind counts cannot remove disk history' {
    $project = New-OcTestProject 'review2-invalid-rewind'
    [void](Initialize-OcConfig -Options @{Project=$project; Config=$null; Model=$null; Agent=$null})
    $session = New-OcSession -ProjectRoot $project -Model 'mock/mock-text' -Agent 'build'
    $sessionPath = Get-OcSessionPath -ProjectRoot $project -Id $session.id
    Set-OcSession -Session $session -Path $sessionPath
    Add-OcSessionMessage -Message @{role='user'; content='keep me'} | Out-Null
    Add-OcSessionMessage -Message @{role='assistant'; content='also keep me'} | Out-Null
    Save-OcSession
    $before = [IO.File]::ReadAllText($sessionPath)
    foreach ($body in @('{"keepUserTurns":false}', '{"keepUserTurns":true}', '{"keepUserTurns":0.4}', '{"keepUserTurns":1.5}', '{"keepUserTurns":-0.1}', '{"keepUserTurns":[1]}')) {
        $ctx = New-OcTestWebContext -Body $body -Path '/api/session/rewind'
        try {
            Invoke-OcWebRequest -Context $ctx -State @{Port=7788; SessionId=$session.id}
            Assert-Equal 400 ([int]$ctx.Response.StatusCode) ('refuse: ' + $body)
            Assert-Match 'keepUserTurns' (Get-OcTestWebBody -Context $ctx)
            Assert-Equal $before ([IO.File]::ReadAllText($sessionPath)) 'invalid count must not change the file'
        } finally { Close-OcTestWebContext -Context $ctx }
    }
}

Run-Test 'review2: every versioned route rejects malformed explicit versions before dispatch' {
    $paths = @('/api/command', '/api/session/new', '/api/session/open', '/api/session/rename', '/api/session/delete', '/api/session/rewind', '/api/model', '/api/agent')
    foreach ($path in $paths) {
        foreach ($raw in @('false','true','null','1.5','-1','"abc"','[]','{}','2147483648')) {
            $ctx = New-OcTestWebContext -Path $path -Body ('{"id":"unused","keepUserTurns":0,"version":' + $raw + '}')
            try {
                Invoke-OcWebRequest -Context $ctx -State @{Port=7788}
                Assert-Equal 400 ([int]$ctx.Response.StatusCode) ($path + ' version=' + $raw)
                Assert-Match 'version' (Get-OcTestWebBody -Context $ctx)
            } finally { Close-OcTestWebContext -Context $ctx }
        }
    }
}

Run-Test 'review2: nested credential values and escaped key names are entirely redacted' {
    $cases = @(
        '{"token":[["NESTED_SECRET_A"]]}',
        '{"token":{"outer":{"value":"NESTED_SECRET_A"}}}',
        'HTTP error: {"token":[{"deep":["NESTED_SECRET_A"]}],"ok":true}',
        '{"to\u006ben":"NESTED_SECRET_A"}',
        '{"private_key":{"a":[{"b":"NESTED_SECRET_A"}]}}',
        '{"token":["x]}",{"deep":"NESTED_SECRET_A"}]}',
        '{"token":[["NESTED_SECRET_A"'
    )
    foreach ($value in $cases) {
        $safe = Protect-OcLogText -Text $value -Limit 0
        Assert-False ($safe.Contains('NESTED_SECRET_A')) ('secret leaked: ' + $safe)
        Assert-Match '\[redacted\]' $safe 'must say that it redacted'
    }
    Assert-Equal '{"message":"ordinary text","items":[[1,2]]}' (Protect-OcLogText -Text '{"message":"ordinary text","items":[[1,2]]}' -Limit 0)
}

Run-Test 'review2: diagnostic exports share complete quoted and nested redaction' {
    foreach ($value in @('{"token":[["DIAGNOSTIC_SECRET_A"]]}', '{"to\u006ben":"DIAGNOSTIC_SECRET_A"}', 'password="first DIAGNOSTIC_SECRET_A"')) {
        $safe = Protect-OcDiagnosticText -Text $value -Limit 0
        Assert-False ($safe.Contains('DIAGNOSTIC_SECRET_A')) ('diagnostic leaked: ' + $safe)
    }
    Assert-Equal 'normal text' (Protect-OcDiagnosticText -Text 'normal text')
}

Run-Test 'review2: permission denial cannot be replaced by a later approval' {
    $entry = @{status='pending'; decision=$null}
    $state = @{Port=7788; Permissions=[hashtable]::Synchronized(@{p=$entry})}
    $deny = New-OcTestWebContext -Path '/api/permission' -Body '{"id":"p","decision":"deny"}'
    $allow = New-OcTestWebContext -Path '/api/permission' -Body '{"id":"p","decision":"always"}'
    try {
        Invoke-OcWebRequest -Context $deny -State $state
        Invoke-OcWebRequest -Context $allow -State $state
        Assert-Equal 200 ([int]$deny.Response.StatusCode)
        Assert-Equal 409 ([int]$allow.Response.StatusCode)
        Assert-False ([bool]$entry.decision.allowed) 'a denial must stay a denial'
        Assert-False ([bool]$entry.decision.always) 'later request must not install persistent approval'
    } finally { Close-OcTestWebContext $deny; Close-OcTestWebContext $allow }
}

Run-Test 'review2: a question answer cannot be replaced by later cancel or answer' {
    $entry = @{status='pending'; answers=$null}
    $state = @{Port=7788; Questions=[hashtable]::Synchronized(@{q=$entry})}
    $first = New-OcTestWebContext -Path '/api/question' -Body '{"id":"q","answers":[{"selected":[],"text":"first answer"}]}'
    try { Invoke-OcWebRequest -Context $first -State $state; Assert-Equal 200 ([int]$first.Response.StatusCode) }
    finally { Close-OcTestWebContext $first }
    foreach ($body in @('{"id":"q","cancelled":true}', '{"id":"q","answers":[{"text":"replacement"}]}')) {
        $next = New-OcTestWebContext -Path '/api/question' -Body $body
        try { Invoke-OcWebRequest -Context $next -State $state; Assert-Equal 409 ([int]$next.Response.StatusCode) }
        finally { Close-OcTestWebContext $next }
        Assert-Equal 'answered' ([string]$entry.status)
        Assert-Equal 'first answer' ([string]$entry.answers[0].text)
    }
}

Run-Test 'review2: expiry and completion share one terminal transition' {
    $answered = @{status='pending'; answers=$null}
    $entries = [hashtable]::Synchronized(@{q=$answered})
    Assert-True (Complete-OcWebPendingEntry -Entry $answered -Field answers -Value @('first') -Status answered)
    Assert-False (Remove-OcWebExpiredEntry -Entries $entries -Id q -Entry $answered)
    Assert-True ($entries.ContainsKey('q')) 'completion wins before expiry'
    Assert-Equal 'first' ([string](Get-OcWebPendingSnapshot -Entry $answered).answers[0])
    $expired = @{status='pending'; decision=$null}
    $entries['p']=$expired
    Assert-True (Remove-OcWebExpiredEntry -Entries $entries -Id p -Entry $expired)
    Assert-False ($entries.ContainsKey('p'))
    Assert-False (Complete-OcWebPendingEntry -Entry $expired -Field decision -Value @{allowed=$true} -Status answered)
}

Run-Test 'review2: simultaneous permission writers have exactly one winner' {
    $entry = @{status='pending'; decision=$null}
    $barrier = New-Object Threading.Barrier(6)
    $workers = @()
    $functionText = (Get-Command Complete-OcWebPendingEntry).ScriptBlock.ToString()
    try {
        for ($index=0; $index -lt 6; $index++) {
            $ps=[powershell]::Create()
            [void]$ps.AddScript('param($entry,$barrier,$definition,$index); Set-Item Function:Complete-OcWebPendingEntry ([scriptblock]::Create($definition)); if(-not $barrier.SignalAndWait(10000)){throw "barrier deadline"}; Complete-OcWebPendingEntry -Entry $entry -Field decision -Value @{allowed=($index % 2 -eq 0); writer=$index} -Status answered').AddArgument($entry).AddArgument($barrier).AddArgument($functionText).AddArgument($index)
            $workers += @{ps=$ps; handle=$ps.BeginInvoke()}
        }
        $winners=0
        foreach ($worker in $workers) {
            Assert-True ($worker.handle.AsyncWaitHandle.WaitOne(20000)) 'writer must complete within its test budget'
            $result=@($worker.ps.EndInvoke($worker.handle))
            Assert-Equal 0 $worker.ps.Streams.Error.Count 'worker must not hide errors'
            if ($result.Count -eq 1 -and [bool]$result[0]) { $winners++ }
        }
        Assert-Equal 1 $winners 'exactly one atomic completion'
        Assert-Equal 'answered' ([string]$entry.status)
    } finally {
        foreach ($worker in $workers) { try { $worker.ps.Dispose() } catch {} }
        $barrier.Dispose()
    }
}

Run-Test 'review2: unknown and credential headers select nonredirecting transport' {
    foreach ($headers in @(@{Authorization='Bearer dummy'}, @{'x-api-key'='dummy'}, @{'Mcp-Session-Id'='dummy'}, @{'X-Company-Credential'='dummy'})) {
        Assert-True (Test-OcHttpPrivateHeaders -Headers $headers)
    }
    Assert-False (Test-OcHttpPrivateHeaders -Headers @{Accept='application/json'; 'Content-Type'='application/json'})
    Assert-False (Test-OcHttpPrivateHeaders -Headers @{})
    $direct = Get-OcHttpClient -NoRedirect
    $public = Get-OcHttpClient
    Assert-False ([object]::ReferenceEquals($direct,$public)) 'private requests must not reuse an auto-redirect client'
    Assert-True ([object]::ReferenceEquals($direct,(Get-OcHttpClient -NoRedirect))) 'direct client is reused'
    # Inspect by field type, not by a Framework/Core-specific private field name.
    $flags = [Reflection.BindingFlags]::Instance -bor [Reflection.BindingFlags]::NonPublic
    $handlerFields = @([Net.Http.HttpMessageInvoker].GetFields($flags) | Where-Object { [Net.Http.HttpMessageHandler].IsAssignableFrom($_.FieldType) })
    Assert-Equal 1 $handlerFields.Count 'the invoker owns one handler'
    $directHandler = $handlerFields[0].GetValue($direct)
    $publicHandler = $handlerFields[0].GetValue($public)
    Assert-False ([bool]$directHandler.AllowAutoRedirect) 'private credentials must not follow a redirect'
    Assert-True ([bool]$publicHandler.AllowAutoRedirect) 'public unauthenticated fetch retains redirect compatibility'

}

# ---------------------------------------------------------------------------
# Added while reviewing the delivery, not part of it.
# ---------------------------------------------------------------------------

Run-Test 'review2: a single-quoted credential key is redacted like a double-quoted one' {
    # A JavaScript-flavoured dump inside a tool error uses the same credential names with the other
    # quote character, and the scanner only recognised the double-quoted form.
    foreach ($value in @("{'token':'SQ_SECRET_A'}", "{'password':{'deep':'SQ_SECRET_A'}}", "{'to\u006ben':'SQ_SECRET_A'}", "{'refresh-token':['SQ_SECRET_A']}")) {
        $safe = Protect-OcLogText -Text $value -Limit 0
        Assert-False ($safe.Contains('SQ_SECRET_A')) ('single-quoted key leaked: ' + $safe)
    }
    Assert-Equal '{"message":"ordinary text"}' (Protect-OcLogText -Text '{"message":"ordinary text"}' -Limit 0)
}

function Start-OcReview2Redirect {
    # Two origins in one helper process: the first answers 302 to the second, which records what it
    # received. A separate process is what makes the two hops observable from a blocking client.
    # The ports below are only a preference - a process-id-derived port can collide with a listener an
    # earlier run has not released - so the helper reports the ports it really bound in the ready file.
    param([int]$Offset = 0)
    $stamp = [guid]::NewGuid().ToString('N')
    $ready = Join-Path ([System.IO.Path]::GetTempPath()) "topt-redirect-$stamp.ready"
    $out = Join-Path ([System.IO.Path]::GetTempPath()) "topt-redirect-$stamp.json"
    $preferred = 19100 + (($PID + ($Offset * 37)) % 240)
    $parameters = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'redirect-target.ps1'),
        '-Port1', "$preferred", '-Port2', "$($preferred + 50)", '-ReadyPath', $ready, '-OutPath', $out
    )
    $engine = (Get-Process -Id $PID).Path
    $process = Start-Process -FilePath $engine -ArgumentList $parameters -PassThru -WindowStyle Hidden
    $target = @{ Process = $process; Port1 = $preferred; Port2 = $preferred + 50; Ready = $ready; Out = $out }
    if (Wait-OcReview2File -Path $ready -TimeoutMs 20000) {
        try {
            $bound = Get-Content -LiteralPath $ready -Raw | ConvertFrom-Json
            if ($bound.port1) { $target.Port1 = [int]$bound.port1 }
            if ($bound.port2) { $target.Port2 = [int]$bound.port2 }
        }
        catch { }
    }
    return $target
}

function Wait-OcReview2File {
    param([string]$Path, [int]$TimeoutMs = 25000)
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path -LiteralPath $Path) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Stop-OcReview2Redirect {
    param($Target)
    if ($null -eq $Target) { return }
    if ($Target.Process) { try { Stop-Process -Id ([int]$Target.Process.Id) -Force -ErrorAction SilentlyContinue } catch { } }
    foreach ($path in @($Target.Ready, $Target.Out)) { if ($path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue } }
}

Run-Test 'review2: a credentialed request is refused the redirect instead of being forwarded' {
    # HttpClient clears Authorization on a cross-origin redirect but forwards every other header, so
    # x-api-key or an MCP session id used to arrive at whatever origin the endpoint redirected to.
    $target = Start-OcReview2Redirect 0
    try {
        Assert-True (Wait-OcReview2File -Path $target.Ready) 'the redirect target has to come up'
        $message = ''
        try {
            Invoke-OcHttp -Method 'GET' -Url ("http://127.0.0.1:{0}/start" -f $target.Port1) -Headers @{ 'x-api-key' = 'APIKEY_SECRET' } -HeaderTimeout 20
        }
        catch { $message = $_.Exception.Message }
        # The message is the whole user-visible surface of this fix, so it has to name both what
        # carried the credential and where the endpoint wanted to send it.
        Assert-Match 'Redirect refused' $message 'the refusal has to say what happened'
        Assert-Match 'x-api-key' $message 'the refusal has to name the header that stopped the hop'
        Assert-Match '/landing' $message 'the refusal has to name the target so it can be configured'
        Assert-Equal 'x-api-key' ((@(Get-OcHttpPrivateHeaderNames -Headers @{ 'x-api-key' = 'dummy'; 'Accept' = '*/*' })) -join ',') 'the names list is what the message is built from'
        Assert-True (Wait-OcReview2File -Path $target.Out 15000) 'the redirect target has to report'
        $observed = Get-Content -LiteralPath $target.Out -Raw | ConvertFrom-Json
        Assert-False ([bool]$observed.secondRequest) 'the credential must never reach the redirected origin'
    }
    finally { Stop-OcReview2Redirect $target }
}

Run-Test 'review2: a request with no credentials still follows a redirect' {
    # The refusal has to stay scoped to requests that carry something private, or every endpoint
    # behind a redirect breaks - the ones this product uses anonymously included.
    $target = Start-OcReview2Redirect 7
    try {
        Assert-True (Wait-OcReview2File -Path $target.Ready) 'the redirect target has to come up'
        $response = Invoke-OcHttp -Method 'GET' -Url ("http://127.0.0.1:{0}/start" -f $target.Port1) -Headers @{ 'Accept' = 'application/json' } -HeaderTimeout 20
        Assert-Equal 200 ([int]$response.Response.StatusCode) 'a public fetch keeps its redirect compatibility'
        Assert-True (Wait-OcReview2File -Path $target.Out 15000) 'the redirect target has to report'
        $observed = Get-Content -LiteralPath $target.Out -Raw | ConvertFrom-Json
        Assert-True ([bool]$observed.secondRequest) 'the redirect has to be followed'
        Assert-Equal '/landing' ([string]$observed.path) 'the second hop is the redirected location'
    }
    finally { Stop-OcReview2Redirect $target }
}
