# User-defined Markdown slash commands.

$script:CustomCommandsCache = $null

function Reset-OcCustomCommands {
    $script:CustomCommandsCache = $null
}

function Get-OcCustomCommandRoots {
    # Same shape as the skill search paths: the project's own .opencode\commands directory
    # has to stay inside the project even when it is a junction (see Test-OcContextRoot),
    # while the data directory root is validated against the data directory.
    $roots = New-Object System.Collections.Generic.List[object]

    $dataDir = Get-OcDataDir
    $globalRoot = Join-Path $dataDir 'commands'
    if (Test-Path -LiteralPath $globalRoot) { [void]$roots.Add(@{ Path = $globalRoot; AuthorityRoot = $dataDir }) }

    $projectRoot = Get-OcProjectRoot
    $projectCommands = Join-Path $projectRoot '.opencode\commands'
    if (Test-Path -LiteralPath $projectCommands) { [void]$roots.Add(@{ Path = $projectCommands; AuthorityRoot = $projectRoot }) }

    return $roots.ToArray()
}

function Get-OcCustomCommands {
    if ($null -ne $script:CustomCommandsCache) { return $script:CustomCommandsCache }

    $commands = @{}
    foreach ($entry in @(Get-OcCustomCommandRoots)) {
        $root = [string]$entry.Path
        if (-not (Test-OcContextRoot -Path $root -AuthorityRoot ([string]$entry.AuthorityRoot))) {
            Write-OcLogOnce -Key ("command-root-skipped:" + $root) -Message ("command directory ignored (it resolves outside " + [string]$entry.AuthorityRoot + "): " + $root)
            continue
        }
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

    $script:CustomCommandsCache = @((Get-OcDictionaryValues -Dictionary $commands) | Sort-Object name)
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
