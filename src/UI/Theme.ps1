# ANSI theme and low-level console output.

$script:OcAnsiEnabled = $false
$script:OcThemeName = 'dark'
$script:OcColorMap = @{}
$script:OcOutputMode = 'interactive'

function Set-OcOutputMode {
    param([string]$Mode)
    if ($Mode -in @('interactive', 'run', 'json')) { $script:OcOutputMode = $Mode }
}

function Write-OcModeLine {
    param([string]$Text, [string]$Color)
    if ($script:OcDiagnosticQuiet) { return }
    if ($script:OcOutputMode -eq 'interactive') {
        Write-OcColorLine -Text $Text -Color $Color
    }
    else {
        [Console]::Error.WriteLine($Text)
    }
}

function Initialize-OcTheme {
    param(
        [string]$Theme = 'dark',
        [bool]$NoColor = $false
    )

    $script:OcThemeName = if ($Theme) { $Theme } else { 'dark' }
    $supportsAnsi = $false
    try {
        $supportsAnsi = [bool]$Host.UI.SupportsVirtualTerminal
    }
    catch {
        $supportsAnsi = $false
    }
    if (-not $supportsAnsi) {
        $supportsAnsi = [bool]($env:WT_SESSION -or $env:TERM_PROGRAM -or $env:ANSICON)
    }
    if ($NoColor -or $env:NO_COLOR) {
        $script:OcAnsiEnabled = $false
    }
    else {
        $script:OcAnsiEnabled = $supportsAnsi
    }

    $dark = @{
        reset      = 0
        bold       = 1
        dim        = 2
        italic     = 3
        underline  = 4
        red        = 31
        green      = 32
        yellow     = 33
        blue       = 34
        magenta    = 35
        cyan       = 36
        white      = 37
        gray       = 90
        accent     = 36
        success    = 32
        error      = 31
        warning    = 33
        muted      = 90
        user       = 36
        assistant  = 37
        tool       = 35
        reasoning  = 90
        diffAdd    = 32
        diffDel    = 31
        diffHunk   = 36
        code       = 33
        border     = 90
        prompt     = 36
    }

    $light = @{
        reset      = 0
        bold       = 1
        dim        = 2
        italic     = 3
        underline  = 4
        red        = 31
        green      = 32
        yellow     = 33
        blue       = 34
        magenta    = 35
        cyan      = 36
        white      = 30
        gray       = 90
        accent     = 34
        success    = 32
        error      = 31
        warning    = 33
        muted      = 90
        user       = 34
        assistant  = 30
        tool       = 35
        reasoning  = 90
        diffAdd    = 32
        diffDel    = 31
        diffHunk   = 34
        code       = 33
        border     = 90
        prompt     = 34
    }

    if ($script:OcThemeName -eq 'light') { $script:OcColorMap = $light }
    else { $script:OcColorMap = $dark }

    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    }
    catch {
        # Some hosts do not allow changing the console encoding.
    }
}

function Test-OcAnsiEnabled {
    return $script:OcAnsiEnabled
}

function Set-OcTheme {
    param([string]$Theme)
    Initialize-OcTheme -Theme $Theme -NoColor:(-not $script:OcAnsiEnabled)
}

function Get-OcAnsiCode {
    param([string]$Color)
    if (-not $script:OcAnsiEnabled) { return '' }
    if (-not $Color) { return '' }
    $code = $script:OcColorMap[$Color]
    if ($null -eq $code) { return '' }
    return "$([char]27)[$($code)m"
}

function Get-OcAnsiReset {
    if (-not $script:OcAnsiEnabled) { return '' }
    return "$([char]27)[0m"
}

function Write-OcRaw {
    param([string]$Text)
    if ($null -eq $Text) { return }
    [Console]::Write($Text)
}

function Write-OcColor {
    param(
        [string]$Text,
        [string]$Color,
        [switch]$Bold,
        [switch]$NoTranslate
    )

    if ($null -eq $Text) { return }
    if (-not $NoTranslate) { $Text = Convert-OcUiText -Text $Text }
    if (-not $script:OcAnsiEnabled -or (-not $Color -and -not $Bold)) {
        [Console]::Write($Text)
        return
    }

    $prefix = ''
    if ($Bold) { $prefix += "$([char]27)[1m" }
    if ($Color) { $prefix += (Get-OcAnsiCode -Color $Color) }
    [Console]::Write($prefix + $Text + (Get-OcAnsiReset))
}

function Write-OcColorLine {
    param(
        [string]$Text = '',
        [string]$Color,
        [switch]$Bold,
        [switch]$NoTranslate
    )
    Write-OcColor -Text $Text -Color $Color -Bold:$Bold -NoTranslate:$NoTranslate
    [Console]::Write([Environment]::NewLine)
}

function Write-OcBlankLine {
    [Console]::Write([Environment]::NewLine)
}

function Clear-OcLine {
    if ($script:OcAnsiEnabled) {
        [Console]::Write("`r$([char]27)[2K")
    }
    else {
        [Console]::Write("`r" + (' ' * 40) + "`r")
    }
}

function Write-OcStatusLine {
    param(
        [string]$Model,
        [int]$ContextUsed,
        [int]$ContextLimit,
        [double]$Seconds,
        [int]$InputTokens,
        [int]$OutputTokens,
        [int]$CacheReadTokens = 0,
        [string]$SessionId
    )

    $parts = @()
    if ($Model) { $parts += $Model }
    if ($ContextLimit -gt 0) {
        $percent = [Math]::Min(100, [Math]::Round(($ContextUsed / [double]$ContextLimit) * 100))
        $parts += (Get-OcText 'ctx {0}%' $percent)
    }
    if ($Seconds -gt 0) { $parts += (Format-OcDuration -Seconds $Seconds) }
    if ($InputTokens -gt 0 -or $OutputTokens -gt 0) {
        $parts += (Get-OcText 'tok {0}/{1}' @($InputTokens, $OutputTokens))
    }
    if ($CacheReadTokens -gt 0 -and $InputTokens -gt 0) {
        $percent = [Math]::Min(100, [Math]::Round(($CacheReadTokens / [double]($InputTokens + $CacheReadTokens)) * 100))
        $parts += (Get-OcText 'cache {0}%' $percent)
    }
    if ($SessionId) { $parts += $SessionId }

    Write-OcBlankLine
    Write-OcColorLine -Text ('  ' + ($parts -join '  |  ')) -Color 'muted' -NoTranslate
}

function Write-OcError {
    param([string]$Message)
    $Message = Convert-OcUiText -Text $Message
    Write-OcModeLine -Text ("  x " + $Message) -Color 'error'
}

function Write-OcWarning {
    param([string]$Message)
    $Message = Convert-OcUiText -Text $Message
    Write-OcModeLine -Text ("  ! " + $Message) -Color 'warning'
}

function Write-OcSuccess {
    param([string]$Message)
    $Message = Convert-OcUiText -Text $Message
    Write-OcModeLine -Text ("  + " + $Message) -Color 'success'
}

function Write-OcInfo {
    param([string]$Message)
    $Message = Convert-OcUiText -Text $Message
    Write-OcModeLine -Text ("  . " + $Message) -Color 'muted'
}
