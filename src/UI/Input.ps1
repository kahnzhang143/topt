# PSReadLine integration, history, multiline input and @file completion.

$script:InputReady = $false
$script:OriginalHistoryPath = $null
$script:OriginalTabExpansion2 = $null
$script:GlobalTabExpansionDefined = $false
$script:SlashHandlerBound = $false
$script:TabHandlerBound = $false
$script:OriginalTabFunction = 'TabCompleteNext'

function Initialize-OcInput {
    if ($env:OPENCODE_PS_NO_PSREADLINE -eq '1') {
        Write-OcWarning 'PSReadLine is disabled by OPENCODE_PS_NO_PSREADLINE; slash hints and Tab completion are unavailable.'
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
        # Same as the MCP tool handlers: capture the command object so the closure
        # does not depend on module scope at invocation time.
        $tabCompletion = Get-Command -Name Get-OcTabCompletion -CommandType Function -ErrorAction Stop
        $global:OcTabCompleter = {
            param($line, $cursor)
            & $tabCompletion -Line $line -Cursor $cursor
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
        $existingTab = @(Get-PSReadLineKeyHandler -Bound | Where-Object { $_.Key -eq 'Tab' } | Select-Object -First 1)
        if ($existingTab.Count -gt 0 -and $existingTab[0].Function) {
            $script:OriginalTabFunction = [string]$existingTab[0].Function
        }
    }
    catch { }

    try {
        Set-PSReadLineKeyHandler -Chord Tab -ScriptBlock {
            param($key, $arg)

            $line = ''
            $cursor = 0
            [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)

            $before = ''
            if ($null -ne $line -and $cursor -gt 0) {
                $before = $line.Substring(0, [Math]::Min($cursor, $line.Length))
            }

            $trimmed = $before.TrimStart()
            $start = Get-OcTokenStart -Line $line -Cursor $cursor
            $token = ''
            if ($cursor -gt $start) {
                $token = $line.Substring($start, $cursor - $start)
            }

            if ($trimmed.StartsWith('/') -or $token.StartsWith('@')) {
                $results = @(Get-OcTabCompletion -Line $line -Cursor $cursor)
                if ($results.Count -eq 0) { return }

                $length = [Math]::Max(0, $cursor - $start)

                if ($results.Count -eq 1) {
                    [Microsoft.PowerShell.PSConsoleReadLine]::Replace($start, $length, [string]$results[0].CompletionText)
                    return
                }

                $texts = @($results | ForEach-Object { [string]$_.CompletionText })
                $prefix = Get-OcCommonPrefix -Values $texts
                $currentToken = ''
                if ($length -gt 0) { $currentToken = $line.Substring($start, $length) }
                if ($prefix.Length -gt $currentToken.Length) {
                    [Microsoft.PowerShell.PSConsoleReadLine]::Replace($start, $length, $prefix)
                }

                Show-OcCommandMenu -Results $results
                return
            }

            [Microsoft.PowerShell.PSConsoleReadLine]::TabCompleteNext($key, $arg)
        }
        $script:TabHandlerBound = $true
    }
    catch {
        Write-OcLog -Level 'WARN' -Message "Tab handler setup failed: $($_.Exception.Message)"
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
                    Show-OcCommandMenu
                }
                catch {
                    Write-OcLog -Level 'WARN' -Message "Slash hints failed: $($_.Exception.Message)"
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
    if ($script:TabHandlerBound) {
        $restoreFunction = $script:OriginalTabFunction
        if (-not $restoreFunction -or $restoreFunction -match '<') { $restoreFunction = 'TabCompleteNext' }
        try { Set-PSReadLineKeyHandler -Chord Tab -Function $restoreFunction } catch { }
        $script:TabHandlerBound = $false
    }
    if ($script:SlashHandlerBound) {
        try { Set-PSReadLineKeyHandler -Chord '/' -Function SelfInsert } catch { }
        $script:SlashHandlerBound = $false
    }
    $script:InputReady = $false
}

function Invoke-OcPromptRedraw {
    param([int]$Row = -1)
    $promptText = $script:ActivePrompt
    if (-not $promptText) { $promptText = '> ' }

    $original = $null
    try {
        $original = Get-Item -Path function:global:prompt -ErrorAction SilentlyContinue
    }
    catch {
        $original = $null
    }

    try {
        # InvokePrompt redraws through the global prompt function, which would
        # show the PowerShell prompt instead of the topt one.
        $replacement = [scriptblock]::Create("'" + $promptText.Replace("'", "''") + "'")
        Set-Item -Path function:global:prompt -Value $replacement -Force
        if ($Row -ge 0) {
            # Anchor the prompt at this specific row. PSReadLine otherwise re-renders at the
            # row its input line started on, which is wrong after a menu was printed (and
            # scrolled) below it.
            [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt($null, [int]$Row)
        }
        else {
            [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt()
        }
    }
    catch { }
    finally {
        try {
            if ($null -ne $original) {
                Set-Item -Path function:global:prompt -Value $original.ScriptBlock -Force
            }
            else {
                Remove-Item -Path function:global:prompt -Force -ErrorAction SilentlyContinue
            }
        }
        catch { }
    }
}

function Show-OcCommandMenu {
    # Print a command/completion menu in place of the input line, then move the prompt below
    # it. PSReadLine keeps the input line anchored at a fixed row and does not know about
    # text written by a key handler, so printing a long menu below the prompt (which also
    # scrolls the screen) left it redrawing at a stale row: the cursor landed inside the list
    # and typed characters were overwritten. Clearing the input line, printing there and
    # re-anchoring the prompt with an explicit row keeps both the list and the cursor right.
    param($Results = $null)
    $row = -1
    try { $row = [Console]::CursorTop } catch { $row = -1 }
    if ($row -ge 0) {
        try {
            [Console]::SetCursorPosition(0, $row)
            $width = 1
            try { $width = [Math]::Max(1, [Console]::WindowWidth - 1) } catch { }
            [Console]::Write(' ' * $width)
            [Console]::SetCursorPosition(0, $row)
        }
        catch { }
    }
    if ($null -ne $Results) { Write-OcSlashHints -Results $Results }
    else { Write-OcSlashHints }
    $after = -1
    try { $after = [Console]::CursorTop } catch { $after = -1 }
    Invoke-OcPromptRedraw -Row $after
}

function Read-OcUserInput {
    param([string]$Prompt = '>')

    if (-not $script:InputReady) {
        return (Read-Host -Prompt $Prompt)
    }

    $script:ActivePrompt = $Prompt + ' '
    Write-OcColor -Text $script:ActivePrompt -Color 'prompt' -Bold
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

    $result = @{ Text = $Text; Original = $Text; Files = @(); Attachments = @() }
    if ([string]::IsNullOrEmpty($Text)) { return $result }

    $pattern = '(?<![\w])@(?:"([^"]+)"|''([^'']+)''|(\S+))'
    $matches = [regex]::Matches($Text, $pattern)
    if ($matches.Count -eq 0) { return $result }

    $projectRoot = Get-OcProjectRoot
    $fileBlocks = @()
    $images = @()
    $files = @()
    # Attachment budget for @file text. 0 disables the cap.
    $budget = Get-OcOptionLimit -Key 'maxAttachChars' -Default 200000
    $budgetCapped = ($budget -gt 0)
    $imageExtensions = @('.png', '.jpg', '.jpeg', '.gif', '.webp')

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
        if ($budgetCapped -and $budget -le 0) { break }

        if (Test-OcSensitivePath -Path $path -FollowLinks) {
            $relativeSensitive = Format-OcPath -Path $path -Root $projectRoot
            # The visible name and the resolved target are both authorized, so a deny on
            # the real file applies when it is reached through a link.
            $sensitiveResources = @(Get-OcSensitivePathResources -Path $path -Root $projectRoot)
            $permission = Request-OcToolPermission -Action 'sensitive' -Resource $relativeSensitive -ToolName 'attach' `
                -Arguments @{ path = $relativeSensitive } -ExtraChecks @($sensitiveResources | ForEach-Object { @{ Action = 'sensitive'; Resource = $_ } })
            if (-not $permission.Allowed) {
                Write-OcWarning (Get-OcText 'Skipped sensitive file: {0}' $relativeSensitive)
                continue
            }
        }

        $relative = Format-OcPath -Path $path -Root $projectRoot
        $extension = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
        if ($extension -in $imageExtensions) {
            if ($item.Length -gt 5MB) {
                Write-OcWarning (Get-OcText 'Skipped image larger than 5 MB: {0}' $relative)
                continue
            }
            $mediaType = switch ($extension) {
                '.png' { 'image/png' }
                '.jpg' { 'image/jpeg' }
                '.jpeg' { 'image/jpeg' }
                '.gif' { 'image/gif' }
                '.webp' { 'image/webp' }
                default { 'application/octet-stream' }
            }
            $bytes = [System.IO.File]::ReadAllBytes($path)
            $images += @{
                type      = 'image'
                mediaType = $mediaType
                data      = [Convert]::ToBase64String($bytes)
                name      = $relative
            }
            $files += $relative
            $budget -= [Math]::Min($item.Length, 100KB)
            continue
        }

        if (Test-OcBinaryFile -Path $path) { continue }
        if ($item.Length -gt 100KB) { continue }

        try {
            $info = Read-OcTextFile -Path $path
        }
        catch {
            continue
        }
        $content = $info.Text
        if ($budgetCapped -and $content.Length -gt $budget) { $content = $content.Substring(0, $budget) + "`n[truncated]" }
        $budget -= $content.Length
        $content = $content.Replace('</file>', '<\/file>')
        $fileBlocks += "<file path=`"$relative`">`n$content`n</file>"
        $files += $relative
    }

    if ($fileBlocks.Count -gt 0) {
        $result.Text = $Text + "`n`n" + ($fileBlocks -join "`n")
    }
    $result.Files = $files
    $result.Attachments = $images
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

function Get-OcTokenStart {
    param([string]$Line, [int]$Cursor)

    if (-not $Line -or $Cursor -le 0) { return 0 }
    $limit = [Math]::Min($Cursor, $Line.Length)
    $start = 0
    for ($index = $limit - 1; $index -ge 0; $index--) {
        if ([char]::IsWhiteSpace($Line[$index])) {
            $start = $index + 1
            break
        }
    }
    return $start
}

function Get-OcCommonPrefix {
    param([string[]]$Values)

    if (-not $Values -or $Values.Count -eq 0) { return '' }
    $prefix = [string]$Values[0]
    foreach ($value in $Values) {
        $text = [string]$value
        $limit = [Math]::Min($prefix.Length, $text.Length)
        $index = 0
        while ($index -lt $limit -and $prefix[$index] -eq $text[$index]) { $index++ }
        $prefix = $prefix.Substring(0, $index)
        if (-not $prefix) { break }
    }
    return $prefix
}

function Write-OcSlashHints {
    param($Results = $null)

    if ($null -ne $Results -and @($Results).Count -gt 0) {
        $items = @($Results)
        Write-OcBlankLine
        Write-OcColorLine -Text '  Completions' -Color 'accent' -Bold
        foreach ($item in $items) {
            $text = [string]$item.CompletionText.Trim()
            $tip = [string]$item.ToolTip
            if ($tip -and $tip -ne $text) {
                Write-OcColor -Text ('  ' + $text.PadRight(28)) -Color 'prompt' -NoTranslate
                Write-OcColorLine -Text $tip -Color 'muted'
            }
            else {
                Write-OcColorLine -Text ('  ' + $text) -Color 'muted' -NoTranslate
            }
        }
        return
    }

    $commands = @(Get-OcSlashCommandList)
    if ($commands.Count -eq 0) { return }

    Write-OcBlankLine
    Write-OcColorLine -Text '  Commands' -Color 'accent' -Bold
    foreach ($command in $commands) {
        $name = [string]$command.name
        $tip = [string]$command.description
        if ($tip) {
            Write-OcColor -Text ('  ' + $name.PadRight(28)) -Color 'prompt' -NoTranslate
            Write-OcColorLine -Text $tip -Color 'muted'
        }
        else {
            Write-OcColorLine -Text ('  ' + $name) -Color 'muted' -NoTranslate
        }
    }
    Write-OcColorLine -Text '  Type a command or press Tab to narrow.' -Color 'border'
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
        return @(Get-OcAvailableModels | Where-Object { ([string]$_.display).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 100 | ForEach-Object {
                New-OcCompletionResult -Text ($_.display + ' ') -Display $_.display -Type 'ParameterValue' -ToolTip $_.name
            })
    }

    if ($before -match '^\s*/connect\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        $config = Get-OcConfig
        return @((Get-OcDictionaryKeys -Dictionary $config.providers) | Where-Object { ([string]$_).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object {
                New-OcCompletionResult -Text ($_ + ' ') -Display $_ -Type 'ParameterValue'
            })
    }

    if ($before -match '^\s*/agent\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        $config = Get-OcConfig
        return @((Get-OcDictionaryKeys -Dictionary $config.agents) | Where-Object { ([string]$_).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object {
                New-OcCompletionResult -Text ($_ + ' ') -Display $_ -Type 'ParameterValue'
            })
    }

    if ($before -match '^\s*/skill\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        try {
            return @(Get-OcSkills | Where-Object { ([string]$_.name).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object {
                    New-OcCompletionResult -Text ($_.name + ' ') -Display $_.name -Type 'ParameterValue' -ToolTip $_.description
                })
        }
        catch {
            Write-OcLogOnce -Key 'completion-skills' -Message "skill completion failed: $($_.Exception.Message)"
            return @()
        }
    }

    if ($before -match '^\s*/theme\s+(?<value>\S*)$') {
        $prefix = $Matches['value']
        return @(@('dark', 'light') | Where-Object { ([string]$_).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object {
                New-OcCompletionResult -Text ($_ + ' ') -Display $_ -Type 'ParameterValue'
            })
    }

    if ($token.StartsWith('/') -and $before.Trim() -eq $token) {
        return @(Get-OcSlashCommandList | Where-Object { ([string]$_.name).StartsWith($token, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object {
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
        foreach ($entry in @(Get-ChildItem -LiteralPath $searchDir -Force -ErrorAction SilentlyContinue | Where-Object { ([string]$_.Name).StartsWith($leaf, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 100)) {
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
