#Requires -Version 5.1
# One-line install, no checkout needed:
#
#   irm https://raw.githubusercontent.com/kahnzhang143/topt/main/install-online.ps1 | iex
#
# Running it again is the update: the install directory carries install.ps1's own marker, so it is
# accepted as the previous release, staged over and swapped in, and the old copy stays as a backup
# until it proves unused. The run reports whether the version actually changed.
#
# It downloads the current main branch archive from GitHub and runs the real install.ps1 from
# inside it. install.ps1 cannot be piped on its own: it copies the project files that sit next
# to it ($PSScriptRoot), and a piped script has none.
#
# This fetches and runs code from GitHub over TLS, like any installer. To read it first,
# download the archive yourself, unpack it, read install.ps1, then run it from there.
#
# No parameters on purpose: 'irm ... | iex' cannot pass any, and a plain install adds the
# launcher to the user PATH by default.
$ErrorActionPreference = 'Stop'

$repo = 'kahnzhang143/topt'
$ref = 'main'

# Re-running this one-liner IS the update path: the install directory carries the installer's
# own marker, so install.ps1 treats it as its own previous release, stages the new copy and swaps
# it in (keeping the old one as a backup until it proves unused). The version that was there is
# read first so the run can say what actually happened instead of leaving the user guessing
# whether anything changed.
$installDir = Join-Path $env:LOCALAPPDATA 'topt'
$previousVersion = ''
try {
    $stampPath = Join-Path $installDir 'src\Core\build-version.txt'
    if (Test-Path -LiteralPath $stampPath) {
        $previousVersion = ([string](Get-Content -LiteralPath $stampPath -Raw)).Trim()
    }
}
catch { $previousVersion = '' }

function Read-OcArchiveEntryBudget {
    # Read and validate before unpacking. Declared ZIP lengths are not themselves a byte budget.
    # The caller owns Stream and disposes it even when this check fails.
    param($Stream, [long]$ExpectedBytes, [long]$RemainingBytes, [byte[]]$Buffer = $null)
    if ($ExpectedBytes -lt 0 -or $RemainingBytes -lt 0 -or $ExpectedBytes -gt $RemainingBytes) { throw 'Archive entry exceeds the expanded byte budget.' }
    if ($null -eq $Buffer -or $Buffer.Length -lt 1) { $Buffer = New-Object byte[] 81920 }
    $actual = 0L
    while ($true) {
        $remaining = [Math]::Min($ExpectedBytes - $actual, $RemainingBytes - $actual)
        $wanted = [int][Math]::Min($Buffer.Length, $remaining + 1)
        $read = $Stream.Read($Buffer, 0, $wanted)
        if ($read -le 0) { break }
        $actual += $read
        if ($actual -gt $ExpectedBytes -or $actual -gt $RemainingBytes) { throw 'Archive entry actual bytes exceed its declared length or the expanded byte budget.' }
    }
    if ($actual -ne $ExpectedBytes) { throw 'Archive entry actual bytes do not match its declared length.' }
    return $actual
}

function Test-OcPackageArchiveBounds {
    # Bounds read from the archive's own metadata, before anything is extracted: a small archive with a
    # high compression ratio must not be able to fill the disk before its entry count and expanded size
    # are consulted (R05).
    param([string]$Path, [int]$MaxEntries = 5000, [long]$MaxExpandedBytes = 134217728)

    if (-not (Test-Path -LiteralPath $Path)) { throw ('The archive was not found: ' + $Path) }
    # Loaded explicitly: ZipFile lives in a different assembly on .NET Framework than on .NET 7, and a
    # cold Windows PowerShell 5.1 (a fresh one-liner bootstrap, no profile) has not necessarily loaded it
    # (P01).
    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop } catch { throw ('This PowerShell could not load System.IO.Compression.FileSystem, which is needed to inspect the archive: ' + $_.Exception.Message) }
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $entries = 0
        $expanded = 0L
        $actualExpanded = 0L
        $scanBuffer = New-Object byte[] 81920
        foreach ($entry in $zip.Entries) {
            $entries++
            if ($entries -gt $MaxEntries) { throw ('The archive has more than ' + $MaxEntries + ' entries.') }
            $expanded += [long]$entry.Length
            if ($expanded -gt $MaxExpandedBytes) {
                throw ('The archive expands to more than ' + [int]($MaxExpandedBytes / 1MB) + ' MiB; refusing to unpack it.')
            }
            $entryStream = $entry.Open()
            try { $actualExpanded += Read-OcArchiveEntryBudget -Stream $entryStream -ExpectedBytes $entry.Length -RemainingBytes ($MaxExpandedBytes - $actualExpanded) -Buffer $scanBuffer }
            finally { $entryStream.Dispose() }
        }
        return @{ entries = $entries; expandedBytes = $expanded; actualExpandedBytes = $actualExpanded }
    }
    finally { $zip.Dispose() }
}

# Test seam: define the helpers and stop before touching the network or this machine, so the archive
# bounds can be driven with fixture archives in CI.
if ($env:OC_ONLINE_HELPERS_ONLY) { return }

# GitHub refuses TLS 1.0/1.1, and a stock Windows PowerShell 5.1 still negotiates those.
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}
catch { }

$zip = Join-Path $env:TEMP ('topt-online-' + [guid]::NewGuid().ToString('N') + '.zip')
$dir = Join-Path $env:TEMP ('topt-online-' + [guid]::NewGuid().ToString('N'))
try {
    # Resolve the exact commit before downloading anything, then download that commit: asking
    # for the branch archive and the branch head separately can straddle a push, which would
    # stamp the archive with a commit it does not contain.
    # git first (no rate limit), the API second (no git needed; anonymous callers are limited).
    $sha = ''
    try {
        $gitExe = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($gitExe) {
            # lowSpeedLimit/Time bound a transfer that stalls, so a hung remote cannot hang setup.
            $ls = @(& $gitExe.Source -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 ls-remote ('https://github.com/' + $repo) ('refs/heads/' + $ref) 2>$null)
            if ($LASTEXITCODE -eq 0 -and $ls.Count -gt 0) { $sha = ([string]$ls[0]).Split([char]9)[0].Trim() }
        }
    }
    catch { }
    if (-not $sha) {
        try {
            $json = Invoke-WebRequest -Uri ('https://api.github.com/repos/' + $repo + '/commits/' + $ref) -UseBasicParsing -Headers @{ 'User-Agent' = 'topt-install-online' } -TimeoutSec 30
            $sha = [string](($json.Content | ConvertFrom-Json).sha)
        }
        catch { }
    }

    if ($sha.Length -ge 7) {
        Write-Host ('== Downloading ' + $repo + ' at ' + $sha.Substring(0, 7)) -ForegroundColor Cyan
        $url = 'https://codeload.github.com/' + $repo + '/zip/' + $sha
    }
    else {
        Write-Host ('== Downloading ' + $repo + ' (' + $ref + ')') -ForegroundColor DarkYellow
        Write-Host '   (the commit could not be resolved, so the installed copy will show no version)' -ForegroundColor DarkYellow
        $url = 'https://codeload.github.com/' + $repo + '/zip/refs/heads/' + $ref
    }
    Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing -TimeoutSec 120

    # Bound what is about to be unpacked, from the archive's own metadata and *before* anything is
    # written to disk: the previous check looked at the downloaded size and then expanded first, so a
    # small 64 MiB archive with a high compression ratio could fill the disk before the entry-count and
    # expanded-byte checks (which ran after the fact) rejected it (R05).
    $archive = Get-Item -LiteralPath $zip
    if ($archive.Length -le 0 -or $archive.Length -gt 67108864) { throw ('The archive is ' + $archive.Length + ' bytes, which is outside the expected range.') }
    $maxEntries = 5000
    $maxExpandedBytes = 134217728
    [void](Test-OcPackageArchiveBounds -Path $zip -MaxEntries $maxEntries -MaxExpandedBytes $maxExpandedBytes)
    Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force

    $roots = @(Get-ChildItem -LiteralPath $dir -Directory)
    if ($roots.Count -ne 1) { throw 'The archive did not contain exactly one top-level folder.' }
    $root = $roots[0].FullName
    $installer = Join-Path $root 'install.ps1'
    if (-not (Test-Path -LiteralPath $installer)) { throw 'install.ps1 is missing from the archive.' }
    $unpacked = @(Get-ChildItem -LiteralPath $dir -Recurse -File)
    if ($unpacked.Count -gt 5000) { throw 'The archive contained more files than an install should.' }

    if ($sha.Length -ge 7) {
        # The archive carries no .git, so install.ps1 cannot derive a build stamp the way it does
        # in a checkout: it falls back to src\Core\build-version.txt. Leave the commit we actually
        # downloaded where the installer looks.
        Set-Content -LiteralPath (Join-Path $root 'src\Core\build-version.txt') -Value $sha.Substring(0, 7) -Encoding ASCII -Force
        Write-Host ('   build stamp ' + $sha.Substring(0, 7)) -ForegroundColor DarkGray
    }

    # A child PowerShell, and not '& $installer': install.ps1 defines helper functions at its
    # top level, which '&' would leave behind in the caller's session. Bypass also covers the
    # mark of the web that an unpacked download can carry.
    $candidate = Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $candidate) { $candidate = Get-Command powershell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 }
    if (-not $candidate) { throw 'Neither pwsh nor powershell was found on PATH.' }

    & $candidate.Source -NoProfile -ExecutionPolicy Bypass -File $installer
    if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) { throw ('The installer exited with code ' + $LASTEXITCODE + '.') }

    # Say whether this run changed anything, so "already up to date" is distinguishable from a
    # real update. An install with no stamp is an older release or a first install.
    if ($sha.Length -ge 7) {
        $fresh = $sha.Substring(0, 7)
        if ($previousVersion -and $previousVersion -eq $fresh) {
            Write-Host ('== Already at ' + $fresh + '; the existing install was refreshed in place.') -ForegroundColor Green
        }
        elseif ($previousVersion) {
            Write-Host ('== Updated ' + $previousVersion + ' -> ' + $fresh) -ForegroundColor Green
        }
        else {
            Write-Host ('== Installed ' + $fresh) -ForegroundColor Green
        }
    }
}
finally {
    Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
}
