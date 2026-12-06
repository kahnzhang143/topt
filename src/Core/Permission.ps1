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

function Resolve-OcRuleDecision {
    param($Rules, [string]$Resource)

    if ($null -eq $Rules) { return $null }
    if ($Rules -is [string]) {
        if ($Rules) { return $Rules.ToLowerInvariant() }
        return $null
    }

    if ($Rules -is [System.Collections.IDictionary]) {
        $bestValue = $null
        $bestLength = -1
        foreach ($pattern in $Rules.Keys) {
            if ([string]::IsNullOrEmpty([string]$pattern)) { continue }
            if (Test-OcWildcard -Text $Resource -Pattern ([string]$pattern)) {
                $value = $Rules[$pattern]
                if ($value -is [System.Collections.IDictionary]) { continue }
                # Longest pattern wins, so the most specific rule decides. Compare
                # numbers: a string comparison makes "5" beat "10" and lets a broad
                # rule override a narrower one.
                if ([int]$pattern.Length -gt $bestLength) {
                    $bestLength = [int]$pattern.Length
                    $bestValue = ([string]$value).ToLowerInvariant()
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
                return $rule.ToLowerInvariant()
            }
            if ($rule.pattern -and $rule.action) {
                if (Test-OcWildcard -Text $Resource -Pattern ([string]$rule.pattern)) {
                    if ([int]$rule.pattern.Length -gt $bestLength) {
                        $bestLength = [int]$rule.pattern.Length
                        $bestValue = ([string]$rule.action).ToLowerInvariant()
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

    if ($script:PermissionAlways.ContainsKey("$actionKey|$Resource")) {
        return 'allow'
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

function Get-OcStricterPermissionDecision {
    # deny beats ask beats allow, so an extra restriction can only tighten a decision.
    param([string]$A, [string]$B)

    $rank = @{ deny = 0; ask = 1; allow = 2 }
    $rankA = 2
    $rankB = 2
    if ($rank.ContainsKey($A)) { $rankA = [int]$rank[$A] }
    if ($rank.ContainsKey($B)) { $rankB = [int]$rank[$B] }
    if ($rankA -le $rankB) { return $A }
    return $B
}

function Request-OcToolPermission {
    param(
        [string]$Action,
        [string]$Resource = '*',
        [string]$ToolName = '',
        $Arguments = @{},
        [switch]$ForceAsk,
        [string]$SensitiveResource = ''
    )

    $decision = Get-OcPermissionDecision -Action $Action -Resource $Resource
    # A sensitive path is an *additional* restriction: the tool's own action still
    # decides read-only mode and the agent rules (plan/review deny edit), and the
    # sensitive rule is then applied on top so it can only tighten the result.
    if ($SensitiveResource) {
        $sensitiveDecision = Get-OcPermissionDecision -Action 'sensitive' -Resource $SensitiveResource
        $decision = Get-OcStricterPermissionDecision -A $decision -B $sensitiveDecision
    }
    if (-not $ForceAsk) {
        if ($decision -eq 'allow') {
            return @{ Allowed = $true; Resource = $Resource; EditedCommand = $null }
        }
        if ($decision -eq 'deny') {
            if ($SensitiveResource) {
                Write-OcError "Permission denied: $Action $Resource (sensitive: $SensitiveResource)"
            }
            else {
                Write-OcError "Permission denied: $Action $Resource"
            }
            return @{ Allowed = $false; Resource = $Resource; EditedCommand = $null }
        }
    }

    # A handler (web UI) replaces the keyboard prompt entirely; without one the
    # console decides, and a non-interactive host refuses.
    if ($script:PermissionHandler) {
        $request = @{
            action    = $Action
            resource  = $Resource
            tool      = $ToolName
            arguments = $Arguments
            sensitive = $SensitiveResource
            preview   = @(Get-OcPermissionPreview -ToolName $ToolName -Arguments $Arguments)
        }
        $answer = & $script:PermissionHandler $request
        if ($null -eq $answer -or -not $answer.allowed) {
            return @{ Allowed = $false; Resource = $Resource; EditedCommand = $null }
        }
        if ($answer.always) {
            $script:PermissionAlways["$($Action.ToLowerInvariant())|$Resource"] = $true
            # The sensitive rule is a separate action: remember it too, or the same
            # sensitive file asks again on the next call.
            if ($SensitiveResource) { $script:PermissionAlways["sensitive|$SensitiveResource"] = $true }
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
            if ($SensitiveResource) { $script:PermissionAlways["sensitive|$SensitiveResource"] = $true }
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
