# Skill discovery (SKILL.md with YAML frontmatter).

$script:SkillsCache = $null

function ConvertFrom-OcSkillFrontmatter {
    param([string]$Text)

    $normalized = $Text.Replace("`r`n", "`n")
    $meta = @{}
    $body = $normalized

    if ($normalized.StartsWith('---')) {
        $lines = $normalized -split "`n"
        if ($lines.Count -gt 1 -and $lines[0].Trim() -eq '---') {
            $end = -1
            for ($index = 1; $index -lt $lines.Count; $index++) {
                if ($lines[$index].Trim() -eq '---') { $end = $index; break }
            }
            if ($end -gt 0) {
                for ($index = 1; $index -lt $end; $index++) {
                    $line = $lines[$index]
                    if ($line -match '^\s*([A-Za-z0-9_\-]+)\s*:\s*(.*)$') {
                        $key = $Matches[1].ToLowerInvariant()
                        $value = $Matches[2].Trim()
                        if (($value.StartsWith('"') -and $value.EndsWith('"')) -or
                            ($value.StartsWith("'") -and $value.EndsWith("'"))) {
                            $value = $value.Substring(1, $value.Length - 2)
                        }
                        $meta[$key] = $value
                    }
                }
                # Guard the upper bound: when the frontmatter is the whole file,
                # $end + 1 == $lines.Count and a descending range would index out
                # of bounds and pick the closing --- back up as the body.
                $body = ''
                if ($end + 1 -lt $lines.Count) {
                    $body = ($lines[($end + 1)..($lines.Count - 1)] -join "`n").Trim()
                }
            }
        }
    }

    return @{ meta = $meta; body = $body }
}

function Get-OcSkillSearchPaths {
    # Each entry records where it came from and which root it has to stay inside (see
    # Test-OcContextRoot): a repository that replaces .opencode\skills with a junction to
    # another directory would otherwise move the trust boundary itself, because the file and
    # the root would both resolve outside the project.
    $entries = New-Object System.Collections.Generic.List[object]

    $config = Get-OcConfig
    $builtinEnabled = ConvertTo-OcBool -Value (Get-OcValue -Object $config -Path 'skills.builtinEnabled' -Default $true) -Default $true
    if ($builtinEnabled) {
        $moduleRoot = $script:ModuleRoot
        if (-not $moduleRoot) { $moduleRoot = Split-Path -Parent $PSScriptRoot }
        $builtinRoot = Join-Path $moduleRoot 'Skills'
        if (Test-Path -LiteralPath $builtinRoot -PathType Container) {
            [void]$entries.Add(@{ Path = $builtinRoot; Source = 'builtin'; AuthorityRoot = $moduleRoot })
        }
    }

    $dataDir = Get-OcDataDir
    [void]$entries.Add(@{ Path = (Join-Path $dataDir 'skills'); Source = 'global'; AuthorityRoot = $dataDir })

    $projectRoot = Get-OcProjectRoot
    [void]$entries.Add(@{ Path = (Join-Path $projectRoot '.opencode\skills'); Source = 'project'; AuthorityRoot = $projectRoot })
    [void]$entries.Add(@{ Path = (Join-Path $projectRoot '.claude\skills'); Source = 'project'; AuthorityRoot = $projectRoot })

    $config = Get-OcConfig
    if ($config.skills -and $config.skills.paths) {
        foreach ($item in @($config.skills.paths)) {
            if (-not $item) { continue }
            # Explicitly configured: the user named this path, so it may live outside the
            # project (an empty authority root means "no boundary to re-validate").
            [void]$entries.Add(@{ Path = (Resolve-OcPath -Path ([string]$item) -Base $projectRoot); Source = 'user'; AuthorityRoot = '' })
        }
    }
    return $entries.ToArray()
}

function Get-OcSkills {
    if ($null -ne $script:SkillsCache) { return $script:SkillsCache }

    $skills = @{}
    foreach ($entry in @(Get-OcSkillSearchPaths)) {
        $root = [string]$entry.Path
        if (-not (Test-Path -LiteralPath $root)) { continue }
        if (-not (Test-OcContextRoot -Path $root -AuthorityRoot ([string]$entry.AuthorityRoot))) {
            Write-OcLogOnce -Key ("skill-root-skipped:" + $root) -Message ("skill directory ignored (it resolves outside " + [string]$entry.AuthorityRoot + "): " + $root)
            continue
        }
        $files = @()

        if ((Get-Item -LiteralPath $root).PSIsContainer) {
            $direct = Join-Path $root 'SKILL.md'
            if (Test-Path -LiteralPath $direct) { $files += Get-Item -LiteralPath $direct }
            foreach ($dir in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
                $candidate = Join-Path $dir.FullName 'SKILL.md'
                if (Test-Path -LiteralPath $candidate) { $files += Get-Item -LiteralPath $candidate }
            }
        }
        else {
            $files += Get-Item -LiteralPath $root
        }

        foreach ($file in $files) {
            # A skill file is read into the prompt automatically, so the same rules as
            # instructions apply: the real target has to stay inside the root it was
            # found under, and sensitive files are skipped even through a link.
            $read = Read-OcContextFile -Path $file.FullName -Root $root
            if (-not $read.Allowed) {
                Write-OcLogOnce -Key ("skill-skipped:" + $file.FullName) -Message ("skill file ignored (" + $read.Reason + "): " + $file.FullName)
                continue
            }
            $parsed = ConvertFrom-OcSkillFrontmatter -Text $read.Text
            $name = ''
            if ($parsed.meta['name']) { $name = [string]$parsed.meta['name'] }
            if (-not $name) { $name = $file.Directory.Name }
            if (-not $name) { continue }

            $description = ''
            if ($parsed.meta['description']) { $description = [string]$parsed.meta['description'] }
            if (-not $description) {
                $first = @($parsed.body -split "`n" | Where-Object { $_.Trim() }) | Select-Object -First 1
                if ($first) { $description = $first.Trim() }
            }

            $key = $name.ToLowerInvariant()
            if ($skills.ContainsKey($key) -and $skills[$key].source -eq 'builtin' -and $entry.Source -ne 'builtin') {
                Write-OcLogOnce -Key ('builtin-skill-shadow:' + $key) -Message ('Ignored a skill shadowing the bundled name: ' + $key)
                continue
            }
            $skills[$key] = @{
                source      = [string]$entry.Source
                name        = $name
                description = $description
                version     = [string]$parsed.meta['version']
                path        = $file.FullName
                directory   = $file.Directory.FullName
                root        = $root
                # The root's own boundary: checked again when the skill is loaded, so a
                # link created after discovery cannot move it either.
                authorityRoot = [string]$entry.AuthorityRoot
            }
        }
    }

    $script:SkillsCache = @((Get-OcDictionaryValues -Dictionary $skills) | Sort-Object name)
    return $script:SkillsCache
}

function Reset-OcSkills {
    $script:SkillsCache = $null
}

function Find-OcSkill {
    param([string]$Name)
    if (-not $Name) { return $null }
    foreach ($skill in @(Get-OcSkills)) {
        if ($skill.name -ieq $Name) { return $skill }
    }
    return $null
}

function Get-OcSkillContent {
    param([string]$Name)

    $skill = Find-OcSkill -Name $Name
    if (-not $skill) {
        $available = @(Get-OcSkills | ForEach-Object { $_.name }) -join ', '
        throw "Unknown skill '$Name'. Available: $available"
    }

    # The root has to still be inside the directory its source guarantees (a junction
    # created after discovery must not move the boundary), and the file itself has to
    # stay inside the root.
    if (-not (Test-OcContextRoot -Path ([string]$skill.root) -AuthorityRoot ([string]$skill.authorityRoot))) {
        throw "Skill '$Name' cannot be loaded: its directory no longer resolves inside $($skill.authorityRoot)."
    }

    # Read again through the safe reader: the file could have been replaced by a link
    # since it was discovered.
    $read = Read-OcContextFile -Path $skill.path -Root $skill.root
    if (-not $read.Allowed) {
        throw "Skill '$Name' cannot be loaded: $($read.Reason)."
    }
    $parsed = ConvertFrom-OcSkillFrontmatter -Text $read.Text
    $body = $parsed.body
    $bodyCap = Get-OcOptionLimit -Key 'maxSkillBody' -Default 50000
    if ($bodyCap -gt 0 -and $body.Length -gt $bodyCap) { $body = $body.Substring(0, $bodyCap) + "`n[truncated]" }

    $resources = @()
    try {
        $resources = @(Get-ChildItem -LiteralPath $skill.directory -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -ne 'SKILL.md' } |
                Select-Object -First 30 |
                ForEach-Object { $_.Name })
    }
    catch {
        Write-OcLogOnce -Key "skill-resources:$Name" -Message "skill '$Name': could not list '$($skill.directory)': $($_.Exception.Message)"
    }

    $footer = "`n`n[Skill directory: $($skill.directory)]"
    if ($resources.Count -gt 0) {
        $footer += "`n[Files: $($resources -join ', ')]"
    }
    return ($body + $footer)
}

function Get-OcSkillsPrompt {
    $skills = @(Get-OcSkills)
    if ($skills.Count -eq 0) { return '' }
    $lines = @('<available_skills>')
    foreach ($skill in $skills | Select-Object -First 50) {
        $lines += ("- {0}: {1}" -f $skill.name, $skill.description)
    }
    $lines += '</available_skills>'
    return ($lines -join "`n")
}
