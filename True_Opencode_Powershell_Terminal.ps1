#Requires -Version 5.1
<#
.SYNOPSIS
    topt - a native PowerShell coding agent.
.DESCRIPTION
    Runs entirely in Windows PowerShell. No node, no opencode.exe.
    Start interactive mode by running this script with no arguments.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\True_Opencode_Powershell_Terminal.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\True_Opencode_Powershell_Terminal.ps1 -Run "explain this repo"
#>
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$Prompt,

    [string]$Run,
    [switch]$Continue,
    [string]$Session,
    [string]$Model,
    [string]$Agent,
    [string]$Config,
    [string]$Project,
    [switch]$TrustProject,
    [switch]$Yes,
    [switch]$ReadOnly,
    [switch]$Json,
    [switch]$Web,
    [int]$WebPort = 7788,
    [int]$MaxToolOutput = -1,
    [int]$MaxToolOutputLines = -1,
    [switch]$DebugLog,
    [switch]$NoColor,
    [switch]$Doctor,
    [switch]$DoctorOnline,
    [switch]$ComputerUse,
    [switch]$Version,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
$modulePath = Join-Path $PSScriptRoot 'src\OpenCodePS.psm1'

# The version shown to the user: a build stamp written at install/release time, else the
# short commit of this checkout. Keeps -Version/-Help consistent with the CLI banner and
# the web UI instead of a hardcoded number.
$toptVersion = ''
$stampPath = Join-Path $PSScriptRoot 'src\Core\build-version.txt'
if (Test-Path -LiteralPath $stampPath) {
    try { $toptVersion = [string]((Get-Content -LiteralPath $stampPath -Raw -ErrorAction Stop)).Trim() } catch { $toptVersion = '' }
}
if (-not $toptVersion) {
    try {
        $toptGit = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($toptGit) {
            $toptOut = @(& $toptGit.Source -C $PSScriptRoot rev-parse --short HEAD 2>$null)
            if ($LASTEXITCODE -eq 0 -and $toptOut.Count -gt 0) { $toptVersion = ([string]$toptOut[0]).Trim() }
        }
    }
    catch { $toptVersion = '' }
}
if (-not $toptVersion) { $toptVersion = '0.1.0' }

if ($Version) {
    Write-Output ('topt ' + $toptVersion)
    exit 0
}

if ($Help) {
    @"
topt $toptVersion - native PowerShell coding agent

Usage:
  .\True_Opencode_Powershell_Terminal.ps1 [options] [task]

Options:
  (no args)             Start interactive REPL
  "task"                Run one task (non-interactive)
  -Run "task"           Run one task (non-interactive)
  -Continue             Resume the latest session
  -Session <id>         Resume a session by id prefix
  -Model <p/m>          Use provider/model for this run
  -Agent plan           Start in plan (read-only) mode
  -Project <path>       Work on another directory
  -Config <path>        Load an extra config file
  -TrustProject         Trust this project: allow its opencode.json to define
                        plugins, MCP servers, permission rules and credentials
  -Yes                  Auto-approve tool permissions
  -ReadOnly             Deny all writes and shell commands
  -Json                 Emit JSONL events in -Run mode
  -Web                  Start the local web UI instead of the REPL
  -WebPort <port>       Web UI port (default 7788)
  -MaxToolOutput <n>    Tool output truncation in characters, 0 = unlimited
                        (default 50000, or options.maxToolOutput in config)
  -MaxToolOutputLines <n>  Tool output truncation in lines, 0 = unlimited
                        (default 2000, or options.maxToolOutputLines in config)
  -Doctor               Offline environment check; no session or model request
  -DoctorOnline         Explicit small API probe (may incur charges)
  -ComputerUse          Enable screenshot + mouse/keyboard tools for this session
                        (interactive CLI only; still gated by permissions/-ReadOnly)
  -DebugLog             Write debug logs
  -NoColor              Disable ANSI colors

Interactive commands:
  /help /model /models /connect /agent /new /sessions /compact
  /undo /todo /memory /skills /skill /plugins /mcp /status /init
  /output <chars> [lines] [readLines]   Tool output limits, 0 = unlimited
  /remember <text> /clear /theme /exit
  !command        Run a PowerShell command directly
  @path           Attach a file to your message
  Ctrl+Enter      Insert a new line
  /               List commands at an empty prompt

Config:
  %USERPROFILE%\.topt\config.json(c)
  .\opencode.json(c), .\.opencode\opencode.json(c)
  See opencode.example.json and README.md.
"@ | Write-Output
    exit 0
}

if (-not (Test-Path -LiteralPath $modulePath)) {
    if (($Doctor -or $DoctorOnline) -and $Json) {
        @{ version = 1; kind = 'doctor'; ok = $false; errors = 1; checks = @(@{ id = 'module'; status = 'error'; message = 'Module file is missing. Reinstall from a trusted release.' }) } | ConvertTo-Json -Depth 10
        exit 1
    }
    if (($Doctor -or $DoctorOnline) -and $Json) {
        @{ version = 1; kind = 'doctor'; ok = $false; errors = 1; readyForChat = $false; checks = @(@{ id = 'module'; status = 'error'; message = 'The topt module is missing. Verify the distribution.' }) } | ConvertTo-Json -Depth 10
        exit 1
    }
    Write-Host "error: module not found at $modulePath" -ForegroundColor Red
    exit 1
}

try {
    Import-Module $modulePath -Force -ErrorAction Stop -WarningAction SilentlyContinue
}
catch {
    if (($Doctor -or $DoctorOnline) -and $Json) {
        @{ version = 1; kind = 'doctor'; ok = $false; errors = 1; checks = @(@{ id = 'module'; status = 'error'; message = 'Module load failed. Check release integrity and PowerShell compatibility.' }) } | ConvertTo-Json -Depth 10
        exit 1
    }
    if (($Doctor -or $DoctorOnline) -and $Json) {
        @{ version = 1; kind = 'doctor'; ok = $false; errors = 1; readyForChat = $false; checks = @(@{ id = 'module'; status = 'error'; message = 'The topt module could not load. Verify its integrity and PowerShell compatibility.' }) } | ConvertTo-Json -Depth 10
        exit 1
    }
    Write-Host "error: failed to load topt module: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    exit 1
}

if ($Doctor -or $DoctorOnline) {
    if ($Run -or $Web -or ($Prompt -and $Prompt.Count -gt 0)) {
        [Console]::Error.WriteLine('Doctor mode cannot be combined with a task or -Web.')
        exit 2
    }
    $report = Get-OcDoctorReport -Options @{ Project = $Project; Config = $Config; Model = $Model; Agent = $Agent } -Online:$DoctorOnline
    if ($Json) { $report | ConvertTo-Json -Depth 20 }
    else { Write-Output (Format-OcDoctorReport -Report $report) }
    if ($report.errors -gt 0) { exit 1 }
    exit 0
}

$runText = $Run
if (-not $runText -and $Prompt -and $Prompt.Count -gt 0) {
    $runText = ($Prompt -join ' ')
}

$options = @{
    Run       = $runText
    Continue  = [bool]$Continue
    Session   = $Session
    Model     = $Model
    Agent     = $Agent
    Config    = $Config
    Project   = $Project
    TrustProject = [bool]$TrustProject
    Yes       = [bool]$Yes
    ReadOnly  = [bool]$ReadOnly
    Json      = [bool]$Json
    Web       = [bool]$Web
    WebPort   = [int]$WebPort
    MaxToolOutput = [int]$MaxToolOutput
    MaxToolOutputLines = [int]$MaxToolOutputLines
    Debug     = [bool]$DebugLog
    NoColor   = [bool]$NoColor
    ComputerUse = [bool]$ComputerUse
    ScriptDir = $PSScriptRoot
}

try {
    $exitCode = Start-OpenCode -Options $options
    exit ([int]$exitCode)
}
catch {
    Write-Host ''
    Write-Host "fatal: $($_.Exception.Message)" -ForegroundColor Red
    if ($DebugLog) {
        Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    }
    else {
        Write-Host 'Run again with -DebugLog for details.' -ForegroundColor DarkGray
    }
    exit 1
}
