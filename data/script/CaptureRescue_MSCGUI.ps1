# CaptureRescue_MSCGUI.ps1 - By TyRaS-SW
# Capture Card Rescue for MPV-SW-Capture - frees a stuck capture card without rebooting
# Closes mpv/ffplay/ffmpeg, tests the card, restarts the USB device only if still locked
# PowerShell 5+ / Windows 10-11.  Run as Administrator for the USB restart
# Translations: EXTAPP_<lang>.dat (keys "01_")

param([switch]$NoElevate)

# ============================================================
#  ELEVATION (USB device restart needs administrator rights)
# ============================================================
$script:IsAdmin = $false
try {
    $script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {}
if ((-not $script:IsAdmin) -and (-not $NoElevate) -and $PSCommandPath) {
    try {
        $relaunch = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $PSCommandPath + '"'
        Start-Process -FilePath 'powershell.exe' -ArgumentList $relaunch -Verb RunAs -ErrorAction Stop
        exit
    } catch {
        # UAC refused: keep running without admin (closing programs still works, USB reset will not)
    }
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# ============================================================
#  APP MODEL ID
# ============================================================
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class CaptureRescueAppId {
    [DllImport("shell32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
    public static extern int SetCurrentProcessExplicitAppUserModelID(string AppID);
}
"@
try { [CaptureRescueAppId]::SetCurrentProcessExplicitAppUserModelID("TyRaS.MPVSWCapture.CaptureRescue") | Out-Null } catch {}

# ============================================================
#  ENCODINGS
# ============================================================
# DAT files are written without BOM.
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ============================================================
#  PATHS
# ============================================================
function Get-RootDir {
    $scriptDir = if ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
    if ((Split-Path $scriptDir -Leaf) -eq 'script' -and (Split-Path (Split-Path $scriptDir -Parent) -Leaf) -eq 'data') {
        return Split-Path -Parent (Split-Path -Parent $scriptDir)
    }
    return $scriptDir
}
$script:RootDir      = Get-RootDir
$script:DataDir      = Join-Path $script:RootDir "data"
$script:BatPath      = Join-Path $script:DataDir "MPV-SW-Capture.bat"
$script:FfplayPath   = Join-Path $script:RootDir "ffplay.exe"
$script:FfmpegPath   = $null
if (Test-Path (Join-Path $script:RootDir "ffmpeg.exe")) {
    $script:FfmpegPath = Join-Path $script:RootDir "ffmpeg.exe"
} else {
    try { $c = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue; if ($c) { $script:FfmpegPath = $c.Source } } catch {}
}

# ============================================================
#  LANGUAGE (same system as StreamMenu)
#    active language : data\lang\OSDLang.dat        (shared with the OSD / StreamMenu)
#    language list   : data\lang\language_list.dat
#    texts           : data\lang\EXTAPP_<lang>.dat  (key=value, UTF-8, falls back to "en")
#    This app uses keys prefixed "01_"; "shared_*" keys can be used for texts
#    that are common to several programs.
# ============================================================
$script:LangDir      = Join-Path $script:RootDir "data\lang"
$script:OSDLangFile  = Join-Path $script:LangDir "OSDLang.dat"
$script:LangListFile = Join-Path $script:LangDir "language_list.dat"
$script:LangPrefix   = "EXTAPP"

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
        $file = Join-Path $script:LangDir ($script:LangPrefix + "_" + $l + ".dat")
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
                if (-not $script:LangDict.ContainsKey($k)) { $script:LangDict[$k] = $v }
            }
        } catch { }
    }
}

# Resolve a translation key.
# Keys used by this app are stored as "01_<Key>"; "shared_<Key>" is also accepted for
# texts moved to the shared block. If nothing matches, the raw key is returned so the
# UI still shows something instead of an empty string.
function T {
    param([string]$Key)
    if ($script:LangDict.ContainsKey($Key)) { return $script:LangDict[$Key] }
    if ($Key -match '^\d\d_(.+)$') {
        $base = $Matches[1]
        foreach ($k in @("shared_$base", "SHARED_$base", $base)) {
            if ($script:LangDict.ContainsKey($k)) { return $script:LangDict[$k] }
        }
    }
    return $Key
}

# Translated text with {0} {1} placeholders
function TF([string]$Key, [object[]]$a) {
    $fmt = T $Key
    try { return [string]::Format($fmt, $a) } catch { return $fmt }
}

# ============================================================
#  BRUSHES, ICON AND UI PUMP (WPF)
# ============================================================
function New-Brush([string]$hex) {
    $b = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
    try { if ($b.CanFreeze) { $b.Freeze() } } catch {}
    return $b
}
$script:TEXT    = New-Brush '#E8EAF0'
$script:MUTED   = New-Brush '#8CAC9C'
$script:ACCENT  = New-Brush '#78C8DC'
$script:ACCENT3 = New-Brush '#F0B464'
$script:SUCCESS = New-Brush '#64C882'
$script:WARNING = New-Brush '#F0B464'
$script:ERROR_C = New-Brush '#EB6E6E'
$script:YELLOW    = New-Brush '#F5D04A'
$script:YELLOW_BG = New-Brush '#2B2710'
$script:RED       = New-Brush '#F07A7A'
$script:RED_BG    = New-Brush '#33161A'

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
    $p = Join-Path $script:RootDir "data\icon\capturerescuemsc.ico"
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try {
        $stream = [System.IO.File]::OpenRead($p)
        try {
            $decoder = New-Object System.Windows.Media.Imaging.IconBitmapDecoder (
                $stream,
                [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
                [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            )
            $frames = @($decoder.Frames)
            if ($frames.Count -eq 0) { return $null }
            $best = $frames | Sort-Object { [math]::Abs($_.PixelWidth - 32) } | Select-Object -First 1
            if ($best.CanFreeze) { $best.Freeze() }
            return $best
        } finally { $stream.Dispose() }
    } catch { return $null }
}

# ============================================================
#  UI-FRIENDLY HELPERS
# ============================================================
function Pause-Ui([int]$ms) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $ms) {
        Pump-Ui
        if ($script:Closing) { break }
        Start-Sleep -Milliseconds 25
    }
}

# Runs an executable, keeps the UI alive, never blocks forever (even if the child gets stuck).
function Invoke-Proc([string]$exe, [string]$arguments, [int]$timeoutSec) {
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
    $text = ""; $exit = $null; $timedOut = $false
    try {
        [void]$p.Start()
        $tOut = $p.StandardOutput.ReadToEndAsync()
        $tErr = $p.StandardError.ReadToEndAsync()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not ($p.HasExited -and $tOut.IsCompleted -and $tErr.IsCompleted)) {
            if ($sw.Elapsed.TotalSeconds -ge $timeoutSec) {
                $timedOut = $true
                try { $p.Kill() } catch {}
                break
            }
            Pump-Ui
            if ($script:Closing) { break }
            Start-Sleep -Milliseconds 25
        }
        try { [void]$p.WaitForExit(2000) } catch {}
        try { if ($p.HasExited) { $exit = $p.ExitCode } } catch {}
        # Only read the result when the stream finished: .Result would block forever on a stuck child
        try { if ($tOut.IsCompleted) { $text += $tOut.Result } } catch {}
        try { if ($tErr.IsCompleted) { $text += "`r`n" + $tErr.Result } } catch {}
    } catch {
        $text = "START ERROR: " + $_.Exception.Message
    } finally {
        try { if (-not $p.HasExited) { $p.Kill() } } catch {}
        try { $p.Dispose() } catch {}
    }
    return [pscustomobject]@{ Output = $text; ExitCode = $exit; TimedOut = $timedOut }
}

# ============================================================
#  CONFIG READER (only what the rescue needs from MPV-SW-Capture.bat)
# ============================================================
function Read-BatSettings {
    $r = @{ Exists = $false; Video = $null; Fps = $null; Size = $null; PixFmt = $null; VCodec = $null }
    if (-not (Test-Path $script:BatPath)) { return $r }
    $c = [System.IO.File]::ReadAllText($script:BatPath, [System.Text.Encoding]::UTF8)
    $r.Exists = $true
    function G([string]$pat) { $m = [regex]::Match($c, $pat, 'IgnoreCase,Multiline'); if ($m.Success) { return $m.Groups[1].Value } else { return $null } }
    $r.Video   = G '^\s*set\s+"video_device=([^"]*)"'
    $r.Fps     = G '^\s*set\s+"capture_fps=([^"]*)"'
    $r.Size    = G 'video_size=(\d+x\d+)'
    $r.PixFmt  = G 'pixel_format=([A-Za-z0-9_]+)'
    $r.VCodec  = G '[,"]vcodec=([A-Za-z0-9_]+)'
    return $r
}

# ============================================================
#  PROCESSES (mpv / ffplay / ffmpeg + the ffplay helper scripts)
# ============================================================
function Get-ProcInfo {
    $res = New-Object System.Collections.ArrayList
    $rootLow = $script:RootDir.TrimEnd('\').ToLower()
    # Errors propagate on purpose: callers report them instead of showing "no programs running" when the query fails
    $all = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='mpv.exe' OR Name='ffplay.exe' OR Name='ffmpeg.exe' OR Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction Stop)
    foreach ($w in $all) {
        $procId = [int]$w.ProcessId
        if ($procId -eq $PID) { continue }
        $name = ([string]$w.Name).ToLower()
        $path = [string]$w.ExecutablePath
        $cmd  = [string]$w.CommandLine
        $kind = $null; $inScope = $false; $disp = [string]$w.Name
        if ($name -eq 'mpv.exe') { $kind = 'mpv' }
        elseif ($name -eq 'ffplay.exe') { $kind = 'ffplay' }
        elseif ($name -eq 'ffmpeg.exe') { $kind = 'ffmpeg' }
        if ($kind) {
            if ($path) { $inScope = $path.ToLower().StartsWith($rootLow + '\') }
        } else {
            $hm = [regex]::Match($cmd, '(ffplayvol|ffplayboost|ffplay_watchdog)\.ps1', 'IgnoreCase')
            if (-not $hm.Success) { continue }
            $kind = 'helper'
            $disp = $hm.Value
            $inScope = $cmd.ToLower().Contains($rootLow)
        }
        $resp = $true
        if ($kind -eq 'mpv') {
            try { $resp = [System.Diagnostics.Process]::GetProcessById($procId).Responding } catch { $resp = $true }
        }
        [void]$res.Add([pscustomobject]@{
            Kind = $kind; DisplayName = $disp; Id = $procId; Path = $path; InScope = $inScope; Responding = $resp
        })
    }
    return $res.ToArray()
}

function Test-StillAlive($list) {
    $alive = New-Object System.Collections.ArrayList
    foreach ($x in $list) {
        $gone = $false
        try {
            $pp = [System.Diagnostics.Process]::GetProcessById([int]$x.Id)
            if ($pp.HasExited) { $gone = $true }
        } catch { $gone = $true }
        if (-not $gone) { [void]$alive.Add($x) }
    }
    return $alive.ToArray()
}

# Kills the given processes (whole tree) and returns the ones that refuse to die
function Stop-ProcList($list) {
    foreach ($x in $list) {
        try { & taskkill.exe /F /T /PID $x.Id 2>&1 | Out-Null } catch {}
        try { Stop-Process -Id $x.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $left = @(Test-StillAlive $list)
    while ($left.Count -gt 0 -and $sw.Elapsed.TotalSeconds -lt 6) {
        Pause-Ui 300
        $left = @(Test-StillAlive $left)
    }
    return $left
}

# Other programs that legitimately open capture devices (informational; never closed automatically)
function Get-OtherCaptureApps {
    $names = @('obs64', 'obs32', 'Streamlabs OBS', 'Streamlabs Desktop', 'WindowsCamera', 'AMCap', 'ManyCam', 'XSplit.Core', 'vlc', 'PotPlayerMini64')
    $found = New-Object System.Collections.ArrayList
    foreach ($n in $names) {
        if (Get-Process -Name $n -ErrorAction SilentlyContinue) { [void]$found.Add($n + '.exe') }
    }
    return $found.ToArray()
}

# ============================================================
#  CARD (PnP lookup, USB restart, open test)
# ============================================================
# Finds the capture card by the name that MPV-SW-Capture.bat uses (video_device),
# then the USB parent device (the one that must be restarted, not the MI_xx children).
function Find-Card {
    $r = [pscustomobject]@{ Name = $null; Found = $false; Vid = $null; ProdId = $null; Parents = @(); ChildStatus = $null; NonUsb = $false; Bus = $null; Error = $null }
    $bat = Read-BatSettings
    $r.Name = $bat.Video
    if (-not $bat.Video) { return $r }
    try {
        $clean = $bat.Video -replace '\s*\(.*\)\s*$', ''
        $present = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue)
        $dev = $present | Where-Object { $_.FriendlyName -like "*$clean*" -and $_.InstanceId -match 'VID_[0-9A-Fa-f]{4}&PID_[0-9A-Fa-f]{4}' } | Select-Object -First 1
        if ($dev -and ($dev.InstanceId -match 'VID_([0-9A-Fa-f]{4})&PID_([0-9A-Fa-f]{4})')) {
            $r.Found = $true
            $r.Vid = $Matches[1].ToUpper()
            $r.ProdId = $Matches[2].ToUpper()
            $r.ChildStatus = [string]$dev.Status
            $pat = 'USB\VID_' + $r.Vid + '&PID_' + $r.ProdId + '\*'
            $r.Parents = @($present | Where-Object { $_.InstanceId -like $pat })
            $r.Bus = 'USB'
        } else {
            # Not a USB device (PCI/PCIe capture card, etc.): same name lookup, but no VID/PID
            $dev2 = $present | Where-Object { $_.FriendlyName -like "*$clean*" } | Select-Object -First 1
            if ($dev2) {
                $r.NonUsb = $true
                $r.ChildStatus = [string]$dev2.Status
                $r.Bus = ([string]$dev2.InstanceId).Split('\')[0]
            }
        }
    } catch {
        $r.Error = $_.Exception.Message
    }
    return $r
}

function Reset-CardUsb($parents) {
    $okAll = $true
    $pn = Join-Path $env:SystemRoot 'System32\pnputil.exe'
    foreach ($d in $parents) {
        $id = [string]$d.InstanceId
        $ok = $false
        if (Test-Path $pn) {
            $r = Invoke-Proc $pn ('/restart-device "' + $id + '"') 45
            if (($null -ne $r.ExitCode) -and ($r.ExitCode -eq 0 -or $r.ExitCode -eq 3010)) { $ok = $true }
        }
        if (-not $ok) {
            # Fallback for Windows builds without "pnputil /restart-device"
            try {
                Disable-PnpDevice -InstanceId $id -Confirm:$false -ErrorAction Stop
                Pause-Ui 1500
                Enable-PnpDevice -InstanceId $id -Confirm:$false -ErrorAction Stop
                $ok = $true
            } catch {}
        }
        if (-not $ok) { $okAll = $false }
    }
    return $okAll
}

# Waits until Windows shows the card again with status OK, then lets the driver settle
function Wait-CardReady([int]$timeoutSec) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $card = $null
    while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
        Pause-Ui 700
        $card = Find-Card
        if ($card.Found -and $card.Parents.Count -gt 0) {
            $allOk = $true
            foreach ($d in $card.Parents) { if ([string]$d.Status -ne 'OK') { $allOk = $false } }
            if ($allOk -and ([string]$card.ChildStatus -eq 'OK')) { Pause-Ui 1500; return $card }
        }
    }
    return $card
}

# Opens the card briefly using the SAME dshow mode as MPV-SW-Capture.bat.
# State: free | busy | missing | noframes | error | noexe | nodev
function Test-CardOpen {
    $res = [pscustomobject]@{ State = 'error'; Detail = '' }
    $bat = Read-BatSettings
    $dev = $bat.Video
    if (-not $dev) { $res.State = 'nodev'; return $res }
    $exe = $null; $useFfmpeg = $false
    if ($script:FfmpegPath) { $exe = $script:FfmpegPath; $useFfmpeg = $true }
    elseif (Test-Path $script:FfplayPath) { $exe = $script:FfplayPath }
    if (-not $exe) { $res.State = 'noexe'; return $res }

    $opts = ''
    if ($bat.Size) { $opts += ' -video_size ' + $bat.Size }
    if ($bat.PixFmt) { $opts += ' -pixel_format ' + $bat.PixFmt } elseif ($bat.VCodec) { $opts += ' -vcodec ' + $bat.VCodec }
    if ($bat.Fps) { $opts += ' -framerate ' + $bat.Fps }
    $attempts = @($opts)
    if ($opts -ne '') { $attempts += '' }   # second try without a forced mode (tells "mode not accepted" from "card locked")

    $lastErr = ''
    foreach ($o in $attempts) {
        $src = '-f dshow' + $o + ' -rtbufsize 64M -i "video=' + $dev + '"'
        if ($useFfmpeg) {
            $a = '-hide_banner -loglevel info ' + $src + ' -frames:v 5 -an -f null -'
        } else {
            $a = '-hide_banner -loglevel info ' + $src + ' -nodisp -autoexit -t 2 -an'
        }
        $r = Invoke-Proc $exe $a 12
        $out = [string]$r.Output

        $opened = $false
        if ($useFfmpeg) {
            $fm = [regex]::Matches($out, 'frame=\s*(\d+)')
            if ($fm.Count -gt 0 -and [int]$fm[$fm.Count - 1].Groups[1].Value -gt 0) { $opened = $true }
        } else {
            $opened = (-not $r.TimedOut) -and (-not ($out -match 'Could not|I/O error|Error opening|Unknown error|Invalid argument|Immediate exit'))
        }
        if ($opened) { $res.State = 'free'; return $res }
        if ($out -match 'Could not run graph|already in use') { $res.State = 'busy'; return $res }
        if ($out -match 'Could not find video device|Could not enumerate') { $res.State = 'missing'; return $res }
        if ($r.TimedOut) { $res.State = 'noframes'; return $res }
        $el = ($out -split "`r?`n" | Where-Object { $_ -match 'Could not|rror|Cannot|cannot|denied|Invalid' } | Select-Object -First 1)
        if ($el) { $lastErr = $el.Trim() }
    }
    $res.State = 'error'
    $res.Detail = $lastErr
    return $res
}

# ============================================================
#  WINDOW (XAML)
# ============================================================
$cardTpl = @'
<Border Margin="__M__" CornerRadius="12" Background="#112A1F" BorderBrush="#1E4A37" BorderThickness="1" Padding="14,12,14,12">
  <StackPanel>
    <StackPanel Orientation="Horizontal">
      <Ellipse x:Name="__N__Dot" Width="9" Height="9" Fill="#8CAC9C" VerticalAlignment="Center" Margin="0,0,8,0"/>
      <TextBlock x:Name="__N__Title" FontSize="10.5" FontWeight="SemiBold" Foreground="#8CAC9C" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
    </StackPanel>
    <TextBlock x:Name="__N__Value" FontSize="20" FontWeight="SemiBold" Foreground="#E8EAF0" Margin="0,10,0,2" TextTrimming="CharacterEllipsis"/>
    <TextBlock x:Name="__N__Sub" FontSize="11" Foreground="#8CAC9C" TextTrimming="CharacterEllipsis"/>
  </StackPanel>
</Border>
'@

$cardsXaml = ''
foreach ($spec in @(@('cMpv', '0,0,10,0'), @('cFfplay', '0,0,10,0'), @('cFfmpeg', '0,0,10,0'), @('cCard', '0,0,0,0'))) {
    $cardsXaml += $cardTpl.Replace('__N__', $spec[0]).Replace('__M__', $spec[1])
}

$xamlMain = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="win" Title="Capture Rescue" Width="872" Height="772"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI Variable Text, Segoe UI, Yu Gothic UI, Meiryo UI" UseLayoutRounding="True">
  <Window.Resources>

    <Style x:Key="BtnPrimary" TargetType="Button">
      <Setter Property="Foreground" Value="#06150E"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="14">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="bd" Property="Opacity" Value="0.9"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="bd" Property="Opacity" Value="0.75"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="bd" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="BtnSecondary" TargetType="Button">
      <Setter Property="Foreground" Value="#E8EAF0"/>
      <Setter Property="Background" Value="#14382A"/>
      <Setter Property="BorderBrush" Value="#24614A"/>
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
      <Setter Property="Foreground" Value="#8CAC9C"/>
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
                <Setter TargetName="bd" Property="Background" Value="#18402F"/>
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
                <Border x:Name="track" CornerRadius="11" Background="#14382A" BorderBrush="#2F6B50" BorderThickness="1"/>
                <Ellipse x:Name="knob" Width="14" Height="14" Fill="#8CAC9C" HorizontalAlignment="Left" Margin="4,0,0,0"/>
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
                        <Border Background="#2F6B50" CornerRadius="4" Margin="2,0,2,0"/>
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
    <!-- No outer margin and no shadow: the window fills its whole rectangle (only the rounded corners are transparent) -->
    <Border CornerRadius="16" Background="#05140E" BorderBrush="#1E4A37" BorderThickness="1">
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
            <TextBlock x:Name="lTitleBar" FontSize="12" FontWeight="SemiBold" Foreground="#8CAC9C" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
            <Button x:Name="btnLang" Style="{StaticResource BtnGhost}" Width="46" Height="28" FontSize="11.5" FontWeight="SemiBold" Margin="0,0,6,0"/>
            <Button x:Name="btnMin" Style="{StaticResource BtnGhost}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE921;"/>
            <Button x:Name="btnX" Style="{StaticResource BtnGhostClose}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE8BB;"/>
          </StackPanel>
        </Grid>

        <!-- Content -->
        <Grid Grid.Row="1" Margin="28,4,28,22">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>

          <StackPanel Grid.Row="0">
            <TextBlock x:Name="lAppTitle" FontSize="32" FontWeight="SemiBold">
              <TextBlock.Foreground>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                  <GradientStop Color="#78C8DC" Offset="0"/>
                  <GradientStop Color="#8CD2AA" Offset="1"/>
                </LinearGradientBrush>
              </TextBlock.Foreground>
            </TextBlock>
            <TextBlock x:Name="lSub" FontSize="12.5" Foreground="#8CAC9C" Margin="0,4,0,0" TextWrapping="Wrap"/>
          </StackPanel>

          <Grid Grid.Row="1" Margin="0,20,0,0">
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <TextBlock x:Name="lVid" FontWeight="SemiBold" Foreground="#E8EAF0" Margin="0,0,10,0" VerticalAlignment="Center"/>
              <Border Background="#112A1F" BorderBrush="#1E4A37" BorderThickness="1" CornerRadius="8" Padding="10,4,10,4">
                <TextBlock x:Name="lVidName" Foreground="#E8EAF0" MaxWidth="320" TextTrimming="CharacterEllipsis"/>
              </Border>
            </StackPanel>
            <Border x:Name="badgeAdmin" HorizontalAlignment="Right" VerticalAlignment="Center" CornerRadius="11" Padding="12,4,12,4" BorderThickness="1" BorderBrush="#64C882" Background="#0F2E21">
              <TextBlock x:Name="lAdmin" FontSize="11.5" Foreground="#64C882"/>
            </Border>
          </Grid>

          <ProgressBar x:Name="progress" Grid.Row="2" Height="3" Margin="0,16,0,0" IsIndeterminate="True" Visibility="Hidden" Background="Transparent" BorderThickness="0" Foreground="#8CD2AA"/>

          <UniformGrid Grid.Row="3" Columns="4" Margin="0,12,0,0">
__CARDS__
          </UniformGrid>

          <Button x:Name="btnFix" Grid.Row="4" Style="{StaticResource BtnPrimary}" Height="64" Margin="0,18,0,0">
            <Button.Background>
              <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                <GradientStop Color="#9BE0B8" Offset="0"/>
                <GradientStop Color="#58B88D" Offset="1"/>
              </LinearGradientBrush>
            </Button.Background>
            <StackPanel Orientation="Horizontal">
              <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE895;" FontSize="20" VerticalAlignment="Center" Margin="0,0,12,0"/>
              <TextBlock x:Name="txtFix" FontSize="17" FontWeight="Bold" VerticalAlignment="Center"/>
            </StackPanel>
          </Button>

          <UniformGrid Grid.Row="5" Columns="3" Margin="0,12,0,0">
            <Button x:Name="btnCheck" Style="{StaticResource BtnSecondary}" Background="#123246" BorderBrush="#2F86B8" Height="42" Margin="0,0,10,0">
              <StackPanel Orientation="Horizontal">
                <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE946;" Foreground="#5CC0F0" FontSize="14" VerticalAlignment="Center" Margin="0,0,9,0"/>
                <TextBlock x:Name="txtCheck" FontSize="12" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
            <Button x:Name="btnClose" Style="{StaticResource BtnSecondary}" Background="#3A1C1F" BorderBrush="#A84A4F" Height="42" Margin="0,0,10,0">
              <StackPanel Orientation="Horizontal">
                <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE711;" Foreground="#F08080" FontSize="13" VerticalAlignment="Center" Margin="0,0,9,0"/>
                <TextBlock x:Name="txtClose" FontSize="12" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
            <Button x:Name="btnReset" Style="{StaticResource BtnSecondary}" Background="#3A2E12" BorderBrush="#B8892F" Height="42">
              <StackPanel Orientation="Horizontal">
                <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE7E8;" Foreground="#F5C25A" FontSize="14" VerticalAlignment="Center" Margin="0,0,9,0"/>
                <TextBlock x:Name="txtReset" FontSize="12" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>
          </UniformGrid>

          <CheckBox x:Name="chkAll" Grid.Row="6" Style="{StaticResource ToggleSwitch}" Margin="2,18,0,0" FontSize="12.5"/>

          <TextBlock x:Name="lLogTitle" Grid.Row="7" FontSize="11" FontWeight="Bold" Foreground="#78C8DC" Margin="2,20,0,8"/>

          <Border Grid.Row="8" Background="#0A1E16" BorderBrush="#153627" BorderThickness="1" CornerRadius="12" Padding="8,10,4,10">
            <RichTextBox x:Name="rtbLog" Background="Transparent" BorderThickness="0" IsReadOnly="True" Foreground="#E8EAF0" FontSize="13" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
              <RichTextBox.Resources>
                <Style TargetType="Paragraph">
                  <Setter Property="Margin" Value="0,0,0,7"/>
                </Style>
              </RichTextBox.Resources>
            </RichTextBox>
          </Border>

          <TextBlock x:Name="lStatus" Grid.Row="9" FontSize="12" Foreground="#8CAC9C" Margin="2,12,0,0"/>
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
        "CaptureRescue", 'OK', 'Error') | Out-Null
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
$cardMpv    = Get-CardCtl 'cMpv'
$cardFfplay = Get-CardCtl 'cFfplay'
$cardFfmpeg = Get-CardCtl 'cFfmpeg'
$cardCard   = Get-CardCtl 'cCard'

$titleBar   = $window.FindName('titleBar')
$btnLang    = $window.FindName('btnLang')
$btnMin     = $window.FindName('btnMin')
$btnX       = $window.FindName('btnX')
$lSub       = $window.FindName('lSub')
$lTitleBar  = $window.FindName('lTitleBar')
$lAppTitle  = $window.FindName('lAppTitle')
$lVid       = $window.FindName('lVid')
$lVidName   = $window.FindName('lVidName')
$badgeAdmin = $window.FindName('badgeAdmin')
$lAdmin     = $window.FindName('lAdmin')
$progress   = $window.FindName('progress')
$btnFix     = $window.FindName('btnFix')
$btnCheck   = $window.FindName('btnCheck')
$btnClose   = $window.FindName('btnClose')
$btnReset   = $window.FindName('btnReset')
$txtFix     = $window.FindName('txtFix')
$txtCheck   = $window.FindName('txtCheck')
$txtClose   = $window.FindName('txtClose')
$txtReset   = $window.FindName('txtReset')
$chkAll     = $window.FindName('chkAll')
$lLogTitle  = $window.FindName('lLogTitle')
$rtbLog     = $window.FindName('rtbLog')
$lStatus    = $window.FindName('lStatus')
$titleIconPlaceholder = $window.FindName('titleIconPlaceholder')
$titleIconImage       = $window.FindName('titleIconImage')

$appIcon = Get-AppIcon
if ($appIcon) {
    try { $window.Icon = $appIcon } catch {}              # taskbar / Alt-Tab
    $titleIconImage.Source = $appIcon                     # title bar
    $titleIconImage.Visibility = [System.Windows.Visibility]::Visible
    $titleIconPlaceholder.Visibility = [System.Windows.Visibility]::Collapsed
}

# ============================================================
#  STATE + UI UPDATERS
# ============================================================
$script:Busy = $false
$script:CardState = @{ State = 'unknown'; Detail = ''; Time = '' }

$script:LogEntries = New-Object System.Collections.ArrayList
$script:StatusKey = $null
$script:StatusParams = @()

# Translated text for a key (+ optional {0} {1} parameters)
function Get-Translated([string]$key, $params) {
    if ($params -and @($params).Count -gt 0) { return (TF $key $params) }
    return (T $key)
}

# Raw status text (not translatable: used for exception messages)
function Set-Status([string]$text, $color) {
    $script:StatusKey = $null
    $script:StatusParams = @()
    $lStatus.Text = $text
    if ($color) { $lStatus.Foreground = $color } else { $lStatus.Foreground = $script:MUTED }
    Pump-Ui
}

# Translatable status text: remembers the key so it follows a language change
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

function Clear-Log {
    $script:LogEntries.Clear()
    $rtbLog.Document.Blocks.Clear()
}

# Builds one log line (icon + text). Icon is one of [+] [X] [!] [*]
function Add-LogParagraph([string]$icon, [string]$text, $color) {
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
    $rtbLog.Document.Blocks.Add($para)
}

# Raw text line (not translatable: used for exception messages)
function Add-Log([string]$icon, [string]$text, $color) {
    [void]$script:LogEntries.Add([pscustomobject]@{ Icon = $icon; Key = $null; Params = @(); Text = $text; Color = $color })
    Add-LogParagraph $icon $text $color
    $rtbLog.ScrollToEnd()
    Pump-Ui
}

# Translatable line: remembers the key so it is re-translated when the language changes
function Add-LogT([string]$icon, [string]$key, $color, [object[]]$a) {
    [void]$script:LogEntries.Add([pscustomobject]@{ Icon = $icon; Key = $key; Params = $a; Text = $null; Color = $color })
    $text = Get-Translated $key $a
    Add-LogParagraph $icon $text $color
    $rtbLog.ScrollToEnd()
    Pump-Ui
}

# Re-renders every log line in the current language
function Refresh-Log {
    $rtbLog.Document.Blocks.Clear()
    foreach ($e in $script:LogEntries) {
        if ($e.Key) { $t = Get-Translated $e.Key $e.Params } else { $t = $e.Text }
        Add-LogParagraph $e.Icon $t $e.Color
    }
    $rtbLog.ScrollToEnd()
}

function Set-Busy([bool]$busy) {
    $script:Busy = $busy
    foreach ($c in @($btnFix, $btnCheck, $btnClose, $btnReset, $btnLang, $chkAll)) { $c.IsEnabled = (-not $busy) }
    if ($busy) { $progress.Visibility = 'Visible' } else { $progress.Visibility = 'Hidden' }
    Pump-Ui
}

function Set-CardView($card, [string]$value, [string]$sub, $color) {
    $card.Value.Text = $value
    $card.Sub.Text = $sub
    $card.Value.Foreground = $color
    $card.Dot.Fill = $color
}

function Set-ProcCard($card, [string]$kind, $procs) {
    $mine  = @($procs | Where-Object { $_.Kind -eq $kind -and $_.InScope })
    $other = @($procs | Where-Object { $_.Kind -eq $kind -and (-not $_.InScope) })
    $helpers = @()
    if ($kind -eq 'ffplay') { $helpers = @($procs | Where-Object { $_.Kind -eq 'helper' -and $_.InScope }) }
    $parts = New-Object System.Collections.ArrayList
    if ($mine.Count -gt 0) { [void]$parts.Add("PID " + (($mine | ForEach-Object { $_.Id }) -join ', ')) }
    if ($helpers.Count -gt 0) { [void]$parts.Add((TF '01_HelperScripts' $helpers.Count)) }
    if ($other.Count -gt 0) { [void]$parts.Add((TF '01_OtherFolderCount' $other.Count)) }
    $sub = ($parts.ToArray()) -join '  |  '

    if ($mine.Count -eq 0) {
        Set-CardView $card (T '01_StateClosed') $sub $script:SUCCESS
    } else {
        $bad = @($mine | Where-Object { -not $_.Responding })
        if ($bad.Count -gt 0) {
            Set-CardView $card (T '01_StateNotResponding') $sub $script:ERROR_C
        } else {
            Set-CardView $card (T '01_StateRunning') $sub $script:ACCENT3
        }
    }
}

function Show-ProcCards($procs) {
    Set-ProcCard $cardMpv 'mpv' $procs
    Set-ProcCard $cardFfplay 'ffplay' $procs
    Set-ProcCard $cardFfmpeg 'ffmpeg' $procs
}

# Refreshes the program cards; a failed process query goes to the status line instead of being hidden
function Update-ProcCards {
    try {
        $procs = @(Get-ProcInfo)
        Show-ProcCards $procs
    } catch {
        Set-Status $_.Exception.Message $script:ERROR_C
    }
}

function Update-CardCard {
    $s = $script:CardState
    $t = [string]$s.Time
    switch ([string]$s.State) {
        'free'     { Set-CardView $cardCard (T '01_CardFree') (TF '01_CardFreeSub' $t) $script:SUCCESS }
        'inuse'    { Set-CardView $cardCard (T '01_CardInUse') (T '01_CardInUseSub') $script:ACCENT3 }
        'busy'     { Set-CardView $cardCard (T '01_CardLocked') (T '01_CardLockedSub') $script:ERROR_C }
        'missing'  { Set-CardView $cardCard (T '01_CardNotFound') (T '01_CardNotFoundSub') $script:ERROR_C }
        'noframes' { Set-CardView $cardCard (T '01_CardNoVideo') (T '01_CardNoVideoSub') $script:WARNING }
        'error'    { Set-CardView $cardCard (T '01_CardTestError') ([string]$s.Detail) $script:WARNING }
        'noexe'    { Set-CardView $cardCard (T '01_CardCannotTest') (T '01_CardCannotTestSub') $script:WARNING }
        'nodev'    { Set-CardView $cardCard (T '01_CardNotSet') (T '01_CardNotSetSub') $script:WARNING }
        default    { Set-CardView $cardCard (T '01_CardNotChecked') (T '01_CardNotCheckedSub') $script:MUTED }
    }
}

function Set-CardState([string]$state, [string]$detail) {
    $script:CardState = @{ State = $state; Detail = $detail; Time = (Get-Date).ToString('HH:mm:ss') }
    Update-CardCard
}

function Update-HeaderInfo {
    $bat = Read-BatSettings
    if ($bat.Video) { $lVidName.Text = [string]$bat.Video } else { $lVidName.Text = (T '01_VideoDeviceNotSetShort') }
    if ($script:IsAdmin) {
        $lAdmin.Text = (T '01_AdminYes')
        $lAdmin.Foreground = $script:YELLOW
        $badgeAdmin.BorderBrush = $script:YELLOW
        $badgeAdmin.Background = $script:YELLOW_BG
    } else {
        $lAdmin.Text = (T '01_AdminNo')
        $lAdmin.Foreground = $script:RED
        $badgeAdmin.BorderBrush = $script:RED
        $badgeAdmin.Background = $script:RED_BG
    }
}

function Apply-Lang {
    $window.Title = (T '01_WindowTitle')
    $lTitleBar.Text = (T '01_WindowTitle')
    $lAppTitle.Text = (T '01_AppTitle')
    $lSub.Text = (T '01_Subtitle')
    $btnLang.Content = $script:CurrentLang.ToUpper()
    $lVid.Text = (T '01_CaptureCardLabel')
    $txtFix.Text = (T '01_BtnFix')
    $txtCheck.Text = (T '01_BtnCheck')
    $txtClose.Text = (T '01_BtnCloseProgs')
    $txtReset.Text = (T '01_BtnResetCard')
    $chkAll.Content = (T '01_ToggleAllFolders')
    $lLogTitle.Text = (T '01_ActivityTitle')
    $cardMpv.Title.Text = "MPV-SW-CAPTURE (mpv.exe)"
    $cardFfplay.Title.Text = "FFPLAY"
    $cardFfmpeg.Title.Text = "FFMPEG"
    $cardCard.Title.Text = (T '01_CardTitle')
    Update-HeaderInfo
    Update-ProcCards
    Update-CardCard
    Refresh-Log
    if ($script:StatusKey -or $lStatus.Text -ne "") { Refresh-Status } else { Set-StatusT '01_StatusReady' $script:MUTED }
}

# ============================================================
#  LOG REPORTERS
# ============================================================
function Get-Targets($procs) {
    return @($procs | Where-Object { $_.InScope -or ([bool]$chkAll.IsChecked) })
}

function Report-Procs($procs) {
    $any = $false
    foreach ($x in $procs) {
        if ($x.InScope -or ([bool]$chkAll.IsChecked)) {
            $any = $true
            if (-not $x.Responding) {
                Add-LogT '[X]' '01_ProcNotResponding' $script:ERROR_C $x.DisplayName, $x.Id
            } else {
                Add-LogT '[*]' '01_ProcRunning' $script:ACCENT3 $x.DisplayName, $x.Id
            }
        } else {
            Add-LogT '[*]' '01_ProcOtherFolder' $script:MUTED $x.DisplayName, $x.Id
        }
    }
    if (-not $any) { Add-LogT '[+]' '01_NoProgramsRunning' $script:SUCCESS }
}

function Report-Card($card) {
    if (-not $card.Name) {
        Add-LogT '[X]' '01_VideoDeviceNotSetBat' $script:ERROR_C
        return
    }
    if ($card.Error) { Add-Log '[!]' $card.Error $script:WARNING }
    if ($card.NonUsb) {
        Add-LogT '[!]' '01_CardNotUsb' $script:WARNING $card.Name, $card.Bus
        return
    }
    if (-not $card.Found) {
        Add-LogT '[X]' '01_CardNotDetected' $script:ERROR_C $card.Name
        return
    }
    Add-LogT '[+]' '01_CardDetected' $script:SUCCESS $card.Vid, $card.ProdId
    foreach ($d in $card.Parents) {
        if ([string]$d.Status -ne 'OK') {
            Add-LogT '[!]' '01_UsbStatus' $script:WARNING ([string]$d.Status)
        }
    }
}

function Report-Probe($state, [string]$detail) {
    switch ($state) {
        'free'     { Add-LogT '[+]' '01_ProbeFree' $script:SUCCESS }
        'busy'     { Add-LogT '[X]' '01_ProbeBusy' $script:ERROR_C }
        'missing'  { Add-LogT '[X]' '01_ProbeMissing' $script:ERROR_C }
        'noframes' { Add-LogT '[!]' '01_ProbeNoFrames' $script:WARNING }
        'noexe'    { Add-LogT '[!]' '01_ProbeNoExe' $script:WARNING }
        'nodev'    { Add-LogT '[X]' '01_VideoDeviceNotSetBat' $script:ERROR_C }
        default    { Add-LogT '[!]' '01_ProbeFailed' $script:WARNING $detail }
    }
}

# Closes every in-scope program; logs what happened; returns survivors (stuck processes)
function Close-Programs {
    $procs = @(Get-ProcInfo)
    foreach ($x in $procs) {
        if ((-not $x.InScope) -and (-not ([bool]$chkAll.IsChecked))) {
            Add-LogT '[*]' '01_ProcOtherFolder' $script:MUTED $x.DisplayName, $x.Id
        }
    }
    $targets = @(Get-Targets $procs)
    if ($targets.Count -eq 0) {
        Add-LogT '[+]' '01_NoProgramsToClose' $script:SUCCESS
        Update-ProcCards
        return @()
    }
    $order = @{ helper = 0; mpv = 1; ffplay = 2; ffmpeg = 3 }
    $targets = @($targets | Sort-Object { $order[$_.Kind] })
    foreach ($x in $targets) {
        Add-LogT '[*]' '01_ClosingProc' $script:ACCENT $x.DisplayName, $x.Id
    }
    $left = @(Stop-ProcList $targets)
    $closed = $targets.Count - $left.Count
    if ($closed -gt 0) { Add-LogT '[+]' '01_ProcsClosed' $script:SUCCESS $closed }
    foreach ($x in $left) {
        Add-LogT '[X]' '01_ProcStuck' $script:ERROR_C $x.DisplayName, $x.Id
    }
    Update-ProcCards
    return $left
}

# Restarts the USB device and waits for it. Returns $true when the card is back.
function Invoke-ResetFlow {
    $card = Find-Card
    if ($card.NonUsb) {
        Add-LogT '[!]' '01_NonUsbCannotRestart' $script:WARNING
        return $false
    }
    if (-not $script:IsAdmin) {
        Add-LogT '[X]' '01_NeedAdmin' $script:ERROR_C
        return $false
    }
    if ((-not $card.Found) -or ($card.Parents.Count -eq 0)) {
        Add-LogT '[!]' '01_CardScanning' $script:WARNING
        $pn = Join-Path $env:SystemRoot 'System32\pnputil.exe'
        if (Test-Path $pn) { [void](Invoke-Proc $pn '/scan-devices' 30) }
        $card = Wait-CardReady 15
        if ((-not $card) -or (-not $card.Found) -or ($card.Parents.Count -eq 0)) {
            Add-LogT '[X]' '01_CardStillNotDetected' $script:ERROR_C
            return $false
        }
        Add-LogT '[+]' '01_CardBackShort' $script:SUCCESS
        return $true
    }
    foreach ($d in $card.Parents) {
        Add-LogT '[*]' '01_RestartingUsb' $script:ACCENT ([string]$d.InstanceId)
    }
    $ok = Reset-CardUsb $card.Parents
    if (-not $ok) {
        Add-LogT '[X]' '01_UsbRestartRefused' $script:ERROR_C
        return $false
    }
    Add-LogT '[*]' '01_UsbRestartedWaiting' $script:ACCENT
    $back = Wait-CardReady 25
    if ($back -and $back.Found -and ([string]$back.ChildStatus -eq 'OK')) {
        Add-LogT '[+]' '01_CardBackOk' $script:SUCCESS
        return $true
    }
    Add-LogT '[!]' '01_CardNoOkInTime' $script:WARNING
    return $false
}

# ============================================================
#  ACTIONS
# ============================================================
function Do-Check {
    Set-Busy $true
    try {
        Clear-Log
        Set-StatusT '01_StatusChecking' $script:MUTED
        Update-HeaderInfo
        $procs = @(Get-ProcInfo)
        Show-ProcCards $procs
        Report-Procs $procs
        $card = Find-Card
        Report-Card $card
        $mine = @(Get-Targets $procs | Where-Object { $_.Kind -ne 'helper' })
        $stuckApp = @($mine | Where-Object { -not $_.Responding })

        if (-not $card.Name) {
            Set-CardState 'nodev' ''
        } elseif ($mine.Count -gt 0) {
            Set-CardState 'inuse' ''
            Add-LogT '[*]' '01_CardHeldByPrograms' $script:ACCENT3
        } else {
            Set-StatusT '01_StatusTestingCard' $script:MUTED
            $pr = Test-CardOpen
            Set-CardState $pr.State $pr.Detail
            Report-Probe $pr.State $pr.Detail
            if ($pr.State -eq 'free') {
                Add-LogT '[+]' '01_AllFine' $script:SUCCESS
            } elseif ($pr.State -eq 'busy' -or $pr.State -eq 'missing' -or $pr.State -eq 'noframes') {
                Add-LogT '[!]' '01_PressFixToFree' $script:WARNING
            }
        }
        if ($stuckApp.Count -gt 0) {
            Add-LogT '[!]' '01_ProgramNotResponding' $script:WARNING
        }
        Set-StatusT '01_StatusCheckFinished' $script:SUCCESS
    } catch {
        Add-Log '[X]' $_.Exception.Message $script:ERROR_C
        Set-Status $_.Exception.Message $script:ERROR_C
    } finally { Set-Busy $false }
}

function Do-Close {
    Set-Busy $true
    try {
        Clear-Log
        Set-StatusT '01_StatusClosingPrograms' $script:MUTED
        $left = @(Close-Programs)
        if ($left.Count -eq 0) {
            Add-LogT '[+]' '01_CloseDone' $script:SUCCESS
            Set-StatusT '01_StatusProgramsClosed' $script:SUCCESS
        } else {
            Add-LogT '[!]' '01_SomeStuckUseFix' $script:WARNING
            Set-StatusT '01_StatusSomeNotClosed' $script:WARNING
        }
        Set-CardState 'unknown' ''
    } catch {
        Add-Log '[X]' $_.Exception.Message $script:ERROR_C
        Set-Status $_.Exception.Message $script:ERROR_C
    } finally { Set-Busy $false }
}

function Do-Reset {
    Set-Busy $true
    try {
        Clear-Log
        Set-StatusT '01_StatusRestartingCard' $script:MUTED
        [void](Close-Programs)
        $ok = Invoke-ResetFlow
        if ($ok) {
            $pr = Test-CardOpen
            Set-CardState $pr.State $pr.Detail
            Report-Probe $pr.State $pr.Detail
            Set-StatusT '01_StatusCardRestarted' $script:SUCCESS
        } else {
            Set-StatusT '01_StatusCardNotRestarted' $script:ERROR_C
        }
    } catch {
        Add-Log '[X]' $_.Exception.Message $script:ERROR_C
        Set-Status $_.Exception.Message $script:ERROR_C
    } finally { Set-Busy $false }
}

function Do-Fix {
    Set-Busy $true
    try {
        Clear-Log
        Update-HeaderInfo

        # Step 1: close everything that can hold the card
        Set-StatusT '01_Step1Status' $script:MUTED
        Add-LogT '[*]' '01_Step1Log' $script:ACCENT
        $survivors = @(Close-Programs)

        # Step 2: does the card open now?
        Set-StatusT '01_Step2Status' $script:MUTED
        Add-LogT '[*]' '01_Step2Log' $script:ACCENT
        Pause-Ui 800
        $card = Find-Card
        Report-Card $card
        $pr = Test-CardOpen
        Set-CardState $pr.State $pr.Detail
        Report-Probe $pr.State $pr.Detail

        if ($pr.State -eq 'nodev') {
            Set-StatusT '01_StatusNotConfigured' $script:ERROR_C
            return
        }

        $needReset = ($survivors.Count -gt 0) -or ($pr.State -eq 'busy') -or ($pr.State -eq 'missing') -or ($pr.State -eq 'noframes')

        # Step 3: restart the USB device only when it is still locked
        if ($needReset) {
            # A legitimate app (OBS, Camera...) may own the card: do not kill its capture automatically
            if ($survivors.Count -eq 0) {
                $others = @(Get-OtherCaptureApps)
                if ($others.Count -gt 0) {
                    Add-LogT '[!]' '01_OtherAppsHolding' $script:WARNING ($others -join ', ')
                    Set-StatusT '01_StatusOtherApp' $script:WARNING
                    return
                }
            }
            Set-StatusT '01_Step3Status' $script:MUTED
            Add-LogT '[*]' '01_Step3Log' $script:ACCENT
            [void](Invoke-ResetFlow)
            if ($survivors.Count -gt 0) {
                $still = @(Test-StillAlive $survivors)
                if ($still.Count -eq 0) {
                    Add-LogT '[+]' '01_StuckGone' $script:SUCCESS
                } else {
                    foreach ($x in $still) {
                        Add-LogT '[X]' '01_ProcStillThere' $script:ERROR_C $x.DisplayName, $x.Id
                    }
                }
            }
            Update-ProcCards
        } else {
            Add-LogT '[+]' '01_Step3NoRestart' $script:SUCCESS
        }

        # Step 4: final verification
        Set-StatusT '01_Step4Status' $script:MUTED
        if ($needReset) {
            Add-LogT '[*]' '01_Step4Log' $script:ACCENT
            Pause-Ui 800
            $pr = Test-CardOpen
            Set-CardState $pr.State $pr.Detail
            Report-Probe $pr.State $pr.Detail
        } else {
            Add-LogT '[+]' '01_Step4Already' $script:SUCCESS
        }

        if ($pr.State -eq 'free' -or $pr.State -eq 'error' -or $pr.State -eq 'noexe') {
            if ($pr.State -eq 'free') {
                Add-LogT '[+]' '01_DoneFreeLog' $script:SUCCESS
                Set-StatusT '01_DoneFreeStatus' $script:SUCCESS
            } else {
                Add-LogT '[!]' '01_CardAnsweredUnverified' $script:WARNING
                Set-StatusT '01_StatusWarnings' $script:WARNING
            }
        } else {
            if ($card.NonUsb) {
                Add-LogT '[X]' '01_FailNonUsb' $script:ERROR_C
            } else {
                Add-LogT '[X]' '01_FailUsb' $script:ERROR_C
            }
            Set-StatusT '01_StatusStillLocked' $script:ERROR_C
        }
    } catch {
        Add-Log '[X]' $_.Exception.Message $script:ERROR_C
        Set-Status $_.Exception.Message $script:ERROR_C
    } finally { Set-Busy $false }
}

# ============================================================
#  EVENTS
# ============================================================
$btnFix.Add_Click({ Do-Fix })
$btnCheck.Add_Click({ Do-Check })
$btnClose.Add_Click({ Do-Close })
$btnReset.Add_Click({ Do-Reset })
$btnLang.Add_Click({
    $avail = @(Get-AvailableLanguages)
    if ($avail.Count -eq 0) { return }
    $cur = Get-CurrentLanguage
    $idx = [array]::IndexOf($avail, $cur)
    $next = $avail[($idx + 1) % $avail.Count]
    if (-not (Set-CurrentLanguage -Lang $next)) {
        Set-StatusT '01_LanguageWriteFailed' $script:ERROR_C
        return
    }
    $script:CurrentLang = $next
    Load-LangDict $next
    Apply-Lang
    Set-StatusT 'shared_LanguageChanged' $script:SUCCESS
})
$btnMin.Add_Click({ $window.WindowState = 'Minimized' })
$btnX.Add_Click({ $window.Close() })
$titleBar.Add_MouseLeftButtonDown({ try { $window.DragMove() } catch {} })
$chkAll.Add_Checked({ if (-not $script:Busy) { Update-ProcCards } })
$chkAll.Add_Unchecked({ if (-not $script:Busy) { Update-ProcCards } })

# Light refresh of the program cards (no device access, safe to run often)
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(3)
$timer.Add_Tick({
    if ($script:Busy) { return }
    Update-ProcCards
})
$window.Add_Closing({ $script:Closing = $true; try { $timer.Stop() } catch {} })

# ============================================================
#  STARTUP
# ============================================================
$script:Started = $false
$window.Add_ContentRendered({
    if ($script:Started) { return }
    $script:Started = $true
    try {
        $timer.Start()
        if (-not $script:IsAdmin) {
            Add-LogT '[!]' '01_NotAdminStartup' $script:WARNING
        }
        Do-Check
    } catch {
        [System.Windows.MessageBox]::Show(
            "Startup (rendered) error:`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace,
            "CaptureRescue", 'OK', 'Error') | Out-Null
    }
})

try {
    Clear-Log
    $script:CurrentLang = Get-CurrentLanguage
    Load-LangDict $script:CurrentLang
    Apply-Lang
    [void]$window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show(
        "Startup error:`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace,
        "CaptureRescue", 'OK', 'Error') | Out-Null
    exit 1
}