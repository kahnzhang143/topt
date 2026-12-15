# Product workflow MVP tests; no external model/runtime dependency.
Run-Test 'product proposal is non-mutating and apply checks stale files' {
    $root=New-OcTestProject 'product-proposal';'before'|Set-Content -LiteralPath (Join-Path $root 'a.txt') -Encoding UTF8
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample'
        $script:PermissionOptions=@{ReadOnly=$false;Yes=$true;NonInteractive=$true};Initialize-OcTools
        $p=New-OcFileProposal -Edits @(@{path='a.txt';content='after'})
        Assert-Match 'before' ([IO.File]::ReadAllText((Join-Path $root 'a.txt')))
        'human change'|Set-Content -LiteralPath (Join-Path $root 'a.txt')
        Assert-Throws {Invoke-OcApplyProposal -Id $p.id} 'conflict'
        Assert-Match 'human change' ([IO.File]::ReadAllText((Join-Path $root 'a.txt')))
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'product apply and checkpoint preserve explicit file scope' {
    $root=New-OcTestProject 'product-apply';'before'|Set-Content -LiteralPath (Join-Path $root 'a.txt') -Encoding UTF8
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample';$script:Session.messages=@(@{role='user';content='change'})
        $script:PermissionOptions=@{ReadOnly=$false;Yes=$true;NonInteractive=$true};Initialize-OcTools
        $p=New-OcFileProposal -Edits @(@{path='a.txt';content='after'})
        Assert-Throws {Invoke-OcApplyProposal -Id $p.id -ReadOnly $true} 'read-only'
        $result=Invoke-OcApplyProposal -Id $p.id;Assert-Equal 'applied' $result.status
        Assert-Equal 'after' ([IO.File]::ReadAllText((Join-Path $root 'a.txt')))
        $cp=New-OcCheckpoint;Assert-Equal 1 @($cp.entries).Count
        $restore=Restore-OcCheckpoint -Id $cp.id;Assert-Equal 'restored' $restore.results[0].status
        Assert-Match 'before' ([IO.File]::ReadAllText((Join-Path $root 'a.txt')))
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'product data workflow rejects outside and sensitive paths' {
    $root=New-OcTestProject 'product-scope'
    try{Initialize-OcConfig -Options @{Project=$root}|Out-Null;Assert-Throws {Resolve-OcProductPath '..\outside.txt'} 'project';Assert-Throws {Resolve-OcProductPath '.env'} 'Sensitive'}
    finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'native verification separates pass fail and skipped' {
    $root=New-OcTestProject 'product-verify';'{"ok":true}'|Set-Content -LiteralPath (Join-Path $root 'ok.json');'{bad'|Set-Content -LiteralPath (Join-Path $root 'bad.json')
    try{Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample';$script:PermissionOptions=@{ReadOnly=$true;Yes=$true};$v=Invoke-OcProjectVerification;Assert-Equal 1 $v.passed;Assert-Equal 1 $v.failed}
    finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'team preset excludes credentials executables and preview does not save' {
    $raw=@{providers=@{p=@{type='openai';baseURL='https://example.invalid/v1';apiKey='PRIVATE-KEY';headers=@{authorization='PRIVATE-HEADER'};models=@{m=@{name='model';headers=@{secret='PRIVATE-MODEL'}}}}};plugins=@('unsafe.ps1');mcp=@{unsafe=@{command='bad'}};ui=@{theme='dark';apiKey='PRIVATE-UI'}}
    $clean=ConvertTo-OcTeamPreset -Raw $raw;$text=ConvertTo-OcJson -InputObject $clean
    Assert-True ($text -notmatch 'PRIVATE-|unsafe|authorization')
    Assert-Throws {ConvertTo-OcTeamPreset -Raw @{providers=@{p=@{baseURL='https://user:pass@example.invalid/v1'}}}} 'URLs'
}
Run-Test 'budget counts are shared and disabled by default' {
    $root=New-OcTestProject 'product-budget'
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample';Initialize-OcProductBudget -Session $script:Session
        Assert-Equal $false (Get-OcTaskBudget).enabled
        Set-OcTaskBudget -Requests 1 -Tools 1 -Tokens 50|Out-Null
        Enter-OcProductBudget -Kind 'request';Assert-Throws {Enter-OcProductBudget -Kind 'request'} 'budget'
        Enter-OcProductBudget -Kind 'tool';Assert-Throws {Enter-OcProductBudget -Kind 'tool'} 'budget'
        Add-OcProductUsage -Usage @{input=0;output=0} -ProviderType 'openai';Assert-Equal 1 (Get-OcTaskBudget).stats.unmeteredResponses
        Set-OcTaskBudget -Reset|Out-Null;Assert-Equal 0 (Get-OcTaskBudget).stats.requests
    }finally{$script:OcProductBudget=$null;Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'local index omits changed files and returns file line evidence' {
    $root=New-OcTestProject 'product-index';'alpha evidence'|Set-Content -LiteralPath (Join-Path $root 'a.md')
    try{Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:PermissionOptions=@{ReadOnly=$true;Yes=$true};Build-OcDocumentIndex|Out-Null;$r=Search-OcDocumentIndex 'alpha';Assert-Equal 1 @($r.results).Count;Assert-Equal 1 $r.results[0].start;'changed'|Set-Content -LiteralPath (Join-Path $root 'a.md');Assert-Equal 0 @(Search-OcDocumentIndex 'alpha').results.Count}
    finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'PowerShell compatibility report parses without executing' {
    $root=New-OcTestProject 'product-compat';'ForEach-Object -Parallel { throw "DO-NOT-RUN" }'|Set-Content -LiteralPath (Join-Path $root 'a.ps1')
    try{Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:PermissionOptions=@{ReadOnly=$true;Yes=$true};$r=Get-OcCompatibilityReport 'a.ps1';Assert-True (@($r.findings).Count -gt 0)}
    finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'knowledge agent cannot expose write bash or MCP tools' {
    $root=New-OcTestProject 'product-knowledge'
    try{Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample';Initialize-OcTools;Invoke-OcProductCommand -Name knowledge|Out-Null;$defs=@(Get-OcToolDefinitions);Assert-True (@($defs|Where-Object{$_.name -notin @('read','list','glob','grep','finddoc')}).Count -eq 0)}
    finally{$script:CurrentAgent='build';Remove-Item -LiteralPath $root -Recurse -Force}
}

Run-Test 'a delivery separates verification freshness from coverage' {
    $root=New-OcTestProject 'delivery-coverage';Write-OcTextFile -Path (Join-Path $root 'ok.json') -Text '{"ok":true}'
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample';$script:Session.messages=@(@{role='user';content='task'})
        $script:PermissionOptions=@{ReadOnly=$true;Yes=$true}
        Invoke-OcProjectVerification -Path 'ok.json'|Out-Null
        $d=(New-OcDeliveryReport).report.verification
        Assert-Equal 'unchanged' $d.freshness;Assert-Equal $false $d.stale;Assert-Equal $true $d.coverageComplete
        Assert-True (@($d.verifiedFiles) -contains 'ok.json')
        # A file written in a later turn was never verified: coverage, not staleness.
        $script:Session.messages += @{role='user';content='next'}
        [void](Add-OcSnapshot -Path (Join-Path $root 'new.json') -Tool 'write');Write-OcTextFile -Path (Join-Path $root 'new.json') -Text '{}'
        $d2=(New-OcDeliveryReport).report.verification
        Assert-Equal $false $d2.coverageComplete;Assert-True (@($d2.uncoveredChanges) -contains 'new.json')
        # A recipe check hashes nothing, so freshness is unknown, not a false pass.
        $script:Session.productVerification=@{kind='verification';at=Get-OcNowIso;turn=9;scope='recipe';passed=1;failed=0;skipped=0;results=@();inputs=@()}
        $d3=(New-OcDeliveryReport).report.verification
        Assert-Equal 'unknown' $d3.freshness;Assert-Equal $false $d3.coverageComplete
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'the package installer rejects a package over its compressed cap' {
    $root=New-OcTestProject 'release-cap';$zip=Join-Path $root 'runtime.zip';$repo=Split-Path -Parent $PSScriptRoot
    try{
        $receipt=& (Join-Path $repo 'tools\New-ToptRelease.ps1') -Source $repo -Output $zip -Version 'cap'
        $target=Join-Path $root 'capped-target'
        Assert-Throws { & (Join-Path $repo 'tools\Install-ToptPackage.ps1') -Package $zip -Sha256 $receipt.sha256 -InstallDir $target -MaxCompressedMiB 0 } 'compressed limit'
        Assert-False (Test-Path -LiteralPath $target)
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'release package hash manifest and installer WhatIf are deterministic' {
    $root=New-OcTestProject 'release-mvp';$zip=Join-Path $root 'runtime.zip';$repo=Split-Path -Parent $PSScriptRoot
    try{
        $receipt=& (Join-Path $repo 'tools\New-ToptRelease.ps1') -Source $repo -Output $zip -Version 'test'
        Assert-True (Test-Path -LiteralPath $zip);Assert-Equal 64 ([string]$receipt.sha256).Length
        $target=Join-Path $root 'not-created'
        & (Join-Path $repo 'tools\Install-ToptPackage.ps1') -Package $zip -Sha256 $receipt.sha256 -InstallDir $target -WhatIf
        Assert-False (Test-Path -LiteralPath $target)
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'the package download refuses a non-HTTPS hop and bounds each read' {
    # S08/B11: the remote path followed redirects automatically (so a 302 could drop the transfer to
    # plain HTTP) and bounded each IO instead of the whole download. Both live in the download helper
    # inside the installer script, which is driven here in a child shell - dot-sourcing it would leak
    # the script's own variables into the test scope - and the remote path itself cannot be exercised
    # in-suite because it requires a real TLS endpoint.
    $repo = Split-Path -Parent $PSScriptRoot
    $work = Join-Path $env:OPENCODE_PS_HOME ('pkg-probe-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    $probe = Join-Path $work 'probe.ps1'
    try {
        $template = @'
$repo = '__REPO__'
$work = '__WORK__'
try { . (Join-Path $repo 'tools\Install-ToptPackage.ps1') -Package 'C:\nope\nope.zip' -Sha256 ('0'*64) -InstallDir (Join-Path $work 'out') } catch { }
'budget-full=' + (Get-OcPackageReadBudgetMs -TimeoutSec 120 -ElapsedSeconds 0.5)
'budget-tail=' + (Get-OcPackageReadBudgetMs -TimeoutSec 120 -ElapsedSeconds 119.5)
'budget-spent=' + (Get-OcPackageReadBudgetMs -TimeoutSec 120 -ElapsedSeconds 130)
try { Receive-OcPackageDownload -Url 'http://127.0.0.1:9/x' -Destination (Join-Path $work 'x.bin') -TimeoutSec 5 -MaxBytes 1000; 'hop=ALLOWED' } catch { 'hop=REFUSED ' + $_.Exception.Message }
'@
        $body = $template.Replace('__REPO__', $repo.Replace("'", "''")).Replace('__WORK__', $work.Replace("'", "''"))
        [IO.File]::WriteAllText($probe, $body)
        $engine = (Get-Process -Id $PID).Path
        $out = (& $engine -NoProfile -ExecutionPolicy Bypass -File $probe 2>&1 | Out-String)
        Assert-Match 'budget-full=119500' $out
        Assert-Match 'budget-tail=500' $out
        Assert-Match 'budget-spent=0' $out
        Assert-Match 'hop=REFUSED' $out
        Assert-Match 'non-HTTPS' $out
    }
    finally { Remove-Item -LiteralPath $work -Recurse -Force -EA SilentlyContinue }
}

Run-Test 'why decisions explain without executing or reading a file' {
    $root=New-OcTestProject 'product-why'
    try{Initialize-OcConfig -Options @{Project=$root}|Out-Null;Initialize-OcTools;$r=Get-OcWhyReport -ToolName read -Resource 'absent.txt';Assert-Equal 'why' $r.kind;Assert-True (@($r.checks).Count -gt 0);Assert-False (Test-Path -LiteralPath (Join-Path $root 'absent.txt'))}
    finally{Remove-Item -LiteralPath $root -Recurse -Force}
}

Run-Test 'model native verify marks validation failures without executing code' {
    $root=New-OcTestProject 'product-verify-tool';'{bad'|Set-Content -LiteralPath (Join-Path $root 'bad.json')
    try{Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample';$script:CurrentAgent='build';$script:PermissionOptions=@{ReadOnly=$true;Yes=$true};Initialize-OcTools;Invoke-OcTool -Name verify -Arguments @{path='bad.json'}|Out-Null;Assert-Equal 'VALIDATION_FAILED' (Get-OcLastToolStatus).errorCode}
    finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'preset keeps the wire modelID, not just the local alias' {
    $root=New-OcTestProject 'preset-modelid'
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null
        $raw=@{providers=@{p=@{type='openai';baseURL='https://example.invalid/v1';apiKeyEnv='X';models=@{coding=@{id='coding';modelID='real-model-v2';name='Coding';context=32768;output=4096;tools=$true}}}}}
        $clean=ConvertTo-OcTeamPreset -Raw $raw
        Assert-Equal 'real-model-v2' ([string]$clean.providers['p'].models['coding'].modelID)
        Assert-Equal 'real-model-v2' ([string](Copy-OcModelDefinition -Key 'coding' -Raw $clean.providers['p'].models['coding']).modelID)
        Assert-Equal 'wire-only-model' ([string](Copy-OcModelDefinition -Key 'other' -Raw @{id='wire-only-model'}).modelID)
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'why reflects agent capability and the external path gate' {
    $root=New-OcTestProject 'why-gates'
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;Initialize-OcTools
        $script:CurrentAgent='build';$script:Config.permissions['read']=@{'*'='allow'};$script:Config.permissions['external_directory']=@{'*'='deny'}
        Assert-Equal 'allow' (Get-OcWhyReport -ToolName read -Resource 'inside.txt').decision
        $outside=Get-OcWhyReport -ToolName read -Resource '..\outside.txt'
        Assert-Equal 'deny' $outside.decision;Assert-Equal 'deny' $outside.externalPath
        $unknown=Get-OcWhyReport -ToolName no-such-tool -Resource 'x'
        Assert-Equal 'deny' $unknown.decision;Assert-Equal $false $unknown.knownTool
        $script:Config.agents['nowrite']=@{tools=@('read')};$script:CurrentAgent='nowrite'
        $cap=Get-OcWhyReport -ToolName write -Resource 'a.txt'
        Assert-Equal $false $cap.agentAllowed;Assert-Equal 'deny' $cap.decision
    }finally{$script:CurrentAgent='build';Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'a rolled-back apply removes only the snapshots it created' {
    $root=New-OcTestProject 'apply-rollback';Write-OcTextFile -Path (Join-Path $root 'a.txt') -Text 'origA';Write-OcTextFile -Path (Join-Path $root 'b.txt') -Text 'origB'
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample';$script:Session.messages=@(@{role='user';content='turn'})
        $script:PermissionOptions=@{ReadOnly=$false;Yes=$true;NonInteractive=$true};Initialize-OcTools
        [void](Add-OcSnapshot -Path (Join-Path $root 'a.txt') -Tool 'edit');Write-OcTextFile -Path (Join-Path $root 'a.txt') -Text 'changedA'
        $before=@($script:Session.snapshots).Count
        # The second write targets a path whose parent is a file, so the first write is rolled back.
        $p=New-OcFileProposal -Edits @(@{path='b.txt';content='newB'},@{path='blocker\c.txt';content='newC'})
        Write-OcTextFile -Path (Join-Path $root 'blocker') -Text 'blockfile'
        Assert-Throws {Invoke-OcApplyProposal -Id $p.id}
        Assert-Equal 'origB' (Read-OcTextFile -Path (Join-Path $root 'b.txt')).Text
        Assert-Equal $before @($script:Session.snapshots).Count
        Assert-Equal 1 @($script:Session.snapshots | Where-Object { $_.path -like '*a.txt' }).Count
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'an index that would exceed the artifact limit is refused before the save' {
    # B21: the build accepted up to 10 MiB of text while the artifact is refused past 8 MiB once
    # serialized (a JSON envelope per chunk, escaping and pretty-printed indentation all add on
    # top), so a build could run all the way to the end and only then fail in Save-OcProductObject.
    $root=New-OcTestProject 'index-oversize'
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:PermissionOptions=@{ReadOnly=$true;Yes=$true}
        $items=@();$chunk=('x' * 3000)
        for($i=0;$i -lt 3000;$i++){$items+=@{path='big.md';hash='h';start=1;end=40;text=$chunk}}
        $index=@{version=1;kind='index';id='local';projectHash=(Get-OcProjectHash -Path $root);createdAt=(Get-OcNowIso);items=$items;skipped=0;totalLines=0;indexedLines=0;partialFiles=@();truncated=$false;note=''}
        Assert-Throws { Assert-OcIndexFitsArtifactLimit -TextBytes 8MB -Index $index } '8 MiB artifact limit'
        # The same shape below the limit still passes: this is a measured limit, not a text budget.
        $index.items=@($items|Select-Object -First 20)
        [void](Assert-OcIndexFitsArtifactLimit -TextBytes 60000 -Index $index)
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}

Run-Test 'a delivery marks a verification that predates later edits as stale' {
    $root=New-OcTestProject 'delivery-stale';'{"ok":true}'|Set-Content -LiteralPath (Join-Path $root 'ok.json') -Encoding UTF8
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:Session=New-OcSession -ProjectRoot $root -Model 'mock/sample';$script:Session.messages=@(@{role='user';content='task'})
        $script:PermissionOptions=@{ReadOnly=$true;Yes=$true}
        Assert-Equal 1 (Invoke-OcProjectVerification -Path 'ok.json').passed
        Assert-Equal $false (New-OcDeliveryReport).report.verification.stale
        '{bad'|Set-Content -LiteralPath (Join-Path $root 'ok.json') -Encoding UTF8
        $stale=New-OcDeliveryReport
        Assert-Equal $true $stale.report.verification.stale
        Assert-Match 'Stale' ([IO.File]::ReadAllText($stale.markdownPath))
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
Run-Test 'index reports partial coverage past the per-file line cap' {
    $root=New-OcTestProject 'index-partial'
    try{
        Initialize-OcConfig -Options @{Project=$root}|Out-Null;$script:PermissionOptions=@{ReadOnly=$true;Yes=$true}
        $lines=@(1..3500|ForEach-Object{"line $_"});$lines[3300]='tail-marker-here'
        Set-Content -LiteralPath (Join-Path $root 'big.md') -Value $lines
        $report=Build-OcDocumentIndex
        Assert-Equal $true $report.truncated;Assert-Equal 3000 $report.indexedLines;Assert-True ($report.totalLines -gt 3000)
        Assert-True (@($report.partialFiles) -contains 'big.md')
        $hit=Search-OcDocumentIndex 'tail-marker-here'
        Assert-Equal 0 @($hit.results).Count;Assert-Equal $true $hit.truncated
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}
