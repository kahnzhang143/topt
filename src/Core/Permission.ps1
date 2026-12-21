# Permission rules, interactive approval and external path checks.

$script:PermissionAlways = @{}
$script:PermissionOptions = @{
    Yes            = $false
    ReadOnly       = $false
    NonInteractive = $false
}
$script:CurrentAgent = 'build'
$script:PermissionHandler = $null

function Set-OcPermissionHandler {
    <#
        A host without a console (the web UI) installs a handler that asks the client
        instead of the keyboard. It receives a request hashtable and returns
        @{ allowed = $true/$false; always = $true/$false; editedCommand = $null/'...' }.
    #>
    param($Handler)
    $script:PermissionHandler = $Handler
}

function Set-OcPermissionOptions {
    param($Options)
    if ($null -eq $Options) { return }
    $script:PermissionOptions.Yes = [bool]$Options.Yes
    $script:PermissionOptions.ReadOnly = [bool]$Options.ReadOnly
    $script:PermissionOptions.NonInteractive = [bool]$Options.NonInteractive
}

function Set-OcPermissionAlways {
    # The session's "always" grants live in this module's script scope, which is what
    # Get-OcPermissionDecision reads. A parallel worker starts from the parent's snapshot so an
    # already approved read is not re-asked (or refused) inside the worker, and the assignment has
    # to go through a module function: the same statement written in a worker's own scope leaves
    # the module's copy empty, which is why the worker's plan still answered 'ask'.
    param($Always = $null)
    if ($Always -is [System.Collections.IDictionary]) {
        $script:PermissionAlways = ConvertTo-OcHashtable -InputObject $Always
    }
    else {
        $script:PermissionAlways = @{}
    }
    return $script:PermissionAlways
}

function ConvertTo-OcPermissionDecision {
    # The single normalizer. Every decision that leaves the permission layer is one of deny, ask or
    # allow, so an unrecognised configured value cannot travel on as itself and be interpreted as a
    # grant somewhere downstream. It normalizes to ask - a typo results in a confirmation prompt rather
    # than silently allowing the action (T14).
    param([string]$Decision, [string]$Default = 'ask')

    switch (([string]$Decision).Trim().ToLowerInvariant()) {
        'deny' { return 'deny' }
        'ask' { return 'ask' }
        'allow' { return 'allow' }
        default { return $Default }
    }
}

function Get-OcDecisionRank {
    # deny > ask > allow, over the normalized decision, so the rank and the returned value cannot
    # disagree the way two separate tables did (T14).
    param([string]$Decision)

    switch (ConvertTo-OcPermissionDecision -Decision $Decision) {
        'deny' { return 2 }
        'ask' { return 1 }
        default { return 0 }
    }
}

function Select-OcMoreRestrictive {
    # Between two rules that match equally specifically, the more restrictive normalized decision
    # decides: deny beats ask beats allow. Which of two equal-length patterns a hashtable yields first is
    # an implementation detail, so without this the outcome of an overlapping pair depended on iteration
    # order. The first fix only handled deny, which still left an equal-length ask/allow overlap to
    # iteration order (C01/R10).
    param([string]$Current, [string]$Candidate)

    if ([string]::IsNullOrEmpty($Candidate)) { return $Current }
    if ([string]::IsNullOrEmpty($Current)) { return $Candidate }
    $currentDecision = ConvertTo-OcPermissionDecision -Decision $Current
    $candidateDecision = ConvertTo-OcPermissionDecision -Decision $Candidate
    if ((Get-OcDecisionRank -Decision $candidateDecision) -gt (Get-OcDecisionRank -Decision $currentDecision)) { return $candidateDecision }
    return $currentDecision
}

function Resolve-OcRuleDecision {
    param($Rules, [string]$Resource)

    if ($null -eq $Rules) { return $null }
    if ($Rules -is [string]) {
        if ($Rules) { return (ConvertTo-OcPermissionDecision -Decision $Rules) }
        return $null
    }

    if ($Rules -is [System.Collections.IDictionary]) {
        $bestValue = $null
        $bestLength = -1
        foreach ($pattern in (Get-OcDictionaryKeys -Dictionary $Rules)) {
            if ([string]::IsNullOrEmpty([string]$pattern)) { continue }
            if (Test-OcWildcard -Text $Resource -Pattern ([string]$pattern)) {
                $value = $Rules[$pattern]
                if ($value -is [System.Collections.IDictionary]) { continue }
                # Longest pattern wins, so the most specific rule decides. Compare
                # numbers: a string comparison makes "5" beat "10" and lets a broad
                # rule override a narrower one.
                if ([int]$pattern.Length -gt $bestLength) {
                    $bestLength = [int]$pattern.Length
                    $bestValue = ConvertTo-OcPermissionDecision -Decision ([string]$value)
                }
                elseif ([int]$pattern.Length -eq $bestLength) {
                    $bestValue = Select-OcMoreRestrictive -Current $bestValue -Candidate ([string]$value)
                }
            }
        }
        return $bestValue
    }

    if ($Rules -is [System.Collections.IEnumerable] -and -not ($Rules -is [string])) {
        $bestValue = $null
        $bestLength = -1
        foreach ($rule in $Rules) {
            if ($null -eq $rule) { continue }
            if ($rule -is [string]) {
                return (ConvertTo-OcPermissionDecision -Decision $rule)
            }
            if ($rule.pattern -and $rule.action) {
                if (Test-OcWildcard -Text $Resource -Pattern ([string]$rule.pattern)) {
                    if ([int]$rule.pattern.Length -gt $bestLength) {
                        $bestLength = [int]$rule.pattern.Length
                        $bestValue = ConvertTo-OcPermissionDecision -Decision ([string]$rule.action)
                    }
                    elseif ([int]$rule.pattern.Length -eq $bestLength) {
                        $bestValue = Select-OcMoreRestrictive -Current $bestValue -Candidate ([string]$rule.action)
                    }
                }
            }
        }
        return $bestValue
    }

    return $null
}

function Get-OcPermissionDecision {
    param(
        [string]$Action,
        [string]$Resource = '*'
    )
    $actionKey = $Action.ToLowerInvariant()
    if (-not $Resource) { $Resource = '*' }

    if ($script:PermissionOptions.ReadOnly) {
        if ($actionKey -in @('edit', 'write', 'bash')) { return 'deny' }
        if ($actionKey -eq 'git' -and $Resource -eq 'commit') { return 'deny' }
    }

    $config = Get-OcConfig
    $agent = Get-OcAgentConfig -Name $script:CurrentAgent

    $decision = $null
    if ($agent -and $agent.permission) {
        $decision = Resolve-OcRuleDecision -Rules $agent.permission[$actionKey] -Resource $Resource
    }
    if (-not $decision -and $config.permissions.ContainsKey($actionKey)) {
        $decision = Resolve-OcRuleDecision -Rules $config.permissions[$actionKey] -Resource $Resource
    }
    if (-not $decision) {
        if ($actionKey -in @('read', 'grep', 'glob', 'list', 'task', 'skill', 'memory', 'todowrite', 'todoread', 'question', 'lint')) {
            $decision = 'allow'
        }
        else {
            $decision = 'ask'
        }
    }

    # An explicit deny always wins. A session "always allow" used to be answered before
    # the rules were evaluated, so a grant given as build survived switching to plan /
    # review (or a later tightened global rule) and the read-only guard is the only
    # limit that held.
    if ($decision -eq 'deny') { return 'deny' }

    if ($script:PermissionAlways.ContainsKey("$actionKey|$Resource")) {
        return 'allow'
    }

    if ($decision -eq 'ask' -and $script:PermissionOptions.Yes) {
        return 'allow'
    }
    return $decision
}

function Get-OcPermissionPreview {
    param(
        [string]$ToolName,
        $Arguments
    )

    $lines = @()
    $projectRoot = Get-OcProjectRoot

    switch ($ToolName) {
        'edit' {
            $path = Resolve-OcPath -Path ([string]$Arguments.path) -Base $projectRoot
            $oldString = [string]$Arguments.oldString
            $newString = [string]$Arguments.newString
            if (Test-Path -LiteralPath $path) {
                $current = (Read-OcTextFile -Path $path).Text
                $next = $current.Replace($oldString, $newString)
                $diff = @(Get-OcLineDiff -OldText $current -NewText $next -MaxLines 80)
                foreach ($line in $diff) {
                    $prefix = ' '
                    $color = 'muted'
                    if ($line.Type -eq '+') { $prefix = '+'; $color = 'diffAdd' }
                    elseif ($line.Type -eq '-') { $prefix = '-'; $color = 'diffDel' }
                    elseif ($line.Type -eq '...') { $prefix = '...'; $color = 'warning' }
                    $lines += @{ Text = ($prefix + ' ' + $line.Text); Color = $color }
                }
            }
            else {
                $lines += @{ Text = "(new file) $path"; Color = 'muted' }
            }
        }
        'write' {
            $path = Resolve-OcPath -Path ([string]$Arguments.path) -Base $projectRoot
            $exists = Test-Path -LiteralPath $path
            $content = [string]$Arguments.content
            if ($exists) {
                $current = (Read-OcTextFile -Path $path).Text
                $diff = @(Get-OcLineDiff -OldText $current -NewText $content -MaxLines 80)
                foreach ($line in $diff) {
                    $prefix = ' '
                    $color = 'muted'
                    if ($line.Type -eq '+') { $prefix = '+'; $color = 'diffAdd' }
                    elseif ($line.Type -eq '-') { $prefix = '-'; $color = 'diffDel' }
                    elseif ($line.Type -eq '...') { $prefix = '...'; $color = 'warning' }
                    $lines += @{ Text = ($prefix + ' ' + $line.Text); Color = $color }
                }
            }
            else {
                $lines += @{ Text = "(new file) $path"; Color = 'muted' }
                foreach ($line in @($content -split "`r?`n" | Select-Object -First 30)) {
                    $lines += @{ Text = ('+ ' + $line); Color = 'diffAdd' }
                }
            }
        }
        'bash' {
            $lines += @{ Text = ('$ ' + [string]$Arguments.command); Color = 'warning' }
            if ($Arguments.workdir) {
                $lines += @{ Text = ('  workdir: ' + [string]$Arguments.workdir); Color = 'muted' }
            }
        }
        'webfetch' {
            $lines += @{ Text = [string]$Arguments.url; Color = 'muted' }
        }
        'git' {
            $action = [string]$Arguments.action
            if (-not $action) { $action = 'status' }
            $lines += @{ Text = ('git ' + $action); Color = 'muted' }
            if ($action -eq 'commit' -and $Arguments.message) {
                $lines += @{ Text = ('message: ' + [string]$Arguments.message); Color = 'warning' }
            }
        }
        'patch' {
            foreach ($edit in @($Arguments.edits)) {
                if ($edit -and $edit.path) {
                    $lines += @{ Text = ('edit ' + [string]$edit.path); Color = 'muted' }
                    $oldFirst = ([string]$edit.oldString -split "`r?`n") | Select-Object -First 1
                    $newFirst = ([string]$edit.newString -split "`r?`n") | Select-Object -First 1
                    if ($oldFirst) { $lines += @{ Text = ('  - ' + $oldFirst); Color = 'diffDel' } }
                    if ($newFirst) { $lines += @{ Text = ('  + ' + $newFirst); Color = 'diffAdd' } }
                }
            }
        }
        default {
            $summary = Format-OcToolArgs -Name $ToolName -Arguments $Arguments
            if ($summary) { $lines += @{ Text = $summary; Color = 'muted' } }
        }
    }

    return $lines
}

function Get-OcToolPermissionPlan {
    # One authorization plan for a tool call: the action, the resource to show, every
    # sensitive resource it touches and the strictest decision over all of them.
    #
    # The sequential executor and the parallel pre-check both use this, because the two
    # paths must not drift apart: the batch pre-check used to look at
    # Get-OcToolPermissionResource and only the *first* sensitive resource, so a call whose
    # resource is decided by the tool itself (glob/grep match on the pattern) or whose
    # resolved link target is denied could run unattended with -SkipPermission while the
    # same call in sequence was refused.
    param([string]$ToolName, $Arguments, [string]$Action = '')

    $tool = Get-OcTool -Name $ToolName
    $actionKey = $Action
    if (-not $actionKey -and $tool -and $tool.permission) { $actionKey = [string]$tool.permission }
    if (-not $actionKey) { $actionKey = Get-OcToolPermissionAction -ToolName $ToolName -Arguments $Arguments }

    $resource = '*'
    if ($tool -and $tool.resource) {
        try { $resource = [string](& $tool.resource $Arguments) } catch { $resource = '*' }
    }
    else {
        $resource = Get-OcToolPermissionResource -ToolName $ToolName -Arguments $Arguments
    }
    if (-not $resource) { $resource = '*' }

    $sensitiveResources = @(Get-OcToolSensitiveResources -ToolName $ToolName -Arguments $Arguments)

    # A *file* argument has more than one name (see Get-OcPathResourceAliases): the raw
    # spelling, the canonical project relative path and the resolved target of a link. The
    # tool's own rules are applied to all of them, so a targeted deny cannot be bypassed by
    # writing the path differently.
    #
    # Only a tool whose resource *is* a file path gets this treatment. grep/glob authorize a
    # pattern and git an action; they happen to take a `path` argument as well, and turning
    # that into a resource of the tool's action changed decisions that have nothing to do
    # with a file rule (a deny on the directory "src" used to deny the pattern "src" of a
    # search, and every "git diff -- path" turned an allow into an ask).
    $aliasResources = @()
    $usesPathResource = ($tool -and $tool.ContainsKey('pathResource') -and [bool]$tool.pathResource)
    if ($usesPathResource -and $Arguments -is [System.Collections.IDictionary] -and $Arguments.Contains('path') -and $Arguments['path']) {
        $allAliases = @(Get-OcPathResourceAliases -Path ([string]$Arguments['path']))
        # The display resource is already checked below, so it is not repeated here.
        $aliasResources = @($allAliases | Where-Object { $_ -and [string]$_ -ne $resource })
    }

    $decision = Get-OcPermissionDecision -Action $actionKey -Resource $resource
    foreach ($alias in $aliasResources) {
        $decision = Get-OcStricterPermissionDecision -A $decision -B (Get-OcPermissionDecision -Action $actionKey -Resource ([string]$alias))
    }
    foreach ($sensitiveResource in $sensitiveResources) {
        # The sensitive rules live under the 'sensitive' action: asking for the tool action
        # again would only repeat "read = allow" and never tighten anything.
        $decision = Get-OcStricterPermissionDecision -A $decision -B (Get-OcPermissionDecision -Action 'sensitive' -Resource $sensitiveResource)
    }

    return @{
        action    = $actionKey
        resource  = $resource
        sensitive = $sensitiveResources
        aliases   = $aliasResources
        decision  = $decision
    }
}

function Get-OcStricterPermissionDecision {
    # deny beats ask beats allow, so an extra restriction can only tighten a decision. Shares the single
    # normalizer and ranking above: this helper used its own table whose unknown default was "allow
    # level", so an unrecognised value could win a tie and then be treated as a grant (T14).
    param([string]$A, [string]$B)

    $normalizedA = ConvertTo-OcPermissionDecision -Decision $A
    $normalizedB = ConvertTo-OcPermissionDecision -Decision $B
    if ((Get-OcDecisionRank -Decision $normalizedA) -ge (Get-OcDecisionRank -Decision $normalizedB)) { return $normalizedA }
    return $normalizedB
}

function Request-OcToolPermission {
    param(
        [string]$Action,
        [string]$Resource = '*',
        [string]$ToolName = '',
        $Arguments = @{},
        [switch]$ForceAsk,
        [string]$SensitiveResource = '',
        # A batch tool (patch) touches several files: every one of them is checked, and
        # one denied file denies the whole call instead of only the first being looked at.
        $ExtraChecks = @(),
        $SensitiveResources = @()
    )

    $sensitiveList = @()
    if ($SensitiveResource) { $sensitiveList += $SensitiveResource }
    foreach ($item in @($SensitiveResources)) { if ($item) { $sensitiveList += [string]$item } }

    $checks = @(@{ Action = $Action; Resource = $Resource })
    foreach ($check in @($ExtraChecks)) {
        if ($null -eq $check) { continue }
        $checks += @{ Action = [string]$check.Action; Resource = [string]$check.Resource }
    }

    $decision = 'allow'
    $decidingCheck = $checks[0]
    foreach ($check in $checks) {
        $itemDecision = Get-OcPermissionDecision -Action ([string]$check.Action) -Resource ([string]$check.Resource)
        $combined = Get-OcStricterPermissionDecision -A $decision -B $itemDecision
        if ($combined -ne $decision) { $decidingCheck = $check }
        $decision = $combined
    }

    # A sensitive path is an *additional* restriction: the tool's own action still
    # decides read-only mode and the agent rules (plan/review deny edit), and the
    # sensitive rule is then applied on top so it can only tighten the result.
    $decidingSensitive = ''
    foreach ($sensitive in $sensitiveList) {
        $sensitiveDecision = Get-OcPermissionDecision -Action 'sensitive' -Resource $sensitive
        $combined = Get-OcStricterPermissionDecision -A $decision -B $sensitiveDecision
        if ($combined -ne $decision) { $decidingSensitive = $sensitive }
        $decision = $combined
    }

    $displayResource = $Resource
    if ($decision -eq 'deny' -or $decision -eq 'ask') {
        if ($decidingCheck.Resource -ne '*' -and $decidingCheck.Resource) { $displayResource = [string]$decidingCheck.Resource }
        if ($decidingSensitive) { $displayResource = $decidingSensitive }
    }
    $displayAction = $Action
    if ($decidingCheck.Action -and $decidingCheck.Action -ne $Action) { $displayAction = [string]$decidingCheck.Action }

    # ForceAsk only upgrades allow to a prompt; it can never upgrade an explicit deny.
    if (-not $ForceAsk -or $decision -eq 'deny') {
        if ($decision -eq 'allow') {
            return @{ Allowed = $true; Resource = $Resource; EditedCommand = $null }
        }
        if ($decision -eq 'deny') {
            if ($decidingSensitive) {
                Write-OcError "Permission denied: $displayAction $displayResource (sensitive: $decidingSensitive)"
            }
            else {
                Write-OcError "Permission denied: $displayAction $displayResource"
            }
            return @{ Allowed = $false; Resource = $displayResource; EditedCommand = $null }
        }
    }

    # A handler (web UI) replaces the keyboard prompt entirely; without one the
    # console decides, and a non-interactive host refuses.
    if ($script:PermissionHandler) {
        $request = @{
            action    = $displayAction
            resource  = $displayResource
            tool      = $ToolName
            arguments = $Arguments
            sensitive = $decidingSensitive
            checks    = @($checks | ForEach-Object { ("{0}:{1}" -f $_.Action, $_.Resource) })
            preview   = @(Get-OcPermissionPreview -ToolName $ToolName -Arguments $Arguments)
        }
        $answer = & $script:PermissionHandler $request
        if ($null -eq $answer -or -not $answer.allowed) {
            return @{ Allowed = $false; Resource = $displayResource; EditedCommand = $null }
        }
        if ($answer.editedCommand) {
            if ($ToolName -ne 'bash') { return @{ Allowed = $false; Resource = $displayResource; EditedCommand = $null } }
            $editedPlan = Get-OcToolPermissionPlan -ToolName $ToolName -Arguments @{ command = [string]$answer.editedCommand }
            if ([string]$editedPlan.decision -eq 'deny') { return @{ Allowed = $false; Resource = $displayResource; EditedCommand = $null } }
        }
        if ($answer.always) {
            if ($answer.editedCommand) {
                # The user rewrote the command, so the operation they approved is the edited one.
                # Remembering the original would auto-approve it next time it is asked for, which
                # is exactly what editing it was meant to avoid. Grants describing the original
                # command's files are deliberately not carried over either.
                $editedPlan = Get-OcToolPermissionPlan -ToolName $ToolName -Arguments @{ command = [string]$answer.editedCommand }
                $editedKey = "$(([string]$editedPlan.action).ToLowerInvariant())|$([string]$editedPlan.resource)"
                $script:PermissionAlways[$editedKey] = $true
            }
            else {
                $script:PermissionAlways["$($Action.ToLowerInvariant())|$Resource"] = $true
                # The batch's deciding file (or the sensitive rule) needs its own grant, or the
                # same file asks again on the next call.
                $grantKey = "$($displayAction.ToLowerInvariant())|$displayResource"
                if ($grantKey -ne "$($Action.ToLowerInvariant())|$Resource") { $script:PermissionAlways[$grantKey] = $true }
                # The sensitive rule is a separate action: remember it too, or the same
                # sensitive file asks again on the next call.
                foreach ($sensitive in $sensitiveList) { $script:PermissionAlways["sensitive|$sensitive"] = $true }
            }
            if ($script:Session) {
                $script:Session.permissionAlways = $script:PermissionAlways
                Save-OcSession
            }
        }
        return @{ Allowed = $true; Resource = $Resource; EditedCommand = $answer.editedCommand }
    }

    $interactive = $true
    if ($script:PermissionOptions.NonInteractive) { $interactive = $false }
    try {
        if ([Console]::IsInputRedirected) { $interactive = $false }
    }
    catch { }

    if (-not $interactive) {
        Write-OcError "Permission required for $Action $Resource. Rerun with -Yes to auto-approve."
        return @{ Allowed = $false; Resource = $Resource; EditedCommand = $null }
    }

    Write-OcBlankLine
    Write-OcColorLine -Text ("  Permission required: " + $Action) -Color 'warning' -Bold
    $preview = @(Get-OcPermissionPreview -ToolName $ToolName -Arguments $Arguments)
    foreach ($line in $preview | Select-Object -First 80) {
        Write-OcColorLine -Text ('    ' + $line.Text) -Color $line.Color
    }

    while ($true) {
        $answer = Read-Host 'Allow? [y]es / [n]o / [a]lways / [e]dit'
        if ($null -eq $answer) { $answer = '' }
        $answer = $answer.Trim().ToLowerInvariant()

        if ($answer -in @('y', 'yes')) {
            return @{ Allowed = $true; Resource = $Resource; EditedCommand = $null }
        }
        if ($answer -in @('a', 'always')) {
            $script:PermissionAlways["$($Action.ToLowerInvariant())|$Resource"] = $true
            $grantKey = "$($displayAction.ToLowerInvariant())|$displayResource"
            if ($grantKey -ne "$($Action.ToLowerInvariant())|$Resource") { $script:PermissionAlways[$grantKey] = $true }
            foreach ($sensitive in $sensitiveList) { $script:PermissionAlways["sensitive|$sensitive"] = $true }
            if ($script:Session) {
                $script:Session.permissionAlways = $script:PermissionAlways
                Save-OcSession
            }
            return @{ Allowed = $true; Resource = $Resource; EditedCommand = $null }
        }
        if ($answer -in @('n', 'no', '')) {
            return @{ Allowed = $false; Resource = $Resource; EditedCommand = $null }
        }
        if ($answer -in @('e', 'edit') -and $ToolName -eq 'bash') {
            $original = [string]$Arguments.command
            Write-OcColorLine -Text ("  current: " + $original) -Color 'muted'
            $edited = Read-Host 'New command (empty keeps current)'
            if ([string]::IsNullOrWhiteSpace($edited)) {
                return @{ Allowed = $true; Resource = $Resource; EditedCommand = $null }
            }
            return @{ Allowed = $true; Resource = $Resource; EditedCommand = $edited }
        }
        Write-OcWarning 'Please answer y, n, a or e.'
    }
}

function Assert-OcExternalPath {
    param([string]$Path)

    $projectRoot = Get-OcProjectRoot
    if (Test-OcPathWithin -Path $Path -Root $projectRoot) { return }

    $outputsDir = Join-Path (Get-OcDataDir) 'outputs'
    if (Test-OcPathWithin -Path $Path -Root $outputsDir) { return }

    $permission = Request-OcToolPermission -Action 'external_directory' -Resource $Path -ToolName 'external' -Arguments @{}
    if (-not $permission.Allowed) {
        throw "Access to a path outside the project was denied: $Path"
    }
}

function Get-OcToolPermissionAction {
    param([string]$ToolName, $Arguments)

    switch ($ToolName) {
        'read' { return 'read' }
        'write' { return 'edit' }
        'edit' { return 'edit' }
        'list' { return 'list' }
        'glob' { return 'glob' }
        'grep' { return 'grep' }
        'bash' { return 'bash' }
        'webfetch' { return 'webfetch' }
        'websearch' { return 'websearch' }
        'task' { return 'task' }
        'skill' { return 'skill' }
        'memory' { return 'memory' }
        'todowrite' { return 'todowrite' }
        'todoread' { return 'todoread' }
        'question' { return 'question' }
        default {
            if ($ToolName -match '^mcp__') { return $ToolName }
            return $ToolName
        }
    }
}

function Get-OcToolPermissionResource {
    param([string]$ToolName, $Arguments)

    if ($null -eq $Arguments) { return '*' }
    if ($Arguments.path) { return [string]$Arguments.path }
    if ($Arguments.command) { return [string]$Arguments.command }
    if ($Arguments.url) { return [string]$Arguments.url }
    if ($Arguments.query) { return [string]$Arguments.query }
    if ($Arguments.name) { return [string]$Arguments.name }
    if ($Arguments.agent) { return [string]$Arguments.agent }
    if ($Arguments.action) { return [string]$Arguments.action }
    return '*'
}
