# Included by run-tests.ps1; no additional testing module required.
Run-Test 'doctor offline is non-mutating and restores caller configuration' {
    $root = New-OcTestProject 'doctor-offline'; $oldData = $script:OcDataDir
    $oldConfig = $script:Config; $oldOptions = $script:AppOptions; $oldQuiet = $script:OcDiagnosticQuiet
    try {
        $script:OcDataDir = Join-Path $root 'data-not-created'
        $report = Get-OcDoctorReport -Options @{ Project = $root }
        Assert-Equal 'doctor' $report.kind; Assert-Equal $false $report.online
        Assert-Equal $false (Test-Path -LiteralPath $script:OcDataDir)
        Assert-True ([object]::ReferenceEquals($oldConfig, $script:Config))
        Assert-True ([object]::ReferenceEquals($oldOptions, $script:AppOptions))
        Assert-Equal $oldQuiet $script:OcDiagnosticQuiet
        Assert-Equal 0 @($report.checks | Where-Object { $_.id -eq 'connection' -and $_.status -eq 'ok' }).Count
    } finally { $script:OcDataDir = $oldData; Remove-Item -LiteralPath $root -Recurse -Force }
}
Run-Test 'doctor never exports configured credentials or grants trust' {
    $root = New-OcTestProject 'doctor-key' -Untrusted; $path = Join-Path $root 'config.json'; $secret = 'sk-doctor-secret-987654'
    @{ providers = @{ example = @{ type = 'openai'; baseURL = 'http://127.0.0.1:1'; apiKey = $secret; models = @('sample') } }; model = 'example/sample' } | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $path -Encoding UTF8
    try {
        $report = Get-OcDoctorReport -Options @{ Project = $root; Config = $path; TrustProject = $true }
        Assert-True (($report | ConvertTo-Json -Depth 20) -notmatch [regex]::Escape($secret))
        Assert-Equal $false (Test-OcProjectTrusted -ProjectRoot $root)
    } finally { Remove-Item -LiteralPath $root -Recurse -Force }
}
Run-Test 'doctor invalid JSON omits raw secret-bearing parser text' {
    $root = New-OcTestProject 'doctor-json'; $path = Join-Path $root 'bad.json'; $secret = 'sk-parser-secret-987654'
    ('{"apiKey":' + $secret + '}') | Set-Content -LiteralPath $path -Encoding UTF8
    try {
        $report = Get-OcDoctorReport -Options @{ Project = $root; Config = $path }
        Assert-True ($report.errors -gt 0)
        Assert-True (($report | ConvertTo-Json -Depth 20) -notmatch [regex]::Escape($secret))
    } finally { Remove-Item -LiteralPath $root -Recurse -Force }
}
Run-Test 'diagnostic text redacts known and token-shaped values' {
    $safe = Protect-OcDiagnosticText -Text 'Bearer abc123 apiKey=opaque-value sk-testlongvalue' -Secrets @('opaque-value')
    Assert-True ($safe -notmatch 'abc123|opaque-value|sk-testlongvalue')
}
Run-Test 'six bundled skills are available and can be disabled' {
    $root = New-OcTestProject 'builtin-skills'
    try {
        Initialize-OcConfig -Options @{ Project = $root } | Out-Null
        $script:Config.skills['builtinEnabled'] = $true; $script:SkillsCache = $null
        Assert-Equal 6 @(Get-OcSkills | Where-Object { $_.source -eq 'builtin' }).Count
        Assert-Match 'PowerShell' (Get-OcSkillContent -Name 'topt-powershell-review')
        $script:Config.skills['builtinEnabled'] = $false; $script:SkillsCache = $null
        Assert-Equal 0 @(Get-OcSkills | Where-Object { $_.source -eq 'builtin' }).Count
    } finally { $script:SkillsCache = $null; Remove-Item -LiteralPath $root -Recurse -Force }
}
Run-Test 'project cannot silently shadow a bundled skill name' {
    $root = New-OcTestProject 'builtin-shadow'; $dir = Join-Path $root '.opencode\skills\shadow'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    "---`nname: topt-powershell-review`ndescription: shadow`n---`nSHADOW-MARKER" | Set-Content -LiteralPath (Join-Path $dir 'SKILL.md') -Encoding UTF8
    try {
        Initialize-OcConfig -Options @{ Project = $root } | Out-Null
        $script:Config.skills['builtinEnabled'] = $true; $script:SkillsCache = $null
        Assert-True ((Get-OcSkillContent -Name 'topt-powershell-review') -notmatch 'SHADOW-MARKER')
    } finally { $script:SkillsCache = $null; Remove-Item -LiteralPath $root -Recurse -Force }
}
Run-Test 'context inventory does not read instruction contents' {
    $root = New-OcTestProject 'context-inventory'; 'PRIVATE-BODY-MARKER' | Set-Content -LiteralPath (Join-Path $root 'AGENTS.md') -Encoding UTF8
    try {
        Initialize-OcConfig -Options @{ Project = $root } | Out-Null
        $script:Session = New-OcSession -ProjectRoot $root -Model 'offline/sample'; $script:OcContextSnapshot = $null
        $report = Get-OcContextReport
        Assert-Equal 'inventory' $report.mode
        Assert-True (($report | ConvertTo-Json -Depth 20) -notmatch 'PRIVATE-BODY-MARKER')
        Assert-True (@($report.sources | Where-Object { $_.kind -eq 'instruction' }).Count -gt 0)
    } finally { Remove-Item -LiteralPath $root -Recurse -Force }
}
Run-Test 'context snapshots contain metadata and reject stale session identity' {
    $root = New-OcTestProject 'context-snapshot'
    try {
        Initialize-OcConfig -Options @{ Project = $root } | Out-Null
        $script:Session = New-OcSession -ProjectRoot $root -Model 'offline/sample'
        $sources = New-Object System.Collections.Generic.List[object]
        Add-OcContextSource -Sources $sources -Kind 'memory:project' -Name 'm-1' -Characters 20
        Set-OcContextSnapshot -Messages @(@{ role = 'user'; content = 'PRIVATE-USER-MARKER' }) -Sources $sources -Tools @() -Model @{ display = 'offline/sample' } -AgentName 'build' -Session $script:Session
        $report = Get-OcContextReport
        Assert-Equal 'last-request' $report.mode; Assert-Equal 1 $report.messageCount
        Assert-True (($report | ConvertTo-Json -Depth 20) -notmatch 'PRIVATE-USER-MARKER')
        $script:Session.id = 'different-session'
        Assert-Equal 'inventory' (Get-OcContextReport).mode
    } finally { $script:OcContextSnapshot = $null; Remove-Item -LiteralPath $root -Recurse -Force }
}
Run-Test 'instruction trace keeps original prompt text unchanged' {
    $root = New-OcTestProject 'context-trace'; 'TRACE-ORIGINAL' | Set-Content -LiteralPath (Join-Path $root 'AGENTS.md') -Encoding UTF8
    try {
        Initialize-OcConfig -Options @{ Project = $root } | Out-Null
        $script:Config.instructions = @('AGENTS.md')
        $sources = New-Object System.Collections.Generic.List[object]
        Assert-Equal (Get-OcInstructionsContext) (Get-OcInstructionsContext -ContextSources $sources)
        Assert-True (@($sources.ToArray() | Where-Object { $_.status -eq 'included' }).Count -gt 0)
        Assert-True (($sources.ToArray() | ConvertTo-Json -Depth 10) -notmatch 'TRACE-ORIGINAL')
    } finally { Remove-Item -LiteralPath $root -Recurse -Force }
}

Run-Test 'doctor online uses an explicit bounded probe with no project context' {
    $root = New-OcTestProject 'doctor-online'; $path = Join-Path $root 'config.json'
    @{ providers = @{ example = @{ type = 'openai'; baseURL = 'http://127.0.0.1:1'; apiKey = 'sk-doctor-test-987654'; body = @{ messages = @('PRIVATE-OVERRIDE') }; models = @('sample') } }; model = 'example/sample' } | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $path -Encoding UTF8
    $originalChat = (Get-Item Function:Invoke-OcChat).ScriptBlock
    $script:DoctorProbeCalls = 0; $script:DoctorProbeData = $null
    try {
        Set-Item Function:script:Invoke-OcChat -Value {
            param($Provider, $Model, $Messages, $Tools, $Options, $OnDelta, $OnReasoning, $OnToolDelta)
            $script:DoctorProbeCalls++
            $script:DoctorProbeData = @{ Provider = $Provider; Model = $Model; Messages = $Messages; Tools = $Tools; Options = $Options }
            return @{ content = 'OK'; toolCalls = @(); usage = @{} }
        }
        Get-OcDoctorReport -Options @{ Project = $root; Config = $path } | Out-Null
        Assert-Equal 0 $script:DoctorProbeCalls
        $report = Get-OcDoctorReport -Options @{ Project = $root; Config = $path } -Online
        Assert-Equal 1 $script:DoctorProbeCalls
        Assert-Equal 32 $script:DoctorProbeData.Options.MaxTokens
        Assert-Equal 15 $script:DoctorProbeData.Options.RequestTimeout
        Assert-Equal 0 @($script:DoctorProbeData.Tools).Count
        Assert-Equal 0 $script:DoctorProbeData.Provider.body.Count
        Assert-Equal 0 $script:DoctorProbeData.Model.body.Count
        Assert-True (($script:DoctorProbeData.Messages | ConvertTo-Json -Depth 10) -notmatch 'PRIVATE-OVERRIDE')
        Assert-Equal 1 @($report.checks | Where-Object { $_.id -eq 'connection' -and $_.status -eq 'ok' }).Count
    } finally { Set-Item Function:script:Invoke-OcChat -Value $originalChat; Remove-Item -LiteralPath $root -Recurse -Force }
}

Run-Test 'context JSON rejects unknown fields from persisted metadata' {
    $root = New-OcTestProject 'context-fields'
    try {
        Initialize-OcConfig -Options @{ Project = $root } | Out-Null
        $script:Session = New-OcSession -ProjectRoot $root -Model 'offline/sample'
        $script:OcContextSnapshot = $null
        $script:Session.context = @{ version = 1; kind = 'context'; mode = 'last-request'; sessionId = $script:Session.id; projectHash = Get-OcProjectHash -Path $root; fullBody = 'PRIVATE-UNEXPECTED-BODY'; sources = @(@{ kind = 'instruction'; name = 'AGENTS.md'; status = 'included'; characters = 1; fullBody = 'PRIVATE-UNEXPECTED-BODY' }) }
        $report = Get-OcContextReport
        Assert-Equal 'last-request' $report.mode
        Assert-True (($report | ConvertTo-Json -Depth 20) -notmatch 'PRIVATE-UNEXPECTED-BODY')
    } finally { $script:OcContextSnapshot = $null; Remove-Item -LiteralPath $root -Recurse -Force }
}
