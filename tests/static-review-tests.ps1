# Regression tests for the fifth review (b2c3509). Dot-sourced by run-tests.ps1, so Run-Test and the
# Assert-* helpers are in scope.
#
# The web layer needed a real context to test: these build a fake HttpListenerContext (request stream,
# response stream, headers) so a route can be driven end to end instead of being asserted from its
# source text. The fifth review's own test for the download route matched a regex against the source,
# which passes on any code that merely mentions the right identifiers.

function New-OcTestWebContext {
    param(
        [string]$Body = '',
        [string]$Method = 'POST',
        [string]$Path = '/api/session/rewind',
        [string]$ContentType = 'application/json',
        $Query = $null
    )

    $payload = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $stream = New-Object System.IO.MemoryStream
    $stream.Write($payload, 0, $payload.Length)
    $stream.Position = 0
    $output = New-Object System.IO.MemoryStream
    $response = [pscustomobject]@{
        StatusCode      = 0
        ContentType     = ''
        ContentLength64 = 0
        Headers         = @{}
        OutputStream    = $output
        Closed          = $false
    }
    $response | Add-Member -MemberType ScriptMethod -Name Close -Value { $this.Closed = $true }
    # Not $query: PowerShell variable names are case-insensitive, so a local $query would *be* the
    # $Query parameter and this would reset it to nothing.
    $queryString = @{}
    if ($Query) { $queryString = $Query }
    return [pscustomobject]@{
        Request  = [pscustomobject]@{
            InputStream = $stream
            HttpMethod  = $Method
            ContentType = $ContentType
            Headers     = @{ Host = '127.0.0.1:7788'; 'Content-Type' = $ContentType }
            Url         = [uri]('http://127.0.0.1:7788' + $Path)
            QueryString = $queryString
        }
        Response = $response
    }
}

function Close-OcTestWebContext {
    param($Context)
    try { $Context.Request.InputStream.Dispose() } catch { }
    try { $Context.Response.OutputStream.Dispose() } catch { }
}

function Get-OcTestWebBody {
    param($Context)
    return [System.Text.Encoding]::UTF8.GetString($Context.Response.OutputStream.ToArray())
}

Run-Test 'web: a binary response keeps every byte, including NUL and non-ASCII' {
    # The download route used to hand its bytes to Send-OcWebResponse, whose [string]$Body parameter
    # UTF-8 encoded them: a 512-byte PNG was served as the 1.5 KB text "137 80 78 71 ...". The
    # contrast at the end is what shows the separate writer is the fix, not a preference.
    $ctx = New-OcTestWebContext
    try {
        $expected = [byte[]]@(0, 255, 128, 226, 184, 173, 10, 13, 80, 78, 71, 137)
        Send-OcWebBytes -Context $ctx -StatusCode 200 -ContentType 'application/octet-stream' -Bytes $expected
        $actual = $ctx.Response.OutputStream.ToArray()
        Assert-Equal $expected.Length $actual.Length ('the length has to survive, got ' + $actual.Length)
        for ($index = 0; $index -lt $expected.Length; $index++) {
            Assert-Equal $expected[$index] $actual[$index] ('byte ' + $index)
        }
        Assert-Equal $expected.Length ([int]$ctx.Response.ContentLength64) 'the declared length is the real one'
        Assert-Equal 'application/octet-stream' ([string]$ctx.Response.ContentType)
        Assert-True ([bool]$ctx.Response.Closed) 'the response has to be closed'
    }
    finally { Close-OcTestWebContext -Context $ctx }

    $textCtx = New-OcTestWebContext
    try {
        Send-OcWebResponse -Context $textCtx -StatusCode 200 -ContentType 'application/octet-stream' -Body $expected
        $textBytes = $textCtx.Response.OutputStream.ToArray()
        Assert-True ($textBytes.Length -ne $expected.Length) 'the text writer is what replaced the file with the decimal text of its bytes'
    }
    finally { Close-OcTestWebContext -Context $textCtx }
}

Run-Test 'web: only a JSON object is a request body' {
    # Each of these used to read as "no fields" (@{}), so a route acting on missing fields did
    # something with a body it never understood. (A body of `{,}` is *not* in this list: the JSONC
    # parser tolerates a lone trailing comma, so it yields an empty object - see the note below.)
    foreach ($body in @('{', 'null', '123', 'true', '[{"keepUserTurns":0}]', '[]', '"text"', '{"a":}', '{"a":1 "b":2}', '{ ]', '{"a":1')) {
        $ctx = New-OcTestWebContext -Body $body
        try {
            $parsed = Read-OcWebJsonBody -Context $ctx
            Assert-True ($parsed -is [System.Collections.IDictionary]) ('the body has to come back as a marker: ' + $body)
            Assert-True ([bool]$parsed['__error']) ('a rejected body has to say why: ' + $body)
            Assert-False ([bool]$parsed.Contains('keepUserTurns')) ('nothing from a rejected body may be used: ' + $body)
        }
        finally { Close-OcTestWebContext -Context $ctx }
    }

    # The accepted shapes stay accepted: an empty body is a request with no fields, and the documented
    # JSONC form (comments, trailing comma) still parses.
    foreach ($body in @('', '   ', '{}', '{"keepUserTurns":1}', '/* comment */ {"keepUserTurns":1,}', "// line`n{`"keepUserTurns`":1,}")) {
        $ctx = New-OcTestWebContext -Body $body
        try {
            $parsed = Read-OcWebJsonBody -Context $ctx
            Assert-True ($parsed -is [System.Collections.IDictionary]) ('the object has to parse: ' + $body)
            Assert-False ([bool]$parsed.Contains('__error')) ('this body is valid: ' + $body)
        }
        finally { Close-OcTestWebContext -Context $ctx }
    }

    $sized = New-OcTestWebContext -Body '{"large":"abcdefghijklmnopqrstuvwxyz"}'
    try { Assert-Equal 'request body too large' (Read-OcWebJsonBody -Context $sized -MaxChars 8)['__error'] 'the size marker has to survive the new checks' }
    finally { Close-OcTestWebContext -Context $sized }
}

Run-Test 'web: the media type has to be application/json, not merely contain it' {
    # Substring matching also accepted text/plain; application/json and application/jsonp. text/plain is
    # CORS safelisted, so a cross-site page can send it without a preflight - the shape this gate exists
    # to refuse.
    foreach ($type in @('application/jsonp', 'text/plain; application/json', 'application/x-application/json', 'text/plain', 'application/jsonx')) {
        $ctx = New-OcTestWebContext -ContentType $type
        try { Assert-Match 'POST needs application/json' (Test-OcWebLocalRequest -Context $ctx -Port 7788 -State @{ Port = 7788 }) ('the gate has to refuse: ' + $type) }
        finally { Close-OcTestWebContext -Context $ctx }
    }
    foreach ($type in @('application/json', 'Application/JSON; charset=utf-8', 'application/json ;', 'application/json;charset=utf-8')) {
        $ctx = New-OcTestWebContext -ContentType $type
        try { Assert-Equal '' (Test-OcWebLocalRequest -Context $ctx -Port 7788 -State @{ Port = 7788 }) ('the gate has to accept: ' + $type) }
        finally { Close-OcTestWebContext -Context $ctx }
    }
}

Run-Test 'web: an invalid body cannot reach a route that acts on missing fields' {
    # The bug behind this test: POST /api/session/rewind with a body of `{` answered 200
    # {"remaining":0,"removed":"u1","ok":true} and emptied the session, because the unparsed body read
    # as "keepUserTurns is absent" and 0 means "drop every turn". The route is driven for real, and the
    # session file on disk is what is checked afterwards.
    $project = New-OcTestProject 'web-invalid-body-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $session = New-OcSession -ProjectRoot $project -Model 'mock/mock-text' -Agent 'build'
    $path = Get-OcSessionPath -ProjectRoot $project -Id $session.id
    Set-OcSession -Session $session -Path $path
    foreach ($content in 'u1', 'a1', 'u2', 'a2', 'u3', 'a3') {
        Add-OcSessionMessage -Message @{ role = 'user'; content = $content } | Out-Null
    }
    Save-OcSession
    $saved = $script:Session
    try {
        $script:Session = Open-OcSessionFile -Path $path
        Assert-Equal 6 @($script:Session.messages).Count 'the fixture starts with six messages'

        foreach ($body in @('{', '[]', '123', '"text"', '{"a":1')) {
            $ctx = New-OcTestWebContext -Body $body -Path '/api/session/rewind'
            try {
                Invoke-OcWebRequest -Context $ctx -State @{ Port = 7788; SessionId = $session.id }
                Assert-Equal 400 ([int]$ctx.Response.StatusCode) ('the body has to be refused: ' + $body)
                Assert-Match 'request body' (Get-OcTestWebBody -Context $ctx) ('the refusal has to name the body: ' + $body)
            }
            finally { Close-OcTestWebContext -Context $ctx }
        }
        $afterRejection = Open-OcSessionFile -Path $path
        Assert-Equal 6 @($afterRejection.messages).Count 'a refused body must not touch the history'
        Assert-Equal 'u1' ([string]$afterRejection.messages[0].content) 'the first message is still there'

        # A valid JSON object that simply does not carry a usable count is the same data loss: the field
        # used to default to 0, which means "keep no turn".
        foreach ($body in @('{}', '{"keep":2}', '{"keepUserTurns":null}', '{"keepUserTurns":"abc"}', '{"keepUserTurns":-1}', '{"keepUserTurns":[]}')) {
            $missing = New-OcTestWebContext -Body $body -Path '/api/session/rewind'
            try {
                Invoke-OcWebRequest -Context $missing -State @{ Port = 7788; SessionId = $session.id }
                Assert-Equal 400 ([int]$missing.Response.StatusCode) ('this body may not rewind: ' + $body)
                Assert-Match 'keepUserTurns' (Get-OcTestWebBody -Context $missing) ('the refusal has to name the field: ' + $body)
            }
            finally { Close-OcTestWebContext -Context $missing }
            Assert-Equal 6 @(Open-OcSessionFile -Path $path).messages.Count ('the history has to be intact after ' + $body)
        }

        # The route still works when the body is real: the guard must not be a blanket refusal.
        $ok = New-OcTestWebContext -Body '{"keepUserTurns":1}' -Path '/api/session/rewind'
        try {
            Invoke-OcWebRequest -Context $ok -State @{ Port = 7788; SessionId = $session.id }
            Assert-Equal 200 ([int]$ok.Response.StatusCode) ('a valid rewind has to run: ' + (Get-OcTestWebBody -Context $ok))
        }
        finally { Close-OcTestWebContext -Context $ok }
        Assert-Equal 2 @(Open-OcSessionFile -Path $path).messages.Count 'the valid rewind kept the first turn'

        # Zero is legitimate: retrying the very first turn means keeping none of them.
        $zero = New-OcTestWebContext -Body '{"keepUserTurns":0}' -Path '/api/session/rewind'
        try {
            Invoke-OcWebRequest -Context $zero -State @{ Port = 7788; SessionId = $session.id }
            Assert-Equal 200 ([int]$zero.Response.StatusCode) ('zero is a real request: ' + (Get-OcTestWebBody -Context $zero))
        }
        finally { Close-OcTestWebContext -Context $zero }
        Assert-Equal 0 @(Open-OcSessionFile -Path $path).messages.Count 'keeping no turn is what zero asks for'
    }
    finally { $script:Session = $saved }
}

Run-Test 'web: an oversized body is refused before the route runs' {
    $project = New-OcTestProject 'web-oversized-body-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    # Read-OcWebJsonBody's default budget is 4 MiB of characters, so this is just over it.
    $huge = '{"text":"' + [string]::new([char]120, 4300000) + '"}'
    $ctx = New-OcTestWebContext -Body $huge -Path '/api/chat'
    try {
        Invoke-OcWebRequest -Context $ctx -State @{ Port = 7788; BusyLock = (New-Object System.Object); Busy = $false }
        Assert-Equal 413 ([int]$ctx.Response.StatusCode) ('an oversized body is a 413, got ' + [int]$ctx.Response.StatusCode + ': ' + (Get-OcTestWebBody -Context $ctx))
        Assert-Match 'too large' (Get-OcTestWebBody -Context $ctx)
    }
    finally { Close-OcTestWebContext -Context $ctx }
}

Run-Test 'web: the download route reads its query from the request and serves the file bytes' {
    # Two bugs at once: the route asked an undefined $request for id/format (so every download answered
    # 400 "Artifact unavailable"), and the bytes went through the text writer (see the first test). The
    # artifact is a real one, built through the same helper the /deliver workflow uses, and the response
    # is compared byte for byte with the file on disk.
    $project = New-OcTestProject 'web-download-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $id = 'fixture-delivery'
    [void](Save-OcProductObject -Kind 'deliveries' -Object @{ id = $id; projectHash = (Get-OcProjectHash -Path (Get-OcProjectRoot)); note = 'fixture' })
    $jsonFile = Get-OcProductFile -Kind 'deliveries' -Id $id
    $mdFile = [IO.Path]::ChangeExtension($jsonFile, '.md')
    # Bytes a text round trip would damage: NUL, a lone 0xFF, and a three-byte UTF-8 character.
    $mdBytes = [byte[]]@(35, 32, 0, 255, 226, 184, 173, 10)
    [IO.File]::WriteAllBytes($mdFile, $mdBytes)

    # The route answers the same 400 for every precondition it fails, so a failure here would only say
    # "unavailable". Checking them first means a broken fixture is reported as what it is. (The path
    # check is why this matters: it compares against Get-OcDataDir, which other tests in this suite
    # temporarily point elsewhere.)
    Assert-True (Test-Path -LiteralPath $jsonFile) ('the fixture artifact has to exist: ' + $jsonFile)
    Assert-True (Test-OcPathWithin -Path $jsonFile -Root (Get-OcDataDir)) ('the artifact has to live inside the data dir: ' + $jsonFile + ' is outside ' + (Get-OcDataDir))
    [void](Read-OcProductObject -Kind 'deliveries' -Id $id)   # throws with the real reason if the fixture is wrong

    foreach ($case in @(@{ format = 'json'; file = $jsonFile }, @{ format = 'md'; file = $mdFile })) {
        $expectedBytes = [IO.File]::ReadAllBytes($case.file)
        Assert-True ($expectedBytes.Length -gt 0) 'the fixture has to have content'
        $ctx = New-OcTestWebContext -Method 'GET' -Path '/api/product/download' -Query @{ id = $id; format = $case.format }
        try {
            Invoke-OcWebRequest -Context $ctx -State @{ Port = 7788 }
            Assert-Equal 200 ([int]$ctx.Response.StatusCode) ('format ' + $case.format + ' has to download: ' + (Get-OcTestWebBody -Context $ctx))
            Assert-Equal 'application/octet-stream' ([string]$ctx.Response.ContentType) 'a download is not text'
            Assert-Match ('topt-' + $id + '.' + $case.format) ([string]$ctx.Response.Headers['Content-Disposition']) 'the filename has to name the artifact'
            $actual = $ctx.Response.OutputStream.ToArray()
            Assert-Equal $expectedBytes.Length $actual.Length ('format ' + $case.format + ' length')
            for ($index = 0; $index -lt $expectedBytes.Length; $index++) {
                Assert-Equal $expectedBytes[$index] $actual[$index] ('format ' + $case.format + ' byte ' + $index)
            }
        }
        finally { Close-OcTestWebContext -Context $ctx }
    }

    # A bad format is still refused, which is what the (previously unreachable) query-string check does.
    $bad = New-OcTestWebContext -Method 'GET' -Path '/api/product/download' -Query @{ id = $id; format = 'exe' }
    try {
        Invoke-OcWebRequest -Context $bad -State @{ Port = 7788 }
        Assert-Equal 400 ([int]$bad.Response.StatusCode) 'only json and md are downloadable'
    }
    finally { Close-OcTestWebContext -Context $bad }
    Remove-Item -LiteralPath $mdFile -Force -ErrorAction SilentlyContinue
}

Run-Test 'grep: a search that runs out of time is never reported as complete' {
    # D03: the deadline can be reached between reads rather than while waiting for one - the per-line
    # work (the sensitive-path and link checks) is what uses the budget up. That exit set only the
    # "stopped early" flag, so the partial result was reported as a normal successful search with no
    # timeout notice: a burst of output answered "(no matches)" as a success while the fixture was full
    # of matches. The fixture puts matching lines first, a lot of noise in the middle and matching lines
    # last, so a truncated search loses the tail without saying so.
    $project = Join-Path $env:OPENCODE_PS_HOME 'grep-deadline-project'
    New-Item -ItemType Directory -Force -Path $project | Out-Null
    $target = Join-Path $project 'a.txt'
    [IO.File]::WriteAllText($target, "matching line`n", (New-Object System.Text.UTF8Encoding($false)))
    $fixture = Join-Path $env:OPENCODE_PS_HOME 'burst-rg.cmd'
    $body = @('@echo off')
    1..3 | ForEach-Object { $body += ('echo ' + $target + ':1:BURST-HEAD-' + $_) }
    1..4000 | ForEach-Object { $body += ('echo ' + $target + ':1:noise ' + $_) }
    1..5 | ForEach-Object { $body += ('echo ' + $target + ':1:BURST-TAIL-' + $_) }
    Set-Content -LiteralPath $fixture -Encoding ASCII -Value $body

    # Both seams are shadowed inside this test's own scope, which is the same scope the tool runs in
    # (the suite dot-sources everything), and restored on the way out.
    function Get-OcGrepToolPath { return $script:OcBurstGrepTool }
    function Get-OcGrepResourceBudget { return @{ TimeMs = $script:OcBurstBudgetMs; ScanLines = 200000; StderrChars = 1024 } }
    $script:OcBurstGrepTool = $fixture
    $script:OcBurstBudgetMs = 60
    try {
        [void](Add-OcTrustedProject -ProjectRoot $project)
        [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
        Initialize-OcTools

        # A budget the burst runs out of: the answer may not be a complete-looking success.
        foreach ($budget in 40, 10, 3) {
            $script:OcBurstBudgetMs = $budget
            $text = ''
            try { $text = [string](Invoke-OcTool -Name 'grep' -Arguments @{ pattern = 'BURST' } -SkipPermission) }
            catch { $text = $_.Exception.Message }
            $ok = [bool](Get-OcLastToolStatus).ok
            $tail = @([regex]::Matches($text, 'BURST-TAIL')).Count
            if ($ok -and $text -notmatch 'timed out') {
                Assert-True ($tail -eq 5) ('budget ' + $budget + 'ms answered with ' + $tail + ' of 5 tail matches and no timeout: ' + ($text -replace "`n", ' '))
                Assert-Match 'BURST-HEAD' $text 'a completed search has to carry the head matches too'
            }
            else {
                Assert-Match 'timed out' $text ('a search that ran out of time has to say so: ' + ($text -replace "`n", ' '))
                Assert-False $ok ('a search that ran out of time is not a success (errorCode ' + [string](Get-OcLastToolStatus).errorCode + ')')
            }
        }
    }
    finally {
        Remove-Item -LiteralPath $project -Recurse -Force -EA SilentlyContinue
        Remove-Item -LiteralPath $fixture -Force -EA SilentlyContinue
        $script:OcBurstGrepTool = ''
        $script:OcBurstBudgetMs = 60
    }
}