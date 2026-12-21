# Tool registry and built-in tools.

$script:Tools = @{}
$script:ToolsInitialized = $false
# Set by a host that can reach the user (the web server), so the question tool does
# not have to guess whether a human is listening.
$script:QuestionHandler = $null

function Set-OcQuestionHandler {
    param([scriptblock]$Handler = $null)
    $script:QuestionHandler = $Handler
}

function Register-OcTool {
    param(
        [string]$Name,
        [string]$Description,
        [hashtable]$Parameters,
        [scriptblock]$Handler,
        [string]$Permission = '',
        [scriptblock]$Resource = $null,
        [string]$Source = 'builtin',
        [bool]$Hidden = $false,
        # True when the tool's permission resource *is* a file path. Only those tools get the
        # alias checks (see Get-OcToolPermissionPlan): a pattern (grep/glob) or a git action
        # is authorized by its own rule, and applying a file path to it changed decisions -
        # a deny on "src" would have denied the pattern "src" of an unrelated search.
        [bool]$PathResource = $false
    )

    if (-not $Permission) { $Permission = $Name }
    if ($null -eq $Parameters) { $Parameters = @{ type = 'object'; properties = @{} } }
    if (-not $Parameters.type) { $Parameters.type = 'object' }
    if (-not $Parameters.properties) { $Parameters.properties = @{} }

    $script:Tools[$Name] = @{
        name         = $Name
        description  = $Description
        parameters   = $Parameters
        handler      = $Handler
        permission   = $Permission
        resource     = $Resource
        source       = $Source
        hidden       = $Hidden
        pathResource = $PathResource
    }
}

function Get-OcTool {
    param([string]$Name)
    if (-not $script:ToolsInitialized) { Initialize-OcTools }
    if ($script:Tools.ContainsKey($Name)) { return $script:Tools[$Name] }
    return $null
}

function Get-OcToolNames {
    if (-not $script:ToolsInitialized) { Initialize-OcTools }
    return @((Get-OcDictionaryKeys -Dictionary $script:Tools) | Sort-Object)
}

function Get-OcAgentToolPolicy {
    # The tools an agent may use, as an unambiguous policy: Restricted = $false (no list
    # at all) means "everything that is not hidden", Restricted = $true with an empty
    # Tools list means "no tools". The flag matters because PowerShell's pipeline turns
    # @() into "no output", and "no output" assigned to a variable reads as $null - the
    # explicit "tools = @()" case would silently turn into "no restriction at all".
    #
    # Keeping this in one place matters for the same reason the list exists: it decides
    # what the model is *offered* and what the executor *accepts*, and the executor used to
    # look only at the global registry, so a model that returned a tool it was never given
    # could still run it.
    param([string]$AgentName = '')

    if (-not $AgentName) { $AgentName = $script:CurrentAgent }
    $agent = Get-OcAgentConfig -Name $AgentName
    if (-not $agent -or $null -eq $agent.tools) { return @{ Restricted = $false; Tools = @() } }
    return @{ Restricted = $true; Tools = @($agent.tools) }
}

function Get-OcAgentAllowedTools {
    # The list alone, for callers that only need to know what to show. Callers that
    # *decide* whether a call may run use Get-OcAgentToolPolicy, so an empty list is not
    # confused with "no list".
    param([string]$AgentName = '')

    $policy = Get-OcAgentToolPolicy -AgentName $AgentName
    return @($policy.Tools)
}

function Get-OcToolDefinitions {
    if (-not $script:ToolsInitialized) { Initialize-OcTools }

    $policy = Get-OcAgentToolPolicy
    $definitions = @()
    foreach ($name in ((Get-OcDictionaryKeys -Dictionary $script:Tools) | Sort-Object)) {
        $tool = $script:Tools[$name]
        if ($tool.hidden) { continue }
        if ($policy.Restricted -and $name -notin $policy.Tools) { continue }
        $decision = Get-OcPermissionDecision -Action $tool.permission -Resource '*'
        if ($decision -eq 'deny') { continue }
        $definitions += @{
            name        = $tool.name
            description = $tool.description
            parameters  = $tool.parameters
        }
    }
    return $definitions
}

function Get-OcToolResultStatus {
    # Classifies a tool *result string*. The executor records the real status
    # (Get-OcLastToolStatus) and that is what the agent loop uses; this text classifier
    # is the fallback for results that arrive as text only (a replayed session, a
    # plugin, a parallel batch). The patterns are anchored to the exact framework
    # messages, so a file that merely mentions "Permission denied" is not misreported
    # as a failed call.
    param([string]$Result, [switch]$InvalidArguments)

    $status = @{ ok = $true; errorCode = '' }
    if ($InvalidArguments) { return @{ ok = $false; errorCode = 'ARGUMENT_ERROR' } }
    if ([string]::IsNullOrEmpty($Result)) { return $status }

    $text = $Result.Trim()
    if ($text -match "^Permission denied by user for tool '[^']+'\.?$") {
        return @{ ok = $false; errorCode = 'PERMISSION_DENIED' }
    }
    if ($text -match '^Blocked by permission') {
        return @{ ok = $false; errorCode = 'PERMISSION_DENIED' }
    }
    if ($text -match "^(Unknown tool:|Tool '[^']+' (failed|is missing)|Invalid JSON arguments|Blocked by a plugin|Missing required)") {
        return @{ ok = $false; errorCode = 'TOOL_ERROR' }
    }
    return $status
}

function Set-OcLastToolStatus {
    # The executor reports what happened here; the agent loop uses it instead of pattern
    # matching the returned text. Reported statuses are authoritative, including a
    # success: a tool that runs fine but prints "Permission denied by user for tool
    # 'read'." must not be turned into a failure by the text classifier.
    param([string]$ErrorCode = '', [bool]$Ok = $true)

    $script:OcLastToolErrorCode = [string]$ErrorCode
    $script:OcLastToolOk = [bool]$Ok
    $script:OcLastToolReported = $true
    return @{ ok = [bool]$Ok; errorCode = [string]$ErrorCode; reported = $true }
}

function Reset-OcLastToolStatus {
    # Called before a tool call whose result may arrive from somewhere else (a parallel
    # batch runs in its own runspace), so a stale status is never attributed to it.
    $script:OcLastToolErrorCode = ''
    $script:OcLastToolOk = $true
    $script:OcLastToolReported = $false
    return @{ ok = $true; errorCode = ''; reported = $false }
}

function Get-OcLastToolStatus {
    param([switch]$Reset)

    $status = @{
        ok        = [bool]$script:OcLastToolOk
        errorCode = [string]$script:OcLastToolErrorCode
        reported  = [bool]$script:OcLastToolReported
    }
    if ($Reset) { [void](Reset-OcLastToolStatus) }
    return $status
}

function Get-OcSensitivePathResources {
    # The resources a path has to be authorized against: the path the caller asked for
    # and, when it is (or goes through) a link, the resolved target. A rule that denies
    # .env must apply when the file is reached through a link named notes.txt, so both
    # names are checked rather than only the sensitive one being used as a boolean.
    param([string]$Path, [string]$Root = '')

    $resources = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrEmpty($Path)) { return $resources }
    if (-not $Root) { $Root = Get-OcProjectRoot }

    $requested = $Path
    $canonical = $null
    try { $canonical = Get-OcLinkResolvedPath -Path $Path } catch { $canonical = $null }

    foreach ($item in @($requested, $canonical)) {
        if ([string]::IsNullOrEmpty($item)) { continue }
        $label = ''
        try { $label = Format-OcPath -Path $item -Root $Root } catch { $label = $item }
        if ($label -and -not $resources.Contains($label)) { [void]$resources.Add($label) }
    }
    return $resources
}

function Get-OcToolSensitiveResources {
    # Every sensitive resource a call touches, '' when nothing matches the sensitive
    # patterns. Returning all of them matters for a batch: patch used to authorize only
    # the first sensitive file, so a later denied one never reached the permission check.
    # A sensitive path contributes both its visible name and its resolved target, so a
    # targeted deny on the real file is honoured through a link too.
    param([string]$ToolName, $Arguments)

    $resources = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Arguments -or $Arguments -isnot [System.Collections.IDictionary]) { return $resources }

    $root = Get-OcProjectRoot
    if ($Arguments.Contains('path') -and $Arguments['path']) {
        try {
            $candidatePath = Resolve-OcPath -Path ([string]$Arguments['path']) -Base $root
            if (Test-OcSensitivePath -Path $candidatePath -FollowLinks) {
                foreach ($item in @(Get-OcSensitivePathResources -Path $candidatePath -Root $root)) {
                    if (-not $resources.Contains($item)) { [void]$resources.Add($item) }
                }
            }
        }
        catch { }
    }

    if ($ToolName -eq 'patch' -and $Arguments.Contains('edits')) {
        foreach ($edit in @($Arguments['edits'])) {
            if ($null -eq $edit -or -not $edit.path) { continue }
            try {
                $candidatePath = Resolve-OcPath -Path ([string]$edit.path) -Base $root
                if (Test-OcSensitivePath -Path $candidatePath -FollowLinks) {
                    foreach ($item in @(Get-OcSensitivePathResources -Path $candidatePath -Root $root)) {
                        if (-not $resources.Contains($item)) { [void]$resources.Add($item) }
                    }
                }
            }
            catch { }
        }
    }

    return $resources
}

function Get-OcPathResourceAliases {
    # Every name one file argument has to be authorized under: the spelling the caller
    # used, the canonical project relative path, and the resolved target of a link. A
    # targeted deny on protected.txt has to apply to ./protected.txt, sub/../protected.txt
    # and a junction that points at it, because the file that is read is the same file;
    # before this, only the raw spelling was checked for the *tool's* rules (a targeted
    # deny was bypassed by a different spelling, even though the sensitive rules already
    # looked at more than one name).
    param([string]$Path, [string]$Root = '')

    $aliases = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrEmpty($Path)) { return $aliases }
    if (-not $Root) { $Root = Get-OcProjectRoot }

    [void]$aliases.Add([string]$Path)

    $resolved = $null
    try { $resolved = Resolve-OcPath -Path $Path -Base $Root } catch { $resolved = $null }
    $target = $null
    if ($resolved) {
        try { $target = Get-OcLinkResolvedPath -Path $resolved } catch { $target = $null }
    }

    foreach ($item in @($resolved, $target)) {
        if ([string]::IsNullOrEmpty($item)) { continue }
        $label = ''
        try { $label = Format-OcPath -Path $item -Root $Root } catch { $label = '' }
        if (-not $label) { continue }
        if (-not $aliases.Contains($label)) { [void]$aliases.Add($label) }
    }
    return $aliases
}

function Get-OcToolExtraPermissionChecks {
    # Per file permission checks a batch tool needs on top of its own action/resource.
    # patch carries one action for several files, so each target is checked with the
    # rule that would apply to a single file edit: one denied file denies the batch.
    param([string]$ToolName, $Arguments, [string]$Action = '')

    $checks = New-Object System.Collections.Generic.List[object]
    if ($ToolName -ne 'patch') { return $checks }
    if ($null -eq $Arguments -or $Arguments -isnot [System.Collections.IDictionary]) { return $checks }
    if (-not $Arguments.Contains('edits')) { return $checks }

    $editAction = 'edit'
    if ($Action) { $editAction = $Action }
    foreach ($edit in @($Arguments['edits'])) {
        if ($null -eq $edit -or -not $edit.path) { continue }
        # Every spelling of the target (raw, canonical, resolved link target): a targeted
        # deny must not depend on how the path was written.
        foreach ($alias in @(Get-OcPathResourceAliases -Path ([string]$edit.path))) {
            [void]$checks.Add(@{ Action = $editAction; Resource = [string]$alias })
        }
    }
    return $checks
}

function Test-OcToolArgumentsInProject {
    # True when every path argument of a call resolves inside the project (or the
    # tool defaults to the project root). Batches of unattended read-only tools may
    # only run when this holds: nothing outside the project can be touched.
    param($Arguments)

    if ($null -eq $Arguments -or $Arguments -isnot [System.Collections.IDictionary]) { return $true }

    $projectRoot = Get-OcProjectRoot
    foreach ($key in @('path', 'filePath', 'file', 'directory', 'cwd', 'workdir')) {
        if (-not $Arguments.Contains($key)) { continue }
        $value = [string]$Arguments[$key]
        if (-not $value) { continue }
        try {
            $resolved = Resolve-OcPath -Path $value -Base $projectRoot
        }
        catch {
            return $false
        }
        if (-not (Test-OcPathWithin -Path $resolved -Root $projectRoot)) { return $false }
    }
    return $true
}

function Get-OcLogRedactionSecrets {
    # The values a log line must never contain. Collected only when a line is about to be written,
    # so unprotecting the provider key is not paid for on every tool call.
    $list = New-Object System.Collections.Generic.List[string]
    try {
        $config = Get-OcConfig
        if ($config) {
            foreach ($id in @((Get-OcDictionaryKeys -Dictionary $config.providers))) {
                $key = Get-OcProviderApiKey -Provider $config.providers[$id]
                if ($key) { [void]$list.Add([string]$key) }
            }
            $searchKey = Get-OcSearchApiKey -Search $config.search
            if ($searchKey) { [void]$list.Add([string]$searchKey) }
        }
    }
    catch { }
    return $list.ToArray()
}

function Invoke-OcTool {
    # The reported status slot (Get-OcLastToolStatus) is per runspace, but tool calls nest:
    # a subagent runs its own read/grep calls through this same function. A nested call is
    # therefore transparent - it must not hijack or overwrite what the outer call reports.
    param(
        [string]$Name,
        $Arguments,
        [switch]$SkipPermission,
        [switch]$Spinner
    )

    $depth = 0
    if ($script:OcToolDepth) { $depth = [int]$script:OcToolDepth }
    $previousStatus = $null
    if ($depth -gt 0) { $previousStatus = Get-OcLastToolStatus }
    else { [void](Reset-OcLastToolStatus) }
    $script:OcToolDepth = $depth + 1

    try {
        return (Invoke-OcToolCore -Name $Name -Arguments $Arguments -SkipPermission:$SkipPermission -Spinner:$Spinner)
    }
    finally {
        $script:OcToolDepth = $depth
        if ($depth -gt 0 -and $previousStatus) {
            # Put the outer call's status back: the agent loop asked about the outer call,
            # not about the last inner read of a subagent.
            if ($previousStatus.reported) {
                [void](Set-OcLastToolStatus -ErrorCode ([string]$previousStatus.errorCode) -Ok ([bool]$previousStatus.ok))
            }
            else {
                [void](Reset-OcLastToolStatus)
            }
        }
    }
}

function Invoke-OcToolCore {
    param(
        [string]$Name,
        $Arguments,
        [switch]$SkipPermission,
        # Draw a "still running" line while the handler blocks. Only the interactive
        # agent loop sets it, and never for tools that read the console themselves.
        [switch]$Spinner
    )

    $tool = Get-OcTool -Name $Name
    try { Enter-OcProductBudget -Kind 'tool' }
    catch { [void](Set-OcLastToolStatus -ErrorCode 'BUDGET_EXCEEDED' -Ok $false); return $_.Exception.Message }

    if ($null -eq $tool) {
        [void](Set-OcLastToolStatus -ErrorCode 'ARGUMENT_ERROR' -Ok $false)
        return "Unknown tool: $Name"
    }

    # The agent's own tool list is enforced here, not only when the definitions are sent
    # to the model: a model can return a tool it was never offered. The policy flag is
    # what separates "an explicit empty list" from "no list at all".
    $policy = Get-OcAgentToolPolicy
    if ($policy.Restricted -and $Name -notin $policy.Tools) {
        [void](Set-OcLastToolStatus -ErrorCode 'PERMISSION_DENIED' -Ok $false)
        $allowed = @($policy.Tools)
        return "Tool '$Name' is not available in this agent (allowed: $(($allowed | Sort-Object) -join ', '))."
    }

    $argsHash = ConvertTo-OcHashtable -InputObject $Arguments
    if ($null -eq $argsHash -or $argsHash -isnot [System.Collections.IDictionary]) { $argsHash = @{} }

    # Plugin gate. The hooks live here, in the one place every tool call goes through, so
    # the CLI turn, a subagent, a parallel worker and the web turn all pass through them
    # (they used to be called only by the CLI agent loop, so a plugin that blocked a read
    # was bypassed by task/web).
    if (-not (Invoke-OcPluginToolBefore -ToolName $Name -Arguments $argsHash)) {
        [void](Set-OcLastToolStatus -ErrorCode 'PERMISSION_DENIED' -Ok $false)
        return 'Blocked by a plugin.'
    }

    $required = @()
    if ($tool.parameters.required) { $required = @($tool.parameters.required) }
    foreach ($key in $required) {
        if (-not $argsHash.Contains($key) -or $null -eq $argsHash[$key]) {
            [void](Set-OcLastToolStatus -ErrorCode 'ARGUMENT_ERROR' -Ok $false)
            return "Tool '$Name' is missing required argument '$key'."
        }
    }

    # What has to be authorized comes from one place (Get-OcToolPermissionPlan), so the
    # sequential path and the parallel pre-check cannot disagree about the action, the
    # resource or the sensitive files involved. Whether it is allowed, and any prompt,
    # is decided by Request-OcToolPermission.
    $plan = Get-OcToolPermissionPlan -ToolName $Name -Arguments $argsHash
    $action = [string]$plan.action
    $resource = [string]$plan.resource

    if (-not $SkipPermission) {
        # A batch call is authorized per file: patch used to look only at the first
        # sensitive path, so a later file with a deny rule (or a sensitive one) never
        # reached the check. Both lists follow links, so they are only built when there
        # is a decision to make.
        $sensitiveResources = @($plan.sensitive)
        $extraChecks = @(Get-OcToolExtraPermissionChecks -ToolName $Name -Arguments $argsHash -Action $action)
        # The other names of a file argument are checked too (targeted deny / spelling).
        foreach ($alias in @($plan.aliases)) {
            $extraChecks += @{ Action = $action; Resource = [string]$alias }
        }
        $permission = Request-OcToolPermission -Action $action -Resource $resource -ToolName $Name -Arguments $argsHash `
            -SensitiveResources $sensitiveResources -ExtraChecks $extraChecks
        if (-not $permission.Allowed) {
            [void](Set-OcLastToolStatus -ErrorCode 'PERMISSION_DENIED' -Ok $false)
            return "Permission denied by user for tool '$Name'."
        }
        if ($permission.EditedCommand) {
            if ($Name -ne 'bash') {
                [void](Set-OcLastToolStatus -ErrorCode 'ARGUMENT_ERROR' -Ok $false)
                return 'Only the builtin bash tool supports command editing.'
            }
            # The user rewrote the command. Approving the original is not approving the edit, so
            # the final command is evaluated again: an explicit deny covering it must still win,
            # exactly as if it had been requested directly. The user's confirmation is only
            # allowed to make a command runnable, never to override a deny.
            $argsHash.command = [string]$permission.EditedCommand
            $editedDecision = Get-OcPermissionDecision -Action $action -Resource ([string]$permission.EditedCommand)
            if ($editedDecision -eq 'deny') {
                [void](Set-OcLastToolStatus -ErrorCode 'PERMISSION_DENIED' -Ok $false)
                return "Permission denied for tool '$Name': a deny rule covers the edited command."
            }
        }
    }

    # The debug log is a file that can leave the machine (a support bundle, sync, a shared profile),
    # so tool arguments are redacted on the way in: the configured credential values and any
    # credential-shaped text are masked, and the line is capped - which also means a long command is
    # logged as a preview instead of in full (S03). Built only when a line is actually written, so
    # the provider key is not unprotected on every tool call.
    if ($script:OcDebug -and $script:OcLogPath) {
        $logArgs = Protect-OcDiagnosticText -Text (Format-OcToolArgs -Name $Name -Arguments $argsHash) -Secrets (Get-OcLogRedactionSecrets) -Limit 300
        Write-OcLog -Level 'INFO' -Message "tool $Name args=$logArgs"
    }

    $spinnerState = $null
    if ($Spinner) { $spinnerState = Start-OcSpinner -Label $Name }

    # A handler that started executing gets its OnToolAfter exactly once, failure included:
    # the old early return in the catch skipped the hook, so an audit or statistics plugin
    # lost the end of every failed call.
    $failed = $false
    $failureMessage = ''
    try {
        $result = & $tool.handler $argsHash
    }
    catch {
        $failed = $true
        $failureMessage = $_.Exception.Message
        Write-OcLog -Level 'ERROR' -Message "tool $Name failed: $failureMessage"
        [void](Set-OcLastToolStatus -ErrorCode 'TOOL_ERROR' -Ok $false)
        $result = $null
    }
    finally {
        Stop-OcSpinner -Spinner $spinnerState
    }

    $text = ''
    if ($failed) {
        $text = "Tool '$Name' failed: $failureMessage"
    }
    elseif ($null -eq $result) {
        $text = '(no output)'
    }
    elseif ($result -is [string]) {
        $text = $result
    }
    elseif ($result -is [System.Collections.IEnumerable] -and -not ($result -is [string])) {
        $text = (@($result) | ForEach-Object { [string]$_ }) -join "`n"
    }
    else {
        $text = [string]$result
    }

    if ([string]::IsNullOrEmpty($text)) { $text = '(no output)' }

    # Truncation is configurable via options.maxToolOutput / options.maxToolOutputLines.
    # A value of 0 disables that soft dimension. The hard ceiling always applies, so a
    # runaway result (a byte array stringified into megabytes of numbers, say) can
    # never fill the context window; it is reported instead of applied silently.
    $maxLength = 50000
    $maxLines = 2000
    $ceiling = 100000
    if ($script:Config -and $script:Config.options) {
        if ($null -ne $script:Config.options.maxToolOutput) { $maxLength = [int]$script:Config.options.maxToolOutput }
        if ($null -ne $script:Config.options.maxToolOutputLines) { $maxLines = [int]$script:Config.options.maxToolOutputLines }
        if ($null -ne $script:Config.options.maxToolOutputCeiling) { $ceiling = [int]$script:Config.options.maxToolOutputCeiling }
    }
    if ($ceiling -le 0) { $ceiling = 100000 }

    $limitLength = $maxLength
    if ($limitLength -le 0 -or $limitLength -gt $ceiling) { $limitLength = $ceiling }

    $lineCount = @($text -split "`r?`n").Count
    $overLength = ($limitLength -gt 0 -and $text.Length -gt $limitLength)
    $overLines = ($maxLines -gt 0 -and $lineCount -gt $maxLines)
    if ($overLength -or $overLines) {
        $savedPath = $null
        try {
            $savedPath = Save-OcToolOutput -ToolName $Name -Text $text
        }
        catch {
            Write-OcLog -Level 'WARN' -Message "Could not save full tool output: $($_.Exception.Message)"
        }

        $text = Limit-OcText -Text $text -MaxLength $limitLength -MaxLines $maxLines
        if ($overLength -and $maxLength -le 0) {
            $text += "`n[options.maxToolOutput is 0 (unlimited); the hard ceiling of $ceiling characters applied instead]"
        }
        if ($savedPath) {
            $text += "`n[full output saved: $savedPath]"
        }
    }

    $hint = Get-OcOutputHint -Text $text
    if ($hint) { $text += "`n$hint" }

    # The matching OnToolAfter hook (see the before hook above). It runs for every call whose
    # handler started, and a hook that throws never replaces the tool's own result.
    try { Invoke-OcPluginToolAfter -ToolName $Name -Arguments $argsHash -Result $text }
    catch { Write-OcLog -Level 'WARN' -Message ("plugin OnToolAfter hook failed for {0}: {1}" -f $Name, $_.Exception.Message) }

    # The handler may already have reported an outcome of its own (a child runspace whose
    # command ended in a terminating error). Only default to success when nothing was
    # reported: overwriting a reported failure would turn it into a success.
    $reported = Get-OcLastToolStatus
    if (-not $reported.reported) { [void](Set-OcLastToolStatus -ErrorCode '' -Ok $true) }
    return $text
}

function Initialize-OcTools {
    $script:Tools = @{}
    Register-OcBuiltinTools
    $script:ToolsInitialized = $true
}

function Initialize-OcHostTools {
    # The one place that stands up a runspace for an agent: builtin tools, then plugins,
    # then (when asked) MCP servers. Every fresh runspace has to use it, because hand written
    # orders drifted: the parallel task worker never loaded plugins (so a plugin that blocks
    # a read was bypassed by tasks), and the web turn started MCP before the builtin registry
    # and lost every mcp__ tool on the first definitions call.
    #
    # -WithMcp is for hosts that expose MCP tools to the model (the CLI and the web turn).
    param([switch]$WithMcp)

    Initialize-OcTools
    Initialize-OcPlugins

    if (-not $WithMcp) { return }

    $config = $null
    try { $config = Get-OcConfig } catch { $config = $null }
    if ($null -eq $config -or $null -eq $config.mcp -or @((Get-OcDictionaryKeys -Dictionary $config.mcp)).Count -eq 0) { return }

    try { Initialize-OcMcpServers -Quiet }
    catch {
        Write-OcLogOnce -Key 'host-mcp-init' -Message ('MCP servers were not started: ' + $_.Exception.Message)
    }
}

function Register-OcBuiltinTools {
    $readDefault = 2000
    if ($script:Config -and $script:Config.options -and $null -ne $script:Config.options.maxReadLines) {
        $readDefault = [int]$script:Config.options.maxReadLines
    }
    $readLimitHint = if ($readDefault -gt 0) { "Maximum lines to return (default $readDefault)." } else { 'Maximum lines to return (default: all lines).' }
    $bashDefault = Get-OcOptionLimit -Key 'bashTimeout' -Default 120000
    if ($bashDefault -le 0) { $bashDefault = 120000 }
    $bashTimeoutHint = "Timeout in milliseconds (default $bashDefault)."

    Register-OcTool -Name 'read' -Description 'Read a text file with line numbers, or list a directory. Use offset and limit to page through large files.' -Permission 'read' -Parameters @{
        type = 'object'
        properties = @{
            path   = @{ type = 'string'; description = 'File or directory path, relative to the project root.' }
            offset = @{ type = 'integer'; description = 'Zero-based line offset.' }
            limit  = @{ type = 'integer'; description = $readLimitHint }
        }
        required = @('path')
    } -Handler { param($a) Invoke-OcReadTool -Arguments $a } -PathResource $true

    Register-OcTool -Name 'write' -Description 'Create or completely replace a text file. Creates missing parent directories. Prefer edit for small changes.' -Permission 'edit' -Parameters @{
        type = 'object'
        properties = @{
            path    = @{ type = 'string'; description = 'File path relative to the project root.' }
            content = @{ type = 'string'; description = 'Full file content.' }
        }
        required = @('path', 'content')
    } -Handler { param($a) Invoke-OcWriteTool -Arguments $a } -PathResource $true

    Register-OcTool -Name 'edit' -Description 'Replace an exact string in a file. oldString must match once unless replaceAll is true. Read the file first.' -Permission 'edit' -Parameters @{
        type = 'object'
        properties = @{
            path       = @{ type = 'string'; description = 'File path relative to the project root.' }
            oldString  = @{ type = 'string'; description = 'Exact text to replace.' }
            newString  = @{ type = 'string'; description = 'Replacement text.' }
            replaceAll = @{ type = 'boolean'; description = 'Replace every occurrence.' }
        }
        required = @('path', 'oldString', 'newString')
    } -Handler { param($a) Invoke-OcEditTool -Arguments $a } -PathResource $true

    Register-OcTool -Name 'list' -Description 'List the entries of a directory (non-recursive).' -Permission 'list' -Parameters @{
        type = 'object'
        properties = @{
            path = @{ type = 'string'; description = 'Directory path relative to the project root.' }
        }
        required = @()
    } -Handler { param($a) Invoke-OcListTool -Arguments $a } -PathResource $true

    Register-OcTool -Name 'glob' -Description 'Find files by a glob pattern such as **/*.ps1. Searches the project root unless path is set.' -Permission 'glob' -Parameters @{
        type = 'object'
        properties = @{
            pattern = @{ type = 'string'; description = 'Glob pattern using *, ? and **.' }
            path    = @{ type = 'string'; description = 'Directory to search, relative to the project root.' }
            hidden  = @{ type = 'boolean'; description = 'Include hidden files.' }
            limit   = @{ type = 'integer'; description = 'Maximum results (default 100).' }
        }
        required = @('pattern')
    } -Resource { param($a) [string]$a.pattern } -Handler { param($a) Invoke-OcGlobTool -Arguments $a }

    Register-OcTool -Name 'grep' -Description 'Search file contents with a regular expression (or literal text) and return path:line matches.' -Permission 'grep' -Parameters @{
        type = 'object'
        properties = @{
            pattern       = @{ type = 'string'; description = 'Regular expression, or literal text when literal is true.' }
            path          = @{ type = 'string'; description = 'File or directory to search.' }
            include       = @{ type = 'string'; description = 'Glob filter such as *.ps1.' }
            literal       = @{ type = 'boolean'; description = 'Treat pattern as literal text.' }
            caseSensitive = @{ type = 'boolean'; description = 'Case-sensitive search.' }
            limit         = @{ type = 'integer'; description = 'Maximum matching lines (default 100).' }
        }
        required = @('pattern')
    } -Resource { param($a) [string]$a.pattern } -Handler { param($a) Invoke-OcGrepTool -Arguments $a }

    Register-OcTool -Name 'bash' -Description 'Run PowerShell code in a fresh runspace in the project directory. Use workdir instead of cd. Interactive commands are not supported.' -Permission 'bash' -Parameters @{
        type = 'object'
        properties = @{
            command = @{ type = 'string'; description = 'PowerShell code to run.' }
            workdir = @{ type = 'string'; description = 'Working directory relative to the project root.' }
            timeout = @{ type = 'integer'; description = $bashTimeoutHint }
        }
        required = @('command')
    } -Handler { param($a) Invoke-OcBashTool -Arguments $a }

    Register-OcTool -Name 'webfetch' -Description 'Fetch an HTTP or HTTPS URL and return readable text (HTML is converted to text).' -Permission 'webfetch' -Parameters @{
        type = 'object'
        properties = @{
            url     = @{ type = 'string'; description = 'Absolute http(s) URL.' }
            format  = @{ type = 'string'; enum = @('text', 'markdown', 'html'); description = 'Output format.' }
            timeout = @{ type = 'integer'; description = 'Timeout in seconds (default 30).' }
        }
        required = @('url')
    } -Handler { param($a) Invoke-OcWebFetchTool -Arguments $a }

    Register-OcTool -Name 'websearch' -Description 'Search the web and return ranked titles, URLs and snippets. Backend defaults to config search.provider (duckduckgo, brave, bing or searxng).' -Permission 'websearch' -Parameters @{
        type = 'object'
        properties = @{
            query   = @{ type = 'string'; description = 'Search query.' }
            count   = @{ type = 'integer'; description = 'Maximum results (default 8, max 20).' }
            backend = @{ type = 'string'; enum = @('duckduckgo', 'brave', 'bing', 'searxng'); description = 'Override the configured backend.' }
        }
        required = @('query')
    } -Resource { param($a) [string]$a.query } -Handler { param($a) Invoke-OcWebSearchTool -Arguments $a }

    Register-OcTool -Name 'lint' -Description 'Lint PowerShell scripts: uses PSScriptAnalyzer when installed, otherwise a fast built-in syntax check. Call it after editing .ps1 files.' -Permission 'lint' -Parameters @{
        type = 'object'
        properties = @{
            path     = @{ type = 'string'; description = 'File or directory to lint (default: project root).' }
            severity = @{ type = 'string'; description = 'Comma separated severities for PSScriptAnalyzer: Error, Warning, Information.' }
            analyzer = @{ type = 'boolean'; description = 'Set false to force the built-in syntax check.' }
            limit    = @{ type = 'integer'; description = 'Maximum findings (default 100).' }
        }
        required = @()
    } -Handler { param($a) Invoke-OcLintTool -Arguments $a } -PathResource $true

    Register-OcTool -Name 'git' -Description 'Inspect git status, diff, log, show or branch, and commit staged changes. This tool does not run git add.' -Permission 'git' -Parameters @{
        type = 'object'
        properties = @{
            action  = @{ type = 'string'; enum = @('status', 'diff', 'log', 'show', 'branch', 'commit') }
            path    = @{ type = 'string'; description = 'Optional path filter.' }
            staged  = @{ type = 'boolean'; description = 'For diff, show staged changes.' }
            message = @{ type = 'string'; description = 'Commit message when action is commit.' }
            count   = @{ type = 'integer'; description = 'Number of log entries (default 10).' }
        }
        required = @('action')
    } -Resource { param($a) [string]$a.action } -Handler { param($a) Invoke-OcGitTool -Arguments $a }

    Register-OcTool -Name 'patch' -Description 'Apply multiple exact-string edits across one or more files in one call. All edits are validated before any file is written.' -Permission 'edit' -Resource { param($a) 'patch' } -Parameters @{
        type = 'object'
        properties = @{
            edits = @{
                type = 'array'
                items = @{
                    type = 'object'
                    properties = @{
                        path       = @{ type = 'string' }
                        oldString  = @{ type = 'string' }
                        newString  = @{ type = 'string' }
                        replaceAll = @{ type = 'boolean' }
                    }
                    required = @('path', 'oldString', 'newString')
                }
            }
        }
        required = @('edits')
    } -Handler { param($a) Invoke-OcPatchTool -Arguments $a }

    Register-OcTool -Name 'todowrite' -Description 'Replace the session todo list. Use it to track multi-step work.' -Permission 'todowrite' -Parameters @{
        type = 'object'
        properties = @{
            todos = @{
                type = 'array'
                items = @{
                    type = 'object'
                    properties = @{
                        content = @{ type = 'string' }
                        status  = @{ type = 'string'; enum = @('pending', 'in_progress', 'completed', 'cancelled') }
                    }
                    required = @('content')
                }
            }
        }
        required = @('todos')
    } -Handler { param($a) Invoke-OcTodoWriteTool -Arguments $a }

    Register-OcTool -Name 'todoread' -Description 'Read the current session todo list.' -Permission 'todoread' -Parameters @{
        type = 'object'
        properties = @{}
        required = @()
    } -Handler { param($a) Invoke-OcTodoReadTool -Arguments $a }

    Register-OcTool -Name 'task' -Description 'Delegate a read-only exploration task to a subagent. Returns the subagent final answer.' -Permission 'task' -Parameters @{
        type = 'object'
        properties = @{
            description = @{ type = 'string'; description = 'Short task label.' }
            prompt      = @{ type = 'string'; description = 'Complete instructions for the subagent.' }
            agent       = @{ type = 'string'; description = 'Subagent name (default explore).' }
        }
        required = @('description', 'prompt')
    } -Resource { param($a) if ($a.agent) { [string]$a.agent } else { 'explore' } } -Handler { param($a) Invoke-OcTaskTool -Arguments $a }

    Register-OcTool -Name 'tasks' -Description 'Run multiple read-only subagents in parallel and return their combined findings.' -Permission 'task' -Resource { param($a) 'parallel' } -Parameters @{
        type = 'object'
        properties = @{
            tasks = @{
                type = 'array'
                items = @{
                    type = 'object'
                    properties = @{
                        description = @{ type = 'string' }
                        prompt      = @{ type = 'string' }
                        agent       = @{ type = 'string' }
                    }
                    required = @('prompt')
                }
            }
        }
        required = @('tasks')
    } -Handler { param($a) Invoke-OcParallelTasks -Arguments $a }

    Register-OcTool -Name 'skill' -Description 'Load the full instructions of an available skill by name.' -Permission 'skill' -Parameters @{
        type = 'object'
        properties = @{
            name = @{ type = 'string'; description = 'Skill name.' }
        }
        required = @('name')
    } -Handler { param($a) Invoke-OcSkillTool -Arguments $a }

    Register-OcTool -Name 'memory' -Description 'Save, search, get, list or forget project/global memories.' -Permission 'memory' -Parameters @{
        type = 'object'
        properties = @{
            action  = @{ type = 'string'; enum = @('save', 'search', 'get', 'list', 'forget') }
            title   = @{ type = 'string' }
            content = @{ type = 'string' }
            tags    = @{ type = 'array'; items = @{ type = 'string' } }
            scope   = @{ type = 'string'; enum = @('project', 'global') }
            query   = @{ type = 'string' }
            id      = @{ type = 'string' }
            limit   = @{ type = 'integer' }
        }
        required = @('action')
    } -Resource { param($a) [string]$a.action } -Handler { param($a) Invoke-OcMemoryTool -Arguments $a }

    Register-OcTool -Name 'question' -Description 'Ask the user one or more questions and wait for the answer. Use this instead of asking in plain text whenever the user should pick between options: plain text gives them nothing to click, while this tool renders selectable choices in both the CLI and the web UI. Options are selectable, and the user can always reply with their own text instead. Write the header, the question and every option label in the user''s language (Chinese when the user writes Chinese), never in a different language than the one the user used.' -Permission 'question' -Parameters @{
        type = 'object'
        properties = @{
            questions = @{
                type = 'array'
                items = @{
                    type = 'object'
                    properties = @{
                        header      = @{ type = 'string'; description = 'Short label shown above the question, such as Scope.' }
                        question    = @{ type = 'string' }
                        options     = @{
                            type = 'array'
                            items = @{
                                type = 'object'
                                properties = @{
                                    label       = @{ type = 'string' }
                                    description = @{ type = 'string'; description = 'One line explaining the trade-off of this option.' }
                                }
                                required = @('label')
                            }
                        }
                        multiple    = @{ type = 'boolean'; description = 'Allow selecting more than one option.' }
                        allowCustom = @{ type = 'boolean'; description = 'Allow a free-form answer. Defaults to true.' }
                    }
                    required = @('question')
                }
            }
        }
        required = @('questions')
    } -Handler { param($a) Invoke-OcQuestionTool -Arguments $a }
    Register-OcTool -Name 'verify' -Description 'Run bounded native syntax checks on project PowerShell/JSON/XML files. Does not execute project code. Returns passed/failed/skipped; validation failures are marked explicitly.' -Permission 'read' -PathResource $true -Parameters @{
        type = 'object'; properties = @{ path = @{ type = 'string' } }
    } -Handler {
        param($a)
        $report = Invoke-OcProjectVerification -Path $(if($a.path){[string]$a.path}else{'.'})
        if ($report.failed -gt 0) { [void](Set-OcLastToolStatus -ErrorCode 'VALIDATION_FAILED' -Ok $false) }
        return (ConvertTo-OcJson -InputObject $report -Pretty)
    }
    Register-OcTool -Name 'finddoc' -Description 'Search an explicitly built local text index. Returns authorized unchanged file chunks with line ranges and hashes. No network. Tell the user to run /index if the index is missing.' -Permission 'read' -Resource { param($a) 'local-document-index' } -Parameters @{
        type = 'object'; properties = @{ query = @{ type = 'string' }; limit = @{ type = 'integer' } }; required = @('query')
    } -Handler { param($a) ConvertTo-OcJson -InputObject (Search-OcDocumentIndex -Query ([string]$a.query) -Limit $(if($a.limit){[int]$a.limit}else{8})) -Pretty }
    Register-OcTool -Name 'propose' -Description 'Propose 1-20 complete file replacements without writing workspace files. Returns a reviewable ID; only the user can run /apply. Files must be readable, non-sensitive and inside this workspace.' -Permission 'propose' -Resource { param($a) 'file-proposal' } -Parameters @{
        type = 'object'; properties = @{ title = @{ type = 'string' }; edits = @{ type = 'array'; items = @{ type = 'object'; properties = @{ path = @{ type = 'string' }; content = @{ type = 'string' } }; required = @('path','content') } } }; required = @('edits')
    } -Handler { param($a) Format-OcProductReport -Report (New-OcFileProposal -Edits $a.edits -Title ([string]$a.title)) }

}

function Get-OcProjectFiles {
    param([string]$Root, [bool]$Hidden = $false)

    $rootFull = [System.IO.Path]::GetFullPath($Root)
    $exclude = '[\\/](\.git|node_modules|\.venv|venv|__pycache__|dist|build|\.next|\.cache|target|\.idea|\.vs)[\\/]'
    $items = @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force:$Hidden -ErrorAction SilentlyContinue)
    return @($items | Where-Object { $_.FullName -notmatch $exclude })
}

function Format-OcDirectoryListing {
    param([string]$Path, [string]$ProjectRoot)

    $entries = @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue | Sort-Object Name)
    $lines = @(('Directory: ' + (Format-OcPath -Path $Path -Root $ProjectRoot)))
    $count = 0
    foreach ($entry in $entries) {
        $count++
        if ($count -gt 200) {
            $lines += ('  ... ' + ($entries.Count - 200) + ' more entries')
            break
        }
        if ($entry.PSIsContainer) {
            $lines += ('  [dir]  ' + $entry.Name + '/')
        }
        else {
            $lines += ('  [file] ' + $entry.Name + '  (' + (Format-OcBytes -Bytes $entry.Length) + ')')
        }
    }
    if ($entries.Count -eq 0) { $lines += '  (empty)' }
    return ($lines -join "`n")
}

function Invoke-OcReadTool {
    param($Arguments)

    $projectRoot = Get-OcProjectRoot
    $path = Resolve-OcPath -Path ([string]$Arguments.path) -Base $projectRoot
    if (-not $path) { throw 'path is required' }
    Assert-OcExternalPath -Path $path
    if (-not (Test-Path -LiteralPath $path)) { throw "Path not found: $path" }

    $item = Get-Item -LiteralPath $path
    if ($item.PSIsContainer) {
        return Format-OcDirectoryListing -Path $path -ProjectRoot $projectRoot
    }
    if ($item.Length -gt 10MB) {
        throw "File is too large to read ($(Format-OcBytes -Bytes $item.Length))."
    }
    if (Test-OcBinaryFile -Path $path) {
        throw 'Binary files are not supported by the read tool.'
    }

    $info = Read-OcTextFile -Path $path
    $lines = @($info.Text -split "`r?`n")
    if ($info.Text -eq '') { $lines = @() }

    $offset = 0
    if ($null -ne $Arguments.offset) { $offset = [int]$Arguments.offset }
    if ($offset -lt 0) { $offset = 0 }

    # The default page size is configurable (options.maxReadLines); 0 means read
    # every remaining line. An explicit tool limit always wins.
    $defaultLimit = 2000
    if ($script:Config -and $script:Config.options -and $null -ne $script:Config.options.maxReadLines) {
        $defaultLimit = [int]$script:Config.options.maxReadLines
    }
    $limit = $defaultLimit
    if ($null -ne $Arguments.limit) { $limit = [int]$Arguments.limit }

    if ($lines.Count -eq 0) { return '(empty file)' }
    if ($offset -ge $lines.Count) {
        throw "offset $offset is past the end of the file ($($lines.Count) lines)."
    }

    $end = $lines.Count
    if ($limit -gt 0) { $end = [Math]::Min($lines.Count, $offset + $limit) }
    $output = New-Object System.Collections.Generic.List[string]
    for ($index = $offset; $index -lt $end; $index++) {
        $line = [string]$lines[$index]
        $lineCap = Get-OcOptionLimit -Key 'maxReadLineLength' -Default 2000
        if ($lineCap -gt 0 -and $line.Length -gt $lineCap) { $line = $line.Substring(0, $lineCap) + '...' }
        [void]$output.Add(('{0,5}| {1}' -f ($index + 1), $line))
    }

    $text = $output -join "`n"
    if ($end -lt $lines.Count) {
        $text += "`n[showing lines $($offset + 1)-$end of $($lines.Count); use offset=$end for more]"
    }
    return $text
}

function Invoke-OcWriteTool {
    param($Arguments)

    $projectRoot = Get-OcProjectRoot
    $path = Resolve-OcPath -Path ([string]$Arguments.path) -Base $projectRoot
    if (-not $path) { throw 'path is required' }
    Assert-OcExternalPath -Path $path
    if (Test-Path -LiteralPath $path) {
        $item = Get-Item -LiteralPath $path
        if ($item.PSIsContainer) { throw "Path is a directory: $path" }
    }

    $content = [string]$Arguments.content
    if ($null -eq $Arguments.content) { throw 'content is required' }

    $encoding = [System.Text.UTF8Encoding]::new($false)
    $hasBom = $false
    $newline = "`n"

    # Snapshot before the existence check: a file that does not exist yet still needs a
    # snapshot, so /undo can remove it again.
    $productSnapshot = Add-OcSnapshot -Path $path -Tool 'write'

    if (Test-Path -LiteralPath $path) {
        $info = Read-OcTextFile -Path $path
        $encoding = $info.Encoding
        $hasBom = $info.HasBom
        $newline = $info.NewLine
    }

    $content = [regex]::Replace($content, "`r?`n", "`n")
    if ($newline -eq "`r`n") { $content = $content.Replace("`n", "`r`n") }

    # Atomic: the target is replaced through a temporary neighbour, so a failure (or a
    # killed process) can never leave a half written file behind.
    Write-OcTextFileAtomic -Path $path -Text $content -Encoding $encoding -HasBom $hasBom
    Complete-OcProductSnapshot -Path $path -Snapshot $productSnapshot
    $relative = Format-OcPath -Path $path -Root $projectRoot
    $lineCount = @($content -split "`r?`n").Count
    $result = "Wrote $relative ($($content.Length) chars, $lineCount lines)."
    $hint = Get-OcLintHint -Path $path
    if ($hint) { $result += "`n$hint" }
    return $result
}

function Invoke-OcEditTool {
    param($Arguments)

    $projectRoot = Get-OcProjectRoot
    $path = Resolve-OcPath -Path ([string]$Arguments.path) -Base $projectRoot
    if (-not $path) { throw 'path is required' }
    Assert-OcExternalPath -Path $path
    if (-not (Test-Path -LiteralPath $path)) { throw "File not found: $path" }
    $item = Get-Item -LiteralPath $path
    if ($item.PSIsContainer) { throw "Path is a directory: $path" }

    $oldString = [string]$Arguments.oldString
    $newString = [string]$Arguments.newString
    if ([string]::IsNullOrEmpty($oldString)) { throw 'oldString must not be empty' }
    if ($null -eq $Arguments.newString) { throw 'newString is required' }
    $replaceAll = ConvertTo-OcBool -Value $Arguments.replaceAll -Default $false

    $info = Read-OcTextFile -Path $path
    $original = $info.Text
    $normalized = $original.Replace("`r`n", "`n")
    $oldNormalized = $oldString.Replace("`r`n", "`n")
    $newNormalized = $newString.Replace("`r`n", "`n")

    $occurrences = Get-OcStringOccurrences -Text $normalized -Needle $oldNormalized
    if ($occurrences.Count -eq 0) {
        throw 'oldString was not found. Read the file and copy the exact text, including indentation.'
    }
    if ($occurrences.Count -gt 1 -and -not $replaceAll) {
        $locations = ($occurrences.Lines -join ', ')
        throw "oldString matches $($occurrences.Count) locations (lines $locations). Add surrounding context or set replaceAll=true."
    }

    $updatedNormalized = $normalized.Replace($oldNormalized, $newNormalized)
    if ($info.NewLine -eq "`r`n") {
        $updated = $updatedNormalized.Replace("`n", "`r`n")
    }
    else {
        $updated = $updatedNormalized
    }

    $productSnapshot = Add-OcSnapshot -Path $path -Tool 'edit'
    # Atomic, like write: an edit must not truncate the file it is editing.
    Write-OcTextFileAtomic -Path $path -Text $updated -Encoding $info.Encoding -HasBom $info.HasBom
    Complete-OcProductSnapshot -Path $path -Snapshot $productSnapshot

    $diff = @(Get-OcLineDiff -OldText $original -NewText $updated -MaxLines 120)
    $lines = @()
    foreach ($line in $diff) {
        $prefix = '  '
        if ($line.Type -eq '+') { $prefix = '+ ' }
        elseif ($line.Type -eq '-') { $prefix = '- ' }
        elseif ($line.Type -eq '...') { $prefix = '...' }
        $lines += ($prefix + $line.Text)
    }
    $relative = Format-OcPath -Path $path -Root $projectRoot
    $result = ("Edited $relative ($($occurrences.Count) replacement(s)).`n" + ($lines -join "`n"))
    $hint = Get-OcLintHint -Path $path
    if ($hint) { $result += "`n$hint" }
    return $result
}

function Invoke-OcListTool {
    param($Arguments)

    $projectRoot = Get-OcProjectRoot
    $pathValue = '.'
    if ($Arguments.path) { $pathValue = [string]$Arguments.path }
    $path = Resolve-OcPath -Path $pathValue -Base $projectRoot
    Assert-OcExternalPath -Path $path
    if (-not (Test-Path -LiteralPath $path)) { throw "Path not found: $path" }

    $item = Get-Item -LiteralPath $path
    if ($item.PSIsContainer) {
        return Format-OcDirectoryListing -Path $path -ProjectRoot $projectRoot
    }
    return ("File: $(Format-OcPath -Path $path -Root $projectRoot) ($(Format-OcBytes -Bytes $item.Length))")
}

function Invoke-OcGlobTool {
    param($Arguments)

    $projectRoot = Get-OcProjectRoot
    $pattern = [string]$Arguments.pattern
    if (-not $pattern) { throw 'pattern is required' }
    $pattern = $pattern.Replace('\', '/')
    if ($pattern.StartsWith('./')) { $pattern = $pattern.Substring(2) }

    $rootValue = '.'
    if ($Arguments.path) { $rootValue = [string]$Arguments.path }
    $root = Resolve-OcPath -Path $rootValue -Base $projectRoot
    Assert-OcExternalPath -Path $root
    if (-not (Test-Path -LiteralPath $root)) { throw "Path not found: $root" }

    $limit = 100
    if ($null -ne $Arguments.limit) { $limit = [int]$Arguments.limit }
    if ($limit -le 0) { $limit = 100 }

    $hidden = ConvertTo-OcBool -Value $Arguments.hidden -Default $false
    $files = @(Get-OcProjectFiles -Root $root -Hidden $hidden)
    $regex = ConvertTo-OcGlobRegex -Pattern $pattern
    $matchedFiles = New-Object System.Collections.Generic.List[string]

    foreach ($file in $files) {
        # Only files whose real target stays in the project: a link inside the repository
        # must not make an outside path look like a project file (the name is metadata, so
        # this is about not advertising paths the other tools would refuse to read).
        if (-not (Test-OcFileWithinRoot -Path $file.FullName -Root $root)) { continue }
        $relative = (Get-OcRelativePath -BasePath $root -TargetPath $file.FullName).Replace('\', '/')
        if ([regex]::IsMatch($relative, $regex, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
            [void]$matchedFiles.Add($relative)
            if ($matchedFiles.Count -ge ($limit * 20)) { break }
        }
    }

    $sorted = @($matchedFiles | Sort-Object -Unique | Select-Object -First $limit)
    if ($sorted.Count -eq 0) { return '(no matches)' }
    $output = $sorted -join "`n"
    if ($matchedFiles.Count -gt $limit) {
        $output += "`n[showing first $limit matches]"
    }
    return $output
}

function Convert-OcHtmlToText {
    param([string]$Html)

    $text = [regex]::Replace($Html, '(?is)<script.*?</script>', ' ')
    $text = [regex]::Replace($text, '(?is)<style.*?</style>', ' ')
    $text = [regex]::Replace($text, '(?is)<br\s*/?>', "`n")
    $text = [regex]::Replace($text, '(?is)</(p|div|li|h[1-6]|tr|section|article)>', "`n")
    $text = [regex]::Replace($text, '<[^>]+>', ' ')
    $text = [System.Net.WebUtility]::HtmlDecode($text)
    $text = [regex]::Replace($text, '[ \t]+', ' ')
    $text = [regex]::Replace($text, '(\r?\n){3,}', "`n`n")
    return $text.Trim()
}

function Test-OcFileWithinRoot {
    # True when a file's *real* target (through any link) stays inside Root. Files found by
    # enumerating the project tree are inside it by construction, so the only way their
    # target can be outside is a link that escapes - which is exactly what a repository can
    # add to make an outside file look like a project file. A link that cannot be resolved
    # is not trusted.
    param([string]$Path, [string]$Root, $LinkCache = $null)

    if ([string]::IsNullOrEmpty($Path)) { return $false }
    if ([string]::IsNullOrEmpty($Root)) { $Root = Get-OcProjectRoot }
    $target = $null
    try { $target = Get-OcLinkResolvedPath -Path $Path -FreeCache $LinkCache } catch { $target = $null }
    if ([string]::IsNullOrEmpty($target)) { return $false }
    return [bool](Test-OcPathWithin -Path $target -Root $Root)
}

function Test-OcGrepSensitivePath {
    # Cached sensitive-path test so a scan over hundreds of files reads the config
    # once. grep output lands in the model context, so sensitive files must not be
    # a way around the sensitive-path permission check. The link target is resolved
    # too (a symlink alias to .env has an innocent name), and LinkCache remembers
    # the directories already found free of links for this one scan.
    param([string]$Path, $Cache, $LinkCache = $null)

    if ([string]::IsNullOrEmpty($Path)) { return $false }
    $key = $Path.ToLowerInvariant()
    if ($Cache.ContainsKey($key)) { return [bool]$Cache[$key] }
    $flag = [bool](Test-OcSensitivePath -Path $Path -FollowLinks -FreeCache $LinkCache)
    $Cache[$key] = $flag
    return $flag
}

function Invoke-OcGrepTool {
    param($Arguments)

    $projectRoot = Get-OcProjectRoot
    $pattern = [string]$Arguments.pattern
    if (-not $pattern) { throw 'pattern is required' }

    $rootValue = '.'
    if ($Arguments.path) { $rootValue = [string]$Arguments.path }
    $root = Resolve-OcPath -Path $rootValue -Base $projectRoot
    Assert-OcExternalPath -Path $root
    if (-not (Test-Path -LiteralPath $root)) { throw "Path not found: $root" }

    $literal = ConvertTo-OcBool -Value $Arguments.literal -Default $false
    $caseSensitive = ConvertTo-OcBool -Value $Arguments.caseSensitive -Default $false
    $limit = 100
    if ($null -ne $Arguments.limit) { $limit = [int]$Arguments.limit }
    if ($limit -le 0) { $limit = 100 }
    $include = ''
    if ($Arguments.include) { $include = [string]$Arguments.include }

    $rg = [bool](Get-OcGrepToolPath)
    $rgPath = if ($rg) { Get-OcGrepToolPath } else { '' }
    $sensitiveCache = @{}
    $linkCache = @{}
    # Count the files, not the matching lines: a .env with 20 hits used to report
    # "20 sensitive file(s) skipped".
    $sensitiveFiles = @{}
    if ($rg) {
        $rgArguments = @('--line-number', '--no-heading', '--color', 'never', '--max-columns', '500', '--max-columns-preview')
        if ($literal) { $rgArguments += '-F' }
        if (-not $caseSensitive) { $rgArguments += '-i' }
        if ($include) { $rgArguments += @('-g', $include) }
        $rgArguments += @('--', $pattern, $root)

        # Collected incrementally with a deadline instead of @(& rg ...). The old form let rg print
        # every hit in the workspace and materialised all of it before the 100-line limit could
        # apply, so a common pattern in a large tree spent the whole memory and IO budget first,
        # and an rg that stopped responding was waited on forever (R11). Lines are read in chunks
        # (so no single line is allocated unbounded), the process tree is stopped as soon as
        # `limit` matches are accepted, and raw lines / total time are capped too.
        $lines = New-Object System.Collections.Generic.List[string]
        $budget = Get-OcGrepResourceBudget
        $scanBudget = [int]$budget.ScanLines      # raw rg lines considered
        $timeBudgetMs = [int]$budget.TimeMs       # wall clock for the whole search
        $stderrChars = [int]$budget.StderrChars
        $scanLimit = [Math]::Max(1, $limit)
        $rawLines = 0
        $stoppedEarly = $false
        $rgError = ''
        $seenMatch = $false
        $timedOut = $false
        $errorDrain = $null
        $watch = [Diagnostics.Stopwatch]::StartNew()

        $process = $null
        try {
            $startInfo = New-Object System.Diagnostics.ProcessStartInfo
            $startInfo.FileName = $rgPath
            # Arguments (a command line string), not ArgumentList: the latter does not exist on
            # Windows PowerShell 5.1, where this would fail outright. rg is a native program, so the
            # native argv escaping is the right one for it.
            $startInfo.Arguments = (@($rgArguments | ForEach-Object { ConvertTo-OcArgString -Argument ([string]$_) }) -join ' ')
            $startInfo.UseShellExecute = $false
            $startInfo.CreateNoWindow = $true
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardError = $true

            $process = New-Object System.Diagnostics.Process
            $process.StartInfo = $startInfo
            [void]$process.Start()

            # stderr is drained by the shared bounded helper: a full 4 KB pipe would block rg before
            # it produced any more output, and ReadToEndAsync avoided the block but accumulated the
            # whole stream, so an error path could grow memory without bound and bypass the tool
            # output limit (T06).
            $errorDrain = Start-OcBoundedDrain -Reader $process.StandardError -MaxChars $stderrChars -MaxLineChars 2048

            $stream = $process.StandardOutput
            $buffer = [char[]]::new(8192)
            $builder = New-Object System.Text.StringBuilder
            $outOfBudget = $false
            while (-not $stoppedEarly -and -not $outOfBudget) {
                if ($watch.Elapsed.TotalMilliseconds -gt $timeBudgetMs) {
                    # The deadline, reached between reads instead of while waiting for one - the per-line
                    # work (the sensitive-path and link checks) is what usually uses the budget up. This
                    # exit used to set only $stoppedEarly, so the partial result below was reported as a
                    # complete successful search with no timeout notice at all: a burst of output that
                    # ran the clock out answered "(no matches)" while the fixture was full of matches
                    # (D03). Every deadline exit now means the same thing.
                    $stoppedEarly = $true
                    $timedOut = $true
                    break
                }
                # A synchronous Read cannot be interrupted, so the deadline could never end a search
                # whose stdout simply never arrives (T04): the read is started asynchronously and
                # waited for only up to what is left of the budget. The read task cannot be
                # cancelled, so the stream is not reused afterwards.
                $remainingMs = [int][Math]::Max(1, ($timeBudgetMs - $watch.Elapsed.TotalMilliseconds))
                $readTask = $stream.ReadAsync($buffer, 0, $buffer.Length)
                $completed = $false
                try { $completed = $readTask.Wait($remainingMs) } catch { $completed = $false }
                if (-not $completed) {
                    # The deadline hit while waiting for data: stop the whole tree and report it, and
                    # never touch the still-pending task again.
                    try { Stop-OcProcessTree -ProcessId ([int]$process.Id) -ExpectedName ([string]$process.ProcessName) } catch { }
                    $stoppedEarly = $true
                    $timedOut = $true
                    break
                }
                $read = 0
                try { $read = $readTask.GetAwaiter().GetResult() } catch { break }
                if ($read -le 0) { break }
                for ($index = 0; $index -lt $read; $index++) {
                    $character = $buffer[$index]
                    if ($character -ne "`n") {
                        # A very long single line is truncated rather than accumulated.
                        if ($builder.Length -lt 8192) { [void]$builder.Append($character) }
                        continue
                    }
                    $line = $builder.ToString()
                    [void]$builder.Clear()
                    $rawLines++
                    if ($rawLines -gt $scanBudget) { $outOfBudget = $true; $stoppedEarly = $true; break }
                    if ($line -match '^(?<path>.+?):(?<line>\d+):(?<text>.*)$') {
                        $seenMatch = $true
                        $matchPath = $Matches['path']
                        if (Test-OcGrepSensitivePath -Path $matchPath -Cache $sensitiveCache -LinkCache $linkCache) {
                            $sensitiveFiles[$matchPath.ToLowerInvariant()] = $true
                            continue
                        }
                        # A file whose real target leaves the project is not a project file:
                        # reporting a match in it would hand out content from anywhere.
                        if (-not (Test-OcFileWithinRoot -Path $matchPath -Root $root -LinkCache $linkCache)) {
                            $sensitiveFiles[$matchPath.ToLowerInvariant()] = $true
                            continue
                        }
                        $relative = Format-OcPath -Path $matchPath -Root $projectRoot
                        [void]$lines.Add("$relative`:$($Matches['line']): $($Matches['text'])")
                        if ($lines.Count -ge $scanLimit) { $stoppedEarly = $true; break }
                    }
                }
            }

            # rg only has to be waited for when it was not cut short; a limit hit means the
            # process is still producing output and is stopped instead.
            if ($stoppedEarly) {
                try { Stop-OcProcessTree -ProcessId ([int]$process.Id) -ExpectedName ([string]$process.ProcessName) } catch { }
            }
            else {
                try { if (-not $process.HasExited) { $process.WaitForExit(5000) | Out-Null } } catch { }
            }
            try {
                if ($errorDrain) {
                    # Reading a bounded tail, never Task.Result: Result blocks unboundedly when the
                    # task has not completed, which would undo the deadline (T05).
                    Close-OcBoundedDrain -Drain $errorDrain -WaitMs 500
                    $rgError = Get-OcBoundedDrainText -Drain $errorDrain
                }
            }
            catch { $rgError = '' }
            $exitCode = 0
            try { $exitCode = [int]$process.ExitCode } catch { $exitCode = 0 }
        }
        finally {
            # The drain is closed here as well: an exception between starting it and the read below
            # would otherwise leave the runspace behind.
            if ($errorDrain) { try { Close-OcBoundedDrain -Drain $errorDrain -WaitMs 500 } catch { } }
            if ($process) { try { if (-not $process.HasExited) { Stop-OcProcessTree -ProcessId ([int]$process.Id) -ExpectedName ([string]$process.ProcessName) } } catch { }; try { $process.Dispose() } catch { } }
        }

        if ($timedOut) {
            throw ('grep timed out after ' + [Math]::Round($timeBudgetMs / 1000.0, 1) + 's without reading enough output; the rg process was stopped. Narrow the pattern or path.')
        }
        if ($stoppedEarly -and ($lines.Count -lt $scanLimit) -and $rawLines -gt $scanBudget) {
            # Stopped by the raw-line budget rather than by reaching the limit.
            $exitCode = 1
        }
        if (-not $stoppedEarly -and $exitCode -gt 1) {
            $message = 'grep failed: rg exited with code ' + $exitCode + '.'
            if ($rgError) { $message += ' ' + $rgError.Trim() }
            throw $message
        }
        if ($exitCode -le 1 -or $stoppedEarly) {
            $noteParts = @()
            if ($stoppedEarly -and $rawLines -gt $scanBudget) { $noteParts += 'search stopped after ' + $scanBudget + ' output lines; narrow the pattern or path' }
            elseif ($stoppedEarly -and $lines.Count -ge $scanLimit) { $noteParts += 'stopped at the ' + $scanLimit + '-match limit' }
            if ($sensitiveFiles.Count -gt 0) { $noteParts += "$($sensitiveFiles.Count) sensitive file(s) skipped" }
            $note = ''
            if ($noteParts.Count -gt 0) { $note = "`n[" + ($noteParts -join '; ') + ']' }
            if ($lines.Count -eq 0) {
                if ($seenMatch -and $stoppedEarly) { return ('(no reportable matches)' + $note) }
                return ('(no matches)' + $note)
            }
            return (($lines -join "`n") + $note)
        }
    }

    $files = @(Get-OcProjectFiles -Root $root)
    $results = New-Object System.Collections.Generic.List[string]
    foreach ($file in $files) {
        $relative = Format-OcPath -Path $file.FullName -Root $projectRoot
        if ($include -and -not (($file.Name -like $include) -or ($relative -like $include))) { continue }
        if (Test-OcBinaryFile -Path $file.FullName) { continue }
        if (Test-OcGrepSensitivePath -Path $file.FullName -Cache $sensitiveCache -LinkCache $linkCache) {
            $sensitiveFiles[$file.FullName.ToLowerInvariant()] = $true
            continue
        }
        # The same rule as the rg path: the real target has to stay in the project.
        if (-not (Test-OcFileWithinRoot -Path $file.FullName -Root $root -LinkCache $linkCache)) {
            $sensitiveFiles[$file.FullName.ToLowerInvariant()] = $true
            continue
        }
        $foundMatches = @(Select-String -LiteralPath $file.FullName -Pattern $pattern -SimpleMatch:$literal -CaseSensitive:$caseSensitive -ErrorAction SilentlyContinue)
        foreach ($match in $foundMatches) {
            [void]$results.Add("$relative`:$($match.LineNumber): $($match.Line.Trim())")
            if ($results.Count -ge $limit) { break }
        }
        if ($results.Count -ge $limit) { break }
    }

    $note = ''
    if ($sensitiveFiles.Count -gt 0) { $note = "`n[$($sensitiveFiles.Count) sensitive file(s) skipped]" }
    if ($results.Count -eq 0) { return ('(no matches)' + $note) }
    return (($results -join "`n") + $note)
}

function Add-OcBoundedText {
    # Appends to a StringBuilder while it stays under the budget; reports whether the
    # text was dropped. Used to keep a runaway command from filling memory before the
    # output limit (which is applied later) can be measured.
    param($Builder, [string]$Text, [int]$MaxChars)

    if ([string]::IsNullOrEmpty($Text)) { return $false }
    if ($Builder.Length -ge $MaxChars) { return $true }
    $room = $MaxChars - $Builder.Length
    if ($Text.Length -gt $room) {
        [void]$Builder.Append($Text.Substring(0, $room))
        return $true
    }
    [void]$Builder.Append($Text)
    return $false
}

function Receive-OcStreamRecords {
    # Drains the child runspace's error and information streams so their own buffers do
    # not grow while the command runs. Errors keep at most MaxErrors lines; host output
    # goes through the same character budget as the pipeline output.
    #
    # Each record is taken with the indexer and then removed by position, never with
    # Clear(): a snapshot count followed by Clear() drops records the command appended
    # in between. Count/index/RemoveAt is also the only form that does not block -
    # enumerating a PSDataCollection yields a blocking enumerator while the pipeline is
    # still running, which would silently disable the caller's timeout.
    param($PowerShell, $ErrorLines, $InfoBuilder, [int]$MaxErrors = 200, [int]$MaxChars = 200000)

    $dropped = $false
    try {
        $errorStream = $PowerShell.Streams.Error
        $guard = 0
        while ($errorStream.Count -gt 0 -and $guard -lt 100000) {
            $guard++
            $record = $null
            try {
                $record = $errorStream[0]
                $errorStream.RemoveAt(0)
            }
            catch { break }
            if ($null -eq $record) { continue }
            if ($ErrorLines.Count -lt $MaxErrors) { [void]$ErrorLines.Add($record.ToString()) }
            else { $dropped = $true }
        }
    }
    catch { }

    try {
        $infoStream = $PowerShell.Streams.Information
        $guard = 0
        while ($infoStream.Count -gt 0 -and $guard -lt 100000) {
            $guard++
            $record = $null
            try {
                $record = $infoStream[0]
                $infoStream.RemoveAt(0)
            }
            catch { break }
            if ($null -eq $record -or $null -eq $record.MessageData) { continue }
            if (Add-OcBoundedText -Builder $InfoBuilder -Text ($record.MessageData.ToString() + "`n") -MaxChars $MaxChars) { $dropped = $true }
        }
    }
    catch { }

    return $dropped
}

function Invoke-OcPowerShellCommand {
    param(
        [string]$Command,
        [string]$Cwd,
        [int]$TimeoutMs = 120000
    )

    if (-not $Cwd) { $Cwd = Get-OcProjectRoot }
    if ($TimeoutMs -le 0) { $TimeoutMs = 120000 }
    if ($TimeoutMs -gt 600000) { $TimeoutMs = 600000 }

    # The output is capped while the command runs, inside the child runspace: EndInvoke
    # only returns once the command is done, so collecting everything first let a chatty
    # command allocate its whole output before the tool limit (applied later) was
    # consulted. The child collapses its output into one small result object.
    $maxChars = 200000
    if ($script:Config -and $script:Config.options -and $null -ne $script:Config.options.maxToolOutputCeiling) {
        try { $maxChars = [int]$script:Config.options.maxToolOutputCeiling * 2 } catch { }
    }
    if ($maxChars -le 0) { $maxChars = 200000 }

    $scriptText = @"
`$ErrorActionPreference = 'Continue'
`$ProgressPreference = 'SilentlyContinue'
`$OutputEncoding = [System.Text.Encoding]::UTF8
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
`$__limit = $maxChars
`$__builder = New-Object System.Text.StringBuilder
`$__dropped = `$false
# A native program's exit code is the only reliable failure signal: a non-zero exit still
# leaves the PowerShell pipeline Completed, so it has to be read from $LASTEXITCODE here (and
# it holds the last exit code of a multi-command line). Cleared first so a command that runs
# no native program reports $null rather than a value left over from something else.
`$global:LASTEXITCODE = `$null
& {
$Command
} | ForEach-Object {
    if (-not `$__dropped) {
        `$__text = ''
        try { `$__text = (`$_ | Out-String -Width 200) } catch { `$__text = [string]`$_ }
        if (`$__builder.Length -ge `$__limit) { `$__dropped = `$true }
        else {
            `$__room = `$__limit - `$__builder.Length
            if (`$__text.Length -gt `$__room) { [void]`$__builder.Append(`$__text.Substring(0, `$__room)); `$__dropped = `$true }
            else { [void]`$__builder.Append(`$__text) }
        }
    }
}
[pscustomobject]@{
    Text = `$__builder.ToString()
    Dropped = `$__dropped
    NativeExitCode = `$global:LASTEXITCODE
}
"@

    $maxErrors = 200
    $errorLines = New-Object System.Collections.Generic.List[string]
    $infoBuilder = New-Object System.Text.StringBuilder
    $infoDropped = $false
    $report = $null
    $timedOut = $false
    $invokeError = $null
    $invokeState = ''
    $failed = $false
    $nativeExitCode = $null

    $powerShell = [powershell]::Create()
    $async = $null
    try {
        [void]$powerShell.Runspace.SessionStateProxy.Path.SetLocation($Cwd)
        [void]$powerShell.AddScript($scriptText)
        $async = $powerShell.BeginInvoke()

        $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
        while ($true) {
            if ($async.AsyncWaitHandle.WaitOne(100)) { break }
            if ((Get-Date) -gt $deadline) { $timedOut = $true; break }
            if (Receive-OcStreamRecords -PowerShell $powerShell -ErrorLines $errorLines -InfoBuilder $infoBuilder -MaxErrors $maxErrors -MaxChars $maxChars) { $infoDropped = $true }
        }

        if ($timedOut) {
            # Best effort: Stop() ends this runspace's pipeline. A native child process it
            # started is not reliably tracked, so a wedged one may outlive the call.
            try { $powerShell.Stop() } catch { }
        }
        else {
            try {
                $result = @($powerShell.EndInvoke($async))
                if ($result.Count -gt 0) { $report = $result[-1] }
            }
            catch { $invokeError = $_.Exception.Message }
            # A terminating error inside the child makes EndInvoke throw, but the state is
            # the authoritative signal (and it is also set when the error only shows up in
            # the stream). A non-terminating Write-Error leaves the state Completed and is
            # not a failed command.
            try { if ($powerShell.InvocationStateInfo) { $invokeState = [string]$powerShell.InvocationStateInfo.State } } catch { }
            if ($invokeState -eq 'Failed') { $failed = $true }
            if (Receive-OcStreamRecords -PowerShell $powerShell -ErrorLines $errorLines -InfoBuilder $infoBuilder -MaxErrors $maxErrors -MaxChars $maxChars) { $infoDropped = $true }
        }
    }
    finally {
        $powerShell.Dispose()
    }

    if ($timedOut) {
        throw "Command timed out after $([Math]::Round($TimeoutMs / 1000.0, 1)) seconds."
    }

    $parts = @()
    $dropped = $infoDropped
    if ($null -ne $report) {
        if ($null -ne $report.Text) {
            $textOutput = ([string]$report.Text).TrimEnd()
            if ($textOutput) { $parts += $textOutput }
        }
        if ($report.Dropped) { $dropped = $true }
        if ($null -ne $report.NativeExitCode) {
            try { $nativeExitCode = [int]$report.NativeExitCode } catch { $nativeExitCode = $null }
        }
    }
    # Host output (Write-Host) travels in the information stream, not the pipeline.
    if ($infoBuilder.Length -gt 0) {
        $infoText = $infoBuilder.ToString().TrimEnd()
        if ($infoText) { $parts += $infoText }
    }
    if ($errorLines.Count -gt 0) { $parts += (($errorLines | ForEach-Object { "[stderr] $_" }) -join "`n") }
    if ($invokeError) { $parts += "[error] $invokeError" }
    if ($null -ne $nativeExitCode -and $nativeExitCode -ne 0) { $parts += "[exit code] $nativeExitCode" }
    if ($dropped) { $parts += "[output truncated by topt while the command was running: it produced more than $maxChars characters]" }

    $result = ($parts -join "`n").Trim()
    if ($failed -or ($null -ne $nativeExitCode -and $nativeExitCode -ne 0)) {
        # The command itself failed: report it here, because the outer tool call would
        # otherwise pass the [error]/[stderr] text through as a successful result. A native
        # program that exits non-zero counts as a failure too, or the model (and /verify) is
        # told a failed command succeeded.
        [void](Set-OcLastToolStatus -ErrorCode 'TOOL_ERROR' -Ok $false)
    }
    if (-not $result) { return '(no output)' }
    return $result
}

function Invoke-OcBashTool {
    param($Arguments)

    $command = [string]$Arguments.command
    if ([string]::IsNullOrWhiteSpace($command)) { throw 'command is required' }

    $projectRoot = Get-OcProjectRoot
    $cwd = $projectRoot
    if ($Arguments.workdir) {
        $cwd = Resolve-OcPath -Path ([string]$Arguments.workdir) -Base $projectRoot
    }
    Assert-OcExternalPath -Path $cwd
    if (-not (Test-Path -LiteralPath $cwd)) { throw "Working directory not found: $cwd" }

    $timeout = Get-OcOptionLimit -Key 'bashTimeout' -Default 120000
    if ($timeout -le 0) { $timeout = 120000 }
    if ($null -ne $Arguments.timeout) { $timeout = [int]$Arguments.timeout }

    return Invoke-OcPowerShellCommand -Command $command -Cwd $cwd -TimeoutMs $timeout
}

function Invoke-OcWebFetchTool {
    param($Arguments)

    $url = [string]$Arguments.url
    if ($url -notmatch '^https?://') { throw 'url must start with http:// or https://' }
    $format = 'markdown'
    if ($Arguments.format) { $format = [string]$Arguments.format }
    $timeout = 30
    if ($null -ne $Arguments.timeout) { $timeout = [int]$Arguments.timeout }

    $result = Invoke-OcHttp -Method 'GET' -Url $url -HeaderTimeout $timeout
    $response = $result.Response
    try {
        $mediaType = ''
        if ($response.Content.Headers.ContentType -and $response.Content.Headers.ContentType.MediaType) {
            $mediaType = [string]$response.Content.Headers.ContentType.MediaType
        }
        if ($mediaType -and $mediaType -notmatch 'text|json|xml|javascript|html|x-yaml') {
            throw "Unsupported content type: $mediaType"
        }
        # No size limit and no read deadline on ReadAsStringAsync: a huge or stalled
        # response would hang the turn and could exhaust memory.
        $read = Read-OcHttpText -Response $response -MaxBytes 2097152 -TimeoutSeconds ([Math]::Max(10, $timeout))
        $text = [string]$read.Text
    }
    finally {
        $response.Dispose()
        if ($result.Request) { $result.Request.Dispose() }
        if ($result.Linked) { $result.Linked.Dispose() }
    }

    if ([bool]$read.Truncated) { $text += "`n[truncated]" }

    if ($format -eq 'html') { return $text }
    if ($format -eq 'markdown' -or $mediaType -match 'html' -or $text -match '(?i)<html') {
        return Convert-OcHtmlToText -Html $text
    }
    return $text
}

function Get-OcGrepToolPath {
    # The rg executable, or '' when it is not installed (the fallback scan is used then). A function so a
    # test can point the tool at a fixture executable instead of the machine's rg.
    param()

    $command = Get-Command -Name 'rg' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command -and $command.Source) { return [string]$command.Source }
    return ''
}

function Get-OcGrepResourceBudget {
    # Time, raw-line and stderr budgets for the rg path. A function so a test can shrink them rather
    # than waiting a minute for the deadline.
    param()

    return @{ TimeMs = 60000; ScanLines = 20000; StderrChars = 8192 }
}

function Get-OcSearchApiKey {
    param($Search, [string]$Vendor = '')

    $value = $null
    if ($Search -and $Search.apiKey) { $value = Unprotect-OcSecret -Value ([string]$Search.apiKey) }
    if (-not $value) {
        # After the generic variable, only the variable belonging to the vendor actually being
        # called is consulted. Falling through both sent a Brave key to Bing when both were set,
        # which moved one vendor's credential to the other and made the call fail (B20). The vendor
        # is passed in because the tool's backend argument can override search.provider.
        $providerName = ''
        if ($Vendor) { $providerName = $Vendor.ToLowerInvariant() }
        elseif ($Search -and $Search.provider) { $providerName = ([string]$Search.provider).ToLowerInvariant() }
        $names = @('OPENCODE_PS_SEARCH_API_KEY')
        if ($providerName -eq 'brave') { $names += 'BRAVE_API_KEY' }
        elseif ($providerName -eq 'bing') { $names += 'BING_API_KEY' }
        foreach ($name in $names) {
            $envValue = [Environment]::GetEnvironmentVariable($name)
            if ($envValue) { $value = $envValue; break }
        }
    }
    if (-not $value) { return $null }
    $expanded = Expand-OcEnvTemplate -Value $value
    if ([string]::IsNullOrWhiteSpace($expanded)) { return $null }
    return $expanded
}

function Invoke-OcSearchRequest {
    param([string]$Url, $Headers = @{}, [int]$Timeout = 30)

    $result = Invoke-OcHttp -Method 'GET' -Url $Url -Headers $Headers -HeaderTimeout $Timeout
    $response = $result.Response
    try {
        $status = [int]$response.StatusCode
        $text = [string](Read-OcHttpText -Response $response -MaxBytes 4194304 -TimeoutSeconds ([Math]::Max(10, $Timeout))).Text
    }
    finally {
        $response.Dispose()
        if ($result.Request) { $result.Request.Dispose() }
        if ($result.Linked) { $result.Linked.Dispose() }
    }
    if ($status -ge 400) { throw "Search backend returned HTTP $status" }
    return $text
}

function ConvertFrom-OcDuckDuckGoUrl {
    param([string]$Url)

    $candidate = [string]$Url
    if ($candidate.StartsWith('//')) { $candidate = 'https:' + $candidate }
    if ($candidate -match 'uddg=([^&]+)') {
        try { return [System.Uri]::UnescapeDataString($Matches[1]) } catch { return $candidate }
    }
    return $candidate
}

function ConvertFrom-OcDuckDuckGoHtml {
    param([string]$Html, [int]$Count = 8)

    $results = @()
    if ([string]::IsNullOrEmpty($Html)) { return $results }

    # Each result has a result__a link, usually followed by a result__snippet block.
    $matches = [regex]::Matches($Html, '(?is)<a[^>]*class="[^"]*result__a[^"]*"[^>]*href="(?<url>[^"]+)"[^>]*>(?<title>.*?)</a>')
    for ($matchIndex = 0; $matchIndex -lt $matches.Count; $matchIndex++) {
        $match = $matches[$matchIndex]
        if ($results.Count -ge $Count) { break }
        $title = Convert-OcHtmlToText -Html $match.Groups['title'].Value
        $url = ConvertFrom-OcDuckDuckGoUrl -Url $match.Groups['url'].Value
        if (-not $title -or -not $url) { continue }

        $snippet = ''
        $tailStart = $match.Index + $match.Length
        if ($tailStart -lt $Html.Length) {
            $tailEnd = $Html.Length
            if ($matchIndex + 1 -lt $matches.Count) { $tailEnd = $matches[$matchIndex + 1].Index }
            $tail = $Html.Substring($tailStart, [Math]::Max(0, $tailEnd - $tailStart))
            $snippetMatch = [regex]::Match($tail, '(?is)<(?:a|div)[^>]*class="[^"]*result__snippet[^"]*"[^>]*>(?<text>.*?)</(?:a|div)>')
            if ($snippetMatch.Success) {
                $snippet = Convert-OcHtmlToText -Html $snippetMatch.Groups['text'].Value
            }
        }
        $results += @{ title = $title; url = $url; snippet = $snippet }
    }
    return $results
}

function Invoke-OcDuckDuckGoSearch {
    param([string]$Query, [int]$Count)

    $encoded = [System.Uri]::EscapeDataString($Query)
    $headers = @{
        'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36'
        'Accept'     = 'text/html,application/xhtml+xml'
    }
    $html = Invoke-OcSearchRequest -Url "https://html.duckduckgo.com/html/?q=$encoded" -Headers $headers
    return ConvertFrom-OcDuckDuckGoHtml -Html $html -Count $Count
}

function Invoke-OcBraveSearch {
    param([string]$Query, [int]$Count, $Search)

    $key = Get-OcSearchApiKey -Search $Search -Vendor 'brave'
    if (-not $key) { throw 'Brave search needs an API key. Set search.apiKey or BRAVE_API_KEY.' }
    $encoded = [System.Uri]::EscapeDataString($Query)
    $headers = @{ 'Accept' = 'application/json'; 'X-Subscription-Token' = $key }
    $text = Invoke-OcSearchRequest -Url "https://api.search.brave.com/res/v1/web/search?q=$encoded&count=$Count" -Headers $headers
    $json = ConvertFrom-Json -InputObject $text -ErrorAction Stop
    $results = @()
    foreach ($item in @($json.web.results)) {
        if ($null -eq $item) { continue }
        $results += @{ title = [string]$item.title; url = [string]$item.url; snippet = [string]$item.description }
    }
    return $results
}

function Invoke-OcBingSearch {
    param([string]$Query, [int]$Count, $Search)

    $key = Get-OcSearchApiKey -Search $Search -Vendor 'bing'
    if (-not $key) { throw 'Bing search needs an API key. Set search.apiKey or BING_API_KEY.' }
    $encoded = [System.Uri]::EscapeDataString($Query)
    $headers = @{ 'Accept' = 'application/json'; 'Ocp-Apim-Subscription-Key' = $key }
    $text = Invoke-OcSearchRequest -Url "https://api.bing.microsoft.com/v7.0/search?q=$encoded&count=$Count" -Headers $headers
    $json = ConvertFrom-Json -InputObject $text -ErrorAction Stop
    $results = @()
    foreach ($item in @($json.webPages.value)) {
        if ($null -eq $item) { continue }
        $results += @{ title = [string]$item.name; url = [string]$item.url; snippet = [string]$item.snippet }
    }
    return $results
}

function Invoke-OcSearxngSearch {
    param([string]$Query, [int]$Count, $Search)

    $base = $null
    if ($Search) { $base = [string]$Search.baseURL }
    if (-not $base) { throw 'SearxNG needs search.baseURL, for example http://127.0.0.1:8080.' }
    $base = $base.TrimEnd('/')
    $encoded = [System.Uri]::EscapeDataString($Query)
    $headers = @{ 'Accept' = 'application/json' }
    $text = Invoke-OcSearchRequest -Url "$base/search?q=$encoded&format=json" -Headers $headers
    $json = ConvertFrom-Json -InputObject $text -ErrorAction Stop
    $results = @()
    foreach ($item in @($json.results)) {
        if ($null -eq $item) { continue }
        $results += @{ title = [string]$item.title; url = [string]$item.url; snippet = [string]$item.content }
    }
    return $results
}

function Format-OcSearchResults {
    param($Results, [string]$Query, [string]$Backend, [int]$Count = 8)

    $list = @($Results)
    if ($list.Count -eq 0) {
        return "No web results for '$Query' via $Backend. Try another query or backend."
    }

    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add("Web results for '$Query' via $Backend ($($list.Count)):")
    $index = 0
    foreach ($item in $list) {
        $index++
        if ($index -gt $Count) { break }
        [void]$lines.Add('')
        [void]$lines.Add("$index. " + $item.title)
        [void]$lines.Add('   ' + $item.url)
        if ($item.snippet) {
            [void]$lines.Add('   ' + (($item.snippet -replace '\s+', ' ').Trim()))
        }
    }
    return ($lines -join "`n")
}

function Invoke-OcWebSearchTool {
    param($Arguments)

    $query = [string]$Arguments.query
    if ([string]::IsNullOrWhiteSpace($query)) { throw 'query is required' }

    $config = Get-OcConfig
    $search = @{}
    if ($config.search -is [System.Collections.IDictionary]) { $search = $config.search }

    $count = 8
    if ($search.maxResults) { $count = [int]$search.maxResults }
    if ($null -ne $Arguments.count) { $count = [int]$Arguments.count }
    if ($count -le 0) { $count = 8 }
    if ($count -gt 20) { $count = 20 }

    $backend = 'duckduckgo'
    if ($search.provider) { $backend = [string]$search.provider }
    if ($Arguments.backend) { $backend = [string]$Arguments.backend }
    $backend = $backend.ToLowerInvariant()

    switch ($backend) {
        'brave' { $results = @(Invoke-OcBraveSearch -Query $query -Count $count -Search $search) }
        'bing' { $results = @(Invoke-OcBingSearch -Query $query -Count $count -Search $search) }
        'searxng' { $results = @(Invoke-OcSearxngSearch -Query $query -Count $count -Search $search) }
        'duckduckgo' { $results = @(Invoke-OcDuckDuckGoSearch -Query $query -Count $count) }
        default { throw "Unknown search backend '$backend'. Use duckduckgo, brave, bing or searxng." }
    }

    return (Format-OcSearchResults -Results $results -Query $query -Backend $backend -Count $count)
}

function Test-OcPowerShellFile {
    param([string]$Path)

    $extension = [System.IO.Path]::GetExtension($Path)
    return ($extension -in @('.ps1', '.psm1', '.psd1'))
}

function Get-OcPowerShellSyntaxErrors {
    param([string]$Text, [string]$Label = '')

    $messages = @()
    $parseErrors = $null
    try {
        $null = [System.Management.Automation.PSParser]::Tokenize($Text, [ref]$parseErrors)
    }
    catch {
        return @($_.Exception.Message)
    }

    foreach ($parseError in @($parseErrors)) {
        if ($null -eq $parseError) { continue }
        $message = [string]$parseError.Message
        $line = 0
        if ($parseError.Token) { $line = [int]$parseError.Token.StartLine }
        if ($Label) { $messages += ('{0}:{1}: {2}' -f $Label, $line, $message) }
        else { $messages += ('line {0}: {1}' -f $line, $message) }
    }
    return $messages
}

function Get-OcScriptAnalyzerAvailability {
    $existing = Get-Variable -Name 'ScriptAnalyzerAvailability' -Scope Script -ErrorAction SilentlyContinue
    if ($existing) { return [bool]$existing.Value }

    $modules = @(Get-Module -ListAvailable -Name 'PSScriptAnalyzer' -ErrorAction SilentlyContinue)
    $available = $modules.Count -gt 0
    Set-Variable -Name 'ScriptAnalyzerAvailability' -Value $available -Scope Script
    return $available
}

function Invoke-OcScriptAnalyzer {
    param([string]$Path, [string[]]$Severity, [int]$Limit)

    Import-Module PSScriptAnalyzer -ErrorAction Stop
    $targets = @()
    $candidates = 0
    $skipped = 0
    if (Test-Path -LiteralPath $Path -PathType Container) {
        # Analyzer messages can quote the offending source line, so a file whose real
        # target leaves the project (or is sensitive) is not analyzed.
        $projectRoot = Get-OcProjectRoot
        foreach ($file in @(Get-ChildItem -LiteralPath $Path -Recurse -File -Include '*.ps1', '*.psm1' -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -notmatch '\\\.git\\' } |
                Select-Object -First 500)) {
            $candidates++
            if (Test-OcSensitivePath -Path $file.FullName -FollowLinks) { $skipped++; continue }
            if (-not (Test-OcFileWithinRoot -Path $file.FullName -Root $projectRoot)) { $skipped++; continue }
            $targets += $file.FullName
        }
    }
    else {
        $candidates = 1
        if (Test-OcSensitivePath -Path $Path -FollowLinks) {
            throw 'This file is sensitive, so it is not analyzed.'
        }
        if (-not (Test-OcFileWithinRoot -Path $Path -Root (Get-OcProjectRoot))) {
            throw 'This file resolves outside the project, so it is not analyzed.'
        }
        $targets += $Path
    }
    if ($targets.Count -eq 0) {
        return @{ Count = 0; Lines = @(); Analyzed = 0; Skipped = $skipped; Candidates = $candidates }
    }

    $lines = @()
    $count = 0
    foreach ($target in $targets) {
        $findings = @(Invoke-ScriptAnalyzer -Path $target -Severity $Severity -ErrorAction Stop)
        $count += $findings.Count
        foreach ($finding in $findings) {
            if ($lines.Count -ge $Limit) { break }
            $lines += ('{0}:{1}: [{2}] {3} ({4})' -f $finding.ScriptName, $finding.Line, $finding.Severity, $finding.Message, $finding.RuleName)
        }
    }
    return @{
        Count     = $count
        Lines     = $lines
        Analyzed  = $targets.Count
        Skipped   = $skipped
        Candidates = $candidates
    }
}

function Get-OcSyntaxCheckLines {
    param([string]$Target, [int]$Limit)

    $projectRoot = Get-OcProjectRoot
    $files = @()
    if (Test-Path -LiteralPath $Target -PathType Container) {
        $root = $Target
        $files = @(Get-ChildItem -LiteralPath $root -Recurse -File -Include '*.ps1', '*.psm1' -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -notmatch '\\\.git\\' } |
                Select-Object -First 500)
    }
    else {
        $files = @(Get-Item -LiteralPath $Target)
    }

    $lines = @()
    $count = 0
    $skipped = 0
    $candidates = $files.Count
    foreach ($file in $files) {
        $label = Format-OcPath -Path $file.FullName -Root $projectRoot
        # A syntax error message quotes the line it came from, so the same rule as grep
        # applies: sensitive files and files whose real target leaves the project are not
        # read (and are not named in the output).
        if (Test-OcSensitivePath -Path $file.FullName -FollowLinks) { $skipped++; continue }
        if (-not (Test-OcFileWithinRoot -Path $file.FullName -Root $projectRoot)) { $skipped++; continue }
        $read = $null
        try { $read = Read-OcTextFile -Path $file.FullName } catch { $skipped++; continue }
        foreach ($error in @(Get-OcPowerShellSyntaxErrors -Text $read.Text -Label $label)) {
            $count++
            if ($lines.Count -lt $Limit) { $lines += $error }
        }
    }
    return @{
        Count      = $count
        Lines      = $lines
        Skipped    = $skipped
        Analyzed   = $files.Count - $skipped
        Candidates = $candidates
    }
}

function Invoke-OcLintTool {
    param($Arguments)

    $projectRoot = Get-OcProjectRoot
    $target = $projectRoot
    if ($Arguments.path) { $target = Resolve-OcPath -Path ([string]$Arguments.path) -Base $projectRoot }
    Assert-OcExternalPath -Path $target
    if (-not (Test-Path -LiteralPath $target)) { throw "Path not found: $target" }

    $limit = 100
    if ($null -ne $Arguments.limit) { $limit = [int]$Arguments.limit }
    if ($limit -le 0) { $limit = 100 }

    $useAnalyzer = $true
    if ($null -ne $Arguments.analyzer) { $useAnalyzer = ConvertTo-OcBool -Value $Arguments.analyzer -Default $true }
    $severity = @('Error', 'Warning')
    if ($Arguments.severity) {
        $parsed = @(([string]$Arguments.severity) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($parsed.Count -gt 0) { $severity = $parsed }
    }

    $relative = Format-OcPath -Path $target -Root $projectRoot
    $engine = 'syntax'
    $result = $null

    if ($useAnalyzer -and (Get-OcScriptAnalyzerAvailability)) {
        try {
            $result = Invoke-OcScriptAnalyzer -Path $target -Severity $severity -Limit $limit
            $engine = 'PSScriptAnalyzer'
        }
        catch {
            $result = $null
        }
    }
    if ($null -eq $result) {
        $result = Get-OcSyntaxCheckLines -Target $target -Limit $limit
    }

    $skipped = 0
    if ($result.ContainsKey('Skipped')) { $skipped = [int]$result.Skipped }
    $analyzed = 0
    if ($result.ContainsKey('Analyzed')) { $analyzed = [int]$result.Analyzed }
    elseif ($result.Count -gt 0) { $analyzed = 1 }

    $header = 'Lint {0} ({1}): {2} problem(s)' -f $relative, $engine, $result.Count
    if ($result.Count -gt 0) {
        $lines = @($header)
        foreach ($line in $result.Lines) { $lines += ('  ' + $line) }
        if ($result.Count -gt $result.Lines.Count) {
            $lines += ('  ... ' + ($result.Count - $result.Lines.Count) + ' more')
        }
        if ($skipped -gt 0) {
            $lines += ('  ... ' + $skipped + ' file(s) skipped (sensitive, or resolving outside the project)')
        }
        return ($lines -join "`n")
    }

    # Nothing was analyzed: saying "no problems" would claim a check that never ran. This
    # happens for an explicit file that is sensitive or resolves outside the project, and for
    # a directory whose every candidate was skipped.
    if ($analyzed -eq 0) {
        $message = 'Lint {0} ({1}): nothing was analyzed - no file could be checked' -f $relative, $engine
        if ($skipped -gt 0) {
            $message += (' ({0} file(s) skipped: sensitive, or resolving outside the project)' -f $skipped)
        }
        return $message
    }

    $clean = 'Lint {0} ({1}): no problems in {2} file(s)' -f $relative, $engine, $analyzed
    if ($engine -eq 'syntax') { $clean += '. Install PSScriptAnalyzer for rule-based findings.' }
    if ($skipped -gt 0) {
        $clean += "`n" + ('  ... ' + $skipped + ' file(s) skipped (sensitive, or resolving outside the project)')
    }
    return $clean
}

function Get-OcLintHint {
    param([string]$Path)

    $config = Get-OcConfig
    if ($config.options -and $null -ne $config.options.autoLint -and -not (ConvertTo-OcBool -Value $config.options.autoLint -Default $true)) {
        return ''
    }
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    if (-not (Test-OcPowerShellFile -Path $Path)) { return '' }

    $info = Read-OcTextFile -Path $Path
    $relative = Format-OcPath -Path $Path -Root (Get-OcProjectRoot)
    $errors = @(Get-OcPowerShellSyntaxErrors -Text $info.Text -Label $relative)
    if ($errors.Count -eq 0) { return '' }

    $lines = @("Syntax check found $($errors.Count) problem(s) in ${relative}:")
    $shown = 0
    foreach ($error in $errors) {
        if ($shown -ge 5) { $lines += '  ...'; break }
        $lines += ('  ' + $error)
        $shown++
    }
    return ($lines -join "`n")
}

function Invoke-OcTodoWriteTool {
    param($Arguments)

    $session = Get-OcSession
    $items = @()
    foreach ($todo in @($Arguments.todos)) {
        if ($null -eq $todo) { continue }
        $status = 'pending'
        if ($todo.status) { $status = [string]$todo.status }
        if ($status -notin @('pending', 'in_progress', 'completed', 'cancelled')) {
            $status = 'pending'
        }
        $items += @{
            content = [string]$todo.content
            status  = $status
        }
    }

    $session.todos = $items
    Save-OcSession
    $text = Format-OcTodoList -Todos $items
    if ($script:UiTodoRenderer) { & $script:UiTodoRenderer $items }
    return $text
}

function Invoke-OcTodoReadTool {
    param($Arguments)
    $session = Get-OcSession
    return Format-OcTodoList -Todos $session.todos
}

function Get-OcQuestionField {
    param($Object, [string[]]$Names, $Default = $null)

    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($name in $Names) {
            if ($Object.Contains($name) -and $null -ne $Object[$name]) { return $Object[$name] }
        }
        return $Default
    }
    foreach ($name in $Names) {
        $property = $Object.PSObject.Properties[$name]
        if ($property -and $null -ne $property.Value) { return $property.Value }
    }
    return $Default
}

function ConvertTo-OcQuestionOption {
    param($Option)

    if ($null -eq $Option) { return $null }
    if ($Option -is [string]) {
        $text = $Option.Trim()
        if (-not $text) { return $null }
        return @{ label = $text; description = '' }
    }

    $label = [string](Get-OcQuestionField -Object $Option -Names @('label', 'title', 'text', 'value', 'name') -Default '')
    if (-not $label) { return $null }
    $description = [string](Get-OcQuestionField -Object $Option -Names @('description', 'detail', 'hint') -Default '')
    return @{ label = $label; description = $description }
}

function ConvertTo-OcQuestionList {
    param($Questions)

    $list = @()
    foreach ($raw in @($Questions)) {
        if ($null -eq $raw) { continue }

        if ($raw -is [string]) {
            $text = $raw.Trim()
            if (-not $text) { continue }
            $list += @{
                header      = ''
                question    = $text
                options     = @()
                multiple    = $false
                allowCustom = $true
            }
            continue
        }

        $text = [string](Get-OcQuestionField -Object $raw -Names @('question', 'prompt', 'text') -Default '')
        $text = $text.Trim()
        if (-not $text) { continue }

        $options = @()
        foreach ($option in @(Get-OcQuestionField -Object $raw -Names @('options', 'choices') -Default @())) {
            $converted = ConvertTo-OcQuestionOption -Option $option
            if ($converted) { $options += $converted }
        }

        $allowCustom = $true
        $customField = Get-OcQuestionField -Object $raw -Names @('allowCustom', 'freeform') -Default $null
        if ($null -ne $customField) { $allowCustom = [bool]$customField }

        $list += @{
            header      = [string](Get-OcQuestionField -Object $raw -Names @('header', 'label') -Default '')
            question    = $text
            options     = $options
            multiple    = [bool](Get-OcQuestionField -Object $raw -Names @('multiple', 'multi') -Default $false)
            allowCustom = $allowCustom
        }
    }
    return $list
}

function Format-OcQuestionAnswers {
    param($Questions, $Answers)

    $list = @($Questions)
    $answerList = @($Answers)
    $lines = @()

    for ($index = 0; $index -lt $list.Count; $index++) {
        $question = $list[$index]
        $answer = $null
        if ($index -lt $answerList.Count) { $answer = $answerList[$index] }

        $label = 'Question'
        if ($question.header) { $label = 'Question [' + [string]$question.header + ']' }
        $lines += ($label + ': ' + [string]$question.question)

        $chosen = @()
        $custom = ''
        if ($null -ne $answer) {
            foreach ($entry in @(Get-OcQuestionField -Object $answer -Names @('selected', 'choices', 'values') -Default @())) {
                if ($null -eq $entry) { continue }
                $position = 0
                if ($entry -is [string] -and [int]::TryParse($entry, [ref]$position)) {
                    if ($position -ge 0 -and $position -lt $question.options.Count) { $chosen += [string]$question.options[$position].label }
                }
                elseif ($entry -is [int] -or $entry -is [long]) {
                    $position = [int]$entry
                    if ($position -ge 0 -and $position -lt $question.options.Count) { $chosen += [string]$question.options[$position].label }
                }
                elseif ([string]$entry) { $chosen += [string]$entry }
            }
            $custom = [string](Get-OcQuestionField -Object $answer -Names @('text', 'answer') -Default '')
            $custom = $custom.Trim()
        }

        if (-not $question.multiple -and $chosen.Count -gt 1) { $chosen = @($chosen[0]) }

        $value = ''
        if ($chosen.Count -gt 0) { $value = ($chosen -join ', ') }
        if ($custom) {
            if ($value) { $value = $value + ' - ' + $custom }
            else { $value = $custom }
        }
        if (-not $value) { $value = '(skipped)' }
        $lines += ('Answer: ' + $value)
    }

    return ($lines -join "`n")
}

function Read-OcConsoleQuestion {
    param($Request)

    $answers = @()
    foreach ($question in @($Request.questions)) {
        if ($question.header) {
            Write-OcColorLine -Text ('  ' + [string]$question.header) -Color 'accent' -Bold
        }
        Write-OcColorLine -Text ('  ' + [string]$question.question) -Color 'assistant'

        $options = @($question.options)
        for ($index = 0; $index -lt $options.Count; $index++) {
            $line = '    [' + ($index + 1) + '] ' + [string]$options[$index].label
            if ($options[$index].description) { $line = $line + ' - ' + [string]$options[$index].description }
            Write-OcColorLine -Text $line -Color 'muted'
        }

        $hint = '  Answer'
        if ($options.Count -gt 0) {
            if ($question.multiple) { $hint = '  Answer (numbers separated by commas, or your own text)' }
            else { $hint = '  Answer (a number, or your own text)' }
        }

        $raw = [string](Read-Host $hint)
        $raw = $raw.Trim()

        $selected = @()
        $custom = ''
        if ($raw) {
            if ($options.Count -gt 0 -and $raw -match '^[\d,\s]+$') {
                foreach ($part in ($raw -split ',')) {
                    $part = $part.Trim()
                    if (-not $part) { continue }
                    $position = 0
                    if ([int]::TryParse($part, [ref]$position)) {
                        $position = $position - 1
                        if ($position -ge 0 -and $position -lt $options.Count) { $selected += $position }
                    }
                }
                if ($selected.Count -eq 0) { $custom = $raw }
            }
            else { $custom = $raw }
        }
        if (-not $question.multiple -and $selected.Count -gt 1) { $selected = @($selected[0]) }

        $answers += @{ selected = @($selected); text = $custom }
    }
    return $answers
}

function Invoke-OcQuestionTool {
    param($Arguments)

    $questions = @(ConvertTo-OcQuestionList -Questions (Get-OcQuestionField -Object $Arguments -Names @('questions') -Default @()))
    if ($questions.Count -eq 0) { return 'No questions provided.' }

    $request = @{
        id        = ('q-' + [guid]::NewGuid().ToString('N').Substring(0, 10))
        questions = $questions
    }

    if ($script:QuestionHandler) {
        $answers = $null
        try { $answers = & $script:QuestionHandler $request }
        catch { return ('The question could not be delivered to the user: ' + $_.Exception.Message) }
        if ($null -eq $answers) {
            return 'The user did not answer (the question was dismissed or timed out). Continue with the safest reasonable choice and state the assumption you made.'
        }
        return (Format-OcQuestionAnswers -Questions $questions -Answers @($answers))
    }

    if ($script:PermissionOptions.NonInteractive -or [Console]::IsInputRedirected) {
        return 'Question unavailable: this session cannot reach the user interactively. Do not retry the question tool; pick the most reasonable option yourself, continue the task, and state which assumption you made.'
    }

    return (Format-OcQuestionAnswers -Questions $questions -Answers @(Read-OcConsoleQuestion -Request $request))
}

function Invoke-OcSkillTool {
    param($Arguments)
    $name = [string]$Arguments.name
    if (-not $name) { throw 'name is required' }
    return Get-OcSkillContent -Name $name
}

function Invoke-OcMemoryTool {
    param($Arguments)
    return Invoke-OcMemoryAction -Arguments $Arguments
}

function Invoke-OcTaskTool {
    param($Arguments)
    $description = [string]$Arguments.description
    $promptText = [string]$Arguments.prompt
    if (-not $promptText) { throw 'prompt is required' }
    $agentName = 'explore'
    if ($Arguments.agent) { $agentName = [string]$Arguments.agent }
    return Invoke-OcSubagent -Description $description -Prompt $promptText -AgentName $agentName
}

function Invoke-OcGitTool {
    param($Arguments)

    if (-not (Test-OcCommand -Name 'git')) { throw 'git is not installed or not on PATH.' }
    $root = Get-OcProjectRoot
    $action = [string]$Arguments.action
    if (-not $action) { $action = 'status' }
    $action = $action.ToLowerInvariant()

    $gitArguments = @()
    switch ($action) {
        'status' {
            $gitArguments = @('status', '--short', '--branch')
            if ($Arguments.path) { $gitArguments += @('--', [string]$Arguments.path) }
        }
        'diff' {
            $gitArguments = @('diff')
            if (ConvertTo-OcBool -Value $Arguments.staged -Default $false) { $gitArguments += '--cached' }
            if ($Arguments.path) { $gitArguments += @('--', [string]$Arguments.path) }
        }
        'log' {
            $count = 10
            if ($Arguments.count) { $count = [int]$Arguments.count }
            if ($count -lt 1) { $count = 1 }
            if ($count -gt 100) { $count = 100 }
            $gitArguments = @('log', '--oneline', '--decorate', '-n', [string]$count)
            if ($Arguments.path) { $gitArguments += @('--', [string]$Arguments.path) }
        }
        'show' {
            $gitArguments = @('show', '--stat', '--oneline')
        }
        'branch' {
            $gitArguments = @('rev-parse', '--abbrev-ref', 'HEAD')
        }
        'commit' {
            $message = [string]$Arguments.message
            if ([string]::IsNullOrWhiteSpace($message)) { throw 'message is required for git commit.' }
            $gitArguments = @('commit', '-m', $message)
        }
        default {
            throw "Unknown git action: $action"
        }
    }

    $output = Invoke-OcNativeCapture -FilePath 'git' -Arguments (@('-C', $root) + @($gitArguments))
    $exitCode = $LASTEXITCODE
    $text = ($output -join "`n").Trim()
    if (-not $text) { $text = '(no output)' }
    if ($exitCode -ne 0) {
        # A non-zero git exit is a failed action (nothing to commit, a broken repository, a
        # conflict): report it structurally so the outer layer does not mark it ok.
        [void](Set-OcLastToolStatus -Ok $false -ErrorCode 'TOOL_ERROR')
        $text += "`n[git exit code: $exitCode]"
    }
    else {
        [void](Set-OcLastToolStatus -Ok $true)
    }
    return $text
}

function Invoke-OcPatchTool {
    param($Arguments)

    $edits = @($Arguments.edits)
    if ($edits.Count -eq 0) { throw 'edits must contain at least one edit.' }

    $states = @{}
    $order = New-Object System.Collections.Generic.List[string]

    foreach ($edit in $edits) {
        if ($null -eq $edit -or -not $edit.path) { throw 'Each edit requires a path.' }
        $path = Resolve-OcPath -Path ([string]$edit.path) -Base (Get-OcProjectRoot)
        Assert-OcExternalPath -Path $path
        if (-not (Test-Path -LiteralPath $path)) { throw "File not found: $path" }
        $item = Get-Item -LiteralPath $path
        if ($item.PSIsContainer) { throw "Path is a directory: $path" }

        if (-not $states.ContainsKey($path)) {
            $info = Read-OcTextFile -Path $path
            $states[$path] = @{
                Path     = $path
                Info     = $info
                Original = $info.Text
                Current  = $info.Text.Replace("`r`n", "`n")
            }
            [void]$order.Add($path)
        }

        $state = $states[$path]
        $oldString = [string]$edit.oldString
        $newString = [string]$edit.newString
        if ([string]::IsNullOrEmpty($oldString)) { throw 'oldString must not be empty.' }
        $replaceAll = ConvertTo-OcBool -Value $edit.replaceAll -Default $false
        $oldNormalized = $oldString.Replace("`r`n", "`n")
        $newNormalized = $newString.Replace("`r`n", "`n")

        $occurrences = Get-OcStringOccurrences -Text $state.Current -Needle $oldNormalized
        if ($occurrences.Count -eq 0) {
            throw "oldString was not found in $path"
        }
        if ($occurrences.Count -gt 1 -and -not $replaceAll) {
            $locations = ($occurrences.Lines -join ', ')
            throw "oldString matches $($occurrences.Count) locations in $path (lines $locations)."
        }
        $state.Current = $state.Current.Replace($oldNormalized, $newNormalized)
    }

    $written = @()
    try {
        foreach ($path in $order) {
            $state = $states[$path]
            if ($state.Info.NewLine -eq "`r`n") {
                $updated = $state.Current.Replace("`n", "`r`n")
            }
            else {
                $updated = $state.Current
            }
            # Registered before the write: if the write itself fails halfway through
            # (a truncated file), the rollback has to restore this file too. Leaving it
            # out restored the earlier files and left the current one damaged.
            $written += $state
            $productSnapshot = Add-OcSnapshot -Path $path -Tool 'patch'
            Write-OcTextFileAtomic -Path $path -Text $updated -Encoding $state.Info.Encoding -HasBom $state.Info.HasBom
            Complete-OcProductSnapshot -Path $path -Snapshot $productSnapshot
        }
    }
    catch {
        $writeError = $_
        $failed = New-Object System.Collections.Generic.List[string]
        foreach ($state in $written) {
            try {
                Write-OcTextFileAtomic -Path $state.Path -Text $state.Original -Encoding $state.Info.Encoding -HasBom $state.Info.HasBom
            }
            catch {
                # A silent rollback failure is worse than the original error: the caller
                # has to know which file is still in the edited state.
                [void]$failed.Add($state.Path)
                Write-OcLog -Level 'ERROR' -Message ("patch rollback failed for " + $state.Path + ": " + $_.Exception.Message)
            }
        }
        if ($failed.Count -gt 0) {
            throw ("$($writeError.Exception.Message) (rollback also failed for: " + ($failed -join ', ') + ")")
        }
        throw $writeError
    }

    $lines = @("Patched $($order.Count) file(s).")
    foreach ($path in $order) {
        $state = $states[$path]
        $relative = Format-OcPath -Path $path -Root (Get-OcProjectRoot)
        $lines += "--- $relative"
        if ($state.Info.NewLine -eq "`r`n") {
            $updatedText = $state.Current.Replace("`n", "`r`n")
        }
        else {
            $updatedText = $state.Current
        }
        $diff = @(Get-OcLineDiff -OldText $state.Original -NewText $updatedText -MaxLines 60)
        foreach ($line in $diff) {
            $prefix = '  '
            if ($line.Type -eq '+') { $prefix = '+ ' }
            elseif ($line.Type -eq '-') { $prefix = '- ' }
            $lines += ($prefix + $line.Text)
        }
    }

    $hints = @()
    foreach ($path in $order) {
        $hint = Get-OcLintHint -Path $path
        if ($hint) { $hints += $hint }
    }
    if ($hints.Count -gt 0) {
        $lines += ''
        $lines += $hints
    }
    return ($lines -join "`n")
}

function Invoke-OcParallelTasks {
    param($Arguments)

    $tasks = @($Arguments.tasks)
    if ($tasks.Count -eq 0) { throw 'tasks must contain at least one task.' }
    if ($tasks.Count -gt 4) { throw 'At most 4 parallel tasks are supported.' }

    # Every task is validated before any worker is started: validating inside the start
    # loop used to throw on a later task after the earlier workers were already running,
    # and those runspaces were then leaked (no EndInvoke, no Dispose).
    $planned = @()
    foreach ($task in $tasks) {
        if ($null -eq $task -or -not $task.prompt) { throw 'Each task requires a prompt.' }
        $agentName = 'explore'
        if ($task.agent) { $agentName = [string]$task.agent }
        $description = [string]$task.description
        if (-not $description) { $description = $agentName }
        $planned += @{ description = $description; agent = $agentName; prompt = [string]$task.prompt }
    }

    $moduleRoot = $script:ModuleRoot
    if (-not $moduleRoot) { $moduleRoot = Split-Path -Parent $PSScriptRoot }
    $projectRoot = Get-OcProjectRoot

    # Each task runs in its own runspace: hand it the parent's real permission state,
    # otherwise Yes/ReadOnly=$false turns an unattended batch into an unfiltered one.
    $parentOptions = $script:PermissionOptions
    $readOnly = $false
    $autoYes = $false
    $nonInteractive = $true
    if ($parentOptions) {
        $readOnly = [bool]$parentOptions.ReadOnly
        $autoYes = [bool]$parentOptions.Yes
        $nonInteractive = [bool]$parentOptions.NonInteractive
    }

    $configPath = Get-OcConfigSourcePath

    $jobs = @()
    $entries = @()
    try {
        foreach ($item in $planned) {
            $powerShell = [powershell]::Create()
            $job = @{ Description = $item.description; PowerShell = $powerShell; Handle = $null }
            $jobs += $job
            [void]$powerShell.AddScript({
                    param($ModuleRoot, $ProjectRoot, $Description, $PromptText, $AgentName, $ReadOnly, $Yes, $NonInteractive, $ConfigPath, $ProductBudget)
                    # A worker returns a *structured* result. Returning only text lost the
                    # outcome: a subagent that failed inside the worker runspace was
                    # reported as a successful batch by the parent.
                    $outcome = @{ text = ''; ok = $false; errorCode = 'TOOL_ERROR' }
                    try {
                        Import-Module (Join-Path $ModuleRoot 'OpenCodePS.psm1') -Force -WarningAction SilentlyContinue
                        # The parent's -Config file travels with the worker (see the source in the
                        # parent runspace); otherwise the worker silently uses the discovered files.
                        [void](Initialize-OcConfig -Options @{ Project = $ProjectRoot; Config = $ConfigPath; Model = $null; Agent = $null })
                        [void](Set-OcConfigSource -Path $ConfigPath)
                        Set-OcPermissionOptions -Options @{ Yes = $Yes; ReadOnly = $ReadOnly; NonInteractive = $NonInteractive }
                        # Builtin tools *and* plugins: a worker that only registers the builtin
                        # ones silently loses the plugin gate (a plugin that blocks read was
                        # bypassed by parallel tasks).
                        Initialize-OcHostTools
                        Set-OcProductBudgetLedger -Ledger $ProductBudget
                        $answer = [string](Invoke-OcSubagent -Description $Description -Prompt $PromptText -AgentName $AgentName)
                        $status = Get-OcLastToolStatus
                        $outcome.text = $answer
                        $outcome.ok = [bool]$status.ok
                        $outcome.errorCode = [string]$status.errorCode
                    }
                    catch {
                        # The worker itself failed (module import, config, the subagent throw).
                        $outcome.text = ('Task failed: ' + $_.Exception.Message)
                        $outcome.ok = $false
                        $outcome.errorCode = 'TOOL_ERROR'
                    }
                    return $outcome
                })
            [void]$powerShell.AddArgument($moduleRoot)
            [void]$powerShell.AddArgument($projectRoot)
            [void]$powerShell.AddArgument($item.description)
            [void]$powerShell.AddArgument($item.prompt)
            [void]$powerShell.AddArgument($item.agent)
            [void]$powerShell.AddArgument($readOnly)
            [void]$powerShell.AddArgument($autoYes)
            [void]$powerShell.AddArgument($nonInteractive)
            [void]$powerShell.AddArgument($configPath)
            [void]$powerShell.AddArgument((Get-OcProductBudgetLedger))

            $handle = $powerShell.BeginInvoke()
            $job.Handle = $handle
        }

        foreach ($job in $jobs) {
            $entry = @{ description = $job.Description; text = ''; ok = $false; errorCode = 'TOOL_ERROR' }
            try {
                $output = @($job.PowerShell.EndInvoke($job.Handle))
                $structured = $null
                $lines = New-Object System.Collections.Generic.List[string]
                foreach ($part in $output) {
                    if ($part -is [System.Collections.IDictionary] -and $part.Contains('text') -and $part.Contains('ok')) {
                        $structured = $part
                        continue
                    }
                    if ($null -ne $part) { [void]$lines.Add([string]$part) }
                }
                if ($structured) {
                    $entry.text = [string]$structured['text']
                    $entry.ok = [bool]$structured['ok']
                    $entry.errorCode = [string]$structured['errorCode']
                }
                else {
                    # The worker never got far enough to report an outcome.
                    $entry.text = ($lines -join "`n")
                }
                $errors = @($job.PowerShell.Streams.Error | ForEach-Object { $_.ToString() })
                if ($errors.Count -gt 0) {
                    $entry.text += "`n[errors]`n" + ($errors -join "`n")
                }
            }
            catch {
                $entry.text = "Task failed: $($_.Exception.Message)"
                $entry.ok = $false
                $entry.errorCode = 'TOOL_ERROR'
            }
            if ([string]::IsNullOrWhiteSpace([string]$entry.text)) { $entry.text = '(no output)' }
            $entries += $entry
        }
    }
    finally {
        foreach ($job in $jobs) {
            try { $job.PowerShell.Dispose() } catch { }
        }
    }

    # Aggregation: every task failed is a failed call; a partial result keeps the per task
    # outcome in the text and is not turned into a failure (the model can see which one
    # failed and decide). This is documented in the README.
    $failedCount = @($entries | Where-Object { -not $_.ok }).Count
    $parts = @()
    if ($failedCount -ge $entries.Count -and $entries.Count -gt 0) {
        [void](Set-OcLastToolStatus -ErrorCode 'TOOL_ERROR' -Ok $false)
        $parts += ('[all ' + $entries.Count + ' task(s) failed]')
    }
    elseif ($failedCount -gt 0) {
        $parts += ('[' + $failedCount + ' of ' + $entries.Count + ' task(s) failed]')
    }

    foreach ($entry in $entries) {
        $heading = '### ' + $entry.description
        if (-not $entry.ok) {
            $heading += ' [failed'
            if ($entry.errorCode) { $heading += ': ' + $entry.errorCode }
            $heading += ']'
        }
        $parts += ($heading + "`n" + [string]$entry.text)
    }

    return ($parts -join "`n`n")
}
