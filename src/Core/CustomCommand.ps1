# User-defined Markdown slash commands.

$script:CustomCommandsCache = $null

function Reset-OcCustomCommands {
    $script:CustomCommandsCache = $null
}

function Get-OcCustomCommandRoots {
    $roots = New-Object System.Collections.Generic.List[string]
    $globalRoot = Join-Path (Get-OcDataDir) 'commands'
    if (Test-Path -LiteralPath $globalRoot) { [void]$roots.Add($globalRoot) }

    $projectRoot = Join-Path (Get-OcProjectRoot) '.opencode\commands'
    if (Test-Path -LiteralPath $projectRoot) { [void]$roots.Add($projectRoot) }

    return $roots.ToArray()
}

function Get-OcCustomCommands {
    if ($null -ne $script:CustomCommandsCache) { return $script:CustomCommandsCache }

    $commands = @{}
    foreach ($root in @(Get-OcCustomCommandRoots)) {
        foreach ($file in @(Get-ChildItem -LiteralPath $root -Filter '*.md' -File -ErrorAction SilentlyContinue)) {
            # A command file is expanded into the conversation automatically, so the same
            # rules as instructions and skills apply.
            $read = Read-OcContextFile -Path $file.FullName -Root $root
            if (-not $read.Allowed) {
                Write-OcLogOnce -Key ("command-skipped:" + $file.FullName) -Message ("command file ignored (" + $read.Reason + "): " + $file.FullName)
                continue
            }

            $parsed = ConvertFrom-OcSkillFrontmatter -Text $read.Text
            $name = ''
            if ($parsed.meta['name']) { $name = [string]$parsed.meta['name'] }
            if (-not $name) { $name = $file.BaseName }
            $name = $name.TrimStart('/')
            if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') { continue }

            $description = ''
            if ($parsed.meta['description']) { $description = [string]$parsed.meta['description'] }
            if (-not $description) {
                $first = @($parsed.body -split "`n" | Where-Object { $_.Trim() }) | Select-Object -First 1
                if ($first) { $description = $first.Trim() }
            }

            $commands[$name.ToLowerInvariant()] = @{
                name        = $name
                description = $description
                agent       = [string]$parsed.meta['agent']
                model       = [string]$parsed.meta['model']
                body        = $parsed.body
                path        = $file.FullName
            }
        }
    }

    $script:CustomCommandsCache = @($commands.Values | Sort-Object name)
    return $script:CustomCommandsCache
}

function Find-OcCustomCommand {
    param([string]$Name)

    if (-not $Name) { return $null }
    $key = $Name.TrimStart('/').ToLowerInvariant()
    foreach ($command in @(Get-OcCustomCommands)) {
        if ($command.name.ToLowerInvariant() -eq $key) { return $command }
    }
    return $null
}

function Expand-OcCustomCommand {
    param(
        $Command,
        [string]$Arguments = ''
    )

    if ($null -eq $Command) { return '' }
    $text = [string]$Command.body
    $argumentsText = [string]$Arguments
    $hasPlaceholder = $false

    $pattern = '(?i)\$ARGUMENTS|\{\{args\}\}|\{args\}'
    if ([regex]::IsMatch($text, $pattern)) {
        $hasPlaceholder = $true
        $text = [regex]::Replace($text, $pattern, { param($match) return $argumentsText })
    }

    if ($argumentsText -and -not $hasPlaceholder) {
        $text += "`n`n" + $argumentsText
    }

    return $text.Trim()
}
