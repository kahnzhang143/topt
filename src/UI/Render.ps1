# Streaming Markdown, code, diff and banner rendering.

function New-OcStreamRenderer {
    param([bool]$ShowThinking = $true)

    return @{
        LineBuffer  = New-Object System.Text.StringBuilder
        ReasonBuffer = New-Object System.Text.StringBuilder
        InCode      = $false
        CodeLang    = ''
        CodeLines   = 0
        ShowThinking = $ShowThinking
        TextSeen    = $false
        ThinkingSeen = $false
        Started     = $false
    }
}

function Format-OcInlineMarkdown {
    param([string]$Text)

    if (-not (Test-OcAnsiEnabled)) { return $Text }
    if ([string]::IsNullOrEmpty($Text)) { return $Text }

    $result = $Text

    $result = [regex]::Replace($result, '`([^`]+)`', {
            param($match)
            return (Get-OcAnsiCode -Color 'code') + $match.Groups[1].Value + (Get-OcAnsiReset)
        })

    $result = [regex]::Replace($result, '\*\*([^*]+)\*\*', {
            param($match)
            return "$([char]27)[1m" + $match.Groups[1].Value + (Get-OcAnsiReset)
        })

    $result = [regex]::Replace($result, '(?<!\*)\*([^*\n]+)\*(?!\*)', {
            param($match)
            return "$([char]27)[3m" + $match.Groups[1].Value + (Get-OcAnsiReset)
        })

    $result = [regex]::Replace($result, '\[([^\]]+)\]\(([^)]+)\)', {
            param($match)
            $label = $match.Groups[1].Value
            $url = $match.Groups[2].Value
            return (Get-OcAnsiCode -Color 'accent') + $label + (Get-OcAnsiReset) + ' (' + $url + ')'
        })

    return $result
}

function Format-OcCodeLine {
    param([string]$Line, [string]$Language)

    if (-not (Test-OcAnsiEnabled)) { return $Line }
    if ([string]::IsNullOrEmpty($Line)) { return $Line }

    $esc = [char]27
    # Build the ANSI pattern from the escape character: PowerShell 5.1 does not
    # expand `e, so a literal "`e[0m" never matched a real colour sequence there.
    $clean = $Line -replace "$esc\[[0-9;]*m", ''
    $pattern = '(?<comment>#.*$|//.*$|--.*$)|(?<string>"(?:[^"\\]|\\.)*"|''(?:[^'']|'''')*'')|(?<number>\b\d+(?:\.\d+)?\b)'

    $result = [regex]::Replace($clean, $pattern, {
            param($match)
            if ($match.Groups['comment'].Success) {
                return (Get-OcAnsiCode -Color 'reasoning') + $match.Value + (Get-OcAnsiReset)
            }
            if ($match.Groups['string'].Success) {
                return (Get-OcAnsiCode -Color 'success') + $match.Value + (Get-OcAnsiReset)
            }
            if ($match.Groups['number'].Success) {
                return (Get-OcAnsiCode -Color 'warning') + $match.Value + (Get-OcAnsiReset)
            }
            return $match.Value
        })

    return $result
}

function Write-OcRenderedLine {
    param($Renderer, [string]$Line)

    if ($Line.TrimStart().StartsWith('```')) {
        if (-not $Renderer.InCode) {
            $Renderer.InCode = $true
            $Renderer.CodeLang = $Line.Trim().Substring(3).Trim()
            $label = $Renderer.CodeLang
            if (-not $label) { $label = 'code' }
            Write-OcColorLine -Text ('  +-- ' + $label) -Color 'border'
        }
        else {
            $Renderer.InCode = $false
            $Renderer.CodeLang = ''
            Write-OcColorLine -Text '  +--' -Color 'border'
        }
        return
    }

    if ($Renderer.InCode) {
        Write-OcRaw ('  | ')
        Write-OcRaw (Format-OcCodeLine -Line $Line -Language $Renderer.CodeLang)
        Write-OcRaw ([Environment]::NewLine)
        return
    }

    $trimmed = $Line.TrimEnd()
    if ($trimmed -eq '') {
        Write-OcRaw ([Environment]::NewLine)
        return
    }

    if ($trimmed -match '^(#{1,6})\s+(.*)$') {
        $level = $Matches[1].Length
        $text = $Matches[2]
        Write-OcRaw ('  ' + (Format-OcInlineMarkdown -Text $text))
        Write-OcRaw ([Environment]::NewLine)
        return
    }

    if ($trimmed -match '^\s*[-*+]\s+(.*)$') {
        $text = $Matches[1]
        Write-OcColor -Text '  - ' -Color 'accent'
        Write-OcRaw ((Format-OcInlineMarkdown -Text $text) + [Environment]::NewLine)
        return
    }

    if ($trimmed -match '^\s*(\d+)\.\s+(.*)$') {
        $number = $Matches[1]
        $text = $Matches[2]
        Write-OcColor -Text ("  $number. ") -Color 'accent'
        Write-OcRaw ((Format-OcInlineMarkdown -Text $text) + [Environment]::NewLine)
        return
    }

    if ($trimmed -match '^>\s?(.*)$') {
        Write-OcColorLine -Text ('  | ' + (Format-OcInlineMarkdown -Text $Matches[1])) -Color 'muted'
        return
    }

    if ($trimmed -match '^-{3,}$') {
        Write-OcColorLine -Text ('  ' + ('-' * 40)) -Color 'border'
        return
    }

    if ($trimmed.StartsWith('|')) {
        Write-OcColorLine -Text ('  ' + $trimmed) -Color 'muted' -NoTranslate
        return
    }

    Write-OcRaw ('  ' + (Format-OcInlineMarkdown -Text $trimmed))
    Write-OcRaw ([Environment]::NewLine)
}

function Write-OcStreamDelta {
    param($Renderer, [string]$Text)

    if ($null -eq $Renderer -or [string]::IsNullOrEmpty($Text)) { return }
    $Renderer.TextSeen = $true
    [void]$Renderer.LineBuffer.Append($Text)
    $buffer = $Renderer.LineBuffer.ToString()
    $lastNewline = $buffer.LastIndexOf("`n")

    if ($lastNewline -ge 0) {
        $complete = $buffer.Substring(0, $lastNewline + 1)
        $rest = $buffer.Substring($lastNewline + 1)
        [void]$Renderer.LineBuffer.Clear()
        [void]$Renderer.LineBuffer.Append($rest)

        $complete = $complete.Replace("`r`n", "`n")
        $lines = @($complete -split "`n")
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
            if ($lines.Count -eq 1) { $lines = @() }
            else { $lines = $lines[0..($lines.Count - 2)] }
        }
        foreach ($line in $lines) {
            Write-OcRenderedLine -Renderer $Renderer -Line $line
        }
    }
}

function Write-OcStreamReasoning {
    param($Renderer, [string]$Text)

    if ($null -eq $Renderer -or [string]::IsNullOrEmpty($Text)) { return }
    if (-not $Renderer.ShowThinking) { return }
    $Renderer.ThinkingSeen = $true

    [void]$Renderer.ReasonBuffer.Append($Text)
    $buffer = $Renderer.ReasonBuffer.ToString()
    $lastNewline = $buffer.LastIndexOf("`n")
    if ($lastNewline -ge 0) {
        $complete = $buffer.Substring(0, $lastNewline + 1)
        $rest = $buffer.Substring($lastNewline + 1)
        [void]$Renderer.ReasonBuffer.Clear()
        [void]$Renderer.ReasonBuffer.Append($rest)

        foreach ($line in @($complete.Replace("`r`n", "`n") -split "`n")) {
            if ($line.Trim()) {
                Write-OcColorLine -Text ('  ~ ' + $line.TrimEnd()) -Color 'reasoning' -NoTranslate
            }
        }
    }
}

function Complete-OcStreamRenderer {
    param($Renderer)

    if ($null -eq $Renderer) { return }
    if ($Renderer.LineBuffer.Length -gt 0) {
        Write-OcRenderedLine -Renderer $Renderer -Line $Renderer.LineBuffer.ToString()
        [void]$Renderer.LineBuffer.Clear()
    }
    if ($Renderer.ReasonBuffer.Length -gt 0) {
        if ($Renderer.ShowThinking -and $Renderer.ReasonBuffer.ToString().Trim()) {
            Write-OcColorLine -Text ('  ~ ' + $Renderer.ReasonBuffer.ToString().TrimEnd()) -Color 'reasoning' -NoTranslate
        }
        [void]$Renderer.ReasonBuffer.Clear()
    }
    if ($Renderer.InCode) {
        Write-OcColorLine -Text '  +--' -Color 'border'
        $Renderer.InCode = $false
    }
    Write-OcRaw ([Environment]::NewLine)
}

function Write-OcToolStart {
    param([string]$Name, $Arguments, [string]$Source = 'builtin')

    $summary = Format-OcToolArgs -Name $Name -Arguments $Arguments
    if ($summary.Length -gt 160) { $summary = $summary.Substring(0, 160) + '...' }
    $label = $Name
    if ($Source -eq 'mcp') { $label = 'mcp' }
    elseif ($Source -eq 'plugin') { $label = 'plugin' }

    Write-OcBlankLine
    Write-OcColor -Text '  * ' -Color 'accent'
    Write-OcColor -Text $label -Color 'tool' -Bold
    if ($summary) {
        Write-OcColor -Text ('  ' + $summary) -Color 'muted' -NoTranslate
    }
    Write-OcRaw ([Environment]::NewLine)
}

function Write-OcToolResult {
    param([string]$Text, [string]$ToolName = '')

    $preview = [string]$Text
    if ($preview.Length -gt 300) { $preview = $preview.Substring(0, 300) + '...' }
    $isError = $preview -match '^(Tool .* failed|Permission denied|Unknown tool|Tool .* is missing)'
    $color = if ($isError) { 'error' } else { 'muted' }

    $lines = @($preview -split "`r?`n")
    $first = $lines[0]
    if ($first.Length -gt 160) { $first = $first.Substring(0, 160) + '...' }
    Write-OcColorLine -Text ('    -> ' + $first) -Color $color -NoTranslate
    if ($lines.Count -gt 1) {
        Write-OcColorLine -Text ('    ' + (Get-OcText '({0} more line(s))' ($lines.Count - 1))) -Color 'border' -NoTranslate
    }
}

function Write-OcTodoPanel {
    param($Todos)

    $items = @($Todos)
    if ($items.Count -eq 0) {
        Write-OcInfo 'No todos.'
        return
    }
    Write-OcColorLine -Text '  Todos' -Color 'accent' -Bold
    foreach ($todo in $items) {
        $mark = '[ ]'
        $color = 'muted'
        switch ([string]$todo.status) {
            'in_progress' { $mark = '[~]'; $color = 'warning' }
            'completed' { $mark = '[x]'; $color = 'success' }
            'cancelled' { $mark = '[-]'; $color = 'border' }
        }
        Write-OcColorLine -Text ("  $mark " + [string]$todo.content) -Color $color -NoTranslate
    }
}

function Write-OcBanner {
    param([string]$ModelDisplay, [string]$ProjectRoot)

    $config = Get-OcConfig
    if ($config.ui -and $config.ui.banner -eq $false) { return }

    $art = @(
        ' _____ ___  ____ _____',
        '|_   _/ _ \|  _ \_   _|',
        '  | || | | | |_) || |',
        '  | || |_| |  __/ | |',
        '  |_| \___/|_|    |_|'
    )
    Write-OcBlankLine
    foreach ($line in $art) {
        Write-OcColorLine -Text $line -Color 'accent'
    }
    Write-OcBlankLine
    Write-OcColor -Text '  topt ' -Color 'accent' -Bold
    Write-OcColorLine -Text $script:OcVersion -Color 'muted'
    if ($ModelDisplay) {
        Write-OcColor -Text '  model ' -Color 'border'
        Write-OcColorLine -Text $ModelDisplay -Color 'success'
    }
    else {
        Write-OcColorLine -Text '  model not configured - run /connect and /model' -Color 'warning'
    }
    Write-OcColor -Text '  project ' -Color 'border'
    Write-OcColorLine -Text $ProjectRoot -Color 'muted'
    Write-OcColorLine -Text '  Type / for the command menu, /exit to quit, Ctrl+Enter for a new line' -Color 'border'
    Write-OcBlankLine
}

# A single console line that keeps moving while a blocking call runs, so a long
# model request or tool call cannot be mistaken for a hang. It only draws after
# DelayMs, and only in an interactive terminal: the caller stops it before
# printing anything else, which keeps the line from being torn.
# The spinner only makes sense on a real terminal: with redirected stdout the
# carriage-return redraw would land in a log file as garbage.
function Test-OcSpinnerTerminal {
    try {
        return (-not [Console]::IsOutputRedirected)
    }
    catch {
        return $false
    }
}

function Start-OcSpinner {
    param([string]$Label = 'working', [int]$DelayMs = 400)

    if ($script:OcOutputMode -ne 'interactive') { return $null }
    if (-not $Label) { $Label = 'working' }

    $shared = [hashtable]::Synchronized(@{
            Stop   = $false
            Label  = [string]$Label
            Frames = @('|', '/', '-', '\')
            Drew   = $false
            Width  = 0
        })

    $powerShell = [powershell]::Create()
    [void]$powerShell.AddScript({
            param($Shared, $DelayMs)

            Start-Sleep -Milliseconds $DelayMs
            $started = Get-Date
            $index = 0
            while (-not $Shared.Stop) {
                $seconds = [int]((Get-Date) - $started).TotalSeconds
                $frame = $Shared.Frames[$index % $Shared.Frames.Count]
                $index++
                $text = '  ' + $frame + ' ' + $Shared.Label + ' ' + $seconds + 's'
                $Shared.Width = $text.Length + 2
                $Shared.Drew = $true
                [Console]::Out.Write("`r" + $text + '  ')
                Start-Sleep -Milliseconds 120
            }
        }).AddArgument($shared).AddArgument($DelayMs)

    return @{
        Shared     = $shared
        PowerShell = $powerShell
        Handle     = $powerShell.BeginInvoke()
        Done       = $false
    }
}

function Stop-OcSpinner {
    param($Spinner)

    if ($null -eq $Spinner) { return }
    if ($Spinner.Done) { return }
    $Spinner.Done = $true

    try { $Spinner.Shared.Stop = $true } catch { }
    try { $null = $Spinner.PowerShell.EndInvoke($Spinner.Handle) } catch { }
    try { $Spinner.PowerShell.Dispose() } catch { }

    if (-not $Spinner.Shared.Drew) { return }
    try {
        if ($script:OcAnsiEnabled) {
            [Console]::Out.Write("`r$([char]27)[2K")
        }
        else {
            [Console]::Out.Write("`r" + (' ' * [Math]::Max(1, [int]$Spinner.Shared.Width)) + "`r")
        }
    }
    catch { }
}
