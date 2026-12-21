# Configuration discovery, merging, provider normalization and model resolution.

$script:Config = $null
$script:ProjectRoot = $null
$script:ModelCache = @{}

function Get-OcDefaultConfig {
    return @{
        model       = $null
        smallModel  = $null
        providers   = @{}
        agents      = @{
            build   = @{
                description = 'Full-access coding agent'
                tools       = $null
                permission  = @{}
                model       = $null
            }
            plan    = @{
                description = 'Read-only planning agent'
                tools       = $null
                permission  = @{
                    edit  = 'deny'
                    write = 'deny'
                    bash  = 'ask'
                }
                model       = $null
            }
            explore = @{
                description = 'Read-only exploration subagent'
                tools       = @('read', 'grep', 'glob', 'list')
                permission  = @{}
                model       = $null
            }
            'topt-docs' = @{
                description = 'Read-only local text evidence'; tools = @('read','list','glob','grep','finddoc'); permission = @{ edit='deny'; write='deny'; bash='deny'; git='deny'; webfetch='deny'; websearch='deny'; task='deny' }; model = $null
            }
            review  = @{
                description = 'Read-only code review subagent'
                tools       = @('read', 'grep', 'glob', 'list')
                permission  = @{
                    edit  = 'deny'
                    write = 'deny'
                    bash  = 'deny'
                }
                model       = $null
            }
        }
        permissions = @{
            read       = 'allow'
            grep       = 'allow'
            glob       = 'allow'
            list       = 'allow'
            edit       = 'ask'
            write      = 'ask'
            bash       = 'ask'
            webfetch   = 'ask'
            external_directory = 'ask'
            sensitive  = 'ask'
            git        = @{
                status = 'allow'
                diff   = 'allow'
                log    = 'allow'
                show   = 'allow'
                branch = 'allow'
                commit = 'ask'
            }
            propose    = 'ask'
            task       = 'allow'
            skill      = 'allow'
            memory     = 'allow'
            todowrite  = 'allow'
            todoread   = 'allow'
            question   = 'allow'
        }
        mcp         = @{}
        plugins     = @()
        skills      = @{
            paths = @()
            builtinEnabled = $true
        }
        memory      = @{
            enabled    = $true
            autoInject = 5
            autoExtract = $false
        }
        instructions = @('AGENTS.md', 'CLAUDE.md', '.opencode/AGENTS.md')
        security     = @{
            sensitivePatterns = @(
                '**/.env',
                '**/.env.*',
                '**/*.pem',
                '**/*.key',
                '**/id_rsa',
                '**/id_rsa.*',
                # Common key types and package-manager credential files. These were missing, so
                # reading one of them did not raise the extra confirmation a secret should.
                '**/id_ed25519',
                '**/id_ed25519.*',
                '**/id_ecdsa',
                '**/id_ecdsa.*',
                '**/id_dsa',
                '**/id_dsa.*',
                '**/*.ppk',
                '**/*.jks',
                '**/*.keystore',
                '**/.netrc',
                '**/_netrc',
                '**/.npmrc',
                '**/.pypirc',
                '**/.htpasswd',
                '**/.pgpass',
                '**/.dockercfg',
                '**/.docker/config.json',
                '**/.aws/credentials',
                '**/.git-credentials',
                '**/*.pfx',
                '**/*.p12',
                '**/secrets.*'
            )
        }
        ui           = @{
            theme        = 'dark'
            language     = 'en'
            showUsage    = $true
            showThinking = $true
            banner       = $true
            expandDetails = $false
            webPermissionPrompt = $false
            # Extra host names the web UI may be reached through (comma separated).
            # Loopback addresses are always allowed; anything else has to be opted in.
            webAllowedHosts = ''
        }
        options      = @{
            maxSteps            = 40
            requestTimeout      = 300
            chunkTimeout        = 180
            questionTimeout     = 600
            maxToolOutput       = 50000
            maxToolOutputLines  = 2000
            maxToolOutputCeiling = 100000
            maxReadLines        = 2000
            maxReadLineLength   = 2000
            bashTimeout         = 120000
            maxAttachChars      = 200000
            maxDiffChars        = 12000
            maxSkillBody        = 50000
            maxInstructionChars = 20000
            undo                = $true
            maxSubagentSteps    = 15
            compactionThreshold = 0.85
            autoLint            = $true
            reasoningEffort     = 'default'
        }
        search       = @{
            provider   = 'duckduckgo'
            apiKey     = $null
            baseURL    = $null
            maxResults = 8
        }
        configFiles  = @()
        projectRoot  = $null
    }
}

function Get-OcBuiltinProviders {
    return @{
        openai     = @{
            name    = 'OpenAI'
            type    = 'openai'
            baseURL = 'https://api.openai.com/v1'
            env     = @('OPENAI_API_KEY')
            models  = @{
                'gpt-4o'       = @{ name = 'GPT-4o'; context = 128000; output = 16384; tools = $true }
                'gpt-4o-mini'  = @{ name = 'GPT-4o mini'; context = 128000; output = 16384; tools = $true }
                'gpt-4.1'      = @{ name = 'GPT-4.1'; context = 1000000; output = 32768; tools = $true }
                'gpt-4.1-mini' = @{ name = 'GPT-4.1 mini'; context = 1000000; output = 32768; tools = $true }
                'o3-mini'      = @{ name = 'o3-mini'; context = 200000; output = 100000; tools = $true; reasoning = $true; temperature = $null }
            }
        }
        anthropic  = @{
            name    = 'Anthropic'
            type    = 'anthropic'
            baseURL = 'https://api.anthropic.com'
            env     = @('ANTHROPIC_API_KEY')
            models  = @{
                'claude-sonnet-4-5' = @{ name = 'Claude Sonnet 4.5'; context = 200000; output = 8192; tools = $true }
                'claude-opus-4-1'   = @{ name = 'Claude Opus 4.1'; context = 200000; output = 8192; tools = $true }
                'claude-haiku-4-5'  = @{ name = 'Claude Haiku 4.5'; context = 200000; output = 8192; tools = $true }
            }
        }
        deepseek   = @{
            name    = 'DeepSeek'
            type    = 'openai'
            baseURL = 'https://api.deepseek.com/v1'
            env     = @('DEEPSEEK_API_KEY')
            models  = @{
                'deepseek-chat'     = @{ name = 'DeepSeek Chat'; context = 128000; output = 8192; tools = $true }
                'deepseek-reasoner' = @{ name = 'DeepSeek Reasoner'; context = 128000; output = 8192; tools = $false; reasoning = $true; temperature = $null }
            }
        }
        openrouter = @{
            name    = 'OpenRouter'
            type    = 'openai'
            baseURL = 'https://openrouter.ai/api/v1'
            env     = @('OPENROUTER_API_KEY')
            models  = @{}
            headers = @{
                'HTTP-Referer' = 'https://github.com/anomalyco/opencode'
                'X-Title'      = 'topt'
            }
        }
        ollama     = @{
            name       = 'Ollama'
            type       = 'openai'
            baseURL    = 'http://127.0.0.1:11434/v1'
            env        = @()
            models     = @{}
            requiresKey = $false
            discover   = 'ollama'
        }
        lmstudio   = @{
            name       = 'LM Studio'
            type       = 'openai'
            baseURL    = 'http://127.0.0.1:1234/v1'
            env        = @()
            models     = @{}
            requiresKey = $false
            discover   = 'openai'
        }
        vllm       = @{
            name       = 'vLLM'
            type       = 'openai'
            baseURL    = 'http://127.0.0.1:8000/v1'
            env        = @()
            models     = @{}
            requiresKey = $false
            discover   = 'openai'
        }
        databricks = @{
            name        = 'Databricks'
            type        = 'databricks'
            env         = @('DATABRICKS_TOKEN')
            auth        = 'cli'
            models      = @{}
            requiresKey = $false
            discover    = 'databricks'
        }
    }
}

function Get-OcDefaultBaseUrl {
    param([string]$ProviderId)
    switch ($ProviderId) {
        'openai' { return 'https://api.openai.com/v1' }
        'anthropic' { return 'https://api.anthropic.com' }
        'deepseek' { return 'https://api.deepseek.com/v1' }
        'openrouter' { return 'https://openrouter.ai/api/v1' }
        'ollama' { return 'http://127.0.0.1:11434/v1' }
        'lmstudio' { return 'http://127.0.0.1:1234/v1' }
        'vllm' { return 'http://127.0.0.1:8000/v1' }
        default { return $null }
    }
}

function Normalize-OcModels {
    param(
        [string]$ProviderId,
        $RawModels,
        $BuiltinModels
    )

    $result = @{}
    if ($BuiltinModels) {
        foreach ($key in (Get-OcDictionaryKeys -Dictionary $BuiltinModels)) {
            $result[$key] = Copy-OcModelDefinition -Key $key -Raw $BuiltinModels[$key]
        }
    }

    if ($null -ne $RawModels) {
        if ($RawModels -is [System.Collections.IDictionary]) {
            foreach ($key in (Get-OcDictionaryKeys -Dictionary $RawModels)) {
                $raw = $RawModels[$key]
                if ($raw -is [string]) {
                    $raw = @{ name = [string]$raw }
                }
                if ($null -eq $raw) { $raw = @{} }
                $result[[string]$key] = Copy-OcModelDefinition -Key ([string]$key) -Raw $raw
            }
        }
        elseif ($RawModels -is [System.Collections.IEnumerable] -and -not ($RawModels -is [string])) {
            foreach ($item in $RawModels) {
                if ($item -is [string]) {
                    $result[$item] = Copy-OcModelDefinition -Key $item -Raw @{}
                }
            }
        }
    }

    return $result
}

function Copy-OcModelDefinition {
    param([string]$Key, $Raw)

    if ($null -eq $Raw) { $Raw = @{} }
    $modelId = $Key
    if ($Raw.modelID) { $modelId = [string]$Raw.modelID }
    elseif ($Raw.id) { $modelId = [string]$Raw.id }

    $context = 128000
    if ($Raw.context) { $context = [int]$Raw.context }
    elseif ($Raw.limit -and $Raw.limit.context) { $context = [int]$Raw.limit.context }

    $output = 8192
    if ($Raw.output) { $output = [int]$Raw.output }
    elseif ($Raw.limit -and $Raw.limit.output) { $output = [int]$Raw.limit.output }

    $tools = $true
    if ($Raw.ContainsKey('tools')) { $tools = ConvertTo-OcBool -Value $Raw.tools -Default $true }
    elseif ($Raw.capabilities -and $Raw.capabilities.ContainsKey('tools')) {
        $tools = ConvertTo-OcBool -Value $Raw.capabilities.tools -Default $true
    }

    $reasoning = $false
    if ($Raw.ContainsKey('reasoning')) { $reasoning = ConvertTo-OcBool -Value $Raw.reasoning }

    $cache = $null
    if ($Raw.ContainsKey('cache')) { $cache = ConvertTo-OcBool -Value $Raw.cache -Default $true }
    elseif ($Raw.ContainsKey('promptCache')) { $cache = ConvertTo-OcBool -Value $Raw.promptCache -Default $true }

    $temperature = 0.2
    if ($Raw.ContainsKey('temperature')) {
        if ($null -eq $Raw.temperature) { $temperature = $null }
        else { $temperature = [double]$Raw.temperature }
    }

    $headers = @{}
    if ($Raw.headers -is [System.Collections.IDictionary]) { $headers = $Raw.headers }
    $body = @{}
    if ($Raw.body -is [System.Collections.IDictionary]) { $body = $Raw.body }

    return @{
        id          = $Key
        modelID     = $modelId
        name        = if ($Raw.name) { [string]$Raw.name } else { $Key }
        context     = $context
        output      = $output
        tools       = $tools
        reasoning   = $reasoning
        cache       = $cache
        temperature = $temperature
        headers     = $headers
        body        = $body
    }
}

function Normalize-OcProvider {
    param(
        [string]$Id,
        $Raw,
        $Builtin
    )

    $provider = @{
        id          = $Id
        name        = $Id
        type        = 'openai'
        baseURL     = $null
        apiKey      = $null
        apiKeyEnv   = @()
        headers     = @{}
        body        = @{}
        models      = @{}
        settings    = @{}
        auth        = 'key'
        host        = $null
        profile     = $null
        enabled     = $true
        requiresKey = $true
        discover    = $null
    }

    if ($Builtin) { $provider = Merge-OcConfig -Base $provider -Overlay $Builtin }
    if ($Raw) { $provider = Merge-OcConfig -Base $provider -Overlay $Raw }

    if (-not $provider.name) { $provider.name = $Id }

    # opencode V2 settings and V1 options.
    if ($provider.settings -is [System.Collections.IDictionary]) {
        if (-not $provider.baseURL -and $provider.settings.baseURL) {
            $provider.baseURL = $provider.settings.baseURL
        }
    }
    if ($provider.options -is [System.Collections.IDictionary]) {
        if (-not $provider.baseURL -and $provider.options.baseURL) {
            $provider.baseURL = $provider.options.baseURL
        }
        if (-not $provider.apiKey -and $provider.options.apiKey) {
            $provider.apiKey = $provider.options.apiKey
        }
    }

    # Protocol inference.
    if ($Raw -and $Raw.ContainsKey('type') -and $Raw.type) {
        $provider.type = [string]$Raw.type
    }
    elseif ($Raw -and $Raw.package) {
        $package = [string]$Raw.package
        if ($package -match 'anthropic') { $provider.type = 'anthropic' }
        elseif ($package -match 'openai|azure|openrouter|google') { $provider.type = 'openai' }
    }
    elseif ($Id -eq 'databricks' -or ($Raw -and ($Raw.host -or $Raw.profile))) {
        $provider.type = 'databricks'
    }
    elseif ($Builtin -and $Builtin.type) {
        $provider.type = [string]$Builtin.type
    }

    # Credential environment names.
    if ($provider.ContainsKey('env') -and $provider.env) {
        $provider.apiKeyEnv = @($provider.env)
    }
    if ($provider.apiKeyEnv -is [string]) { $provider.apiKeyEnv = @($provider.apiKeyEnv) }

    # Base URL.
    if (-not $provider.baseURL) {
        $provider.baseURL = Get-OcDefaultBaseUrl -ProviderId $Id
    }
    if ($provider.baseURL) {
        $provider.baseURL = ([string]$provider.baseURL).TrimEnd('/')
    }

    # Databricks specifics.
    if ($provider.type -eq 'databricks') {
        if (-not $provider.host) {
            $provider.host = [Environment]::GetEnvironmentVariable('DATABRICKS_HOST')
        }
        if (-not $provider.profile) {
            $provider.profile = [Environment]::GetEnvironmentVariable('DATABRICKS_CONFIG_PROFILE')
        }
        if (-not $provider.profile) { $provider.profile = 'DEFAULT' }
        if ($provider.host) { $provider.host = ([string]$provider.host).TrimEnd('/') }
        if (-not $provider.baseURL -and $provider.host) {
            $provider.baseURL = "$($provider.host)/serving-endpoints"
        }
        if (-not $provider.ContainsKey('auth') -or -not $provider.auth) { $provider.auth = 'cli' }
    }

    # Local providers do not require a key.
    if ($Id -in @('ollama', 'lmstudio', 'vllm')) {
        $provider.requiresKey = $false
        if (-not $provider.apiKey) { $provider.apiKey = 'local' }
    }
    if ($provider.baseURL -match '^https?://(127\.0\.0\.1|localhost)') {
        $provider.requiresKey = $false
    }

    $builtinModels = $null
    if ($Builtin -and $Builtin.models) { $builtinModels = $Builtin.models }
    $provider.models = Normalize-OcModels -ProviderId $Id -RawModels $provider.models -BuiltinModels $builtinModels

    # Do not keep unknown nested objects in the hot path.
    if ($provider.settings -isnot [System.Collections.IDictionary]) { $provider.settings = @{} }
    if ($provider.headers -isnot [System.Collections.IDictionary]) { $provider.headers = @{} }
    if ($provider.body -isnot [System.Collections.IDictionary]) { $provider.body = @{} }

    return $provider
}

function Get-OcProviderApiKey {
    param($Provider)

    if ($null -eq $Provider) { return $null }

    if ($Provider.apiKey) {
        $rawKey = [string]$Provider.apiKey
        if ($rawKey.StartsWith('dpapi:')) {
            $expanded = Unprotect-OcSecret -Value $rawKey
        }
        else {
            $expanded = Expand-OcEnvTemplate -Value $rawKey
        }
        if ($expanded) { return $expanded }
    }

    foreach ($name in @($Provider.apiKeyEnv)) {
        if ([string]::IsNullOrEmpty($name)) { continue }
        $value = [Environment]::GetEnvironmentVariable([string]$name)
        if ($value) { return $value }
    }

    $defaultName = ([string]$Provider.id).ToUpperInvariant() -replace '[^A-Z0-9]', '_'
    if ($defaultName) {
        $value = [Environment]::GetEnvironmentVariable("${defaultName}_API_KEY")
        if ($value) { return $value }
    }

    if ($Provider.type -eq 'databricks') {
        $value = [Environment]::GetEnvironmentVariable('DATABRICKS_TOKEN')
        if ($value) { return $value }
    }

    switch ($Provider.id) {
        'openai' { return [Environment]::GetEnvironmentVariable('OPENAI_API_KEY') }
        'anthropic' { return [Environment]::GetEnvironmentVariable('ANTHROPIC_API_KEY') }
        'deepseek' { return [Environment]::GetEnvironmentVariable('DEEPSEEK_API_KEY') }
        'openrouter' { return [Environment]::GetEnvironmentVariable('OPENROUTER_API_KEY') }
        'databricks' { return [Environment]::GetEnvironmentVariable('DATABRICKS_TOKEN') }
    }

    return $null
}

function Test-OcProviderAvailable {
    param($Provider)

    if ($null -eq $Provider) { return $false }
    if ($Provider.enabled -eq $false) { return $false }
    if (Get-OcProviderApiKey -Provider $Provider) { return $true }
    if ($Provider.requiresKey -eq $false) { return $true }
    if ($Provider.type -eq 'databricks') {
        if ($Provider.host) { return $true }
        if (Test-OcCommand -Name 'databricks') { return $true }
    }
    if ($Provider.id -in @('ollama', 'lmstudio', 'vllm')) { return $true }
    return $false
}

function New-OcModelObject {
    param($Provider, [string]$Key, $Definition)

    return @{
        provider       = $Provider.id
        providerType   = $Provider.type
        providerConfig = $Provider
        id             = $Key
        modelID        = $Definition.modelID
        name           = $Definition.name
        context        = $Definition.context
        output         = $Definition.output
        tools          = $Definition.tools
        reasoning      = $Definition.reasoning
        temperature    = $Definition.temperature
        headers        = $Definition.headers
        body           = $Definition.body
        display        = ('{0}/{1}' -f $Provider.id, $Key)
    }
}

function Get-OcAvailableModels {
    param([switch]$IncludeUnavailable)

    $config = Get-OcConfig
    $models = New-Object System.Collections.Generic.List[object]

    foreach ($providerId in ((Get-OcDictionaryKeys -Dictionary $config.providers) | Sort-Object)) {
        $provider = $config.providers[$providerId]
        if (-not $IncludeUnavailable -and -not (Test-OcProviderAvailable -Provider $provider)) { continue }
        foreach ($key in ((Get-OcDictionaryKeys -Dictionary $provider.models) | Sort-Object)) {
            $definition = $provider.models[$key]
            [void]$models.Add((New-OcModelObject -Provider $provider -Key $key -Definition $definition))
        }
    }

    return $models.ToArray()
}

function Resolve-OcModel {
    param([string]$Reference)

    $config = Get-OcConfig
    $referenceText = $Reference
    if (-not $referenceText) { $referenceText = $config.model }

    if (-not $referenceText) {
        $available = @(Get-OcAvailableModels)
        if ($available.Count -eq 0) {
            throw 'No provider is configured. Set an API key or run /connect, then choose a model with /model.'
        }
        return $available[0]
    }

    $providerId = $null
    $modelKey = $referenceText
    $slash = $referenceText.IndexOf('/')
    if ($slash -gt 0) {
        $providerId = $referenceText.Substring(0, $slash)
        $modelKey = $referenceText.Substring($slash + 1)
    }

    if ($providerId) {
        if (-not $config.providers.ContainsKey($providerId)) {
            throw "Unknown provider '$providerId'. Add it under providers in your config, or run /connect."
        }
        $provider = $config.providers[$providerId]
        if (-not $provider.models.ContainsKey($modelKey)) {
            # Try a dynamic refresh once.
            try { [void](Update-OcProviderModels -ProviderId $providerId) }
            catch {
                Write-OcLogOnce -Key "provider-model-refresh:$providerId" -Message "provider '$providerId': model refresh failed: $($_.Exception.Message)"
            }
            $provider = $config.providers[$providerId]
        }
        if (-not $provider.models.ContainsKey($modelKey)) {
            $known = @((Get-OcDictionaryKeys -Dictionary $provider.models) | Sort-Object) -join ', '
            throw "Unknown model '$modelKey' for provider '$providerId'. Available: $known"
        }
        return New-OcModelObject -Provider $provider -Key $modelKey -Definition $provider.models[$modelKey]
    }

    $foundModels = New-Object System.Collections.Generic.List[object]
    foreach ($providerKey in (Get-OcDictionaryKeys -Dictionary $config.providers)) {
        $provider = $config.providers[$providerKey]
        if ($provider.models.ContainsKey($modelKey)) {
            [void]$foundModels.Add((New-OcModelObject -Provider $provider -Key $modelKey -Definition $provider.models[$modelKey]))
        }
    }
    if ($foundModels.Count -eq 1) { return $foundModels[0] }
    if ($foundModels.Count -gt 1) {
        $names = ($foundModels | ForEach-Object { $_.display }) -join ', '
        throw "Model name '$modelKey' is ambiguous. Use one of: $names"
    }

    throw "Unknown model '$referenceText'. Use /models to list configured models."
}

function Get-OcConfig {
    if ($null -eq $script:Config) {
        throw 'Configuration is not initialized. Call Initialize-OcConfig first.'
    }
    return $script:Config
}

function Get-OcOptionLimit {
    # Reads options.<Key>, falling back to Default when unset. Character caps treat
    # 0 as "unlimited", so callers must check the value before truncating.
    param([string]$Key, [int]$Default)

    $value = $null
    try {
        $config = Get-OcConfig
        if ($config -and $config.options -is [System.Collections.IDictionary] -and $config.options.Contains($Key)) {
            $value = $config.options[$Key]
        }
    }
    catch {
        $value = $null
    }
    if ($null -eq $value) { return $Default }
    return [int]$value
}

function Get-OcProjectRoot {
    if (-not $script:ProjectRoot) { return (Get-Location).Path }
    return $script:ProjectRoot
}

function Get-OcUserConfigPath {
    return (Join-Path (Get-OcDataDir) 'config.json')
}

function Get-OcConfigFiles {
    param([string]$ProjectRoot, [string]$Explicit)

    $files = New-Object System.Collections.Generic.List[string]
    $userDir = Get-OcDataDir

    foreach ($name in @('config.jsonc', 'config.json')) {
        $path = Join-Path $userDir $name
        if (Test-Path -LiteralPath $path) { [void]$files.Add($path) }
    }

    foreach ($name in @('opencode.jsonc', 'opencode.json')) {
        $path = Join-Path $ProjectRoot $name
        if (Test-Path -LiteralPath $path) { [void]$files.Add($path) }
    }

    foreach ($name in @('opencode.jsonc', 'opencode.json')) {
        $path = Join-Path (Join-Path $ProjectRoot '.opencode') $name
        if (Test-Path -LiteralPath $path) { [void]$files.Add($path) }
    }

    if ($Explicit) {
        $path = Resolve-OcPath -Path $Explicit -Base $ProjectRoot
        if (-not (Test-Path -LiteralPath $path)) {
            throw "Config file not found: $path"
        }
        [void]$files.Add($path)
    }

    return $files.ToArray()
}

function Get-OcTrustedProjectsPath {
    return (Join-Path (Get-OcDataDir) 'trusted.json')
}

function Get-OcTrustedProjects {
    $path = Get-OcTrustedProjectsPath
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $raw = Read-OcJsonFile -Path $path
    }
    catch {
        return @()
    }
    $list = @()
    foreach ($item in @($raw)) {
        if (-not $item) { continue }
        $list += [string]$item
    }
    return $list
}

function Test-OcProjectTrusted {
    param([string]$ProjectRoot)

    if (-not $ProjectRoot) { return $false }
    $full = [System.IO.Path]::GetFullPath($ProjectRoot)
    foreach ($item in @(Get-OcTrustedProjects)) {
        if (-not $item) { continue }
        try {
            if ([string]::Equals([System.IO.Path]::GetFullPath($item), $full, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        catch { }
    }
    return $false
}

function Add-OcTrustedProject {
    param([string]$ProjectRoot)

    if (-not $ProjectRoot) { return $false }
    $full = [System.IO.Path]::GetFullPath($ProjectRoot)
    if (Test-OcProjectTrusted -ProjectRoot $full) { return $true }
    $list = @(Get-OcTrustedProjects)
    $list += $full
    $json = (ConvertTo-OcJson -InputObject $list -Pretty) + [Environment]::NewLine
    Write-OcTextFile -Path (Get-OcTrustedProjectsPath) -Text $json
    Write-OcLog -Level 'INFO' -Message "trusted project $full"
    return $true
}

function Get-OcConfigFileLevel {
    # Free text is the user's own choice (the data directory files, or -Config).
    # Anything inside the project is 'project' level: a cloned repository must not be
    # able to execute code just by shipping a config file.
    param([string]$Path, [string]$ProjectRoot, [string]$Explicit)

    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        $userDir = Get-OcDataDir
        foreach ($name in @('config.jsonc', 'config.json')) {
            $candidate = [System.IO.Path]::GetFullPath((Join-Path $userDir $name))
            if ([string]::Equals($candidate, $full, [System.StringComparison]::OrdinalIgnoreCase)) { return 'user' }
        }
        if ($Explicit) {
            $explicitFull = [System.IO.Path]::GetFullPath((Resolve-OcPath -Path $Explicit -Base $ProjectRoot))
            if ([string]::Equals($explicitFull, $full, [System.StringComparison]::OrdinalIgnoreCase)) { return 'user' }
        }
    }
    catch { }
    return 'project'
}

function Import-OcOpenCodeConfig {
    param($Raw)

    if ($null -eq $Raw) { return @{} }
    $mapped = @{}

    if ($Raw.model) { $mapped.model = $Raw.model }
    if ($Raw.small_model) { $mapped.smallModel = $Raw.small_model }
    if ($Raw.smallModel) { $mapped.smallModel = $Raw.smallModel }

    if ($Raw.providers -is [System.Collections.IDictionary]) {
        $mapped.providers = $Raw.providers
    }
    elseif ($Raw.provider -is [System.Collections.IDictionary]) {
        $providers = @{}
        foreach ($id in (Get-OcDictionaryKeys -Dictionary $Raw.provider)) {
            $item = $Raw.provider[$id]
            $copy = @{}
            if ($item -is [System.Collections.IDictionary]) {
                foreach ($key in (Get-OcDictionaryKeys -Dictionary $item)) { $copy[$key] = $item[$key] }
                if ($item.options -is [System.Collections.IDictionary]) {
                    if ($item.options.baseURL) { $copy.baseURL = $item.options.baseURL }
                    if ($item.options.apiKey) { $copy.apiKey = $item.options.apiKey }
                    if ($item.options.headers) { $copy.headers = $item.options.headers }
                }
                if ($item.npm) { $copy.package = $item.npm }
            }
            $providers[$id] = $copy
        }
        $mapped.providers = $providers
    }

    if ($Raw.agents -is [System.Collections.IDictionary]) {
        $mapped.agents = $Raw.agents
    }
    elseif ($Raw.agent -is [System.Collections.IDictionary]) {
        $mapped.agents = $Raw.agent
    }

    if ($Raw.permissions -is [System.Collections.IDictionary]) {
        $mapped.permissions = $Raw.permissions
    }
    elseif ($Raw.permission -is [System.Collections.IDictionary]) {
        $mapped.permissions = $Raw.permission
    }

    if ($Raw.mcp -is [System.Collections.IDictionary]) { $mapped.mcp = $Raw.mcp }
    if ($Raw.instructions) { $mapped.instructions = @($Raw.instructions) }

    $pluginList = @()
    if ($Raw.plugins) { $pluginList += @($Raw.plugins) }
    if ($Raw.plugin) { $pluginList += @($Raw.plugin) }
    $psPlugins = @()
    foreach ($item in $pluginList) {
        if ($item -is [string] -and $item -match '\.ps1$') { $psPlugins += $item }
        elseif ($item -is [System.Collections.IDictionary] -and $item.path -match '\.ps1$') { $psPlugins += $item.path }
    }
    if ($psPlugins.Count -gt 0) { $mapped.plugins = $psPlugins }

    if ($Raw.skills) {
        if ($Raw.skills -is [System.Collections.IDictionary]) {
            $mapped.skills = $Raw.skills
        }
        elseif ($Raw.skills -is [System.Collections.IEnumerable] -and -not ($Raw.skills -is [string])) {
            $mapped.skills = @{ paths = @($Raw.skills) }
        }
    }

    if ($Raw.ui -is [System.Collections.IDictionary]) { $mapped.ui = $Raw.ui }
    if ($Raw.options -is [System.Collections.IDictionary]) { $mapped.options = $Raw.options }
    if ($Raw.memory -is [System.Collections.IDictionary]) { $mapped.memory = $Raw.memory }
    if ($Raw.security -is [System.Collections.IDictionary]) { $mapped.security = $Raw.security }
    if ($Raw.search -is [System.Collections.IDictionary]) { $mapped.search = $Raw.search }

    return $mapped
}

function Remove-OcUntrustedProjectFields {
    # Fields that run code, move credentials or weaken the safety net only apply once
    # the workspace is trusted: plugins and MCP servers are external processes,
    # permission rules (global and per agent) decide what runs, security holds the
    # sensitive patterns, search decides where queries go, instructions read files into
    # the system prompt, and a provider baseURL/host/apiKey decides where requests and
    # keys are sent.
    param($Mapped)

    $skipped = @()
    if ($null -eq $Mapped -or $Mapped -isnot [System.Collections.IDictionary]) { return $skipped }
    if ($Mapped.Contains('validation')) { $Mapped.Remove('validation'); $skipped += 'validation' }

    foreach ($key in @('plugins', 'mcp', 'permission', 'permissions', 'security', 'search', 'instructions')) {
        if ($Mapped.Contains($key)) {
            $Mapped.Remove($key)
            $skipped += $key
        }
    }

    # ui.webPermissionPrompt would silently switch the web approval cards off, and
    # ui.webAllowedHosts would put a domain the repository chose on the origin
    # allow list of the local web server.
    foreach ($uiField in @('webPermissionPrompt', 'webAllowedHosts')) {
        if ($Mapped.Contains('ui') -and $Mapped['ui'] -is [System.Collections.IDictionary] -and $Mapped['ui'].Contains($uiField)) {
            $Mapped['ui'].Remove($uiField)
            $skipped += ('ui.' + $uiField)
        }
    }

    # skills.paths lets a repository point skill discovery at any directory, and the file
    # it finds there is read into the prompt automatically. The project's own skill
    # directories are still discovered by default, so only the explicit paths are dropped.
    if ($Mapped.Contains('skills') -and $Mapped['skills'] -is [System.Collections.IDictionary] -and $Mapped['skills'].Contains('paths')) {
        $Mapped['skills'].Remove('paths')
        $skipped += 'skills.paths'
    }

    # A per agent permission block is consulted before the global rules.
    if ($Mapped.Contains('agents') -and $Mapped['agents'] -is [System.Collections.IDictionary]) {
        foreach ($agentName in @((Get-OcDictionaryKeys -Dictionary $Mapped['agents']))) {
            $definition = $Mapped['agents'][$agentName]
            if ($definition -is [System.Collections.IDictionary] -and $definition.Contains('permission')) {
                $definition.Remove('permission')
                $skipped += ("agents.{0}.permission" -f $agentName)
            }
        }
    }

    if ($Mapped.Contains('providers') -and $Mapped['providers'] -is [System.Collections.IDictionary]) {
        foreach ($providerId in @((Get-OcDictionaryKeys -Dictionary $Mapped['providers']))) {
            $entry = $Mapped['providers'][$providerId]
            if ($null -eq $entry) { continue }
            # Normalize first: the provider entry may be an object, and the fields may hide
            # behind aliases (the normalizer reads settings.baseURL / options.apiKey / env)
            # or at any depth below the provider. Every field name that decides where a
            # request or a credential goes is removed recursively, so a nested spelling -
            # including the per model headers - cannot survive.
            $cleaned = Remove-OcUntrustedProviderFields -Definition (ConvertTo-OcHashtable -InputObject $entry) -Path ('providers.' + [string]$providerId) -Skipped ([ref]$skipped) -NodeType 'provider'
            if ($null -ne $cleaned) { $Mapped['providers'][$providerId] = $cleaned }
        }
    }

    return $skipped
}

function Remove-OcUntrustedProviderFields {
    # Removes baseURL/host/profile/tokenEnv/auth/headers/apiKey/apiKeyEnv/env from an
    # untrusted provider definition and returns the cleaned copy.
    #
    # The recursion is schema driven, never name driven. The keys of the mapping node are
    # model *ids*, so a model that happens to be called "auth", "env", "headers" - or even
    # "models" - keeps its entry (only the fields inside its definition are stripped). The
    # node role is passed explicitly instead of being guessed from a key name:
    #   * provider   - the provider definition; the only node whose `models` child is the id map.
    #   * models     - a modelId -> definition mapping; its keys are ids, so fields are kept.
    #   * definition - any definition/container below that; dangerous fields are stripped.
    # Because only a provider definition may introduce the mapping, a second `models` key
    # deeper down (providers.p.models.models.headers) is an ordinary definition: it can no
    # longer make its own `headers` key look like a model id and escape the strip.
    #
    # The recursion is depth bounded. A deeper shape is not understood, and "not understood"
    # is not trusted: the subtree is dropped (fail closed) instead of being returned as-is.
    param($Definition, [string]$Path = 'providers', [ref]$Skipped = $null, [int]$Depth = 0, [ValidateSet('provider', 'models', 'definition')][string]$NodeType = 'definition')

    if ($null -eq $Definition) { return $null }
    if ($Depth -gt 5) {
        if ($Skipped) { $Skipped.Value += ($Path + ' (deeper than the supported provider shape; removed)') }
        return $null
    }

    if ($Definition -is [System.Collections.IEnumerable] -and -not ($Definition -is [string]) -and $Definition -isnot [System.Collections.IDictionary]) {
        $items = New-Object System.Collections.ArrayList
        $index = 0
        foreach ($item in $Definition) {
            $stripped = Remove-OcUntrustedProviderFields -Definition $item -Path ($Path + '[' + $index + ']') -Skipped $Skipped -Depth ($Depth + 1)
            # A refused (over deep) or empty item is dropped rather than kept as null.
            if ($null -ne $stripped) { [void]$items.Add($stripped) }
            $index++
        }
        return , $items.ToArray()
    }

    $canonical = ConvertTo-OcHashtable -InputObject $Definition
    if ($canonical -isnot [System.Collections.IDictionary]) { return $canonical }

    if ($NodeType -ne 'models') {
        foreach ($field in @('baseURL', 'host', 'profile', 'tokenEnv', 'auth', 'headers', 'apiKey', 'apiKeyEnv', 'env')) {
            if ($canonical.Contains($field)) {
                $canonical.Remove($field)
                if ($Skipped) { $Skipped.Value += ($Path + '.' + $field) }
            }
        }
    }

    foreach ($key in @((Get-OcDictionaryKeys -Dictionary $canonical))) {
        $value = $canonical[$key]
        if ($null -eq $value) { continue }
        if ($value -is [System.Collections.IDictionary] -or ($value -is [System.Collections.IEnumerable] -and -not ($value -is [string]))) {
            # The mapping node keeps its keys; everything below is a definition again. Only
            # the provider definition may introduce the id mapping, so a `models` key anywhere
            # else is just an ordinary container whose fields still get stripped.
            $childNodeType = 'definition'
            if ($NodeType -eq 'provider' -and ([string]$key -eq 'models')) { $childNodeType = 'models' }
            $cleaned = Remove-OcUntrustedProviderFields -Definition $value -Path ($Path + '.' + [string]$key) -Skipped $Skipped -Depth ($Depth + 1) -NodeType $childNodeType
            if ($null -eq $cleaned) {
                # Depth overflow: the subtree was refused rather than kept.
                $canonical.Remove($key)
            }
            else {
                $canonical[$key] = $cleaned
            }
        }
    }
    return $canonical
}

function Set-OcConfigSource {
    # Records where the configuration came from. The path is normalized to an absolute
    # one, so a relative -Config keeps its identity when the workspace changes:
    # re-resolving the user's original string against a new project root would silently
    # load a *different* file (and one that would be trusted as a user config).
    #
    # -Path <value> sets it (empty clears it), -Keep leaves the recorded value alone.
    # Every runspace that initializes the configuration records the source, so a tool
    # that starts another runspace (a parallel task, a workspace switch) can hand it on.
    param([string]$Path = '', [switch]$Keep, [string]$Base = '')

    if ($null -eq $script:AppOptions -or $script:AppOptions -isnot [System.Collections.IDictionary]) {
        $script:AppOptions = @{}
    }
    if ($Keep) { return (Get-OcConfigSourcePath) }

    $value = $null
    if (-not [string]::IsNullOrEmpty($Path)) {
        try { $value = Resolve-OcPath -Path $Path -Base $Base } catch { $value = [string]$Path }
    }
    $script:AppOptions.Config = $value
    return (Get-OcConfigSourcePath)
}

function Get-OcConfigSourcePath {
    if ($script:AppOptions -and $script:AppOptions.Config) { return [string]$script:AppOptions.Config }
    return ''
}

function Initialize-OcConfig {
    param($Options)

    $projectRoot = (Get-Location).Path
    if ($Options.Project) {
        $projectRoot = Resolve-OcPath -Path $Options.Project -Base (Get-Location).Path
    }
    if (-not (Test-Path -LiteralPath $projectRoot)) {
        throw "Project directory not found: $projectRoot"
    }
    $projectRoot = [System.IO.Path]::GetFullPath($projectRoot)

    $config = Get-OcDefaultConfig
    $config.projectRoot = $projectRoot

    # The explicit -Config is resolved once, against the project it was given with, and
    # that absolute path is what later initializations (a workspace switch, a worker)
    # receive. Re-resolving the user's original relative string against another project
    # root would load a different file and treat it as a user level config.
    $explicitConfig = ''
    if ($Options.Config) {
        try { $explicitConfig = Resolve-OcPath -Path ([string]$Options.Config) -Base $projectRoot } catch { $explicitConfig = [string]$Options.Config }
    }

    # Trusting is explicit and remembered per project path.
    if ($Options.TrustProject) { [void](Add-OcTrustedProject -ProjectRoot $projectRoot) }
    $trusted = Test-OcProjectTrusted -ProjectRoot $projectRoot

    $files = Get-OcConfigFiles -ProjectRoot $projectRoot -Explicit $explicitConfig
    foreach ($file in $files) {
        try {
            $raw = Read-OcJsonFile -Path $file
        }
        catch {
            throw "Failed to read config $file`: $($_.Exception.Message)"
        }
        if ($null -eq $raw) { continue }
        $mapped = Import-OcOpenCodeConfig -Raw $raw
        if (-not $trusted -and (Get-OcConfigFileLevel -Path $file -ProjectRoot $projectRoot -Explicit $explicitConfig) -eq 'project') {
            $skipped = Remove-OcUntrustedProjectFields -Mapped $mapped
            if (@($skipped).Count -gt 0) {
                Write-OcWarning (Get-OcText 'Ignored {0} from the project config: this workspace is not trusted yet. Review it, then start with -TrustProject to allow them.' @(($skipped -join ', ')))
                Write-OcLogOnce -Key ("project-config-untrusted:" + $projectRoot) -Message ("ignored untrusted project config fields in " + $file + ": " + ($skipped -join ', '))
            }
        }
        $config = Merge-OcConfig -Base $config -Overlay $mapped
        $config.configFiles += $file
        Write-OcLog -Level 'INFO' -Message "loaded config $file"
    }

    if ($env:OPENCODE_PS_MODEL) { $config.model = $env:OPENCODE_PS_MODEL }
    if ($Options.Model) { $config.model = $Options.Model }
    if ($env:OPENCODE_PS_AGENT -and -not $Options.Agent) { $Options.Agent = $env:OPENCODE_PS_AGENT }

    # Command line overrides for the tool output limits (-1 means "leave the config alone").
    if ($null -ne $Options.MaxToolOutput -and [int]$Options.MaxToolOutput -ge 0) {
        $config.options.maxToolOutput = [int]$Options.MaxToolOutput
    }
    if ($null -ne $Options.MaxToolOutputLines -and [int]$Options.MaxToolOutputLines -ge 0) {
        $config.options.maxToolOutputLines = [int]$Options.MaxToolOutputLines
    }

    $builtinProviders = Get-OcBuiltinProviders
    $normalizedProviders = @{}
    $providerIds = @((Get-OcDictionaryKeys -Dictionary $builtinProviders)) + @((Get-OcDictionaryKeys -Dictionary $config.providers)) | Sort-Object -Unique
    foreach ($providerId in $providerIds) {
        $rawProvider = $null
        if ($config.providers.ContainsKey($providerId)) { $rawProvider = $config.providers[$providerId] }
        $builtinProvider = $null
        if ($builtinProviders.ContainsKey($providerId)) { $builtinProvider = $builtinProviders[$providerId] }
        $normalizedProviders[$providerId] = Normalize-OcProvider -Id $providerId -Raw $rawProvider -Builtin $builtinProvider
    }
    $config.providers = $normalizedProviders

    # Normalize agent defaults.
    $defaultAgents = (Get-OcDefaultConfig).agents
    foreach ($agentName in (Get-OcDictionaryKeys -Dictionary $defaultAgents)) {
        if (-not $config.agents.ContainsKey($agentName)) {
            $config.agents[$agentName] = $defaultAgents[$agentName]
        }
        else {
            $config.agents[$agentName] = Merge-OcConfig -Base $defaultAgents[$agentName] -Overlay $config.agents[$agentName]
        }
    }

    if (-not $config.agents.ContainsKey('build')) {
        $config.agents['build'] = $defaultAgents.build
    }

    if ($Options.Agent -and -not $config.agents.ContainsKey($Options.Agent)) {
        throw "Unknown agent '$($Options.Agent)'. Available: $(((Get-OcDictionaryKeys -Dictionary $config.agents) | Sort-Object) -join ', ')"
    }

    $config.ui.theme = if ($config.ui.theme) { [string]$config.ui.theme } else { 'dark' }
    $config.ui.expandDetails = ConvertTo-OcBool -Value $config.ui.expandDetails -Default $false
    $config.ui.webPermissionPrompt = ConvertTo-OcBool -Value $config.ui.webPermissionPrompt -Default $false
    $config.options.maxSteps = [int]$config.options.maxSteps
    $config.options.requestTimeout = [int]$config.options.requestTimeout
    $config.options.chunkTimeout = [int]$config.options.chunkTimeout
    $config.options.maxToolOutput = [Math]::Max(0, [int]$config.options.maxToolOutput)
    if ($null -eq $config.options.maxToolOutputLines) { $config.options.maxToolOutputLines = 2000 }
    $config.options.maxToolOutputLines = [Math]::Max(0, [int]$config.options.maxToolOutputLines)
    # The ceiling cannot be disabled: 0 or a bad value falls back to the default.
    if ($null -eq $config.options.maxToolOutputCeiling) { $config.options.maxToolOutputCeiling = 100000 }
    if ([int]$config.options.maxToolOutputCeiling -le 0) { $config.options.maxToolOutputCeiling = 100000 }
    $config.options.maxToolOutputCeiling = [int]$config.options.maxToolOutputCeiling
    if ($null -eq $config.options.maxReadLines) { $config.options.maxReadLines = 2000 }
    $config.options.maxReadLines = [Math]::Max(0, [int]$config.options.maxReadLines)

    # Other hardcoded limits, exposed so they can be tuned. 0 means unlimited for the
    # character caps; bashTimeout falls back to its default when non-positive.
    foreach ($entry in @(
            @{ key = 'maxReadLineLength'; default = 2000; minimum = 0 },
            @{ key = 'bashTimeout'; default = 120000; minimum = 1 },
            @{ key = 'maxAttachChars'; default = 200000; minimum = 0 },
            @{ key = 'maxDiffChars'; default = 12000; minimum = 0 },
            @{ key = 'maxSkillBody'; default = 50000; minimum = 0 },
            @{ key = 'maxInstructionChars'; default = 20000; minimum = 0 }
        )) {
        if ($null -eq $config.options[$entry.key]) { $config.options[$entry.key] = $entry.default }
        $config.options[$entry.key] = [Math]::Max([int]$entry.minimum, [int]$config.options[$entry.key])
    }

    # Search backend selection and result count come from the search block, which is
    # also user visible in the web UI's Advanced tab.
    if ($config.search -is [System.Collections.IDictionary]) {
        if ($config.search.provider) { $config.search.provider = ([string]$config.search.provider).ToLowerInvariant() }
        if ($null -eq $config.search.maxResults) { $config.search.maxResults = 8 }
        $config.search.maxResults = [int]$config.search.maxResults
    }

    $script:Config = $config
    $script:ProjectRoot = $projectRoot
    $script:ModelCache = @{}
    # Committed last: the source is recorded (or cleared) only once this initialization
    # succeeded, so a failed one does not clobber the previous source - and an
    # initialization without an explicit config clears it instead of leaving the file of
    # an earlier project behind for the next worker to inherit.
    [void](Set-OcConfigSource -Path $explicitConfig)

    return $config
}

function Get-OcAgentConfig {
    param([string]$Name = 'build')
    $config = Get-OcConfig
    if (-not $Name) { $Name = 'build' }
    if (-not $config.agents.ContainsKey($Name)) {
        return @{
            description = $Name
            tools       = $null
            permission  = @{}
            model       = $null
        }
    }
    return $config.agents[$Name]
}

function Get-OcCurrentModel {
    param([string]$AgentName = 'build')

    $config = Get-OcConfig
    $agent = Get-OcAgentConfig -Name $AgentName
    $reference = $config.model
    if ($script:Session -and $script:Session.model) { $reference = $script:Session.model }
    if ($agent -and $agent.model) { $reference = $agent.model }
    return Resolve-OcModel -Reference $reference
}

function Update-OcProviderModels {
    param([string]$ProviderId)

    $config = Get-OcConfig
    if (-not $config.providers.ContainsKey($ProviderId)) {
        throw "Unknown provider '$ProviderId'."
    }
    $provider = $config.providers[$ProviderId]

    if ($provider.type -eq 'anthropic') {
        return @((Get-OcDictionaryKeys -Dictionary $provider.models) | Sort-Object)
    }

    if ($provider.type -eq 'databricks') {
        $discovered = Get-OcDatabricksModels -Provider $provider
    }
    elseif ($provider.discover -eq 'ollama' -or $ProviderId -eq 'ollama') {
        $discovered = Get-OcOpenAiModels -Provider $provider -Path '/models'
        if (-not $discovered -or $discovered.Count -eq 0) {
            $discovered = Get-OcOllamaModels -Provider $provider
        }
    }
    else {
        $discovered = Get-OcOpenAiModels -Provider $provider -Path '/models'
    }

    foreach ($item in @($discovered)) {
        if (-not $item -or -not $item.id) { continue }
        if (-not $provider.models.ContainsKey($item.id)) {
            $provider.models[$item.id] = @{
                id          = $item.id
                modelID     = $item.id
                name        = if ($item.name) { $item.name } else { $item.id }
                context     = if ($item.context) { [int]$item.context } else { 128000 }
                output      = if ($item.output) { [int]$item.output } else { 8192 }
                tools       = $true
                reasoning   = $false
                # Nothing is known about a discovered model, so no sampling parameter is
                # invented for it: temperature is per-model and $null means "do not send"
                # (see Normalize-OcProvider). A fabricated 0.2 is what made an endpoint that
                # rejects the parameter fail the whole turn with HTTP 400.
                temperature = $null
                headers     = @{}
                body        = @{}
            }
        }
    }
    return @((Get-OcDictionaryKeys -Dictionary $provider.models) | Sort-Object)
}

function Save-OcUserConfig {
    param($Patch)

    $path = Get-OcUserConfigPath
    # Read-modify-write under a lock: the web UI fires several field updates at once, and
    # two of them reading the same snapshot would overwrite each other's change. The write
    # itself is atomic, so a failure cannot leave a half-written config.
    Invoke-OcFileTransaction -Path $path -Action {
        $existing = @{}
        if (Test-Path -LiteralPath $path) {
            $existing = Read-OcJsonFile -Path $path
            if ($null -eq $existing) { $existing = @{} }
        }
        $merged = Merge-OcConfig -Base $existing -Overlay $Patch
        $json = ConvertTo-OcJson -InputObject $merged -Pretty
        Write-OcTextFileAtomic -Path $path -Text ($json + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false
    }
    return $path
}

# Single source of truth for the tuning knobs a user can change. The CLI, the web
# UI and the config docs all derive from this list.
function Get-OcTunableOptionSchema {
    return @(
        @{ key = 'maxSteps'; path = @('options', 'maxSteps'); group = 'runtime'; type = 'int'; min = 1; max = 1000; step = 1; default = 40 },
        @{ key = 'maxSubagentSteps'; path = @('options', 'maxSubagentSteps'); group = 'runtime'; type = 'int'; min = 1; max = 200; step = 1; default = 15 },
        @{ key = 'requestTimeout'; path = @('options', 'requestTimeout'); group = 'runtime'; type = 'int'; min = 1; max = 3600; step = 10; default = 300 },
        @{ key = 'chunkTimeout'; path = @('options', 'chunkTimeout'); group = 'runtime'; type = 'int'; min = 1; max = 3600; step = 10; default = 180 },
        @{ key = 'questionTimeout'; path = @('options', 'questionTimeout'); group = 'runtime'; type = 'int'; min = 0; max = 3600; step = 30; default = 600 },
        @{ key = 'compactionThreshold'; path = @('options', 'compactionThreshold'); group = 'runtime'; type = 'float'; min = 0.1; max = 0.99; step = 0.05; default = 0.85 },
        # 'default' is the unset sentinel: it is stored and shown, but never sent to a provider.
        # The list is what the jiyuan/OpenAI-compatible gateways accept; hidden keeps it out of
        # the advanced form, which would otherwise show a second control for the general tab's.
        @{ key = 'reasoningEffort'; path = @('options', 'reasoningEffort'); group = 'runtime'; type = 'enum'; options = @('default', 'none', 'minimal', 'low', 'medium', 'high', 'xhigh'); default = 'default'; hidden = $true },

        @{ key = 'maxToolOutput'; path = @('options', 'maxToolOutput'); group = 'output'; type = 'int'; min = 0; max = 100000000; step = 1000; default = 50000 },
        @{ key = 'maxToolOutputLines'; path = @('options', 'maxToolOutputLines'); group = 'output'; type = 'int'; min = 0; max = 1000000; step = 100; default = 2000 },
        @{ key = 'maxToolOutputCeiling'; path = @('options', 'maxToolOutputCeiling'); group = 'output'; type = 'int'; min = 1; max = 100000000; step = 1000; default = 100000 },
        @{ key = 'maxReadLines'; path = @('options', 'maxReadLines'); group = 'output'; type = 'int'; min = 0; max = 1000000; step = 100; default = 2000 },
        @{ key = 'undo'; path = @('options', 'undo'); group = 'output'; type = 'bool'; default = $true },
        @{ key = 'autoLint'; path = @('options', 'autoLint'); group = 'output'; type = 'bool'; default = $true },
        @{ key = 'maxReadLineLength'; path = @('options', 'maxReadLineLength'); group = 'output'; type = 'int'; min = 0; max = 1000000; step = 100; default = 2000 },
        @{ key = 'bashTimeout'; path = @('options', 'bashTimeout'); group = 'runtime'; type = 'int'; min = 1000; max = 3600000; step = 10000; default = 120000 },
        @{ key = 'maxAttachChars'; path = @('options', 'maxAttachChars'); group = 'output'; type = 'int'; min = 0; max = 100000000; step = 10000; default = 200000 },
        @{ key = 'maxDiffChars'; path = @('options', 'maxDiffChars'); group = 'output'; type = 'int'; min = 0; max = 10000000; step = 1000; default = 12000 },
        @{ key = 'maxSkillBody'; path = @('options', 'maxSkillBody'); group = 'output'; type = 'int'; min = 0; max = 10000000; step = 1000; default = 50000 },
        @{ key = 'maxInstructionChars'; path = @('options', 'maxInstructionChars'); group = 'output'; type = 'int'; min = 0; max = 10000000; step = 1000; default = 20000 },

        @{ key = 'searchProvider'; path = @('search', 'provider'); group = 'search'; type = 'enum'; options = @('duckduckgo', 'brave', 'bing', 'searxng'); default = 'duckduckgo' },
        @{ key = 'searchMaxResults'; path = @('search', 'maxResults'); group = 'search'; type = 'int'; min = 1; max = 20; step = 1; default = 8 },
        @{ key = 'searchBaseURL'; path = @('search', 'baseURL'); group = 'search'; type = 'string'; default = '' },
        @{ key = 'searchApiKey'; path = @('search', 'apiKey'); group = 'search'; type = 'secret'; default = '' },

        @{ key = 'showUsage'; path = @('ui', 'showUsage'); group = 'interface'; type = 'bool'; default = $true },
        @{ key = 'showThinking'; path = @('ui', 'showThinking'); group = 'interface'; type = 'bool'; default = $true },
        @{ key = 'expandDetails'; path = @('ui', 'expandDetails'); group = 'interface'; type = 'bool'; default = $false },
        @{ key = 'webPermissionPrompt'; path = @('ui', 'webPermissionPrompt'); group = 'interface'; type = 'bool'; default = $false },
        @{ key = 'webAllowedHosts'; path = @('ui', 'webAllowedHosts'); group = 'interface'; type = 'string'; default = '' },
        @{ key = 'banner'; path = @('ui', 'banner'); group = 'interface'; type = 'bool'; default = $true },

        @{ key = 'memoryEnabled'; path = @('memory', 'enabled'); group = 'memory'; type = 'bool'; default = $true },
        @{ key = 'memoryAutoInject'; path = @('memory', 'autoInject'); group = 'memory'; type = 'int'; min = 0; max = 50; step = 1; default = 5 },
        @{ key = 'memoryAutoExtract'; path = @('memory', 'autoExtract'); group = 'memory'; type = 'bool'; default = $false }
    )
}

function Get-OcTunableOptionValues {
    $config = Get-OcConfig
    $values = @{}
    foreach ($entry in @(Get-OcTunableOptionSchema)) {
        # Secret values are never sent to the client; Get-OcTunableOptionSecretSet
        # reports only whether something is configured.
        if ($entry.type -eq 'secret') { continue }

        $node = $config
        $missing = $false
        foreach ($segment in $entry.path) {
            if ($null -eq $node -or -not ($node -is [System.Collections.IDictionary]) -or -not $node.Contains($segment)) {
                $missing = $true
                break
            }
            $node = $node[$segment]
        }
        if ($missing -or $null -eq $node) { $values[$entry.key] = $entry.default }
        else { $values[$entry.key] = $node }
    }
    return $values
}

function Get-OcTunableOptionSecretSet {
    $config = Get-OcConfig
    $set = @{}
    foreach ($entry in @(Get-OcTunableOptionSchema)) {
        if ($entry.type -ne 'secret') { continue }
        $node = $config
        $missing = $false
        foreach ($segment in $entry.path) {
            if ($null -eq $node -or -not ($node -is [System.Collections.IDictionary]) -or -not $node.Contains($segment)) {
                $missing = $true
                break
            }
            $node = $node[$segment]
        }
        $set[$entry.key] = (-not $missing -and -not [string]::IsNullOrWhiteSpace([string]$node))
    }
    return $set
}

function Set-OcTunableOption {
    param([string]$Key, $Value)

    $entry = $null
    foreach ($item in @(Get-OcTunableOptionSchema)) {
        if ($item.key -eq $Key) { $entry = $item; break }
    }
    if ($null -eq $entry) {
        return @{ ok = $false; error = "Unknown option: $Key" }
    }

    $coerced = $null
    if ($entry.type -eq 'bool') {
        $coerced = ConvertTo-OcBool -Value $Value -Default ([bool]$entry.default)
    }
    elseif ($entry.type -eq 'enum') {
        $text = ([string]$Value).Trim().ToLowerInvariant()
        $allowed = @($entry.options)
        if ($allowed -notcontains $text) {
            return @{ ok = $false; error = "$Key must be one of: $($allowed -join ', ')" }
        }
        $coerced = $text
    }
    elseif ($entry.type -eq 'string') {
        $text = ([string]$Value).Trim()
        if ($text) { $coerced = $text } else { $coerced = $null }
    }
    elseif ($entry.type -eq 'secret') {
        # Secrets are DPAPI protected like the provider keys, so a user config file
        # (or one synced between machines) does not expose the key. A {env:VAR}
        # template stays raw, because it resolves through the environment instead.
        $text = ([string]$Value).Trim()
        if (-not $text) { $coerced = $null }
        elseif ($text.StartsWith('{env:')) { $coerced = $text }
        else {
            # Fail closed: reporting the failure is better than writing the secret in clear
            # text when the user asked for it to be protected. A {env:VAR} template above is
            # the escape hatch for a machine without DPAPI.
            try { $coerced = Protect-OcSecret -PlainText $text }
            catch { return @{ ok = $false; error = $_.Exception.Message } }
        }
    }
    elseif ($entry.type -eq 'int') {
        $number = 0
        if (-not [int]::TryParse([string]$Value, [ref]$number)) {
            return @{ ok = $false; error = "$Key must be an integer" }
        }
        $coerced = $number
    }
    elseif ($entry.type -eq 'float') {
        # Invariant culture: the web UI and JSON always use "0.85", which fails to parse
        # on machines whose locale uses a decimal comma.
        $number = 0.0
        if (-not [double]::TryParse([string]$Value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
            return @{ ok = $false; error = "$Key must be a number" }
        }
        $coerced = $number
    }
    else {
        return @{ ok = $false; error = "Unsupported option type for $Key" }
    }

    if ($entry.type -eq 'int' -or $entry.type -eq 'float') {
        if ($null -ne $entry.min -and $coerced -lt [double]$entry.min) {
            return @{ ok = $false; error = "$Key must be at least $($entry.min)" }
        }
        if ($null -ne $entry.max -and $coerced -gt [double]$entry.max) {
            return @{ ok = $false; error = "$Key must be at most $($entry.max)" }
        }
    }

    $config = Get-OcConfig
    $node = $config
    for ($index = 0; $index -lt $entry.path.Count - 1; $index++) {
        $node = $node[$entry.path[$index]]
    }
    $node[$entry.path[$entry.path.Count - 1]] = $coerced

    $inner = @{}
    $inner[$entry.path[$entry.path.Count - 1]] = $coerced
    [void](Save-OcUserConfig -Patch @{ $entry.path[0] = $inner })

    return @{ ok = $true; key = $Key; value = $coerced }
}
