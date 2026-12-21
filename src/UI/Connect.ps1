# Interactive provider setup wizard.

$script:OcConnectPromptOverride = $null

function Read-OcConnectInput {
    param([string]$Prompt, [switch]$Secret)

    if ($script:OcConnectPromptOverride) {
        return [string](& $script:OcConnectPromptOverride $Prompt ([bool]$Secret))
    }

    $redirected = $false
    try { $redirected = [Console]::IsInputRedirected } catch { }

    if ($Secret -and -not $redirected) {
        $secure = Read-Host -Prompt $Prompt -AsSecureString
        if (-not $secure) { return '' }
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    }

    $value = Read-Host -Prompt $Prompt
    if ($null -eq $value) { return '' }
    return [string]$value
}

function Get-OcProviderConnectStatus {
    param($Provider)

    if ($Provider.id -eq 'databricks') {
        if ($Provider.host) { return 'OAuth' }
        return 'needs host'
    }
    if ($Provider.id -in @('ollama', 'lmstudio', 'vllm')) { return 'local' }
    if (Test-OcProviderAvailable -Provider $Provider) { return 'ready' }
    if ($Provider.requiresKey -eq $false) { return 'no key' }
    return 'needs key'
}

function Select-OcProviderForConnect {
    $config = Get-OcConfig
    $ids = @((Get-OcDictionaryKeys -Dictionary $config.providers) | Sort-Object)
    $current = [string]$config.model
    if ($script:Session -and $script:Session.model) { $current = [string]$script:Session.model }

    Write-OcBlankLine
    Write-OcColorLine -Text '  Providers' -Color 'accent' -Bold
    $map = @{}
    for ($index = 0; $index -lt $ids.Count; $index++) {
        $id = $ids[$index]
        $provider = $config.providers[$id]
        $number = $index + 1
        $map[[string]$number] = $id

        $mark = ' '
        if ($current -match ('^' + [regex]::Escape($id) + '/')) { $mark = '*' }
        $status = Get-OcProviderConnectStatus -Provider $provider
        $location = [string]$provider.baseURL
        if (-not $location) { $location = [string]$provider.host }

        Write-OcColor -Text ("  $mark[$number] " + $id.PadRight(14)) -Color 'prompt'
        Write-OcColorLine -Text ($status.PadRight(10) + ' ' + $location) -Color 'muted'
    }
    Write-OcColorLine -Text '  [n] New custom provider' -Color 'prompt'

    $answer = Read-OcConnectInput -Prompt 'Select provider number/id (empty cancels)'
    $answer = $answer.Trim()
    if (-not $answer) { return $null }
    if ($answer -match '^(n|new)$') { return @{ Kind = 'new'; Id = '' } }

    if ($answer -match '^\d+$') {
        $key = [string][int]$answer
        if ($map.ContainsKey($key)) { return @{ Kind = 'existing'; Id = $map[$key] } }
    }
    foreach ($id in $ids) {
        if ($id -ieq $answer) { return @{ Kind = 'existing'; Id = $id } }
    }

    Write-OcError (Get-OcText 'Unknown provider: {0}' $answer)
    return $null
}

function Select-OcConnectKeyStorage {
    Write-OcBlankLine
    Write-OcColorLine -Text '  Store the API key?' -Color 'accent' -Bold
    Write-OcColorLine -Text '  [1] Encrypted user config (DPAPI)  [default]' -Color 'muted'
    Write-OcColorLine -Text '  [2] This session only' -Color 'muted'
    Write-OcColorLine -Text '  [3] Do not store; show environment variable' -Color 'muted'
    Write-OcColorLine -Text '  [4] Plain text user config (for syncing)' -Color 'muted'

    $choice = (Read-OcConnectInput -Prompt 'Choice [1]').Trim().ToLowerInvariant()
    switch ($choice) {
        '2' { return 'session' }
        'session' { return 'session' }
        '3' { return 'env' }
        'env' { return 'env' }
        '4' { return 'plain' }
        'plain' { return 'plain' }
        default { return 'encrypted' }
    }
}

function Get-OcConnectEnvName {
    param([string]$ProviderId)
    return (($ProviderId.ToUpperInvariant() -replace '[^A-Z0-9]', '_') + '_API_KEY')
}

function Select-OcModelForProvider {
    param(
        [string]$ProviderId,
        [string]$DefaultModel = '',
        [bool]$Persist = $false
    )

    $config = Get-OcConfig
    $provider = $config.providers[$ProviderId]
    if ($null -eq $provider) { return $null }

    $keys = @((Get-OcDictionaryKeys -Dictionary $provider.models) | Sort-Object)
    $displayKeys = @($keys | Select-Object -First 50)
    if ($displayKeys.Count -gt 0) {
        Write-OcBlankLine
        Write-OcColorLine -Text '  Models' -Color 'accent' -Bold
        for ($index = 0; $index -lt $displayKeys.Count; $index++) {
            $key = $displayKeys[$index]
            $definition = $provider.models[$key]
            $mark = ' '
            if ($config.model -eq "$ProviderId/$key") { $mark = '*' }
            Write-OcColor -Text ("  $mark[" + ($index + 1) + "] " + $key.PadRight(30)) -Color 'prompt'
            Write-OcColorLine -Text ("ctx=" + $definition.context + "  tools=" + $definition.tools) -Color 'muted'
        }
        if ($keys.Count -gt $displayKeys.Count) {
            Write-OcInfo (Get-OcText 'Showing first {0} of {1} models; you can type another id.' @($displayKeys.Count, $keys.Count))
        }
        Write-OcColorLine -Text '  [m] Enter a model id manually' -Color 'prompt'
    }
    else {
        Write-OcInfo 'No model list is available; enter a model id manually.'
    }

    $prompt = 'Model number/id'
    if ($DefaultModel) { $prompt += " [$DefaultModel]" }
    $prompt += ' (empty skips)'
    $answer = (Read-OcConnectInput -Prompt $prompt).Trim()

    if (-not $answer) {
        if (-not $DefaultModel) { return $null }
        $answer = $DefaultModel
    }

    $modelId = $answer
    if ($answer -match '^\d+$') {
        $selected = [int]$answer - 1
        if ($selected -ge 0 -and $selected -lt $displayKeys.Count) {
            $modelId = $displayKeys[$selected]
        }
        else {
            Write-OcWarning (Get-OcText 'Invalid model number: {0}' $answer)
            return $null
        }
    }
    elseif ($answer -match '^(m|manual)$') {
        $modelId = (Read-OcConnectInput -Prompt 'Model id').Trim()
        if (-not $modelId) { return $null }
    }

    if (-not $provider.models.ContainsKey($modelId)) {
        $provider.models[$modelId] = @{
            id          = $modelId
            modelID     = $modelId
            name        = $modelId
            context     = 128000
            output      = 8192
            tools       = $true
            reasoning   = $false
            # The wizard never asks for a sampling temperature, so it must not pick one: a
            # model that rejects the parameter would fail every turn. $null means "not sent".
            temperature = $null
            headers     = @{}
            body        = @{}
        }
    }

    $display = "$ProviderId/$modelId"
    $config.model = $display
    if ($script:Session) {
        $script:Session.model = $display
        Save-OcSession
    }
    if ($Persist) {
        $definition = $provider.models[$modelId]
        [void](Save-OcUserConfig -Patch @{
                model     = $display
                providers = @{
                    $ProviderId = @{
                        models = @{
                            $modelId = $definition
                        }
                    }
                }
            })
    }
    Write-OcSuccess (Get-OcText 'Default model: {0}' $display)
    return $modelId
}

function Select-OcGlobalModel {
    param([bool]$Persist = $true)

    $config = Get-OcConfig
    $models = @(Get-OcAvailableModels)
    if ($models.Count -eq 0) {
        Write-OcWarning 'No models are available. Run /connect first.'
        return $null
    }

    $current = ''
    try { $current = (Get-OcCurrentModel -AgentName $script:CurrentAgent).display } catch { }

    Write-OcBlankLine
    Write-OcColorLine -Text '  Models' -Color 'accent' -Bold
    for ($index = 0; $index -lt $models.Count; $index++) {
        $model = $models[$index]
        $mark = ' '
        if ($model.display -eq $current) { $mark = '*' }
        Write-OcColor -Text ("  $mark[" + ($index + 1) + "] " + $model.display.PadRight(44)) -Color 'prompt'
        Write-OcColorLine -Text ("ctx=" + $model.context + "  tools=" + $model.tools) -Color 'muted'
    }

    $answer = (Read-OcConnectInput -Prompt 'Model number/id (empty keeps current)').Trim()
    if (-not $answer) { return $null }

    $selected = $null
    if ($answer -match '^\d+$') {
        $selectedIndex = [int]$answer - 1
        if ($selectedIndex -ge 0 -and $selectedIndex -lt $models.Count) {
            $selected = $models[$selectedIndex]
        }
    }
    else {
        foreach ($model in $models) {
            if ($model.display -ieq $answer -or $model.id -ieq $answer -or $model.name -ieq $answer) {
                $selected = $model
                break
            }
        }
    }

    if ($null -eq $selected) {
        Write-OcError 'Model not found.'
        return $null
    }

    $config.model = $selected.display
    if ($script:Session) {
        $script:Session.model = $selected.display
        Save-OcSession
    }

    if ($Persist) {
        $definition = $selected.providerConfig.models[$selected.id]
        $patch = @{ model = $selected.display }
        if ($definition) {
            $patch.providers = @{
                $selected.provider = @{
                    models = @{ $selected.id = $definition }
                }
            }
        }
        [void](Save-OcUserConfig -Patch $patch)
    }

    Write-OcSuccess (Get-OcText 'Model set to {0}' $selected.display)
    return $selected
}

function Test-OcProviderConnection {
    param(
        $Provider,
        [string]$ModelId,
        [int]$Timeout = 30
    )

    if ($null -eq $Provider -or -not $ModelId) { return $false }
    if (-not $Provider.models.ContainsKey($ModelId)) { return $false }

    $model = New-OcModelObject -Provider $Provider -Key $ModelId -Definition $Provider.models[$ModelId]
    try {
        [void](Invoke-OcChat -Provider $Provider -Model $model -Messages @(@{ role = 'user'; content = 'Reply with OK.' }) `
                -Tools @() -Options @{ MaxTokens = 1; RequestTimeout = $Timeout; ChunkTimeout = $Timeout })
        Write-OcSuccess 'Connection test succeeded.'
        return $true
    }
    catch {
        Write-OcWarning (Get-OcText 'Connection test failed: {0}' $_.Exception.Message)
        return $false
    }
}

function Invoke-OcFirstRunSetup {
    if (@(Get-OcAvailableModels).Count -gt 0) { return }

    Write-OcWarning 'No provider is configured yet.'
    $answer = Read-OcConnectInput -Prompt 'Open the provider wizard now? [Y/n]'
    if ($answer -match '^(n|no)$') { return }

    Connect-OcProviderInteractive

    if ($script:Session) {
        try {
            $model = Get-OcCurrentModel -AgentName $script:CurrentAgent
            $script:Session.model = $model.display
            Save-OcSession
        }
        catch { }
    }
}

function Connect-OcExistingProvider {
    param([string]$ProviderId)

    $config = Get-OcConfig
    if (-not $config.providers.ContainsKey($ProviderId)) {
        Write-OcError (Get-OcText 'Unknown provider: {0}' $ProviderId)
        return
    }
    $provider = $config.providers[$ProviderId]
    if ($ProviderId -eq 'databricks') {
        Connect-OcDatabricks -Provider $provider
        return
    }

    Write-OcBlankLine
    Write-OcColorLine -Text ('  ' + (Get-OcText 'Configure {0}' $ProviderId)) -Color 'accent' -Bold
    Write-OcColorLine -Text ("  " + $provider.name + "  [" + $provider.type + "]") -Color 'muted'
    Write-OcColorLine -Text ("  " + $provider.baseURL) -Color 'muted'

    $baseInput = (Read-OcConnectInput -Prompt ("Base URL [" + $provider.baseURL + "] (empty keeps)")).Trim()
    $baseURL = [string]$provider.baseURL
    if ($baseInput) {
        if ($baseInput -notmatch '^https?://') {
            Write-OcError 'Base URL must start with http:// or https://'
            return
        }
        $baseURL = $baseInput.TrimEnd('/')
    }

    $key = ''
    $keyProvided = $false
    $store = 'keep'
    $requiresKey = $provider.requiresKey -ne $false

    if ($requiresKey) {
        $existingKey = Get-OcProviderApiKey -Provider $provider
        if ($existingKey) {
            Write-OcInfo 'A credential is already available from config or environment.'
        }
        $secret = Read-OcConnectInput -Prompt 'API key (empty keeps current, "-" cancels)' -Secret
        if ($secret -eq '-') {
            Write-OcInfo 'Cancelled.'
            return
        }
        if ($secret) {
            $key = $secret
            $keyProvided = $true
            $store = Select-OcConnectKeyStorage
        }
        elseif (-not $existingKey) {
            Write-OcError 'No API key is available. Cancelled.'
            return
        }
    }
    else {
        Write-OcInfo 'This provider does not require an API key.'
    }

    $raw = @{
        type    = $provider.type
        baseURL = $baseURL
        models  = $provider.models
        headers = $provider.headers
        body    = $provider.body
    }
    if ($keyProvided) { $raw.apiKey = $key }
    elseif ($provider.apiKey) { $raw.apiKey = $provider.apiKey }

    $builtins = Get-OcBuiltinProviders
    $builtin = $null
    if ($builtins.ContainsKey($ProviderId)) { $builtin = $builtins[$ProviderId] }
    $newProvider = Normalize-OcProvider -Id $ProviderId -Raw $raw -Builtin $builtin

    $persistProvider = $false
    if ($store -in @('encrypted', 'plain', 'env')) { $persistProvider = $true }
    elseif ($store -eq 'session') { $persistProvider = $false }
    elseif ($baseInput) { $persistProvider = $true }
    $persistModel = $persistProvider -or ($store -eq 'keep')

    # The runtime configuration is only replaced once the persistent write has succeeded. It used to
    # be replaced before the encryption that can fail, so a failure printed "Nothing was saved" while
    # the current session was already using the unconfirmed provider and key (R16). The 'session'
    # choice is the one case where the in-memory change IS the product: it is deliberately not
    # persisted.
    $commitRuntime = $true
    if ($persistProvider) {
        try {
            $patch = @{
                type = $newProvider.type
                baseURL = $baseURL
            }
            if ($newProvider.requiresKey -eq $false) { $patch.requiresKey = $false }
            if ($keyProvided) {
                if ($store -eq 'encrypted') {
                    $storedKey = Protect-OcSecret -PlainText $key
                    $patch.apiKey = $storedKey
                }
                elseif ($store -eq 'plain') {
                    $patch.apiKey = $key
                }
            }
            $path = Save-OcUserConfig -Patch @{ providers = @{ $ProviderId = $patch } }
            if ($keyProvided -and $store -eq 'encrypted' -and $patch.apiKey -and $patch.apiKey.StartsWith('dpapi:')) {
                Write-OcSuccess (Get-OcText 'Saved provider and DPAPI-encrypted key to {0}' $path)
            }
            elseif ($keyProvided -and $store -eq 'plain') {
                Write-OcWarning (Get-OcText 'Saved provider and plain-text key to {0}' $path)
            }
            else {
                Write-OcSuccess (Get-OcText 'Saved provider to {0}' $path)
            }
        }
        catch {
            # Nothing was persisted, so nothing may be activated either: the caller keeps the
            # provider it had.
            Write-OcError $_.Exception.Message
            Write-OcInfo 'Nothing was saved and the current session is unchanged. Pick plain-text storage for this provider if you accept an unencrypted key, or set the key through an environment variable.'
            $commitRuntime = $false
        }
    }
    if ($commitRuntime) { $config.providers[$ProviderId] = $newProvider }
    else { return }

    if ($store -eq 'session' -and $keyProvided) {
        Write-OcInfo 'The new key is active for this session only.'
    }

    if ($store -eq 'env' -and $keyProvided) {
        $envName = Get-OcConnectEnvName -ProviderId $ProviderId
        Write-OcInfo (Get-OcText 'Set this in your PowerShell profile: $env:{0} = <your-key>' $envName)
    }

    if ($newProvider.type -eq 'anthropic') {
        Write-OcInfo 'Anthropic does not expose a model list; choose a built-in model or enter an id.'
    }
    else {
        try {
            $count = @(Update-OcProviderModels -ProviderId $ProviderId).Count
            Write-OcSuccess (Get-OcText 'Discovered {0} model(s).' $count)
        }
        catch {
            Write-OcWarning (Get-OcText 'Model discovery failed: {0}' $_.Exception.Message)
        }
    }

    $selectedModel = Select-OcModelForProvider -ProviderId $ProviderId -Persist $persistModel
    if ($selectedModel) {
        $testAnswer = Read-OcConnectInput -Prompt 'Test this connection with a tiny request? [Y/n]'
        if ($testAnswer -notmatch '^(n|no)$') {
            [void](Test-OcProviderConnection -Provider $config.providers[$ProviderId] -ModelId $selectedModel)
        }
    }
}

function Connect-OcCustomProvider {
    $config = Get-OcConfig

    Write-OcBlankLine
    Write-OcColorLine -Text '  New custom provider' -Color 'accent' -Bold

    $id = (Read-OcConnectInput -Prompt 'Provider id (lowercase letters, digits, _ or -)').Trim().ToLowerInvariant()
    if ($id -notmatch '^[a-z0-9][a-z0-9_-]*$') {
        Write-OcError 'Invalid provider id.'
        return
    }
    if ($config.providers.ContainsKey($id)) {
        Write-OcWarning (Get-OcText 'Provider {0} already exists. Use /connect {0} to edit it.' $id)
        return
    }

    $name = (Read-OcConnectInput -Prompt "Display name [$id]").Trim()
    if (-not $name) { $name = $id }

    Write-OcBlankLine
    Write-OcColorLine -Text '  Protocol' -Color 'accent' -Bold
    Write-OcColorLine -Text '  [1] OpenAI-compatible  [default]' -Color 'muted'
    Write-OcColorLine -Text '  [2] Anthropic Messages' -Color 'muted'
    $protocol = (Read-OcConnectInput -Prompt 'Choice [1]').Trim()
    if ($protocol -eq '2') {
        $type = 'anthropic'
        $defaultBase = 'https://api.anthropic.com'
    }
    else {
        $type = 'openai'
        $defaultBase = ''
    }

    $basePrompt = 'Base URL'
    if ($defaultBase) { $basePrompt += " [$defaultBase]" }
    $baseURL = (Read-OcConnectInput -Prompt $basePrompt).Trim()
    if (-not $baseURL) { $baseURL = $defaultBase }
    if (-not $baseURL -or $baseURL -notmatch '^https?://') {
        Write-OcError 'Base URL must start with http:// or https://'
        return
    }
    $baseURL = $baseURL.TrimEnd('/')

    $requiresKey = $true
    $key = ''
    $keyProvided = $false
    $store = 'keep'

    $keyAnswer = (Read-OcConnectInput -Prompt 'Does this endpoint require an API key? [Y/n]').Trim()
    if ($keyAnswer -match '^(n|no)$') {
        $requiresKey = $false
    }
    else {
        $key = Read-OcConnectInput -Prompt 'API key (empty to set later via environment)' -Secret
        if ($key -eq '-') {
            Write-OcInfo 'Cancelled.'
            return
        }
        if ($key) {
            $keyProvided = $true
            $store = Select-OcConnectKeyStorage
        }
        else {
            Write-OcInfo 'No key entered; you can set an environment variable later.'
        }
    }

    $modelId = (Read-OcConnectInput -Prompt 'Model id').Trim()
    if (-not $modelId) {
        Write-OcError 'Model id is required.'
        return
    }

    $context = 128000
    $contextInput = (Read-OcConnectInput -Prompt 'Context window [128000]').Trim()
    if ($contextInput -match '^\d+$') { $context = [int]$contextInput }

    $output = 8192
    $outputInput = (Read-OcConnectInput -Prompt 'Max output tokens [8192]').Trim()
    if ($outputInput -match '^\d+$') { $output = [int]$outputInput }

    $tools = $true
    $toolsInput = (Read-OcConnectInput -Prompt 'Supports tool calling? [Y/n]').Trim()
    if ($toolsInput -match '^(n|no)$') { $tools = $false }

    $saveInput = (Read-OcConnectInput -Prompt 'Save provider to user config? [Y/n]').Trim()
    $saveProvider = -not ($saveInput -match '^(n|no)$')

    $patch = @{
        type        = $type
        name        = $name
        baseURL     = $baseURL
        requiresKey = $requiresKey
        models      = @{
            $modelId = @{
                name    = $modelId
                context = $context
                output  = $output
                tools   = $tools
            }
        }
    }
    if ($keyProvided) {
        if ($store -eq 'encrypted') {
            try { $storedKey = Protect-OcSecret -PlainText $key }
            catch {
                Write-OcError $_.Exception.Message
                Write-OcInfo 'Nothing was saved. Pick plain-text storage for this provider if you accept an unencrypted key, or set the key through an environment variable.'
                return
            }
            $patch.apiKey = $storedKey
        }
        elseif ($store -eq 'plain') {
            $patch.apiKey = $key
        }
    }

    $memoryPatch = @{}
    foreach ($patchKey in (Get-OcDictionaryKeys -Dictionary $patch)) { $memoryPatch[$patchKey] = $patch[$patchKey] }
    if ($keyProvided -and -not $memoryPatch.ContainsKey('apiKey')) {
        $memoryPatch.apiKey = $key
    }
    $memoryProvider = Normalize-OcProvider -Id $id -Raw $memoryPatch -Builtin $null

    # Same rule as the built-in flow: the session only starts using the provider once the persistent
    # write has succeeded. A failed save must not leave the current session on a provider the user
    # was told was not saved (R16). 'Session only' is the deliberate exception - there the in-memory
    # change is the whole point.
    $commitRuntime = $true
    if ($saveProvider) {
        try {
            $path = Save-OcUserConfig -Patch @{ providers = @{ $id = $patch } }
            if ($keyProvided -and $store -eq 'encrypted' -and $patch.apiKey -and $patch.apiKey.StartsWith('dpapi:')) {
                Write-OcSuccess (Get-OcText 'Saved provider and DPAPI-encrypted key to {0}' $path)
            }
            elseif ($keyProvided -and $store -eq 'plain') {
                Write-OcWarning (Get-OcText 'Saved provider and plain-text key to {0}' $path)
            }
            else {
                Write-OcSuccess (Get-OcText 'Saved provider to {0}' $path)
            }
        }
        catch {
            Write-OcError $_.Exception.Message
            Write-OcInfo 'Nothing was saved and the current session is unchanged.'
            $commitRuntime = $false
        }
    }
    else {
        Write-OcInfo 'Provider is active for this session only.'
        if ($keyProvided -and $store -in @('encrypted', 'plain')) {
            Write-OcWarning 'Because the provider is session-only, the key will not be written to config.'
        }
    }
    if ($commitRuntime) { $config.providers[$id] = $memoryProvider }
    else { return }

    if ($store -eq 'session' -and $keyProvided) {
        Write-OcInfo 'The new key is active for this session only.'
    }

    if ($store -eq 'env' -and $keyProvided) {
        $envName = Get-OcConnectEnvName -ProviderId $id
        Write-OcInfo (Get-OcText 'Set this in your PowerShell profile: $env:{0} = <your-key>' $envName)
    }

    if ($type -ne 'anthropic') {
        try {
            $count = @(Update-OcProviderModels -ProviderId $id).Count
            Write-OcSuccess (Get-OcText 'Discovered {0} model(s).' $count)
        }
        catch {
            Write-OcWarning (Get-OcText 'Model discovery failed: {0}' $_.Exception.Message)
        }
    }

    $selectedModel = Select-OcModelForProvider -ProviderId $id -DefaultModel $modelId -Persist $saveProvider
    if ($selectedModel) {
        $testAnswer = Read-OcConnectInput -Prompt 'Test this connection with a tiny request? [Y/n]'
        if ($testAnswer -notmatch '^(n|no)$') {
            [void](Test-OcProviderConnection -Provider $config.providers[$id] -ModelId $selectedModel)
        }
    }
}

function Connect-OcProviderInteractive {
    param([string]$ProviderId = '')

    $config = Get-OcConfig
    if (-not $ProviderId) {
        $selection = Select-OcProviderForConnect
        if ($null -eq $selection) { return }
        if ($selection.Kind -eq 'new') {
            Connect-OcCustomProvider
            return
        }
        $ProviderId = [string]$selection.Id
    }

    if (-not $ProviderId) { return }
    if ($ProviderId -eq 'databricks') {
        Connect-OcDatabricks -Provider $config.providers['databricks']
        return
    }
    if (-not $config.providers.ContainsKey($ProviderId)) {
        Write-OcError (Get-OcText 'Unknown provider: {0}' $ProviderId)
        return
    }

    Connect-OcExistingProvider -ProviderId $ProviderId
}
