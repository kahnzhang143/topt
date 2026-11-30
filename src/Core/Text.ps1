# UI localization. English is the source language; Chinese lives in Text.zh.json.

$script:OcTextZh = $null

function Get-OcLanguage {
    $config = $script:Config
    if ($config -and $config.ui -and $config.ui.language) {
        $value = ([string]$config.ui.language).ToLowerInvariant()
        if ($value -in @('zh', 'zh-cn', 'zh-hans', 'cn', 'chinese', 'chinese-simplified')) { return 'zh' }
    }
    return 'en'
}

function ConvertTo-OcLanguageCode {
    param([string]$Language)

    $value = ([string]$Language).ToLowerInvariant()
    if ($value -in @('zh', 'zh-cn', 'zh-hans', 'cn', 'chinese', 'chinese-simplified')) { return 'zh' }
    if ($value -in @('en', 'en-us', 'en-gb', 'english')) { return 'en' }
    throw "Unsupported language: $Language. Use en or zh."
}

function Get-OcTextDictionary {
    if ($null -ne $script:OcTextZh) { return $script:OcTextZh }

    $dictionary = @{}
    $path = Join-Path $PSScriptRoot 'Text.zh.json'
    if (Test-Path -LiteralPath $path) {
        try {
            $raw = Read-OcJsonFile -Path $path
            if ($raw -is [System.Collections.IDictionary]) {
                foreach ($key in $raw.Keys) {
                    if ($null -eq $key) { continue }
                    $dictionary[[string]$key] = [string]$raw[$key]
                }
            }
        }
        catch {
            $dictionary = @{}
        }
    }
    $script:OcTextZh = $dictionary
    return $dictionary
}

function Reset-OcTextDictionary {
    $script:OcTextZh = $null
}

function Get-OcText {
    param([string]$Key, $Arguments)

    if ([string]::IsNullOrEmpty($Key)) { return $Key }

    $text = $Key
    if ((Get-OcLanguage) -eq 'zh') {
        $dictionary = Get-OcTextDictionary
        if ($dictionary.ContainsKey($Key)) { $text = [string]$dictionary[$Key] }
    }

    if ($null -ne $Arguments) {
        $index = 0
        foreach ($argument in @($Arguments)) {
            $text = $text.Replace('{' + $index + '}', [string]$argument)
            $index++
        }
    }
    return $text
}

function Convert-OcUiText {
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    if ((Get-OcLanguage) -ne 'zh') { return $Text }

    $dictionary = Get-OcTextDictionary
    if ($dictionary.Count -eq 0) { return $Text }

    $trimmed = $Text.Trim()
    if ($trimmed.Length -eq 0) { return $Text }

    $leading = $Text.Substring(0, $Text.IndexOf($trimmed))
    $trailing = $Text.Substring($leading.Length + $trimmed.Length)

    # Whole-string match first.
    if ($dictionary.ContainsKey($trimmed)) {
        return ($leading + [string]$dictionary[$trimmed] + $trailing)
    }

    # Then translate an aligned label such as "model      provider/model".
    # Requiring two spaces keeps code, diff and file content untouched.
    $match = [regex]::Match($trimmed, '^(?<label>[A-Za-z][A-Za-z0-9_-]*)(?<gap>\s{2,})(?<rest>.*)$')
    if ($match.Success -and $dictionary.ContainsKey($match.Groups['label'].Value)) {
        $labelText = [string]$dictionary[$match.Groups['label'].Value]
        return ($leading + $labelText + $match.Groups['gap'].Value + $match.Groups['rest'].Value + $trailing)
    }
    return $Text
}
