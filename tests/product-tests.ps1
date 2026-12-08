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
