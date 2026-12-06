# CardCheck_MSCGUI.ps1 - By TyRaS-SW
# Capture Card Analyzer for MPV-SW-Capture - reports modes, USB speed and runs live tests
# PowerShell 5+ / Windows 10-11.  Results: tools\user\CardCheck_Results.json, reports: tools\user\results
# Translations: EXTAPP_<lang>.dat (keys "03_")

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$script:ToolVersion = "3.0-wpf"

# ============================================================
#  APP MODEL ID
# ============================================================
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class CardCheckAppId {
    [DllImport("shell32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
    public static extern int SetCurrentProcessExplicitAppUserModelID(string AppID);
}
"@
try { [CardCheckAppId]::SetCurrentProcessExplicitAppUserModelID("TyRaS.MPVSWCapture.CardCheck") | Out-Null } catch {}

# ============================================================
#  ENCODINGS
# ============================================================
# JSON, BAT and DAT files are written without BOM; the TXT report keeps a BOM so Notepad detects UTF-8.
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Utf8Bom   = New-Object System.Text.UTF8Encoding($true)

# ============================================================
#  PATHS
# ============================================================
# Root = folder that holds mpv.exe (or data\MPV-SW-Capture.bat). Works wherever this script is placed.
function Get-RootDir {
    $scriptDir = if ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
    $d = $scriptDir
    for ($i = 0; $i -lt 5 -and $d; $i++) {
        if ((Test-Path (Join-Path $d 'mpv.exe')) -or (Test-Path (Join-Path $d 'data\MPV-SW-Capture.bat'))) { return $d }
        $parent = Split-Path -Parent $d
        if (-not $parent -or $parent -eq $d) { break }
        $d = $parent
    }
    # legacy layout: ROOT\data\script\<this file>
    if ((Split-Path $scriptDir -Leaf) -eq 'script' -and (Split-Path (Split-Path $scriptDir -Parent) -Leaf) -eq 'data') {
        return Split-Path -Parent (Split-Path -Parent $scriptDir)
    }
    return $scriptDir
}
$script:RootDir      = Get-RootDir
$script:DataDir      = Join-Path $script:RootDir "data"
$script:UserDir      = Join-Path $script:RootDir "tools\user"
$script:JsonPath     = Join-Path $script:UserDir "CardCheck_Results.json"
$script:ResultsDir   = Join-Path $script:UserDir "results"
$script:BatPath      = Join-Path $script:DataDir "MPV-SW-Capture.bat"
$script:AudioModeTxt = Join-Path $script:DataDir "menu\audio_mode.txt"
$script:ScaleModeTxt    = Join-Path $script:DataDir "menu\msc_scale_mode.txt"   # "yes" = GPU shader, "no" = CPU scaling
$script:FfplayPath   = Join-Path $script:RootDir "ffplay.exe"
$script:FfmpegPath   = $null
if (Test-Path (Join-Path $script:RootDir "ffmpeg.exe")) {
    $script:FfmpegPath = Join-Path $script:RootDir "ffmpeg.exe"
} else {
    try { $c = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue; if ($c) { $script:FfmpegPath = $c.Source } } catch {}
}

# ============================================================
#  LANGUAGE (same system as the other external apps)
#    active language : data\lang\OSDLang.dat            (shared with the OSD / StreamMenu)
#    language list   : data\lang\language_list.dat
#    texts           : data\lang\EXTAPP_<lang>.dat      (key=value, UTF-8, falls back to "en")
#    this program uses the keys that start with "03_" (and "shared_" for common ones)
# ============================================================
$script:LangDir        = Join-Path $script:RootDir "data\lang"
$script:OSDLangFile    = Join-Path $script:LangDir "OSDLang.dat"
$script:LangListFile   = Join-Path $script:LangDir "language_list.dat"
$script:LangFilePrefix = "EXTAPP"
$script:KeyPrefix      = "03_"

function Get-CurrentLanguage {
    if (-not (Test-Path $script:OSDLangFile)) { return "en" }
    try {
        $content = [System.IO.File]::ReadAllText($script:OSDLangFile, [System.Text.Encoding]::UTF8)
        $content = $content.Trim().TrimStart([char]0xFEFF)
        if ($content -eq "") { return "en" }
        return $content
    } catch { return "en" }
}

function Set-CurrentLanguage {
    param([string]$Lang)
    try {
        [System.IO.File]::WriteAllText($script:OSDLangFile, $Lang, $script:Utf8NoBom)
        return $true
    } catch { return $false }
}

function Get-AvailableLanguages {
    $defaults = @("en")
    if (-not (Test-Path $script:LangListFile)) { return $defaults }
    $langs = @()
    try {
        foreach ($line in [System.IO.File]::ReadAllLines($script:LangListFile, [System.Text.Encoding]::UTF8)) {
            $clean = $line.Trim().TrimStart([char]0xFEFF)
            if ($clean -ne "" -and -not $clean.StartsWith("#")) { $langs += $clean }
        }
    } catch { }
    if ($langs.Count -eq 0) { return $defaults }
    return $langs
}

$script:LangDict = @{}
$script:CurrentLang = "en"

function Load-LangDict {
    param([string]$Lang)
    $script:LangDict = @{}
    foreach ($l in @($Lang, "en")) {
        $file = Join-Path $script:LangDir ($script:LangFilePrefix + "_" + $l + ".dat")
        if (-not (Test-Path $file)) { continue }
        try {
            $content = [System.IO.File]::ReadAllText($file, [System.Text.Encoding]::UTF8)
            foreach ($line in ($content -split "`r?`n")) {
                $line = $line.Trim().TrimStart([char]0xFEFF)
                if ($line -eq "" -or $line.StartsWith("#")) { continue }
                $eq = $line.IndexOf("=")
                if ($eq -lt 1) { continue }
                $k = $line.Substring(0, $eq).Trim()
                $v = $line.Substring($eq + 1).Trim()
                # the .dat files may write line breaks as PowerShell escapes
                $v = $v.Replace('`r`n', "`r`n").Replace('`n', "`n")
                if (-not $script:LangDict.ContainsKey($k)) { $script:LangDict[$k] = $v }
            }
        } catch { }
    }
}

# Key lookup: 03_<Key>, then shared_<Key>, then the key itself
function T {
    param([string]$Key)
    $k1 = $script:KeyPrefix + $Key
    if ($script:LangDict.ContainsKey($k1)) { return $script:LangDict[$k1] }
    $k2 = "shared_" + $Key
    if ($script:LangDict.ContainsKey($k2)) { return $script:LangDict[$k2] }
    return $Key
}

# Translated text with {0} {1} placeholders
function TF([string]$Key, [object[]]$a) {
    $fmt = T $Key
    try { return [string]::Format($fmt, $a) } catch { return $fmt }
}

# Display width of a string in a monospace font (full-width CJK characters count as 2 columns)
function Get-DispWidth([string]$s) {
    $n = 0
    foreach ($c in $s.ToCharArray()) {
        $u = [int]$c
        if (($u -ge 0x1100 -and $u -le 0x115F) -or ($u -ge 0x2E80 -and $u -le 0xA4CF) -or ($u -ge 0xAC00 -and $u -le 0xD7A3) -or ($u -ge 0xF900 -and $u -le 0xFAFF) -or ($u -ge 0xFE30 -and $u -le 0xFE6F) -or ($u -ge 0xFF00 -and $u -le 0xFF60) -or ($u -ge 0xFFE0 -and $u -le 0xFFE6)) { $n += 2 } else { $n += 1 }
    }
    return $n
}

# Pad to a display width (keeps report columns aligned in every language)
function PadW([string]$s, [int]$w) {
    $n = Get-DispWidth $s
    if ($n -ge $w) { return $s }
    return $s + (' ' * ($w - $n))
}

# ============================================================
#  BRUSHES, ICON AND UI PUMP (WPF) - CardCheck colors
# ============================================================
function New-Brush([string]$hex) {
    $b = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
    try { if ($b.CanFreeze) { $b.Freeze() } } catch {}
    return $b
}
$script:CARD     = New-Brush '#232328'
$script:ACCENT   = New-Brush '#78C8DC'
$script:TEXT     = New-Brush '#E8EAF0'
$script:MUTED    = New-Brush '#8C94A8'
$script:SUCCESS  = New-Brush '#64C882'
$script:WARNING  = New-Brush '#F0B464'
$script:ERROR_C  = New-Brush '#EB6E6E'
$script:TARGETBG = New-Brush '#203036'

$script:Closing = $false

# WPF equivalent of DoEvents: lets the window repaint and react while a long operation runs
function Pump-Ui {
    try {
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        [void][System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke(
            'Background',
            [System.Windows.Threading.DispatcherOperationCallback]{ param($f) $f.Continue = $false; return $null },
            $frame)
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    } catch {}
}

function Get-AppIcon {
    foreach ($n in @('cardcheckmsc.ico', 'cardcheck.ico')) {
        $p = Join-Path $script:RootDir ("data\icon\" + $n)
        if (-not (Test-Path -LiteralPath $p)) { continue }
        try {
            $stream = [System.IO.File]::OpenRead($p)
            try {
                $decoder = New-Object System.Windows.Media.Imaging.IconBitmapDecoder (
                    $stream,
                    [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
                    [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
                )
                $frames = @($decoder.Frames)
                if ($frames.Count -eq 0) { continue }
                $best = $frames | Sort-Object { [math]::Abs($_.PixelWidth - 32) } | Select-Object -First 1
                if ($best.CanFreeze) { $best.Freeze() }
                return $best
            } finally { $stream.Dispose() }
        } catch {}
    }
    return $null
}

# ============================================================
#  PROCESS RUNNER
# ============================================================
function Invoke-Capture([string]$exe, [string]$arguments, [int]$timeoutSec) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = $arguments
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    try { $psi.StandardOutputEncoding = $script:Utf8NoBom; $psi.StandardErrorEncoding = $script:Utf8NoBom } catch {}

    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    $text = ""
    try {
        [void]$p.Start()
        $tOut = $p.StandardOutput.ReadToEndAsync()
        $tErr = $p.StandardError.ReadToEndAsync()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not ($p.HasExited -and $tOut.IsCompleted -and $tErr.IsCompleted)) {
            if ($sw.Elapsed.TotalSeconds -ge $timeoutSec) {
                try { $p.Kill() } catch {}
                break
            }
            Pump-Ui
            if ($script:Closing) { break }
            Start-Sleep -Milliseconds 25
        }
        try { [void]$p.WaitForExit(2000) } catch {}
        try { $text = $tOut.Result + "`r`n" + $tErr.Result } catch {}
    } finally {
        try { if (-not $p.HasExited) { $p.Kill() } } catch {}
        try { $p.Dispose() } catch {}
    }
    return [pscustomobject]@{ Output = $text }
}

# ============================================================
#  PARSERS
# ============================================================
$script:Inv = [System.Globalization.CultureInfo]::InvariantCulture
function ToD([string]$s) { return [double]::Parse($s, $script:Inv) }

function Format-Fps([double]$f) {
    $r = [math]::Round($f)
    if ([math]::Abs($r - $f) -lt 0.05) { return [string][int]$r }
    return $f.ToString('0.##', $script:Inv)
}

function Parse-Devices([string]$content) {
    $video = @(); $audio = @(); $alt = @{}
    $mode = ''; $last = $null
    foreach ($line in ($content -split "`r?`n")) {
        if ($line -match 'DirectShow video devices') { $mode = 'v'; continue }
        if ($line -match 'DirectShow audio devices') { $mode = 'a'; continue }
        if ($line -match 'Alternative name\s+"([^"]+)"') {
            if ($last) { $alt[$last] = $Matches[1] }
            continue
        }
        $m = [regex]::Match($line, '"([^"]+)"')
        if (-not $m.Success) { continue }
        $name = $m.Groups[1].Value.Trim()
        $tag = [regex]::Match($line, '"[^"]*"\s*\(([^)]*)\)\s*$')
        $kind = $mode
        if ($tag.Success) {
            $t = $tag.Groups[1].Value.ToLower()
            if ($t -match 'none') { continue }
            $isV = $t -match 'video'
            $isA = $t -match 'audio'
            if ($isV -and -not $isA) { $kind = 'v' } elseif ($isA -and -not $isV) { $kind = 'a' } elseif ($isV -and $isA) { $kind = 'va' }
        }
        $last = $name
        if (($kind -eq 'v' -or $kind -eq 'va') -and ($video -notcontains $name)) { $video += $name }
        if (($kind -eq 'a' -or $kind -eq 'va') -and ($audio -notcontains $name)) { $audio += $name }
    }
    return [pscustomobject]@{ Video = $video; Audio = $audio; Alt = $alt }
}

function Parse-VideoOptions([string]$content) {
    $res = New-Object System.Collections.ArrayList
    $pin = '?'
    $rx = '(pixel_format|vcodec)=(\S+)\s+min s=(\d+)x(\d+)\s+fps=([\d\.]+)\s+max s=(\d+)x(\d+)\s+fps=([\d\.]+)(?:\s*\(([^)]*)\))?'
    foreach ($line in ($content -split "`r?`n")) {
        $pm = [regex]::Match($line, 'Pin\s+"([^"]*)"')
        if ($pm.Success) { $pin = $pm.Groups[1].Value; continue }
        $mm = [regex]::Match($line, $rx)
        if (-not $mm.Success) { continue }
        $g = $mm.Groups
        [void]$res.Add([pscustomobject]@{
            Pin    = $pin
            Kind   = $(if ($g[1].Value -eq 'vcodec') { 'compressed' } else { 'raw' })
            Format = $g[2].Value
            MinW = [int]$g[3].Value; MinH = [int]$g[4].Value; MinFps = (ToD $g[5].Value)
            MaxW = [int]$g[6].Value; MaxH = [int]$g[7].Value; MaxFps = (ToD $g[8].Value)
            Color  = $g[9].Value.Trim()
        })
    }
    return $res.ToArray()
}

# ============================================================
#  EXTRA FORMATS DETECTED VIA "unknown compression type"
#  (ffmpeg can't open these, but their existence tells us about 10-bit/HDR)
# ============================================================
function Get-ExtraFormatsFromRaw([string]$content) {
    $extra = @{}
    foreach ($line in ($content -split "`r?`n")) {
        $m = [regex]::Match($line, 'unknown compression type 0x([0-9A-Fa-f]{8})')
        if (-not $m.Success) { continue }
        $hex = $m.Groups[1].Value.ToUpper()
        $fmt = switch ($hex) {
            '30313050' { 'p010' }     # P010  10-bit 4:2:0
            '36313050' { 'p016' }     # P016  16-bit 4:2:0
            '30313250' { 'p210' }     # P210  10-bit 4:2:2
            '30313259' { 'y210' }     # Y210  10-bit 4:2:2 packed
            '36313259' { 'y216' }     # Y216  16-bit 4:2:2 packed
            '30313276' { 'v210' }     # v210  10-bit 4:2:2 packed (lowercase FourCC)
            '30313256' { 'v210' }     # V210  10-bit 4:2:2 packed (uppercase FourCC)
            '3231564E' { 'nv12' }     # NV12  8-bit 4:2:0
            '32595559' { 'yuyv422' }  # YUY2  8-bit 4:2:2
            '59565955' { 'uyvy422' }  # UYVY  8-bit 4:2:2
            '47504A4D' { 'mjpeg' }    # MJPG
            '67706A6D' { 'mjpeg' }    # mjpg
            default    { $null }
        }
        if ($fmt -and -not $extra.ContainsKey($fmt)) {
            $cm = [regex]::Match($line, '\(([^)]*)\)\s*$')
            $extra[$fmt] = if ($cm.Success) { $cm.Groups[1].Value.Trim() } else { '' }
        }
    }
    return $extra
}

function Parse-AudioOptions([string]$content) {
    $res = New-Object System.Collections.ArrayList
    $rx1 = 'ch=\s*(\d+),?\s+bits=\s*(\d+),?\s+rate=\s*(\d+)'
    $rx2 = 'min ch=\s*(\d+)\s+bits=\s*(\d+)\s+rate=\s*(\d+)\s+max ch=\s*(\d+)\s+bits=\s*(\d+)\s+rate=\s*(\d+)'
    foreach ($line in ($content -split "`r?`n")) {
        $m1 = [regex]::Match($line, $rx2)
        if ($m1.Success) {
            $g = $m1.Groups
            [void]$res.Add([pscustomobject]@{
                MinCh = [int]$g[1].Value; MinBits = [int]$g[2].Value; MinRate = [int]$g[3].Value
                MaxCh = [int]$g[4].Value; MaxBits = [int]$g[5].Value; MaxRate = [int]$g[6].Value
            })
            continue
        }
        $m2 = [regex]::Match($line, $rx1)
        if ($m2.Success) {
            $g = $m2.Groups
            $c = [int]$g[1].Value; $b = [int]$g[2].Value; $r = [int]$g[3].Value
            [void]$res.Add([pscustomobject]@{
                MinCh = $c; MinBits = $b; MinRate = $r
                MaxCh = $c; MaxBits = $b; MaxRate = $r
            })
        }
    }
    return $res.ToArray()
}

$script:StdRes = @(
    @(3840,2160), @(2560,1440), @(1920,1080), @(1600,900), @(1280,720),
    @(1024,768), @(854,480), @(720,480), @(640,480)
)

# Bytes-per-pixel estimate for a given pixel format
function Get-Bpp([string]$fmt) {
    switch -Regex ($fmt) {
        '^(yuyv422|uyvy422|yvyu422|yuv422p)$'                    { return 2.0 }
        '^(nv12|nv21|yuv420p|yuvj420p|yv12)$'                    { return 1.5 }
        '^(bgr24|rgb24|yuv444p|gbrp)$'                           { return 3.0 }
        '^(bgr0|0bgr|rgb0|0rgb|bgra|rgba|argb|abgr)$'            { return 4.0 }
        '^(p010le|p010|p016le|p016|yuv420p10le)$'                { return 3.0 }
        '^(yuv422p10le|y210le|y210|p210|yuv422p10)$'             { return 4.0 }
        '^v210$'                                                 { return 2.6667 }
        '^(gray|gray8)$'                                         { return 1.0 }
        default                                                  { return 2.0 }
    }
}
# Preference order for raw formats (lower = better)
function Get-FormatRank([string]$fmt) {
    switch ($fmt) { 'yuyv422' { return 0 } 'uyvy422' { return 1 } 'nv12' { return 2 } 'yuv420p' { return 3 } default { return 9 } }
}

# Expand raw mode ranges into concrete resolutions (standard sizes + max)
function Get-EffectiveModes($raw) {
    $dict = @{}
    foreach ($m in $raw) {
        $sizes = @()
        if ($m.MinW -eq $m.MaxW -and $m.MinH -eq $m.MaxH) {
            $sizes += , @($m.MaxW, $m.MaxH)
        } else {
            foreach ($s in $script:StdRes) {
                if ($s[0] -ge $m.MinW -and $s[0] -le $m.MaxW -and $s[1] -ge $m.MinH -and $s[1] -le $m.MaxH) { $sizes += , @($s[0], $s[1]) }
            }
            $sizes += , @($m.MaxW, $m.MaxH)
        }
        foreach ($s in $sizes) {
            $key = "$($m.Format)|$($s[0])x$($s[1])"
            if ($dict.ContainsKey($key)) {
                $e = $dict[$key]
                if ($m.MaxFps -gt $e.MaxFps) { $e.MaxFps = $m.MaxFps }
                if ($m.MinFps -lt $e.MinFps) { $e.MinFps = $m.MinFps }
                if (-not $e.Color -and $m.Color) { $e.Color = $m.Color }
            } else {
                $dict[$key] = [pscustomobject]@{
                    Pin = $m.Pin; Format = $m.Format; Kind = $m.Kind; W = $s[0]; H = $s[1]
                    MinFps = $m.MinFps; MaxFps = $m.MaxFps; Color = $m.Color
                    Ranged = ($m.MinW -ne $m.MaxW -or $m.MinH -ne $m.MaxH)
                }
            }
        }
    }
    return @($dict.Values | Sort-Object @{Expression = { $_.W * $_.H }; Descending = $true }, @{Expression = { $_.MaxFps }; Descending = $true }, Format)
}

function Get-MBps($m, [double]$fps) {
    if ($m.Kind -ne 'raw') { return $null }
    return ($m.W * $m.H * (Get-Bpp $m.Format) * $fps) / 1000000.0
}
function Test-Supports($modes, [int]$w, [int]$h, [double]$fps) {
    return @($modes | Where-Object { $_.W -eq $w -and $_.H -eq $h -and ($fps -le 0 -or ($fps -ge ($_.MinFps - 0.6) -and $fps -le ($_.MaxFps + 0.6))) })
}
function Get-BestAt($modes, [int]$w, [int]$h, [string]$kind) {
    $c = @($modes | Where-Object { $_.W -eq $w -and $_.H -eq $h -and $_.Kind -eq $kind } |
        Sort-Object @{Expression = { $_.MaxFps }; Descending = $true }, @{Expression = { Get-FormatRank $_.Format } })
    if ($c.Count -gt 0) { return $c[0] }
    return $null
}
# ============================================================
#  TOP RECOMMENDED RESOLUTIONS
# ============================================================
$script:FpsPref = 'AUTO'     # AUTO | 60 | 120 | 30 (persisted in CardCheck_Results.json)

# Well-known aspect ratios (name, decimal value)
$script:KnownRatios = @(
    @('16:9', (16 / 9)), @('16:10', 1.6), @('4:3', (4 / 3)), @('21:9', 2.3704), @('5:4', 1.25), @('3:2', 1.5),
    @('1:1', 1.0), @('32:9', (32 / 9)), @('17:9', (17 / 9)), @('5:3', (5 / 3)), @('11:9', (11 / 9))
)

function Get-AspectRatio([int]$w, [int]$h) {
    if ($w -le 0 -or $h -le 0) { return '-' }
    $r = $w / $h
    if ($r -ge 2.30 -and $r -le 2.42) { return '21:9' }
    foreach ($k in $script:KnownRatios) { if ([math]::Abs($r - $k[1]) -lt 0.012) { return $k[0] } }
    $a = $w; $b = $h
    while ($b -ne 0) { $t = $b; $b = $a % $b; $a = $t }
    $rw = [int]($w / $a); $rh = [int]($h / $a)
    if ([math]::Max($rw, $rh) -le 100) { return "${rw}:${rh}" }
    return ('{0}:1' -f $r.ToString('0.##', $script:Inv))
}

function Test-Is169([int]$w, [int]$h) {
    return ($h -gt 0 -and [math]::Abs(($w / $h) - (16 / 9)) -lt 0.012)
}

# FPS a mode would actually run at, given the desired fps (0 = AUTO: cap by display refresh)
function Get-ModeFps($m, [double]$wanted, [int]$displayHz) {
    if ($wanted -le 0) {
        if ($displayHz -gt 0 -and $m.MaxFps -gt ($displayHz + 0.5) -and $displayHz -ge ($m.MinFps - 0.6)) { return [double]$displayHz }
        return [double]$m.MaxFps
    }
    if ($wanted -ge ($m.MinFps - 0.6) -and $wanted -le ($m.MaxFps + 0.6)) { return $wanted }
    if ($m.MaxFps -lt $wanted) { return [double]$m.MaxFps }
    return [double]$m.MinFps
}

# 0..1 weight of an fps value against the desired one (below target = proportional penalty)
function Get-FpsFactor([double]$fps, [double]$desired, [bool]$auto) {
    if ($desired -le 0 -or $fps -le 0) { return 0.0 }
    if ($fps -lt ($desired - 0.5)) { return [math]::Min(1.0, $fps / $desired) }
    if (-not $auto -and $fps -gt ($desired + 0.5)) { return [math]::Min(1.0, $desired / $fps) }
    return 1.0
}

function Get-TopResolutions($modes, $target, [int]$displayHz, [string]$pref) {
    $modes = @($modes)
    if ($modes.Count -eq 0) { return @() }
    $prefFps = 0
    if ($pref -match '^\d+$') { $prefFps = [int]$pref }
    $auto = ($prefFps -eq 0)

    # Desired fps: the user's preference, or (AUTO) the best fps the card can give within the display limit
    $desired = [double]$prefFps
    if ($auto) { foreach ($m in $modes) { $f = Get-ModeFps $m 0 $displayHz; if ($f -gt $desired) { $desired = $f } } }

    $bestSize = if ($target) { [string]$target.Size } else { '' }
    $groups = $modes | Group-Object { "$($_.W)x$($_.H)" }
    $tops = foreach ($g in $groups) {
        # Explicit FPS preference: only modes that really offer that fps count (no 60 fps shown under 120)
        $groupModes = @($g.Group)
        if (-not $auto) {
            $groupModes = @($groupModes | Where-Object { $prefFps -ge ($_.MinFps - 0.6) -and $prefFps -le ($_.MaxFps + 0.6) })
            if ($groupModes.Count -eq 0) { continue }
        }
        $cands = foreach ($m in $groupModes) {
            $f = Get-ModeFps $m $(if ($auto) { 0 } else { $prefFps }) $displayHz
            [pscustomobject]@{ Mode = $m; Fps = $f; Factor = (Get-FpsFactor $f $desired $auto) }
        }
        $pick = @($cands | Sort-Object @{E = { $_.Factor }; D = $true }, @{E = { Get-FormatRank $_.Mode.Format } }, @{E = { $_.Fps }; D = $true })[0]
        $m = $pick.Mode; $fps = $pick.Fps; $factor = $pick.Factor

        # The program's own "Best" pick keeps its exact recommended mode in AUTO
        $isBest = ($g.Name -eq $bestSize)
        if ($isBest -and $target -and $target.Mode -and ($auto -or ($prefFps -ge ($target.Mode.MinFps - 0.6) -and $prefFps -le ($target.Mode.MaxFps + 0.6)))) {
            $m = $target.Mode; $fps = [double]$target.Fps
            $factor = Get-FpsFactor $fps $desired $auto
        }
        $is169 = Test-Is169 $m.W $m.H
        [pscustomobject]@{
            Resolution = $g.Name; W = $m.W; H = $m.H
            Fps = $fps; MaxFps = $m.MaxFps; Format = $m.Format; Kind = $m.Kind
            Ratio = (Get-AspectRatio $m.W $m.H); Is169 = $is169
            IsBest = ($isBest -and ($auto -or $factor -ge 0.99))
            Factor = $factor
            Score = [math]::Round($factor * $(if ($is169) { 1.0 } else { 0.5 }), 4)
        }
    }
    # Order: program's Best (if it satisfies the fps goal) > fps*aspect score > 16:9 > resolution
    $sorted = @($tops | Sort-Object `
        @{E = { if ($_.IsBest -and ($auto -or $_.Factor -ge 0.99)) { 0 } else { 1 } } }, `
        @{E = { $_.Score }; D = $true }, `
        @{E = { if ($_.Is169) { 0 } else { 1 } } }, `
        @{E = { $_.W * $_.H }; D = $true })
    return @($sorted | Select-Object -First 5)
}

# MB/s a mode needs at a given fps (raw = exact; compressed = ~1/10 of raw, same estimate as SUPPORTED MODES)
function Get-NeededMBps([string]$kind, [string]$fmt, [int]$w, [int]$h, [double]$fps) {
    if ($kind -eq 'raw') { return ($w * $h * (Get-Bpp $fmt) * $fps) / 1000000.0 }
    return ($w * $h * 2.0 * $fps) / 10000000.0
}

# Result-based comment: [Best], bandwidth, delta vs Best, and a verdict (live test first, bandwidth budget otherwise)
function Get-TopComment($t, [bool]$auto, $ctx) {
    $c = New-Object System.Collections.ArrayList
    if ($t.IsBest -and ($auto -or $t.Factor -ge 0.99)) { [void]$c.Add((T 'Best')) }

    $mbps = Get-NeededMBps $t.Kind $t.Format $t.W $t.H $t.Fps
    $prefix = if ($t.Kind -eq 'raw') { '' } else { '~' }
    [void]$c.Add(("{0}{1} MB/s" -f $prefix, [int][math]::Round($mbps)))

    # Load relative to the program's Best pick (only comparable within the same kind)
    $tg = $ctx.Target
    if (-not $t.IsBest -and $tg -and $tg.Mode -and $tg.Mode.Kind -eq $t.Kind) {
        $bm = Get-NeededMBps $tg.Mode.Kind $tg.Mode.Format $tg.Mode.W $tg.Mode.H ([double]$tg.Fps)
        if ($bm -gt 0) {
            $pct = [int][math]::Round((($mbps - $bm) / $bm) * 100)
            if ($pct -ne 0) {
                $sign = if ($pct -gt 0) { '+' } else { '' }
                [void]$c.Add(("{0}{1}% {2}" -f $sign, $pct, (T 'VsBest')))
            }
        }
    }

    # Verdict: a matching live test is real evidence; otherwise judge by the USB budget
    $test = $null
    foreach ($x in @($ctx.Tests)) {
        if ($x -and $x.Mode.Format -eq $t.Format -and $x.Mode.W -eq $t.W -and $x.Mode.H -eq $t.H -and ([double]$x.ReqFps) -ge ($t.Fps - 0.6)) {
            if (-not $test -or $x.Status -eq 'ok') { $test = $x }
        }
    }
    if ($test -and $test.Status -eq 'ok')       { [void]$c.Add((T 'TestedOk')) }
    elseif ($test -and $test.Status -eq 'warn') { [void]$c.Add((T 'DropsInTest')) }
    elseif ($test)                              { [void]$c.Add((T 'FailedInTest')) }
    else {
        $isUsb2 = ($ctx.Usb -match 'USB 2')
        $isGen2 = ("" + $ctx.UsbLink) -match 'SuperSpeed\+'
        $budget = if ($isUsb2) { 35.0 } elseif ($isGen2) { 800.0 } else { 380.0 }
        $usbName = if ($isUsb2) { 'USB 2' } elseif ($isGen2) { 'USB 3.1 Gen2' } else { 'USB 3' }
        $use = $mbps / $budget
        if     ($use -le 0.85) { [void]$c.Add((TF 'FitsFmt' $usbName)) }
        elseif ($use -le 1.0)  { [void]$c.Add((T 'NearLimit')) }
        else                   { [void]$c.Add((T 'OverLimit')) }
    }
    return ($c -join ", ")
}

# Persist the FPS preference inside the existing JSON (text edit keeps the rest of the file untouched)
function Save-FpsPref {
    try {
        if (-not (Test-Path $script:JsonPath)) { return }
        $txt = [System.IO.File]::ReadAllText($script:JsonPath, [System.Text.Encoding]::UTF8)
        $val = '"FpsPref":"' + $script:FpsPref + '"'
        if ($txt -match '"FpsPref"\s*:\s*"[^"]*"') { $txt = [regex]::Replace($txt, '"FpsPref"\s*:\s*"[^"]*"', $val) }
        else { $txt = [regex]::Replace($txt, '\}\s*$', ',' + $val + '}') }
        [System.IO.File]::WriteAllText($script:JsonPath, $txt, $script:Utf8NoBom)
    } catch {}   # best effort: the preference stays active in memory for this session
}
function Get-SavedFpsPref($st) {
    if ($st -and $st.FpsPref -and (@('AUTO', '60', '120', '30') -contains [string]$st.FpsPref)) { return [string]$st.FpsPref }
    return 'AUTO'
}

function Get-VendorName([string]$vid) {
    switch ($vid.ToUpper()) {
        '534D' { return 'MacroSilicon' }
        '0FD9' { return 'Elgato' }
        '07CA' { return 'AVerMedia' }
        '2935' { return 'Magewell' }
        '1164' { return 'YUAN High-Tech' }
        default { return $null }
    }
}

# ============================================================
#  USB LINK SPEED (real speed negotiated by the port the card is plugged into)
# ============================================================
function Get-UsbDeviceId([string]$name) {
    if (-not $name) { return $null }
    try {
        $clean = $name -replace '\s*\(.*\)\s*$', ''
        $dev = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
            Where-Object { $_.FriendlyName -like "*$clean*" -and $_.InstanceId -match 'VID_[0-9A-Fa-f]{4}&PID_[0-9A-Fa-f]{4}' } |
            Select-Object -First 1
        if ($dev -and $dev.InstanceId -match 'VID_([0-9A-Fa-f]{4})&PID_([0-9A-Fa-f]{4})') {
            return [pscustomobject]@{ Vid = $Matches[1].ToUpper(); ProdId = $Matches[2].ToUpper() }
        }
    } catch {}
    return $null
}

# Asks the parent USB hub (IOCTL_USB_GET_NODE_CONNECTION_INFORMATION_EX and its _V2 variant)
# which speed the device actually negotiated. Unlike walking the controller tree, this tells a
# USB 3 device running at USB 2 speed apart from one running at SuperSpeed, even on xHCI ports.
function Get-UsbLinkInfo([string]$vidHex, [string]$prodHex) {
    if (-not $vidHex -or -not $prodHex) { return $null }
    try {
        if (-not ('CardCheckUsb' -as [type])) {
            Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class CardCheckUsb {
    [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
    static extern IntPtr CreateFile(string fileName, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError=true)]
    static extern bool DeviceIoControl(IntPtr h, uint code, byte[] inBuf, int inSize, byte[] outBuf, int outSize, out int returned, IntPtr overlapped);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);

    // Returns { speed (0 low,1 full,2 high,3 super), v2 flags, bcdUSB }; -1 when a query is unsupported
    public static int[] Query(string hubPath, int port) {
        int[] res = new int[] { -1, -1, 0, 0 };
        IntPtr h = CreateFile(hubPath, 0x40000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h == (IntPtr)(-1)) return res;
        try {
            int ret;
            byte[] b1 = new byte[1024];
            BitConverter.GetBytes(port).CopyTo(b1, 0);
            if (DeviceIoControl(h, 0x220448, b1, b1.Length, b1, b1.Length, out ret, IntPtr.Zero)) {
                res[0] = b1[23];
                res[2] = b1[6] | (b1[7] << 8);
            }
            byte[] b2 = new byte[16];
            BitConverter.GetBytes(port).CopyTo(b2, 0);
            BitConverter.GetBytes(16).CopyTo(b2, 4);
            BitConverter.GetBytes(4).CopyTo(b2, 8);   // SupportedUsbProtocols: Usb300
            if (DeviceIoControl(h, 0x22045C, b2, b2.Length, b2, b2.Length, out ret, IntPtr.Zero)) {
                res[1] = BitConverter.ToInt32(b2, 12);
            } else {
                res[3] = Marshal.GetLastWin32Error();
            }
        } finally { CloseHandle(h); }
        return res;
    }
}
"@ -ErrorAction SilentlyContinue
        }
        $pattern = 'USB\VID_' + $vidHex.ToUpper() + '&PID_' + $prodHex.ToUpper() + '\*'
        $devs = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like $pattern })
        foreach ($d in $devs) {
            $addr = $null; $parent = $null
            try {
                $addr   = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_Address' -ErrorAction Stop).Data
                $parent = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_Parent' -ErrorAction Stop).Data
            } catch { continue }
            if ($null -eq $addr -or -not $parent) { continue }
            $hubPath = '\\.\' + ([string]$parent -replace '\\', '#') + '#{f18a0e88-c30c-11d0-8815-00a0c906bed8}'
            $q = [CardCheckUsb]::Query($hubPath, [int]$addr)
            $code = [int]$q[0]; $flags = [int]$q[1]
            $script:LastUsbProbe = 'v1speed=' + $code + ' v2flags=' + $flags + ' bcdUSB=0x' + ([int]$q[2]).ToString('X4') + ' v2err=' + [int]$q[3]
            # The V1 query reports SuperSpeed devices as High-Speed on xHCI hosts, so the V2 flags decide:
            # bit 0 = operating at SuperSpeed or higher, bit 2 = operating at SuperSpeed+ or higher.
            $bcd = [int]$q[2]
            if ($flags -ge 0) {
                if (($flags -band 5) -ne 0) { $code = 3 } elseif ($code -lt 0) { $code = 2 }
            } elseif ($bcd -ge 768) {
                # V2 unavailable: a device descriptor with bcdUSB 3.x is only presented on a SuperSpeed link
                # (a USB 3 device plugged into a USB 2 port enumerates as bcdUSB 2.x)
                $code = 3
            } elseif ($code -eq 2 -and $bcd -ge 512) {
                $code = 2
            } elseif ($code -ne 0 -and $code -ne 1) {
                continue   # nothing reliable: stay "unknown" instead of guessing
            }
            if ($code -lt 0) { continue }
            $plus = ($code -eq 3 -and $flags -ge 0 -and (($flags -band 4) -ne 0))
            $name = switch ($code) {
                0 { 'Low-Speed (USB 1.0)' }
                1 { 'Full-Speed (USB 1.1)' }
                2 { 'High-Speed (USB 2.0)' }
                default { if ($plus) { 'SuperSpeed+ (USB 3.1 Gen2)' } else { 'SuperSpeed (USB 3.x)' } }
            }
            $cap3 = (($flags -ge 0 -and (($flags -band 10) -ne 0)) -or ([int]$q[2] -ge 768))
            return [pscustomobject]@{ Name = $name; Code = $code; Capable3 = [bool]$cap3 }
        }
    } catch {}
    return $null
}

# ============================================================
#  DISPLAY REFRESH RATE (primary display current mode)
# ============================================================
function Get-DisplayRefreshRate {
    try {
        if (-not ('CardCheckDisplayInfo' -as [type])) {
            Add-Type @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class CardCheckDisplayInfo {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Ansi)]
    public struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmDeviceName;
        public short dmSpecVersion; public short dmDriverVersion;
        public short dmSize; public short dmDriverExtra;
        public int dmFields; public int dmPositionX; public int dmPositionY;
        public int dmDisplayOrientation; public int dmDisplayFixedOutput;
        public short dmColor; public short dmDuplex; public short dmYResolution;
        public short dmTTOption; public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string dmFormName;
        public short dmLogPixels; public int dmBitsPerPel;
        public int dmPelsWidth; public int dmPelsHeight;
        public int dmDisplayFlags; public int dmDisplayFrequency;
        public int dmICMMethod; public int dmICMIntent; public int dmMediaType;
        public int dmDitherType; public int dmReserved1; public int dmReserved2;
        public int dmPanningWidth; public int dmPanningHeight;
    }
    [DllImport("user32.dll")]
    public static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);
    public const int ENUM_CURRENT_SETTINGS = -1;

    public static int Current() {
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (EnumDisplaySettings(null, ENUM_CURRENT_SETTINGS, ref dm)) return dm.dmDisplayFrequency;
        return 0;
    }
    public static int[] AllRates() {
        HashSet<int> s = new HashSet<int>();
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        int i = 0;
        while (EnumDisplaySettings(null, i, ref dm)) {
            if (dm.dmDisplayFrequency > 0) s.Add(dm.dmDisplayFrequency);
            i++;
        }
        int[] a = new int[s.Count]; s.CopyTo(a); Array.Sort(a); return a;
    }
}
"@ -ErrorAction SilentlyContinue
        }
        $cur = [int][CardCheckDisplayInfo]::Current()
        $all = @([CardCheckDisplayInfo]::AllRates() | ForEach-Object { [int]$_ })
        return [pscustomobject]@{ Current = $cur; All = $all }
    } catch {
        return [pscustomobject]@{ Current = 0; All = @() }
    }
}

# ============================================================
#  SCALING MODE (CPU / GPU): hardware check, advice and saved choice
# ============================================================
# resolution_switcher.lua enlarges the input resolution either with a GPU shader or with
# libavfilter's "scale" on the CPU. Its choice is stored in data\menu\msc_scale_mode.txt
# ("yes" = GPU, anything else = CPU). The Lua script reads it when MPV starts.
$script:GpuInfoCache = $null

# Dedicated video memory in bytes. Win32_VideoController.AdapterRAM is capped at 4 GB, so the
# 64-bit value that the display driver writes to the registry is preferred.
function Get-AdapterVramBytes([string]$name, $cim) {
    try {
        $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
        foreach ($k in @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
            if ($k.PSChildName -notmatch '^\d{4}$') { continue }
            $rp = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            if (-not $rp -or $rp.DriverDesc -ne $name) { continue }
            $v = $rp.'HardwareInformation.qwMemorySize'
            if ($v -is [byte[]] -and $v.Length -ge 8) { return [double][BitConverter]::ToUInt64($v, 0) }
            if ($null -ne $v) { return [double]$v }
        }
    } catch {}
    try { if ($cim -and $cim.AdapterRAM) { return [double]$cim.AdapterRAM } } catch {}
    return 0.0
}

# CPU generation hint from the processor name (its integrated GPU is from the same era):
# +1 = recent, -1 = old, 0 = cannot tell.
function Get-CpuGenVote([string]$cpuName) {
    if (-not $cpuName) { return 0 }
    if ($cpuName -match 'Core(\(TM\))?\s+Ultra') { return 1 }
    if ($cpuName -match 'Ryzen\s+AI') { return 1 }
    if ($cpuName -match 'Ryzen\s+\d\s+(PRO\s+)?(\d)\d{3}') { if ([int]$Matches[2] -ge 2) { return 1 } else { return -1 } }
    if ($cpuName -match 'AMD\s+(A\d+|FX|Athlon|E\d)') { return -1 }
    $gen = 0
    if ($cpuName -match '(\d{1,2})(st|nd|rd|th)\s+Gen') {
        $gen = [int]$Matches[1]
    } elseif ($cpuName -match 'i[3579]-(\d{4,5})') {
        $d = $Matches[1]
        if ($d.Length -eq 5) { $gen = [int]$d.Substring(0, 2) }
        elseif ($d.StartsWith('1')) { $gen = 11 }   # 11th gen and newer mobile parts: i7-1165G7, i5-1235U, i7-1355U
        else { $gen = [int]$d.Substring(0, 1) }
    }
    if ($gen -gt 0) { if ($gen -ge 6) { return 1 } else { return -1 } }
    return 0
}

# Video adapters + CPU info. Hardware does not change while the app is open, so it is cached.
# Tier  : 'discrete' (own VRAM), 'integrated' (shares system RAM), 'none' (basic/virtual/disabled/errored).
# Class : only for integrated adapters: 'modern' / 'legacy'.
#   1) by name: known modern families -> modern, known old families -> legacy
#   2) generic or unrecognised name (e.g. "Intel(R) Graphics") -> two votes decide:
#        driver date    : <= 4 years old = +1, older = -1, unknown = 0
#        CPU generation : recent = +1, old = -1, unknown = 0
#      modern only when the sum is above 0; a tie or no data -> legacy (safe side: CPU scaling).
function Get-GpuInfo {
    if ($script:GpuInfoCache) { return $script:GpuInfoCache }
    $virtualRx  = 'Basic (Render|Display)|Remote Display|Hyper-V|VMware|VirtualBox|Parsec|Citrix|QXL|Indirect Display|Virtual'
    $integRx    = 'Intel\(R\)\s+(UHD|HD|Iris|Graphics)|Intel\s+(UHD|HD|Iris)|Radeon(\(TM\))?\s+Graphics|Radeon(\(TM\))?\s+(RX\s+)?Vega\s+\d+\s+Graphics|Radeon(\(TM\))?\s+\d{3}M\b'
    $discreteRx = 'NVIDIA|GeForce|GTX|RTX|Quadro|Radeon(\(TM\))?\s+RX|Radeon(\(TM\))?\s+Pro|Arc(\(TM\))?\s+[AB]\d{3}'
    # Old integrated families: Intel HD Graphics without number or with 4 digits (2000-6000), Iris 5xxx/6xxx, ATI / Radeon HD, Radeon R2-R9
    $legacyRx   = 'Intel(\(R\))?\s+HD\s+Graphics\s*$|Intel(\(R\))?\s+HD\s+Graphics\s+[2-6]\d{3}\b|Iris(\(R\))?\s+(Pro\s+)?Graphics\s+[56]\d{3}\b|\bATI\b|Radeon(\(TM\))?\s+HD|Radeon(\(TM\))?\s+R[2-9]\b|Mobility'
    # Modern integrated families: Intel UHD / Iris / Arc / HD Graphics 5xx-6xx, AMD Vega, RDNA "Radeon Graphics", xxxM
    $modernRx   = 'Intel(\(R\))?\s+(UHD|Iris|Arc)|Intel(\(R\))?\s+HD\s+Graphics\s+\d{3}\b|Radeon(\(TM\))?\s+Graphics|Radeon(\(TM\))?\s+(RX\s+)?Vega\s+\d+\s+Graphics|Radeon(\(TM\))?\s+\d{3}M\b'

    $cpuName = ''
    try { $cpuName = ([string](@(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)[0].Name)).Trim() } catch {}
    $cpuVote = Get-CpuGenVote $cpuName

    $list = @()
    try {
        foreach ($v in @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)) {
            $name = ([string]$v.Name).Trim()
            if (-not $name) { continue }
            $bad = ($null -ne $v.ConfigManagerErrorCode -and [int]$v.ConfigManagerErrorCode -ne 0)
            $tier = $null
            if ($bad -or $name -match $virtualRx) { $tier = 'none' }
            elseif ($name -match $integRx)         { $tier = 'integrated' }
            elseif ($name -match $discreteRx)      { $tier = 'discrete' }
            $vram = Get-AdapterVramBytes $name $v
            if (-not $tier) { $tier = if ($vram -ge 1GB) { 'discrete' } else { 'integrated' } }

            $class = '-'; $basis = ''
            if ($tier -eq 'integrated') {
                if ($name -match $legacyRx)     { $class = 'legacy'; $basis = 'name' }
                elseif ($name -match $modernRx) { $class = 'modern'; $basis = 'name' }
                else {
                    $ageDays = $null
                    try { if ($v.DriverDate -is [datetime]) { $ageDays = [int]((Get-Date) - $v.DriverDate).TotalDays } } catch {}
                    $drvVote = 0
                    if ($null -ne $ageDays) { $drvVote = if ($ageDays -le 1461) { 1 } else { -1 } }
                    $class = if (($drvVote + $cpuVote) -gt 0) { 'modern' } else { 'legacy' }
                    $ageTxt = if ($null -ne $ageDays) { ([math]::Round($ageDays / 365.0, 1)).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture) + 'y' } else { 'n/a' }
                    $cpuTxt = if ($cpuVote -gt 0) { 'recent' } elseif ($cpuVote -lt 0) { 'old' } else { 'n/a' }
                    $basis = 'driver ' + $ageTxt + ', cpu ' + $cpuTxt
                }
            }
            $list += [pscustomobject]@{
                Name = $name; Tier = $tier; VramGB = [math]::Round($vram / 1GB, 1)
                Class = $class; Basis = $basis; Modern = ($class -eq 'modern')
            }
        }
    } catch {}
    $script:GpuInfoCache = [pscustomobject]@{
        Adapters = $list
        Cores    = [int][Environment]::ProcessorCount
        CpuName  = $cpuName
        Ok       = ($list.Count -gt 0)
    }
    return $script:GpuInfoCache
}

# Returns the advised mode ('gpu' / 'cpu') with the reason, or $null when the hardware cannot be read.
#   Forced = $true  -> the GPU mode would not work at all (renderer without shaders / no usable GPU)
# Rules, in order:
#   1. --vo is not gpu / gpu-next                -> CPU (shaders need the GPU renderer)
#   2. no usable adapter (basic, virtual, error) -> CPU
#   3. dedicated graphics card                   -> GPU
#   4. modern integrated graphics (by name, or by driver date + CPU generation when the name is generic) -> GPU
#   5. older integrated graphics, or not enough evidence                                                  -> CPU (safer)
function Get-ScaleAdvice($bat) {
    $info = Get-GpuInfo
    if (-not $info -or -not $info.Ok) { return $null }
    $best = $null
    foreach ($tier in 'discrete', 'integrated', 'none') {
        $cands = @($info.Adapters | Where-Object { $_.Tier -eq $tier })
        if ($tier -eq 'integrated') {
            # prefer a modern integrated adapter over a legacy one
            $best = @($cands | Sort-Object @{ Expression = { [int][bool]$_.Modern }; Descending = $true }, @{ Expression = { $_.VramGB }; Descending = $true } | Select-Object -First 1)[0]
        } else {
            $best = @($cands | Sort-Object @{ Expression = { $_.VramGB }; Descending = $true } | Select-Object -First 1)[0]
        }
        if ($best) { break }
    }
    if (-not $best) { return $null }
    $gname = $best.Name
    if ($best.Tier -eq 'discrete' -and $best.VramGB -gt 0) { $gname = $gname + ' (' + $best.VramGB + ' GB)' }

    $vo = ''
    if ($bat -and $bat.Vo) { $vo = [string]$bat.Vo }
    if ($vo -and $vo -ne 'gpu' -and $vo -ne 'gpu-next') {
        return [pscustomobject]@{ Mode = 'cpu'; Reason = 'Vo'; Params = @($vo); GpuName = $gname; Forced = $true }
    }
    if ($best.Tier -eq 'none') {
        return [pscustomobject]@{ Mode = 'cpu'; Reason = 'NoGpu'; Params = @($best.Name); GpuName = $best.Name; Forced = $true }
    }
    if ($best.Tier -eq 'discrete') {
        return [pscustomobject]@{ Mode = 'gpu'; Reason = 'Discrete'; Params = @($gname); GpuName = $gname; Forced = $false }
    }
    if ($best.Modern) {
        return [pscustomobject]@{ Mode = 'gpu'; Reason = 'IntegModern'; Params = @($gname); GpuName = $gname; Forced = $false }
    }
    return [pscustomobject]@{ Mode = 'cpu'; Reason = 'Integ'; Params = @($gname); GpuName = $gname; Forced = $false }
}

# Saved choice: 'yes' / 'no', or $null when nothing is saved yet. Same priority as resolution_switcher.lua:
# data\menu\msc_scale_mode.txt.
function Read-ScaleMode {
    foreach ($sp in @($script:ScaleModeTxt)) {
        try {
            if (Test-Path -LiteralPath $sp) {
                $sv = ([System.IO.File]::ReadAllText($sp, [System.Text.Encoding]::UTF8)).Trim().TrimStart([char]0xFEFF).ToLower()
                if ($sv -ne '') { if ($sv -eq 'yes') { return 'yes' } else { return 'no' } }
            }
        } catch {}
    }
    return $null
}

# Writes data\menu\msc_scale_mode.txt.
function Write-ScaleMode([string]$value) {
    New-Item -ItemType Directory -Path (Split-Path -Parent $script:ScaleModeTxt) -Force | Out-Null
    [System.IO.File]::WriteAllText($script:ScaleModeTxt, $value, $script:Utf8NoBom)
}

# ============================================================
#  CONFIG READER / WRITER
# ============================================================
function Read-BatSettings {
    $r = @{ Exists = $false; Video = $null; Audio = $null; Fps = $null; Size = $null; Rtbuf = $null
            PixFmt = $null; VCodec = $null; Threads = $null; Period = $null; BufMs = $null; ZeroFill = $null; AudioMode = 'plugin'
            Vo = $null; GpuApi = $null; Hwdec = $null; Demuxer = $null; Swapchain = $null }
    if (-not (Test-Path $script:BatPath)) { return $r }
    $c = [System.IO.File]::ReadAllText($script:BatPath, [System.Text.Encoding]::UTF8)
    $r.Exists = $true
    # Tiny helper that returns regex group 1 from the config text
    function G([string]$pat) { $m = [regex]::Match($c, $pat, 'IgnoreCase,Multiline'); if ($m.Success) { return $m.Groups[1].Value } else { return $null } }
    $r.Video     = G '^\s*set\s+"video_device=([^"]*)"'
    $r.Audio     = G '^\s*set\s+"audio_device=([^"]*)"'
    $r.Fps       = G '^\s*set\s+"capture_fps=([^"]*)"'
    $r.Period    = G '^\s*set\s+"MSC_AUDIO_PERIOD=([^"]*)"'
    $r.BufMs     = G '^\s*set\s+"MSC_AUDIO_BUFFER_MS=([^"]*)"'
    $r.ZeroFill  = G '^\s*set\s+"MSC_AUDIO_ZERO_FILL=([^"]*)"'
    $r.Size      = G 'video_size=(\d+x\d+)'
    $r.Rtbuf     = G 'rtbufsize=(\d+)M'
    $r.PixFmt    = G 'pixel_format=([A-Za-z0-9_]+)'
    $r.VCodec    = G '[,"]vcodec=([A-Za-z0-9_]+)'
    $r.Threads   = G '--vd-lavc-threads=(\d+)'
    $r.Vo        = G '--vo=([\w\-]+)'
    $r.GpuApi    = G '--gpu-api=([\w\-]+)'
    $r.Hwdec     = G '--hwdec=([\w\-]+)'
    $r.Demuxer   = G '--demuxer-thread=([\w\-]+)'
    $r.Swapchain = G '--swapchain-depth=(\d+)'
    try {
        if (Test-Path $script:AudioModeTxt) {
            $am = (Get-Content $script:AudioModeTxt -Encoding UTF8 -Raw).Trim().ToLower()
            if ($am -eq 'ffplay') { $r.AudioMode = 'ffplay' }
        }
    } catch {}
    return $r
}

# Replace the value matched by group 1..3 (prefix, old value, suffix) with a new value
function Set-BatValue([string]$text, [string]$pattern, [string]$value) {
    $rx = New-Object System.Text.RegularExpressions.Regex($pattern, 'IgnoreCase,Multiline')
    if (-not $rx.IsMatch($text)) { return $null }
    $ev = { param($m) $m.Groups[1].Value + $value + $m.Groups[3].Value }.GetNewClosure()
    return $rx.Replace($text, $ev, 1)
}

function Apply-BatChange([string]$text, $chg) {
    switch ($chg.Type) {
        'device'    { return Set-BatValue $text '^(\s*set\s+"video_device=)([^"]*)(")' $chg.Value }
        'fps'       { return Set-BatValue $text '^(\s*set\s+"capture_fps=)([^"]*)(")' $chg.Value }
        'abuf'      { return Set-BatValue $text '^(\s*set\s+"MSC_AUDIO_BUFFER_MS=)([^"]*)(")' $chg.Value }
        'aperiod'   { return Set-BatValue $text '^(\s*set\s+"MSC_AUDIO_PERIOD=)([^"]*)(")' $chg.Value }
        'size'      { return Set-BatValue $text '(video_size=)(\d+x\d+)()' $chg.Value }
        'rtbuf'     { return Set-BatValue $text '(rtbufsize=)(\d+)(M)' $chg.Value }
        'threads'   { return Set-BatValue $text '(--vd-lavc-threads=)(\d+)()' $chg.Value }
        'vo'        { return Set-BatValue $text '(--vo=)([\w\-]+)()' $chg.Value }
        'gpuapi'    { return Set-BatValue $text '(--gpu-api=)([\w\-]+)()' $chg.Value }
        'hwdec'     { return Set-BatValue $text '(--hwdec=)([\w\-]+)()' $chg.Value }
        'demuxer'   { return Set-BatValue $text '(--demuxer-thread=)([\w\-]+)()' $chg.Value }
        'swapchain' { return Set-BatValue $text '(--swapchain-depth=)(\d+)()' $chg.Value }
        'pixfmt'    {
            # Drop any existing pixel_format/vcodec suffix, then append the new one if requested
            $clean = [regex]::Replace($text, ',(?:pixel_format|vcodec)=[A-Za-z0-9_]+', '')
            if ([string]::IsNullOrEmpty($chg.Value)) { return $clean }
            return Set-BatValue $clean '(video_size=\d+x\d+(?:%fps_opt%)?)()()' (',' + $chg.Value)
        }
    }
    return $null
}

# ============================================================
#  LIVE TEST
# ============================================================
function Get-TestCandidates($modes, [int]$cap) {
    $maxPix = 0
    foreach ($m in $modes) { if (($m.W * $m.H) -gt $maxPix) { $maxPix = $m.W * $m.H } }
    $list = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($m in $modes) {
        if ($m.W -eq 1920 -and $m.H -eq 1080) { $prio = 0 }
        elseif (($m.W * $m.H) -eq $maxPix)    { $prio = 1 }
        elseif ($m.W -eq 1280 -and $m.H -eq 720) { $prio = 2 }
        else { continue }
        $fpsList = @($m.MaxFps)
        if ($m.MaxFps -gt 61 -and $m.MinFps -le 60) { $fpsList += 60 }
        foreach ($f in $fpsList) {
            $fs = Format-Fps $f
            $key = "$($m.Format)|$($m.W)x$($m.H)|$fs"
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = 1
            [void]$list.Add([pscustomobject]@{ Mode = $m; Fps = $fs; Prio = $prio })
        }
    }
    $sorted = @($list | Sort-Object Prio, @{Expression = { if ($_.Mode.Kind -eq 'raw') { 0 } else { 1 } } }, @{Expression = { [double]$_.Fps }; Descending = $true })
    if ($sorted.Count -gt $cap) { return $sorted[0..($cap - 1)] }
    return $sorted
}

function Run-LiveTest([string]$dev, $cand, [int]$seconds) {
    $m = $cand.Mode
    $fmtOpt = if ($m.Kind -eq 'raw') { "-pixel_format $($m.Format)" } else { "-vcodec $($m.Format)" }
    $ffArgs = "-f dshow -video_size $($m.W)x$($m.H) -framerate $($cand.Fps) $fmtOpt -rtbufsize 64M -i `"video=$dev`""
    $out = ""
    $hasFfmpeg = [bool]$script:FfmpegPath
    if ($hasFfmpeg) {
        $a = "-hide_banner -loglevel info -stats $ffArgs -t $seconds -an -fps_mode passthrough -f null -"
        $r = Invoke-Capture $script:FfmpegPath $a ($seconds + 15)
        $out = $r.Output
        # Fallback for older ffmpeg builds without fps_mode
        if ($out -match 'Unrecognized option|Option fps_mode not found') {
            $a = "-hide_banner -loglevel info -stats $ffArgs -t $seconds -an -vsync 0 -f null -"
            $r = Invoke-Capture $script:FfmpegPath $a ($seconds + 15)
            $out = $r.Output
        }
    } else {
        $a = "-hide_banner -loglevel info $ffArgs -nodisp -autoexit -t $seconds -an"
        $r = Invoke-Capture $script:FfplayPath $a ($seconds + 15)
        $out = $r.Output
    }
    $res = [pscustomobject]@{
        Mode = $m; ReqFps = $cand.Fps; Opened = $false; Frames = $null; MeasFps = $null
        Drops = $null; RtDrops = ([regex]::Matches($out, 'frame dropped')).Count
        Error = $null; Status = 'fail'; Method = $(if ($hasFfmpeg) { 'ffmpeg' } else { 'ffplay' })
    }
    if ($hasFfmpeg) {
        $fm = [regex]::Matches($out, 'frame=\s*(\d+)')
        $tm = [regex]::Matches($out, 'time=(\d+):(\d+):([\d\.]+)')
        $dm = [regex]::Matches($out, 'drop=\s*(\d+)')
        if ($fm.Count -gt 0) {
            $res.Frames = [int]$fm[$fm.Count - 1].Groups[1].Value
            if ($tm.Count -gt 0) {
                $t = $tm[$tm.Count - 1].Groups
                $sec = ([int]$t[1].Value * 3600) + ([int]$t[2].Value * 60) + (ToD $t[3].Value)
                if ($sec -gt 0.5) { $res.MeasFps = [math]::Round($res.Frames / $sec, 1) }
            }
            if ($dm.Count -gt 0) { $res.Drops = [int]$dm[$dm.Count - 1].Groups[1].Value }
            if ($res.Frames -gt 0) { $res.Opened = $true }
        }
    } else {
        # ffplay: only way to know it opened is the absence of errors
        $res.Opened = -not ($out -match 'Could not|I/O error|Error opening|Unknown error|Invalid argument|Immediate exit|cannot|Cannot')
    }
    if (-not $res.Opened) {
        $errLine = ($out -split "`r?`n" | Where-Object { $_ -match 'Could not|I/O error|rror|Cannot|cannot|busy|denied' } | Select-Object -First 1)
        $res.Error = if ($errLine) { $errLine.Trim() } else { 'No frames received' }
        $res.Status = 'fail'
    } else {
        # Pass only when there are no drops and measured fps is near the requested value
        $ok = $true
        if ($res.RtDrops -gt 0) { $ok = $false }
        if ($null -ne $res.Drops -and $res.Drops -gt 0) { $ok = $false }
        if ($null -ne $res.MeasFps -and $res.MeasFps -lt ([double]$cand.Fps * 0.93)) { $ok = $false }
        $res.Status = if ($ok) { 'ok' } else { 'warn' }
    }
    return $res
}

# ============================================================
#  TARGET SELECTION (display-aware)
# ============================================================
function Select-Target($modes, $tests, [int]$displayHz = 0, [string]$fpsPref = 'AUTO') {
    if ($modes.Count -eq 0) { return $null }
    $prefFps = 0
    if ($fpsPref -match '^\d+$') { $prefFps = [int]$fpsPref }
    $auto = ($prefFps -eq 0)

    # Prefer a supported 1080p mode; otherwise the highest resolution
    $set = @(Test-Supports $modes 1920 1080 0)
    if ($set.Count -eq 0) {
        $maxPix = 0
        foreach ($m in $modes) { if (($m.W * $m.H) -gt $maxPix) { $maxPix = $m.W * $m.H } }
        $set = @($modes | Where-Object { ($_.W * $_.H) -eq $maxPix })
    }

    # Per mode: the fps it would really run at (FPS preference, or display refresh in AUTO),
    # how close that is to the goal, and whether a live test at that fps passed.
    $scored = New-Object System.Collections.ArrayList
    foreach ($m in $set) {
        $f = [double](Get-ModeFps $m $prefFps $displayHz)
        $factor = 1.0
        if (-not $auto) { $factor = Get-FpsFactor $f ([double]$prefFps) $false }
        $ok = $false
        foreach ($t in @($tests)) {
            if ($t -and $t.Status -eq 'ok' -and $t.Mode.Format -eq $m.Format -and $t.Mode.W -eq $m.W -and $t.Mode.H -eq $m.H) {
                if ($auto -or [math]::Abs([double]$t.ReqFps - $f) -lt 0.6) { $ok = $true; break }
            }
        }
        [void]$scored.Add([pscustomobject]@{ Mode = $m; Fps = $f; Factor = $factor; Passed = $ok })
    }
    $hasTests = (@($tests)).Count -gt 0
    $sorted = @($scored | Sort-Object `
        @{Expression = { if ($hasTests -and $_.Passed) { 0 } else { 1 } } }, `
        @{Expression = { $_.Factor }; Descending = $true }, `
        @{Expression = { if ($auto) { $_.Mode.MaxFps } else { $_.Fps } }; Descending = $true }, `
        @{Expression = { Get-FormatRank $_.Mode.Format } })
    $best = $sorted[0].Mode
    $effectiveFps = [double]$sorted[0].Fps

    # AUTO only lowers fps when the display refresh is below what the card offers (0.5 fps tolerance).
    $capped = ($auto -and $effectiveFps -lt ($best.MaxFps - 0.5))
    # With an explicit preference, a lower-than-capability fps is the user's choice.
    $byPref = ((-not $auto) -and $effectiveFps -lt ($best.MaxFps - 0.5))

    return [pscustomobject]@{
        Mode            = $best
        Size            = "$($best.W)x$($best.H)"
        Fps             = (Format-Fps $effectiveFps)     # recommended (preference / display aware)
        FpsCapability   = (Format-Fps $best.MaxFps)      # what the card can do at this mode
        CappedByDisplay = $capped
        ByPref          = $byPref
        DisplayHz       = $displayHz
    }
}

# ============================================================
#  HEALTH / STATUS
# ============================================================
# Guess the USB generation from device name or from the maximum raw bandwidth
function Get-UsbType($modes, [string]$deviceName, [string]$linkSpeed = '') {
    # A real negotiated link speed beats any guess from the card's modes
    if ($linkSpeed) {
        if ($linkSpeed -match 'SuperSpeed') { return 'USB 3.x' }
        if ($linkSpeed -match 'High-Speed|Full-Speed|Low-Speed') { return 'USB 2.0 (limited)' }
    }
    $maxRaw = 0
    foreach ($m in $modes) {
        if ($m.Kind -eq 'raw') {
            $bw = $m.W * $m.H * (Get-Bpp $m.Format) * $m.MaxFps / 1000000.0
            if ($bw -gt $maxRaw) { $maxRaw = $bw }
        }
    }
    if ($deviceName -match 'USB\s*3' -or $maxRaw -ge 150) { return 'USB 3.x' }
    if ($maxRaw -gt 0) { return 'USB 2.0 (limited)' }
    return 'Unknown'
}

function Build-StatusItems($S) {
    $items = New-Object System.Collections.ArrayList
    $add = { param($icon, $text, $color) [void]$items.Add([pscustomobject]@{ Icon = $icon; Text = $text; Color = $color }) }

    if ($S.Modes.Count -eq 0) {
        & $add '[X]' (T 'ChkNoModes') $script:ERROR_C
        return $items
    }
    & $add '[+]' (TF 'ChkConnected' $S.Modes.Count) $script:SUCCESS

    $usbLink = [string]$S.UsbLinkSpeed
    $usb = Get-UsbType $S.Modes $S.Dev $usbLink
    if ($usb -eq 'USB 3.x') {
        if ($usbLink) {
            & $add '[+]' (TF 'ChkLinkNegotiated' $usbLink) $script:SUCCESS
        } else {
            & $add '[+]' (T 'ChkUsb3Full') $script:SUCCESS
        }
    } elseif ($usb -eq 'USB 2.0 (limited)') {
        if ($usbLink -and $S.UsbCapable3) {
            & $add '[!]' (TF 'ChkUsb3Downgraded' $usbLink) $script:WARNING
        } elseif ($usbLink) {
            & $add '[!]' (TF 'ChkLinkCapped' $usbLink) $script:WARNING
        } else {
            & $add '[!]' (T 'ChkUsb2Likely') $script:WARNING
        }
    } else {
        & $add '[*]' (T 'ChkUsbUnknown') $script:MUTED
    }

    if ($S.Target) {
        $tgtFpsStr = if ($S.Target.FpsCapability -and $S.Target.FpsCapability -ne $S.Target.Fps) {
            "$($S.Target.Fps)/$($S.Target.FpsCapability)"
        } else {
            "$($S.Target.Fps)"
        }
        & $add '[*]' (TF 'ChkBestMode' $S.Target.Size, $tgtFpsStr, $S.Target.Mode.Format, $S.Target.Mode.Kind) $script:ACCENT
        if ($S.Target.CappedByDisplay -and $S.DisplayHz -gt 0 -and [double]$S.Target.FpsCapability -gt ($S.DisplayHz + 0.5)) {
            & $add '[!]' (TF 'ChkDisplayLimits' $S.Target.FpsCapability, $S.DisplayHz, $S.Target.Fps) $script:WARNING
        }
    }

    $prefNum = 0
    if ($script:FpsPref -match '^\d+$') { $prefNum = [int]$script:FpsPref }
    if ($prefNum -gt 0) {
        & $add '[*]' (TF 'ChkFpsPref' $prefNum) $script:ACCENT
        if ($S.DisplayHz -gt 0 -and $prefNum -gt ($S.DisplayHz + 0.5)) {
            & $add '[!]' (TF 'ChkFpsAboveDisplay' $prefNum, $S.DisplayHz) $script:WARNING
        }
        if ($S.Target -and ([double]$S.Target.Fps) -lt ($prefNum - 0.5)) {
            & $add '[!]' (TF 'ChkBelowPref' $S.Target.Fps, $S.Target.Size, $prefNum) $script:WARNING
        }
    }

    $nFail = @($S.Tests | Where-Object { $_.Status -eq 'fail' }).Count
    $nWarn = @($S.Tests | Where-Object { $_.Status -eq 'warn' }).Count
    if ($nFail -gt 0) {
        & $add '[X]' (TF 'ChkTestFailed' $nFail) $script:ERROR_C
    } elseif ($nWarn -gt 0) {
        & $add '[!]' (TF 'ChkTestUnstable' $nWarn) $script:WARNING
    } elseif (@($S.Tests).Count -gt 0) {
        & $add '[+]' (T 'ChkTestClean') $script:SUCCESS
    }

    $b1080r = Get-BestAt $S.Modes 1920 1080 'raw'
    $b1080c = Get-BestAt $S.Modes 1920 1080 'compressed'
    if ($b1080r -and $b1080c) {
        if ([math]::Abs($b1080c.MaxFps - $b1080r.MaxFps) -lt 0.6) {
            & $add '[+]' (T 'ChkRawMjpegSame') $script:SUCCESS
        } else {
            & $add '[!]' (TF 'ChkTradeoff1080' (Format-Fps $b1080r.MaxFps), (Format-Fps $b1080c.MaxFps)) $script:WARNING
        }
    }

    # HDR / bit-depth: corrected message so we don't claim "8-bit only" when P010 etc. are listed
    if ($S.Limits.TenBit -or $S.Limits.HdrTag) {
        & $add '[!]' (T 'ChkHdrAvailable') $script:WARNING
    } else {
        & $add '[*]' (T 'ChkNoTenBit') $script:MUTED
    }

    $scAdv = $null
    try { $scAdv = Get-ScaleAdvice $S.Bat } catch {}
    if ($scAdv) {
        $scModeTxt = $scAdv.Mode.ToUpper()
        & $add '[*]' (TF 'ChkScaleAdvice' $scModeTxt, $scAdv.GpuName) $script:ACCENT
    }

    if (@($S.AudioCaps).Count -gt 0) {
        $has48 = $false
        foreach ($a in $S.AudioCaps) { if ($a.MinRate -le 48000 -and $a.MaxRate -ge 48000) { $has48 = $true } }
        if ($has48) {
            & $add '[+]' (T 'ChkAudio48k') $script:SUCCESS
        } else {
            & $add '[!]' (T 'ChkAudioNo48k') $script:WARNING
        }
    }

    return $items
}

# ============================================================
#  RECOMMENDATIONS (short, friendly)
# ============================================================
function Add-Rec($list, [string]$level, [string]$text, $change, [bool]$default) {
    [void]$list.Add([pscustomobject]@{ Level = $level; Text = $text; Change = $change; Default = $default })
}

function Build-Recommendations($S) {
    $recs = New-Object System.Collections.ArrayList
    $bat = $S.Bat
    $t = $S.Target
    $modes = $S.Modes
    $displayHz = if ($S.DisplayHz) { [int]$S.DisplayHz } else { 0 }

    if (-not $t) {
        Add-Rec $recs 'WARN' (T 'StatusNoModes') $null $false
        return $recs
    }
    $tm = $t.Mode
    $fmtLabel = if ($tm.Kind -eq 'raw') { $tm.Format } else { $tm.Format + " (compressed)" }
    $tgtFpsStr = if ($t.FpsCapability -and $t.FpsCapability -ne $t.Fps) {
        if ($t.ByPref) { "$($t.Fps) fps (card max $($t.FpsCapability) - FPS preference)" } else { "$($t.Fps) fps (card max $($t.FpsCapability) - display-limited)" }
    } elseif ($displayHz -gt 0 -and [double]$t.Fps -le $displayHz) {
        "$($t.Fps) fps (fits $displayHz Hz)"
    } else {
        "$($t.Fps) fps"
    }
    Add-Rec $recs 'INFO' (TF 'StatusTargetProfile' $t.Size, $tgtFpsStr, $fmtLabel) $null $false

    if (-not $bat.Exists) {
        Add-Rec $recs 'WARN' (T 'RecNoConfig') $null $false
        return $recs
    }

    if ($bat.Video -and $bat.Video -ne $S.Dev) {
        Add-Rec $recs 'WARN' (TF 'RecDeviceMismatch' $bat.Video, $S.Dev) @{ Type = 'device'; Value = $S.Dev; Label = (TF 'ActDevice' $S.Dev) } $false
    }

    $batW = 0; $batH = 0
    if ($bat.Size -match '^(\d+)x(\d+)$') { $batW = [int]$Matches[1]; $batH = [int]$Matches[2] }
    $effW = $tm.W; $effH = $tm.H
    if ($batW -gt 0) {
        $sup = @(Test-Supports $modes $batW $batH 0)
        if ($sup.Count -eq 0) {
            Add-Rec $recs 'WARN' (TF 'RecSizeNotListed' $bat.Size, $t.Size) @{ Type = 'size'; Value = $t.Size; Label = (TF 'ActResolution' $t.Size) } $true
        } elseif ($bat.Size -ne $t.Size) {
            Add-Rec $recs 'TIP' (TF 'RecSizeBetter' $bat.Size, $t.Size) @{ Type = 'size'; Value = $t.Size; Label = (TF 'ActResolution' $t.Size) } $false
        } else {
            Add-Rec $recs 'OK' (TF 'RecSizeOk' $bat.Size) $null $false
            $effW = $batW; $effH = $batH
        }
    }

    # ---- FPS: preference > display refresh > card capability ----
    $fpsAtSize = @(Test-Supports $modes $effW $effH 0)
    $maxFpsAtSize = 0
    foreach ($m in $fpsAtSize) { if ($m.MaxFps -gt $maxFpsAtSize) { $maxFpsAtSize = $m.MaxFps } }
    $capFpsStr = Format-Fps $maxFpsAtSize

    $prefFps = 0
    if ($script:FpsPref -match '^\d+$') { $prefFps = [int]$script:FpsPref }
    $byPref = ($prefFps -gt 0)

    # Reference fps: the preference (closest the mode can offer) or min(card max, display Hz) in AUTO.
    # 0.5 fps tolerance so 60.0001 vs 60 Hz doesn't count as "card exceeds display".
    $refFps = $maxFpsAtSize
    $cappedByDisp = $false
    if ($byPref) {
        $bestF = 0.0; $bestFac = -1.0
        foreach ($m in $fpsAtSize) {
            $f = [double](Get-ModeFps $m $prefFps $displayHz)
            $fac = Get-FpsFactor $f ([double]$prefFps) $false
            if ($fac -gt $bestFac -or ($fac -eq $bestFac -and $f -gt $bestF)) { $bestFac = $fac; $bestF = $f }
        }
        if ($bestFac -ge 0) { $refFps = $bestF }
    } elseif ($displayHz -gt 0 -and $maxFpsAtSize -gt ($displayHz + 0.5)) {
        $refFps = $displayHz
        $cappedByDisp = $true
    }
    $refFpsStr = Format-Fps $refFps

    $batFps = ("" + $bat.Fps).Trim()
    if ($batFps -eq "") {
        $msg = if ($byPref) {
            TF 'RecFpsAutoPref' $refFpsStr, $capFpsStr
        } elseif ($cappedByDisp) {
            TF 'RecFpsAutoSweet' $displayHz, $refFpsStr, $capFpsStr
        } elseif ($displayHz -gt 0) {
            TF 'RecFpsAutoFull' $displayHz, $refFpsStr
        } else {
            TF 'RecFpsAutoOnly' $refFpsStr
        }
        Add-Rec $recs 'TIP' $msg @{ Type = 'fps'; Value = $refFpsStr; Label = (TF 'ActFps' $refFpsStr) } $true
    } else {
        $bf = 0.0
        try { $bf = ToD $batFps } catch {}
        $supF = @(Test-Supports $modes $effW $effH $bf)
        if ($bf -le 0 -or $supF.Count -eq 0) {
            Add-Rec $recs 'WARN' (TF 'RecFpsNotOffered' $batFps, $effW, $effH, $capFpsStr, $refFpsStr) @{ Type = 'fps'; Value = $refFpsStr; Label = (TF 'ActFps' $refFpsStr) } $true
        } elseif ($byPref) {
            if ([math]::Abs($bf - $refFps) -lt 0.6) {
                Add-Rec $recs 'OK' (TF 'RecFpsMatchesPref' $batFps) $null $false
            } else {
                Add-Rec $recs 'TIP' (TF 'RecFpsDiffersPref' $batFps, $refFpsStr) @{ Type = 'fps'; Value = $refFpsStr; Label = (TF 'ActFps' $refFpsStr) } $false
            }
        } elseif ($cappedByDisp -and $bf -gt ($displayHz + 0.5)) {
            Add-Rec $recs 'WARN' (TF 'RecFpsExceedsDisplay' $batFps, $displayHz, $refFpsStr) @{ Type = 'fps'; Value = $refFpsStr; Label = (TF 'ActFpsPreview' $refFpsStr) } $false
        } elseif ($bf + 0.6 -lt $refFps) {
            $why = if ($cappedByDisp) { TF 'RecWhyDisplay' $capFpsStr } else { T 'RecWhyCardMax' }
            Add-Rec $recs 'TIP' (TF 'RecFpsCanGoHigher' $batFps, $refFpsStr, $why) @{ Type = 'fps'; Value = $refFpsStr; Label = (TF 'ActFps' $refFpsStr) } $false
        } else {
            Add-Rec $recs 'OK' (TF 'RecFpsMatchesTarget' $batFps) $null $false
        }
    }

    $curFmt = if ($bat.PixFmt) { $bat.PixFmt } elseif ($bat.VCodec) { $bat.VCodec } else { $null }
    $fmtValue = if ($tm.Kind -eq 'raw') { "pixel_format=$($tm.Format)" } else { "vcodec=$($tm.Format)" }
    if (-not $curFmt) {
        Add-Rec $recs 'TIP' (T 'RecFormatAuto') @{ Type = 'pixfmt'; Value = $fmtValue; Label = (TF 'ActFormat' $tm.Format) } $true
    } else {
        $offered = @($modes | Where-Object { $_.Format -eq $curFmt -and $_.W -eq $effW -and $_.H -eq $effH })
        if ($offered.Count -eq 0) {
            Add-Rec $recs 'WARN' (TF 'RecFormatNotOffered' $curFmt, $effW, $effH, $fmtValue) @{ Type = 'pixfmt'; Value = $fmtValue; Label = (TF 'ActFormat' $tm.Format) } $true
        } elseif ($curFmt -ne $tm.Format) {
            Add-Rec $recs 'TIP' (TF 'RecFormatBetter' $curFmt, $tm.Format) @{ Type = 'pixfmt'; Value = $fmtValue; Label = (TF 'ActFormat' $tm.Format) } $false
        } else {
            Add-Rec $recs 'OK' (TF 'RecFormatBest' $curFmt) $null $false
        }
    }

    # Buffers: ~5 frames of headroom is a comfortable starting point
    $fb = $tm.W * $tm.H * $(if ($tm.Kind -eq 'raw') { Get-Bpp $tm.Format } else { 0.5 })
    $recMB = [math]::Max(24, ([math]::Ceiling(($fb * 5 / 1000000.0) / 8) * 8))
    if ($bat.Rtbuf) {
        $curMB = [int]$bat.Rtbuf
        $frames = [math]::Round(($curMB * 1000000.0) / $fb, 1)
        if (($curMB * 1000000.0) -lt ($fb * 3)) {
            Add-Rec $recs 'WARN' (TF 'RecBufferSmall' $recMB) @{ Type = 'rtbuf'; Value = [string]$recMB; Label = (TF 'ActBuffer' $recMB) } $true
        } elseif ($curMB -lt $recMB) {
            Add-Rec $recs 'INFO' (TF 'RecBufferOptional' $curMB, $frames, $recMB) $null $false
        } else {
            Add-Rec $recs 'OK' (TF 'RecBufferFine' $curMB, $frames) $null $false
        }
    }

    if ($tm.Kind -eq 'raw') {
        $bw = Get-MBps $tm ([double]$t.Fps)
        $linkTxt = "" + $S.UsbLinkSpeed
        $isUsb2Link = ($linkTxt -match 'High-Speed|Full-Speed|Low-Speed')
        $isUsb3Link = ($linkTxt -match 'SuperSpeed')
        $isGen2Link = ($linkTxt -match 'SuperSpeed\+')
        if ($isUsb2Link -and $bw -gt 30) {
            Add-Rec $recs 'WARN' (TF 'RecBwUsb2' ([math]::Round($bw))) $null $false
        } elseif ($bw -gt 380 -and -not $isGen2Link) {
            Add-Rec $recs 'WARN' (TF 'RecBwBeyondUsb3' ([math]::Round($bw))) $null $false
        } elseif ($bw -gt 35 -and -not $isUsb3Link) {
            Add-Rec $recs 'INFO' (TF 'RecBwNeedsUsb3' ([math]::Round($bw))) $null $false
        }
    }

    $tt = @($S.Tests | Where-Object { $_ -and $_.Mode.Format -eq $tm.Format -and $_.Mode.W -eq $tm.W -and $_.Mode.H -eq $tm.H -and $_.ReqFps -eq $t.Fps })
    if ($tt.Count -gt 0 -and $tt[0].Status -eq 'warn') {
        $bigger = [string]([math]::Min(128, [math]::Max($recMB * 2, 48)))
        Add-Rec $recs 'TIP' (TF 'RecTargetDropped' $bigger) @{ Type = 'rtbuf'; Value = $bigger; Label = (TF 'ActBuffer' $bigger) } $false
        Add-Rec $recs 'TIP' (T 'RecAudioCrackle') @{ Type = 'aperiod'; Value = 'default'; Label = (T 'ActAudioPeriod') } $false
    }

    # Renderer / decode settings
    if ($bat.Vo -and $bat.Vo -ne 'gpu-next') {
        Add-Rec $recs 'TIP' (T 'RecVoGpuNext') @{ Type = 'vo'; Value = 'gpu-next'; Label = (T 'ActVo') } $true
    }
    if ($bat.GpuApi -and $bat.GpuApi -ne 'd3d11') {
        Add-Rec $recs 'TIP' (T 'RecGpuApi') @{ Type = 'gpuapi'; Value = 'd3d11'; Label = (T 'ActGpuApi') } $true
    }
    $nCompDrops = @($S.Tests | Where-Object { $_ -and $_.Status -eq 'warn' -and $_.Mode.Kind -eq 'compressed' }).Count
    if ($bat.Hwdec) {
        if ($tm.Kind -eq 'raw' -and $bat.Hwdec -ne 'no') {
            Add-Rec $recs 'TIP' (T 'RecHwdecNo') @{ Type = 'hwdec'; Value = 'no'; Label = (T 'ActHwdecNo') } $false
        } elseif ($tm.Kind -eq 'compressed' -and $bat.Hwdec -eq 'no' -and $nCompDrops -gt 0) {
            Add-Rec $recs 'TIP' (T 'RecHwdecAuto') @{ Type = 'hwdec'; Value = 'auto-safe'; Label = (T 'ActHwdecAuto') } $false
        }
    }
    if ($bat.Demuxer -and $bat.Demuxer -ne 'no') {
        Add-Rec $recs 'TIP' (T 'RecDemuxer') @{ Type = 'demuxer'; Value = 'no'; Label = (T 'ActDemuxer') } $false
    }
    if ($bat.Swapchain -and $bat.Swapchain -ne '1') {
        Add-Rec $recs 'TIP' (T 'RecSwapchain') @{ Type = 'swapchain'; Value = '1'; Label = (T 'ActSwapchain') } $false
    }
    if ($bat.Threads -and $bat.Threads -ne '1') {
        Add-Rec $recs 'TIP' (T 'RecThreads') @{ Type = 'threads'; Value = '1'; Label = (T 'ActThreads') } $false
    }

    # Scaling mode (resolution_switcher.lua): GPU shader or CPU filter, chosen from the hardware.
    # Applying it only writes data\menu\msc_scale_mode.txt (yes = GPU, no = CPU).
    $scAdv = $null
    try { $scAdv = Get-ScaleAdvice $bat } catch {}
    if ($scAdv) {
        $scWant = if ($scAdv.Mode -eq 'gpu') { 'yes' } else { 'no' }
        $scCur  = Read-ScaleMode
        if ($scCur -eq $scWant) {
            Add-Rec $recs 'OK' (TF 'RecScaleOk' $scAdv.Mode.ToUpper()) $null $false
        } else {
            $scReason = TF ('RecScale' + $scAdv.Reason) $scAdv.Params
            $scLabel  = if ($scWant -eq 'yes') { T 'ActScaleGpu' } else { T 'ActScaleCpu' }
            $scLevel  = if ($scAdv.Forced) { 'WARN' } else { 'TIP' }
            # Checked by default when GPU mode would not work, or when no choice has been saved yet.
            # An explicit opposite choice by the user is left unchecked (optional suggestion).
            $scDef    = ([bool]$scAdv.Forced) -or ($null -eq $scCur)
            Add-Rec $recs $scLevel ($scReason + ' ' + (T 'RecScaleNote')) @{ Type = 'scalemode'; Value = $scWant; Label = $scLabel } $scDef
        }
    }

    return $recs
}

# ============================================================
#  REPORT BUILDER
# ============================================================
function Build-Report($S) {
    $sb = New-Object System.Text.StringBuilder
    function Ln([string]$x) { [void]$sb.AppendLine($x) }
    $bar = ('=' * 78)
    $sub = ('-' * 78)
    $lblW = 0
    $lbls = @{}
    foreach ($k in 'Date', 'VideoDev', 'AudioDev', 'Display', 'UsbId', 'UsbLink', 'UsbProbe', 'FpsPref', 'Tools', 'TargetFps') {
        $lbls[$k] = T ('RepLbl' + $k)
        $w = Get-DispWidth $lbls[$k]
        if ($w -gt $lblW) { $lblW = $w }
    }
    function Lbl([string]$k) { return ' ' + (PadW $lbls[$k] $lblW) + ' : ' }

    Ln $bar
    Ln (' ' + (T 'RepTitle'))
    Ln $bar
    Ln ((Lbl 'Date') + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + "     CardCheck v" + $script:ToolVersion)
    Ln ((Lbl 'VideoDev') + $S.Dev)
    Ln ((Lbl 'AudioDev') + $(if ($S.AudioDev) { $S.AudioDev } else { '-' }))
    Ln ((Lbl 'Display') + $(if ($S.DisplayHz -gt 0) { TF 'RepDisplayHz' $S.DisplayHz } else { T 'RepNotDetected' }))
    if ($S.UsbId) { Ln ((Lbl 'UsbId') + $S.UsbId) }
    Ln ((Lbl 'UsbLink') + $(if ($S.UsbLinkSpeed) { [string]$S.UsbLinkSpeed + $(if ($S.UsbCapable3 -and $S.UsbLinkSpeed -notmatch 'SuperSpeed') { '  ' + (T 'RepUsb3CheckPort') } else { '' }) } else { T 'RepNotDetectedEst' }))
    if ($S.UsbProbe) { Ln ((Lbl 'UsbProbe') + $S.UsbProbe) }
    Ln ((Lbl 'FpsPref') + $script:FpsPref)
    Ln ((Lbl 'Tools') + $(if ($script:FfmpegPath) { T 'RepToolsOk' } else { T 'RepToolsNoFfmpeg' }))
    if ($S.Target -and $S.Target.FpsCapability -and $S.Target.FpsCapability -ne $S.Target.Fps) {
        Ln ((Lbl 'TargetFps') + (TF 'RepTargetFps' $S.Target.Fps, $S.Target.FpsCapability, $(if ($S.Target.ByPref) { T 'RepLimByPref' } else { T 'RepLimByDisplay' })))
    }
    Ln ""

    Ln $sub
    Ln (" 1. " + (T 'RepCapabilities'))
    Ln $sub
    if ($S.Modes.Count -eq 0) {
        Ln (" " + (T 'RepNoModes'))
    } else {
        $cw = @(11, 12, 11, 12, 12)
        $chd = @((T 'ColFormat'), (T 'RepColType'), (T 'ColResolution'), (T 'RepColFps'), (T 'ColRawBw'))
        for ($ci = 0; $ci -lt 5; $ci++) { $cwi = (Get-DispWidth $chd[$ci]) + 1; if ($cwi -gt $cw[$ci]) { $cw[$ci] = $cwi } }
        Ln (' ' + (PadW $chd[0] $cw[0]) + (PadW $chd[1] $cw[1]) + (PadW $chd[2] $cw[2]) + (PadW $chd[3] $cw[3]) + (PadW $chd[4] $cw[4]) + (T 'RepColColor'))
        foreach ($m in $S.Modes) {
            $fpsTxt = if ([math]::Abs($m.MinFps - $m.MaxFps) -lt 0.05) { Format-Fps $m.MaxFps } else { (Format-Fps $m.MinFps) + '-' + (Format-Fps $m.MaxFps) }
            $bw = Get-MBps $m $m.MaxFps
            $bwTxt = if ($null -ne $bw) { [string][math]::Round($bw) } else { '-' }
            $res = "$($m.W)x$($m.H)"
            if ($m.Ranged) { $res += '*' }
            Ln (' ' + (PadW ([string]$m.Format) $cw[0]) + (PadW ([string]$m.Kind) $cw[1]) + (PadW $res $cw[2]) + (PadW $fpsTxt $cw[3]) + (PadW $bwTxt $cw[4]) + $m.Color)
        }
        Ln (" " + (T 'RepRangeNote'))
    }
    Ln ""

    Ln $sub
    Ln (" 2. " + (T 'RepLimits'))
    Ln $sub
    $lim = $S.Limits
    if ($lim.MaxRes) {
        Ln (" " + (TF 'RepMaxRes' $lim.MaxRes.W, $lim.MaxRes.H, $lim.MaxRes.Format, (Format-Fps $lim.MaxRes.MaxFps)))
        Ln (" " + (TF 'RepMaxFps' (Format-Fps $lim.MaxFpsMode.MaxFps), $lim.MaxFpsMode.Format, $lim.MaxFpsMode.W, $lim.MaxFpsMode.H))
        foreach ($r in @(@(3840,2160), @(2560,1440), @(1920,1080), @(1280,720))) {
            $br = Get-BestAt $S.Modes $r[0] $r[1] 'raw'
            $bc = Get-BestAt $S.Modes $r[0] $r[1] 'compressed'
            $a = if ($br) { (TF 'RepModeFps' (T 'RepRawLbl'), (Format-Fps $br.MaxFps), $br.Format) } else { (TF 'RepModeNone' (T 'RepRawLbl')) }
            $b = if ($bc) { (TF 'RepModeFps' (T 'RepCompLbl'), (Format-Fps $bc.MaxFps), $bc.Format) } else { (TF 'RepModeNone' (T 'RepCompLbl')) }
            Ln (" {0,-10}: {1}  |  {2}" -f "$($r[0])x$($r[1])", $a, $b)
        }
    }
    Ln ""
    Ln (" " + (TF 'RepBitDepth' $(if ($lim.TenBit -or $lim.HdrTag) { T 'RepTenBitYes' } else { T 'RepTenBitNo' })))
    Ln (" " + (TF 'RepVrr' (T 'RepVrrNote')))
    Ln (" " + (TF 'RepChroma' $(if ($lim.Formats) { $lim.Formats } else { '-' })))
    Ln (" " + (TF 'RepRange' $(if ($lim.Colors) { $lim.Colors } else { T 'RepNotReported' })))
    Ln ""

    Ln $sub
    Ln (" 3. " + (T 'RepLiveTest'))
    Ln $sub
    if (@($S.Tests).Count -eq 0) {
        Ln (" " + (T 'RepNotRun'))
    } else {
        foreach ($tr in $S.Tests) {
            $meas = if ($null -ne $tr.MeasFps) { "$($tr.MeasFps) fps" } else { '-' }
            $dr = if ($null -ne $tr.Drops) { $tr.Drops } else { '-' }
            Ln (' ' + (TF 'RepTestRow' ($tr.Status.ToUpper()), $tr.Mode.Format, "$($tr.Mode.W)x$($tr.Mode.H)", $tr.ReqFps, $meas, $dr, $tr.RtDrops))
            if ($tr.Error) { Ln ("        " + $tr.Error) }
        }
        Ln (" (" + (TF 'RepMethod' $S.Tests[0].Method) + ")")
    }
    Ln ""

    Ln $sub
    Ln (" 4. " + (T 'RepCurrentSettings'))
    Ln $sub
    $b = $S.Bat
    if (-not $b.Exists) { Ln (" " + (T 'RepConfigNotFound')) } else {
        Ln (" video_device       = " + $b.Video)
        Ln (" audio_device       = " + $b.Audio)
        Ln (" capture_fps        = " + $(if ("" + $b.Fps -eq "") { (T 'RepEmptyAuto') } else { $b.Fps }))
        Ln (" video_size         = " + $b.Size)
        Ln (" pixel_format/vcodec= " + $(if ($b.PixFmt) { $b.PixFmt } elseif ($b.VCodec) { $b.VCodec } else { (T 'RepNotForced') }))
        Ln (" rtbufsize          = " + $(if ($b.Rtbuf) { $b.Rtbuf + 'M' } else { '-' }))
        Ln (" vd-lavc-threads    = " + $b.Threads)
        Ln (" vo                 = " + $(if ($b.Vo) { $b.Vo } else { '-' }))
        Ln (" gpu-api            = " + $(if ($b.GpuApi) { $b.GpuApi } else { '-' }))
        Ln (" hwdec              = " + $(if ($b.Hwdec) { $b.Hwdec } else { '-' }))
        Ln (" demuxer-thread     = " + $(if ($b.Demuxer) { $b.Demuxer } else { '-' }))
        Ln (" swapchain-depth    = " + $(if ($b.Swapchain) { $b.Swapchain } else { '-' }))
        Ln (" audio_mode         = " + $b.AudioMode + "   MSC_AUDIO_PERIOD=" + $b.Period + "  BUFFER_MS=" + $b.BufMs + "  ZERO_FILL=" + $b.ZeroFill)
        $smv = Read-ScaleMode
        Ln (" scale_mode (saved) = " + $(if ($smv) { $smv } else { '-' }))
        try {
            $gi = Get-GpuInfo
            if ($gi.Ok) {
                foreach ($ad in $gi.Adapters) {
                    Ln (" graphics           = " + $ad.Name + "  [" + $ad.Tier + $(if ($ad.VramGB -gt 0) { ", " + $ad.VramGB + " GB" } else { "" }) + $(if ($ad.Tier -eq 'integrated') { ", " + $ad.Class + " (" + $ad.Basis + ")" } else { "" }) + "]")
                }
                Ln (" cpu model          = " + $gi.CpuName)
                Ln (" cpu threads        = " + $gi.Cores)
            }
        } catch {}
    }
    Ln ""

    Ln $sub
    Ln (" 5. " + (T 'RepRecommendations'))
    Ln $sub
    foreach ($r in $S.Recs) { Ln (" [{0}] {1}" -f $r.Level, $r.Text); Ln "" }

    Ln $sub
    Ln (" 6. " + (T 'RepAudioCaps'))
    Ln $sub
    if (@($S.AudioCaps).Count -eq 0) { Ln (" " + (T 'RepNotReportedDot')) } else {
        foreach ($a in $S.AudioCaps) {
            Ln (' ' + (TF 'RepAudioRow' $a.MinCh, $a.MaxCh, $a.MinBits, $a.MaxBits, $a.MinRate, $a.MaxRate))
        }
    }
    Ln ""
    Ln $sub
    Ln (' ' + (T 'RepRawOutput'))
    Ln $sub
    Ln $S.RawVideo
    if ($S.RawAudio) { Ln $S.RawAudio }
    return $sb.ToString()
}

function Get-Limits($modes) {
    $L = @{ MaxRes = $null; MaxFpsMode = $null; TenBit = $false; HdrTag = $false; Formats = ''; Colors = '' }
    foreach ($m in $modes) {
        if (-not $L.MaxRes -or ($m.W * $m.H) -gt ($L.MaxRes.W * $L.MaxRes.H) -or (($m.W * $m.H) -eq ($L.MaxRes.W * $L.MaxRes.H) -and $m.MaxFps -gt $L.MaxRes.MaxFps)) { $L.MaxRes = $m }
        if (-not $L.MaxFpsMode -or $m.MaxFps -gt $L.MaxFpsMode.MaxFps) { $L.MaxFpsMode = $m }
        if ($m.Format -match '10le|10be|p010|p016|v210|y210|12le|x2rgb|gbrp10') { $L.TenBit = $true }
        if ($m.Color -match 'bt2020|smpte2084|arib') { $L.HdrTag = $true }
    }
    $L.Formats = (($modes | ForEach-Object { $_.Format } | Select-Object -Unique) -join ', ')
    $L.Colors = (($modes | Where-Object { $_.Color } | ForEach-Object { $_.Color } | Select-Object -Unique) -join ' ; ')
    return $L
}

# ============================================================
#  JSON SAVE + REPORT LOADER
# ============================================================
function Save-ReportData($S) {
    New-Item -ItemType Directory -Path $script:UserDir -Force | Out-Null
    $targetObj = $null
    if ($S.Target) {
        $targetObj = [pscustomobject]@{
            Size = $S.Target.Size; Fps = $S.Target.Fps
            FpsCapability = $S.Target.FpsCapability
            CappedByDisplay = [bool]$S.Target.CappedByDisplay
            ByPref = [bool]$S.Target.ByPref
            DisplayHz = $S.DisplayHz
            Format = $S.Target.Mode.Format; Kind = $S.Target.Mode.Kind
            W = $S.Target.Mode.W; H = $S.Target.Mode.H; MaxFps = $S.Target.Mode.MaxFps
        }
    }
    $recsArr = @(foreach ($r in $S.Recs) {
        [pscustomobject]@{
            Level = $r.Level; Text = $r.Text; Default = $r.Default
            ChangeType  = $(if ($r.Change) { $r.Change.Type } else { $null })
            ChangeValue = $(if ($r.Change) { $r.Change.Value } else { $null })
            ChangeLabel = $(if ($r.Change) { $r.Change.Label } else { $null })
        }
    })
    $modesArr = @(foreach ($m in $S.Modes) {
        [pscustomobject]@{
            Format = $m.Format; Kind = $m.Kind; W = $m.W; H = $m.H
            MinFps = $m.MinFps; MaxFps = $m.MaxFps; Color = $m.Color; Ranged = $m.Ranged
        }
    })
    $testsArr = @(foreach ($t in $S.Tests) {
        [pscustomobject]@{
            Format = $t.Mode.Format; W = $t.Mode.W; H = $t.Mode.H; Kind = $t.Mode.Kind
            ReqFps = $t.ReqFps; Status = $t.Status; MeasFps = $t.MeasFps
            Drops = $t.Drops; RtDrops = $t.RtDrops; Error = $t.Error
        }
    })
    $audioArr = @(foreach ($a in $S.AudioCaps) {
        [pscustomobject]@{
            MinCh = $a.MinCh; MinBits = $a.MinBits; MinRate = $a.MinRate
            MaxCh = $a.MaxCh; MaxBits = $a.MaxBits; MaxRate = $a.MaxRate
        }
    })
    $data = [pscustomobject]@{
        Version   = $script:ToolVersion
        Date      = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        Device    = $S.Dev
        AudioDev  = $S.AudioDev
        UsbId     = $S.UsbId
        UsbType   = (Get-UsbType $S.Modes $S.Dev ([string]$S.UsbLinkSpeed))
        UsbLinkSpeed = $S.UsbLinkSpeed
        UsbCapable3  = [bool]$S.UsbCapable3
        DisplayHz = [int]$S.DisplayHz
        Modes     = $modesArr
        Tests     = $testsArr
        AudioCaps = $audioArr
        Target    = $targetObj
        TenBit    = [bool]$S.Limits.TenBit
        HdrTag    = [bool]$S.Limits.HdrTag
        Recs      = $recsArr
        FpsPref   = $script:FpsPref
    }
    # Errors are not caught here: Do-Analyze reports a failed save to the user.
    [System.IO.File]::WriteAllText($script:JsonPath, ($data | ConvertTo-Json -Depth 10 -Compress), $script:Utf8NoBom)
}

function Find-LatestReport {
    $latest = Get-ChildItem -Path $script:ResultsDir -Filter 'CardCheck_*.txt' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($latest) { return $latest.FullName }
    return $null
}

function Load-ReportFile {
    if (Test-Path $script:JsonPath) {
        try { return Get-Content $script:JsonPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
    }
    return $null
}

function Format-RelativeDate([datetime]$dt) {
    $span = (Get-Date) - $dt
    if ($span.TotalMinutes -lt 1) { return (T 'AgoNow') }
    if ($span.TotalMinutes -lt 60) { return (TF 'AgoMin' ([int]$span.TotalMinutes)) }
    if ($span.TotalHours   -lt 24) { return (TF 'AgoHour' ([int]$span.TotalHours)) }
    return (TF 'AgoDays' ([int]$span.TotalDays))
}

# ============================================================
#  TABLE / ROW HELPERS (WPF)
# ============================================================
$script:FontMono = New-Object System.Windows.Media.FontFamily -ArgumentList 'Consolas'

function New-GL([string]$spec) {
    if ($spec -eq 'Auto') { return [System.Windows.GridLength]::Auto }
    if ($spec.EndsWith('*')) {
        $n = $spec.TrimEnd('*'); if ($n -eq '') { $n = '1' }
        return (New-Object System.Windows.GridLength -ArgumentList ([double]::Parse($n, $script:Inv)), ([System.Windows.GridUnitType]::Star))
    }
    return (New-Object System.Windows.GridLength -ArgumentList ([double]::Parse($spec, $script:Inv)))
}

function New-RowGrid($cols) {
    $g = New-Object System.Windows.Controls.Grid
    foreach ($c in $cols) {
        $cd = New-Object System.Windows.Controls.ColumnDefinition
        $cd.Width = (New-GL $c.W)
        if ($c.G) { $cd.SharedSizeGroup = [string]$c.G }
        [void]$g.ColumnDefinitions.Add($cd)
    }
    return $g
}

function New-Cell([string]$text, [int]$col, $fg, [bool]$center = $false) {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $text
    $tb.Foreground = $fg
    $tb.FontFamily = $script:FontMono
    $tb.FontSize = 12.5
    $tb.Margin = New-Object System.Windows.Thickness -ArgumentList 0, 0, 14, 0
    $tb.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
    $tb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    if ($center) { $tb.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center }
    [System.Windows.Controls.Grid]::SetColumn($tb, $col)
    return $tb
}

function New-HeadCell([int]$col, [bool]$center = $false) {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Foreground = $script:MUTED
    $tb.FontSize = 11.5
    $tb.FontWeight = [System.Windows.FontWeights]::SemiBold
    $tb.Margin = New-Object System.Windows.Thickness -ArgumentList 0, 0, 14, 4
    $tb.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
    if ($center) { $tb.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center }
    [System.Windows.Controls.Grid]::SetColumn($tb, $col)
    return $tb
}

$script:TopCols  = @(@{ W = 'Auto'; G = 't0' }, @{ W = 'Auto'; G = 't1' }, @{ W = 'Auto'; G = 't2' }, @{ W = 'Auto'; G = 't3' }, @{ W = '*' })
$script:ModeCols = @(@{ W = '1*' }, @{ W = '0.45*' }, @{ W = '1*' }, @{ W = '1*' }, @{ W = '1*' }, @{ W = '1*' }, @{ W = '1*' })
$script:RecCols  = @(@{ W = '34' }, @{ W = '250' }, @{ W = '*' })

# ============================================================
#  WINDOW (XAML)
# ============================================================
$cardTpl = @'
<Border Margin="__M__" CornerRadius="12" Background="#232328" BorderBrush="#2E2E35" BorderThickness="1" Padding="14,12,14,12">
  <StackPanel>
    <StackPanel Orientation="Horizontal">
      <Ellipse x:Name="__N__Dot" Width="9" Height="9" Fill="#8C94A8" VerticalAlignment="Center" Margin="0,0,8,0"/>
      <TextBlock x:Name="__N__Title" FontSize="10.5" FontWeight="SemiBold" Foreground="#8C94A8" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
    </StackPanel>
    <TextBlock x:Name="__N__Value" FontSize="20" FontWeight="SemiBold" Foreground="#E8EAF0" Margin="0,10,0,2" TextTrimming="CharacterEllipsis"/>
    <TextBlock x:Name="__N__Sub" FontSize="11" Foreground="#8C94A8" TextTrimming="CharacterEllipsis"/>
  </StackPanel>
</Border>
'@

$cardsXaml = ''
foreach ($spec in @(@('cDevice', '0,0,10,0'), @('cUsb', '0,0,10,0'), @('cBw', '0,0,10,0'), @('cResult', '0,0,0,0'))) {
    $cardsXaml += $cardTpl.Replace('__N__', $spec[0]).Replace('__M__', $spec[1])
}

$xamlMain = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="win" Title="Capture Card Check" Width="1010" Height="1000"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI Variable Text, Segoe UI, Yu Gothic UI, Meiryo UI" UseLayoutRounding="True">
  <Window.Resources>

    <Style x:Key="BtnBase" TargetType="Button">
      <Setter Property="Foreground" Value="#E8EAF0"/>
      <Setter Property="Background" Value="#232328"/>
      <Setter Property="BorderBrush" Value="#34343C"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="11">
              <Grid>
                <Border x:Name="hv" Background="#FFFFFF" Opacity="0" CornerRadius="10" IsHitTestVisible="False"/>
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="hv" Property="Opacity" Value="0.10"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="hv" Property="Opacity" Value="0.20"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="bd" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="BtnGhost" TargetType="Button">
      <Setter Property="Foreground" Value="#8C94A8"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#2A2A31"/>
                <Setter Property="Foreground" Value="#E8EAF0"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="bd" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="BtnGhostClose" TargetType="Button" BasedOn="{StaticResource BtnGhost}">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#C0392B"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="ToggleSwitch" TargetType="CheckBox">
      <Setter Property="Foreground" Value="#E8EAF0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" Background="Transparent">
              <Grid Width="40" Height="22" VerticalAlignment="Center">
                <Border x:Name="track" CornerRadius="11" Background="#232328" BorderBrush="#3F3F48" BorderThickness="1"/>
                <Ellipse x:Name="knob" Width="14" Height="14" Fill="#8C94A8" HorizontalAlignment="Left" Margin="4,0,0,0"/>
              </Grid>
              <ContentPresenter Margin="12,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="track" Property="Background" Value="#2F8FD6"/>
                <Setter TargetName="track" Property="BorderBrush" Value="#6CC3F2"/>
                <Setter TargetName="knob" Property="HorizontalAlignment" Value="Right"/>
                <Setter TargetName="knob" Property="Margin" Value="0,0,4,0"/>
                <Setter TargetName="knob" Property="Fill" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="DarkCheck" TargetType="CheckBox">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Background="Transparent">
              <Border x:Name="box" Width="18" Height="18" CornerRadius="5" Background="#232328" BorderBrush="#5A5A66" BorderThickness="1.5" HorizontalAlignment="Center" VerticalAlignment="Center">
                <Path x:Name="mark" Data="M3.5,9 L7.5,13 L14.5,5" Stroke="#0F0F14" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Visibility="Collapsed"/>
              </Border>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="box" Property="BorderBrush" Value="#78C8DC"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="Background" Value="#78C8DC"/>
                <Setter TargetName="box" Property="BorderBrush" Value="#78C8DC"/>
                <Setter TargetName="mark" Property="Visibility" Value="Visible"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="SegRadio" TargetType="RadioButton">
      <Setter Property="Foreground" Value="#E8EAF0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="bd" Background="#232328" BorderBrush="#34343C" BorderThickness="1" CornerRadius="8" Padding="12,3,12,3" Margin="0,0,6,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="bd" Property="BorderBrush" Value="#78C8DC"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#78C8DC"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#78C8DC"/>
                <Setter Property="Foreground" Value="#0F0F14"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="bd" Property="Opacity" Value="0.5"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="RowItem" TargetType="ListBoxItem">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Padding" Value="8,4,8,4"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="bd" Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}" CornerRadius="6" Margin="0,1,0,1">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="bd" Property="Background" Value="#202026"/></Trigger>
              <Trigger Property="IsSelected" Value="True"><Setter TargetName="bd" Property="Background" Value="#27414A"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="#E8EAF0"/>
      <Setter Property="Padding" Value="12,6,12,6"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBoxItem">
            <Border x:Name="bd" Background="Transparent" Padding="{TemplateBinding Padding}" CornerRadius="6" Margin="3,1,3,1">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="bd" Property="Background" Value="#2A2A31"/></Trigger>
              <Trigger Property="IsSelected" Value="True"><Setter TargetName="bd" Property="Background" Value="#203036"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="DarkCombo" TargetType="ComboBox">
      <Setter Property="Foreground" Value="#E8EAF0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <ToggleButton x:Name="tg" ClickMode="Press" Focusable="False"
                            IsChecked="{Binding Path=IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border Background="#232328" BorderBrush="#34343C" BorderThickness="1" CornerRadius="10">
                      <Path HorizontalAlignment="Right" Margin="0,0,14,0" VerticalAlignment="Center" Data="M0,0 L4.5,4.5 L9,0" Stroke="#8C94A8" StrokeThickness="1.7"/>
                    </Border>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <ContentPresenter IsHitTestVisible="False" Content="{TemplateBinding SelectionBoxItem}"
                                ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                                Margin="14,0,34,0" VerticalAlignment="Center" HorizontalAlignment="Left"/>
              <Popup x:Name="PART_Popup" IsOpen="{Binding Path=IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"
                     Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Slide">
                <Border MinWidth="{Binding Path=ActualWidth, RelativeSource={RelativeSource TemplatedParent}}" MaxHeight="280"
                        Background="#232328" BorderBrush="#34343C" BorderThickness="1" CornerRadius="10" Margin="0,4,0,0" Padding="0,4,0,4">
                  <ScrollViewer><StackPanel IsItemsHost="True"/></ScrollViewer>
                </Border>
              </Popup>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="10"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border Background="#44444E" CornerRadius="4" Margin="2,0,2,0"/>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

  </Window.Resources>

  <Grid>
    <Border CornerRadius="16" Background="#0A0A0C" BorderBrush="#2E2E35" BorderThickness="1">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="46"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>

        <!-- Title bar -->
        <Grid x:Name="titleBar" Grid.Row="0" Background="Transparent">
          <StackPanel Orientation="Horizontal" Margin="20,0,0,0" VerticalAlignment="Center">
          <Grid Width="18" Height="18" Margin="0,0,10,0">
            <Border x:Name="titleIconPlaceholder" CornerRadius="5">
              <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                  <GradientStop Color="#78C8DC" Offset="0"/>
                  <GradientStop Color="#8CD2AA" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
            </Border>
            <Image x:Name="titleIconImage" Stretch="Uniform" Visibility="Collapsed"/>
          </Grid>
            <TextBlock x:Name="lTitleBar" FontSize="12" FontWeight="SemiBold" Foreground="#8C94A8" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
            <Button x:Name="btnLang" Style="{StaticResource BtnGhost}" Width="46" Height="28" FontSize="11.5" FontWeight="SemiBold" Margin="0,0,6,0"/>
            <Button x:Name="btnMin" Style="{StaticResource BtnGhost}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE921;"/>
            <Button x:Name="btnX" Style="{StaticResource BtnGhostClose}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE8BB;"/>
          </StackPanel>
        </Grid>

        <!-- Content -->
        <Grid Grid.Row="1" Margin="28,2,28,18">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*" MinHeight="90"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*" MinHeight="80"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>

          <!-- 0: header -->
          <Grid Grid.Row="0">
            <StackPanel HorizontalAlignment="Left">
              <TextBlock x:Name="lAppTitle" FontSize="30" FontWeight="SemiBold">
                <TextBlock.Foreground>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                    <GradientStop Color="#78C8DC" Offset="0"/>
                    <GradientStop Color="#8CD2AA" Offset="1"/>
                  </LinearGradientBrush>
                </TextBlock.Foreground>
              </TextBlock>
              <TextBlock x:Name="lSub" FontSize="12.5" Foreground="#8C94A8" Margin="0,3,0,0" TextWrapping="Wrap"/>
            </StackPanel>
            <TextBlock x:Name="lLastCheck" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,10,0,0" FontSize="12" Foreground="#8C94A8"/>
          </Grid>

          <!-- 1: video device -->
          <Grid Grid.Row="1" Margin="0,16,0,0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="160"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="190"/>
            </Grid.ColumnDefinitions>
            <TextBlock x:Name="lVid" Grid.Column="0" FontWeight="SemiBold" Foreground="#E8EAF0" VerticalAlignment="Center"/>
            <ComboBox x:Name="cbVideo" Grid.Column="1" Style="{StaticResource DarkCombo}" Height="34"/>
            <Button x:Name="btnScan" Grid.Column="2" Style="{StaticResource BtnBase}" Width="150" Height="34" Margin="12,0,0,0" Background="#78C8DC" BorderBrush="#78C8DC" Foreground="#0F0F14"/>
            <TextBlock x:Name="lScan" Grid.Column="3" Margin="14,0,0,0" VerticalAlignment="Center" FontSize="12" Foreground="#8C94A8" TextTrimming="CharacterEllipsis"/>
          </Grid>

          <!-- 2: audio device -->
          <Grid Grid.Row="2" Margin="0,10,0,0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="160"/>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="190"/>
            </Grid.ColumnDefinitions>
            <TextBlock x:Name="lAud" Grid.Column="0" FontWeight="SemiBold" Foreground="#E8EAF0" VerticalAlignment="Center"/>
            <ComboBox x:Name="cbAudio" Grid.Column="1" Style="{StaticResource DarkCombo}" Height="34"/>
          </Grid>

          <!-- 3: options + analyze -->
          <Grid Grid.Row="3" Margin="0,16,0,0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="300"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" VerticalAlignment="Center">
              <StackPanel Orientation="Horizontal">
                <CheckBox x:Name="chkLive" Style="{StaticResource ToggleSwitch}" IsChecked="True" FontSize="12.5" VerticalAlignment="Center"/>
                <TextBlock x:Name="lSec" Margin="22,0,8,0" FontSize="12.5" Foreground="#8C94A8" VerticalAlignment="Center"/>
                <Button x:Name="btnSecMinus" Style="{StaticResource BtnGhost}" Width="26" Height="26" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE738;"/>
                <TextBlock x:Name="txtSec" Text="5" Width="28" TextAlignment="Center" FontSize="13" FontWeight="SemiBold" Foreground="#E8EAF0" VerticalAlignment="Center"/>
                <Button x:Name="btnSecPlus" Style="{StaticResource BtnGhost}" Width="26" Height="26" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE710;"/>
              </StackPanel>
              <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
                <CheckBox x:Name="chkTopTest" Style="{StaticResource ToggleSwitch}" IsChecked="True" FontSize="12.5" VerticalAlignment="Center"/>
                <CheckBox x:Name="chkExh" Style="{StaticResource ToggleSwitch}" IsChecked="False" FontSize="12.5" Margin="30,0,0,0" VerticalAlignment="Center"/>
              </StackPanel>
            </StackPanel>
            <Button x:Name="btnAnalyze" Grid.Column="1" Style="{StaticResource BtnBase}" Height="52" Foreground="#0F0F14" BorderBrush="#8CD2AA" FontSize="14" VerticalAlignment="Center">
              <Button.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                  <GradientStop Color="#A3E0BD" Offset="0"/>
                  <GradientStop Color="#7CC9A0" Offset="1"/>
                </LinearGradientBrush>
              </Button.Background>
              <StackPanel Orientation="Horizontal">
                <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE9D9;" FontSize="17" VerticalAlignment="Center" Margin="0,0,10,0"/>
                <TextBlock x:Name="txtAnalyze" VerticalAlignment="Center" FontWeight="Bold"/>
              </StackPanel>
            </Button>
          </Grid>

          <!-- 4: cards -->
          <UniformGrid Grid.Row="4" Columns="4" Margin="0,18,0,0">
__CARDS__
          </UniformGrid>

          <!-- 5: status + top resolutions -->
          <Grid Grid.Row="5" Margin="0,18,0,0" Height="200">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="0.9*"/>
              <ColumnDefinition Width="14"/>
              <ColumnDefinition Width="1.1*"/>
            </Grid.ColumnDefinitions>
            <Grid Grid.Column="0">
              <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
              </Grid.RowDefinitions>
              <TextBlock x:Name="lStatusTitle" Grid.Row="0" FontSize="11" FontWeight="Bold" Foreground="#78C8DC" Margin="2,0,0,8"/>
              <Border Grid.Row="1" Background="#16161A" BorderBrush="#232328" BorderThickness="1" CornerRadius="12" Padding="8,8,4,8">
                <RichTextBox x:Name="rtbStatus" Background="Transparent" BorderThickness="0" IsReadOnly="True" Foreground="#E8EAF0" FontSize="12.5" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                  <RichTextBox.Resources>
                    <Style TargetType="Paragraph"><Setter Property="Margin" Value="0,0,0,5"/></Style>
                  </RichTextBox.Resources>
                </RichTextBox>
              </Border>
            </Grid>
            <Grid Grid.Column="2">
              <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*"/>
                <RowDefinition Height="Auto"/>
              </Grid.RowDefinitions>
              <TextBlock x:Name="lTopResTitle" Grid.Row="0" FontSize="11" FontWeight="Bold" Foreground="#78C8DC" Margin="2,0,0,8"/>
              <Border Grid.Row="1" Background="#16161A" BorderBrush="#232328" BorderThickness="1" CornerRadius="12" Padding="6,6,4,6">
                <StackPanel Grid.IsSharedSizeScope="True">
                  <ContentControl x:Name="topHeaderHost" Margin="8,0,8,2"/>
                  <ListBox x:Name="lbTop" Background="Transparent" BorderThickness="0" SelectionMode="Single"
                           ScrollViewer.HorizontalScrollBarVisibility="Disabled" Height="104" ItemContainerStyle="{StaticResource RowItem}"/>
                </StackPanel>
              </Border>
              <Grid Grid.Row="2" Margin="0,8,0,0">
                <StackPanel x:Name="pnlFpsPref" Orientation="Horizontal" HorizontalAlignment="Left" VerticalAlignment="Center">
                  <TextBlock x:Name="lFpsPref" Text="FPS:" FontWeight="SemiBold" Foreground="#8C94A8" VerticalAlignment="Center" Margin="2,0,10,0"/>
                  <RadioButton x:Name="rbAuto" Style="{StaticResource SegRadio}" Tag="AUTO" IsChecked="True" FontSize="12"/>
                  <RadioButton x:Name="rb60" Style="{StaticResource SegRadio}" Tag="60" Content="60" FontSize="12"/>
                  <RadioButton x:Name="rb120" Style="{StaticResource SegRadio}" Tag="120" Content="120" FontSize="12"/>
                  <RadioButton x:Name="rb30" Style="{StaticResource SegRadio}" Tag="30" Content="30" FontSize="12"/>
                </StackPanel>
                <Button x:Name="btnApplyRes" Style="{StaticResource BtnBase}" HorizontalAlignment="Right" Height="30" Padding="14,0,14,0" MinWidth="170" Foreground="#78C8DC" FontSize="12" IsEnabled="False"/>
              </Grid>
            </Grid>
          </Grid>

          <!-- 6/7: supported modes -->
          <TextBlock x:Name="lModesTitle" Grid.Row="6" FontSize="11" FontWeight="Bold" Foreground="#78C8DC" Margin="2,16,0,8"/>
          <Border Grid.Row="7" Background="#16161A" BorderBrush="#232328" BorderThickness="1" CornerRadius="12" Padding="6,6,4,6">
            <DockPanel>
              <ContentControl x:Name="modesHeaderHost" DockPanel.Dock="Top" Margin="8,0,8,2"/>
              <ListBox x:Name="lbModes" Background="Transparent" BorderThickness="0" SelectionMode="Single"
                       ScrollViewer.HorizontalScrollBarVisibility="Disabled" ItemContainerStyle="{StaticResource RowItem}"/>
            </DockPanel>
          </Border>

          <!-- 8/9: suggested settings -->
          <TextBlock x:Name="lRecsTitle" Grid.Row="8" FontSize="11" FontWeight="Bold" Foreground="#78C8DC" Margin="2,16,0,8"/>
          <Border Grid.Row="9" Background="#16161A" BorderBrush="#232328" BorderThickness="1" CornerRadius="12" Padding="6,4,4,4">
            <ScrollViewer x:Name="svRecs" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
              <StackPanel x:Name="recsPanel"/>
            </ScrollViewer>
          </Border>

          <!-- 10: bottom buttons -->
          <Grid Grid.Row="10" Margin="0,14,0,0">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="Auto"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Button x:Name="btnOpenRep" Grid.Column="0" Style="{StaticResource BtnBase}" Height="40" Padding="18,0,18,0" MinWidth="200" IsEnabled="False"/>
            <Button x:Name="btnApply" Grid.Column="1" Style="{StaticResource BtnBase}" Height="40" Padding="18,0,18,0" MinWidth="270" Margin="10,0,0,0" Background="#F0B464" BorderBrush="#F0B464" Foreground="#0F0F14" IsEnabled="False"/>
            <Button x:Name="btnRestoreDefaults" Grid.Column="2" Style="{StaticResource BtnBase}" Height="40" Padding="18,0,18,0" MinWidth="200" Margin="10,0,0,0"/>
            <TextBlock x:Name="lApplyNote" Grid.Column="3" Margin="16,0,0,0" FontSize="12" Foreground="#8C94A8" VerticalAlignment="Center" TextWrapping="Wrap"/>
          </Grid>

          <!-- 11: progress + status -->
          <StackPanel Grid.Row="11" Margin="0,12,0,0">
            <ProgressBar x:Name="prog" Height="4" Minimum="0" Maximum="100" Value="0" Background="#232328" BorderThickness="0" Foreground="#8CD2AA"/>
            <TextBlock x:Name="lStatus" FontSize="12" Foreground="#8C94A8" Margin="2,8,0,0" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

$xaml = $xamlMain.Replace('__CARDS__', $cardsXaml)
try {
    $window = [System.Windows.Markup.XamlReader]::Parse($xaml)
} catch {
    [System.Windows.MessageBox]::Show(
        "XAML error:`r`n" + $_.Exception.Message,
        "CardCheck", 'OK', 'Error') | Out-Null
    exit 1
}

function Get-CardCtl([string]$prefix) {
    return @{
        Title = $window.FindName($prefix + 'Title')
        Dot   = $window.FindName($prefix + 'Dot')
        Value = $window.FindName($prefix + 'Value')
        Sub   = $window.FindName($prefix + 'Sub')
    }
}
$cDevice = Get-CardCtl 'cDevice'
$cUsb    = Get-CardCtl 'cUsb'
$cBw     = Get-CardCtl 'cBw'
$cResult = Get-CardCtl 'cResult'

foreach ($n in @('titleBar','titleIconPlaceholder','titleIconImage','lTitleBar','btnLang','btnMin','btnX','lAppTitle','lSub','lLastCheck','lVid','cbVideo','btnScan','lScan',
                 'lAud','cbAudio','chkLive','lSec','btnSecMinus','txtSec','btnSecPlus','chkTopTest','chkExh','btnAnalyze','txtAnalyze',
                 'lStatusTitle','rtbStatus','lTopResTitle','topHeaderHost','lbTop','pnlFpsPref','lFpsPref','rbAuto','rb60','rb120','rb30','btnApplyRes',
                 'lModesTitle','modesHeaderHost','lbModes','lRecsTitle','svRecs','recsPanel',
                 'btnOpenRep','btnApply','btnRestoreDefaults','lApplyNote','prog','lStatus')) {
    Set-Variable -Name $n -Value ($window.FindName($n)) -Scope Script
}

$appIcon = Get-AppIcon
if ($appIcon) {
    try { $window.Icon = $appIcon } catch {}              # taskbar / Alt-Tab
    $titleIconImage.Source = $appIcon                     # titlebar
    $titleIconImage.Visibility = [System.Windows.Visibility]::Visible
    $titleIconPlaceholder.Visibility = [System.Windows.Visibility]::Collapsed
}

# ============================================================
#  STATE
# ============================================================
$script:AltNames = @{}
$script:LastReportPath = $null
$script:ApplyList = @()        # parallel to the recommendation rows (same order, same count)
$script:RecChecks = New-Object System.Collections.ArrayList   # one CheckBox per recommendation row
$script:TopResCache = @()      # rows currently shown in the top-resolutions table
$script:TopCtx = $null         # modes/target/display Hz used to rebuild that table
$script:SuppressRecEvents = $false
$script:SuppressFpsEvents = $false
$script:HasResult = $false
$script:LoadedState = $null
$script:Seconds = 5
$script:Busy = $false
$script:StatusKey = $null
$script:StatusParams = @()
$script:ScanKey = $null
$script:ScanParams = @()
$script:ScanRaw = $null
$script:ScanColor = $null
$script:FpsRadios = @{ 'AUTO' = $rbAuto; '60' = $rb60; '120' = $rb120; '30' = $rb30 }

# ============================================================
#  STATUS LINE + SCAN LABEL (translatable: they remember the key)
# ============================================================
function Get-Translated([string]$key, $params) {
    if ($params -and @($params).Count -gt 0) { return (TF $key $params) }
    return (T $key)
}

# Raw status text (not translatable: exception messages)
function Set-Status([string]$text, $color) {
    $script:StatusKey = $null
    $script:StatusParams = @()
    $lStatus.Text = $text
    if ($color) { $lStatus.Foreground = $color } else { $lStatus.Foreground = $script:MUTED }
    Pump-Ui
}

function Set-StatusT([string]$key, $color, [object[]]$a) {
    $script:StatusKey = $key
    $script:StatusParams = $a
    $lStatus.Text = (Get-Translated $key $a)
    if ($color) { $lStatus.Foreground = $color } else { $lStatus.Foreground = $script:MUTED }
    Pump-Ui
}

function Refresh-Status {
    if ($script:StatusKey) { $lStatus.Text = (Get-Translated $script:StatusKey $script:StatusParams) }
}

function Set-ScanT([string]$key, $color, [object[]]$a) {
    $script:ScanKey = $key; $script:ScanParams = $a; $script:ScanRaw = $null; $script:ScanColor = $color
    $lScan.Text = (Get-Translated $key $a)
    $lScan.Foreground = $color
}

function Set-ScanRaw([string]$text, $color) {
    $script:ScanKey = $null; $script:ScanRaw = $text; $script:ScanColor = $color
    $lScan.Text = $text
    $lScan.Foreground = $color
}

function Refresh-Scan {
    if ($script:ScanKey) { $lScan.Text = (Get-Translated $script:ScanKey $script:ScanParams) }
}

# ============================================================
#  CARDS
# ============================================================
function Set-Card($card, [string]$value, $vColor, [string]$sub, $sColor, $barColor) {
    $card.Value.Text = $value
    $card.Value.Foreground = $vColor
    $card.Sub.Text = $sub
    $card.Sub.Foreground = $sColor
    $card.Dot.Fill = $barColor
    if ($sub) { $card.Sub.ToolTip = $sub } else { $card.Sub.ToolTip = $null }
}

function Reset-Cards {
    Set-Card $cDevice '-' $script:MUTED '' $script:MUTED $script:MUTED
    Set-Card $cUsb '-' $script:MUTED '' $script:MUTED $script:MUTED
    Set-Card $cBw '-' $script:MUTED '' $script:MUTED $script:MUTED
    Set-Card $cResult '-' $script:MUTED '' $script:MUTED $script:MUTED
}

# ============================================================
#  RICH TEXT LINES (status summary)
# ============================================================
function Add-RtbLine($rtb, [string]$icon, [string]$text, $color) {
    $code = 0xE946
    if ($icon -eq '[+]') { $code = 0xE73E }
    elseif ($icon -eq '[X]') { $code = 0xE711 }
    elseif ($icon -eq '[!]') { $code = 0xE7BA }
    $para = New-Object System.Windows.Documents.Paragraph
    $r1 = New-Object System.Windows.Documents.Run -ArgumentList (([string][char]$code) + "   ")
    $r1.FontFamily = New-Object System.Windows.Media.FontFamily -ArgumentList 'Segoe MDL2 Assets'
    $r1.Foreground = $color
    $r2 = New-Object System.Windows.Documents.Run -ArgumentList $text
    $r2.Foreground = $script:TEXT
    $para.Inlines.Add($r1)
    $para.Inlines.Add($r2)
    $rtb.Document.Blocks.Add($para)
}

function Show-Hint {
    $rtbStatus.Document.Blocks.Clear()
    $para = New-Object System.Windows.Documents.Paragraph
    $run = New-Object System.Windows.Documents.Run -ArgumentList (T 'Stats')
    $run.Foreground = $script:MUTED
    $para.Inlines.Add($run)
    $rtbStatus.Document.Blocks.Add($para)
}

function Update-StatusList($items) {
    $rtbStatus.Document.Blocks.Clear()
    foreach ($it in $items) { Add-RtbLine $rtbStatus ([string]$it.Icon) ([string]$it.Text) $it.Color }
    $rtbStatus.ScrollToHome()
}

# ============================================================
#  TABLE HEADERS
# ============================================================
$script:TopHead = @{}
$script:ModeHead = @{}
function Build-Headers {
    $g = New-RowGrid $script:TopCols
    $i = 0
    foreach ($n in @('Resolution', 'Fps', 'Format', 'Ratio', 'Comment')) {
        $c = New-HeadCell $i ($n -eq 'Fps' -or $n -eq 'Ratio')
        [void]$g.Children.Add($c)
        $script:TopHead[$n] = $c
        $i++
    }
    $topHeaderHost.Content = $g

    $g2 = New-RowGrid $script:ModeCols
    $i = 0
    foreach ($n in @('Resolution', 'Ratio', 'Raw', 'RawBW', 'Compressed', 'MjpegBW', 'Match')) {
        $c = New-HeadCell $i
        [void]$g2.Children.Add($c)
        $script:ModeHead[$n] = $c
        $i++
    }
    $modesHeaderHost.Content = $g2
}
Build-Headers

# ============================================================
#  RECOMMENDATIONS LIST (checkbox | bold action | detail)
# ============================================================
function Clear-Recs {
    $recsPanel.Children.Clear()
    $script:RecChecks.Clear()
    $script:ApplyList = @()
}

function Add-RecRow($r, [string]$shortAction, [string]$tip) {
    $g = New-RowGrid $script:RecCols

    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Style = $window.FindResource('DarkCheck')
    $cb.IsChecked = [bool]$r.Default
    $cb.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $cb.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Left
    $cb.Margin = New-Object System.Windows.Thickness -ArgumentList 6, 0, 0, 0
    [System.Windows.Controls.Grid]::SetColumn($cb, 0)
    [void]$g.Children.Add($cb)

    $ta = New-Object System.Windows.Controls.TextBlock
    $ta.Text = $shortAction
    $ta.Foreground = $script:ACCENT
    $ta.FontWeight = [System.Windows.FontWeights]::SemiBold
    $ta.FontSize = 12.5
    $ta.Margin = New-Object System.Windows.Thickness -ArgumentList 0, 0, 12, 0
    $ta.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
    $ta.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $ta.ToolTip = $tip
    [System.Windows.Controls.Grid]::SetColumn($ta, 1)
    [void]$g.Children.Add($ta)

    $td = New-Object System.Windows.Controls.TextBlock
    $td.Text = [string]$r.Text
    $td.Foreground = $script:TEXT
    $td.FontSize = 12.5
    $td.TextTrimming = [System.Windows.TextTrimming]::CharacterEllipsis
    $td.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
    $td.ToolTip = $tip
    [System.Windows.Controls.Grid]::SetColumn($td, 2)
    [void]$g.Children.Add($td)

    $row = New-Object System.Windows.Controls.Border
    $row.Padding = New-Object System.Windows.Thickness -ArgumentList 4, 6, 4, 6
    $row.BorderBrush = $script:CARD
    $row.BorderThickness = New-Object System.Windows.Thickness -ArgumentList 0, 0, 0, 1
    $row.Child = $g
    [void]$recsPanel.Children.Add($row)

    [void]$script:RecChecks.Add($cb)
    $cb.Add_Checked({ if (-not $script:SuppressRecEvents) { Update-ApplyButton } })
    $cb.Add_Unchecked({ if (-not $script:SuppressRecEvents) { Update-ApplyButton } })
}

# Enable/disable the Apply button based on whether at least one recommendation is checked
function Update-ApplyButton {
    if (-not $btnApply) { return }
    $any = $false
    if ($script:ApplyList.Count -gt 0) {
        foreach ($cb in $script:RecChecks) { if ([bool]$cb.IsChecked) { $any = $true; break } }
    }
    $btnApply.IsEnabled = $any
}

function Set-Busy([bool]$busy) {
    $script:Busy = $busy
    foreach ($c in @($btnScan, $btnAnalyze, $btnLang, $cbVideo, $cbAudio, $chkLive, $btnSecMinus, $btnSecPlus)) { $c.IsEnabled = (-not $busy) }
    $pnlFpsPref.IsEnabled = (-not $busy)
    $on = ((-not $busy) -and [bool]$chkLive.IsChecked)
    $chkTopTest.IsEnabled = $on
    $chkExh.IsEnabled = $on
    if ($busy) {
        $btnApply.IsEnabled = $false
        $btnApplyRes.IsEnabled = $false
        $btnRestoreDefaults.IsEnabled = $false
    } else {
        $btnRestoreDefaults.IsEnabled = $true
        $btnApplyRes.IsEnabled = ($lbTop.Items.Count -gt 0)
        Update-ApplyButton
    }
    Pump-Ui
}

# ============================================================
#  TEXTS
# ============================================================
function Apply-Lang {
    $appTitle = (T 'WindowTitle')
    $window.Title = 'MPV-SW-Capture: ' + $appTitle
    $lTitleBar.Text = $window.Title
    $lAppTitle.Text = $appTitle
    $lSub.Text = (T 'Subtitle')
    $btnLang.Content = $script:CurrentLang.ToUpper()
    $lVid.Text = (T 'VideoDevice')
    $lAud.Text = (T 'AudioDevice')
    $btnScan.Content = (T 'Scan')
    $chkLive.Content = (T 'LiveTest')
    $lSec.Text = (T 'Seconds')
    $chkTopTest.Content = (T 'TopTest')
    $chkExh.Content = (T 'Exhaustive')
    $txtAnalyze.Text = (T 'Analyze')
    $btnOpenRep.Content = (T 'ViewReport')
    $btnApply.Content = (T 'ApplyChanges')
    $btnRestoreDefaults.Content = (T 'RestoreDefaults')
    $lApplyNote.Text = (T 'ApplyNote')
    $lStatusTitle.Text = (T 'Status')
    $lTopResTitle.Text = (T 'TopRes')
    $btnApplyRes.Content = (T 'ApplyRes')
    $rbAuto.Content = (T 'FpsAuto')
    $script:TopHead['Resolution'].Text = (T 'ColRes')
    $script:TopHead['Fps'].Text = 'FPS'
    $script:TopHead['Format'].Text = (T 'ColFormat')
    $script:TopHead['Ratio'].Text = (T 'ColRatio')
    $script:TopHead['Comment'].Text = (T 'ColComment')
    $script:ModeHead['Resolution'].Text = (T 'ColResolution')
    $script:ModeHead['Ratio'].Text = (T 'ColRatio')
    $script:ModeHead['Raw'].Text = (T 'ColRaw')
    $script:ModeHead['RawBW'].Text = (T 'ColRawBw')
    $script:ModeHead['Compressed'].Text = (T 'Compressed')
    $script:ModeHead['MjpegBW'].Text = (T 'ColMjpegEst')
    $script:ModeHead['Match'].Text = ''
    $lModesTitle.Text = (T 'Modes')
    $lRecsTitle.Text = (T 'Suggestions')
    $cDevice.Title.Text = (T 'CardTitle')
    $cUsb.Title.Text = (T 'ConnTitle')
    $cBw.Title.Text = (T 'BwTitle')
    $cResult.Title.Text = (T 'ResultTitle')
    if (-not $script:HasResult) {
        Reset-Cards
        Show-Hint
        $lLastCheck.Text = ((T 'LastCheck').TrimEnd() + ' ' + (T 'Never'))
    }
    Refresh-Scan
    if ($script:StatusKey -or $lStatus.Text -ne "") { Refresh-Status } else { Set-StatusT 'Ready' $script:MUTED }
}

# ============================================================
#  RESULT -> UI
# ============================================================
function Update-CardsFromState($st, $tgt) {
    # Capture card
    if ($st.Device) {
        if (@($st.Modes).Count -gt 0) {
            Set-Card $cDevice ([string]$st.Device) $script:TEXT (T 'Detected') $script:SUCCESS $script:SUCCESS
        } else {
            Set-Card $cDevice ([string]$st.Device) $script:TEXT (T 'NoModes') $script:WARNING $script:WARNING
        }
    } else {
        Set-Card $cDevice '-' $script:MUTED (T 'NotAnalyzed') $script:MUTED $script:MUTED
    }

    # Connection
    $modesForUsb = @($st.Modes)
    if ($modesForUsb.Count -gt 0) {
        $usbLink = [string]$st.UsbLinkSpeed
        $usbType = if ($st.UsbType) { [string]$st.UsbType } else { Get-UsbType $modesForUsb $st.Device $usbLink }
        if ($usbType -match 'USB 3') {
            if ($usbLink -match 'SuperSpeed\+') { $sub = (T 'SuperSpeedPlus') }
            elseif ($usbLink) { $sub = (T 'SuperSpeed') }
            else { $sub = (T 'FullBw') }
            Set-Card $cUsb $usbType $script:SUCCESS $sub $script:SUCCESS $script:SUCCESS
        } elseif ($usbType -match 'USB 2') {
            if ($usbLink -and $st.UsbCapable3) { $sub = (T 'Usb3Cap') }
            elseif ($usbLink) { $sub = (T 'Usb2Link') }
            else { $sub = (T 'Capped') }
            Set-Card $cUsb $usbType $script:WARNING $sub $script:WARNING $script:WARNING
        } else {
            Set-Card $cUsb $usbType $script:MUTED (T 'UsbSpeedUnknown') $script:MUTED $script:MUTED
        }
    } else {
        Set-Card $cUsb '-' $script:MUTED '' $script:MUTED $script:MUTED
    }

    # Bandwidth
    if ($tgt) {
        $t = $tgt
        $tm = $tgt.Mode
        $needed = $null
        if ($tm.Kind -eq 'raw') {
            $bpp = Get-Bpp $tm.Format
            $needed = [math]::Round($tm.W * $tm.H * $bpp * [double]$t.Fps / 1000000.0)
        }
        if ($needed) { $bwText = "$needed MB/s" } else { $bwText = (T 'Compressed') }
        if ($t.FpsCapability -and $t.FpsCapability -ne $t.Fps) {
            $tgtFpsStr = "$($t.Fps) fps (max $($t.FpsCapability))"
        } else {
            $tgtFpsStr = "$($t.Fps) fps"
        }
        $bwSub = $t.Size + ' @ ' + $tgtFpsStr + ' - ' + $tm.Format
        Set-Card $cBw $bwText $script:ACCENT $bwSub $script:MUTED $script:ACCENT
    } else {
        Set-Card $cBw '-' $script:MUTED '' $script:MUTED $script:MUTED
    }

    # Last check (top right)
    if ($st.Date) {
        try {
            $dt = [datetime]::Parse($st.Date, $script:Inv)
            $lLastCheck.Text = ((T 'LastCheck').TrimEnd() + ' ' + (Format-RelativeDate $dt))
        } catch {
            $lLastCheck.Text = [string]$st.Date
        }
    } else {
        $lLastCheck.Text = ((T 'LastCheck').TrimEnd() + ' ' + (T 'Never'))
    }

    # Result
    $changeCount = $script:ApplyList.Count
    $fails = @($st.Tests | Where-Object { $_.Status -eq 'fail' }).Count
    $warns = @($st.Tests | Where-Object { $_.Status -eq 'warn' }).Count
    if (@($st.Modes).Count -eq 0) {
        Set-Card $cResult (T 'NoCard') $script:ERROR_C (T 'NoModes') $script:ERROR_C $script:ERROR_C
    } elseif ($fails -gt 0) {
        Set-Card $cResult (T 'Poor') $script:ERROR_C (T 'TestFailures') $script:ERROR_C $script:ERROR_C
    } elseif ($warns -gt 0) {
        Set-Card $cResult (T 'Fair') $script:WARNING (T 'SomeInstability') $script:WARNING $script:WARNING
    } elseif ($changeCount -gt 2) {
        Set-Card $cResult (T 'Good') $script:ACCENT (T 'SomeSuggestions') $script:MUTED $script:ACCENT
    } else {
        Set-Card $cResult (T 'Excellent') $script:SUCCESS (T 'AllGood') $script:SUCCESS $script:SUCCESS
    }
}

function Update-TopResTable {
    $lbTop.Items.Clear()
    $script:TopResCache = @()
    if ($script:TopCtx) {
        $script:TopResCache = @(Get-TopResolutions $script:TopCtx.Modes $script:TopCtx.Target $script:TopCtx.DisplayHz $script:FpsPref)
    }
    $auto = ($script:FpsPref -eq 'AUTO')
    foreach ($tr in $script:TopResCache) {
        $comment = Get-TopComment $tr $auto $script:TopCtx
        $isBest = ($tr.IsBest -and ($auto -or $tr.Factor -ge 0.99))
        $fg = $script:TEXT
        if ($isBest) { $fg = $script:ACCENT }
        $g = New-RowGrid $script:TopCols
        [void]$g.Children.Add((New-Cell ([string]$tr.Resolution) 0 $fg))
        [void]$g.Children.Add((New-Cell (Format-Fps $tr.Fps) 1 $fg $true))
        [void]$g.Children.Add((New-Cell ([string]$tr.Format) 2 $fg))
        [void]$g.Children.Add((New-Cell ([string]$tr.Ratio) 3 $fg $true))
        $cc = New-Cell ([string]$comment) 4 $fg
        $cc.ToolTip = [string]$comment
        [void]$g.Children.Add($cc)
        $item = New-Object System.Windows.Controls.ListBoxItem
        $item.Style = $window.FindResource('RowItem')
        $item.Content = $g
        if ($isBest) { $item.Background = $script:TARGETBG }
        [void]$lbTop.Items.Add($item)
    }
    if ($lbTop.Items.Count -gt 0) { $lbTop.SelectedIndex = 0 }
    $btnApplyRes.IsEnabled = ($lbTop.Items.Count -gt 0)
}

function Update-ModesTable($modes, $target) {
    $lbModes.Items.Clear()
    if (@($modes).Count -eq 0) { return }

    # Collapse per-format rows into one row per resolution, with best raw + best compressed
    $byRes = @{}
    foreach ($m in $modes) {
        $key = "$($m.W)x$($m.H)"
        if (-not $byRes.ContainsKey($key)) { $byRes[$key] = @{ W = $m.W; H = $m.H; Raw = $null; Comp = $null } }
        $e = $byRes[$key]
        if ($m.Kind -eq 'raw') {
            if (-not $e.Raw -or $m.MaxFps -gt $e.Raw.MaxFps) { $e.Raw = $m }
        } else {
            if (-not $e.Comp -or $m.MaxFps -gt $e.Comp.MaxFps) { $e.Comp = $m }
        }
    }
    $sorted = @($byRes.Values | Sort-Object @{Expression = { $_.W * $_.H }; Descending = $true })
    $targetItem = $null
    foreach ($e in $sorted) {
        if ($e.Raw) { $raw = "{0} fps - {1}" -f (Format-Fps $e.Raw.MaxFps), $e.Raw.Format } else { $raw = '-' }
        if ($e.Comp) { $comp = "{0} fps - {1}" -f (Format-Fps $e.Comp.MaxFps), $e.Comp.Format } else { $comp = '-' }

        $rawBwInt = $null
        $mjpegBwInt = $null
        if ($e.Raw) {
            $rawBwInt = [int](Get-MBps $e.Raw $e.Raw.MaxFps)
            $mjpegBwInt = [int]($rawBwInt / 10)
        }
        if ($rawBwInt) { $rawBwTxt = "$rawBwInt MB/s" } else { $rawBwTxt = '-' }
        if ($mjpegBwInt) { $mjpegBwTxt = "~$mjpegBwInt MB/s" } else { $mjpegBwTxt = '-' }

        $isTarget = ($target -and ("$($e.W)x$($e.H)" -eq $target.Size))
        if ($isTarget) { $match = ('[*] ' + (T 'Best')); $fg = $script:ACCENT } else { $match = ''; $fg = $script:TEXT }

        $g = New-RowGrid $script:ModeCols
        [void]$g.Children.Add((New-Cell "$($e.W)x$($e.H)" 0 $fg))
        [void]$g.Children.Add((New-Cell (Get-AspectRatio $e.W $e.H) 1 $fg))
        [void]$g.Children.Add((New-Cell $raw 2 $fg))
        [void]$g.Children.Add((New-Cell $rawBwTxt 3 $fg))
        [void]$g.Children.Add((New-Cell $comp 4 $fg))
        [void]$g.Children.Add((New-Cell $mjpegBwTxt 5 $fg))
        [void]$g.Children.Add((New-Cell $match 6 $fg))
        $item = New-Object System.Windows.Controls.ListBoxItem
        $item.Style = $window.FindResource('RowItem')
        $item.Content = $g
        if ($isTarget) { $item.Background = $script:TARGETBG; $targetItem = $item }
        [void]$lbModes.Items.Add($item)
    }
    if ($targetItem) {
        $lbModes.SelectedItem = $targetItem
        try { $lbModes.ScrollIntoView($targetItem) } catch {}
    }
}

function Update-FromState($st) {
    $script:LoadedState = $st

    # Rebuild recommendations from the saved state + current .bat so suggestions reflect reality
    $bat = Read-BatSettings
    $modesPseudo = @()
    foreach ($m in @($st.Modes)) {
        $modesPseudo += [pscustomobject]@{
            Format = $m.Format; Kind = $m.Kind; W = $m.W; H = $m.H
            MinFps = $m.MinFps; MaxFps = $m.MaxFps; Color = $m.Color; Ranged = $m.Ranged
        }
    }
    $testsPseudo = @()
    foreach ($t in @($st.Tests)) {
        $modeObj = [pscustomobject]@{ Format = $t.Format; W = $t.W; H = $t.H; Kind = $t.Kind }
        $testsPseudo += [pscustomobject]@{
            Mode = $modeObj
            ReqFps = $t.ReqFps; Status = $t.Status; MeasFps = $t.MeasFps
            Drops = $t.Drops; RtDrops = $t.RtDrops
        }
    }
    # Recompute the target from the saved modes/tests so Best + suggestions follow the FPS preference
    $displayHz = if ($st.DisplayHz) { [int]$st.DisplayHz } else { 0 }
    $targetPseudo = Select-Target $modesPseudo $testsPseudo $displayHz $script:FpsPref
    $S = @{
        Dev = $st.Device
        AudioDev = $st.AudioDev
        UsbId = $st.UsbId
        UsbLinkSpeed = $st.UsbLinkSpeed
        UsbCapable3 = [bool]$st.UsbCapable3
        DisplayHz = $displayHz
        Modes = $modesPseudo
        Tests = $testsPseudo
        AudioCaps = @($st.AudioCaps)
        Target = $targetPseudo
        Bat = $bat
        Limits = @{ TenBit = [bool]$st.TenBit; HdrTag = [bool]$st.HdrTag }
    }
    $recs = Build-Recommendations $S

    # Bulk-load recommendations without spamming Update-ApplyButton on every row insert
    $script:SuppressRecEvents = $true
    try {
        Clear-Recs
        foreach ($r in $recs) {
            if ($r -and $r.Change) {
                $script:ApplyList += $r
                # Compact bold-friendly action label: "FPS = 60", "Buffer = 48M", ...
                $shortAction = $r.Change.Label
                $shortAction = $shortAction -replace '^(Set|Configure|Configurar)\s+', ''
                $shortAction = $shortAction -replace '\s+to\s+', ' = '
                $shortAction = $shortAction -replace '\s+a\s+', ' = '
                $fullTip = ("[{0}] {1}`r`n`r`n{2}" -f $r.Level, $r.Change.Label, $r.Text)
                Add-RecRow $r ([string]$shortAction) $fullTip
            }
        }
    } finally {
        $script:SuppressRecEvents = $false
    }
    $btnRestoreDefaults.IsEnabled = $true
    Update-ApplyButton

    Update-CardsFromState $st $targetPseudo
    Update-StatusList (Build-StatusItems $S)
    Update-ModesTable $S.Modes $S.Target
    $usbForTop = if ($st.UsbType) { [string]$st.UsbType } else { Get-UsbType $S.Modes $S.Dev ([string]$st.UsbLinkSpeed) }
    $script:TopCtx = @{ Modes = $S.Modes; Target = $S.Target; DisplayHz = $displayHz; Tests = $S.Tests; Usb = $usbForTop; UsbLink = [string]$st.UsbLinkSpeed }
    Update-TopResTable

    $script:HasResult = $true
}

# ============================================================
#  SCAN
# ============================================================
function Scan-Devices {
    if (-not (Test-Path $script:FfplayPath)) {
        Set-StatusT 'ErrNoFfplay' $script:ERROR_C $script:RootDir
        return
    }
    Set-Busy $true
    Set-ScanT 'ScanningShort' $script:MUTED
    Set-StatusT 'Scanning' $script:MUTED
    try {
        $r = Invoke-Capture $script:FfplayPath '-hide_banner -list_devices true -f dshow -i dummy' 30
        $d = Parse-Devices $r.Output
        $script:AltNames = $d.Alt
        $cbVideo.Items.Clear(); $cbAudio.Items.Clear()
        foreach ($v in $d.Video) { [void]$cbVideo.Items.Add($v) }
        foreach ($a in $d.Audio) { [void]$cbAudio.Items.Add($a) }
        $bat = Read-BatSettings
        $iv = if ($bat.Video) { $cbVideo.Items.IndexOf($bat.Video) } else { -1 }
        $ia = if ($bat.Audio) { $cbAudio.Items.IndexOf($bat.Audio) } else { -1 }
        if ($cbVideo.Items.Count -gt 0) { $cbVideo.SelectedIndex = $(if ($iv -ge 0) { $iv } else { 0 }) }
        if ($cbAudio.Items.Count -gt 0) { $cbAudio.SelectedIndex = $(if ($ia -ge 0) { $ia } else { 0 }) }
        if ($d.Video.Count -eq 0 -and $d.Audio.Count -eq 0) {
            Set-ScanT 'NoDevicesShort' $script:ERROR_C
            Set-StatusT 'NoDevices' $script:ERROR_C
        } else {
            Set-ScanT 'DevCounts' $script:SUCCESS $d.Video.Count, $d.Audio.Count
            Set-StatusT 'ScanDone' $script:SUCCESS
        }
    } catch {
        Set-ScanRaw 'Error' $script:ERROR_C
        Set-Status $_.Exception.Message $script:ERROR_C
    } finally { Set-Busy $false }
}

# ============================================================
#  ANALYZE / APPLY / RESTORE
# ============================================================
function Do-Analyze {
    if ($cbVideo.SelectedIndex -lt 0) {
        Set-StatusT 'SelectDev' $script:ERROR_C
        return
    }
    $dev = [string]$cbVideo.SelectedItem
    $audioDev = if ($cbAudio.SelectedIndex -ge 0) { [string]$cbAudio.SelectedItem } else { $null }

    if ([bool]$chkLive.IsChecked) {
        $busyProcs = @(Get-Process -Name mpv, ffplay, ffmpeg -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID })
        if ($busyProcs.Count -gt 0) {
            $ans = [System.Windows.MessageBox]::Show(
                (T 'ConfirmTest'),
                "CardCheck", 'YesNo', 'Warning')
            if ($ans -ne 'Yes') { return }
        }
    }

    Set-Busy $true
    $btnOpenRep.IsEnabled = $false
    $script:SuppressRecEvents = $true
    Clear-Recs
    $script:ApplyList = @()
    $script:SuppressRecEvents = $false
    $prog.Value = 0
    try {
        Set-StatusT 'ReadingModes' $script:MUTED
        $rv = Invoke-Capture $script:FfplayPath ("-hide_banner -list_options true -f dshow -i `"video=$dev`"") 40
        $rawModes = @(Parse-VideoOptions $rv.Output)
        $prog.Value = 15

        $ra = $null; $audioCaps = @()
        if ($audioDev) {
            Set-StatusT 'ReadingAudio' $script:MUTED
            $ra = Invoke-Capture $script:FfplayPath ("-hide_banner -list_options true -f dshow -i `"audio=$audioDev`"") 30
            $audioCaps = @(Parse-AudioOptions $ra.Output)
        }
        $prog.Value = 25

        $modes = @(Get-EffectiveModes $rawModes)
        $limits = Get-Limits $modes

        # Merge in formats the driver lists but ffmpeg can't open as raw (P010, P210, ...).
        # Their presence still tells us the card has 10-bit / HDR capability.
        $extraFmts = Get-ExtraFormatsFromRaw $rv.Output
        if ($extraFmts.Count -gt 0) {
            foreach ($k in $extraFmts.Keys) {
                if ($k -match '^(p010|p016|p210|y210|y216|v210)$') { $limits.TenBit = $true }
                if ($extraFmts[$k] -match 'bt2020|smpte2084|arib|pq|hlg') { $limits.HdrTag = $true }
            }
            $extraStr = (($extraFmts.Keys | Sort-Object) -join ', ')
            if ($limits.Formats) { $limits.Formats += "; driver-only: $extraStr" } else { $limits.Formats = "driver-only: $extraStr" }
        }

        $bat = Read-BatSettings

        # Resolve VID/PID (alternative device name first, then a PnP name lookup)
        $vidHex = $null; $pidHex = $null; $usbId = $null
        if ($script:AltNames.ContainsKey($dev)) {
            $um = [regex]::Match($script:AltNames[$dev], 'vid_([0-9a-f]{4})&pid_([0-9a-f]{4})', 'IgnoreCase')
            if ($um.Success) { $vidHex = $um.Groups[1].Value.ToUpper(); $pidHex = $um.Groups[2].Value.ToUpper() }
        }
        if (-not $vidHex) {
            $ud = Get-UsbDeviceId $dev
            if ($ud) { $vidHex = $ud.Vid; $pidHex = $ud.ProdId }
        }
        if ($vidHex) {
            $vn = Get-VendorName $vidHex
            $usbId = "VID " + $vidHex + " / PID " + $pidHex + $(if ($vn) { " ($vn)" } else { "" })
        }

        # Real negotiated USB speed of the port (null when it cannot be read)
        Set-StatusT 'UsbLink' $script:MUTED
        $linkInfo = $null
        $script:LastUsbProbe = $null
        if ($vidHex) { $linkInfo = Get-UsbLinkInfo $vidHex $pidHex }
        $usbProbe = $script:LastUsbProbe
        $usbLinkName = if ($linkInfo) { [string]$linkInfo.Name } else { $null }
        $usbCap3 = if ($linkInfo) { [bool]$linkInfo.Capable3 } else { $false }

        # Display refresh rate (caps the recommended capture_fps to avoid judder)
        $disp = Get-DisplayRefreshRate
        $displayHz = [int]$disp.Current

        $tests = @()
        if (([bool]$chkLive.IsChecked) -and $modes.Count -gt 0) {
            $cands = @(Get-TestCandidates $modes 8)
            $extraMax = 0
            if (([bool]$chkTopTest.IsChecked) -or ([bool]$chkExh.IsChecked)) { $extraMax = 5 }
            # Exhaustive: every distinct mode (format x resolution) at its max fps (+60 and the FPS preference when offered)
            $exhList = @()
            if (([bool]$chkExh.IsChecked)) {
                $exhSeen = @{}
                $prefN = 0; if ($script:FpsPref -match '^\d+$') { $prefN = [int]$script:FpsPref }
                $tmpList = New-Object System.Collections.ArrayList
                foreach ($em in $modes) {
                    $fl = @([double]$em.MaxFps)
                    if ($em.MaxFps -gt 61 -and $em.MinFps -le 60) { $fl += 60.0 }
                    if ($prefN -gt 0 -and $prefN -ge ($em.MinFps - 0.6) -and $prefN -le ($em.MaxFps + 0.6)) { $fl += [double]$prefN }
                    foreach ($ef in $fl) {
                        $efs = Format-Fps $ef
                        $ek = "$($em.Format)|$($em.W)x$($em.H)|$efs"
                        if ($exhSeen.ContainsKey($ek)) { continue }
                        $exhSeen[$ek] = 1
                        [void]$tmpList.Add([pscustomobject]@{ Mode = $em; Fps = $efs; Prio = 5 })
                    }
                }
                $exhList = @($tmpList | Sort-Object @{Expression = { $_.Mode.W * $_.Mode.H }; Descending = $true }, @{Expression = { if ($_.Mode.Kind -eq 'raw') { 0 } else { 1 } } }, @{Expression = { [double]$_.Fps }; Descending = $true })
            }
            $totalSteps = [math]::Max(1, $cands.Count + $extraMax + $exhList.Count)
            $i = 0
            foreach ($c in $cands) {
                $i++
                $m = $c.Mode
                Set-StatusT 'TestProgress' $script:MUTED $i, $totalSteps, $m.Format, $m.W, $m.H, $c.Fps
                $tests += (Run-LiveTest $dev $c ($script:Seconds))
                $prog.Value = [int]([math]::Min(85, 25 + (60.0 * $i / $totalSteps)))
            }
            # Optional: also test the top rows of the recommended-resolutions table (skips modes already tested)
            if ($extraMax -gt 0) {
                $preTarget = Select-Target $modes $tests $displayHz $script:FpsPref
                $topRows = @(Get-TopResolutions $modes $preTarget $displayHz $script:FpsPref | Select-Object -First $extraMax)
                if ($topRows.Count -eq 0) { $topRows = @(Get-TopResolutions $modes $preTarget $displayHz 'AUTO' | Select-Object -First $extraMax) }
                foreach ($trw in $topRows) {
                    $m = @($modes | Where-Object { $_.Format -eq $trw.Format -and $_.W -eq $trw.W -and $_.H -eq $trw.H })[0]
                    if (-not $m) { continue }
                    $fpsStr = Format-Fps $trw.Fps
                    $dupes = @($tests | Where-Object { $_.Mode.Format -eq $m.Format -and $_.Mode.W -eq $m.W -and $_.Mode.H -eq $m.H -and [math]::Abs([double]$_.ReqFps - [double]$fpsStr) -lt 0.6 })
                    if ($dupes.Count -gt 0) { continue }
                    $i++
                    Set-StatusT 'TestTop' $script:MUTED $i, $totalSteps, $m.Format, $m.W, $m.H, $fpsStr
                    $tests += (Run-LiveTest $dev ([pscustomobject]@{ Mode = $m; Fps = $fpsStr; Prio = 0 }) ($script:Seconds))
                    $prog.Value = [int]([math]::Min(85, 25 + (60.0 * $i / $totalSteps)))
                }
            }
            # Exhaustive pass: everything not tested yet
            foreach ($xc in $exhList) {
                $xm = $xc.Mode
                $dupX = @($tests | Where-Object { $_.Mode.Format -eq $xm.Format -and $_.Mode.W -eq $xm.W -and $_.Mode.H -eq $xm.H -and [math]::Abs([double]$_.ReqFps - [double]$xc.Fps) -lt 0.6 })
                if ($dupX.Count -gt 0) { continue }
                $i++
                Set-StatusT 'TestAll' $script:MUTED $i, $totalSteps, $xm.Format, $xm.W, $xm.H, $xc.Fps
                $tests += (Run-LiveTest $dev $xc ($script:Seconds))
                $prog.Value = [int]([math]::Min(85, 25 + (60.0 * $i / $totalSteps)))
            }
        }
        # Cross-check: a raw mode that ran cleanly needs far more than USB 2 can carry, so the link cannot be USB 2
        if ($usbLinkName -and $usbLinkName -notmatch 'SuperSpeed') {
            $proof = @($tests | Where-Object { $_.Status -eq 'ok' -and $_.Mode.Kind -eq 'raw' -and (($_.Mode.W * $_.Mode.H * (Get-Bpp $_.Mode.Format) * [double]$_.ReqFps / 1000000.0) -gt 45) })
            if ($proof.Count -gt 0) {
                $usbLinkName = T 'UsbConfirmedLive'
                $usbCap3 = $true
                $usbProbe = $usbProbe + ' ' + (T 'UsbProbeOverride')
            }
        }
        $prog.Value = 88

        $S = @{
            Dev = $dev; AudioDev = $audioDev; UsbId = $usbId; Modes = $modes; Limits = $limits
            UsbLinkSpeed = $usbLinkName; UsbCapable3 = $usbCap3; UsbProbe = $usbProbe
            Bat = $bat; Tests = $tests; AudioCaps = $audioCaps
            DisplayHz = $displayHz
            RawVideo = $rv.Output; RawAudio = $(if ($ra) { $ra.Output } else { $null })
        }
        $S.Target = Select-Target $modes $tests $displayHz $script:FpsPref
        $S.Recs = Build-Recommendations $S
        $reportText = Build-Report $S

        # Persist as TXT (for notepad) and JSON (single source of truth for reloads)
        $safe = ($dev -replace '[^\w\-\.]+', '_').Trim('_'); if (-not $safe) { $safe = 'card' }
        New-Item -ItemType Directory -Path $script:ResultsDir -Force | Out-Null
        $path = Join-Path $script:ResultsDir ("CardCheck_" + $safe + ".txt")
        try {
            [System.IO.File]::WriteAllText($path, $reportText, $script:Utf8Bom)
            Save-ReportData $S
            $script:LastReportPath = $path
            $btnOpenRep.IsEnabled = $true
        } catch { $script:LastReportPath = $null }

        # Rebuild the UI from the freshly saved JSON so state is always consistent
        if ($script:LastReportPath) {
            $st = Load-ReportFile
            if ($st) { Update-FromState $st }
        }

        $prog.Value = 100

        if ($modes.Count -eq 0) {
            Set-StatusT 'StatusNoModesInUse' $script:ERROR_C
        } elseif ($script:LastReportPath) {
            $tgtMsg = if ($S.Target -and $S.Target.CappedByDisplay) {
                (TF 'DisplayCapped' $displayHz, $S.Target.FpsCapability)
            } else { "" }
            Set-Status ((TF 'AnalysisDone' (Split-Path $script:LastReportPath -Leaf)) + ' ' + $tgtMsg) $script:SUCCESS
        } else {
            Set-StatusT 'AnalysisDoneNoSave' $script:ERROR_C
        }
    } catch {
        Set-StatusT 'ErrorFmt' $script:ERROR_C $_.Exception.Message
    } finally {
        Set-Busy $false
    }
}

function Do-Apply {
    if (-not (Test-Path $script:BatPath)) { Set-StatusT 'ConfigNotFound' $script:ERROR_C; return }
    $sel = @()
    for ($i = 0; $i -lt $script:ApplyList.Count -and $i -lt $script:RecChecks.Count; $i++) {
        if ([bool]$script:RecChecks[$i].IsChecked) { $sel += $script:ApplyList[$i] }
    }
    if ($sel.Count -eq 0) { Set-StatusT 'NoChecks' $script:MUTED; return }
    $lines = ($sel | ForEach-Object { " - " + $_.Change.Label }) -join "`r`n"
    $ans = [System.Windows.MessageBox]::Show(
        ((T 'ApplyConfirmHead') + "`r`n`r`n" + $lines + "`r`n`r`n" + (T 'Continue')),
        "CardCheck", 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    Set-StatusT 'Applying' $script:MUTED
    try {
        $text = [System.IO.File]::ReadAllText($script:BatPath, [System.Text.Encoding]::UTF8)
        $failed = @()
        $batTouched = $false
        foreach ($s in $sel) {
            # The scaling mode lives in its own file (data\menu\msc_scale_mode.txt), not in the .bat
            if ($s.Change.Type -eq 'scalemode') {
                try { Write-ScaleMode ([string]$s.Change.Value) } catch { $failed += $s.Change.Label }
                continue
            }
            $new = Apply-BatChange $text $s.Change
            if ($null -eq $new) { $failed += $s.Change.Label } else { $text = $new; $batTouched = $true }
        }
        if ($batTouched) { [System.IO.File]::WriteAllText($script:BatPath, $text, $script:Utf8NoBom) }
        if ($failed.Count -gt 0) {
            Set-StatusT 'AppliedWarnings' $script:ERROR_C ($failed -join ', ')
        } else {
            Set-StatusT 'ApplyDone' $script:SUCCESS
        }
    } catch {
        Set-Status ((T 'ApplyFailed') + ' ' + $_.Exception.Message) $script:ERROR_C
    }
    Update-ApplyButton
}

function Do-ApplyRes {
    if (-not (Test-Path $script:BatPath)) { Set-StatusT 'ConfigNotFound' $script:ERROR_C; return }
    $idx = $lbTop.SelectedIndex
    if ($idx -lt 0) { return }
    if ($idx -lt 0 -or $idx -ge $script:TopResCache.Count) { return }
    $sel = $script:TopResCache[$idx]
    $fpsTxt = Format-Fps $sel.Fps

    $ans = [System.Windows.MessageBox]::Show(
        (TF 'ApplyResConfirm' $sel.Resolution, $fpsTxt, $sel.Format),
        "CardCheck", 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    Set-StatusT 'Applying' $script:MUTED

    try {
        $text = [System.IO.File]::ReadAllText($script:BatPath, [System.Text.Encoding]::UTF8)
        $pixVal = if ($sel.Kind -eq 'raw') { "pixel_format=$($sel.Format)" } else { "vcodec=$($sel.Format)" }
        $failed = @()
        foreach ($chg in @(@{ Type = 'size'; Value = $sel.Resolution }, @{ Type = 'fps'; Value = $fpsTxt }, @{ Type = 'pixfmt'; Value = $pixVal })) {
            $new = Apply-BatChange $text $chg
            if ($null -eq $new) { $failed += $chg.Type } else { $text = $new }
        }
        [System.IO.File]::WriteAllText($script:BatPath, $text, $script:Utf8NoBom)
        if ($failed.Count -gt 0) {
            Set-StatusT 'AppliedWarnings' $script:ERROR_C ($failed -join ', ')
        } else {
            Set-StatusT 'AppliedRes' $script:SUCCESS $sel.Resolution, $fpsTxt
        }
    } catch {
        Set-StatusT 'ErrApplyRes' $script:ERROR_C $_.Exception.Message
    }
}

function Do-RestoreDefaults {
    if (-not (Test-Path $script:BatPath)) { Set-StatusT 'ConfigNotFound' $script:ERROR_C; return }
    $ans = [System.Windows.MessageBox]::Show(
        (T 'RestoreConfirm'),
        "CardCheck", 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    try {
        $text = [System.IO.File]::ReadAllText($script:BatPath, [System.Text.Encoding]::UTF8)
        $defaults = @(
            @{ Type = 'size';      Value = '1920x1080' },
            @{ Type = 'fps';       Value = '' },
            @{ Type = 'pixfmt';    Value = '' },
            @{ Type = 'rtbuf';     Value = '24' },
            @{ Type = 'threads';   Value = '1' },
            @{ Type = 'vo';        Value = 'gpu-next' },
            @{ Type = 'gpuapi';    Value = 'd3d11' },
            @{ Type = 'hwdec';     Value = 'no' },
            @{ Type = 'demuxer';   Value = 'no' },
            @{ Type = 'swapchain'; Value = '1' }
        )
        foreach ($chg in $defaults) {
            $new = Apply-BatChange $text $chg
            if ($new) { $text = $new }
        }
        [System.IO.File]::WriteAllText($script:BatPath, $text, $script:Utf8NoBom)
        Set-StatusT 'Restored' $script:SUCCESS
    } catch {
        Set-StatusT 'ErrorFmt' $script:ERROR_C $_.Exception.Message
    }
}

# ============================================================
#  EVENTS
# ============================================================
$btnScan.Add_Click({ Scan-Devices })
$btnAnalyze.Add_Click({ Do-Analyze })
$btnApply.Add_Click({ Do-Apply })
$btnRestoreDefaults.Add_Click({ Do-RestoreDefaults })
$btnApplyRes.Add_Click({ Do-ApplyRes })
$btnSecMinus.Add_Click({ if ($script:Seconds -gt 3) { $script:Seconds--; $txtSec.Text = [string]$script:Seconds } })
$btnSecPlus.Add_Click({ if ($script:Seconds -lt 20) { $script:Seconds++; $txtSec.Text = [string]$script:Seconds } })
$chkLive.Add_Checked({ $chkTopTest.IsEnabled = $true; $chkExh.IsEnabled = $true })
$chkLive.Add_Unchecked({ $chkTopTest.IsEnabled = $false; $chkExh.IsEnabled = $false })
$lbTop.Add_SelectionChanged({
    if (-not $script:HasResult) { return }
    if ($script:Busy) { return }
    $btnApplyRes.IsEnabled = ($lbTop.SelectedIndex -ge 0)
})
foreach ($rb in $script:FpsRadios.Values) {
    $rb.Add_Checked({
        param($sender, $e)
        if ($script:SuppressFpsEvents) { return }
        $val = [string]$sender.Tag
        if ($script:FpsPref -eq $val) { return }
        $script:FpsPref = $val
        Save-FpsPref
        # Best mode, status and suggestions follow the preference too, not just the TOP table
        if ($script:LoadedState) { Update-FromState $script:LoadedState } else { Update-TopResTable }
    })
}
$btnOpenRep.Add_Click({
    if ($script:LastReportPath -and (Test-Path $script:LastReportPath)) {
        try { Start-Process notepad.exe -ArgumentList ('"' + $script:LastReportPath + '"') } catch {}
    }
})
$btnLang.Add_Click({
    $avail = @(Get-AvailableLanguages)
    if ($avail.Count -eq 0) { return }
    $cur = Get-CurrentLanguage
    $idx = [array]::IndexOf($avail, $cur)
    $next = $avail[($idx + 1) % $avail.Count]
    if (-not (Set-CurrentLanguage -Lang $next)) {
        Set-StatusT 'LanguageWriteFailed' $script:ERROR_C
        return
    }
    $script:CurrentLang = $next
    Load-LangDict $next
    Apply-Lang
    if ($script:LoadedState) { Update-FromState $script:LoadedState }
    Set-StatusT 'LanguageChanged' $script:SUCCESS
})
$btnMin.Add_Click({ $window.WindowState = 'Minimized' })
$btnX.Add_Click({ $window.Close() })
$titleBar.Add_MouseLeftButtonDown({ try { $window.DragMove() } catch {} })
$window.Add_Closing({ $script:Closing = $true })

# ============================================================
#  STARTUP
# ============================================================
$script:Started = $false
$window.Add_ContentRendered({
    if ($script:Started) { return }
    $script:Started = $true
    try {
        # Restore the last analysis so suggestions and stats persist across launches
        $st = Load-ReportFile
        $script:FpsPref = Get-SavedFpsPref $st
        $script:SuppressFpsEvents = $true
        $script:FpsRadios[$script:FpsPref].IsChecked = $true
        $script:SuppressFpsEvents = $false
        if ($st -and $st.Device) {
            $latest = Find-LatestReport
            if ($latest) { $script:LastReportPath = $latest; $btnOpenRep.IsEnabled = $true }
            Update-FromState $st
            if ($latest) { Set-StatusT 'LoadedPrevious' $script:SUCCESS (Split-Path $latest -Leaf) }
        }
        Scan-Devices
    } catch {
        [System.Windows.MessageBox]::Show(
            "Startup (rendered) error:`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace,
            "CardCheck", 'OK', 'Error') | Out-Null
    }
})

try {
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($window.Height -gt ($wa.Height - 10)) { $window.Height = [math]::Max(720, $wa.Height - 10) }
    if ($window.Width -gt ($wa.Width - 10)) { $window.Width = $wa.Width - 10 }
    $script:CurrentLang = Get-CurrentLanguage
    Load-LangDict $script:CurrentLang
    Apply-Lang
    [void]$window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show(
        "Startup error:`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace,
        "CardCheck", 'OK', 'Error') | Out-Null
    exit 1
}
