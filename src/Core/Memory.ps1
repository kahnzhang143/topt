# Persistent memory: JSON storage, retrieval and prompt injection.

$script:MemoryCache = @{}

function Get-OcMemoryStorePath {
    param([string]$Scope = 'project')

    if ($Scope -eq 'global') {
        $dir = Join-Path (Get-OcDataDir) 'memory'
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        return (Join-Path $dir 'global.json')
    }

    return (Join-Path (Get-OcProjectDataDir -ProjectRoot (Get-OcProjectRoot)) 'memory.json')
}

function Read-OcMemoryStore {
    param([string]$Scope = 'project')

    $path = Get-OcMemoryStorePath -Scope $Scope
    if (-not (Test-Path -LiteralPath $path)) { return @() }

    try {
        $data = Read-OcJsonFile -Path $path
    }
    catch {
        # The store could not be parsed: preserve it instead of reading it as empty. If the
        # backup itself fails, refuse to proceed - a later save would destroy the data.
        if (-not (Backup-OcCorruptFile -Path $path)) {
            throw "The memory store '$path' is corrupt and could not be backed up; refusing to treat it as empty."
        }
        return @()
    }
    if ($null -eq $data) { return @() }

    $items = @()
    if ($data -is [System.Collections.IDictionary]) {
        if ($data.items) { $items = @($data.items) }
    }
    elseif ($data -is [System.Collections.IEnumerable] -and -not ($data -is [string])) {
        $items = @($data)
    }

    $result = @()
    foreach ($item in $items) {
        if ($null -eq $item) { continue }
        if ($item.title -or $item.content) { $result += $item }
    }
    return $result
}

function Save-OcMemoryStore {
    param([string]$Scope, $Items)

    $path = Get-OcMemoryStorePath -Scope $Scope
    $payload = @{
        version   = 1
        updatedAt = Get-OcNowIso
        items     = @($Items)
    }
    $json = ConvertTo-OcJson -InputObject $payload -Pretty
    # A unique temp + replace: two writers cannot fight over a fixed ".tmp" name.
    Write-OcTextFileAtomic -Path $path -Text ($json + [Environment]::NewLine) -Encoding ([System.Text.UTF8Encoding]::new($false)) -HasBom $false
    $script:MemoryCache[$Scope] = @($Items)
}

function Get-OcMemoryTokens {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    $tokens = New-Object System.Collections.Generic.List[string]
    $seen = @{}

    foreach ($match in [regex]::Matches($Text.ToLowerInvariant(), '[a-z0-9_]{2,}')) {
        $value = $match.Value
        if (-not $seen.ContainsKey($value)) {
            $seen[$value] = $true
            [void]$tokens.Add($value)
        }
    }

    foreach ($match in [regex]::Matches($Text, '[\u4e00-\u9fff]+')) {
        $value = $match.Value
        if ($value.Length -le 2) {
            if (-not $seen.ContainsKey($value)) {
                $seen[$value] = $true
                [void]$tokens.Add($value)
            }
        }
        else {
            for ($index = 0; $index -lt $value.Length - 1; $index++) {
                $bigram = $value.Substring($index, 2)
                if (-not $seen.ContainsKey($bigram)) {
                    $seen[$bigram] = $true
                    [void]$tokens.Add($bigram)
                }
            }
        }
    }

    return $tokens.ToArray()
}

function Get-OcMemoryScore {
    param($Item, [string]$Query)

    $score = 0.0
    $title = [string]$Item.title
    $content = [string]$Item.content
    $tags = @($Item.tags) -join ' '

    if (-not [string]::IsNullOrWhiteSpace($Query)) {
        $queryTokens = @(Get-OcMemoryTokens -Text $Query)
        if ($queryTokens.Count -gt 0) {
            $titleLower = $title.ToLowerInvariant()
            $contentLower = $content.ToLowerInvariant()
            $tagsLower = $tags.ToLowerInvariant()
            foreach ($token in $queryTokens) {
                if ($titleLower.Contains($token)) { $score += 5 }
                if ($tagsLower.Contains($token)) { $score += 4 }
                if ($contentLower.Contains($token)) { $score += 1 }
            }
        }
    }

    $keywordScore = $score
    if (-not [string]::IsNullOrWhiteSpace($Query) -and $keywordScore -le 0) {
        # A query was given and nothing matched: no recency bonus, otherwise an
        # unrelated but recent memory would be injected as if it were relevant.
        return 0.0
    }

    $updated = $null
    try { $updated = [datetime]::Parse([string]$Item.updatedAt) } catch { }
    if ($updated -and $updated -gt (Get-Date).AddDays(-30)) { $score += 1 }
    if ($updated) {
        $days = ((Get-Date) - $updated).TotalDays
        if ($days -ge 0) { $score += [Math]::Max(0, 1 - ($days / 365.0)) }
    }

    $score += [Math]::Min(3, [double]$Item.useCount * 0.2)
    return $score
}

function Search-OcMemory {
    param(
        [string]$Query = '',
        [int]$Limit = 5,
        [string]$Scope = ''
    )

    $all = @()
    $scopes = @('project', 'global')
    if ($Scope) { $scopes = @($Scope) }

    foreach ($scopeName in $scopes) {
        foreach ($item in @(Read-OcMemoryStore -Scope $scopeName)) {
            $copy = @{}
            foreach ($key in (Get-OcDictionaryKeys -Dictionary $item)) { $copy[$key] = $item[$key] }
            $copy.scope = $scopeName
            $copy.Score = Get-OcMemoryScore -Item $copy -Query $Query
            if (-not [string]::IsNullOrWhiteSpace($Query) -and $copy.Score -le 0) { continue }
            $all += $copy
        }
    }

    $sorted = @($all | Sort-Object -Property @{ Expression = { $_.Score }; Descending = $true }, @{ Expression = { $_.updatedAt }; Descending = $true })
    if ($Limit -gt 0) { $sorted = @($sorted | Select-Object -First $Limit) }
    return $sorted
}

function Add-OcMemory {
    param(
        [string]$Title,
        [string]$Content,
        [string[]]$Tags = @(),
        [string]$Scope = 'project'
    )

    if ([string]::IsNullOrWhiteSpace($Content)) { throw 'Memory content must not be empty.' }
    if ([string]::IsNullOrWhiteSpace($Title)) {
        $Title = $Content.Trim()
        if ($Title.Length -gt 60) { $Title = $Title.Substring(0, 60) }
    }
    if ($Content.Length -gt 10000) { $Content = $Content.Substring(0, 10000) }

    $items = @(Read-OcMemoryStore -Scope $Scope)
    $now = Get-OcNowIso
    $entry = @{
        id        = 'mem-' + (Get-Date).ToString('yyyyMMddHHmmss') + '-' + (Get-OcRandomId -Length 4)
        title     = $Title
        content   = $Content
        tags      = @($Tags)
        scope     = $Scope
        createdAt = $now
        updatedAt = $now
        useCount  = 0
        lastUsedAt = $null
    }

    # Read-modify-write under the store lock: two concurrent adds (two runspaces, or two
    # topt processes) must not both read the same snapshot and overwrite each other's entry.
    $path = Get-OcMemoryStorePath -Scope $Scope
    Invoke-OcFileTransaction -Path $path -Action {
        $items = @(Read-OcMemoryStore -Scope $Scope)
        $items += $entry
        if ($items.Count -gt 500) {
            $items = @($items | Sort-Object updatedAt -Descending | Select-Object -First 500)
        }
        Save-OcMemoryStore -Scope $Scope -Items $items
    } | Out-Null
    return $entry
}

function Update-OcMemoryUse {
    param([string]$Id, [string]$Scope)

    $path = Get-OcMemoryStorePath -Scope $Scope
    Invoke-OcFileTransaction -Path $path -Action {
        $items = @(Read-OcMemoryStore -Scope $Scope)
        $changed = $false
        foreach ($item in $items) {
            if ($item.id -eq $Id) {
                $item.useCount = [int]$item.useCount + 1
                $item.lastUsedAt = Get-OcNowIso
                $changed = $true
            }
        }
        if ($changed) { Save-OcMemoryStore -Scope $Scope -Items $items }
    } | Out-Null
}

function Invoke-OcMemoryAction {
    param($Arguments)

    $action = [string]$Arguments.action
    if (-not $action) { $action = 'search' }
    # No scope means "everywhere": reading only the project store would hide the
    # memories the user saved globally. An explicit scope still narrows the search.
    $scope = ''
    if ($Arguments.scope) { $scope = [string]$Arguments.scope }

    switch ($action) {
        'save' {
            $tags = @()
            if ($Arguments.tags) { $tags = @($Arguments.tags) }
            $saveScope = $scope
            if (-not $saveScope) { $saveScope = 'project' }
            $entry = Add-OcMemory -Title ([string]$Arguments.title) -Content ([string]$Arguments.content) -Tags $tags -Scope $saveScope
            return "Saved memory $($entry.id) [$saveScope] $($entry.title)"
        }
        'search' {
            $query = [string]$Arguments.query
            if (-not $query) { $query = [string]$Arguments.content }
            $limit = 5
            if ($Arguments.limit) { $limit = [int]$Arguments.limit }
            $results = @(Search-OcMemory -Query $query -Limit $limit -Scope $scope)
            if ($results.Count -eq 0) { return '(no memories found)' }
            $lines = @()
            foreach ($item in $results) {
                $lines += "[$($item.scope)] $($item.id)  $($item.title)"
                if ($item.content) { $lines += ('  ' + ([string]$item.content).Replace("`n", "`n  ")) }
            }
            return ($lines -join "`n")
        }
        'get' {
            $id = [string]$Arguments.id
            foreach ($scopeName in @('project', 'global')) {
                foreach ($item in @(Read-OcMemoryStore -Scope $scopeName)) {
                    if ($item.id -eq $id) {
                        Update-OcMemoryUse -Id $id -Scope $scopeName
                        return ("[$scopeName] $($item.title)`n$($item.content)")
                    }
                }
            }
            return "Memory not found: $id"
        }
        'list' {
            $lines = @()
            foreach ($scopeName in @('project', 'global')) {
                if ($scope -and $scopeName -ne $scope) { continue }
                $items = @(Read-OcMemoryStore -Scope $scopeName)
                if ($items.Count -eq 0) { continue }
                $lines += "[$scopeName]"
                foreach ($item in ($items | Sort-Object updatedAt -Descending)) {
                    $lines += "  $($item.id)  $($item.title)"
                }
            }
            if ($lines.Count -eq 0) { return '(no memories)' }
            return ($lines -join "`n")
        }
        'forget' {
            $id = [string]$Arguments.id
            $removed = $false
            foreach ($scopeName in @('project', 'global')) {
                # Read-modify-write under the store lock: a concurrent add must not be lost
                # when forget rewrites the store from an older snapshot.
                $path = Get-OcMemoryStorePath -Scope $scopeName
                $didRemove = Invoke-OcFileTransaction -Path $path -Action {
                    $items = @(Read-OcMemoryStore -Scope $scopeName)
                    $kept = @($items | Where-Object { $_.id -ne $id })
                    if ($kept.Count -ne $items.Count) {
                        Save-OcMemoryStore -Scope $scopeName -Items $kept
                        return $true
                    }
                    return $false
                }
                if ($didRemove) { $removed = $true }
            }
            if ($removed) { return "Forgot memory $id" }
            return "Memory not found: $id"
        }
        default {
            return "Unknown memory action: $action"
        }
    }
}

function Get-OcMemoryContext {
    param([string]$Query = '', [int]$Limit = 5)

    $items = @(Search-OcMemory -Query $Query -Limit $Limit)
    $lines = @()
    foreach ($item in $items) {
        $content = [string]$item.content
        if ($content.Length -gt 400) { $content = $content.Substring(0, 400) + '...' }
        $lines += "[$($item.scope)] $($item.title): $content"
    }
    return ($lines -join "`n")
}
