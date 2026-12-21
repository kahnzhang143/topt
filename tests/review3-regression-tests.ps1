# Third-pass review regressions for baseline c32c8313d966.
# Loaded after static-review-tests.ps1 and review2-regression-tests.ps1 so their helpers exist.
Run-Test 'review3: single-quoted credential values redact the entire escaped value' {
    $cases = @(
        "{'token':'first QUOTED_SECRET_A'}",
        "{'token':'a\' QUOTED_SECRET_A'}",
        "{'token':'a'' QUOTED_SECRET_A'}",
        "{'token':{'item':'x] QUOTED_SECRET_A'}}",
        "{'token':['x] QUOTED_SECRET_A']}"
    )
    foreach ($value in $cases) {
        $safe = Protect-OcLogText -Text $value -Limit 0 -SkipConfiguredSecrets
        Assert-False ($safe.Contains('QUOTED_SECRET_A')) ('quoted value leaked: ' + $safe)
        Assert-Match '\[redacted\]' $safe
        Assert-False ((Protect-OcDiagnosticText -Text $value -Limit 0).Contains('QUOTED_SECRET_A')) 'the diagnostic export shares the scanner'
    }
    Assert-Equal "{'message':'ordinary text'}" (Protect-OcLogText -Text "{'message':'ordinary text'}" -Limit 0 -SkipConfiguredSecrets)
}

Run-Test 'review3: assignment redaction handles escaped and doubled single quotes' {
    foreach ($value in @("password='a\' ASSIGN_SECRET_A'", "password='a'' ASSIGN_SECRET_A'")) {
        Assert-False ((Protect-OcLogText -Text $value -Limit 0 -SkipConfiguredSecrets).Contains('ASSIGN_SECRET_A')) 'quoted assignment tail must not leak'
    }
}

Run-Test 'review3: a credential key in the other quote style is still a credential key' {
    # The scanner now consumes single- and double-quoted values alike. Over-redacting a value costs
    # nothing; leaving a secret costs everything, so a mixed-style line has to be covered too.
    # (A secret under a key that is not a credential name is out of scope: this is a structural
    # scanner keyed on credential names, not a content classifier.)
    foreach ($value in @("{`"token`":'MIXED_SECRET_A'}", "{'token':`"MIXED_SECRET_A`"}", "{'token':{'inner':'MIXED_SECRET_A'}}")) {
        Assert-False ((Protect-OcLogText -Text $value -Limit 0 -SkipConfiguredSecrets).Contains('MIXED_SECRET_A')) ('mixed quotes leaked: ' + $value)
    }
    Assert-Equal '{"message":"ordinary text"}' (Protect-OcLogText -Text '{"message":"ordinary text"}' -Limit 0 -SkipConfiguredSecrets) 'an ordinary line is untouched'
}

Run-Test 'review3: diagnostic URLs never include userinfo, query or fragment' {
    foreach ($url in @(
        'https://user:URL_SECRET_A@example.test/landing?ticket=URL_SECRET_A#URL_SECRET_A',
        'https://example.test/landing?X-Amz-Signature=URL_SECRET_A',
        '/landing?ticket=URL_SECRET_A#URL_SECRET_A',
        '//user:URL_SECRET_A@example.test/landing?ticket=URL_SECRET_A'
    )) {
        $safe = Get-OcHttpDiagnosticUrl -Url $url
        Assert-False ($safe.Contains('URL_SECRET_A')) ('URL leaked: ' + $safe)
        Assert-Match '/landing' $safe 'the path stays so the failure can be located'
    }
    # A URL with no path keeps its authority; deleting the query is the point, not which spelling
    # of the origin comes back.
    $origin = Get-OcHttpDiagnosticUrl -Url 'https://example.test?token=URL_SECRET_A#x'
    Assert-False ($origin.Contains('URL_SECRET_A'))
    Assert-Match '^https://example\.test' $origin
    Assert-Equal '[non-HTTP URL]' (Get-OcHttpDiagnosticUrl -Url 'ftp://example.test/URL_SECRET_A') 'a non-HTTP scheme is named, not echoed'
}

Run-Test 'review3: HTTP exception messages redact endpoint URL secrets but preserve internal URL metadata' {
    $url = 'https://user:MESSAGE_SECRET_A@example.test/endpoint?signature=MESSAGE_SECRET_A#MESSAGE_SECRET_A'
    $failure = New-OcHttpError -StatusCode 302 -StatusText 'Redirect refused' -Url $url
    Assert-False ($failure.Message.Contains('MESSAGE_SECRET_A')) 'public error message must not leak URL components'
    Assert-Equal $url ([string]$failure.Data['Url']) 'internal request metadata is still the real URL'
    $echoed = New-OcHttpError -StatusCode 400 -StatusText ('failed at ' + $url) -Body ('request URL: ' + $url) -Url $url
    Assert-False ($echoed.Message.Contains('MESSAGE_SECRET_A')) 'known endpoint URL echoes must also be scrubbed'
    Assert-Equal ('request URL: ' + $url) ([string]$echoed.Data['Body']) 'internal response metadata remains available'
}

Run-Test 'review3: bounded byte reads preserve bytes and reject an oversized file' {
    $path = Join-Path $env:OPENCODE_PS_HOME ('review3-bytes-' + [guid]::NewGuid().ToString('N'))
    try {
        $expected = [byte[]]@(0, 255, 128, 13, 10)
        [IO.File]::WriteAllBytes($path, $expected)
        $actual = Read-OcBoundedFileBytes -Path $path -MaxBytes 5
        Assert-True ($actual -is [byte[]]) 'the reader returns one byte array, not an enumerated object stream'
        Assert-Equal 5 $actual.Length
        for ($index = 0; $index -lt 5; $index++) { Assert-Equal $expected[$index] $actual[$index] ('byte ' + $index) }
        # Exactly at the limit is allowed; one byte past it is not.
        Assert-Equal 5 (Read-OcBoundedFileBytes -Path $path -MaxBytes 5).Length 'a file exactly at the limit has to pass'
        Assert-Throws { Read-OcBoundedFileBytes -Path $path -MaxBytes 4 } 'byte limit'
    } finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
}

Run-Test 'review3: stale file metadata cannot authorize a larger read' {
    # The artifact guard reads the length, then reads the bytes. A local writer can replace the file
    # in between, so the budget has to apply to the bytes that are actually read, not to the length
    # observed a moment earlier. This mirrors the guard's exact statement sequence.
    $path = Join-Path $env:OPENCODE_PS_HOME ('review3-stale-' + [guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllBytes($path, [byte[]]@(1, 2, 3))
        $recorded = (Get-Item -LiteralPath $path).Length
        [IO.File]::WriteAllBytes($path, [byte[]]@(1, 2, 3, 4, 5, 6, 7, 8))
        Assert-Equal 3 $recorded 'the earlier check saw a small file and passed'
        Assert-Throws { Read-OcBoundedFileBytes -Path $path -MaxBytes 4 } 'byte limit'
        Assert-Equal 8 (Read-OcBoundedFileBytes -Path $path -MaxBytes 8).Length 'a file inside the budget is still read whole'
    } finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
}

Run-Test 'review3: bounded text decoding keeps UTF-8 and UTF-16 BOM semantics' {
    $path = Join-Path $env:OPENCODE_PS_HOME ('review3-text-' + [guid]::NewGuid().ToString('N'))
    # Built from code points so this file stays ASCII; the fixture is still non-ASCII text, which
    # is what the reader has to decode for each byte order mark.
    $sample = [string]([char]0x4E2D) + [string]([char]0x6587) + ' fixture'
    try {
        foreach ($encoding in @([Text.UTF8Encoding]::new($true), [Text.UnicodeEncoding]::new($false, $true), [Text.UnicodeEncoding]::new($true, $true))) {
            [IO.File]::WriteAllText($path, $sample, $encoding)
            Assert-Equal $sample (Read-OcBoundedFileText -Path $path -MaxBytes 1024) ('round trip for ' + $encoding.GetType().Name)
        }
    } finally { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
}

Run-Test 'review3: redirect refusal does not disclose request URL secrets' {
    $target = Start-OcReview2Redirect 11
    try {
        Assert-True (Wait-OcReview2File -Path $target.Ready) 'the redirect fixture has to start'
        $message = ''
        try {
            Invoke-OcHttp -Method 'GET' -Url ('http://127.0.0.1:' + $target.Port1 + '/start?ticket=REDIRECT_SECRET_A') -Headers @{ 'x-api-key' = 'fixture' } -HeaderTimeout 20
        }
        catch { $message = $_.Exception.Message }
        Assert-Match 'Redirect refused' $message
        Assert-False ($message.Contains('REDIRECT_SECRET_A')) 'the request URL query must not reach the refusal text'
        Assert-Match '/landing' $message 'the redirected target stays identifiable'
    } finally { Stop-OcReview2Redirect $target }
}

Run-Test 'review3: the download route refuses an artifact that is over the byte limit' {
    # The route checks a length and then reads; the reader now enforces the same budget on the bytes
    # itself. An artifact that is already over the limit has to be refused, and the response must not
    # carry its content.
    $project = New-OcTestProject 'review3-over-limit'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $id = 'review3-oversized'
    [void](Save-OcProductObject -Kind 'deliveries' -Object @{ id = $id; projectHash = (Get-OcProjectHash -Path (Get-OcProjectRoot)); note = 'fixture' })
    $jsonFile = Get-OcProductFile -Kind 'deliveries' -Id $id
    $mdFile = [IO.Path]::ChangeExtension($jsonFile, '.md')
    $stream = [IO.File]::Create($mdFile)
    try {
        $chunk = [byte[]]::new(65536)
        for ($index = 0; $index -lt $chunk.Length; $index++) { $chunk[$index] = 0x41 }
        for ($index = 0; $index -lt 145; $index++) { $stream.Write($chunk, 0, $chunk.Length) }
    }
    finally { $stream.Dispose() }
    $size = (Get-Item -LiteralPath $mdFile).Length
    Assert-True ($size -gt 8MB) ('the fixture has to be over the limit: ' + $size)
    Assert-True (Test-OcPathWithin -Path $jsonFile -Root (Get-OcDataDir)) ('the fixture has to live inside the data dir: ' + $jsonFile)

    # The JSON artifact is small and valid, so that format still downloads; the oversized sibling
    # (what a format=md download would read) has to be refused instead of being streamed.
    foreach ($case in @(@{ format = 'json'; status = 200 }, @{ format = 'md'; status = 400 })) {
        $ctx = New-OcTestWebContext -Method 'GET' -Path '/api/product/download' -Query @{ id = $id; format = $case.format }
        try {
            Invoke-OcWebRequest -Context $ctx -State @{ Port = 7788 }
            Assert-Equal $case.status ([int]$ctx.Response.StatusCode) ('format ' + $case.format + ' status')
            $length = $ctx.Response.OutputStream.ToArray().Length
            Assert-True ($length -le 8MB) ('a response must never carry more than the artifact budget: ' + $length + ' bytes')
        }
        finally { Close-OcTestWebContext -Context $ctx }
    }
}
