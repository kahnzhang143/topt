# Workspace switching: create, switch, list and inspect project roots.

function Get-OcWorkspaceIndexPath {
    return (Join-Path (Get-OcDataDir) 'workspaces.json')
}

function Get-OcWorkspaceIndex {
    $path = Get-OcWorkspaceIndexPath
    if (-not (Test-Path -LiteralPath $path)) { return @() }

    try {
        $raw = Read-OcJsonFile -Path $path
    }
    catch {
        return @()
    }

    $entries = @()
    foreach ($item in @($raw)) {
        if ($null -eq $item -or -not $item.path) { continue }
        $name = [string]$item.name
        if (-not $name) { $name = Split-Path -Leaf ([string]$item.path) }
        $entries += @{
            path     = [string]$item.path
            name     = $name
            lastUsed = [string]$item.lastUsed
        }
    }
    return @($entries)
}

function Save-OcWorkspaceIndex {
    param($Entries)

    $path = Get-OcWorkspaceIndexPath
    $directory = Split-Path -Parent $path
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }

    $list = @()
    foreach ($entry in @($Entries)) {
        if ($null -eq $entry -or -not $entry.path) { continue }
        $list += @{
            path     = [string]$entry.path
            name     = [string]$entry.name
            lastUsed = [string]$entry.lastUsed
        }
    }

    $json = (ConvertTo-OcJson -InputObject $list -Pretty) + [Environment]::NewLine
    Write-OcTextFile -Path $path -Text $json
}

function Add-OcWorkspaceIndexEntry {
    param([string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path)
    $entries = @(Get-OcWorkspaceIndex | Where-Object { $_.path -ne $full })
    $entries += @{
        path     = $full
        name     = (Split-Path -Leaf $full)
        lastUsed = (Get-OcNowIso)
    }

    # Most recent first, capped so the index stays readable.
    $sorted = @($entries | Sort-Object -Property { $_.lastUsed } -Descending)
    if ($sorted.Count -gt 30) { $sorted = @($sorted[0..29]) }
    Save-OcWorkspaceIndex -Entries $sorted
    return $full
}

function Resolve-OcWorkspaceReference {
    param([string]$Reference)

    if (-not $Reference) { throw 'A workspace path is required.' }
    if ($Reference -match '^\d+$') {
        $entries = @(Get-OcWorkspaceIndex)
        $index = [int]$Reference - 1
        if ($index -lt 0 -or $index -ge $entries.Count) {
            throw "Unknown workspace number $Reference. Run /workspace list."
        }
        return $entries[$index].path
    }
    return $Reference
}

function Write-OcWorkspaceInfo {
    $current = Get-OcProjectRoot
    Write-OcBlankLine
    Write-OcColorLine -Text '  Workspace' -Color 'accent' -Bold
    Write-OcColorLine -Text ('  path     ' + $current) -Color 'muted'

    $modelDisplay = 'not configured'
    try { $modelDisplay = (Get-OcCurrentModel -AgentName $script:CurrentAgent).display } catch { }
    Write-OcColorLine -Text ('  model    ' + $modelDisplay) -Color 'muted'
    Write-OcColorLine -Text ('  agent    ' + $script:CurrentAgent) -Color 'muted'

    if ($script:Session) {
        Write-OcColorLine -Text ('  session  ' + $script:Session.id + '  ' + $script:Session.title) -Color 'muted'
        Write-OcColorLine -Text ('  messages ' + (@($script:Session.messages).Count)) -Color 'muted'
    }
    Write-OcColorLine -Text ('  data     ' + (Get-OcProjectDataDir -ProjectRoot $current)) -Color 'muted'
    Write-OcBlankLine
}

function Write-OcWorkspaceList {
    $entries = @(Get-OcWorkspaceIndex)
    $current = Get-OcProjectRoot

    if ($entries.Count -eq 0) {
        Write-OcInfo (Get-OcText 'No saved workspaces yet. Current: {0}' $current)
        return
    }

    Write-OcBlankLine
    for ($index = 0; $index -lt $entries.Count; $index++) {
        $entry = $entries[$index]
        $mark = ' '
        if ($entry.path -eq $current) { $mark = '*' }
        $state = ''
        if (-not (Test-Path -LiteralPath $entry.path)) { $state = '  [missing]' }
        Write-OcColor -Text ("  $mark [$($index + 1)] ") -Color 'prompt'
        Write-OcColorLine -Text ("$($entry.name)  $($entry.path)$state") -Color 'muted'
    }
    Write-OcBlankLine
    Write-OcColorLine -Text '  /workspace switch <number|path> to change' -Color 'muted'
    Write-OcBlankLine
}

function Switch-OcWorkspace {
    param(
        [string]$Path,
        [switch]$Create,
        [string]$SessionId
    )

    if (-not $Path) { throw 'A workspace path is required.' }

    # Resolve-OcPath handles the ~ forms (~ and ~/x) that a user can type, so a path like ~/project
    # no longer resolves to a literal "~" directory inside the current workspace (B13). Relative
    # paths stay relative to the current workspace, not to whatever directory the process started in
    # (the web server never changes it).
    $target = Resolve-OcPath -Path $Path -Base (Get-OcProjectRoot)
    if (-not (Test-Path -LiteralPath $target)) {
        if (-not $Create) {
            throw "Workspace not found: $target. Use /workspace new <path> to create it."
        }
        New-Item -ItemType Directory -Force -Path $target | Out-Null
        Write-OcInfo (Get-OcText 'Created directory {0}' $target)
    }
    if (-not (Test-Path -LiteralPath $target -PathType Container)) {
        throw "Workspace path is not a directory: $target"
    }

    $previous = Get-OcProjectRoot
    if ($previous -and $previous -ne $target) {
        # The old session is persisted while its state is still intact; the rest of the release
        # happens only after the new workspace has been built (below).
        try { Save-OcSession } catch { }
    }

    # Everything below depends on the project root, so rebuild it from scratch.
    $configOptions = @{ Project = $target; Config = $null; Model = $null; Agent = $null }
    $sourcePath = Get-OcConfigSourcePath
    if ($sourcePath) { $configOptions.Config = $sourcePath }
    $sessionOptions = @{ Project = $target; Config = $null; Model = $null; Agent = $null; Continue = $true }
    if ($SessionId) { $sessionOptions.Session = $SessionId }

    # Build the new configuration and session *before* releasing anything from the old workspace,
    # and roll every mutable piece back if that fails. The old MCP servers and plugins used to be
    # shut down first, so a corrupt project config or a session that could not start left the user
    # with a half-switched workspace: the old connections were gone and there was no way back (B14).
    $before = @{
        ProjectRoot      = $script:ProjectRoot
        Config           = $script:Config
        Session          = $script:Session
        SessionPath      = $script:SessionPath
        Agent            = $script:CurrentAgent
        ConfigPath       = $sourcePath
        PermissionAlways = $script:PermissionAlways
        MemoryCache      = $script:MemoryCache
    }
    try {
        # Initialize records the (absolute) source again; -Keep preserves it when there is
        # nothing to pass, so a workspace without a source does not inherit a stale one.
        [void](Initialize-OcConfig -Options $configOptions)
        [void](Set-OcConfigSource -Path $sourcePath)
        [void](Initialize-OcSession -Options $sessionOptions)
    }
    catch {
        $failure = $_.Exception.Message
        try {
            $script:ProjectRoot = $before.ProjectRoot
            $script:Config = $before.Config
            $script:CurrentAgent = $before.Agent
            $script:PermissionAlways = $before.PermissionAlways
            $script:MemoryCache = $before.MemoryCache
            [void](Set-OcConfigSource -Path $before.ConfigPath)
            # The session object and the file it is written to are one piece of state: the failed
            # attempt runs Initialize-OcSession, which points SessionPath at the *new* workspace's
            # session file before its save fails. Restoring only the object left the path pointing
            # there, so the next Save would write the old session's content into the new workspace's
            # file (and the old file would never be updated). Set both together.
            $restored = $before.Session
            $restoredPath = $before.SessionPath
            if (-not $restoredPath -and $restored) {
                $restoredPath = Get-OcSessionPath -ProjectRoot $restored.cwd -Id $restored.id
            }
            Set-OcSession -Session $restored -Path $restoredPath
            # Rebuild the old workspace's own registrations, which the failed attempt may have
            # already replaced.
            Initialize-OcTools
            Reset-OcSkills
            Reset-OcCustomCommands
            Initialize-OcPlugins
            if ($script:Config -and $script:Config.mcp -and (Get-OcDictionaryCount -Dictionary $script:Config.mcp) -gt 0) { Initialize-OcMcpServers }
        }
        catch { }
        throw ("Could not switch to '$target': $failure The previous workspace is still active.")
    }

    # The new workspace is in place, so the old one's resources can be released now.
    if ($previous -and $previous -ne $target) {
        try { Invoke-OcPluginHook -Name 'OnShutdown' -Arguments @($before.Session) | Out-Null } catch { }
        try { Stop-OcMcpServers } catch { }
    }

    $script:CurrentAgent = $script:Session.agent
    if (-not $script:CurrentAgent) { $script:CurrentAgent = 'build' }
    $script:PermissionAlways = @{}
    $script:MemoryCache = @{}

    Initialize-OcTools
    Initialize-OcPlugins
    Reset-OcSkills
    Reset-OcCustomCommands

    if ($script:PermissionOptions -and -not $script:PermissionOptions.NonInteractive -and $script:Config.ui) {
        Initialize-OcTheme -Theme $script:Config.ui.theme -NoColor:(-not (Test-OcAnsiEnabled))
    }

    if ($script:Config.mcp -and (Get-OcDictionaryCount -Dictionary $script:Config.mcp) -gt 0) {
        Initialize-OcMcpServers
    }

    [void](Add-OcWorkspaceIndexEntry -Path $target)
    Save-OcSession
    return $target
}

function Invoke-OcWorkspaceCommand {
    param([string]$Arguments)

    $text = ([string]$Arguments).Trim()
    if (-not $text) {
        Write-OcWorkspaceInfo
        return
    }

    $parts = $text -split '\s+', 2
    $action = $parts[0].ToLowerInvariant()
    $rest = ''
    if ($parts.Count -gt 1) { $rest = $parts[1].Trim() }
    $rest = $rest.Trim('"', "'")

    switch ($action) {
        'current' {
            Write-OcWorkspaceInfo
        }
        'info' {
            Write-OcWorkspaceInfo
        }
        'list' {
            Write-OcWorkspaceList
        }
        'ls' {
            Write-OcWorkspaceList
        }
        'new' {
            if (-not $rest) {
                Write-OcWarning 'Usage: /workspace new <path>'
                return
            }
            $target = Resolve-OcPath -Path $rest -Base (Get-OcProjectRoot)
            [void](Switch-OcWorkspace -Path $target -Create)
            Write-OcSuccess (Get-OcText 'Workspace created: {0}' (Get-OcProjectRoot))
        }
        'switch' {
            if (-not $rest) {
                Write-OcWarning 'Usage: /workspace switch <path|number>'
                return
            }
            $target = Resolve-OcWorkspaceReference -Reference $rest
            [void](Switch-OcWorkspace -Path $target)
            Write-OcSuccess (Get-OcText 'Workspace: {0}' (Get-OcProjectRoot))
        }
        default {
            $target = Resolve-OcWorkspaceReference -Reference $text
            [void](Switch-OcWorkspace -Path $target)
            Write-OcSuccess (Get-OcText 'Workspace: {0}' (Get-OcProjectRoot))
        }
    }
}

