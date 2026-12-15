# OpenCode-PS module loader.
# All implementation files are dot-sourced into this module scope so they can
# share private state without polluting the caller's session.

$script:ModuleRoot = $PSScriptRoot
# Why Computer.ps1 could not be loaded, when it could not. The loader owns it because Tools.ps1
# loads *after* Computer (see $coreOrder), so a reset there would erase the reason just recorded.
# Read back through Get-OcComputerUnavailableReason.
$script:OcComputerLoadError = ''

$coreOrder = @(
    'Util',
    'Config',
    'Text',
    'Http',
    'Databricks',
    'Provider',
    'Session',
    'Permission',
    'Computer',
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
    if ($name -eq 'Computer') {
        # Optional on purpose: a host AV/AMSI policy can refuse to load screen-capture and
        # input code. topt keeps working without computer use in that case (the tool stays
        # unregistered); the alternative is the whole module failing to import.
        # The reason is recorded, not warned: on a locked-down host this is the normal state,
        # computer use is off by default, and a warning on every single start is pure noise.
        # Start-OpenCode reports it once if computer use is actually asked for (see Agent.ps1).
        try { . $file }
        catch {
            $script:OcComputerLoadError = [string]$_.Exception.Message
            Write-OcLogOnce -Key 'computer-unavailable' -Message ('computer use is unavailable on this machine: ' + $_.Exception.Message)
        }
        continue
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
