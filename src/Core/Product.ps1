# Lightweight product workflows. No services or additional agent runtime.
$script:OcProductBudget = $null

function Get-OcProductStore {
    param([ValidateSet('proposals','checkpoints','deliveries','indices')][string]$Kind)
    $root = Join-Path (Get-OcProjectDataDir -ProjectRoot (Get-OcProjectRoot)) 'product'
    $path = Join-Path $root $Kind
    if (-not (Test-Path -LiteralPath $path)) { [void](New-Item -ItemType Directory -Path $path -Force) }
    if (-not (Test-OcPathWithin -Path $path -Root (Get-OcDataDir))) { throw 'Product store escaped the data directory.' }
    return $path
}

function Get-OcProductFile {
    param([string]$Kind,[string]$Id)
    if ($Id -notmatch '^[a-zA-Z0-9-]{1,64}$') { throw 'Invalid artifact ID.' }
    return (Join-Path (Get-OcProductStore -Kind $Kind) ($Id + '.json'))
}

function Save-OcProductObject {
    param([string]$Kind,$Object)
    $path = Get-OcProductFile -Kind $Kind -Id ([string]$Object.id)
    $json = (ConvertTo-OcJson -InputObject $Object -Pretty) + "`n"
    if ([Text.Encoding]::UTF8.GetByteCount($json) -gt 8MB) { throw 'Serialized artifact exceeds 8 MiB; reduce the selection.' }
    Write-OcTextFileAtomic -Path $path -Text $json -Encoding ([Text.UTF8Encoding]::new($false)) -HasBom $false
    return $path
}

function Read-OcProductObject {
    param([string]$Kind,[string]$Id)
    $path = Get-OcProductFile -Kind $Kind -Id $Id
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw 'Artifact not found.' }
    if ((Get-Item -LiteralPath $path).Length -gt 8MB) { throw 'Artifact exceeds the 8 MiB limit.' }
    $obj = ConvertFrom-OcJsonc -Text (Read-OcBoundedFileText -Path $path -MaxBytes 8MB)
    if ($obj -isnot [Collections.IDictionary]) { throw 'Artifact root must be an object.' }
    if ($obj.projectHash -ne (Get-OcProjectHash -Path (Get-OcProjectRoot))) { throw 'Artifact belongs to a different workspace.' }
    return $obj
}

function Resolve-OcProductPath {
    param([string]$Path)
    if ($Path) { $Path = $Path.Trim().Trim([char]34) }
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'A file path is required.' }
    $root = Get-OcLinkResolvedPath -Path (Get-OcProjectRoot)
    $full = Resolve-OcPath -Path $Path -Base $root
    if (-not (Test-OcPathWithin -Path $full -Root $root)) { throw 'This workflow supports project files only.' }
    $cursor = $full
    while ($cursor -and $cursor -ne $root) {
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'This workflow does not edit or index linked paths.' }
        }
        $next = Split-Path -Parent $cursor
        if ($next -eq $cursor) { break }
        $cursor = $next
    }
    if (Test-OcSensitivePath -Path $full -FollowLinks) { throw 'Sensitive files are excluded from this workflow.' }
    return $full
}

function Get-OcProductFileState {
    param([string]$Path,[switch]$Content)
    $full = Resolve-OcProductPath -Path $Path
    $relative = Format-OcPath -Path $full -Root (Get-OcLinkResolvedPath -Path (Get-OcProjectRoot))
    if ((Get-OcPermissionDecision -Action 'read' -Resource $relative) -ne 'allow') { throw ('Read is not allowed for ' + $relative) }
    $exists = Test-Path -LiteralPath $full -PathType Leaf
    if ((Test-Path -LiteralPath $full) -and -not $exists) { throw 'A regular file is required.' }
    $state = @{ path = $full; relative = $relative; exists = $exists; hash = ''; text = ''; encoding = [Text.UTF8Encoding]::new($false); bom = $false }
    if ($exists) {
        if ((Get-Item -LiteralPath $full).Length -gt 2MB) { throw 'The file exceeds this workflow 2 MiB limit.' }
        $state.hash = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($Content) {
            if (Test-OcBinaryFile -Path $full) { throw 'Binary files are not supported.' }
            $info = Read-OcTextFile -Path $full
            $state.text = [string]$info.Text; $state.encoding = $info.Encoding; $state.bom = [bool]$info.HasBom
        }
    }
    return $state
}


function Get-OcWhyRuleOrigin {
    param([string]$Action,[string]$Resource)
    $key=$Action.ToLowerInvariant();$source='default';$rules=$null;$selected=$false
    if($script:PermissionOptions.ReadOnly -and ($key -in @('edit','write','bash') -or ($key -eq 'git' -and $Resource -eq 'commit'))){return @{source='read-only';patterns=@()}}
    $agent=Get-OcAgentConfig -Name $script:CurrentAgent
    if($agent.permission){$candidate=$agent.permission[$key];if(Resolve-OcRuleDecision -Rules $candidate -Resource $Resource){$source='agent:'+$script:CurrentAgent;$rules=$candidate;$selected=$true}}
    if(-not $selected){$candidate=(Get-OcConfig).permissions[$key];if(Resolve-OcRuleDecision -Rules $candidate -Resource $Resource){$source='effective-configuration';$rules=$candidate}}
    $patterns=@()
    if($rules -is [Collections.IDictionary]){foreach($pattern in (Get-OcDictionaryKeys -Dictionary $rules)){$one=@{};$one[$pattern]=$rules[$pattern];if(Resolve-OcRuleDecision -Rules $one -Resource $Resource){$patterns+=Protect-OcDiagnosticText -Text ([string]$pattern)}}}
    elseif($null -ne $rules){$patterns=@('<scalar>')}
    $base=Resolve-OcRuleDecision -Rules $rules -Resource $Resource
    if($base -ne 'deny' -and $script:PermissionAlways.ContainsKey($key+'|'+$Resource)){$source+=' + session-always'}
    elseif($base -eq 'ask' -and $script:PermissionOptions.Yes){$source+=' + automatic-approval'}
    return @{source=$source;patterns=$patterns;note='Matching candidate patterns are listed; the existing resolver determines priority.'}
}

function Get-OcWhyReport {
    param([string]$ToolName,[string]$Resource = '.')
    $args = @{ path = $Resource; pattern = $Resource; action = $Resource; command = $Resource }
    $plan = Get-OcToolPermissionPlan -ToolName $ToolName -Arguments $args
    $checks = @(@{ action = $plan.action; resource = $plan.resource })
    foreach ($alias in @($plan.aliases)) { $checks += @{ action = $plan.action; resource = $alias } }
    foreach ($sensitive in @($plan.sensitive)) { $checks += @{ action = 'sensitive'; resource = $sensitive } }
    $rows = @(); $ruleDecision = 'allow'
    foreach ($check in $checks) {
        $value = Get-OcPermissionDecision -Action $check.action -Resource ([string]$check.resource)
        $ruleDecision = Get-OcStricterPermissionDecision -A $ruleDecision -B $value
        $rows += @{ action = $check.action; resource = Protect-OcDiagnosticText -Text ([string]$check.resource); decision = $value; rule = Get-OcWhyRuleOrigin -Action ([string]$check.action) -Resource ([string]$check.resource) }
    }
    # The rule layer is not the whole gate: a call is also refused when the current agent
    # does not offer the tool, or when its path leaves the project while
    # external_directory is denied. Both are evaluated without reading a file or executing.
    $tool = Get-OcTool -Name $ToolName
    $knownTool = [bool]$tool
    $policy = Get-OcAgentToolPolicy
    $agentAllowed = $true
    if ($policy.Restricted -and $ToolName -notin $policy.Tools) { $agentAllowed = $false }
    $externalDecision = 'not-applicable'
    if ($knownTool -and $tool.ContainsKey('pathResource') -and [bool]$tool.pathResource -and $Resource -and $Resource -ne '*') {
        try {
            $full = Resolve-OcPath -Path $Resource -Base (Get-OcProjectRoot)
            $outputsDir = Join-Path (Get-OcDataDir) 'outputs'
            if (-not (Test-OcPathWithin -Path $full -Root (Get-OcProjectRoot)) -and -not (Test-OcPathWithin -Path $full -Root $outputsDir)) {
                $externalDecision = Get-OcPermissionDecision -Action 'external_directory' -Resource $full
            }
        }
        catch { $externalDecision = 'unknown' }
    }
    $decision = $ruleDecision
    if (-not $knownTool) { $decision = 'deny' }
    if (-not $agentAllowed) { $decision = Get-OcStricterPermissionDecision -A $decision -B 'deny' }
    if ($externalDecision -in @('deny','ask')) { $decision = Get-OcStricterPermissionDecision -A $decision -B $externalDecision }
    $rows += @{ action = 'capability'; resource = $ToolName; decision = $(if ($knownTool -and $agentAllowed) { 'allow' } else { 'deny' }); rule = @{ source = ('agent:' + [string]$script:CurrentAgent); patterns = @(); note = 'Agent tool allowlist.' } }
    if ($externalDecision -ne 'not-applicable') { $rows += @{ action = 'external_directory'; resource = Protect-OcDiagnosticText -Text $Resource; decision = $externalDecision; rule = Get-OcWhyRuleOrigin -Action 'external_directory' -Resource $Resource } }
    return @{ kind = 'why'; tool = $ToolName; knownTool = $knownTool; decision = $decision; ruleDecision = $ruleDecision; agentAllowed = $agentAllowed; externalPath = $externalDecision; checks = $rows; readOnly = [bool]$script:PermissionOptions.ReadOnly; agent = [string]$script:CurrentAgent; note = 'Combines the permission rules, the current agent tool allowlist and the external-path gate, without reading file contents or executing the operation. It is not an OS sandbox or a full dry run.' }
}

function New-OcFileProposal {
    param($Edits,[string]$Title = 'File change proposal')
    $items = @($Edits)
    if ($items.Count -lt 1 -or $items.Count -gt 20) { throw 'A proposal needs 1-20 file replacements.' }
    $seen = @{}; $entries = @(); $total = 0
    foreach ($edit in $items) {
        if ($edit -isnot [Collections.IDictionary] -or -not $edit.path -or -not $edit.Contains('content') -or $edit.content -isnot [string]) { throw 'Each proposal edit requires path and content.' }
        $before = Get-OcProductFileState -Path ([string]$edit.path) -Content
        if ($seen.ContainsKey($before.path)) { throw 'Duplicate proposal path.' }
        $seen[$before.path] = $true
        $content = [string]$edit.content
        if ($before.exists) {
            $info = Read-OcTextFile -Path $before.path
            $content = $content.Replace("`r`n","`n")
            if ($info.NewLine -eq "`r`n") { $content = $content.Replace("`n","`r`n") }
        }
        $total += [Text.Encoding]::UTF8.GetByteCount($content)
        if ($total -gt 4MB) { throw 'Proposal content exceeds 4 MiB.' }
        $diff = @(Get-OcLineDiff -OldText $before.text -NewText $content -MaxLines 100)
        $entries += @{ path = $before.relative; existed = $before.exists; baseHash = $before.hash; content = $content; preview = @($diff | ForEach-Object { $_.Type + ' ' + $_.Text }) }
    }
    $obj = @{ version = 1; kind = 'proposal'; id = 'p-' + (Get-OcStringHash -Text ([guid]::NewGuid().ToString()) -Length 16); projectHash = Get-OcProjectHash -Path (Get-OcProjectRoot); createdAt = Get-OcNowIso; status = 'proposed'; title = Protect-OcDiagnosticText -Text $Title; entries = $entries }
    Save-OcProductObject -Kind 'proposals' -Object $obj | Out-Null
    return $obj
}


function Get-OcProductContentHash {
    param([string]$Text,[Text.Encoding]$Encoding,[bool]$Bom)
    $bytes=$Encoding.GetBytes($Text)
    if($Bom){$prefix=$Encoding.GetPreamble();$combined=New-Object byte[] ($prefix.Length+$bytes.Length);[Array]::Copy($prefix,0,$combined,0,$prefix.Length);[Array]::Copy($bytes,0,$combined,$prefix.Length,$bytes.Length);$bytes=$combined}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
}

function Invoke-OcApplyProposal {
    param([string]$Id,[bool]$ReadOnly=$false)
    $path=Get-OcProductFile -Kind 'proposals' -Id $Id
    return (Invoke-OcFileTransaction -Path $path -Action { Invoke-OcApplyProposalCore -Id $Id -ReadOnly $ReadOnly })
}

function Invoke-OcApplyProposalCore {
    param([string]$Id,[bool]$ReadOnly = $false)
    Assert-OcWritesAllowed -Action 'apply a proposal' -ReadOnly ($ReadOnly -or [bool]$script:PermissionOptions.ReadOnly) | Out-Null
    $proposal = Read-OcProductObject -Kind 'proposals' -Id $Id
    if ($proposal.status -ne 'proposed') { throw 'Proposal has already been applied or rejected.' }
    if (@($proposal.entries).Count -lt 1 -or @($proposal.entries).Count -gt 20) { throw 'Invalid stored proposal entry count.' }
    $seen = @{}; $bytes = 0
    $states = @()
    foreach ($entry in @($proposal.entries)) {
        $state = Get-OcProductFileState -Path ([string]$entry.path) -Content
        if ($seen.ContainsKey($state.path)) { throw 'Duplicate stored proposal path.' }; $seen[$state.path] = $true
        $bytes += [Text.Encoding]::UTF8.GetByteCount([string]$entry.content); if ($bytes -gt 4MB) { throw 'Stored proposal content exceeds limit.' }
        if ($state.exists -ne [bool]$entry.existed -or $state.hash -ne [string]$entry.baseHash) { throw ('Proposal conflict: ' + $state.relative) }
        $plan = Get-OcToolPermissionPlan -ToolName 'write' -Arguments @{ path = $state.path; content = $entry.content }
        $grant = Request-OcToolPermission -Action $plan.action -Resource $plan.resource -ToolName 'write' -Arguments @{ path = $state.path; content = $entry.content } -SensitiveResources @($plan.sensitive) -ExtraChecks @(@($plan.aliases) | ForEach-Object { @{ Action = $plan.action; Resource = $_ } })
        if (-not $grant.Allowed) { throw 'Proposal apply denied.' }
        $state.newText = [string]$entry.content
        $state.expectedAfterHash = Get-OcProductContentHash -Text $state.newText -Encoding $state.encoding -Bom $state.bom
        $states += $state
    }
    $written = @()
    # An operation id ties every snapshot this apply creates together, so a rollback can
    # remove exactly its own entries and leave earlier, still-valid snapshots alone.
    $applyOp = 'proposal-' + [guid]::NewGuid().ToString('N')
    try {
        foreach ($state in $states) {
            # Recheck immediately before commit; this is not a filesystem-wide transaction.
            $now = Get-OcProductFileState -Path $state.path
            if ($now.hash -ne $state.hash -or $now.exists -ne $state.exists) { throw ('Concurrent change: ' + $state.relative) }
            $written += $state
            $productSnapshot = Add-OcSnapshot -Path $state.path -Tool 'proposal'
            if ($productSnapshot) { $productSnapshot.op = $applyOp; $state.snapshotPath = [string]$productSnapshot.path } else { $state.snapshotPath = $null }
            Write-OcTextFileAtomic -Path $state.path -Text $state.newText -Encoding $state.encoding -HasBom $state.bom
            Complete-OcProductSnapshot -Path $state.path -Snapshot $productSnapshot
        }
    }
    catch {
        $original = $_; $failed = @(); $rolledBack = @()
        foreach ($state in $written) {
            try {
                $now = Get-OcProductFileState -Path $state.path
                if ($now.hash -eq $state.hash -and $now.exists -eq $state.exists) { $rolledBack += $state; continue }
                if ($now.hash -ne $state.expectedAfterHash) { throw 'File changed during apply; not overwriting it during rollback.' }
                if ($state.exists) { Write-OcTextFileAtomic -Path $state.path -Text $state.text -Encoding $state.encoding -HasBom $state.bom }
                elseif (Test-Path -LiteralPath $state.path) { Remove-Item -LiteralPath $state.path -Force -ErrorAction Stop }
                $rolledBack += $state
            } catch { $failed += $state.relative }
        }
        # A snapshot whose file is back to its original content must not stay behind: it
        # would claim a completed write whose afterHash no longer matches the file, and the
        # next checkpoint would treat the whole path as an external modification. A file
        # whose rollback failed keeps its snapshot as recovery evidence, and no snapshot
        # created before this operation is ever touched.
        if ($script:Session) {
            $restoredPaths = @{}
            foreach ($state in $rolledBack) { if ($state.snapshotPath) { $restoredPaths[$state.snapshotPath] = $true } }
            if ($restoredPaths.Count) {
                $script:Session.snapshots = @($script:Session.snapshots | Where-Object { -not ($_.op -eq $applyOp -and $restoredPaths.ContainsKey([string]$_.path)) })
                Save-OcSession
            }
        }
        if ($failed.Count) { throw ('Apply failed; rollback failed for ' + ($failed -join ', ') + '. ' + $original.Exception.Message) }
        throw $original
    }
    $proposal.status = 'applied'; $proposal.appliedAt = Get-OcNowIso
    try { Save-OcProductObject -Kind 'proposals' -Object $proposal | Out-Null }
    catch { throw 'Workspace files were written, but the applied receipt could not be saved. Inspect the files; do not blindly retry.' }
    $script:Session.productLastApply = @{ id = $Id; at = Get-OcNowIso; files = @($states | ForEach-Object { $_.relative }) }
    Save-OcSession
    return @{ kind = 'apply'; id = $Id; status = 'applied'; files = @($states | ForEach-Object { $_.relative }) }
}


function Get-OcProductTextFiles {
    param([string]$Root,[string[]]$Extensions,[int]$Limit = 200)
    $queue = New-Object System.Collections.Generic.Queue[string]
    $queue.Enqueue($Root);$found=@();$visited=0
    while($queue.Count -gt 0){
        $dir=$queue.Dequeue()
        foreach($item in @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)){
            $visited++;if($visited -gt 5000){throw 'Directory inventory exceeds 5000 entries; choose a smaller root.'}
            if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint)-ne 0){continue}
            if($item.PSIsContainer){if($item.Name -notin @('.git','node_modules','vendor','bin','obj','dist','build')){$queue.Enqueue($item.FullName)};continue}
            if($item.Extension.ToLowerInvariant() -in $Extensions){$found+=$item;if($found.Count -gt $Limit){throw ('Workflow supports at most '+$Limit+' files; choose a smaller root.')}}
        }
    }
    return $found
}

function Invoke-OcProjectVerification {
    param([string]$Path = '.', [string]$Recipe = '', [switch]$Run, [bool]$ReadOnly = $false)
    $results = @(); $inputs = @()
    if ($Recipe) {
        if (-not $Run) { throw 'Project commands require explicit /verify recipe:<name> --run.' }
        Assert-OcWritesAllowed -Action 'execute a validation recipe' -ReadOnly ($ReadOnly -or [bool]$script:PermissionOptions.ReadOnly) | Out-Null
        if (-not (Test-OcProjectTrusted -ProjectRoot (Get-OcProjectRoot))) { throw 'Executing a project recipe requires an already trusted project.' }
        $recipes = Get-OcValue -Object (Get-OcConfig) -Path 'validation.recipes' -Default @{}
        if ($recipes -isnot [Collections.IDictionary] -or -not $recipes.Contains($Recipe)) { throw 'Unknown validation recipe.' }
        $steps = @($recipes[$Recipe]); if ($steps.Count -gt 10) { throw 'Maximum ten recipe steps.' }
        foreach ($step in $steps) {
            $command = [string]$step.command
            if (-not $command -or $command.Length -gt 12000) { throw 'Invalid recipe command.' }
            if ((Get-OcPermissionDecision -Action 'bash' -Resource $command) -eq 'deny') { throw 'Recipe command is denied by policy.' }
            $text = Invoke-OcTool -Name 'bash' -Arguments @{ command = $command; workdir = Get-OcProjectRoot; timeout = 30 }
            $status = Get-OcLastToolStatus
            $results += @{ path = Protect-OcDiagnosticText -Text ([string]$step.name); check = 'trusted-command'; status = $(if ($status.ok) { 'pass' } else { 'fail' }); detail = Protect-OcDiagnosticText -Text ([string]$text) -Limit 800 }
        }
    }
    else {
        $full = Resolve-OcProductPath -Path $Path
        $files = @()
        if (Test-Path -LiteralPath $full -PathType Leaf) { $files = @(Get-Item -LiteralPath $full) }
        elseif (Test-Path -LiteralPath $full -PathType Container) { $files = @(Get-OcProductTextFiles -Root $full -Extensions @('.ps1','.psm1','.json','.jsonc','.xml')) }
        if ($files.Count -gt 200) { throw 'Verification is limited to 200 files; select a smaller directory.' }
        foreach ($file in $files) {
            $name = Format-OcPath -Path $file.FullName -Root (Get-OcProjectRoot)
            try { $state = Get-OcProductFileState -Path $file.FullName -Content }
            catch { $results += @{ path = $name; check = 'read'; status = 'skipped'; detail = 'Outside scope, linked, sensitive, unreadable or too large.' }; continue }
            $inputs += @{ path = $state.relative; hash = $state.hash }
            try {
                switch ($file.Extension.ToLowerInvariant()) {
                    { $_ -in @('.ps1','.psm1') } {
                        $tokens = $null; $errors = $null
                        [void][Management.Automation.Language.Parser]::ParseInput($state.text,[ref]$tokens,[ref]$errors)
                        $results += @{ path = $name; check = 'PowerShell syntax'; status = $(if (@($errors).Count) { 'fail' } else { 'pass' }); detail = (@($errors | ForEach-Object { 'line ' + $_.Extent.StartLineNumber + ': ' + $_.Message }) -join '; ') }
                    }
                    { $_ -in @('.json','.jsonc') } {
                        if ([string]::IsNullOrWhiteSpace((Remove-OcJsonComments -Text $state.text))) { throw 'JSON document is empty or contains comments only.' }
                        ConvertFrom-OcJsonc -Text $state.text | Out-Null
                        $results += @{ path = $name; check = 'JSON syntax'; status = 'pass'; detail = '' }
                    }
                    '.xml' {
                        $settings = New-Object Xml.XmlReaderSettings; $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit; $settings.XmlResolver = $null
                        $reader = [Xml.XmlReader]::Create(([IO.StringReader]::new($state.text)), $settings)
                        try { while ($reader.Read()) { } } finally { $reader.Dispose() }
                        $results += @{ path = $name; check = 'XML syntax (no DTD)'; status = 'pass'; detail = '' }
                    }
                    default { $results += @{ path = $name; check = 'format'; status = 'skipped'; detail = 'Unsupported format.' } }
                }
            } catch { $results += @{ path = $name; check = 'syntax'; status = 'fail'; detail = Protect-OcDiagnosticText -Text $_.Exception.Message } }
        }
    }
    $turn = 0
    if ($script:Session) { $turn = @($script:Session.messages | Where-Object { $_.role -eq 'user' }).Count }
    # 'inputs' records the hash of every file this run checked, so a later delivery can tell
    # whether the tree still matches what was verified.
    $report = @{ kind = 'verification'; at = Get-OcNowIso; turn = $turn; scope = $(if ($Recipe) { 'recipe' } else { 'project-files' }); passed = @($results | Where-Object { $_.status -eq 'pass' }).Count; failed = @($results | Where-Object { $_.status -eq 'fail' }).Count; skipped = @($results | Where-Object { $_.status -eq 'skipped' }).Count; results = $results; inputs = $inputs; note = 'Syntax/test results are not proof of business correctness; skipped files are not passed.' }
    $script:Session.productVerification = $report; Save-OcSession
    return $report
}

function New-OcDeliveryReport {
    $session = Get-OcSession
    $secrets = @()
    foreach ($provider in (Get-OcDictionaryValues -Dictionary ((Get-OcConfig).providers))) { $key = Get-OcProviderApiKey -Provider $provider; if ($key) { $secrets += [string]$key } }
    $turn = @($session.messages | Where-Object { $_.role -eq 'user' }).Count
    $user = @($session.messages | Where-Object { $_.role -eq 'user' } | Select-Object -Last 1)
    $files = @($session.snapshots | ForEach-Object { Format-OcPath -Path $_.path -Root (Get-OcProjectRoot) } | Sort-Object -Unique)
    $calls = @($session.messages | Where-Object { $_.role -eq 'tool' } | ForEach-Object { @{ name = $_.name; ok = $_.ok; errorCode = $_.errorCode } })
    # A verification only describes the files it hashed. Deliver separates *freshness* (are
    # those files still identical?) from *coverage* (what changed that was never checked?),
    # so "unchanged" cannot be read as "everything is verified".
    $verification = $null
    if ($session.productVerification) {
        $v = $session.productVerification
        $inputs = @($v.inputs)
        $changed = @()
        $freshness = 'unchanged'
        if ($inputs.Count -eq 0) { $freshness = 'unknown' }
        foreach ($input in $inputs) {
            try {
                $now = Get-OcProductFileState -Path ([string]$input.path)
                if ($now.hash -ne [string]$input.hash) { $changed += [string]$input.path }
            }
            catch { $changed += [string]$input.path }
        }
        if ($changed.Count) { $freshness = 'stale' }
        $changed = @($changed | Sort-Object -Unique)
        $verifiedFiles = @($inputs | ForEach-Object { [string]$_.path } | Sort-Object -Unique)
        # Coverage gap: a file written through a tool after the check that the check never
        # hashed. It is not "stale" (nothing the check looked at changed) but it is also not
        # verified. External edits made outside topt cannot be seen here; the note says so.
        $uncovered = @()
        foreach ($snap in @($session.snapshots)) {
            if ([int]$snap.turn -le [int]$v.turn) { continue }
            $relative = Format-OcPath -Path $snap.path -Root (Get-OcProjectRoot)
            if ($verifiedFiles -notcontains $relative) { $uncovered += $relative }
        }
        $uncovered = @($uncovered | Sort-Object -Unique)
        $note = switch ($freshness) {
            'stale' { 'Files changed after this check; the result is historical. Re-run /verify.' }
            'unknown' { 'This check recorded no file hashes (a recipe or a legacy run); freshness is unknown so the counts are not current. Re-run /verify.' }
            default { 'Only the listed files were verified and they are unchanged; changes outside that set are reported separately.' }
        }
        if ($uncovered.Count) { $note += ' Not verified since the check: ' + ($uncovered -join ', ') + '.' }
        $verification = @{ at = $v.at; turn = $v.turn; scope = $v.scope; passed = $v.passed; failed = $v.failed; skipped = $v.skipped; freshness = $freshness; stale = ($freshness -eq 'stale'); verifiedFiles = $verifiedFiles; changedFiles = $changed; uncoveredChanges = $uncovered; coverageComplete = ($freshness -ne 'unknown' -and $uncovered.Count -eq 0); note = $note }
    }
    $obj = @{ version = 1; kind = 'delivery'; id = 'd-' + (Get-OcStringHash -Text ([guid]::NewGuid().ToString()) -Length 16); projectHash = Get-OcProjectHash -Path (Get-OcProjectRoot); sessionId = $session.id; createdAt = Get-OcNowIso; goal = $(if ($user.Count) { Protect-OcDiagnosticText -Text ([string]$user[0].display) -Secrets $secrets -Limit 300 } else { '' }); goalTurn = $turn; scope = 'session'; recordedFiles = $files; calls = $calls; verification = $verification; note = 'Goal is the latest user message; recorded files and calls cover the whole session and may predate it. Shell/DB/network side effects are not fully tracked. Local handoff, not a tamper-proof compliance audit.' }
    $path = Save-OcProductObject -Kind 'deliveries' -Object $obj
    $md = "# Work handoff`n`nGoal (latest turn): " + $obj.goal + "`n`n## Recorded files (session scope)`n" + (@($files | ForEach-Object { '- `' + (Protect-OcDiagnosticText -Text $_) + '`' }) -join "`n")
    $md += "`n`n## Verification`n"
    if ($verification) {
        $md += 'Freshness: ' + $verification.freshness + '; passed: ' + $verification.passed + '; failed: ' + $verification.failed + '; skipped: ' + $verification.skipped + ' (checked at ' + $verification.at + ', turn ' + $verification.turn + ', scope ' + $verification.scope + ').'
        $md += "`nVerified files: " + $(if ($verification.verifiedFiles.Count) { ((@($verification.verifiedFiles | ForEach-Object { '`' + (Protect-OcDiagnosticText -Text $_) + '`' })) -join ', ') } else { '(none recorded)' })
        if ($verification.stale) { $md += "`n`nStale: these files changed after the check: " + ((@($verification.changedFiles | ForEach-Object { '`' + (Protect-OcDiagnosticText -Text $_) + '`' })) -join ', ') + '. Re-run /verify before trusting it.' }
        if ($verification.uncoveredChanges.Count) { $md += "`n`nNot verified since the check: " + ((@($verification.uncoveredChanges | ForEach-Object { '`' + (Protect-OcDiagnosticText -Text $_) + '`' })) -join ', ') + '.' }
        if ($verification.freshness -eq 'unknown') { $md += "`n`nFreshness unknown: this check recorded no file hashes." }
    }
    else { $md += 'Not run.' }
    $md += "`n`n" + $obj.note
    $mdPath = [IO.Path]::ChangeExtension($path,'.md'); Write-OcTextFileAtomic -Path $mdPath -Text $md -Encoding ([Text.UTF8Encoding]::new($false)) -HasBom $false
    return @{ kind = 'delivery'; id = $obj.id; path = $path; markdownPath = $mdPath; report = $obj }
}

function Complete-OcProductSnapshot {
    param([string]$Path,$Snapshot=$null)
    if (-not $script:Session -or $null -eq $Snapshot) { return }
    $full = Resolve-OcPath -Path $Path -Base (Get-OcProjectRoot)
    $turn = @($script:Session.messages | Where-Object { $_.role -eq 'user' }).Count
    if ($Snapshot.path -ne $full -or $Snapshot.turn -ne $turn) { return }
    $snap = @($Snapshot)
    $snap[0].afterExists = Test-Path -LiteralPath $full -PathType Leaf
    $snap[0].afterHash = $(if ($snap[0].afterExists) { (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash.ToLowerInvariant() } else { '' })
    $snap[0].completed = $true
}
function New-OcCheckpoint {
    param([string]$Name = 'Checkpoint')
    $session=Get-OcSession;$turn=@($session.messages|Where-Object{$_.role -eq 'user'}).Count
    $id='c-'+(Get-OcStringHash -Text ([guid]::NewGuid().ToString()) -Length 16)
    $copyRoot=Join-Path (Get-OcProductStore -Kind 'checkpoints') ($id+'.files')
    $entries=@();$skipped=@();$byPath=@{}
    foreach($snap in @($session.snapshots|Where-Object{$_.turn -eq $turn -and $_.completed})){
        if(-not $byPath.ContainsKey($snap.path)){$byPath[$snap.path]=@{first=$snap;last=$snap}}
        else{$byPath[$snap.path].last=$snap}
    }
    foreach($pair in (Get-OcDictionaryValues -Dictionary $byPath)){
        $snap=$pair.first;$last=$pair.last
        try{
            $state=Get-OcProductFileState -Path $snap.path
            if($state.hash -ne $last.afterHash -or $state.exists -ne [bool]$last.afterExists){throw 'File changed after the recorded tool write.'}
            $stored=$null;$storedHash=''
            if($snap.existed){
                if(-not $snap.stored -or -not(Test-OcPathWithin -Path $snap.stored -Root (Get-OcDataDir))){throw 'Snapshot missing/outside data root.'}
                if(-not(Test-Path -LiteralPath $copyRoot)){[void](New-Item -ItemType Directory -Path $copyRoot -Force)}
                $stored=Join-Path $copyRoot ([guid]::NewGuid().ToString()+'.snapshot')
                Copy-Item -LiteralPath $snap.stored -Destination $stored -ErrorAction Stop
                $storedHash=(Get-FileHash -LiteralPath $stored -Algorithm SHA256).Hash.ToLowerInvariant()
            }
            $entries+=@{path=$state.relative;existed=[bool]$snap.existed;stored=$stored;storedHash=$storedHash;afterHash=$last.afterHash;afterExists=[bool]$last.afterExists}
        }catch{$skipped+=@{path=Protect-OcDiagnosticText -Text ([string]$snap.path);reason=Protect-OcDiagnosticText -Text $_.Exception.Message}}
    }
    $obj=@{version=1;kind='checkpoint';id=$id;projectHash=Get-OcProjectHash -Path (Get-OcProjectRoot);sessionId=$session.id;turn=$turn;createdAt=Get-OcNowIso;name=Protect-OcDiagnosticText -Text $Name;status='ready';entries=$entries;skipped=$skipped;note='Latest recorded user turn only; excludes shell, incomplete writes and legacy untagged snapshots.'}
    Save-OcProductObject -Kind 'checkpoints' -Object $obj|Out-Null;return $obj
}
function Restore-OcCheckpoint {
    param([string]$Id,[bool]$ReadOnly=$false)
    Assert-OcWritesAllowed -Action 'restore a checkpoint' -ReadOnly ($ReadOnly -or [bool]$script:PermissionOptions.ReadOnly)|Out-Null
    $cp=Read-OcProductObject -Kind 'checkpoints' -Id $Id
    if($cp.status -ne 'ready'){throw 'Checkpoint has already been restored.'}
    $rows=@()
    foreach($entry in @($cp.entries)){
        try{
            $state=Get-OcProductFileState -Path $entry.path
            if ($entry.restored) { $rows += @{path=$state.relative;status='already-restored'}; continue }
            if($state.hash -ne $entry.afterHash -or $state.exists -ne [bool]$entry.afterExists){throw 'Later changes detected; restore refused.'}
            if((Get-OcPermissionDecision -Action 'edit' -Resource $state.relative)-eq 'deny'){throw 'Restore denied by policy.'}
            if($entry.existed){
                if(-not $entry.stored -or -not(Test-OcPathWithin -Path $entry.stored -Root (Get-OcDataDir))){throw 'Invalid snapshot path.'}
                if((Get-FileHash -LiteralPath $entry.stored -Algorithm SHA256).Hash.ToLowerInvariant() -ne $entry.storedHash){throw 'Snapshot integrity check failed.'}
                $info=Read-OcTextFile -Path $entry.stored
                Write-OcTextFileAtomic -Path $state.path -Text $info.Text -Encoding $info.Encoding -HasBom $info.HasBom
            }elseif($state.exists){Remove-Item -LiteralPath $state.path -Force -ErrorAction Stop}
            $entry.restored=$true
            $restoredPath=$state.path
            $script:Session.snapshots=@($script:Session.snapshots|Where-Object{-not($_.turn -eq $cp.turn -and $_.path -eq $restoredPath)})
            $rows+=@{path=$state.relative;status='restored'}
        }catch{$rows+=@{path=$entry.path;status='conflict';detail=Protect-OcDiagnosticText -Text $_.Exception.Message}}
    }
    if(@($rows|Where-Object{$_.status -eq 'conflict'}).Count -eq 0){$cp.status='restored'}
    Save-OcProductObject -Kind 'checkpoints' -Object $cp|Out-Null
    Save-OcSession
    return @{kind='checkpoint-restore';id=$Id;results=$rows;note='Per-file result; conflicts were not overwritten. Not an OS-wide transaction.'}
}

function Initialize-OcProductBudget {
    param($Session)
    if (-not $Session.budget) { $script:OcProductBudget = $null; return }
    if ($script:OcProductBudget -and $script:OcProductBudget.ownerId -eq $Session.id) { return }
    $stats = @{ requests = 0; tools = 0; reportedTokens = 0; unmeteredResponses = 0 }
    if ($Session.budget.stats) { foreach ($key in @((Get-OcDictionaryKeys -Dictionary $stats))) { $stats[$key] = [int]$Session.budget.stats[$key] } }
    $script:OcProductBudget = [hashtable]::Synchronized(@{ ownerId = $Session.id; owner = $Session; limits = $Session.budget.limits; stats = $stats })
}
function Set-OcProductBudgetLedger { param($Ledger = $null) $script:OcProductBudget = $Ledger }
function Get-OcProductBudgetLedger { return $script:OcProductBudget }
function Update-OcProductBudgetStats {
    $ledger = $script:OcProductBudget; if (-not $ledger) { return }
    $copy = @{}; foreach ($key in (Get-OcDictionaryKeys -Dictionary $ledger.stats)) { $copy[$key] = $ledger.stats[$key] }
    $ledger.owner.budget.stats = $copy
}
function Enter-OcProductBudget {
    param([ValidateSet('request','tool')][string]$Kind)
    $ledger = $script:OcProductBudget; if (-not $ledger) { return }
    [Threading.Monitor]::Enter($ledger.SyncRoot)
    try {
        $key = $(if ($Kind -eq 'request') { 'requests' } else { 'tools' })
        $limitKey = $(if ($Kind -eq 'request') { 'maxRequests' } else { 'maxTools' })
        $limit = [int]$ledger.limits[$limitKey]
        if (($limit -gt 0 -and $ledger.stats[$key] -ge $limit) -or ($Kind -eq 'request' -and [int]$ledger.limits.maxReportedTokens -gt 0 -and $ledger.stats.reportedTokens -ge [int]$ledger.limits.maxReportedTokens)) {
            $error = [InvalidOperationException]::new('Task budget reached. Inspect /budget and explicitly reset or raise it before continuing.')
            $error.Data['ErrorCode'] = 'BUDGET_EXCEEDED'; throw $error
        }
        $ledger.stats[$key]++; Update-OcProductBudgetStats
    } finally { [Threading.Monitor]::Exit($ledger.SyncRoot) }
}
function Add-OcProductUsage {
    param($Usage,[string]$ProviderType)
    $ledger = $script:OcProductBudget; if (-not $ledger) { return }
    [Threading.Monitor]::Enter($ledger.SyncRoot)
    try {
        if ($null -eq $Usage -or $null -eq $Usage.input -or ([int]$Usage.input + [int]$Usage.output + [int]$Usage.cacheRead + [int]$Usage.cacheWrite) -eq 0) { $ledger.stats.unmeteredResponses++ }
        else {
            $tokens = [int]$Usage.input + [int]$Usage.output
            if ($ProviderType -eq 'anthropic') { $tokens += [int]$Usage.cacheRead + [int]$Usage.cacheWrite }
            $ledger.stats.reportedTokens += [Math]::Max(0,$tokens)
        }
        Update-OcProductBudgetStats
    } finally { [Threading.Monitor]::Exit($ledger.SyncRoot) }
}
function Set-OcTaskBudget {
    param([int]$Requests = 0,[int]$Tools = 0,[int]$Tokens = 0,[switch]$Reset)
    foreach ($n in @($Requests,$Tools,$Tokens)) { if ($n -lt 0 -or $n -gt 100000000) { throw 'Invalid budget bound.' } }
    $session = Get-OcSession
    if ($Reset -and $session.budget) { $session.budget.stats = @{ requests = 0; tools = 0; reportedTokens = 0; unmeteredResponses = 0 } }
    else { $session.budget = @{ limits = @{ maxRequests = $Requests; maxTools = $Tools; maxReportedTokens = $Tokens }; stats = @{ requests = 0; tools = 0; reportedTokens = 0; unmeteredResponses = 0 } } }
    $script:OcProductBudget = $null; Initialize-OcProductBudget -Session $session; Save-OcSession
    return Get-OcTaskBudget
}
function Get-OcTaskBudget {
    param($Ledger=$null)
    if(-not $Ledger){$Ledger=$script:OcProductBudget}
    $session=Get-OcSession
    if($Ledger -and $Ledger.ownerId -ne $session.id){$Ledger=$null}
    if($Ledger){
        [Threading.Monitor]::Enter($Ledger.SyncRoot)
        try{$limits=@{};$stats=@{};foreach($key in (Get-OcDictionaryKeys -Dictionary $Ledger.limits)){$limits[$key]=$Ledger.limits[$key]};foreach($key in (Get-OcDictionaryKeys -Dictionary $Ledger.stats)){$stats[$key]=$Ledger.stats[$key]}}
        finally{[Threading.Monitor]::Exit($Ledger.SyncRoot)}
        return @{kind='budget';enabled=$true;limits=$limits;stats=$stats;note='Shared logical chat/tool invocation counts including attached subagents. Reported tokens only; no exact dollar/native process/provider internal retry guarantee.'}
    }
    return @{kind='budget';enabled=[bool]$session.budget;limits=$(if($session.budget){$session.budget.limits}else{@{}});stats=$(if($session.budget){$session.budget.stats}else{@{}});note='Disabled by default; zero bounds mean unlimited.'}
}

function Get-OcCompatibilityReport {
    param([string]$Path)
    $state = Get-OcProductFileState -Path $Path -Content; $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($state.text,[ref]$tokens,[ref]$errors)
    $findings = @()
    foreach ($err in @($errors)) { $findings += @{ line = $err.Extent.StartLineNumber; kind = 'syntax'; detail = $err.Message } }
    foreach ($node in @($ast.FindAll({ param($n) $n.GetType().Name -in @('TernaryExpressionAst','PipelineChainAst') },$true))) { $findings += @{ line = $node.Extent.StartLineNumber; kind = 'PowerShell7'; detail = $node.GetType().Name } }
    foreach ($token in @($tokens)) { if ([string]$token.Kind -in @('QuestionQuestion','QuestionQuestionEquals')) { $findings += @{ line = $token.Extent.StartLineNumber; kind = 'PowerShell7'; detail = [string]$token.Kind } } }
    foreach ($pattern in @('(?im)ForEach-Object\b[^\r\n]*-Parallel\b','(?im)ConvertFrom-Json\b[^\r\n]*-AsHashtable\b')) {
        foreach ($match in [regex]::Matches($state.text,$pattern)) { $findings += @{ line = 1 + @($state.text.Substring(0,$match.Index) -split "`n").Count - 1; kind = 'PowerShell7'; detail = $match.Value } }
    }
    if (-not $state.bom -and $state.text -match '[^\x00-\x7F]') { $findings += @{ line = 0; kind = 'encoding'; detail = 'Non-ASCII text without BOM can be misread by Windows PowerShell 5.1.' } }
    return @{ kind = 'compatibility'; path = $state.relative; runtime = $PSVersionTable.PSVersion.ToString(); findings = $findings; note = 'Focused static checks, not full target-runtime/module/GPO certification. No script was executed.' }
}

function ConvertTo-OcTeamPreset {
    param($Raw)
    if ($Raw -isnot [Collections.IDictionary]) { throw 'Preset must be a JSON object.' }
    $clean = @{}
    foreach ($key in @('model','defaultProvider')) { if ($Raw.Contains($key)) { $clean[$key] = $Raw[$key] } }
    if ($Raw.ui -is [Collections.IDictionary]) {
        $clean.ui = @{}
        if ($Raw.ui.theme -in @('dark','light')) { $clean.ui.theme = $Raw.ui.theme }
        if ($Raw.ui.language -in @('en','zh','auto')) { $clean.ui.language = $Raw.ui.language }
    }
    if ($Raw.providers) {
        $providers = @{}
        foreach ($id in (Get-OcDictionaryKeys -Dictionary $Raw.providers)) {
            $p = $Raw.providers[$id]; if ($p -isnot [Collections.IDictionary]) { throw 'Provider preset definitions must be objects.' }; $out = @{}
            foreach ($key in @('type','baseURL','models','apiKeyEnv')) { if ($p.Contains($key)) { $out[$key] = $p[$key] } }
            if ($out.baseURL) {
                $uri = $null
                if (-not [uri]::TryCreate([string]$out.baseURL,[UriKind]::Absolute,[ref]$uri) -or $uri.Scheme -notin @('http','https') -or $uri.UserInfo -or $uri.Query -or $uri.Fragment) { throw 'Preset URLs must be HTTP(S) without credentials, query or fragment. Review them explicitly.' }
            }
            # Definitions cannot smuggle headers/body/API keys/commands into a no-secret preset.
            if ($out.models -is [Collections.IDictionary]) {
                # 'modelID' is what actually goes on the wire (see Copy-OcModelDefinition and
                # Invoke-OcOpenAiChat). Exporting only the local alias 'id' silently turned a
                # model back into its nickname on import, so a coding alias reached the
                # provider as a non-existent model. Both aliases are kept: the map key is the
                # local id and 'modelID' stays the real request id.
                $models = @{}; foreach ($name in (Get-OcDictionaryKeys -Dictionary $out.models)) { $def = $out.models[$name]; $m = @{}; if ($def -is [Collections.IDictionary]) { foreach ($key in @('id','modelID','name','context','output','tools','vision','reasoning')) { if ($def.Contains($key)) { $m[$key] = $def[$key] } } }; $models[$name] = $m }; $out.models = $models
            }
            $providers[$id] = $out
        }
        $clean.providers = $providers
    }
    $serialized = ConvertTo-OcJson -InputObject $clean
    if ($Raw.providers) { foreach ($provider in (Get-OcDictionaryValues -Dictionary $Raw.providers)) {
        $key = Get-OcProviderApiKey -Provider $provider
        if ($key -and $serialized.Contains([string]$key)) { throw 'A credential appears in a selected preset value; remove it before exporting/importing.' }
    } }
    return $clean
}
function Export-OcTeamPreset {
    param([string]$Path)
    $preset = ConvertTo-OcTeamPreset -Raw (Get-OcConfig)
    $target = Resolve-OcProductPath -Path $Path
    Assert-OcWritesAllowed -Action 'export a preset into the workspace' -ReadOnly ([bool]$script:PermissionOptions.ReadOnly) | Out-Null
    $relative = Format-OcPath -Path $target -Root (Get-OcProjectRoot)
    if ((Get-OcPermissionDecision -Action 'edit' -Resource $relative) -eq 'deny') { throw 'Preset export is denied by file policy.' }
    Write-OcTextFileAtomic -Path $target -Text (ConvertTo-OcJson -InputObject $preset -Pretty) -Encoding ([Text.UTF8Encoding]::new($false)) -HasBom $false
    return @{ kind = 'preset'; action = 'export'; path = $target; note = 'No keys, plugins, MCP, script hooks or trust grants are exported. Model definitions keep their wire modelID, but provider authentication other than apiKeyEnv is not carried, so a provider that relies on CLI auth or an inline key does not round trip. Review endpoint/model names before sharing.' }
}
function Import-OcTeamPreset {
    param([string]$Path,[switch]$Apply)
    $file = Get-OcProductFileState -Path $Path -Content
    $preset = ConvertTo-OcTeamPreset -Raw (ConvertFrom-OcJsonc -Text $file.text)
    if ($preset.providers) { foreach ($p in (Get-OcDictionaryValues -Dictionary $preset.providers)) { if ($p.baseURL -and [string]$p.baseURL -notmatch '^https?://') { throw 'Preset endpoints must be HTTP(S).' } } }
    if (-not $Apply) { return @{ kind = 'preset-preview'; configuration = $preset; note = 'No configuration changed. Review the endpoints/model names and repeat /preset import <path> --apply only if you trust the source.' } }
    Save-OcUserConfig -Patch $preset | Out-Null
    return @{ kind = 'preset'; action = 'import'; note = 'Only no-secret model/UI fields were imported. No executable extensions or project trust were granted. Restart/reload config to use it.' }
}

function Assert-OcIndexFitsArtifactLimit {
    # The 8 MiB artifact limit applies to the *serialized* object, which is much larger than the text
    # it holds: every chunk adds a JSON envelope, and escaping and pretty-printed indentation add
    # more on top. Checking only the 10 MiB text cap let a build run to the end and only then be
    # refused by Save-OcProductObject. This measures the real size through the same serialization the
    # save uses, so the refusal is exact; it runs during the build as well as before the save, so it
    # normally happens early rather than after all the work.
    param($Index, [long]$TextBytes = 0)

    $serialized = [Text.Encoding]::UTF8.GetByteCount((ConvertTo-OcJson -InputObject $Index -Pretty) + "`n")
    if ($serialized -gt (8MB - 65536)) {
        throw ('The index would serialize to more than the 8 MiB artifact limit (already ' + [Math]::Round($serialized / 1MB, 1) + ' MiB after ' + [Math]::Round($TextBytes / 1MB, 1) + ' MiB of text); index a smaller root or fewer files.')
    }
}

function Build-OcDocumentIndex {
    param([string]$Path = '.')
    $root = Resolve-OcProductPath -Path $Path
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw 'Index root must be a directory.' }
    $files = @(Get-OcProductTextFiles -Root $root -Extensions @('.md','.txt','.csv','.json','.jsonc'))
    if ($files.Count -gt 200) { throw 'Index supports at most 200 candidate files; select a smaller root.' }
    $items = @(); $bytes = 0; $skipped = 0; $partial = @(); $totalLines = 0; $indexedLines = 0
    # The first exact measurement runs once 4 MiB of text is in, and after that every 1 MiB of
    # growth, so a build that passes the artifact limit is refused within a megabyte of crossing it
    # rather than after all the work. A near-cap build pays for a handful of measurements at most
    # (a small measured overhead is around 115 bytes per chunk on top of the text).
    $checkAtBytes = 4194304
    foreach ($f in $files) {
        try { $state = Get-OcProductFileState -Path $f.FullName -Content } catch { $skipped++; continue }
        $bytes += [Text.Encoding]::UTF8.GetByteCount($state.text); if ($bytes -gt 10MB) { throw 'Index text exceeds 10 MiB.' }
        $lines = @($state.text -split "`n"); $count = [Math]::Min($lines.Count,3000)
        $totalLines += $lines.Count; $indexedLines += $count
        # Only the first 3000 lines of a file are indexed. Recording that here keeps the
        # report honest: an empty search hit must not read as "the document does not have it".
        if ($count -lt $lines.Count) { $partial += $state.relative }
        for ($i=0;$i -lt $count;$i+=40) {
            $end = [Math]::Min($i+39,$count-1)
            $items += @{ path = $state.relative; hash = $state.hash; start = $i+1; end = $end+1; text = ($lines[$i..$end] -join "`n") }
            if ($bytes -gt $checkAtBytes) {
                $checkAtBytes += 1048576
                [void](Assert-OcIndexFitsArtifactLimit -TextBytes $bytes -Index @{
                        version = 1; kind = 'index'; id = 'local'; projectHash = (Get-OcProjectHash -Path (Get-OcProjectRoot)); createdAt = (Get-OcNowIso)
                        items = $items; skipped = $skipped; totalLines = $totalLines; indexedLines = $indexedLines; partialFiles = $partial; truncated = [bool]$partial.Count; note = ''
                    })
            }
        }
    }
    $partial = @($partial | Sort-Object -Unique)
    $note = 'Explicit text-only lexical index, 200 files/10 MiB, up to 3000 lines per file; no embedding/network/background watcher.'
    if ($partial.Count) { $note += ' Partial coverage for ' + $partial.Count + ' file(s) longer than 3000 lines; read/grep those tails directly.' }
    $obj = @{ version = 1; kind = 'index'; id = 'local'; projectHash = Get-OcProjectHash -Path (Get-OcProjectRoot); createdAt = Get-OcNowIso; items = $items; skipped = $skipped; totalLines = $totalLines; indexedLines = $indexedLines; partialFiles = $partial; truncated = [bool]$partial.Count; note = $note }
    # One last check before the save, so a build that grew past the limit between two measurement
    # points is still refused here instead of by Save-OcProductObject's own message.
    [void](Assert-OcIndexFitsArtifactLimit -TextBytes $bytes -Index $obj)
    Save-OcProductObject -Kind 'indices' -Object $obj | Out-Null
    return @{ kind = 'index'; chunks = $items.Count; skipped = $skipped; root = $root; totalLines = $totalLines; indexedLines = $indexedLines; partialFiles = $partial; truncated = [bool]$partial.Count; note = $note }
}
function Search-OcDocumentIndex {
    param([string]$Query,[int]$Limit = 8)
    if ([string]::IsNullOrWhiteSpace($Query) -or $Query.Length -gt 500) { throw 'A bounded query is required.' }
    $index = Read-OcProductObject -Kind 'indices' -Id 'local'; $terms = @([regex]::Matches($Query.ToLowerInvariant(),'[\p{L}\p{N}_-]+') | ForEach-Object { $_.Value } | Select-Object -First 12)
    $results = @(); $states = @{}
    foreach ($chunk in @($index.items)) {
        $key = [string]$chunk.path
        if (-not $states.ContainsKey($key)) { try { $states[$key] = Get-OcProductFileState -Path $key } catch { $states[$key] = $null } }
        $state = $states[$key]; if (-not $state -or $state.hash -ne $chunk.hash) { continue }
        $score=0; foreach ($term in $terms) { if ([string]$chunk.text -match [regex]::Escape($term)) { $score++ }; if ($key.ToLowerInvariant().Contains($term)) { $score+=2 } }
        if ($score -gt 0) { $results += @{ path = $key; start = $chunk.start; end = $chunk.end; score = $score; hash = $state.hash; text = $chunk.text } }
    }
    $partialFiles = @($index.partialFiles)
    $note = 'Local lexical evidence only; changed or newly disallowed files omitted. Rebuild stale index explicitly.'
    if ($partialFiles.Count) { $note += ' The index only covers the first 3000 lines of: ' + ((@($partialFiles | Select-Object -First 10)) -join ', ') + '. Use read/grep for the rest of those files.' }
    return @{ kind = 'document-results'; query = Protect-OcDiagnosticText -Text $Query; results = @($results | Sort-Object -Property @{ Expression = { [int]$_.score } } -Descending | Select-Object -First ([Math]::Max(1,[Math]::Min($Limit,20)))); truncated = [bool]($partialFiles.Count); partialFiles = $partialFiles; note = $note }
}

function Format-OcProductReport {
    param($Report)
    if ($Report.kind -eq 'proposal') {
        $lines = @(('### Proposal `' + $Report.id + '`'), '', 'No workspace file was written. Apply explicitly after review.')
        foreach ($entry in @($Report.entries)) { $lines += ''; $lines += ('#### ' + (Protect-OcDiagnosticText -Text $entry.path)); $lines += '```diff'; $lines += $entry.preview; $lines += '```' }
        return ($lines -join "`n")
    }
        $fence = '```'
    return ('### ' + $Report.kind + "`n`n" + $fence + "json`n" + (ConvertTo-OcJson -InputObject $Report -Pretty) + "`n" + $fence)
}

function Invoke-OcProductCommand {
    param([string]$Name,[string]$Arguments = '',[bool]$ReadOnly = $false,$BudgetLedger = $null)
    $value = $Arguments.Trim(); if ($value.Length -ge 2 -and $value[0] -eq '"' -and $value[$value.Length-1] -eq '"') { $value = $value.Substring(1,$value.Length-2) }
    switch ($Name.TrimStart('/')) {
        'why' { $parts=$value -split '\s+',2; if(-not $parts[0]){throw 'Usage: /why <tool> <resource>'}; return Get-OcWhyReport -ToolName $parts[0] -Resource $(if($parts.Count -gt 1){$parts[1]}else{'.'}) }
        'propose' { $file=Get-OcProductFileState -Path $value -Content; $raw=ConvertFrom-OcJsonc -Text $file.text; return New-OcFileProposal -Edits $raw.edits -Title $raw.title }
        'proposals' { return @{kind='proposals'; items=@(Get-ChildItem -LiteralPath (Get-OcProductStore 'proposals') -Filter '*.json' -File | Select-Object -First 50 | ForEach-Object { $o=Read-OcJsonFile $_.FullName; @{id=$o.id;title=$o.title;status=$o.status} })} }
        'apply' { return Invoke-OcApplyProposal -Id $value -ReadOnly $ReadOnly }
        'verify' { if($value -match '^recipe:([\w-]+)\s+--run$'){return Invoke-OcProjectVerification -Recipe $Matches[1] -Run -ReadOnly $ReadOnly}; return Invoke-OcProjectVerification -Path $(if($value){$value}else{'.'}) }
        'deliver' { return New-OcDeliveryReport }
        'checkpoint' { if($value -match '^restore\s+(.+)$'){return Restore-OcCheckpoint -Id $Matches[1] -ReadOnly $ReadOnly}; return New-OcCheckpoint -Name $(if($value){$value}else{'Checkpoint'}) }
        'budget' { if(-not $value){return Get-OcTaskBudget -Ledger $BudgetLedger};if($value -eq 'reset'){return Set-OcTaskBudget -Reset};if($value -match '^(\d+)\s+(\d+)\s+(\d+)$'){return Set-OcTaskBudget -Requests ([int]$Matches[1]) -Tools ([int]$Matches[2]) -Tokens ([int]$Matches[3])};throw 'Usage: /budget [requests tools reportedTokens | reset]' }
        'preset' { $parts=$value -split '\s+',2;if($parts.Count -ne 2){throw 'Usage: /preset import|export <project-file.json>'};if($parts[0]-eq'export'){Assert-OcWritesAllowed -ReadOnly $ReadOnly | Out-Null;return Export-OcTeamPreset -Path $parts[1].Trim().Trim([char]34)};if($parts[0]-eq'import'){$apply=$parts[1] -match '\s+--apply$';$file=$parts[1] -replace '\s+--apply$','';return Import-OcTeamPreset -Path $file.Trim().Trim([char]34) -Apply:$apply};throw 'Unknown preset action.' }
        'compat' { return Get-OcCompatibilityReport -Path $value }
        'index' { return Build-OcDocumentIndex -Path $(if($value){$value}else{'.'}) }
        'finddoc' { return Search-OcDocumentIndex -Query $value }
        'knowledge' { $script:CurrentAgent='topt-docs';$script:Session.agent='topt-docs';Save-OcSession;return @{kind='knowledge';note='Native read/list/glob/grep only. Ask a question next; cite actual file/line evidence. Not an OS sandbox or complete PDF/Office engine.'} }
        default { throw 'Unknown product command.' }
    }
}
