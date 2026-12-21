# Databricks CLI authentication, token cache and serving endpoint discovery.

$script:DatabricksTokenCache = @{}
$script:DatabricksModelCache = @{}

function Get-OcDatabricksIdentityKey {
    # The host alone is not the identity: the same host serves a different endpoint list - and
    # accepts a different token - for a different profile or credential, so a cache keyed only by
    # host would hand one identity's result to another. The credential is contributed as a hash,
    # so the key changes when it does without the key ever holding a secret.
    param($Provider, [string]$HostName)

    $authMode = [string]$Provider.auth
    if (-not $authMode) { $authMode = 'cli' }
    $profileName = [string]$Provider.profile
    if (-not $profileName) { $profileName = 'DEFAULT' }

    $identity = $authMode + '|' + $profileName
    if ($authMode -ne 'cli') {
        # A CLI token is not available locally before the CLI runs, so its identity is the
        # profile the CLI would use; anything else is fingerprinted from the configured key.
        $credential = ''
        try { $credential = [string](Get-OcProviderApiKey -Provider $Provider) } catch { $credential = '' }
        if (-not $credential) { $credential = [string][Environment]::GetEnvironmentVariable('DATABRICKS_TOKEN') }
        if ($credential) { $identity += '|' + (Get-OcTextFingerprint -Text $credential) }
    }
    return $HostName + '#' + $identity
}

function Get-OcDatabricksToken {
    param(
        $Provider,
        [switch]$ForceRefresh
    )

    if ($null -eq $Provider) {
        throw 'Databricks provider is not configured.'
    }

    $hostName = [string]$Provider.host
    if (-not $hostName) {
        $hostName = [Environment]::GetEnvironmentVariable('DATABRICKS_HOST')
    }
    if (-not $hostName) {
        throw 'Databricks host is missing. Run /connect databricks or set DATABRICKS_HOST.'
    }
    $hostName = $hostName.TrimEnd('/')

    $profileName = [string]$Provider.profile
    if (-not $profileName) { $profileName = 'DEFAULT' }

    $cacheKey = Get-OcDatabricksIdentityKey -Provider $Provider -HostName $hostName
    if (-not $ForceRefresh -and $script:DatabricksTokenCache.ContainsKey($cacheKey)) {
        $cached = $script:DatabricksTokenCache[$cacheKey]
        if ($cached.ExpiresAt -gt (Get-Date).AddMinutes(5)) {
            return $cached.Token
        }
    }

    $token = $null
    $expiresAt = (Get-Date).AddHours(1)
    $authMode = [string]$Provider.auth
    if (-not $authMode) { $authMode = 'cli' }

    if ($authMode -eq 'cli' -and (Test-OcCommand -Name 'databricks')) {
        $arguments = @('auth', 'token', '--profile', $profileName, '--output', 'json')
        Write-OcLog -Level 'INFO' -Message "databricks auth token profile=$profileName"
        $output = @()
        try {
            $output = Invoke-OcNativeCapture -FilePath 'databricks' -Arguments $arguments
        }
        catch {
            throw "Databricks CLI token command failed: $($_.Exception.Message). Run: databricks auth login --host $hostName --profile $profileName"
        }

        $joined = ($output -join "`n")
        $parsed = $null
        foreach ($line in @($output | Sort-Object -Descending)) {
            $trimmed = $line.Trim()
            if ($trimmed.StartsWith('{') -and $trimmed.EndsWith('}')) {
                try {
                    $parsed = ConvertFrom-OcJsonc -Text $trimmed
                    break
                }
                catch { }
            }
        }
        if ($null -eq $parsed) {
            $match = [regex]::Match($joined, '\{[\s\S]*\}')
            if ($match.Success) {
                try { $parsed = ConvertFrom-OcJsonc -Text $match.Value } catch { }
            }
        }

        if ($parsed) {
            if ($parsed.access_token) { $token = [string]$parsed.access_token }
            elseif ($parsed.token) { $token = [string]$parsed.token }
            if ($parsed.expires_on) {
                $expiresAt = Convert-OcDatabricksExpiry -Value $parsed.expires_on
                if ($null -eq $expiresAt) {
                    # Unknown validity: a window shorter than the five minutes the cache honours
                    # means this token is never cached, so the next request asks the CLI again
                    # instead of reusing a token that may already be expired. The current call
                    # still gets the token.
                    $expiresAt = (Get-Date).AddMinutes(2)
                }
            }
        }
        else {
            foreach ($line in $output) {
                $trimmed = $line.Trim()
                if ($trimmed -match '^[A-Za-z0-9_\-\.]{20,}$') {
                    $token = $trimmed
                    break
                }
            }
        }
    }
    else {
        $token = Get-OcProviderApiKey -Provider $Provider
        if (-not $token) {
            $token = [Environment]::GetEnvironmentVariable('DATABRICKS_TOKEN')
        }
    }

    if (-not $token) {
        $installHint = 'Install the Databricks CLI and run: databricks auth login --host ' + $hostName + ' --profile ' + $profileName
        if (-not (Test-OcCommand -Name 'databricks')) {
            $installHint = 'The databricks CLI was not found. Install it, or set DATABRICKS_TOKEN. ' + $installHint
        }
        throw "Databricks authentication is not available. $installHint"
    }

    $script:DatabricksTokenCache[$cacheKey] = @{
        Token     = $token
        ExpiresAt = $expiresAt
    }
    return $token
}

function Convert-OcDatabricksExpiry {
    param($Value)

    # $null means "the validity is unknown". Returning a made-up window instead - the old code used
    # one hour - put a token whose expires_on was unreadable into the cache as good for an hour, so
    # a token that had already expired kept being used. The caller applies a short validity, which
    # also means it is not cached.
    try {
        if ($Value -is [long] -or $Value -is [int] -or ([string]$Value -match '^\d+$')) {
            return Convert-OcDatabricksEpoch -Value $Value
        }
        return [datetime]::Parse([string]$Value).ToLocalTime()
    }
    catch {
        Write-OcLog -Level 'WARN' -Message 'Databricks expires_on could not be parsed; the token validity is unknown.'
        return $null
    }
}

function Convert-OcDatabricksEpoch {
    param($Value)
    try {
        $number = [double]$Value
        if ($number -gt 100000000000) { $number = $number / 1000 }
        $epoch = [datetime]::SpecifyKind([datetime]'1970-01-01', [System.DateTimeKind]::Utc)
        return $epoch.AddSeconds($number).ToLocalTime()
    }
    catch {
        return $null
    }
}

function Get-OcDatabricksHeaders {
    param($Provider, [string]$Token)

    $headers = @{
        'Authorization' = "Bearer $Token"
        'Accept'        = 'application/json'
    }
    if ($Provider -and $Provider.headers -is [System.Collections.IDictionary]) {
        foreach ($name in (Get-OcDictionaryKeys -Dictionary $Provider.headers)) { $headers[$name] = $Provider.headers[$name] }
    }
    return $headers
}

function Get-OcDatabricksModels {
    param($Provider, [switch]$ForceRefresh)

    $hostName = [string]$Provider.host
    if (-not $hostName) { $hostName = [Environment]::GetEnvironmentVariable('DATABRICKS_HOST') }
    if (-not $hostName) {
        throw 'Databricks host is missing. Run /connect databricks or set DATABRICKS_HOST.'
    }
    $hostName = $hostName.TrimEnd('/')

    # Keyed by identity as well as host: the same host serves a different endpoint list to a
    # different profile or credential, and a cached list from one identity would show endpoints
    # this user cannot call (B17).
    $cacheKey = Get-OcDatabricksIdentityKey -Provider $Provider -HostName $hostName
    if (-not $ForceRefresh -and $script:DatabricksModelCache.ContainsKey($cacheKey)) {
        $cached = $script:DatabricksModelCache[$cacheKey]
        if ($cached.Time -gt (Get-Date).AddMinutes(-10)) {
            return $cached.Models
        }
    }

    $token = Get-OcDatabricksToken -Provider $Provider
    $headers = Get-OcDatabricksHeaders -Provider $Provider -Token $token
    $models = New-Object System.Collections.Generic.List[object]
    $pageToken = $null
    $pages = 0
    $truncated = $false

    try {
        do {
            $url = "$hostName/api/2.0/serving-endpoints"
            if ($pageToken) { $url += "?page_token=$([uri]::EscapeDataString($pageToken))" }
            $response = Invoke-OcRestJson -Method 'GET' -Url $url -Headers $headers -HeaderTimeout 60
            $endpoints = @()
            if ($response -and $response.endpoints) { $endpoints = @($response.endpoints) }
            elseif ($response -is [System.Collections.IEnumerable] -and -not ($response -is [string])) { $endpoints = @($response) }

            foreach ($endpoint in $endpoints) {
                if ($null -eq $endpoint -or -not $endpoint.name) { continue }
                $ready = $true
                if ($endpoint.state -and $null -ne $endpoint.state.ready) {
                    $ready = ConvertTo-OcBool -Value $endpoint.state.ready -Default $true
                }
                if (-not $ready) { continue }

                $task = [string]$endpoint.task
                if ($task -and $task -notmatch 'llm/v1/(chat|completions)') { continue }

                $context = 128000
                if ($endpoint.config -and $endpoint.config.served_entities) {
                    $entity = @($endpoint.config.served_entities)[0]
                    if ($entity -and $entity.max_context_window_size) {
                        $context = [int]$entity.max_context_window_size
                    }
                }

                [void]$models.Add(@{
                        id      = [string]$endpoint.name
                        name    = [string]$endpoint.name
                        context = $context
                        output  = 8192
                    })
            }

            $pageToken = $null
            if ($response -and $response.next_page_token) { $pageToken = [string]$response.next_page_token }
            $pages++
        } while ($pageToken -and $pages -lt 5)

        # The page cap is a safety limit, not a complete answer: a token still pending means the
        # list stopped early and must not be presented as everything the account has (B19).
        $truncated = [bool]$pageToken
        if ($truncated) {
            Write-OcLog -Level 'WARN' -Message "Databricks discovery stopped at the $pages page cap with a next_page_token pending; the model list is partial."
        }
    }
    catch {
        Write-OcLog -Level 'WARN' -Message "Databricks REST discovery failed: $($_.Exception.Message)"
        $models = Get-OcDatabricksModelsFromCli -Provider $Provider
    }

    # The REST path yields a generic List and the CLI fallback a plain array, so
    # convert through the helper instead of assuming one of them.
    $result = ConvertTo-OcArray -Items $models
    $script:DatabricksModelCache[$cacheKey] = @{
        Time      = Get-Date
        Models    = $result
        Truncated = $truncated
    }
    return $result
}

function Test-OcDatabricksModelsPartial {
    # Whether the cached list for this identity stopped at the page cap, so a caller that presents it
    # can say it is partial instead of implying every endpoint was found (B19).
    param($Provider)

    if ($null -eq $Provider) { return $false }
    $hostName = [string]$Provider.host
    if (-not $hostName) { $hostName = [Environment]::GetEnvironmentVariable('DATABRICKS_HOST') }
    if (-not $hostName) { return $false }
    $hostName = $hostName.TrimEnd('/')
    $cacheKey = Get-OcDatabricksIdentityKey -Provider $Provider -HostName $hostName
    if (-not $script:DatabricksModelCache.ContainsKey($cacheKey)) { return $false }
    return [bool]$script:DatabricksModelCache[$cacheKey].Truncated
}

function Get-OcDatabricksModelsFromCli {
    param($Provider)

    if (-not (Test-OcCommand -Name 'databricks')) { return @() }
    $profileName = [string]$Provider.profile
    if (-not $profileName) { $profileName = 'DEFAULT' }
    try {
        $output = Invoke-OcNativeCapture -FilePath 'databricks' -Arguments @('serving-endpoints', 'list', '--profile', $profileName, '--output', 'json')
        $joined = ($output -join "`n")
        $match = [regex]::Match($joined, '\[[\s\S]*\]')
        if (-not $match.Success) { return @() }
        $items = ConvertFrom-OcJsonc -Text $match.Value
        $result = @()
        foreach ($item in @($items)) {
            if (-not $item.name) { continue }
            if ($item.state -and $null -ne $item.state.ready -and -not (ConvertTo-OcBool -Value $item.state.ready -Default $true)) { continue }
            if ($item.task -and [string]$item.task -notmatch 'llm/v1/(chat|completions)') { continue }
            $result += @{
                id      = [string]$item.name
                name    = [string]$item.name
                context = 128000
                output  = 8192
            }
        }
        return $result
    }
    catch {
        return @()
    }
}

function Get-OcOpenAiModels {
    param($Provider, [string]$Path = '/models')

    $base = [string]$Provider.baseURL
    if (-not $base) { return @() }
    $base = $base.TrimEnd('/')
    $url = $base + $Path

    $headers = @{}
    $key = Get-OcProviderApiKey -Provider $Provider
    if ($key) { $headers['Authorization'] = "Bearer $key" }
    foreach ($name in (Get-OcDictionaryKeys -Dictionary $Provider.headers)) { $headers[$name] = $Provider.headers[$name] }

    $response = Invoke-OcRestJson -Method 'GET' -Url $url -Headers $headers -HeaderTimeout 30
    $items = @()
    if ($response -and $response.data) { $items = @($response.data) }
    elseif ($response -is [System.Collections.IEnumerable] -and -not ($response -is [string])) { $items = @($response) }

    $result = @()
    foreach ($item in $items) {
        if ($null -eq $item) { continue }
        $id = $null
        if ($item.id) { $id = [string]$item.id }
        elseif ($item.name) { $id = [string]$item.name }
        if (-not $id) { continue }
        $context = 128000
        if ($item.context_length) { $context = [int]$item.context_length }
        elseif ($item.max_context_length) { $context = [int]$item.max_context_length }
        $output = 8192
        if ($item.top_provider -and $item.top_provider.max_completion_tokens) {
            $output = [int]$item.top_provider.max_completion_tokens
        }
        $result += @{
            id      = $id
            name    = if ($item.name) { [string]$item.name } else { $id }
            context = $context
            output  = $output
        }
    }
    return $result
}

function Get-OcOllamaModels {
    param($Provider)

    $base = [string]$Provider.baseURL
    if (-not $base) { return @() }
    $base = $base.TrimEnd('/')
    if ($base -match '/v1$') { $base = $base.Substring(0, $base.Length - 3) }
    $url = "$base/api/tags"

    $response = Invoke-OcRestJson -Method 'GET' -Url $url -HeaderTimeout 20
    $items = @()
    if ($response -and $response.models) { $items = @($response.models) }
    $result = @()
    foreach ($item in $items) {
        if (-not $item.name) { continue }
        $result += @{
            id      = [string]$item.name
            name    = [string]$item.name
            context = 8192
            output  = 4096
        }
    }
    return $result
}

function Connect-OcDatabricks {
    param($Provider = $null)

    if (-not (Test-OcCommand -Name 'databricks')) {
        throw @'
The databricks CLI is not installed or not on PATH.
Install it from https://docs.databricks.com/dev-tools/cli/install.html, then run:
  databricks auth login --host https://your-workspace.cloud.databricks.com --profile DEFAULT
Alternatively set DATABRICKS_HOST and DATABRICKS_TOKEN and skip /connect.
'@
    }

    $defaultHost = [Environment]::GetEnvironmentVariable('DATABRICKS_HOST')
    if ($Provider -and $Provider.host) { $defaultHost = $Provider.host }
    $hostInput = Read-Host "Databricks workspace URL$(if ($defaultHost) { " [$defaultHost]" })"
    if ([string]::IsNullOrWhiteSpace($hostInput)) { $hostInput = $defaultHost }
    if (-not $hostInput) { throw 'Databricks workspace URL is required.' }
    $hostInput = $hostInput.TrimEnd('/')
    if ($hostInput -notmatch '^https?://') { $hostInput = "https://$hostInput" }

    $defaultProfile = 'DEFAULT'
    if ($Provider -and $Provider.profile) { $defaultProfile = $Provider.profile }
    $profileInput = Read-Host "Databricks CLI profile [$defaultProfile]"
    if ([string]::IsNullOrWhiteSpace($profileInput)) { $profileInput = $defaultProfile }

    Write-OcInfo "Starting Databricks OAuth login for $hostInput (profile: $profileInput)..."
    & databricks auth login --host $hostInput --profile $profileInput
    if ($LASTEXITCODE -ne 0) {
        throw "Databricks login failed with exit code $LASTEXITCODE."
    }

    $config = Get-OcConfig
    if (-not $config.providers.ContainsKey('databricks')) {
        $config.providers['databricks'] = Normalize-OcProvider -Id 'databricks' -Raw $null -Builtin (Get-OcBuiltinProviders).databricks
    }
    $db = $config.providers['databricks']
    $db.host = $hostInput
    $db.profile = $profileInput
    $db.auth = 'cli'
    $db.baseURL = "$hostInput/serving-endpoints"

    $token = Get-OcDatabricksToken -Provider $db -ForceRefresh
    Write-OcSuccess 'Databricks token acquired.'

    $models = @(Get-OcDatabricksModels -Provider $db -ForceRefresh)
    foreach ($item in $models) {
        if (-not $db.models.ContainsKey($item.id)) {
            $db.models[$item.id] = @{
                id          = $item.id
                modelID     = $item.id
                name        = $item.name
                context     = $item.context
                output      = $item.output
                tools       = $true
                reasoning   = $false
                # Same rule as OpenAI-compatible discovery: an endpoint topt found on its own
                # gets no invented temperature. Several Databricks serving endpoints reject it.
                temperature = $null
                headers     = @{}
                body        = @{}
            }
        }
    }

    Write-OcInfo "Found $($models.Count) chat endpoint(s)."
    $modelIndex = 0
    foreach ($item in $models | Select-Object -First 20) {
        $modelIndex++
        Write-OcColorLine -Text ("    [$modelIndex] " + $item.id) -Color 'muted'
    }

    $save = Read-Host 'Save this connection to your user config? [Y/n]'
    if ($save -notmatch '^(n|no)$') {
        $path = Save-OcUserConfig -Patch @{
            providers = @{
                databricks = @{
                    type    = 'databricks'
                    host    = $hostInput
                    profile = $profileInput
                    auth    = 'cli'
                }
            }
        }
        Write-OcSuccess "Saved Databricks connection to $path"
    }

    if ($models.Count -gt 0) {
        $pick = Read-Host "Set model now? Enter number or id, or press Enter to skip"
        if ($pick) {
            $pick = $pick -replace '^databricks/', ''
            $chosen = $null
            if ($pick -match '^\d+$') {
                $index = [int]$pick - 1
                if ($index -ge 0 -and $index -lt $models.Count) { $chosen = [string]$models[$index].id }
            }
            elseif ($db.models.ContainsKey($pick)) {
                $chosen = $pick
            }
            if ($chosen) {
                $config.model = "databricks/$chosen"
                # The pick has to be persisted, not only set on the in-memory config: the connection
                # above was just saved, and a model that lived only in this session was lost on the
                # next start, which is the opposite of what the wizard promises (C07).
                try {
                    [void](Save-OcUserConfig -Patch @{ model = $config.model })
                    Write-OcSuccess "Model set to $($config.model)"
                }
                catch {
                    Write-OcColorLine -Text ("Model set to $($config.model) for this session, but saving it failed: " + $_.Exception.Message) -Color 'muted'
                }
            }
        }
    }
}
