# Computer use: screenshot capture and mouse/keyboard control on Windows.
#
# This is the most powerful capability in the project: it can read the screen and drive
# the mouse and keyboard. It is therefore off by default and is only wired up by the
# interactive CLI (see Set-OcComputerUse); the permission rules and -ReadOnly still apply
# to every call. Nothing here executes a shell, so no text on screen is ever run.
#
# A host antivirus/AMSI policy may refuse to load this file (screen capture + SendInput +
# clipboard is the shape it blocks). The module then loads without computer use rather than
# failing, and the tool is simply not offered; see docs/computer-use.md.

$script:OcComputerNativeReady = $false
# Where the last screenshot was taken from, so image coordinates map back to the screen.
$script:OcComputerLastShot = $null

function Test-OcComputerAvailable {
    if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) { return $false }
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    }
    catch { return $false }
    return $true
}

function Initialize-OcComputerNative {
    if ($script:OcComputerNativeReady) { return }
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -Namespace ToptComputer -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, int dx, int dy, uint dwData, System.UIntPtr dwExtraInfo);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, System.UIntPtr dwExtraInfo);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int GetSystemMetrics(int nIndex);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public System.IntPtr dwExtraInfo; }
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public System.IntPtr dwExtraInfo; }
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Explicit)] public struct INPUTUNION { [System.Runtime.InteropServices.FieldOffset(0)] public MOUSEINPUT mi; [System.Runtime.InteropServices.FieldOffset(0)] public KEYBDINPUT ki; }
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct INPUT { public uint type; public INPUTUNION u; }
public static void TypeUnicode(string text) {
    if (string.IsNullOrEmpty(text)) { return; }
    var inputs = new INPUT[text.Length * 2];
    for (int i = 0; i < text.Length; i++) {
        inputs[i * 2].type = 1; inputs[i * 2].u.ki.wScan = text[i]; inputs[i * 2].u.ki.dwFlags = 4;
        inputs[i * 2 + 1].type = 1; inputs[i * 2 + 1].u.ki.wScan = text[i]; inputs[i * 2 + 1].u.ki.dwFlags = 6;
    }
    SendInput((uint)inputs.Length, inputs, System.Runtime.InteropServices.Marshal.SizeOf(typeof(INPUT)));
}
'@ -ErrorAction Stop
    $script:OcComputerNativeReady = $true
}

function Get-OcComputerConfig {
    $defaults = @{ enabled = $false; maxWidth = 1280; format = 'png'; quality = 80; showCursor = $true; monitor = 0; allowInput = $true }
    $config = Get-OcConfig
    if ($config -and $config.computer -is [System.Collections.IDictionary]) {
        foreach ($key in @($defaults.Keys)) {
            if ($config.computer.Contains($key) -and $null -ne $config.computer[$key]) { $defaults[$key] = $config.computer[$key] }
        }
    }
    return $defaults
}

function Get-OcComputerBounds {
    # The capture rectangle: the whole virtual desktop, or one monitor by 1-based index.
    param([int]$Monitor = 0)
    if (-not (Test-OcComputerAvailable)) { throw 'Computer use is available on Windows only.' }
    if ($Monitor -gt 0) {
        $screens = @([System.Windows.Forms.Screen]::AllScreens)
        if ($Monitor -gt $screens.Count) { throw ("Monitor $Monitor does not exist; there are $($screens.Count).") }
        $screen = $screens[$Monitor - 1]
        return @{ X = $screen.Bounds.X; Y = $screen.Bounds.Y; Width = $screen.Bounds.Width; Height = $screen.Bounds.Height; Name = $screen.DeviceName }
    }
    $v = [System.Windows.Forms.SystemInformation]::VirtualScreen
    return @{ X = $v.X; Y = $v.Y; Width = $v.Width; Height = $v.Height; Name = 'all' }
}

function Get-OcComputerScreenshot {
    # Capture, downscale to the configured width and return a base64 image. The scale is
    # remembered so a later click in image pixels lands on the right screen pixel.
    param([string]$Monitor = '')
    if (-not (Test-OcComputerAvailable)) { throw 'Computer use is available on Windows only.' }
    $settings = Get-OcComputerConfig
    $index = 0
    if ($Monitor) { if (-not [int]::TryParse($Monitor, [ref]$index)) { throw 'monitor must be a number.' } }
    elseif ($settings.monitor) { $index = [int]$settings.monitor }
    $bounds = Get-OcComputerBounds -Monitor $index

    $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
    try {
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        try { $graphics.CopyFromScreen($bounds.X, $bounds.Y, 0, 0, $bitmap.Size) } finally { $graphics.Dispose() }

        $maxWidth = [int]$settings.maxWidth
        if ($maxWidth -le 0) { $maxWidth = 1280 }
        $scale = 1.0
        if ($bounds.Width -gt $maxWidth) { $scale = $maxWidth / $bounds.Width }
        $width = [int][Math]::Round($bounds.Width * $scale)
        $height = [int][Math]::Round($bounds.Height * $scale)
        if ($width -lt 1) { $width = 1 }
        if ($height -lt 1) { $height = 1 }

        $target = $bitmap
        if ($scale -lt 1.0) {
            $target = New-Object System.Drawing.Bitmap $width, $height
            $g2 = [System.Drawing.Graphics]::FromImage($target)
            try {
                $g2.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g2.DrawImage($bitmap, 0, 0, $width, $height)
            }
            finally { $g2.Dispose() }
        }
        else { $width = $bounds.Width; $height = $bounds.Height }

        try {
            $format = 'png'
            if ($settings.format) { $format = ([string]$settings.format).ToLowerInvariant() }
            $mediaType = 'image/png'
            $imageFormat = [System.Drawing.Imaging.ImageFormat]::Png
            if ($format -eq 'jpeg' -or $format -eq 'jpg') { $mediaType = 'image/jpeg'; $imageFormat = [System.Drawing.Imaging.ImageFormat]::Jpeg }
            $stream = New-Object System.IO.MemoryStream
            try {
                if ($mediaType -eq 'image/jpeg') {
                    $codec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' } | Select-Object -First 1
                    $quality = [int]$settings.quality
                    if ($quality -le 0 -or $quality -gt 100) { $quality = 80 }
                    $encoderParams = New-Object System.Drawing.Imaging.EncoderParameters 1
                    $encoderParams.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), ([long]$quality)
                    $target.Save($stream, $codec, $encoderParams)
                }
                else { $target.Save($stream, $imageFormat) }
                $bytes = $stream.ToArray()
            }
            finally { $stream.Dispose() }
        }
        finally { if ($scale -lt 1.0) { $target.Dispose() } }
    }
    finally { $bitmap.Dispose() }

    $script:OcComputerLastShot = @{
        imageWidth = $width; imageHeight = $height
        screenX = $bounds.X; screenY = $bounds.Y
        screenWidth = $bounds.Width; screenHeight = $bounds.Height
    }
    return @{
        mediaType = $mediaType
        data = [Convert]::ToBase64String($bytes)
        imageWidth = $width
        imageHeight = $height
        screenWidth = $bounds.Width
        screenHeight = $bounds.Height
        bytes = $bytes.Length
    }
}

function Resolve-OcComputerPoint {
    # An image pixel (what the model saw) to an absolute screen pixel. Without a prior
    # screenshot the point is treated as already being a screen coordinate.
    param([double]$X, [double]$Y)
    $shot = $script:OcComputerLastShot
    if ($shot -and $shot.imageWidth -gt 0 -and $shot.imageHeight -gt 0) {
        $sx = $shot.screenWidth / $shot.imageWidth
        $sy = $shot.screenHeight / $shot.imageHeight
        return @{ X = [int][Math]::Round($shot.screenX + $X * $sx); Y = [int][Math]::Round($shot.screenY + $Y * $sy) }
    }
    return @{ X = [int][Math]::Round($X); Y = [int][Math]::Round($Y) }
}

function Get-OcComputerKeyCode {
    param([string]$Key)
    $map = @{
        'ENTER' = 0x0D; 'RETURN' = 0x0D; 'TAB' = 0x09; 'ESC' = 0x1B; 'ESCAPE' = 0x1B; 'SPACE' = 0x20;
        'BACKSPACE' = 0x08; 'DELETE' = 0x2E; 'DEL' = 0x2E; 'INSERT' = 0x2D; 'HOME' = 0x24; 'END' = 0x23;
        'PAGEUP' = 0x21; 'PAGEDOWN' = 0x22; 'UP' = 0x26; 'DOWN' = 0x28; 'LEFT' = 0x25; 'RIGHT' = 0x27;
        'CAPSLOCK' = 0x14; 'PRINTSCREEN' = 0x2C; 'CTRL' = 0x11; 'CONTROL' = 0x11; 'SHIFT' = 0x10;
        'ALT' = 0x12; 'WIN' = 0x5B; 'META' = 0x5B; 'CMD' = 0x5B; 'MENU' = 0x5D;
        'F1' = 0x70; 'F2' = 0x71; 'F3' = 0x72; 'F4' = 0x73; 'F5' = 0x74; 'F6' = 0x75;
        'F7' = 0x76; 'F8' = 0x77; 'F9' = 0x78; 'F10' = 0x79; 'F11' = 0x7A; 'F12' = 0x7B
    }
    $name = ([string]$Key).Trim().ToUpperInvariant()
    if ($map.ContainsKey($name)) { return [int]$map[$name] }
    if ($name.Length -eq 1) {
        $ch = $name[0]
        if (($ch -ge 'A' -and $ch -le 'Z') -or ($ch -ge '0' -and $ch -le '9')) { return [int][char]$ch }
    }
    throw ("Unknown key: " + $Key)
}

function Get-OcComputerExtendedKeys {
    # Keys that have to be sent with KEYEVENTF_EXTENDEDKEY or the arrow block misbehaves.
    return @(0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x2C)
}

function Invoke-OcComputerKeyChord {
    param([string]$Chord)
    if ([string]::IsNullOrWhiteSpace($Chord)) { throw 'key is required.' }
    $parts = @($Chord -split '\+' | Where-Object { $_ -ne '' })
    if ($parts.Count -eq 0) { throw 'key is required.' }
    $extended = Get-OcComputerExtendedKeys
    $codes = @()
    foreach ($part in $parts) { $codes += (Get-OcComputerKeyCode -Key $part) }
    # Every part but the last is held down while the last is pressed and released.
    $held = @()
    for ($i = 0; $i -lt $codes.Count - 1; $i++) {
        $code = $codes[$i]
        $flags = if ($extended -contains $code) { 1 } else { 0 }
        [ToptComputer.Native]::keybd_event([byte]$code, 0, [uint32]$flags, [UIntPtr]::Zero)
        $held += @{ code = $code; flags = $flags }
    }
    $last = $codes[$codes.Count - 1]
    $lastFlags = if ($extended -contains $last) { 1 } else { 0 }
    [ToptComputer.Native]::keybd_event([byte]$last, 0, [uint32]$lastFlags, [UIntPtr]::Zero)
    [ToptComputer.Native]::keybd_event([byte]$last, 0, [uint32]($lastFlags -bor 2), [UIntPtr]::Zero)
    for ($i = $held.Count - 1; $i -ge 0; $i--) {
        [ToptComputer.Native]::keybd_event([byte]$held[$i].code, 0, [uint32]($held[$i].flags -bor 2), [UIntPtr]::Zero)
    }
}

function Invoke-OcComputerSta {
    # Clipboard access needs a single-threaded apartment; PowerShell 7's main thread is MTA,
    # so the work runs on a throwaway STA runspace. The body is a script *string* because a
    # scriptblock's captured variables do not survive into another runspace.
    param([string]$Script)
    $ps = [powershell]::Create()
    $rs = [runspacefactory]::CreateRunspace()
    try {
        $rs.ApartmentState = 'STA'
        $rs.ThreadOptions = 'ReuseThread'
        $rs.Open()
        $ps.Runspace = $rs
        [void]$ps.AddScript($Script)
        return @($ps.Invoke())
    }
    finally {
        try { $ps.Dispose() } catch { }
        try { $rs.Close() } catch { }
        try { $rs.Dispose() } catch { }
    }
}

function Invoke-OcComputerMouse {
    param([string]$Button, [int]$Clicks = 1)
    $down = 0x02; $up = 0x04
    if ($Button -eq 'right') { $down = 0x08; $up = 0x10 }
    elseif ($Button -eq 'middle') { $down = 0x20; $up = 0x40 }
    for ($i = 0; $i -lt $Clicks; $i++) {
        [ToptComputer.Native]::mouse_event([uint32]$down, 0, 0, 0, [UIntPtr]::Zero)
        [ToptComputer.Native]::mouse_event([uint32]$up, 0, 0, 0, [UIntPtr]::Zero)
        if ($i -lt ($Clicks - 1)) { Start-Sleep -Milliseconds 40 }
    }
}

function Invoke-OcComputerAction {
    # Runs one computer action. Returns a small hashtable: { text; image } where image is
    # set only for a screenshot. Coordinates are image pixels from the last screenshot.
    param([string]$Action, [hashtable]$Params)
    if ($null -eq $Params) { $Params = @{} }
    Initialize-OcComputerNative
    $settings = Get-OcComputerConfig
    $action = ([string]$Action).Trim().ToLowerInvariant()

    $point = $null
    if ($Params.ContainsKey('coordinate') -and $Params['coordinate']) {
        $xy = @($Params['coordinate'])
        if ($xy.Count -ge 2) { $point = Resolve-OcComputerPoint -X ([double]$xy[0]) -Y ([double]$xy[1]) }
    }
    elseif ($Params.ContainsKey('x') -or $Params.ContainsKey('y')) {
        $point = Resolve-OcComputerPoint -X ([double]$Params['x']) -Y ([double]$Params['y'])
    }

    switch ($action) {
        'screenshot' {
            if (-not $settings.enabled) { throw 'Computer use is not enabled.' }
            $monitor = ''
            if ($Params.ContainsKey('monitor') -and $null -ne $Params['monitor']) { $monitor = [string]$Params['monitor'] }
            $shot = Get-OcComputerScreenshot -Monitor $monitor
            $text = ('Screenshot {0}x{1} (screen {2}x{3}). Clicks use these image pixel coordinates.' -f $shot.imageWidth, $shot.imageHeight, $shot.screenWidth, $shot.screenHeight)
            return @{ text = $text; image = $shot }
        }
        'cursor_position' {
            $p = New-Object ToptComputer.Native+POINT
            [void][ToptComputer.Native]::GetCursorPos([ref]$p)
            $shot = $script:OcComputerLastShot
            if ($shot -and $shot.imageWidth -gt 0) {
                $ix = [int][Math]::Round(($p.X - $shot.screenX) * $shot.imageWidth / $shot.screenWidth)
                $iy = [int][Math]::Round(($p.Y - $shot.screenY) * $shot.imageHeight / $shot.screenHeight)
                return @{ text = ("Cursor at image $ix,$iy (screen $($p.X),$($p.Y)).") }
            }
            return @{ text = ("Cursor at screen $($p.X),$($p.Y).") }
        }
        'mouse_move' {
            if (-not $point) { throw 'x and y (or coordinate) are required.' }
            [void][ToptComputer.Native]::SetCursorPos($point.X, $point.Y)
            return @{ text = ("Moved to $($point.X),$($point.Y).") }
        }
        'right_click' { if (-not $point) { throw 'x and y are required.' }; [void][ToptComputer.Native]::SetCursorPos($point.X, $point.Y); Invoke-OcComputerMouse -Button 'right'; return @{ text = ("Right-clicked $($point.X),$($point.Y).") } }
        'middle_click' { if (-not $point) { throw 'x and y are required.' }; [void][ToptComputer.Native]::SetCursorPos($point.X, $point.Y); Invoke-OcComputerMouse -Button 'middle'; return @{ text = ("Middle-clicked $($point.X),$($point.Y).") } }
        'double_click' { if (-not $point) { throw 'x and y are required.' }; [void][ToptComputer.Native]::SetCursorPos($point.X, $point.Y); Invoke-OcComputerMouse -Button 'left' -Clicks 2; return @{ text = ("Double-clicked $($point.X),$($point.Y).") } }
        'triple_click' { if (-not $point) { throw 'x and y are required.' }; [void][ToptComputer.Native]::SetCursorPos($point.X, $point.Y); Invoke-OcComputerMouse -Button 'left' -Clicks 3; return @{ text = ("Triple-clicked $($point.X),$($point.Y).") } }
        'left_click' { if (-not $point) { throw 'x and y are required.' }; [void][ToptComputer.Native]::SetCursorPos($point.X, $point.Y); Invoke-OcComputerMouse -Button 'left'; return @{ text = ("Clicked $($point.X),$($point.Y).") } }
        'left_click_drag' {
            $start = $point
            if (-not $start) { throw 'The drag start (x,y) is required.' }
            $end = $null
            if ($Params.ContainsKey('end') -and $Params['end']) {
                $e = @($Params['end'])
                if ($e.Count -ge 2) { $end = Resolve-OcComputerPoint -X ([double]$e[0]) -Y ([double]$e[1]) }
            }
            elseif ($Params.ContainsKey('x2') -or $Params.ContainsKey('y2')) {
                $end = Resolve-OcComputerPoint -X ([double]$Params['x2']) -Y ([double]$Params['y2'])
            }
            if (-not $end) { throw 'The drag end (x2,y2 or end) is required.' }
            [void][ToptComputer.Native]::SetCursorPos($start.X, $start.Y)
            [ToptComputer.Native]::mouse_event(0x02, 0, 0, 0, [UIntPtr]::Zero)
            Start-Sleep -Milliseconds 60
            [void][ToptComputer.Native]::SetCursorPos($end.X, $end.Y)
            Start-Sleep -Milliseconds 60
            [ToptComputer.Native]::mouse_event(0x04, 0, 0, 0, [UIntPtr]::Zero)
            return @{ text = ("Dragged $($start.X),$($start.Y) to $($end.X),$($end.Y).") }
        }
        'scroll' {
            if ($point) { [void][ToptComputer.Native]::SetCursorPos($point.X, $point.Y) }
            $direction = 'down'
            if ($Params.ContainsKey('direction') -and $Params['direction']) { $direction = ([string]$Params['direction']).ToLowerInvariant() }
            elseif ($Params.ContainsKey('scroll_direction') -and $Params['scroll_direction']) { $direction = ([string]$Params['scroll_direction']).ToLowerInvariant() }
            $amount = 3
            if ($Params.ContainsKey('amount') -and $null -ne $Params['amount']) { $amount = [int]$Params['amount'] }
            if ($amount -lt 1) { $amount = 1 }
            if ($amount -gt 50) { $amount = 50 }
            $delta = 120 * $amount
            $flags = 0x0800
            $data = $delta
            if ($direction -eq 'up') { $data = $delta }
            elseif ($direction -eq 'down') { $data = -$delta }
            elseif ($direction -eq 'left') { $flags = 0x1000; $data = $delta }
            elseif ($direction -eq 'right') { $flags = 0x1000; $data = -$delta }
            [ToptComputer.Native]::mouse_event([uint32]$flags, 0, 0, [uint32]$data, [UIntPtr]::Zero)
            return @{ text = ("Scrolled $direction $amount.") }
        }
        'type' {
            $text = ''
            if ($Params.ContainsKey('text') -and $null -ne $Params['text']) { $text = [string]$Params['text'] }
            if (-not $text) { throw 'text is required.' }
            if ($text.Length -gt 10000) { throw 'text is limited to 10000 characters per call.' }
            [ToptComputer.Native]::TypeUnicode($text)
            return @{ text = ("Typed $($text.Length) character(s).") }
        }
        'key' {
            $key = ''
            if ($Params.ContainsKey('key') -and $null -ne $Params['key']) { $key = [string]$Params['key'] }
            elseif ($Params.ContainsKey('text') -and $null -ne $Params['text']) { $key = [string]$Params['text'] }
            Invoke-OcComputerKeyChord -Chord $key
            return @{ text = ("Pressed $key.") }
        }
        'wait' {
            $seconds = 1
            if ($Params.ContainsKey('seconds') -and $null -ne $Params['seconds']) { $seconds = [double]$Params['seconds'] }
            elseif ($Params.ContainsKey('amount') -and $null -ne $Params['amount']) { $seconds = [double]$Params['amount'] }
            if ($seconds -lt 0) { $seconds = 0 }
            if ($seconds -gt 10) { $seconds = 10 }
            Start-Sleep -Milliseconds ([int]($seconds * 1000))
            return @{ text = ("Waited $seconds s.") }
        }
        'clipboard_get' {
            $value = Invoke-OcComputerSta -Script "Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Clipboard]::GetText()"
            $text = if ($value.Count -gt 0 -and $null -ne $value[0]) { [string]$value[0] } else { '' }
            if ($text.Length -gt 4000) { $text = $text.Substring(0, 4000) + '...' }
            return @{ text = ('Clipboard: ' + $text) }
        }
        'clipboard_set' {
            $text = ''
            if ($Params.ContainsKey('text') -and $null -ne $Params['text']) { $text = [string]$Params['text'] }
            if ($text.Length -gt 20000) { throw 'clipboard text is limited to 20000 characters.' }
            $literal = $text.Replace("'", "''")
            Invoke-OcComputerSta -Script ("Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Clipboard]::SetText('" + $literal + "')") | Out-Null
            return @{ text = ("Copied $($text.Length) character(s) to the clipboard.") }
        }
        default { throw ("Unknown computer action: " + $Action) }
    }
}

# Reached only when this whole file parsed and ran: the module uses it to decide whether
# the computer tool may be registered at all (a host AV policy can block this file).
$script:OcComputerLoaded = $true
