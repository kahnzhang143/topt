# PowerShell plugin loading, hooks and custom tools.

$script:Plugins = @()
$script:PluginHooks = @{}

function Initialize-OcPlugins {
    $script:Plugins = @()
    $script:PluginHooks = @{}
    $config = Get-OcConfig
    $projectRoot = Get-OcProjectRoot
    $files = New-Object System.Collections.Generic.List[string]

    $globalDir = Join-Path (Get-OcDataDir) 'plugins'
    if (Test-Path -LiteralPath $globalDir) {
        foreach ($file in @(Get-ChildItem -LiteralPath $globalDir -Filter '*.ps1' -File -ErrorAction SilentlyContinue)) {
            [void]$files.Add($file.FullName)
        }
    }

    # Project plugins are loaded only when explicitly listed in config.
    foreach ($item in @($config.plugins)) {
        if ($null -eq $item) { continue }
        $pathValue = $null
        if ($item -is [string]) { $pathValue = $item }
        elseif ($item -is [System.Collections.IDictionary] -and $item.path) { $pathValue = [string]$item.path }
        if (-not $pathValue) { continue }
        $path = Resolve-OcPath -Path $pathValue -Base $projectRoot
        if (Test-Path -LiteralPath $path) { [void]$files.Add($path) }
        else { Write-OcWarning "Plugin not found: $path" }
    }

    $seen = @{}
    foreach ($path in $files) {
        $key = $path.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        Load-OcPlugin -Path $path
    }
}

function Load-OcPlugin {
    param([string]$Path)

    $name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    Write-OcLog -Level 'INFO' -Message "loading plugin $Path"

    $result = @()
    try {
        $result = @(& $Path)
    }
    catch {
        Write-OcWarning "Plugin '$name' failed to load: $($_.Exception.Message)"
        return
    }

    $descriptor = $null
    for ($index = $result.Count - 1; $index -ge 0; $index--) {
        if ($result[$index] -is [System.Collections.IDictionary]) {
            $descriptor = $result[$index]
            break
        }
    }
    if ($null -eq $descriptor) {
        Write-OcWarning "Plugin '$name' did not return a plugin descriptor hashtable."
        return
    }

    $pluginName = [string]$descriptor.name
    if (-not $pluginName) { $pluginName = $name }

    $hookCount = 0
    if ($descriptor.hooks -is [System.Collections.IDictionary]) {
        foreach ($hookName in @('OnSessionStart', 'OnUserMessage', 'OnToolBefore', 'OnToolAfter', 'OnTurnEnd', 'OnShutdown')) {
            if ($descriptor.hooks.Contains($hookName) -and $descriptor.hooks[$hookName] -is [scriptblock]) {
                if (-not $script:PluginHooks.ContainsKey($hookName)) {
                    $script:PluginHooks[$hookName] = @()
                }
                $script:PluginHooks[$hookName] += @{
                    plugin = $pluginName
                    hook   = $descriptor.hooks[$hookName]
                }
                $hookCount++
            }
        }
    }

    $toolCount = 0
    foreach ($tool in @($descriptor.tools)) {
        if ($null -eq $tool -or -not $tool.name -or -not $tool.handler) { continue }
        if ($script:Tools.ContainsKey([string]$tool.name)) {
            Write-OcWarning "Plugin '$pluginName' tool '$($tool.name)' conflicts with an existing tool; skipped."
            continue
        }
        $permission = 'ask'
        if ($tool.permission) { $permission = [string]$tool.permission }
        $parameters = $tool.parameters
        if ($null -eq $parameters) { $parameters = @{ type = 'object'; properties = @{} } }
        Register-OcTool -Name ([string]$tool.name) -Description ([string]$tool.description) `
            -Parameters $parameters -Handler $tool.handler -Permission $permission -Source 'plugin'
        $toolCount++
    }

    $script:Plugins += @{
        name        = $pluginName
        version     = [string]$descriptor.version
        path        = $Path
        hooks       = $hookCount
        tools       = $toolCount
        description = [string]$descriptor.description
    }
    Write-OcLog -Level 'INFO' -Message "plugin $pluginName loaded (hooks=$hookCount tools=$toolCount)"
}

function Invoke-OcPluginHook {
    param(
        [string]$Name,
        [object[]]$Arguments = @()
    )

    if (-not $script:PluginHooks.ContainsKey($Name)) { return $null }
    $results = @()
    foreach ($entry in $script:PluginHooks[$Name]) {
        try {
            $results += (& $entry.hook @Arguments)
        }
        catch {
            Write-OcWarning "Plugin '$($entry.plugin)' hook $Name failed: $($_.Exception.Message)"
        }
    }
    return $results
}

function Invoke-OcPluginToolBefore {
    param([string]$ToolName, $Arguments)

    $results = @(Invoke-OcPluginHook -Name 'OnToolBefore' -Arguments @($ToolName, $Arguments))
    foreach ($result in $results) {
        if ($result -is [bool] -and -not $result) { return $false }
    }
    return $true
}

function Invoke-OcPluginToolAfter {
    param([string]$ToolName, $Arguments, $Result)
    Invoke-OcPluginHook -Name 'OnToolAfter' -Arguments @($ToolName, $Arguments, $Result) | Out-Null
}

function Invoke-OcPluginUserMessage {
    param([string]$Text)

    $results = @(Invoke-OcPluginHook -Name 'OnUserMessage' -Arguments @($Text))
    foreach ($result in $results) {
        if ($result -is [string] -and $result) { return $result }
    }
    return $Text
}

function Get-OcPluginList {
    return $script:Plugins
}
