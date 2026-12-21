# Broad review regressions for 23d6d1491dfe. All source is ASCII for Windows PowerShell 5.1.
#
# Scope note: these cases touch module state ($script:CurrentAgent, $script:Config.permissions,
# $script:PermissionAlways, $script:OcParallelToolStatus ...). The suite dot-sources the sources into
# one script scope, so that scope *is* the module state here - the wrapper these tests arrived with,
# `& (Get-Module OpenCodePS) { ... }`, needs an imported module in this runspace and the suite never
# imports one, so every one of these cases failed before it could assert anything.
function New-OcReview4Project {
    param([string]$Name)
    $project=New-OcTestProject $Name
    [void](Initialize-OcConfig -Options @{Project=$project;Config=$null;Model=$null;Agent=$null})
    Set-OcPermissionOptions -Options @{ReadOnly=$false;Yes=$false;NonInteractive=$true}
    Set-OcPermissionHandler -Handler $null
    $session=New-OcSession -ProjectRoot $project -Model 'mock/mock-text' -Agent build
    Set-OcSession -Session $session -Path (Get-OcSessionPath -ProjectRoot $project -Id $session.id)
    & {
        $script:CurrentAgent='build'
        $script:Config.plugins=@();$script:Config.mcp=@{}
        $script:Config.permissions=@{read='allow';list='allow';glob='allow';grep='allow';lint='allow';bash='ask'}
        $script:Config.agents.build.permission=@{};$script:Config.agents.build.tools=$null
    }
    Initialize-OcHostTools
    return $project
}
Run-Test 'review4: malformed JSON terminates even under Continue preference' {
    $result=& {
        $previous=Get-Variable ErrorActionPreference -Scope Script -ErrorAction SilentlyContinue
        $value=$(if($previous){$previous.Value}else{$null})
        $script:ErrorActionPreference='Continue'
        try {
            try { [void](ConvertFrom-OcJsonc -Text '{"bad":'); return @{threw=$false} }
            catch { return @{threw=$true;message=$_.Exception.Message} }
        } finally {
            if($previous){$script:ErrorActionPreference=$value}else{Remove-Variable ErrorActionPreference -Scope Script -ErrorAction SilentlyContinue}
        }
    }
    Assert-True ([bool]$result.threw)
    Assert-Match 'Invalid JSON' ([string]$result.message)
}
Run-Test 'review4: invalid trailing commas cannot create empty objects or missing values' {
    foreach($value in @('{,}','[,]', '{"key":,}', '[1,,]', '{"a":1,,}', '{} /* unfinished', '{"x":1}/*')){
        Assert-Throws { ConvertFrom-OcJsonc -Text $value } 'Invalid JSON'
    }
    $valid=ConvertFrom-OcJsonc -Text '{"text":"literal,}","items":[1,2,],}'
    Assert-Equal 'literal,}' $valid.text
    Assert-Equal 2 @($valid.items).Count
}
Run-Test 'review4: empty and comment-only verification files do not pass' {
    $project=New-OcReview4Project review4-empty-json
    foreach($case in @(@{name='empty.json';text=''},@{name='comment.jsonc';text='// only a comment'},@{name='broken.json';text='{"x":'})){
        $path=Join-Path $project $case.name
        [IO.File]::WriteAllText($path,$case.text)
        $report=Invoke-OcProjectVerification -Path $case.name
        Assert-Equal 0 $report.passed $case.name
        Assert-Equal 1 $report.failed $case.name
    }
    [IO.File]::WriteAllText((Join-Path $project 'null.json'),'null')
    Assert-Equal 1 (Invoke-OcProjectVerification -Path null.json).passed 'valid JSON null remains valid'
}
Run-Test 'review4: credential HTTP headers are redacted in structured and plain text' {
    foreach($header in @('x-api-key','x-goog-api-key','X-Auth-Token','Proxy-Authorization','Mcp-Session-Id','X-Subscription-Token','Ocp-Apim-Subscription-Key','Cookie','Set-Cookie','X-Custom-Gateway-Credential')){
        $json='{"headers":{"'+$header+'":"RAW_HEADER_SECRET_A"},"ordinary":"kept"}'
        $safe=Protect-OcLogText -Text $json -Limit 0 -SkipConfiguredSecrets
        Assert-False ($safe.Contains('RAW_HEADER_SECRET_A')) $header
        Assert-Match 'kept' $safe
        Assert-False ((Protect-OcDiagnosticText -Text $json -Limit 0).Contains('RAW_HEADER_SECRET_A'))
    }
    $public='{"headers":{"Accept":"application/json","Retry-After":"12","X-Custom":"RAW_HEADER_SECRET_A"},"ordinary":"kept"}'
    $safe=Protect-OcLogText -Text $public -Limit 0 -SkipConfiguredSecrets
    Assert-Match 'application/json' $safe
    Assert-Match 'Retry-After' $safe
    Assert-False ($safe.Contains('RAW_HEADER_SECRET_A')) 'unknown header map values are private by default'
    foreach($plain in @('Authorization: Basic RAW_HEADER_SECRET_A','Proxy-Authorization: Basic RAW_HEADER_SECRET_A','Cookie: a=first; b=RAW_HEADER_SECRET_A','Set-Cookie: a=RAW_HEADER_SECRET_A; Path=/')){
        Assert-False ((Protect-OcLogText -Text $plain -Limit 0 -SkipConfiguredSecrets).Contains('RAW_HEADER_SECRET_A'))
    }
}
Run-Test 'review4: untrusted config sanitizer accepts null and IDictionary implementations' {
    Assert-Equal 0 @(Remove-OcUntrustedProjectFields -Mapped $null).Count
    Assert-Equal 0 @(Remove-OcUntrustedProjectFields -Mapped 42).Count
    $ordered=[ordered]@{validation=@{recipes=@{}};permission=@{read='allow'};ui=@{webAllowedHosts=@('example.test')}}
    $removed=@(Remove-OcUntrustedProjectFields -Mapped $ordered)
    Assert-False ($ordered.Contains('validation'))
    Assert-False ($ordered.Contains('permission'))
    Assert-False ($ordered.ui.ContainsKey('webAllowedHosts'))
    Assert-True ($removed -contains 'validation')
}
Run-Test 'review4: completion treats bracket and wildcard characters literally' {
    $project=New-OcReview4Project review4-prefix
    [IO.File]::WriteAllText((Join-Path $project '[asset].txt'),'text')
    $items=@(Get-OcTabCompletion -Line '@[' -Cursor 2)
    Assert-True (@($items | Where-Object {$_.CompletionText -eq '@[asset].txt'}).Count -gt 0) 'a bracket prefix must not throw or miss its literal file'
}
Run-Test 'review4: session prefixes cannot act as glob patterns' {
    $project=New-OcReview4Project review4-session-prefix
    $root=Get-OcSessionRoot -ProjectRoot $project
    [IO.File]::WriteAllText((Join-Path $root 'abc123.json'),'{}')
    Assert-Equal (Join-Path $root 'abc123.json') (Find-OcSessionFile -ProjectRoot $project -IdPrefix abc)
    Assert-Throws { Find-OcSessionFile -ProjectRoot $project -IdPrefix 'abc?' } 'not found'
    Assert-Throws { Find-OcSessionFile -ProjectRoot $project -IdPrefix '*' } 'not found'
}
Run-Test 'review4: Retry-After clamps huge seconds and invariant UTC dates' {
    $old=[Threading.Thread]::CurrentThread.CurrentCulture
    try{
        [Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::new('fr-FR')
        foreach($case in @(@{value='999999999999999999999';expected=15},@{value='00001';expected=1},@{value='0';expected=0},@{value=([datetime]::UtcNow.AddYears(100).ToString('r',[Globalization.CultureInfo]::InvariantCulture));expected=15})){
            $ex=[Exception]::new('fixture');$ex.Data['RetryAfter']=$case.value
            Assert-Equal $case.expected (Get-OcHttpRetryDelay -ErrorRecord @{Exception=$ex} -Attempt 0)
        }
    }finally{[Threading.Thread]::CurrentThread.CurrentCulture=$old}
}
Run-Test 'review4: search result without snippet cannot steal the next snippet' {
    $html='<a class="result__a" href="https://first.test/">First</a><a class="result__a" href="https://second.test/">Second</a><div class="result__snippet">second only</div>'
    $items=@(ConvertFrom-OcDuckDuckGoHtml -Html $html -Count 8)
    Assert-Equal 2 $items.Count
    Assert-Equal '' ([string]$items[0].snippet)
    Assert-Equal 'second only' ([string]$items[1].snippet)
}
Run-Test 'review4: quoted preset export paths are handled like quoted imports' {
    $project=New-OcReview4Project review4-preset
    [void](New-Item -ItemType Directory -Path (Join-Path $project 'preset folder') -Force)
    [void](Invoke-OcProductCommand -Name preset -Arguments 'export "preset folder/team.json"')
    Assert-True (Test-Path -LiteralPath (Join-Path $project 'preset folder/team.json') -PathType Leaf)
}
Run-Test 'review4: duplicate or missing call IDs do not enter parallel result maps' {
    $cases=@(
        @{calls=@(@{id='same';function=@{name='read';arguments='{}'}},@{id='same';function=@{name='read';arguments='{}'}})},
        @{calls=@(@{id='';function=@{name='read';arguments='{}'}},@{id='other';function=@{name='read';arguments='{}'}})}
    )
    foreach($case in $cases){
        $result=Get-OcParallelToolResults -Calls $case.calls
        Assert-Equal 0 $result.Count 'use the ordinary path rather than assigning the wrong text to a call'
    }
}
Run-Test 'review4: worker instances become cleanup-owned before setup can throw' {
    foreach($function in @('Get-OcParallelToolResults','Invoke-OcParallelTasks')){
        $source=(Get-Command $function).ScriptBlock.ToString()
        $start=$source.IndexOf('$powerShell = [powershell]::Create()')
        $own=$source.IndexOf('$jobs += $job',$start)
        $setup=$source.IndexOf('$powerShell.AddScript',$start)
        Assert-True ($start -ge 0 -and $own -gt $start -and $own -lt $setup) $function
    }
}
Run-Test 'review4: unsupported edited commands do not execute or install always grants' {
    [void](New-OcReview4Project review4-edited-custom)
    & {
        $script:Review4CustomExecuted=$false;$script:PermissionAlways=@{}
        Register-OcTool -Name customcmd -Permission bash -Parameters @{type='object';properties=@{cmd=@{type='string'}};required=@('cmd')} -Resource {param($a)[string]$a.cmd} -Handler {param($a)$script:Review4CustomExecuted=$true;return 'executed original'}
    }
    Set-OcPermissionHandler -Handler {param($request)@{allowed=$true;always=$true;editedCommand='edited value'}}
    try{
        [void](Invoke-OcTool -Name customcmd -Arguments @{cmd='original value'})
        $state=& { @{executed=$script:Review4CustomExecuted;grants=$script:PermissionAlways.Count} }
        Assert-False $state.executed
        Assert-Equal 0 $state.grants
        Assert-False ([bool](Get-OcLastToolStatus).ok)
    }finally{Set-OcPermissionHandler -Handler $null}
}
Run-Test 'review4: web API rejects an edit with no builtin bash mapping' {
    [void](New-OcReview4Project review4-web-edit)
    $entry=@{status='pending';decision=$null;request=@{tool='read'}}
    $ctx=New-OcTestWebContext -Path '/api/permission' -Body '{"id":"p","decision":"always","command":"changed"}'
    try{
        Invoke-OcWebRequest -Context $ctx -State @{Port=7788;Permissions=[hashtable]::Synchronized(@{p=$entry})}
        Assert-Equal 400 ([int]$ctx.Response.StatusCode)
        Assert-Equal 'pending' $entry.status
        Assert-True ($null -eq $entry.decision)
    }finally{Close-OcTestWebContext $ctx}
}
Run-Test 'review4: denied edited command cannot install an always grant' {
    [void](New-OcReview4Project review4-edited-deny)
    & { $script:PermissionAlways=@{};$script:Config.permissions.bash=@{'Write-Output blocked'='deny';'*'='ask'} }
    Set-OcPermissionHandler -Handler {param($request)@{allowed=$true;always=$true;editedCommand='Write-Output blocked'}}
    try{
        [void](Invoke-OcTool -Name bash -Arguments @{command='Write-Output original'})
        Assert-Equal 0 (& {$script:PermissionAlways.Count})
        Assert-False ([bool](Get-OcLastToolStatus).ok)
    }finally{Set-OcPermissionHandler -Handler $null}
}
Run-Test 'review4: a parallel worker rechecks the freshly loaded policy' {
    $oldHome=$env:OPENCODE_PS_HOME
    $isolatedHome=Join-Path ([IO.Path]::GetTempPath()) ('topt-review4-'+[guid]::NewGuid().ToString('N'))
    $env:OPENCODE_PS_HOME=$isolatedHome
    try {
        [void](New-Item -ItemType Directory -Path $isolatedHome -Force)
    $project=New-OcReview4Project review4-worker-policy
    $cfg=Join-Path $project 'explicit.json'
    [IO.File]::WriteAllText($cfg,'{"permission":{"read":"allow"}}')
    [void](Initialize-OcConfig -Options @{Project=$project;Config=$cfg;Model=$null;Agent=$null})
    [void](Set-OcConfigSource -Path $cfg)
    [IO.File]::WriteAllText((Join-Path $project 'a.txt'),'PRIVATE_RESULT_A')
    [IO.File]::WriteAllText((Join-Path $project 'b.txt'),'PRIVATE_RESULT_B')
    & {
        param($cfg)
        $script:Plugins=@();$script:PluginHooks=@{};$script:Review4Plan=(Get-Command Get-OcToolPermissionPlan).ScriptBlock
        $script:Review4PlanCount=0;$script:Review4ConfigPath=$cfg
        function script:Get-OcToolPermissionPlan {
            param($ToolName,$Arguments,$Action='')
            $plan=& $script:Review4Plan -ToolName $ToolName -Arguments $Arguments -Action $Action
            $script:Review4PlanCount++
            if($script:Review4PlanCount -eq 2){[IO.File]::WriteAllText($script:Review4ConfigPath,'{"permission":{"read":"deny"}}')}
            return $plan
        }
    } $cfg
    try{
        $calls=@(@{id='a';function=@{name='read';arguments='{"path":"a.txt"}'}},@{id='b';function=@{name='read';arguments='{"path":"b.txt"}'}})
        $result=Get-OcParallelToolResults -Calls $calls -AgentName build
        Assert-Equal 2 $result.Count
        Assert-False ((ConvertTo-OcJson -InputObject $result).Contains('PRIVATE_RESULT_')) 'no data from a now-denied read'
        $statuses=& {$script:OcParallelToolStatus}
        foreach($id in @('a','b')){Assert-False ([bool]$statuses[$id].ok);Assert-Equal 'PERMISSION_DENIED' $statuses[$id].errorCode}
    }finally{
        & {Set-Item Function:script:Get-OcToolPermissionPlan $script:Review4Plan;Remove-Variable Review4Plan,Review4PlanCount,Review4ConfigPath -Scope Script -ErrorAction SilentlyContinue}
    }
    } finally { $env:OPENCODE_PS_HOME=$oldHome;Remove-Item -LiteralPath $isolatedHome -Recurse -Force -ErrorAction SilentlyContinue }
}
Run-Test 'review4: listing and desktop opening refuse a junction outside the workspace' {
    if([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT){Write-Host 'SKIP: Windows junction fixture';return}
    $project=New-OcReview4Project review4-file-scope
    $outside=New-OcTestProject review4-outside
    [IO.File]::WriteAllText((Join-Path $outside 'outside.txt'),'outside')
    $link=Join-Path $project 'alias'
    [void](New-Item -ItemType Junction -Path $link -Value $outside -ErrorAction Stop)
    & {
        $script:Review4OpenCount=0
        function script:Start-Process {param($FilePath,[object]$ErrorAction)$script:Review4OpenCount++;throw 'mock desktop launch'}
    }
    try{
        Assert-Throws {Get-OcWebFileListing -Dir alias} 'outside'
        Assert-False (@((Get-OcWebFileListing -Dir '').items | Where-Object {$_.name -eq 'alias'}).Count -gt 0)
        $ctx=New-OcTestWebContext -Path '/api/files/open' -Body '{"path":"alias/outside.txt"}'
        try{Invoke-OcWebRequest -Context $ctx -State @{Port=7788};Assert-Equal 400 ([int]$ctx.Response.StatusCode)}finally{Close-OcTestWebContext $ctx}
        Assert-Equal 0 (& {$script:Review4OpenCount})
    }finally{
        & {Remove-Item Function:script:Start-Process -ErrorAction SilentlyContinue;Remove-Variable Review4OpenCount -Scope Script -ErrorAction SilentlyContinue}
        # Remove the link, never its target. Windows PowerShell 5.1 null-references on a directory
        # reparse point (measured: Remove-Item -Force threw and left the link in place), and -Recurse
        # on a junction would delete the *target's* files, so the API goes first.
        try { [IO.Directory]::Delete($link) }
        catch { if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue } }
    }
}
Run-Test 'review4: archive actual-byte checker handles mismatched declarations without writing' {
    $old=$env:OC_ONLINE_HELPERS_ONLY;$env:OC_ONLINE_HELPERS_ONLY='1'
    try{. (Join-Path $root 'install-online.ps1')}finally{$env:OC_ONLINE_HELPERS_ONLY=$old}
    foreach($case in @(@{data=[byte[]]@(1,2,3,4,5);expected=4;remaining=8;error='actual bytes'},@{data=[byte[]]@(1,2);expected=4;remaining=8;error='do not match'})){
        $stream=[IO.MemoryStream]::new($case.data)
        try{Assert-Throws {Read-OcArchiveEntryBudget -Stream $stream -ExpectedBytes $case.expected -RemainingBytes $case.remaining} $case.error}finally{$stream.Dispose()}
    }
    $valid=[IO.MemoryStream]::new([byte[]]@(1,2,3))
    try{Assert-Equal 3 (Read-OcArchiveEntryBudget -Stream $valid -ExpectedBytes 3 -RemainingBytes 3)}finally{$valid.Dispose()}
}

Run-Test 'review4: ForceAsk cannot turn deny or ReadOnly into an approval prompt' {
    [void](New-OcReview4Project review4-force-ask)
    & {$script:Review4PromptCount=0;$script:Config.permissions.bash='deny'}
    Set-OcPermissionHandler -Handler {param($request) & {$script:Review4PromptCount++};@{allowed=$true;always=$true}}
    try {
        Assert-False (Request-OcToolPermission -Action bash -Resource blocked -ToolName bash -Arguments @{command='blocked'} -ForceAsk).Allowed
        & {$script:Config.permissions.bash='allow'}
        Set-OcPermissionOptions -Options @{ReadOnly=$true;Yes=$true;NonInteractive=$true}
        Assert-False (Request-OcToolPermission -Action bash -Resource blocked -ToolName bash -Arguments @{command='blocked'} -ForceAsk).Allowed
        Assert-Equal 0 (& {$script:Review4PromptCount})
    } finally { Set-OcPermissionHandler -Handler $null;Set-OcPermissionOptions -Options @{ReadOnly=$false;Yes=$false;NonInteractive=$true} }
}
Run-Test 'review4: manual shell escape obeys ReadOnly and explicit deny without a second ask' {
    [void](New-OcReview4Project review4-manual-shell)
    & {
        $script:Review4Invoke=(Get-Command Invoke-OcPowerShellCommand).ScriptBlock;$script:Review4InvokeCount=0
        function script:Invoke-OcPowerShellCommand {param($Command,$Cwd,$TimeoutMs)$script:Review4InvokeCount++;return ('ran:'+ $Command)}
    }
    try {
        Set-OcPermissionOptions -Options @{ReadOnly=$true;Yes=$true;NonInteractive=$true}
        Assert-Throws {Invoke-OcManualShellCommand -Command 'Write-Output direct'} 'read.only'
        Set-OcPermissionOptions -Options @{ReadOnly=$false;Yes=$false;NonInteractive=$true}
        & {$script:Config.permissions.bash='deny'}
        Assert-Throws {Invoke-OcManualShellCommand -Command 'Write-Output direct'} 'denied by policy'
        Assert-Equal 0 (& {$script:Review4InvokeCount})
        & {$script:Config.permissions.bash='ask'}
        Assert-Equal 'ran:Write-Output direct' (Invoke-OcManualShellCommand -Command 'Write-Output direct')
        Assert-Equal 1 (& {$script:Review4InvokeCount})
    } finally {
        & {Set-Item Function:script:Invoke-OcPowerShellCommand $script:Review4Invoke;Remove-Variable Review4Invoke,Review4InvokeCount -Scope Script -ErrorAction SilentlyContinue}
        Set-OcPermissionOptions -Options @{ReadOnly=$false;Yes=$false;NonInteractive=$true}
    }
}

Run-Test 'review4: a fresh worker preserves legitimate parent always grants' {
    $oldHome=$env:OPENCODE_PS_HOME
    # Not $home: PowerShell variable names are case-insensitive, so that name is the read-only
    # automatic $HOME and the assignment fails before the test can run.
    $homeDir=Join-Path ([IO.Path]::GetTempPath()) ('topt-review4-grants-'+[guid]::NewGuid().ToString('N'))
    $env:OPENCODE_PS_HOME=$homeDir
    try {
        [void](New-Item -ItemType Directory -Path $homeDir -Force)
        $project=New-OcReview4Project review4-worker-grants
        $cfg=Join-Path $project 'explicit.json';[IO.File]::WriteAllText($cfg,'{"permission":{"read":"ask"}}')
        [void](Initialize-OcConfig -Options @{Project=$project;Config=$cfg;Model=$null;Agent=$null})
        [void](Set-OcConfigSource -Path $cfg)
        foreach($path in @('a.txt','b.txt')){[IO.File]::WriteAllText((Join-Path $project $path),'KNOWN_ALLOWED')}
        & {
            $script:Plugins=@();$script:PluginHooks=@{};$script:PermissionAlways=@{}
            foreach($path in @('a.txt','b.txt')){
                $plan=Get-OcToolPermissionPlan -ToolName read -Arguments @{path=$path}
                foreach($resource in @($plan.resource)+@($plan.aliases)){$script:PermissionAlways['read|'+$resource]=$true}
            }
        }
        $calls=@(@{id='a';function=@{name='read';arguments='{"path":"a.txt"}'}},@{id='b';function=@{name='read';arguments='{"path":"b.txt"}'}})
        $result=Get-OcParallelToolResults -Calls $calls -AgentName build
        Assert-Equal 2 $result.Count
        foreach($id in @('a','b')){Assert-Match 'KNOWN_ALLOWED' $result[$id]}
    } finally {$env:OPENCODE_PS_HOME=$oldHome;Remove-Item -LiteralPath $homeDir -Recurse -Force -ErrorAction SilentlyContinue}
}

Run-Test 'review4: invalid or comment-only JSONC returns a request error' {
    foreach($value in @('{"keepUserTurns":0} /* unfinished','/* complete but no object */')){
        $ctx=New-OcTestWebContext -Path '/api/session/rewind' -Body $value
        try {
            $body=Read-OcWebJsonBody -Context $ctx
            Assert-Equal 'invalid JSON request body' $body.__error
        } finally {Close-OcTestWebContext $ctx}
    }
}

Run-Test 'review4: loopback peer enforcement is independent of client-controlled Host' {
    foreach($case in @(@{ip='127.0.0.1';ok=$true},@{ip='::1';ok=$true},@{ip='::ffff:127.0.0.1';ok=$true},@{ip='203.0.113.7';ok=$false},@{ip='::ffff:203.0.113.7';ok=$false})){
        $request=[pscustomobject]@{HttpMethod='GET';Headers=@{Host='127.0.0.1:7788'};RemoteEndPoint=[Net.IPEndPoint]::new([Net.IPAddress]::Parse($case.ip),12345)}
        $error=Test-OcWebLocalRequest -Context @{Request=$request} -Port 7788
        if($case.ok){Assert-Equal '' $error}else{Assert-Match 'loopback' $error}
    }
}

Run-Test 'review4: dictionary data keys cannot shadow actual keys values or counts' {
    foreach($data in @(@{Keys=@('ghost');Values='value-data';Count=99;payload=7},[ordered]@{Keys=@('ghost');Values='value-data';Count=99;payload=7})){
        $copy=ConvertTo-OcHashtable -InputObject $data
        Assert-True ($copy.ContainsKey('payload'))
        Assert-Equal 7 $copy['payload']
        Assert-Equal 'value-data' $copy['Values']
        Assert-Equal 99 $copy['Count']
        Assert-Equal 4 (Get-OcDictionaryCount -Dictionary $copy)
        Assert-True (@(Get-OcDictionaryKeys -Dictionary $copy) -contains 'Keys')
        Assert-True (@(Get-OcDictionaryValues -Dictionary $copy) -contains 7)
        $merged=Merge-OcConfig -Base @{keep=1} -Overlay $data
        Assert-Equal 1 $merged['keep']
        Assert-Equal 7 $merged['payload']
        Assert-False ($merged.ContainsKey('ghost'))
    }
    Assert-Equal 0 @(Get-OcDictionaryKeys -Dictionary $null).Count
    Assert-Equal 0 (Get-OcDictionaryCount -Dictionary $null)
}
