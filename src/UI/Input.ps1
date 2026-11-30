# PSReadLine integration, history, multiline input and @file completion.

$script:InputReady = $false
$script:OriginalHistoryPath = $null
$script:OriginalTabExpansion2 = $null
$script:GlobalTabExpansionDefined = $false
$script:SlashHandlerBound = $false

function Initialize-OcInput {
    if ($env:OPENCODE_PS_NO_PSREADLINE -eq '1') {
        Write-OcLog -Level 'INFO' -Message 'PSReadLine disabled by OPENCODE_PS_NO_PSREADLINE'
        return
    }

    try {
        Import-Module PSReadLine -ErrorAction Stop
    }
    catch {
        Write-OcWarning 'PSReadLine is not available; falling back to Read-Host.'
        return
    }

    try {
        $options = Get-PSReadLineOption
        $script:OriginalHistoryPath = $options.HistorySavePath
        $historyPath = Join-Path (Get-OcDataDir) 'history.txt'
        Set-PSReadLineOption -HistorySavePath $historyPath -HistorySaveStyle SaveIncrementally -MaximumHistoryCount 2000
    }
    catch {
        Write-OcLog -Level 'WARN' -Message "PSReadLine history setup failed: $($_.Exception.Message)"
    }

    try {
        $existing = Get-Command TabExpansion2 -ErrorAction SilentlyContinue
        if ($existing -and $existing.ScriptBlock) {
            $script:OriginalTabExpansion2 = $existing.ScriptBlock
        }
        $global:OcOriginalTabExpansion2 = $script:OriginalTabExpansion2
        $global:OcTabCompleter = {
            param($line, $cursor)
            Get-OcTabCompletion -Line $line -Cursor $cursor
        }.GetNewClosure()

        function global:TabExpansion2 {
            param($line, $cursor)
            try {
                $results = @(& $global:OcTabCompleter $line $cursor)
                if ($results.Count -gt 0) { return $results }
            }
            catch { }
            if ($global:OcOriginalTabExpansion2) {
                return (& $global:OcOriginalTabExpansion2 $line $cursor)
            }
            return @()
        }
        $script:GlobalTabExpansionDefined = $true
    }
    catch {
        Write-OcLog -Level 'WARN' -Message "Tab completion setup failed: $($_.Exception.Message)"
    }

    try {
        Set-PSReadLineKeyHandler -Chord '/' -ScriptBlock {
            param($key, $arg)

            $line = ''
            $cursor = 0
            [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)

            $before = ''
            if ($null -ne $line -and $cursor -gt 0) {
                $before = $line.Substring(0, [Math]::Min($cursor, $line.Length))
            }

            [Microsoft.PowerShell.PSConsoleReadLine]::Insert('/')

            if ([string]::IsNullOrWhiteSpace($before)) {
                try {
                    [Microsoft.PowerShell.PSConsoleReadLine]::MenuComplete($key, $arg)
                }
                catch {
                    Write-OcLog -Level 'WARN' -Message "Slash menu failed: $($_.Exception.Message)"
                }
            }
        }
        $script:SlashHandlerBound = $true
    }
    catch {
        Write-OcLog -Level 'WARN' -Message "Slash menu setup failed: $($_.Exception.Message)"
    }

    $script:InputReady = $true
}

function Restore-OcInput {
    if ($script:OriginalHistoryPath) {
        try { Set-PSReadLineOption -HistorySavePath $script:OriginalHistoryPath } catch { }
    }
    if ($script:GlobalTabExpansionDefined) {
        try {
            if ($script:OriginalTabExpansion2) {
                Set-Item -Path function:global:TabExpansion2 -Value $script:OriginalTabExpansion2 -Force
            }
            else {
                Remove-Item -Path function:global:TabExpansion2 -ErrorAction SilentlyContinue
            }
        }
        catch { }
        Remove-Variable -Name OcTabCompleter -Scope Global -ErrorAction SilentlyContinue
        Remove-Variable -Name OcOriginalTabExpansion2 -Scope Global -ErrorAction SilentlyContinue
        $script:GlobalTabExpansionDefined = $false
    }
    if ($script:SlashHandlerBound) {
        try { Set-PSReadLineKeyHandler -Chord '/' -Function SelfInsert } catch { }
        $script:SlashHandlerBound = $false
    }
    $script:InputReady = $false
}

function Read-OcUserInput {
    param([string]$Prompt = '>')

    if (-not $script:InputReady) {
        return (Read-Host -Prompt $Prompt)
    }

    Write-OcColor -Text ($Prompt + ' ') -Color 'prompt' -Bold
    try {
        $line = [Microsoft.PowerShell.PSConsoleReadLine]::ReadLine($Host.Runspace, $ExecutionContext)
    }
    catch {
        Write-OcBlankLine
        return ''
    }

    if ($null -eq $line) { return $null }

    while ($line -match '\\$') {
        $line = $line.Substring(0, $line.Length - 1)
        Write-OcColor -Text ('... ') -Color 'prompt'
        try {
            $next = [Microsoft.PowerShell.PSConsoleReadLine]::ReadLine($Host.Runspace, $ExecutionContext)
        }
        catch {
            break
        }
        if ($null -eq $next) { break }
        $line = $line + "`n" + $next
    }

    return $line
}

function Read-OcPasteInput {
    $lines = @()
    Write-OcInfo 'Paste mode: finish with a single dot (.) on its own line.'
    while ($true) {
        $line = Read-OcUserInput -Prompt '...'
        if ($null -eq $line) { break }
        if ($line -eq '.') { break }
        $lines += $line
    }
    return ($lines -join "`n")
}

function Expand-OcFileMentions {
    param([string]$Text)

    $result = @{ Text = $Text; Original = $Text; Files = @() }
    if ([string]::IsNullOrEmpty($Text)) { return $result }

    $pattern = '(?<![\w])@(?:"([^"]+)"|''([^'']+)''|(\S+))'
    $matches = [regex]::Matches($Text, $pattern)
    if ($matches.Count -eq 0) { return $result }

    $projectRoot = Get-OcProjectRoot
    $attachments = @()
    $files = @()
    $budget = 200000

    foreach ($match in $matches) {
        $pathValue = ''
        for ($index = 1; $index -le 3; $index++) {
            if ($match.Groups[$index].Success -and $match.Groups[$index].Value) {
                $pathValue = $match.Groups[$index].Value
                break
            }
        }
        if (-not $pathValue) { continue }
        if ($pathValue -match '^https?://') { continue }

        $pathValue = $pathValue.TrimEnd(',', ';', ':')
        $path = $null
        try { $path = Resolve-OcPath -Path $pathValue -Base $projectRoot } catch { continue }
        if (-not $path -or -not (Test-Path -LiteralPath $path)) { continue }
        $item = Get-Item -LiteralPath $path
        if ($item.PSIsContainer) { continue }
        if (Test-OcBinaryFile -Path $path) { continue }
        if ($item.Length -gt 100KB) { continue }
        if ($budget -le 0) { break }

        try {
            $info = Read-OcTextFile -Path $path
        }
        catch {
            continue
        }
        $content = $info.Text
        if ($content.Length -gt $budget) { $content = $content.Substring(0, $budget) + "`n[truncated]" }
        $budget -= $content.Length
        $content = $content.Replace('</file>', '<\/file>')
        $relative = Format-OcPath -Path $path -Root $projectRoot
        $attachments += "<file path=`"$relative`">`n$content`n</file>"
        $files += $relative
    }

    if ($attachments.Count -gt 0) {
        $result.Text = $Text + "`n`n" + ($attachments -join "`n")
        $result.Files = $files
    }
    return $result
}

function New-OcCompletionResult {
    param(
        [string]$Text,
        [string]$Display,
        [string]$Type = 'ParameterValue',
        [string]$ToolTip = ''
    )

    return New-Object System.Management.Automation.CompletionResult($Text, $Display, $Type, $ToolTip)
}

function Get-OcTabCompletion {
    param([string]$Line, [int]$Cursor)

    $before = ''
    if ($Line -and $Cursor -gt 0) {
        $before = $Line.Substring(0, [Math]::Min($Cursor, $Line.Length))
    }
    if (-not $before) { return @() }

    $tokenMatch = [regex]::Match($before, '(?<token>\S*)$')
    $token = $tokenMatch.Groups['token'].Value

    if ($before -match '^\s*/model\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        return @(Get-OcAvailableModels | Where-Object { $_.display -like "$prefix*" } | Select-Object -First 100 | ForEach-Object {
                New-OcCompletionResult -Text ($_.display + ' ') -Display $_.display -Type 'ParameterValue' -ToolTip $_.name
            })
    }

    if ($before -match '^\s*/connect\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        $config = Get-OcConfig
        return @($config.providers.Keys | Where-Object { $_ -like "$prefix*" } | ForEach-Object {
                New-OcCompletionResult -Text ($_ + ' ') -Display $_ -Type 'ParameterValue'
            })
    }

    if ($before -match '^\s*/agent\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        $config = Get-OcConfig
        return @($config.agents.Keys | Where-Object { $_ -like "$prefix*" } | ForEach-Object {
                New-OcCompletionResult -Text ($_ + ' ') -Display $_ -Type 'ParameterValue'
            })
    }

    if ($before -match '^\s*/skill\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        try {
            return @(Get-OcSkills | Where-Object { $_.name -like "$prefix*" } | ForEach-Object {
                    New-OcCompletionResult -Text ($_.name + ' ') -Display $_.name -Type 'ParameterValue' -ToolTip $_.description
                })
        }
        catch {
            return @()
        }
    }

    if ($before -match '^\s*/theme\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        return @(@('dark', 'light') | Where-Object { $_ -like "$prefix*" } | ForEach-Object {
                New-OcCompletionResult -Text ($_ + ' ') -Display $_ -Type 'ParameterValue'
            })
    }

    if ($token.StartsWith('/') -and $before.Trim() -eq $token) {
        return @(Get-OcSlashCommandList | Where-Object { $_.name -like "$token*" } | ForEach-Object {
                New-OcCompletionResult -Text ($_.name + ' ') -Display $_.name -Type 'Command' -ToolTip $_.description
            })
    }

    if ($token.StartsWith('@')) {
        $raw = $token.Substring(1)
        $raw = $raw.Trim('"', "'")
        $directoryPart = ''
        $leaf = $raw
        $slash = $raw.LastIndexOf('/')
        $backslash = $raw.LastIndexOf('\')
        $separator = [Math]::Max($slash, $backslash)
        if ($separator -ge 0) {
            $directoryPart = $raw.Substring(0, $separator + 1)
            $leaf = $raw.Substring($separator + 1)
        }

        $root = Get-OcProjectRoot
        $searchDir = $root
        if ($directoryPart) {
            $searchDir = Resolve-OcPath -Path $directoryPart -Base $root
        }
        if (-not (Test-Path -LiteralPath $searchDir)) { return @() }

        $results = @()
        foreach ($entry in @(Get-ChildItem -LiteralPath $searchDir -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "$leaf*" } | Select-Object -First 100)) {
            $relative = (Get-OcRelativePath -BasePath $root -TargetPath $entry.FullName).Replace('\', '/')
            $suffix = ''
            if ($entry.PSIsContainer) { $suffix = '/' }
            $text = '@' + $relative + $suffix
            if ($text -match '\s') {
                $text = '@"' + $relative + $suffix + '"'
            }
            $results += New-OcCompletionResult -Text $text -Display ($entry.Name + $suffix) -Type 'ProviderItem' -ToolTip $relative
        }
        return $results
    }

    return @()
}
