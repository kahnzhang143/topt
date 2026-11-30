#Requires -Version 5.1
# Self-contained test runner. No Pester required.
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$script:ModuleRoot = Join-Path $root 'src'
$script:Tests = 0
$script:Failures = 0
$script:CurrentTest = ''

# Isolate all state written by the module.
$env:OPENCODE_PS_HOME = Join-Path ([System.IO.Path]::GetTempPath()) ('opencode-ps-tests-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $env:OPENCODE_PS_HOME | Out-Null

$coreOrder = @(
    'Util', 'Config', 'Http', 'Databricks', 'Provider', 'Session', 'Permission',
    'Prompt', 'Tools', 'Subagent', 'Mcp', 'Plugin', 'Skill', 'CustomCommand', 'Memory', 'Agent'
)
foreach ($name in $coreOrder) {
    $file = Join-Path $root "src\Core\$name.ps1"
    if (Test-Path -LiteralPath $file) { . $file }
}
$uiOrder = @('Theme', 'Render', 'Input', 'Connect', 'Commands')
foreach ($name in $uiOrder) {
    $file = Join-Path $root "src\UI\$name.ps1"
    if (Test-Path -LiteralPath $file) { . $file }
}
Set-OcOutputMode -Mode 'run'

function Write-TestResult {
    param([string]$Name, [bool]$Ok, [string]$Message = '')
    if ($Ok) {
        Write-Host ("PASS  " + $Name) -ForegroundColor Green
    }
    else {
        Write-Host ("FAIL  " + $Name) -ForegroundColor Red
        if ($Message) { Write-Host ("      " + $Message) -ForegroundColor DarkGray }
    }
}

function Run-Test {
    param([string]$Name, [scriptblock]$Body)
    $script:Tests++
    $script:CurrentTest = $Name
    try {
        & $Body
        Write-TestResult -Name $Name -Ok $true
    }
    catch {
        $script:Failures++
        Write-TestResult -Name $Name -Ok $false -Message ("{0}`n{1}" -f $_.Exception.Message, $_.ScriptStackTrace)
    }
}

function Assert-True {
    param([bool]$Condition, [string]$Message = 'Expected true')
    if (-not $Condition) { throw $Message }
}

function Assert-False {
    param([bool]$Condition, [string]$Message = 'Expected false')
    if ($Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ($Expected -ne $Actual) {
        throw ("Expected <{0}> but got <{1}>. {2}" -f $Expected, $Actual, $Message)
    }
}

function Assert-Match {
    param([string]$Pattern, [string]$Text, [string]$Message = '')
    if ($Text -notmatch $Pattern) {
        throw ("Expected '{0}' to match '{1}'. {2}" -f $Text, $Pattern, $Message)
    }
}

function Assert-Throws {
    param([scriptblock]$Body, [string]$Pattern = '')
    try {
        & $Body
    }
    catch {
        if ($Pattern -and $_.Exception.Message -notmatch $Pattern) {
            throw ("Exception did not match '{0}': {1}" -f $Pattern, $_.Exception.Message)
        }
        return
    }
    throw 'Expected an exception, but none was thrown.'
}

# ---------------------------------------------------------------------------
# Util
# ---------------------------------------------------------------------------

Run-Test 'jsonc: comments and trailing commas' {
    $text = @'
{
  // line comment
  "a": 1, /* block comment */
  "b": "http://example.com//path", // keep slashes in strings
  "c": [1, 2,],
  "d": { "x": "yes", },
}
'@
    $obj = ConvertFrom-OcJsonc -Text $text
    Assert-Equal 1 $obj.a
    Assert-Equal 'http://example.com//path' $obj.b
    Assert-Equal 2 @($obj.c).Count
    Assert-Equal 'yes' $obj.d.x
}

Run-Test 'jsonc: escaped quotes' {
    $obj = ConvertFrom-OcJsonc -Text '{"a":"he said \"hi\" // not a comment"}'
    Assert-Equal 'he said "hi" // not a comment' $obj.a
}

Run-Test 'hashtable: nested conversion' {
    $obj = '{"a":{"b":[1,2,{"c":3}]}}' | ConvertFrom-Json
    $hash = ConvertTo-OcHashtable -InputObject $obj
    Assert-Equal 3 $hash.a.b[2].c
}

Run-Test 'config merge: deep merge and array replace' {
    $base = @{ a = @{ x = 1; y = 2 }; list = @(1, 2); keep = $true }
    $overlay = @{ a = @{ y = 3 }; list = @(9); new = 'v' }
    $merged = Merge-OcConfig -Base $base -Overlay $overlay
    Assert-Equal 1 $merged.a.x
    Assert-Equal 3 $merged.a.y
    Assert-Equal 1 @($merged.list).Count
    Assert-Equal 9 $merged.list[0]
    Assert-Equal 'v' $merged.new
}

Run-Test 'encoding: UTF8 BOM round trip' {
    $path = Join-Path $env:OPENCODE_PS_HOME 'bom.txt'
    $encoding = [System.Text.UTF8Encoding]::new($true)
    Write-OcTextFile -Path $path -Text 'hello world' -Encoding $encoding -HasBom $true
    $read = Read-OcTextFile -Path $path
    Assert-True $read.HasBom 'BOM should be preserved'
    Assert-Equal 'hello world' $read.Text
}

Run-Test 'encoding: GBK fallback' {
    try {
        $gbk = [System.Text.Encoding]::GetEncoding(936)
    }
    catch {
        return
    }
    $path = Join-Path $env:OPENCODE_PS_HOME 'gbk.txt'
    [System.IO.File]::WriteAllBytes($path, $gbk.GetBytes("zhongwen"))
    $read = Read-OcTextFile -Path $path
    Assert-Equal 'zhongwen' $read.Text
}

Run-Test 'tokens: ascii and CJK estimate' {
    Assert-Equal 100 (Get-OcTokenEstimate -Text ('a' * 400))
    $cjk = ([string][char]0x4E2D) * 10
    Assert-Equal 10 (Get-OcTokenEstimate -Text $cjk)
}

Run-Test 'text: truncation' {
    $text = (1..50 | ForEach-Object { 'line' }) -join "`n"
    $limited = Limit-OcText -Text $text -MaxLines 10
    Assert-Match 'output truncated' $limited
}

Run-Test 'diff: prefix and suffix context' {
    $diff = Get-OcLineDiff -OldText "a`nb`nc" -NewText "a`nx`nc"
    $types = ($diff | ForEach-Object { $_.Type }) -join ''
    Assert-Equal ' -+ ' $types
}

Run-Test 'occurrences: counts lines' {
    $result = Get-OcStringOccurrences -Text "foo`nbar`nfoo" -Needle 'foo'
    Assert-Equal 2 $result.Count
    Assert-Equal 1 $result.Lines[0]
    Assert-Equal 3 $result.Lines[1]
}

Run-Test 'glob: double star' {
    Assert-True (Test-OcGlob -Text 'a.ps1' -Pattern '**/*.ps1')
    Assert-True (Test-OcGlob -Text 'src/a.ps1' -Pattern '**/*.ps1')
    Assert-False (Test-OcGlob -Text 'src/a.txt' -Pattern '**/*.ps1')
    Assert-True (Test-OcGlob -Text 'src/deep/a.ps1' -Pattern 'src/**/*.ps1')
}

Run-Test 'path: within root' {
    $rootPath = Join-Path $env:OPENCODE_PS_HOME 'project'
    New-Item -ItemType Directory -Force -Path $rootPath | Out-Null
    Assert-True (Test-OcPathWithin -Path (Join-Path $rootPath 'a.txt') -Root $rootPath)
    Assert-False (Test-OcPathWithin -Path (Join-Path $env:OPENCODE_PS_HOME 'other.txt') -Root $rootPath)
}

Run-Test 'args: windows quoting' {
    Assert-Equal 'plain' (ConvertTo-OcArgString -Argument 'plain')
    Assert-Equal '"a b"' (ConvertTo-OcArgString -Argument 'a b')
}

Run-Test 'databricks: epoch expiry' {
    $date = Convert-OcDatabricksExpiry -Value 1700000000
    Assert-Equal 2023 $date.Year
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------

Run-Test 'config: opencode.json subset and provider normalization' {
    $project = Join-Path $env:OPENCODE_PS_HOME 'project-config'
    New-Item -ItemType Directory -Force -Path $project | Out-Null
    $configText = @'
{
  "$schema": "https://opencode.ai/config.json",
  "model": "mock/test",
  "providers": {
    "mock": {
      "name": "Mock",
      "env": ["TEST_PROVIDER_KEY"],
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": { "baseURL": "http://127.0.0.1:9999/v1/" },
      "models": {
        "test": {
          "modelID": "test-wire",
          "name": "Test Model",
          "limit": { "context": 64000, "output": 4096 },
          "capabilities": { "tools": true }
        }
      }
    }
  },
  "permission": { "bash": "allow" },
  "agent": { "plan": { "permission": { "bash": "deny" } } },
  "mcp": {},
  "instructions": ["AGENTS.md"]
}
'@
    Write-OcTextFile -Path (Join-Path $project 'opencode.json') -Text $configText
    $env:TEST_PROVIDER_KEY = 'unit-test-key'
    $config = Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null }

    Assert-Equal 'mock/test' $config.model
    Assert-Equal 'openai' $config.providers['mock'].type
    Assert-Equal 'http://127.0.0.1:9999/v1' $config.providers['mock'].baseURL
    Assert-Equal 'unit-test-key' (Get-OcProviderApiKey -Provider $config.providers['mock'])
    Assert-Equal 'test-wire' $config.providers['mock'].models['test'].modelID
    Assert-Equal 64000 $config.providers['mock'].models['test'].context
    Assert-Equal 'allow' $config.permissions['bash']
    Assert-Equal 'deny' $config.agents['plan'].permission['bash']

    $model = Resolve-OcModel -Reference 'mock/test'
    Assert-Equal 'test-wire' $model.modelID
    Assert-Equal 'mock/test' $model.display
    Assert-True (Test-OcProviderAvailable -Provider $config.providers['mock'])

    $available = @(Get-OcAvailableModels)
    Assert-True ($available.Count -ge 1)
    Assert-True (@($available | Where-Object { $_.display -eq 'mock/test' }).Count -eq 1)
}

Run-Test 'config: env template and model without provider prefix' {
    $env:MY_SECRET_KEY = 'secret-value'
    $provider = Normalize-OcProvider -Id 'custom' -Raw @{
        type     = 'openai'
        baseURL  = 'https://example.invalid/v1'
        apiKey   = '{env:MY_SECRET_KEY}'
        models   = @{ 'alpha' = @{ name = 'Alpha' } }
    } -Builtin $null
    Assert-Equal 'secret-value' (Get-OcProviderApiKey -Provider $provider)

    $script:Config = Get-OcDefaultConfig
    $script:Config.providers = @{ custom = $provider }
    $model = Resolve-OcModel -Reference 'alpha'
    Assert-Equal 'custom/alpha' $model.display
}

Run-Test 'config: user config save merges' {
    $path = Save-OcUserConfig -Patch @{ providers = @{ saved = @{ type = 'openai'; baseURL = 'http://x/v1' } } }
    Assert-True (Test-Path -LiteralPath $path)
    $saved = Read-OcJsonFile -Path $path
    Assert-Equal 'http://x/v1' $saved.providers.saved.baseURL
}

# ---------------------------------------------------------------------------
# Provider wire conversion (no network)
# ---------------------------------------------------------------------------

Run-Test 'provider: openai messages and tools' {
    $messages = @(
        @{ role = 'system'; content = 'sys' },
        @{ role = 'user'; content = 'hi' },
        @{ role = 'assistant'; content = $null; tool_calls = @(@{ id = 'c1'; type = 'function'; function = @{ name = 'read'; arguments = '{"path":"a"}' } }) },
        @{ role = 'tool'; tool_call_id = 'c1'; name = 'read'; content = 'data' }
    )
    $wire = ConvertTo-OcOpenAiMessages -Messages $messages
    Assert-Equal 4 $wire.Count
    Assert-Equal 'tool' $wire[3].role
    Assert-Equal 'c1' $wire[3].tool_call_id

    $tools = @(ConvertTo-OcOpenAiTools -Tools @(@{ name = 'read'; description = 'Read'; parameters = @{ type = 'object' } }))
    Assert-Equal 'read' $tools[0].function.name
}

Run-Test 'provider: anthropic conversion merges tool results' {
    $messages = @(
        @{ role = 'system'; content = 'sys' },
        @{ role = 'user'; content = 'go' },
        @{ role = 'assistant'; content = 'thinking'; tool_calls = @(
                @{ id = 't1'; type = 'function'; function = @{ name = 'read'; arguments = '{"path":"a"}' } },
                @{ id = 't2'; type = 'function'; function = @{ name = 'list'; arguments = '{"path":"."}' } }
            )
        },
        @{ role = 'tool'; tool_call_id = 't1'; name = 'read'; content = 'A' },
        @{ role = 'tool'; tool_call_id = 't2'; name = 'list'; content = 'B' }
    )
    $payload = ConvertTo-OcAnthropicPayload -Messages $messages
    Assert-Equal 'sys' $payload.system
    Assert-Equal 3 $payload.messages.Count
    Assert-Equal 'user' $payload.messages[2].role
    Assert-Equal 2 @($payload.messages[2].content).Count
    Assert-Equal 'tool_result' $payload.messages[2].content[0].type
}

# ---------------------------------------------------------------------------
# Session, permission, tools, memory, skill, plugin
# ---------------------------------------------------------------------------

function New-OcTestProject {
    param([string]$Name)
    $path = Join-Path $env:OPENCODE_PS_HOME $Name
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    return $path
}

Run-Test 'session: save, list, resume and undo' {
    $project = New-OcTestProject 'session-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })

    $session = New-OcSession -ProjectRoot $project -Model 'mock/mock-text' -Agent 'build'
    $path = Get-OcSessionPath -ProjectRoot $project -Id $session.id
    Set-OcSession -Session $session -Path $path
    Add-OcSessionMessage -Message @{ role = 'user'; content = 'hello' } | Out-Null
    Update-OcSessionTitle -Text 'hello world'
    Save-OcSession

    Assert-True (Test-Path -LiteralPath $path) 'session file should exist'
    $list = @(Get-OcSessionList -ProjectRoot $project)
    Assert-True ($list.Count -ge 1)
    $loaded = Open-OcSessionFile -Path $path
    Assert-Equal 'hello world' $loaded.title
    Assert-Equal 1 @($loaded.messages).Count

    $file = Join-Path $project 'undo.txt'
    Write-OcTextFile -Path $file -Text 'v1'
    [void](Add-OcSnapshot -Path $file -Tool 'edit')
    Write-OcTextFile -Path $file -Text 'v2'
    [void](Undo-OcSnapshot)
    Assert-Equal 'v1' (Read-OcTextFile -Path $file).Text
}

Run-Test 'permission: rules, plan agent and read-only' {
    $project = New-OcTestProject 'permission-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $script:PermissionOptions = @{ Yes = $false; ReadOnly = $false; NonInteractive = $false }
    $script:PermissionAlways = @{}
    $script:CurrentAgent = 'build'

    Assert-Equal 'allow' (Get-OcPermissionDecision -Action 'read' -Resource 'a.txt')
    Assert-Equal 'ask' (Get-OcPermissionDecision -Action 'edit' -Resource 'a.txt')

    $script:CurrentAgent = 'plan'
    Assert-Equal 'deny' (Get-OcPermissionDecision -Action 'edit' -Resource 'a.txt')

    $script:CurrentAgent = 'build'
    $script:PermissionOptions.ReadOnly = $true
    Assert-Equal 'deny' (Get-OcPermissionDecision -Action 'bash' -Resource 'dir')

    $script:PermissionOptions.ReadOnly = $false
    $script:PermissionOptions.Yes = $true
    Assert-Equal 'allow' (Get-OcPermissionDecision -Action 'edit' -Resource 'a.txt')
    $script:PermissionOptions.Yes = $false
}

Run-Test 'tools: read, write, edit, glob, grep, list, bash, todo' {
    $project = New-OcTestProject 'tools-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $script:CurrentAgent = 'build'
    Initialize-OcTools

    Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text "alpha`nbeta`n"

    $read = Invoke-OcTool -Name 'read' -Arguments @{ path = 'note.txt' } -SkipPermission
    Assert-Match '1\| alpha' ([string]$read)

    $null = Invoke-OcTool -Name 'write' -Arguments @{ path = 'sub\new.txt'; content = 'hello' } -SkipPermission
    Assert-True (Test-Path -LiteralPath (Join-Path $project 'sub\new.txt'))

    $null = Invoke-OcTool -Name 'edit' -Arguments @{ path = 'note.txt'; oldString = 'beta'; newString = 'gamma' } -SkipPermission
    Assert-Match 'gamma' (Read-OcTextFile -Path (Join-Path $project 'note.txt')).Text

    $glob = Invoke-OcTool -Name 'glob' -Arguments @{ pattern = '**/*.txt' } -SkipPermission
    Assert-Match 'note.txt' ([string]$glob)
    Assert-Match 'new.txt' ([string]$glob)

    $grep = Invoke-OcTool -Name 'grep' -Arguments @{ pattern = 'alpha'; literal = $true } -SkipPermission
    Assert-Match 'note.txt' ([string]$grep)

    $list = Invoke-OcTool -Name 'list' -Arguments @{ path = '.' } -SkipPermission
    Assert-Match 'note.txt' ([string]$list)

    $bash = Invoke-OcTool -Name 'bash' -Arguments @{ command = 'Write-Output 42' } -SkipPermission
    Assert-Match '42' ([string]$bash)

    $session = New-OcSession -ProjectRoot $project -Model 'mock/mock-text' -Agent 'build'
    Set-OcSession -Session $session -Path (Get-OcSessionPath -ProjectRoot $project -Id $session.id)
    $todo = Invoke-OcTool -Name 'todowrite' -Arguments @{ todos = @(@{ content = 'task one'; status = 'pending' }) } -SkipPermission
    Assert-Match 'task one' ([string]$todo)
}

Run-Test 'git: status and staged diff' {
    $project = New-OcTestProject 'git-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $script:CurrentAgent = 'build'
    Initialize-OcTools

    $null = & git -C $project init -q 2>&1
    $null = & git -C $project config user.email 'test@example.com' 2>&1
    $null = & git -C $project config user.name 'Test User' 2>&1
    Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text 'hello'
    $null = & git -C $project add note.txt 2>&1

    $status = Invoke-OcTool -Name 'git' -Arguments @{ action = 'status' } -SkipPermission
    Assert-Match 'note.txt' ([string]$status)
    $diff = Invoke-OcTool -Name 'git' -Arguments @{ action = 'diff'; staged = $true } -SkipPermission
    Assert-Match 'note.txt' ([string]$diff)
}

Run-Test 'patch: multi-file edits and all-or-nothing validation' {
    $project = New-OcTestProject 'patch-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $script:CurrentAgent = 'build'
    Initialize-OcTools

    Write-OcTextFile -Path (Join-Path $project 'a.txt') -Text 'A'
    Write-OcTextFile -Path (Join-Path $project 'b.txt') -Text 'B'

    $result = Invoke-OcTool -Name 'patch' -Arguments @{
        edits = @(
            @{ path = 'a.txt'; oldString = 'A'; newString = 'AA' },
            @{ path = 'b.txt'; oldString = 'B'; newString = 'BB' }
        )
    } -SkipPermission
    Assert-Match 'Patched 2' ([string]$result)
    Assert-Equal 'AA' (Read-OcTextFile -Path (Join-Path $project 'a.txt')).Text
    Assert-Equal 'BB' (Read-OcTextFile -Path (Join-Path $project 'b.txt')).Text

    $bad = Invoke-OcTool -Name 'patch' -Arguments @{
        edits = @(
            @{ path = 'a.txt'; oldString = 'AA'; newString = 'X' },
            @{ path = 'b.txt'; oldString = 'MISSING'; newString = 'Y' }
        )
    } -SkipPermission
    Assert-Match 'failed' ([string]$bad)
    Assert-Equal 'AA' (Read-OcTextFile -Path (Join-Path $project 'a.txt')).Text
    Assert-Equal 'BB' (Read-OcTextFile -Path (Join-Path $project 'b.txt')).Text
}

Run-Test 'memory: save, search, get and forget' {
    $project = New-OcTestProject 'memory-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })

    $entry = Add-OcMemory -Title 'Build command' -Content 'run npm test' -Tags @('build') -Scope 'project'
    $results = @(Search-OcMemory -Query 'build' -Limit 5)
    Assert-True ($results.Count -ge 1)

    $list = Invoke-OcMemoryAction -Arguments @{ action = 'list' }
    Assert-Match 'Build command' ([string]$list)

    $get = Invoke-OcMemoryAction -Arguments @{ action = 'get'; id = $entry.id }
    Assert-Match 'npm test' ([string]$get)

    $forget = Invoke-OcMemoryAction -Arguments @{ action = 'forget'; id = $entry.id }
    Assert-Match 'Forgot' ([string]$forget)
}

Run-Test 'skill: discovery, frontmatter and load' {
    $project = New-OcTestProject 'skill-project'
    $skillDir = Join-Path $project '.opencode\skills\demo'
    New-Item -ItemType Directory -Force -Path $skillDir | Out-Null
    $skillText = @'
---
name: demo
description: A demo skill
version: 1.0
---

# Demo

Demo body.
'@
    Write-OcTextFile -Path (Join-Path $skillDir 'SKILL.md') -Text $skillText
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    Reset-OcSkills

    $skills = @(Get-OcSkills)
    Assert-Equal 1 @($skills | Where-Object { $_.name -eq 'demo' }).Count
    Assert-Match 'A demo skill' (@(Get-OcSkills | Where-Object { $_.name -eq 'demo' })[0].description)

    $content = Get-OcSkillContent -Name 'demo'
    Assert-Match 'Demo body' $content
}

Run-Test 'plugin: load hook and custom tool' {
    $pluginDir = Join-Path $env:OPENCODE_PS_HOME 'plugins'
    New-Item -ItemType Directory -Force -Path $pluginDir | Out-Null
    $pluginText = @'
@{
    name = 'test-plugin'
    version = '1.0'
    hooks = @{
        OnUserMessage = { param($text) return $text + ' [plugin]' }
    }
    tools = @(
        @{
            name = 'echo_plugin'
            description = 'Echo text'
            parameters = @{
                type = 'object'
                properties = @{ text = @{ type = 'string' } }
                required = @('text')
            }
            handler = { param($a) "echo:$($a.text)" }
        }
    )
}
'@
    Write-OcTextFile -Path (Join-Path $pluginDir 'test-plugin.ps1') -Text $pluginText

    $project = New-OcTestProject 'plugin-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $script:CurrentAgent = 'build'
    Initialize-OcTools
    Initialize-OcPlugins

    $plugins = @(Get-OcPluginList)
    Assert-Equal 1 @($plugins | Where-Object { $_.name -eq 'test-plugin' }).Count
    Assert-Match 'plugin' (Invoke-OcPluginUserMessage -Text 'hello')

    $result = Invoke-OcTool -Name 'echo_plugin' -Arguments @{ text = 'hi' } -SkipPermission
    Assert-Equal 'echo:hi' ([string]$result)
}

Run-Test 'input: @file expansion' {
    $project = New-OcTestProject 'input-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text 'alpha beta'

    $expanded = Expand-OcFileMentions -Text 'look at @note.txt'
    Assert-Match '<file path="note.txt">' $expanded.Text
    Assert-Match 'alpha beta' $expanded.Text
    Assert-Equal 1 @($expanded.Files).Count
}

Run-Test 'input: tab completion for files and commands' {
    $project = New-OcTestProject 'completion-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text 'x'

    $fileResults = @(Get-OcTabCompletion -Line 'see @no' -Cursor 7)
    Assert-True ($fileResults.Count -ge 1)
    Assert-Match '@note' ([string]$fileResults[0].CompletionText)

    $commandResults = @(Get-OcTabCompletion -Line '/he' -Cursor 3)
    Assert-True ($commandResults.Count -ge 1)
    Assert-Match '/help' ([string]$commandResults[0].CompletionText)
}

Run-Test 'command: help and exit handling' {
    $help = Invoke-OcSlashCommand -Line '/help'
    Assert-True $help.Handled
    $exit = Invoke-OcSlashCommand -Line '/exit'
    Assert-True $exit.Exit
}

Run-Test 'databricks: CLI token parsing' {
    $bin = Join-Path $env:OPENCODE_PS_HOME 'bin'
    New-Item -ItemType Directory -Force -Path $bin | Out-Null
    $cmdPath = Join-Path $bin 'databricks.cmd'
    $cmdText = "@echo off`r`necho {`"access_token`":`"fake-token`",`"token_type`":`"Bearer`",`"expires_on`":4102444800}`r`n"
    [System.IO.File]::WriteAllText($cmdPath, $cmdText, [System.Text.Encoding]::ASCII)

    $oldPath = $env:PATH
    $env:PATH = $bin + ';' + $oldPath
    try {
        $provider = @{
            id        = 'databricks'
            type      = 'databricks'
            name      = 'Databricks'
            host      = 'https://example.invalid'
            profile   = 'DEFAULT'
            auth      = 'cli'
            apiKey    = $null
            apiKeyEnv = @()
            headers   = @{}
            body      = @{}
            models    = @{}
            settings  = @{}
        }
        $token = Get-OcDatabricksToken -Provider $provider -ForceRefresh
        Assert-Equal 'fake-token' $token
    }
    finally {
        $env:PATH = $oldPath
    }
}

Run-Test 'wizard: create custom provider interactively' {
    $project = New-OcTestProject 'wizard-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $script:Session = $null

    $script:OcConnectAnswers = New-Object System.Collections.Queue
    foreach ($answer in @('n', 'wizard-test', 'Wizard Test', '1', 'http://127.0.0.1:9/v1', 'n', 'wizard-model', '32000', '4096', 'y', 'y', '1', 'n')) {
        $script:OcConnectAnswers.Enqueue($answer)
    }
    $script:OcConnectPromptOverride = {
        param($prompt, $secret)
        if ($script:OcConnectAnswers.Count -eq 0) { return '' }
        return [string]$script:OcConnectAnswers.Dequeue()
    }

    try {
        Connect-OcProviderInteractive
    }
    finally {
        $script:OcConnectPromptOverride = $null
    }

    Assert-Equal 0 $script:OcConnectAnswers.Count
    $config = Get-OcConfig
    Assert-True ($config.providers.ContainsKey('wizard-test'))
    Assert-Equal 'http://127.0.0.1:9/v1' $config.providers['wizard-test'].baseURL
    Assert-False ([bool]$config.providers['wizard-test'].requiresKey)
    Assert-True ($config.providers['wizard-test'].models.ContainsKey('wizard-model'))
    Assert-Equal 'wizard-test/wizard-model' $config.model

    $saved = Read-OcJsonFile -Path (Get-OcUserConfigPath)
    Assert-True ($saved.providers.ContainsKey('wizard-test'))
    Assert-Equal 'wizard-test/wizard-model' $saved.model
}

Run-Test 'security: DPAPI secret round trip' {
    $secret = 'unit-test-key'
    $protected = Protect-OcSecret -PlainText $secret
    Assert-True ($protected.StartsWith('dpapi:')) 'DPAPI should be available on Windows PowerShell 5.1'
    Assert-Equal $secret (Unprotect-OcSecret -Value $protected)

    $provider = @{ apiKey = $protected; apiKeyEnv = @(); id = 'dpapi-test'; type = 'openai' }
    Assert-Equal $secret (Get-OcProviderApiKey -Provider $provider)
}

Run-Test 'security: sensitive paths' {
    $project = New-OcTestProject 'security-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })

    Assert-True (Test-OcSensitivePath -Path (Join-Path $project '.env'))
    Assert-True (Test-OcSensitivePath -Path (Join-Path $project 'certs\server.pem'))
    Assert-True (Test-OcSensitivePath -Path (Join-Path $project 'id_rsa'))
    Assert-False (Test-OcSensitivePath -Path (Join-Path $project 'note.txt'))
}

Run-Test 'security: sensitive file requires permission' {
    $project = New-OcTestProject 'security-tool-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    Write-OcTextFile -Path (Join-Path $project '.env') -Text 'SECRET=1'

    $script:CurrentAgent = 'build'
    $script:PermissionOptions = @{ Yes = $false; ReadOnly = $false; NonInteractive = $true }
    $script:PermissionAlways = @{}
    Initialize-OcTools

    $result = Invoke-OcTool -Name 'read' -Arguments @{ path = '.env' }
    Assert-Match 'Permission denied' ([string]$result)
    $script:PermissionOptions.NonInteractive = $false
}

Run-Test 'output: large output saved to file' {
    $text = ('x' * 60000)
    $path = Save-OcToolOutput -ToolName 'test' -Text $text
    Assert-True (Test-Path -LiteralPath $path)
    Assert-Equal $text (Read-OcTextFile -Path $path).Text
}

Run-Test 'commands: custom markdown slash command' {
    $project = New-OcTestProject 'custom-command-project'
    $commandDir = Join-Path $project '.opencode\commands'
    New-Item -ItemType Directory -Force -Path $commandDir | Out-Null
    $commandText = @'
---
name: review
description: Review a file
agent: explore
---

Please review $ARGUMENTS and report findings.
'@
    Write-OcTextFile -Path (Join-Path $commandDir 'review.md') -Text $commandText
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    Reset-OcCustomCommands

    $commands = @(Get-OcCustomCommands)
    Assert-True (@($commands | Where-Object { $_.name -eq 'review' }).Count -eq 1)
    $slashList = @(Get-OcSlashCommandList)
    Assert-True (@($slashList | Where-Object { $_.name -eq '/review' }).Count -eq 1)

    $result = Invoke-OcSlashCommand -Line '/review src/a.ps1'
    Assert-True $result.Handled
    Assert-Match 'src/a.ps1' ([string]$result.Text)
    Assert-Equal 'explore' $result.Agent
}

Run-Test 'input: image attachments' {
    $project = New-OcTestProject 'image-project'
    [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
    $png = [byte[]](0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4)
    [System.IO.File]::WriteAllBytes((Join-Path $project 'pixel.png'), $png)

    $expanded = Expand-OcFileMentions -Text 'look @pixel.png'
    Assert-Equal 1 @($expanded.Attachments).Count
    Assert-Equal 'image/png' $expanded.Attachments[0].mediaType
    Assert-True (([string]$expanded.Attachments[0].data).Length -gt 0)
}

Run-Test 'provider: image content blocks' {
    $messages = @(@{
            role        = 'user'
            content     = 'look'
            attachments = @(@{ type = 'image'; mediaType = 'image/png'; data = 'AAAA' })
        })

    $wire = @(ConvertTo-OcOpenAiMessages -Messages $messages)
    Assert-Equal 'image_url' $wire[0].content[1].type
    Assert-Match 'data:image/png;base64,AAAA' $wire[0].content[1].image_url.url

    $payload = ConvertTo-OcAnthropicPayload -Messages $messages
    Assert-Equal 'image' $payload.messages[0].content[1].type
    Assert-Equal 'image/png' $payload.messages[0].content[1].source.media_type
}

# ---------------------------------------------------------------------------
# Mock server integration
# ---------------------------------------------------------------------------

function Start-OcMockServer {
    $port = Get-Random -Minimum 19000 -Maximum 19999
    $stdout = Join-Path $env:OPENCODE_PS_HOME "mock-stdout-$port.txt"
    $stderr = Join-Path $env:OPENCODE_PS_HOME "mock-stderr-$port.txt"
    $log = Join-Path $env:OPENCODE_PS_HOME "mock-requests-$port.log"
    $arguments = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', (Join-Path $PSScriptRoot 'mock-server.ps1'),
        '-Port', $port, '-LogPath', $log
    )
    $process = Start-Process -FilePath 'powershell' -ArgumentList $arguments `
        -WorkingDirectory $env:OPENCODE_PS_HOME -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr

    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        try {
            $response = Invoke-WebRequest -Uri "http://127.0.0.1:$port/health" -UseBasicParsing -TimeoutSec 1
            if ($response.StatusCode -eq 200) {
                return @{ Port = $port; Process = $process; Log = $log; StdErr = $stderr }
            }
        }
        catch { }
        Start-Sleep -Milliseconds 200
    }
    $message = ''
    if (Test-Path -LiteralPath $stderr) { $message = [System.IO.File]::ReadAllText($stderr) }
    throw "Mock server did not start. $message"
}

function Stop-OcMockServer {
    param($Server)
    if ($null -eq $Server) { return }
    try {
        Invoke-WebRequest -Uri "http://127.0.0.1:$($Server.Port)/shutdown" -UseBasicParsing -TimeoutSec 2 | Out-Null
    }
    catch { }
    Start-Sleep -Milliseconds 300
    if (-not $Server.Process.HasExited) {
        Stop-Process -Id $Server.Process.Id -Force -ErrorAction SilentlyContinue
    }
}

$mockServer = Start-OcMockServer
try {
    Run-Test 'http: openai-compatible streaming text' {
        $provider = Normalize-OcProvider -Id 'mock' -Raw @{
            type = 'openai'
            baseURL = "http://127.0.0.1:$($mockServer.Port)/v1"
            apiKey = 'test-key'
            models = @{
                'mock-text' = @{ name = 'Mock Text'; context = 32000; output = 4096; tools = $true }
                'mock-tools' = @{ name = 'Mock Tools'; context = 32000; output = 4096; tools = $true }
                'mock-500' = @{ name = 'Mock Retry'; context = 32000; output = 4096; tools = $true }
            }
        } -Builtin $null

        $model = New-OcModelObject -Provider $provider -Key 'mock-text' -Definition $provider.models['mock-text']
        $chunks = New-Object System.Collections.Generic.List[string]
        $result = Invoke-OcChat -Provider $provider -Model $model -Messages @(@{ role = 'user'; content = 'hi' }) `
            -Tools @() -OnDelta { param($text) [void]$chunks.Add($text) } `
            -Options @{ RequestTimeout = 30; ChunkTimeout = 30 }

        Assert-Equal 'Hello from mock.' $result.text
        Assert-Equal 'Hello from mock.' ($chunks -join '')
        Assert-Equal 11 $result.usage.input
        Assert-Equal 5 $result.usage.output
    }

    Run-Test 'http: openai-compatible tool calls accumulate' {
        $provider = Normalize-OcProvider -Id 'mock' -Raw @{
            type = 'openai'
            baseURL = "http://127.0.0.1:$($mockServer.Port)/v1"
            apiKey = 'test-key'
            models = @{ 'mock-tools' = @{ name = 'Mock Tools'; context = 32000; output = 4096; tools = $true } }
        } -Builtin $null
        $model = New-OcModelObject -Provider $provider -Key 'mock-tools' -Definition $provider.models['mock-tools']
        $tools = @(@{
                name        = 'read'
                description = 'Read a file'
                parameters  = @{ type = 'object'; properties = @{ path = @{ type = 'string' } }; required = @('path') }
            })
        $result = Invoke-OcChat -Provider $provider -Model $model -Messages @(@{ role = 'user'; content = 'read note' }) `
            -Tools $tools -Options @{ RequestTimeout = 30; ChunkTimeout = 30 }

        Assert-Equal 1 @($result.toolCalls).Count
        Assert-Equal 'read' $result.toolCalls[0].function.name
        Assert-Equal 'note.txt' ((ConvertFrom-OcJsonc -Text $result.toolCalls[0].function.arguments).path)
        Assert-Equal 'tool_calls' $result.finishReason
    }

    Run-Test 'http: retry on transient 500' {
        $provider = Normalize-OcProvider -Id 'mock' -Raw @{
            type = 'openai'
            baseURL = "http://127.0.0.1:$($mockServer.Port)/v1"
            apiKey = 'test-key'
            models = @{ 'mock-500' = @{ name = 'Mock Retry'; context = 32000; output = 4096; tools = $true } }
        } -Builtin $null
        $model = New-OcModelObject -Provider $provider -Key 'mock-500' -Definition $provider.models['mock-500']
        $result = Invoke-OcChat -Provider $provider -Model $model -Messages @(@{ role = 'user'; content = 'retry' }) `
            -Tools @() -Options @{ RequestTimeout = 30; ChunkTimeout = 30 }
        Assert-Equal 'Hello from mock.' $result.text
    }

    Run-Test 'http: anthropic streaming text' {
        $provider = Normalize-OcProvider -Id 'mock-anthropic' -Raw @{
            type = 'anthropic'
            baseURL = "http://127.0.0.1:$($mockServer.Port)"
            apiKey = 'test-key'
            models = @{ 'mock-text' = @{ name = 'Mock Claude'; context = 200000; output = 4096; tools = $true } }
        } -Builtin $null
        $model = New-OcModelObject -Provider $provider -Key 'mock-text' -Definition $provider.models['mock-text']
        $result = Invoke-OcChat -Provider $provider -Model $model -Messages @(@{ role = 'user'; content = 'hi' }) `
            -Tools @() -Options @{ RequestTimeout = 30; ChunkTimeout = 30 }
        Assert-Equal 'Hello from Anthropic mock.' $result.text
        Assert-Equal 10 $result.usage.input
        Assert-Equal 5 $result.usage.output
    }

    Run-Test 'http: anthropic tool_use' {
        $provider = Normalize-OcProvider -Id 'mock-anthropic' -Raw @{
            type = 'anthropic'
            baseURL = "http://127.0.0.1:$($mockServer.Port)"
            apiKey = 'test-key'
            models = @{ 'mock-tools' = @{ name = 'Mock Claude'; context = 200000; output = 4096; tools = $true } }
        } -Builtin $null
        $model = New-OcModelObject -Provider $provider -Key 'mock-tools' -Definition $provider.models['mock-tools']
        $tools = @(@{
                name        = 'read'
                description = 'Read a file'
                parameters  = @{ type = 'object'; properties = @{ path = @{ type = 'string' } }; required = @('path') }
            })
        $result = Invoke-OcChat -Provider $provider -Model $model -Messages @(@{ role = 'user'; content = 'read' }) `
            -Tools $tools -Options @{ RequestTimeout = 30; ChunkTimeout = 30 }
        Assert-Equal 1 @($result.toolCalls).Count
        Assert-Equal 'read' $result.toolCalls[0].function.name
        Assert-Equal 'note.txt' ((ConvertFrom-OcJsonc -Text $result.toolCalls[0].function.arguments).path)
    }

    Run-Test 'http: databricks env auth uses openai-compatible endpoint' {
        $provider = Normalize-OcProvider -Id 'databricks' -Raw @{
            type = 'databricks'
            auth = 'env'
            host = "http://127.0.0.1:$($mockServer.Port)"
            baseURL = "http://127.0.0.1:$($mockServer.Port)/v1"
            apiKey = 'test-key'
            models = @{ 'mock-text' = @{ name = 'Mock DB'; context = 32000; output = 4096; tools = $true } }
        } -Builtin (Get-OcBuiltinProviders).databricks
        $model = New-OcModelObject -Provider $provider -Key 'mock-text' -Definition $provider.models['mock-text']
        $result = Invoke-OcChat -Provider $provider -Model $model -Messages @(@{ role = 'user'; content = 'hi' }) `
            -Tools @() -Options @{ RequestTimeout = 30; ChunkTimeout = 30 }
        Assert-Equal 'Hello from mock.' $result.text
    }

    Run-Test 'http: model discovery' {
        $provider = Normalize-OcProvider -Id 'mock' -Raw @{
            type = 'openai'
            baseURL = "http://127.0.0.1:$($mockServer.Port)/v1"
            apiKey = 'test-key'
            models = @{}
        } -Builtin $null
        $models = @(Get-OcOpenAiModels -Provider $provider)
        Assert-True ($models.Count -ge 2)
        Assert-True (@($models | Where-Object { $_.id -eq 'mock-text' }).Count -eq 1)
    }

    Run-Test 'databricks: endpoint discovery' {
        $provider = Normalize-OcProvider -Id 'databricks' -Raw @{
            type = 'databricks'
            auth = 'env'
            host = "http://127.0.0.1:$($mockServer.Port)"
            baseURL = "http://127.0.0.1:$($mockServer.Port)/v1"
            apiKey = 'test-key'
            models = @{}
        } -Builtin (Get-OcBuiltinProviders).databricks

        $models = @(Get-OcDatabricksModels -Provider $provider -ForceRefresh)
        Assert-Equal 1 $models.Count
        Assert-Equal 'db-chat' $models[0].id
        Assert-Equal 64000 $models[0].context
    }

    function New-OcMockProject {
        param([string]$Name, [switch]$WithMcp)
        $project = Join-Path $env:OPENCODE_PS_HOME $Name
        New-Item -ItemType Directory -Force -Path $project | Out-Null

        $config = @{
            model       = 'mock/mock-tools'
            providers   = @{
                mock = @{
                    type    = 'openai'
                    baseURL = "http://127.0.0.1:$($mockServer.Port)/v1"
                    apiKey  = 'test-key'
                    models  = @{
                        'mock-tools' = @{ name = 'Mock Tools'; context = 32000; output = 4096; tools = $true }
                        'mock-text'  = @{ name = 'Mock Text'; context = 32000; output = 4096; tools = $true }
                    }
                }
            }
            permissions = @{ bash = 'allow' }
            ui          = @{ banner = $false }
        }
        if ($WithMcp) {
            $config.mcp = @{
                echo = @{
                    command = 'powershell'
                    args    = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'mock-mcp-server.ps1'))
                    cwd     = $project
                    timeout = 20000
                }
            }
        }

        $json = ConvertTo-OcJson -InputObject $config -Pretty
        Write-OcTextFile -Path (Join-Path $project 'opencode.json') -Text $json
        [void](Initialize-OcConfig -Options @{ Project = $project; Config = $null; Model = $null; Agent = $null })
        $script:CurrentAgent = 'build'
        return $project
    }

    Run-Test 'wizard: configure existing provider and choose model' {
        $project = New-OcMockProject 'wizard-existing-project'
        $script:Session = $null
        $config = Get-OcConfig
        $baseURL = "http://127.0.0.1:$($mockServer.Port)/v1"
        $config.providers['ollama'].baseURL = $baseURL
        $config.providers['ollama'].models = @{}
        $config.providers['ollama'].requiresKey = $false

        $script:OcConnectAnswers = New-Object System.Collections.Queue
        foreach ($answer in @($baseURL, '1', 'n')) {
            $script:OcConnectAnswers.Enqueue($answer)
        }
        $script:OcConnectPromptOverride = {
            param($prompt, $secret)
            if ($script:OcConnectAnswers.Count -eq 0) { return '' }
            return [string]$script:OcConnectAnswers.Dequeue()
        }

        try {
            Connect-OcProviderInteractive -ProviderId 'ollama'
        }
        finally {
            $script:OcConnectPromptOverride = $null
        }

        Assert-Equal 0 $script:OcConnectAnswers.Count
        $config = Get-OcConfig
        Assert-Equal 'ollama/mock-text' $config.model
        Assert-True ($config.providers['ollama'].models.ContainsKey('mock-text'))

        $saved = Read-OcJsonFile -Path (Get-OcUserConfigPath)
        Assert-Equal 'ollama/mock-text' $saved.model
        Assert-Equal $baseURL $saved.providers['ollama'].baseURL
    }

    Run-Test 'model: global picker' {
        $project = New-OcMockProject 'model-picker-project'
        $script:Session = $null
        $script:OcConnectAnswers = New-Object System.Collections.Queue
        $script:OcConnectAnswers.Enqueue('1')
        $script:OcConnectPromptOverride = {
            param($prompt, $secret)
            if ($script:OcConnectAnswers.Count -eq 0) { return '' }
            return [string]$script:OcConnectAnswers.Dequeue()
        }
        try {
            $selected = Select-OcGlobalModel
        }
        finally {
            $script:OcConnectPromptOverride = $null
        }

        Assert-Equal 0 $script:OcConnectAnswers.Count
        Assert-Equal 'mock/mock-text' $selected.display
        Assert-Equal 'mock/mock-text' (Get-OcConfig).model
        $saved = Read-OcJsonFile -Path (Get-OcUserConfigPath)
        Assert-Equal 'mock/mock-text' $saved.model
    }

    Run-Test 'provider: connection test' {
        $project = New-OcMockProject 'connection-test-project'
        $config = Get-OcConfig
        Assert-True (Test-OcProviderConnection -Provider $config.providers['mock'] -ModelId 'mock-text' -Timeout 10)
    }

    Run-Test 'agent: compaction summarizes old messages' {
        $project = New-OcMockProject 'compact-project'
        $session = New-OcSession -ProjectRoot $project -Model 'mock/mock-tools' -Agent 'build'
        Set-OcSession -Session $session -Path (Get-OcSessionPath -ProjectRoot $project -Id $session.id)

        $messages = @(@{ role = 'system'; content = 'system prompt' })
        for ($index = 0; $index -lt 20; $index++) {
            $role = 'user'
            if ($index % 2 -eq 1) { $role = 'assistant' }
            $messages += @{ role = $role; content = "message $index" }
        }

        $model = Get-OcCurrentModel -AgentName 'build'
        $compacted = @(Invoke-OcCompaction -Messages $messages -Model $model -Force)
        Assert-True ($compacted.Count -le 15) "expected <= 15 messages, got $($compacted.Count)"
        Assert-True (@($compacted | Where-Object { [string]$_.content -match 'conversation_summary' }).Count -ge 1)
    }

    Run-Test 'agent: subagent executes read-only task' {
        $project = New-OcMockProject 'subagent-project'
        Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text 'alpha beta'
        $session = New-OcSession -ProjectRoot $project -Model 'mock/mock-tools' -Agent 'explore'
        Set-OcSession -Session $session -Path (Get-OcSessionPath -ProjectRoot $project -Id $session.id)

        $result = Invoke-OcSubagent -Description 'read note' -Prompt 'read note.txt and report' -AgentName 'explore'
        Assert-Match 'MOCK_TOOL_OK' ([string]$result)
        Assert-Match 'alpha beta' ([string]$result)
    }

    Run-Test 'agent: review subagent executes read-only task' {
        $project = New-OcMockProject 'review-project'
        Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text 'alpha beta'
        $session = New-OcSession -ProjectRoot $project -Model 'mock/mock-tools' -Agent 'review'
        Set-OcSession -Session $session -Path (Get-OcSessionPath -ProjectRoot $project -Id $session.id)

        $result = Invoke-OcSubagent -Description 'review note' -Prompt 'review note.txt and report' -AgentName 'review'
        Assert-Match 'MOCK_TOOL_OK' ([string]$result)
        Assert-Match 'alpha beta' ([string]$result)
    }

    Run-Test 'agent: parallel tasks' {
        $project = New-OcMockProject 'parallel-project'
        Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text 'alpha beta'

        $result = Invoke-OcTool -Name 'tasks' -Arguments @{
            tasks = @(
                @{ description = 'explore-note'; prompt = 'read note.txt'; agent = 'explore' },
                @{ description = 'review-note'; prompt = 'read note.txt'; agent = 'review' }
            )
        } -SkipPermission

        $text = [string]$result
        Assert-Match '### explore-note' $text
        Assert-Match '### review-note' $text
        Assert-True (([regex]::Matches($text, 'MOCK_TOOL_OK')).Count -ge 2)
    }

    Run-Test 'mcp: initialize, list and call tool' {
        $project = New-OcMockProject 'mcp-project' -WithMcp
        $script:CurrentAgent = 'build'
        Initialize-OcTools
        Initialize-OcMcpServers
        try {
            $status = @(Get-OcMcpStatus)
            Assert-True ($status.Count -ge 1)
            Assert-True ($status[0].tools -ge 1)
            $result = Invoke-OcTool -Name 'mcp__echo__echo' -Arguments @{ text = 'hi' } -SkipPermission
            Assert-Match 'MCP_ECHO: hi' ([string]$result)
        }
        finally {
            Stop-OcMcpServers
        }
    }

    Run-Test 'agent: -Run executes a full tool loop' {
        $project = New-OcMockProject 'run-project'
        Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text 'alpha beta'

        $stdout = Join-Path $env:OPENCODE_PS_HOME 'run-stdout.txt'
        $stderr = Join-Path $env:OPENCODE_PS_HOME 'run-stderr.txt'
        $entry = Join-Path $root 'True_Opencode_Powershell_Terminal.ps1'
        $process = Start-Process -FilePath 'powershell' -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', $entry,
            '-Run', 'read note.txt',
            '-Project', $project,
            '-Yes', '-NoColor'
        ) -WorkingDirectory $project -PassThru -Wait -RedirectStandardOutput $stdout -RedirectStandardError $stderr

        $text = ''
        if (Test-Path -LiteralPath $stdout) { $text = [System.IO.File]::ReadAllText($stdout) }
        $errorText = ''
        if (Test-Path -LiteralPath $stderr) { $errorText = [System.IO.File]::ReadAllText($stderr) }

        Assert-Equal 0 $process.ExitCode ("run failed: " + $errorText)
        Assert-Match 'MOCK_TOOL_OK' $text
        Assert-Match 'alpha beta' $text
    }

    Run-Test 'agent: -Json emits JSONL events' {
        $project = New-OcMockProject 'json-project'
        Write-OcTextFile -Path (Join-Path $project 'note.txt') -Text 'alpha beta'

        $stdout = Join-Path $env:OPENCODE_PS_HOME 'json-stdout.txt'
        $stderr = Join-Path $env:OPENCODE_PS_HOME 'json-stderr.txt'
        $entry = Join-Path $root 'True_Opencode_Powershell_Terminal.ps1'
        $process = Start-Process -FilePath 'powershell' -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', $entry,
            '-Run', 'read note.txt',
            '-Project', $project,
            '-Yes', '-NoColor', '-Json'
        ) -WorkingDirectory $project -PassThru -Wait -RedirectStandardOutput $stdout -RedirectStandardError $stderr

        $errorText = ''
        if (Test-Path -LiteralPath $stderr) { $errorText = [System.IO.File]::ReadAllText($stderr) }
        Assert-Equal 0 $process.ExitCode ("json run failed: " + $errorText)

        $events = @()
        foreach ($line in [System.IO.File]::ReadAllLines($stdout)) {
            if ($line.Trim().StartsWith('{')) {
                $events += ($line | ConvertFrom-Json)
            }
        }
        $results = @($events | Where-Object { $_.type -eq 'result' })
        Assert-Equal 1 $results.Count
        Assert-Match 'MOCK_TOOL_OK' ([string]$results[0].text)
        Assert-True (@($events | Where-Object { $_.type -eq 'tool' }).Count -ge 1)
    }

    Run-Test 'repl: startup, /status and /exit' {
        $project = New-OcMockProject 'repl-project'
        $inputFile = Join-Path $env:OPENCODE_PS_HOME 'repl-input.txt'
        $stdout = Join-Path $env:OPENCODE_PS_HOME 'repl-stdout.txt'
        $stderr = Join-Path $env:OPENCODE_PS_HOME 'repl-stderr.txt'
        [System.IO.File]::WriteAllText($inputFile, "/status`n/exit`n", (New-Object System.Text.UTF8Encoding($false)))

        $oldNoReadline = $env:OPENCODE_PS_NO_PSREADLINE
        $env:OPENCODE_PS_NO_PSREADLINE = '1'
        try {
            $entry = Join-Path $root 'True_Opencode_Powershell_Terminal.ps1'
            $process = Start-Process -FilePath 'powershell' -ArgumentList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass',
                '-File', $entry,
                '-Project', $project,
                '-NoColor'
            ) -WorkingDirectory $project -PassThru -Wait `
                -RedirectStandardInput $inputFile -RedirectStandardOutput $stdout -RedirectStandardError $stderr
            $exitCode = $process.ExitCode
        }
        finally {
            if ($null -eq $oldNoReadline) { Remove-Item Env:\OPENCODE_PS_NO_PSREADLINE -ErrorAction SilentlyContinue }
            else { $env:OPENCODE_PS_NO_PSREADLINE = $oldNoReadline }
        }

        $text = [System.IO.File]::ReadAllText($stdout)
        $errorText = ''
        if (Test-Path -LiteralPath $stderr) { $errorText = [System.IO.File]::ReadAllText($stderr) }
        Assert-Equal 0 $exitCode ("repl failed: " + $errorText)
        Assert-Match 'Status' $text
        Assert-Match 'mock/mock-tools' $text
    }
}
finally {
    Stop-OcMockServer -Server $mockServer
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

Write-Host ''
Write-Host ("Tests: {0}  Failed: {1}" -f $script:Tests, $script:Failures)
if ($script:Failures -gt 0) {
    exit 1
}
exit 0
