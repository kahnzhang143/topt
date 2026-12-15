# OpenCode-PS module loader.
# All implementation files are dot-sourced into this module scope so they can
# share private state without polluting the caller's session.

$script:ModuleRoot = $PSScriptRoot

$coreOrder = @(
    'Util',
    'Config',
    'Text',
    'Http',
    'Databricks',
    'Provider',
    'Session',
    'Permission',
    'Diagnostics',
    'Product',
    'Prompt',
    'Tools',
    'Subagent',
    'Mcp',
    'Plugin',
    'Skill',
    'CustomCommand',
    'Memory',
    'Workspace',
    'Agent',
    'WebServer'
)

foreach ($name in $coreOrder) {
    $file = Join-Path (Join-Path $PSScriptRoot 'Core') "$name.ps1"
    if (-not (Test-Path -LiteralPath $file)) {
        throw "OpenCode-PS is missing implementation file: $file"
    }
    . $file
}

$uiOrder = @('Theme', 'Render', 'Input', 'Connect', 'Commands')
foreach ($name in $uiOrder) {
    $file = Join-Path (Join-Path $PSScriptRoot 'UI') "$name.ps1"
    if (-not (Test-Path -LiteralPath $file)) {
        throw "OpenCode-PS is missing implementation file: $file"
    }
    . $file
}

Export-ModuleMember -Function *
