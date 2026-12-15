#Requires -Version 5.1
# One-line install, no checkout needed:
#
#   irm https://raw.githubusercontent.com/kahnzhang143/topt/main/install-online.ps1 | iex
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

# GitHub refuses TLS 1.0/1.1, and a stock Windows PowerShell 5.1 still negotiates those.
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}
catch { }

$zip = Join-Path $env:TEMP ('topt-online-' + [guid]::NewGuid().ToString('N') + '.zip')
$dir = Join-Path $env:TEMP ('topt-online-' + [guid]::NewGuid().ToString('N'))
try {
    Write-Host ('== Downloading ' + $repo + ' (' + $ref + ')') -ForegroundColor Cyan
    Invoke-WebRequest -Uri ('https://codeload.github.com/' + $repo + '/zip/refs/heads/' + $ref) -OutFile $zip -UseBasicParsing
    Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force

    $roots = @(Get-ChildItem -LiteralPath $dir -Directory)
    if ($roots.Count -ne 1) { throw 'The archive did not contain exactly one top-level folder.' }
    $installer = Join-Path $roots[0].FullName 'install.ps1'
    if (-not (Test-Path -LiteralPath $installer)) { throw 'install.ps1 is missing from the archive.' }

    # A child PowerShell, and not '& $installer': install.ps1 defines helper functions at its
    # top level, which '&' would leave behind in the caller's session. Bypass also covers the
    # mark of the web that an unpacked download can carry.
    $candidate = Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $candidate) { $candidate = Get-Command powershell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 }
    if (-not $candidate) { throw 'Neither pwsh nor powershell was found on PATH.' }

    & $candidate.Source -NoProfile -ExecutionPolicy Bypass -File $installer
    if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) { throw ('The installer exited with code ' + $LASTEXITCODE + '.') }
}
finally {
    Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
}
