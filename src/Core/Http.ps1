# HTTP client, SSE streaming, retries and error classification.

$script:OcHttpClient = $null
$script:OcHttpDirectClient = $null

function Get-OcHttpClient {
    param([switch]$NoRedirect)
    if ($NoRedirect -and $script:OcHttpDirectClient) { return $script:OcHttpDirectClient }
    if (-not $NoRedirect -and $script:OcHttpClient) { return $script:OcHttpClient }

    Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
    try {
        $protocol = [System.Net.ServicePointManager]::SecurityProtocol
        [System.Net.ServicePointManager]::SecurityProtocol = $protocol -bor [System.Net.SecurityProtocolType]::Tls12
    }
    catch {
        # Older .NET runtimes may not expose Tls12; SystemDefault still works.
    }

    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
    $handler.AllowAutoRedirect = -not [bool]$NoRedirect

    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
    $client.DefaultRequestHeaders.UserAgent.ParseAdd("topt/$script:OcVersion")

    if ($NoRedirect) { $script:OcHttpDirectClient = $client }
    else { $script:OcHttpClient = $client }
    return $client
}

function Get-OcHttpPrivateHeaderNames {
    # HttpClient clears Authorization on redirects, but not arbitrary credential headers such as
    # x-api-key or MCP session IDs. Unknown headers are private by default, not guessed by name.
    param([System.Collections.IDictionary]$Headers)
    $publicHeaders = @('accept', 'accept-language', 'accept-encoding', 'content-type', 'user-agent')
    $names = @()
    if ($null -eq $Headers) { return $names }
    foreach ($key in (Get-OcDictionaryKeys -Dictionary $Headers)) {
        if ([string]::IsNullOrEmpty([string]$Headers[$key])) { continue }
        if (([string]$key).ToLowerInvariant() -notin $publicHeaders) { $names += [string]$key }
    }
    return $names
}

function Test-OcHttpPrivateHeaders {
    param([System.Collections.IDictionary]$Headers)
    return (@(Get-OcHttpPrivateHeaderNames -Headers $Headers).Count -gt 0)
}

function Get-OcHttpDiagnosticUrl {
    param([string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return '' }
    $uri = $null
    $candidate = $Url.Trim()
    if ($candidate.StartsWith('//')) { $candidate = 'https:' + $candidate }
    if (-not [Uri]::TryCreate($candidate, [UriKind]::RelativeOrAbsolute, [ref]$uri)) { return '[invalid URL]' }
    if (-not $uri.IsAbsoluteUri) { return (($candidate -split '[?#]', 2)[0]) }
    if ($uri.Scheme -notin @('http','https')) { return '[non-HTTP URL]' }
    $builder = [UriBuilder]::new($uri)
    $builder.UserName = ''; $builder.Password = ''; $builder.Query = ''; $builder.Fragment = ''
    return $builder.Uri.AbsoluteUri
}

function New-OcHttpError {
    param(
        [int]$StatusCode,
        [string]$StatusText,
        [string]$Body,
        [string]$Url
    )

    $diagnosticUrl = Get-OcHttpDiagnosticUrl -Url $Url
    $safeStatusText = [string]$StatusText
    if ($Url) { $safeStatusText = $safeStatusText.Replace($Url, $diagnosticUrl) }
    $preview = ''
    if ($Body) {
        $preview = $Body
        if ($Url) { $preview = $preview.Replace($Url, $diagnosticUrl) }
        if ($preview.Length -gt 2000) { $preview = $preview.Substring(0, 2000) + '...' }
    }

    $message = "HTTP $StatusCode"
    if ($safeStatusText) { $message += " $safeStatusText" }
    if ($Url) { $message += " ($diagnosticUrl)" }
    if ($preview) { $message += ": $preview" }

    $exception = New-Object System.Exception($message)
    $exception.Data['StatusCode'] = $StatusCode
    $exception.Data['Body'] = $Body
    $exception.Data['Url'] = $Url
    return $exception
}

function Invoke-OcHttp {
    param(
        [string]$Method = 'POST',
        [string]$Url,
        [hashtable]$Headers = @{},
        [string]$Body = $null,
        [int]$HeaderTimeout = 300,
        [System.Threading.CancellationToken]$CancellationToken = [System.Threading.CancellationToken]::None
    )

    $diagnosticUrl = Get-OcHttpDiagnosticUrl -Url $Url
    $privateHeaders = Test-OcHttpPrivateHeaders -Headers $Headers
    $client = Get-OcHttpClient -NoRedirect:$privateHeaders
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), $Url)

    if ($null -ne $Body -and $Body.Length -gt 0) {
        $request.Content = [System.Net.Http.StringContent]::new($Body, [System.Text.Encoding]::UTF8, 'application/json')
    }

    foreach ($key in (Get-OcDictionaryKeys -Dictionary $Headers)) {
        $value = $Headers[$key]
        if ($null -eq $value) { continue }
        $null = $request.Headers.TryAddWithoutValidation([string]$key, [string]$value)
    }

    $linked = [System.Threading.CancellationTokenSource]::CreateLinkedTokenSource($CancellationToken)
    try {
        $sendTask = $client.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead, $linked.Token)
        try {
            $completed = $sendTask.Wait([Math]::Max(1, $HeaderTimeout) * 1000, $linked.Token)
        }
        catch {
            $inner = $_.Exception
            while ($inner.InnerException) { $inner = $inner.InnerException }
            if ($inner -is [System.OperationCanceledException]) { throw $inner }
            throw ("Unable to connect to " + $diagnosticUrl + ": " + ([string]$inner.Message).Replace($Url, $diagnosticUrl))
        }
        if (-not $completed) {
            $linked.Cancel()
            throw "Request timed out after $HeaderTimeout seconds while waiting for response headers."
        }

        try {
            $response = $sendTask.GetAwaiter().GetResult()
        }
        catch {
            $inner = $_.Exception
            while ($inner.InnerException) { $inner = $inner.InnerException }
            throw ("Request failed: " + ([string]$inner.Message).Replace($Url, $diagnosticUrl))
        }

        $statusCode = [int]$response.StatusCode
        if ($privateHeaders -and $statusCode -ge 300 -and $statusCode -lt 400) {
            # Naming the header and the target turns a puzzling failure into a one-line fix: the
            # endpoint is behind a redirect, and what stops the hop is the credential it carries.
            $target = ''
            try { if ($response.Headers.Location) { $target = [string]$response.Headers.Location } } catch { }
            $carried = (@(Get-OcHttpPrivateHeaderNames -Headers $Headers) | Select-Object -First 5) -join ', '
            $where = $(if ($target) { "'" + (Get-OcHttpDiagnosticUrl -Url $target) + "'" } else { 'another URL' })
            $response.Dispose()
            $statusText = 'Redirect refused: this request carries ' + $carried + ' and following a ' + $statusCode + ' to ' + $where + ' would hand it to a different origin. Configure the final endpoint URL.'
            $exception = New-OcHttpError -StatusCode $statusCode -StatusText $statusText -Url $Url
            throw $exception
        }
        if ($statusCode -lt 200 -or $statusCode -ge 300) {
            $statusText = [string]$response.ReasonPhrase
            $retryAfter = $null
            if ($response.Headers.RetryAfter) { $retryAfter = $response.Headers.RetryAfter.ToString() }
            $errorBody = ''
            try { $errorBody = (Read-OcHttpText -Response $response -MaxBytes 65536 -TimeoutSeconds 30).Text } catch { }
            $response.Dispose()
            $exception = New-OcHttpError -StatusCode $statusCode -StatusText $statusText -Body $errorBody -Url $Url
            if ($retryAfter) {
                $exception.Data['RetryAfter'] = $retryAfter
            }
            throw $exception
        }

        return @{
            Response = $response
            Request  = $request
            Linked   = $linked
        }
    }
    catch {
        if ($request) { $request.Dispose() }
        if ($linked) { $linked.Dispose() }
        throw
    }
}

function Read-OcHttpText {
    # Reads a response body with a hard byte cap and a read deadline. ReadAsStringAsync
    # offers neither, so a hostile or runaway server could otherwise exhaust memory or
    # hold the turn open forever.
    #
    # A truncated body is useless to a JSON caller (the parse error hides the real
    # cause), so those pass -ThrowOnTimeout and -ThrowOnTruncated. The body is read one
    # byte past the cap to tell "the response is exactly MaxBytes" from "there is more".
    param(
        $Response,
        [int]$MaxBytes = 2097152,
        [int]$TimeoutSeconds = 60,
        [switch]$ThrowOnTimeout,
        [switch]$ThrowOnTruncated
    )

    $limit = [Math]::Max(1, $MaxBytes)
    $stream = $null
    $memory = New-Object System.IO.MemoryStream
    $cancellation = New-Object System.Threading.CancellationTokenSource
    $truncated = $false
    $timedOut = $false

    $encoding = [System.Text.Encoding]::UTF8
    try {
        $charset = [string]$Response.Content.Headers.ContentType.CharSet
        if ($charset) { $encoding = [System.Text.Encoding]::GetEncoding($charset.Trim('"')) }
    }
    catch { $encoding = [System.Text.Encoding]::UTF8 }

    try {
        try { $cancellation.CancelAfter([Math]::Max(1, $TimeoutSeconds) * 1000) } catch { }
        $stream = $Response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()

        while ($true) {
            $size = [Math]::Min(65536, ($limit + 1) - [int]$memory.Length)
            if ($size -le 0) { $truncated = $true; break }
            $buffer = New-Object byte[] $size
            $count = 0
            try {
                # The token makes the pending read cancel itself on the deadline instead
                # of being abandoned when the stream is disposed.
                $count = $stream.ReadAsync($buffer, 0, $size, $cancellation.Token).GetAwaiter().GetResult()
            }
            catch {
                if ($cancellation.IsCancellationRequested) { $timedOut = $true; break }
                throw
            }
            if ($count -le 0) { break }

            $room = $limit - [int]$memory.Length
            if ($count -gt $room) {
                # Only the extra byte(s) beyond the cap arrived: there is more data.
                if ($room -gt 0) { $memory.Write($buffer, 0, $room) }
                $truncated = $true
                break
            }
            $memory.Write($buffer, 0, $count)
        }
    }
    finally {
        try { $cancellation.Dispose() } catch { }
        if ($stream) { $stream.Dispose() }
    }

    $bytes = $memory.ToArray()
    $memory.Dispose()
    $text = ''
    try { $text = $encoding.GetString($bytes) } catch { $text = [System.Text.Encoding]::UTF8.GetString($bytes) }

    if ($timedOut) {
        if ($ThrowOnTimeout) { throw ("Reading the response body timed out after " + $TimeoutSeconds + " seconds.") }
        $truncated = $true
    }
    if ($truncated -and $ThrowOnTruncated -and -not $timedOut) {
        throw ("The response body is larger than the " + $limit + " byte limit.")
    }

    return @{ Text = $text; Truncated = $truncated }
}

function Read-OcSseStream {
    param(
        $Response,
        [scriptblock]$OnEvent,
        [int]$ChunkTimeout = 180,
        [System.Threading.CancellationToken]$CancellationToken = [System.Threading.CancellationToken]::None,
        # A provider sends a completion marker ([DONE] / message_stop) before it closes the
        # connection, and some keep the connection open afterwards. The flag lets the reader
        # stop as soon as the marker is seen instead of waiting for the chunk timeout.
        [scriptblock]$ShouldStop = $null,
        # Layered budgets: one line and the whole stream are each bounded, so a broken (or
        # hostile) provider cannot make the client allocate without limit. Both are far above
        # any real provider message - one delta per line - and exceeding one is an error the
        # caller reports, never silently dropped data.
        [int]$MaxLineChars = 1048576,
        [long]$MaxTotalChars = 67108864
    )

    $stream = $null
    $reader = $null
    try {
        $stream = $Response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)

        # The SSE state lives in a hashtable so the scriptblock below can update it: a plain
        # variable assigned inside `& { }` would only touch the scriptblock's own scope.
        $sse = @{
            event = ''
            lines = New-Object System.Collections.Generic.List[string]
        }

        # One SSE field line, shared by every line terminator below. Returns $true when the
        # reader should stop (the completion marker was handled).
        $handleLine = {
            param([string]$text)
            if ($text.Length -eq 0) {
                if ($sse.lines.Count -gt 0) {
                    $payload = @{ event = $sse.event; data = ($sse.lines -join "`n") }
                    $sse.event = ''
                    $sse.lines.Clear()
                    if ($OnEvent) { & $OnEvent $payload }
                    # The completion marker was handled: stop reading instead of waiting for
                    # the connection to close (a gateway may hold it open).
                    if ($ShouldStop -and (& $ShouldStop)) { return $true }
                }
                else { $sse.event = '' }
                return $false
            }
            # A line that begins with a colon is a comment (a keep-alive).
            if ($text.StartsWith(':')) { return $false }

            $colon = $text.IndexOf(':')
            if ($colon -lt 0) {
                $field = $text
                $value = ''
            }
            else {
                $field = $text.Substring(0, $colon)
                $value = $text.Substring($colon + 1)
                if ($value.StartsWith(' ')) { $value = $value.Substring(1) }
            }

            switch ($field) {
                'event' { $sse.event = $value }
                'data' { [void]$sse.lines.Add($value) }
                # 'id' and 'retry' are recognised and ignored (no reconnect state to keep).
            }
            return $false
        }

        # Read in chunks and split the lines here rather than with ReadLineAsync: ReadLine
        # allocates a line of any length before the caller can look at it, so a provider that
        # never sends a newline could grow the string without limit. The chunked reader
        # enforces the per-line budget while the line is being built.
        $buffer = [char[]]::new(8192)
        $builder = New-Object System.Text.StringBuilder
        $totalChars = [long]0
        $pendingCr = $false
        $stop = $false

        while (-not $stop) {
            $readTask = $reader.ReadAsync($buffer, 0, $buffer.Length)
            try {
                $completed = $readTask.Wait([Math]::Max(1, $ChunkTimeout) * 1000, $CancellationToken)
            }
            catch {
                $inner = $_.Exception
                while ($inner.InnerException) { $inner = $inner.InnerException }
                if ($inner -is [System.OperationCanceledException]) { throw $inner }
                throw
            }
            if (-not $completed) {
                throw "Stream timed out after $ChunkTimeout seconds without new data."
            }
            $count = $readTask.GetAwaiter().GetResult()
            if ($count -le 0) { break }   # the provider closed the connection

            $totalChars += $count
            if ($totalChars -gt $MaxTotalChars) {
                throw "The event stream exceeded the $MaxTotalChars character budget for one response."
            }

            for ($index = 0; $index -lt $count; $index++) {
                $ch = $buffer[$index]
                if ($ch -eq "`r") {
                    # CR ends a line; a following LF belongs to the same terminator.
                    $stop = & $handleLine $builder.ToString()
                    [void]$builder.Clear()
                    $pendingCr = $true
                }
                elseif ($ch -eq "`n") {
                    if ($pendingCr) { $pendingCr = $false }
                    else {
                        $stop = & $handleLine $builder.ToString()
                        [void]$builder.Clear()
                    }
                }
                else {
                    $pendingCr = $false
                    if ($builder.Length -ge $MaxLineChars) {
                        throw "A single event line exceeded the $MaxLineChars character budget."
                    }
                    [void]$builder.Append($ch)
                }
                if ($stop) { break }
            }
        }

        # A stream can end without a trailing newline, and an event can end without the blank
        # line after it: both are still complete.
        if (-not $stop) {
            if ($builder.Length -gt 0) { $stop = & $handleLine $builder.ToString() }
            if (-not $stop -and $sse.lines.Count -gt 0 -and $OnEvent) {
                & $OnEvent @{ event = $sse.event; data = ($sse.lines -join "`n") }
            }
        }
    }
    finally {
        if ($reader) { $reader.Dispose() }
        elseif ($stream) { $stream.Dispose() }
    }
}

function Get-OcHttpRetryDelay {
    param($ErrorRecord, [int]$Attempt)
    try {
        $retryAfter = ([string]$ErrorRecord.Exception.Data['RetryAfter']).Trim()
        if ($retryAfter -match '^[0-9]+$') {
            $digits = $retryAfter.TrimStart('0')
            if (-not $digits) { return 0 }
            if ($digits.Length -gt 2) { return 15 }
            return [Math]::Min(15, [int]$digits)
        }
        if ($retryAfter) {
            $date = [datetime]::MinValue
            $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
            if ([datetime]::TryParse($retryAfter, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$date)) {
                $seconds = ($date - [datetime]::UtcNow).TotalSeconds
                # 15.0, not 15: PowerShell's overload resolution binds Min to its Int32 signature when
                # the first argument is an int, and a far-future date overflows that cast - the throw
                # then landed in this function's own catch and quietly returned the short backoff,
                # which is the defect, not the fix. The double overload cannot overflow.
                if ($seconds -gt 0) { return [int][Math]::Min(15.0, [Math]::Ceiling($seconds)) }
            }
        }
    } catch { }
    return [Math]::Min(10, [int][Math]::Pow(2, $Attempt))
}

function Test-OcRetryableError {
    param($ErrorRecord)

    $status = $ErrorRecord.Exception.Data['StatusCode']
    if ($status) {
        return $status -in @(408, 409, 429, 500, 502, 503, 504, 529)
    }

    $message = [string]$ErrorRecord.Exception.Message
    return ($message -match 'timed out|temporarily|connection (was )?(closed|reset)|unable to connect|name resolution|network')
}

function Invoke-OcChatWithRetry {
    param(
        [scriptblock]$Action,
        [hashtable]$State,
        [int]$MaxRetries = 3,
        [scriptblock]$OnRetry = $null
    )

    $attempt = 0
    while ($true) {
        try {
            return (& $Action)
        }
        catch {
            $errorRecord = $_
            if ($State -and $State.Emitted) {
                throw
            }
            if (-not (Test-OcRetryableError -ErrorRecord $errorRecord) -or $attempt -ge $MaxRetries) {
                throw
            }

            $delay = Get-OcHttpRetryDelay -ErrorRecord $errorRecord -Attempt $attempt
            if ($OnRetry) {
                try { & $OnRetry $attempt $delay } catch { }
            }
            Start-Sleep -Seconds $delay
            $attempt++
        }
    }
}

function Invoke-OcRestJson {
    param(
        [string]$Method = 'GET',
        [string]$Url,
        [hashtable]$Headers = @{},
        $Body = $null,
        [int]$HeaderTimeout = 60
    )

    $bodyText = $null
    if ($null -ne $Body) {
        $bodyText = ConvertTo-OcJson -InputObject $Body
    }

    $result = Invoke-OcHttp -Method $Method -Url $Url -Headers $Headers -Body $bodyText -HeaderTimeout $HeaderTimeout
    $response = $result.Response
    try {
        $text = (Read-OcHttpText -Response $response -MaxBytes 8388608 -TimeoutSeconds 120 -ThrowOnTimeout -ThrowOnTruncated).Text
    }
    finally {
        $response.Dispose()
        if ($result.Request) { $result.Request.Dispose() }
        if ($result.Linked) { $result.Linked.Dispose() }
    }

    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return ConvertFrom-OcJsonc -Text $text
}

function New-OcProviderError {
    # The existing New-OcHttpError builds the transport exception (StatusCode/StatusText/
    # Body/Url). This is the wrapper the adapters use at their final catch: it keeps the
    # readable message *and* the original exception.: a readable message for
    # the user, and the original exception (with its Data: StatusCode, RetryAfter) as the
    # inner one. Throwing a formatted string lost the structured error, so the Databricks
    # 401 refresh and the retry classifier could not see it.
    param($ErrorRecord, $Provider, $Model)

    $message = Get-OcHttpErrorMessage -ErrorRecord $ErrorRecord -Provider $Provider -Model $Model
    $data = $null
    try { $data = $ErrorRecord.Exception.Data } catch { $data = $null }
    $original = $ErrorRecord.Exception
    while ($original.InnerException) { $original = $original.InnerException }

    $wrapped = New-Object System.Exception($message, $original)
    if ($data) {
        try {
            foreach ($key in @((Get-OcDictionaryKeys -Dictionary $data))) {
                try { $wrapped.Data[$key] = $data[$key] } catch { }
            }
        }
        catch { }
    }
    return $wrapped
}

function Get-OcHttpErrorMessage {
    param($ErrorRecord, $Provider, $Model)

    $status = $ErrorRecord.Exception.Data['StatusCode']
    $body = [string]$ErrorRecord.Exception.Data['Body']
    $baseMessage = [string]$ErrorRecord.Exception.Message

    switch ($status) {
        401 {
            return "Authentication failed for provider '$($Provider.id)'. Run /connect $($Provider.id), or set the API key environment variable. $baseMessage"
        }
        403 {
            return "Access denied by provider '$($Provider.id)'. Check the key permissions or model access. $baseMessage"
        }
        404 {
            return "Endpoint or model not found. Check provider '$($Provider.id)' baseURL and model '$($Model.modelID)'. $baseMessage"
        }
        429 {
            return "Rate limited by provider '$($Provider.id)'. Wait a moment and retry. $baseMessage"
        }
    }

    if ($body -match 'tool|function') {
        return "Provider rejected tools. Set `"tools`": false on this model in your config and retry. $baseMessage"
    }

    return $baseMessage
}
