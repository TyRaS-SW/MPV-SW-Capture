# Video_MSCGUI.ps1 - By TyRaS-SW
# Video Options Manager for MPV-SW-Capture. Edits:
#   - the mpv launch line and capture_fps in data\MPV-SW-Capture.bat
#   - the scaling mode (CPU / GPU) in data\menu\msc_scale_mode.txt
# Custom presets: tools\user\user-video_options.json
# PowerShell 5+ / Windows 10-11. Translations: EXTAPP_<lang>.dat (keys "04_")

# WPF needs an STA thread: relaunch in STA if the host started us in MTA
$script:StaError = $null
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    if ($PSCommandPath) {
        try {
            $relaunch = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $PSCommandPath + '"'
            Start-Process -FilePath 'powershell.exe' -ArgumentList $relaunch -ErrorAction Stop
            exit
        } catch {
            $script:StaError = $_.Exception.Message
        }
    } else {
        $script:StaError = 'The script path is unknown.'
    }
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# WPF cannot run outside an STA thread: say why instead of failing later with an obscure error
if ($script:StaError) {
    [System.Windows.MessageBox]::Show(
        "Could not restart in STA mode (required by WPF):`r`n" + $script:StaError,
        "Video Options", 'OK', 'Error') | Out-Null
    exit 1
}

# ============================================================
#  APP MODEL ID (taskbar icon grouping)
# ============================================================
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class VideoManagerAppId {
    [DllImport("shell32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
    public static extern int SetCurrentProcessExplicitAppUserModelID(string AppID);
}
"@
try { [VideoManagerAppId]::SetCurrentProcessExplicitAppUserModelID("TyRaS.MPVSWCapture.VideoManager") | Out-Null } catch {}

# ============================================================
#  ENCODINGS
# ============================================================
# Every file is written without BOM.
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ============================================================
#  PATHS
# ============================================================
function Get-ScriptDir {
    if ($PSCommandPath) { return (Split-Path -Parent $PSCommandPath) }
    return (Get-Location).Path
}

function Get-RootDir {
    $scriptDir = Get-ScriptDir
    if ((Split-Path $scriptDir -Leaf) -eq 'script' -and (Split-Path (Split-Path $scriptDir -Parent) -Leaf) -eq 'data') {
        return Split-Path -Parent (Split-Path -Parent $scriptDir)
    }
    if ((Split-Path $scriptDir -Leaf) -eq 'tools') {
        return Split-Path -Parent $scriptDir
    }
    return $scriptDir
}

$script:RootDir      = Get-RootDir
$script:DataDir      = Join-Path $script:RootDir "data"
$script:UserDir      = Join-Path $script:RootDir "tools\user"
$script:BatPath      = Join-Path $script:DataDir "MPV-SW-Capture.bat"
$script:JsonPath     = Join-Path $script:UserDir "user-video_options.json"
$script:ScaleModeTxt = Join-Path $script:DataDir "menu\msc_scale_mode.txt"

# ============================================================
#  LANGUAGE (same system as CaptureRescue / StreamMenu)
#    active language : data\lang\OSDLang.dat        (shared with the OSD / StreamMenu)
#    language list   : data\lang\language_list.dat
#    texts           : data\lang\EXTAPP_<lang>.dat  (key=value, UTF-8, falls back to "en")
#    This app uses keys prefixed "04_"; "shared_*" keys can be used for texts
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
        if (-not (Test-Path $script:LangDir)) { New-Item -ItemType Directory -Path $script:LangDir -Force | Out-Null }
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
# Keys used by this app are stored as "04_<Key>"; "shared_<Key>" is also accepted for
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
$script:SURFACE = New-Brush '#444448'
$script:BORDER  = New-Brush '#5E5E66'
$script:TEXT    = New-Brush '#EEEEF0'
$script:MUTED   = New-Brush '#C6C6CC'
$script:ACCENT2 = New-Brush '#48DB9B'
$script:ACCENT3 = New-Brush '#F1A630'
$script:SUCCESS = $script:ACCENT2
$script:WARNING = $script:ACCENT3
$script:ERROR_C = New-Brush '#F07A7A'

# WPF equivalent of DoEvents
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
    $p = Join-Path $script:RootDir "data\icon\videomsc.ico"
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
#  OPTION DEFINITIONS
#  Items: logical values ('__AUTO__' is shown as the translated "Auto").
#  Default: the "safe" value written by Restore Defaults and highlighted in orange.
#  Display (optional): short label shown in the chip instead of the raw value.
#  Col: column of the window (L / R); cards are shown in the order listed here.
# ============================================================
$script:DefaultLine = 'start "" /b "%prog1_path%" --no-border --config-dir="%ROOT_DIR%" %capture_source% --profile=low-latency --demuxer-lavf-o="video_size=1920x1080%fps_opt%,rtbufsize=24M" --vd-lavc-threads=1 %timing_args% --demuxer-thread=no --vo=gpu-next --gpu-api=d3d11 --swapchain-depth=1 --hwdec=no --target-colorspace-hint=no --cursor-autohide=100 --window-scale=1.0 --osc=no --script-opts=msc_check_version_auto=0 %native_audio_args% --input-ipc-server=\\.\pipe\mpv-sw-capture-socket'

$script:Opts = @(
    @{ Key='rtbuf';          Col='L'; Label='04_Rtbuf';          Help='04_RtbufHelp';          Default='24M';       Items=@('16M','24M','32M','48M','64M','128M','256M') },
    @{ Key='fps';            Col='L'; Label='04_Fps';            Help='04_FpsHelp';            Default='__AUTO__';  Items=@('__AUTO__','60','30','120') },
    @{ Key='windowScale';    Col='L'; Label='04_WindowScale';    Help='04_WindowScaleHelp';    Default='1.0';       Items=@('0.5','0.75','1.0','1.25','2.0') },
    @{ Key='vo';             Col='L'; Label='04_Vo';             Help='04_VoHelp';             Default='gpu-next';  Items=@('gpu-next','gpu') },
    @{ Key='gpuApi';         Col='L'; Label='04_GpuApi';         Help='04_GpuApiHelp';         Default='d3d11';     Items=@('d3d11','vulkan','opengl','auto') },
    @{ Key='scaleMode';      Col='L'; Label='04_ScaleMode';      Help='04_ScaleModeHelp';      Default='cpu';       Items=@('cpu','gpu'); Display=@{ 'cpu'='CPU'; 'gpu'='GPU' } },
    @{ Key='videoSize';      Col='R'; Label='04_VideoSize';      Help='04_VideoSizeHelp';      Default='1920x1080'; Items=@('1280x720','1920x1080','2048x1152','2560x1440','3840x2160'); Display=@{ '1280x720'='720p'; '1920x1080'='1080p'; '2048x1152'='1152p'; '2560x1440'='1440p'; '3840x2160'='4K' } },
    @{ Key='inputFormat';    Col='R'; Label='04_InputFormat';    Help='04_InputFormatHelp';    Default='auto';      Items=@('auto','mjpeg','yuyv422','nv12','i420','h264') },
    @{ Key='threads';        Col='R'; Label='04_Threads';        Help='04_ThreadsHelp';        Default='1';         Items=@('1','0') },
    @{ Key='hwdec';          Col='R'; Label='04_Hwdec';          Help='04_HwdecHelp';          Default='no';        Items=@('no','auto-safe','auto','yes') },
    @{ Key='demuxerThread';  Col='R'; Label='04_DemuxerThread';  Help='04_DemuxerHelp';        Default='no';        Items=@('no','yes') },
    @{ Key='swapchainDepth'; Col='R'; Label='04_SwapchainDepth'; Help='04_SwapchainDepthHelp'; Default='1';         Items=@('1','2','3') }
)
$script:DefaultOptionMap = @{}
foreach ($o in $script:Opts) { $script:DefaultOptionMap[$o.Key] = $o.Default }
$script:OptCtl = @{}

# ============================================================
#  BAT HELPERS
# ============================================================
function Get-OptionValue([string]$Line, [string]$Name) {
    $m = [regex]::Match($Line, '(?i)--' + [regex]::Escape($Name) + '=([^\s]+)')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}
function Set-Or-ReplaceOption([string]$Line, [string]$Name, [string]$Value) {
    $pattern = '(?i)\s--' + [regex]::Escape($Name) + '=[^\s]+'
    if ([regex]::IsMatch($Line, $pattern)) {
        return ([regex]::Replace($Line, $pattern, ' --' + $Name + '=' + $Value, 1))
    }
    return ($Line + ' --' + $Name + '=' + $Value)
}
function Remove-Option([string]$Line, [string]$Name) {
    return ([regex]::Replace($Line, '(?i)\s--' + [regex]::Escape($Name) + '=[^\s]+', ''))
}
function Normalize-Spaces([string]$Line) {
    return (($Line -replace '\s{2,}', ' ').TrimEnd())
}

# Errors are thrown as "KEY:<translation key>" so the log message follows the language
function Load-BatLines {
    if (-not (Test-Path -LiteralPath $script:BatPath)) { throw 'KEY:04_MsgBatMissing' }
    return [IO.File]::ReadAllLines($script:BatPath,$script:Utf8NoBom)
}

# --- Demuxer option helpers (combined --demuxer-lavf-o string) ---
$script:DemuxerOptRx = '(?i)--demuxer-lavf-o=(?:"([^"]*)"|([^\s]+))'

function Get-DemuxerOptValue([string]$Line, [string]$OptName) {
    $m = [regex]::Match($Line, $script:DemuxerOptRx)
    if ($m.Success) {
        $optsStr = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        $optsStr = $optsStr -replace '(?i)%fps_opt%',''
        $m2 = [regex]::Match($optsStr, '(?i)(?:^|,)\s*' + [regex]::Escape($OptName) + '\s*=\s*([^,]+)')
        if ($m2.Success) { return $m2.Groups[1].Value.Trim() }
    }
    return $null
}

# Splits the option into its parts. %fps_opt% is a BAT variable (framerate): it is stripped while
# editing and put back by Format-DemuxerOpt.
function Get-DemuxerOptParts([string]$Line) {
    $m = [regex]::Match($Line, $script:DemuxerOptRx)
    $optsStr = ''
    if ($m.Success) { $optsStr = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value } }
    return [pscustomobject]@{
        Match       = $m
        HadFpsToken = ($optsStr -match '(?i)%fps_opt%')
        Parts       = @((($optsStr -replace '(?i)%fps_opt%', '') -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    }
}

function Format-DemuxerOpt($Parts, [bool]$HadFpsToken) {
    $str = @($Parts) -join ','
    if ($HadFpsToken) { $str = [regex]::Replace($str, '(?i)(^|,)(video_size=[^,]*)', '$1$2%fps_opt%', 1) }
    return '--demuxer-lavf-o="' + $str + '"'
}

function Set-DemuxerOptValue([string]$Line, [string]$OptName, [string]$Value) {
    $d = Get-DemuxerOptParts $Line
    $pattern = '(?i)^' + [regex]::Escape($OptName) + '='
    $parts = @($d.Parts)
    $found = $false
    for ($i = 0; $i -lt $parts.Count; $i++) {
        if ($parts[$i] -match $pattern) { $parts[$i] = "$OptName=$Value"; $found = $true }
    }
    if (-not $found) { $parts += "$OptName=$Value" }
    $newOpt = Format-DemuxerOpt $parts $d.HadFpsToken

    if ($d.Match.Success) {
        return $Line.Substring(0, $d.Match.Index) + $newOpt + $Line.Substring($d.Match.Index + $d.Match.Length)
    }
    return $Line + ' ' + $newOpt
}

function Remove-DemuxerOptValue([string]$Line, [string]$OptName) {
    $d = Get-DemuxerOptParts $Line
    if (-not $d.Match.Success) { return $Line }
    $pattern = '(?i)^' + [regex]::Escape($OptName) + '='
    $newOpt = Format-DemuxerOpt @($d.Parts | Where-Object { $_ -notmatch $pattern }) $d.HadFpsToken
    return $Line.Substring(0, $d.Match.Index) + $newOpt + $Line.Substring($d.Match.Index + $d.Match.Length)
}

# --- capture_fps helpers (BAT variable + %fps_opt% token) ---
# FPS is not written to the mpv line. It is stored in: set "capture_fps=XX"
# Empty value = Auto (the BAT then omits framerate= and the driver decides).
function Test-FpsValue([string]$Value){ return ($Value -match '^[0-9]+(\.[0-9]+)?$') }

function Get-BatFpsValue([string[]]$Lines,[string]$Fallback='__AUTO__'){
    foreach($l in $Lines){
        $m = [regex]::Match($l,'(?i)^\s*set\s+"capture_fps=([^"]*)"')
        if($m.Success){
            $val = $m.Groups[1].Value.Trim()
            if([string]::IsNullOrWhiteSpace($val)){ return '__AUTO__' }
            return $val
        }
    }
    return $Fallback
}

function Ensure-FpsToken([string]$Line){
    if($Line -match '(?i)%fps_opt%'){ return $Line }
    return [regex]::Replace($Line,'(?i)(--demuxer-lavf-o="[^"]*?video_size=[^,"]*)','$1%fps_opt%',1)
}

function Get-MpvLineIndex([string[]]$Lines){
    for($i=0; $i -lt $Lines.Count; $i++){
        if($Lines[$i] -like '*start "" /b "%prog1_path%"*' -and $Lines[$i] -like '*--profile=low-latency*'){ return $i }
    }
    return -1
}

function Set-BatFpsLines([string[]]$Lines,[string]$Fps){
    $val = ''
    if($Fps -ne '__AUTO__' -and (Test-FpsValue $Fps)){ $val = $Fps }
    $capLine = 'set "capture_fps=' + $val + '"'

    $list = New-Object System.Collections.Generic.List[string]
    foreach($l in $Lines){ [void]$list.Add([string]$l) }

    $capIdx = -1
    for($i=0; $i -lt $list.Count; $i++){ if($list[$i] -match '(?i)^\s*set\s+"capture_fps="?'){ $capIdx = $i; break } }

    if($capIdx -ge 0){
        $list[$capIdx] = $capLine
    } else {
        $block = @(
            ':: --- Capture framerate (dshow) ---',
            ':: Frame rate requested from the capture card (30, 60, 120...).',
            ':: Leave empty for AUTO: framerate is not passed and the driver decides.',
            $capLine
        )
        $insAt = -1
        for($i=0; $i -lt $list.Count; $i++){ if($list[$i] -match '(?i)^\s*set\s+"audio_device='){ $insAt = $i + 1; break } }
        if($insAt -lt 0){ $insAt = Get-MpvLineIndex ($list.ToArray()) }
        if($insAt -lt 0){ $insAt = $list.Count }
        $list.InsertRange($insAt, [string[]]$block)
        $capIdx = $insAt + $block.Count - 1
    }

    $hasLogic = $false
    foreach($l in $list){ if($l -match '(?i)^\s*if\s+defined\s+capture_fps\b'){ $hasLogic = $true; break } }
    if(-not $hasLogic){
        $logic = @(
            'set "fps_opt="',
            'if defined capture_fps set "fps_opt=,framerate=%capture_fps%"'
        )
        $list.InsertRange($capIdx + 1, [string[]]$logic)
    }
    return ,([string[]]$list.ToArray())
}

function Get-OrDefault($Value, [string]$Default) {
    if ([string]::IsNullOrWhiteSpace([string]$Value)) { return $Default }
    return [string]$Value
}

function Parse-LineToValues([string]$line){
    # vcodec wins over pixel_format when both are present
    $vcodec = Get-DemuxerOptValue $line 'vcodec'
    $inputFormat = if (-not [string]::IsNullOrWhiteSpace($vcodec)) { $vcodec } else { Get-OrDefault (Get-DemuxerOptValue $line 'pixel_format') 'auto' }

    # Legacy fallbacks only: the real value now lives in set "capture_fps=" (see Get-BatFpsValue).
    $fps = Get-OrDefault (Get-DemuxerOptValue $line 'framerate') (Get-OrDefault (Get-OptionValue $line 'container-fps-override') '__AUTO__')

    return @{
        rtbuf          = Get-OrDefault (Get-DemuxerOptValue $line 'rtbufsize') '24M'
        videoSize      = Get-OrDefault (Get-DemuxerOptValue $line 'video_size') '1920x1080'
        inputFormat    = $inputFormat
        fps            = $fps
        threads        = Get-OrDefault (Get-OptionValue $line 'vd-lavc-threads') '1'
        windowScale    = Get-OrDefault (Get-OptionValue $line 'window-scale') '1.0'
        demuxerThread  = Get-OrDefault (Get-OptionValue $line 'demuxer-thread') 'no'
        vo             = Get-OrDefault (Get-OptionValue $line 'vo') 'gpu-next'
        hwdec          = Get-OrDefault (Get-OptionValue $line 'hwdec') 'no'
        gpuApi         = Get-OrDefault (Get-OptionValue $line 'gpu-api') 'd3d11'
        swapchainDepth = Get-OrDefault (Get-OptionValue $line 'swapchain-depth') '1'
    }
}

function Apply-ValuesToLine([string]$line,$v){
    $line = Set-DemuxerOptValue $line 'rtbufsize' $v.rtbuf
    $line = Set-DemuxerOptValue $line 'video_size' $v.videoSize

    # Auto: remove both. Codecs: use vcodec. Raw formats: use pixel_format.
    if($v.inputFormat -eq 'auto'){
        $line = Remove-DemuxerOptValue $line 'pixel_format'
        $line = Remove-DemuxerOptValue $line 'vcodec'
    } elseif ($v.inputFormat -in @('mjpeg', 'h264')) {
        $line = Remove-DemuxerOptValue $line 'pixel_format'
        $line = Set-DemuxerOptValue $line 'vcodec' $v.inputFormat
    } else {
        $line = Remove-DemuxerOptValue $line 'vcodec'
        $line = Set-DemuxerOptValue $line 'pixel_format' $v.inputFormat
    }

    # FPS lives in set "capture_fps=" (see Set-BatFpsLines): drop the legacy fps options from the mpv line.
    $line = Remove-Option $line 'container-fps-override'
    $line = Remove-DemuxerOptValue $line 'framerate'
    $line = Ensure-FpsToken $line

    $mpvOptions = [ordered]@{
        'vd-lavc-threads' = $v.threads
        'window-scale'    = $v.windowScale
        'demuxer-thread'  = $v.demuxerThread
        'vo'              = $v.vo
        'hwdec'           = $v.hwdec
        'gpu-api'         = $v.gpuApi
        'swapchain-depth' = $v.swapchainDepth
    }
    foreach ($name in $mpvOptions.Keys) { $line = Set-Or-ReplaceOption $line $name $mpvOptions[$name] }
    return (Normalize-Spaces $line)
}

# ============================================================
#  SCALING MODE (CPU / GPU)
#  Not stored in the .bat: resolution_switcher.lua reads data\menu\msc_scale_mode.txt
#  ("yes" = GPU shader, anything else = CPU). Form values: 'gpu' / 'cpu'.
# ============================================================
# Returns 'yes' / 'no', or $null when nothing is saved (the form then shows the default option).
function Read-ScaleModeFile {
    try {
        if (Test-Path -LiteralPath $script:ScaleModeTxt) {
            $sv = ([System.IO.File]::ReadAllText($script:ScaleModeTxt, [System.Text.Encoding]::UTF8)).Trim().TrimStart([char]0xFEFF).ToLower()
            if ($sv -ne '') { return $(if ($sv -eq 'yes') { 'yes' } else { 'no' }) }
        }
    } catch {}
    return $null
}

function Get-ScaleModeValue {
    $m = Read-ScaleModeFile
    if ($null -eq $m) { return [string]$script:DefaultOptionMap['scaleMode'] }
    if ($m -eq 'yes') { return 'gpu' } else { return 'cpu' }
}

# Writes yes / no. Nothing is written when the saved value is already the same; when no file exists
# yet it is always created, so the choice (even the default one) becomes explicit.
function Set-ScaleModeValue([string]$value) {
    $want = if ($value -eq 'gpu') { 'yes' } else { 'no' }
    $cur = Read-ScaleModeFile
    if ($cur -eq $want) { return }
    New-Item -ItemType Directory -Path (Split-Path -Parent $script:ScaleModeTxt) -Force | Out-Null
    [System.IO.File]::WriteAllText($script:ScaleModeTxt, $want, $script:Utf8NoBom)
}

# ============================================================
#  WINDOW (XAML)
# ============================================================
$stylesXaml = @'
    <Style x:Key="BtnPrimary" TargetType="Button">
      <Setter Property="Foreground" Value="#2A2A2E"/>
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
      <Setter Property="Foreground" Value="#EEEEF0"/>
      <Setter Property="Background" Value="#4E4E54"/>
      <Setter Property="BorderBrush" Value="#68686F"/>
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
      <Setter Property="Foreground" Value="#C6C6CC"/>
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
                <Setter TargetName="bd" Property="Background" Value="#55555C"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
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
                        <Border Background="#74747D" CornerRadius="4" Margin="2,0,2,0"/>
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

    <!-- Option lists: a ListBox that shows its items as wrapped "chips" -->
    <Style TargetType="ListBox">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="0"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="ItemsPanel">
        <Setter.Value>
          <ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate>
        </Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBox">
            <ItemsPresenter/>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ListBoxItem">
      <Setter Property="Foreground" Value="#EEEEF0"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="bd" Background="#4E4E54" BorderBrush="#68686F" BorderThickness="1" CornerRadius="8" Padding="13,3,13,3" Margin="0,0,7,5">
              <ContentPresenter x:Name="cp" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#5E5E67"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#63B3ED"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#63B3ED"/>
                <Setter TargetName="cp" Property="TextElement.Foreground" Value="#3A3A3E"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Chip of the DEFAULT value of an option (orange + bold) -->
    <Style x:Key="ChipDefault" TargetType="ListBoxItem" BasedOn="{StaticResource {x:Type ListBoxItem}}">
      <Setter Property="Foreground" Value="#F1A630"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
'@

$xamlMain = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="win" Title="Video Options" Width="1040" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI Variable Text, Segoe UI, Yu Gothic UI, Meiryo UI" UseLayoutRounding="True">
  <Window.Resources>
__STYLES__
  </Window.Resources>

  <Grid>
    <Border CornerRadius="16" Background="#3A3A3E" BorderBrush="#5E5E66" BorderThickness="1">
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
                  <GradientStop Color="#63B3ED" Offset="0"/>
                  <GradientStop Color="#48DB9B" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
            </Border>
            <Image x:Name="titleIconImage" Stretch="Uniform" Visibility="Collapsed"/>
          </Grid>
            <TextBlock x:Name="lTitleBar" FontSize="12" FontWeight="SemiBold" Foreground="#C6C6CC" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
            <Button x:Name="btnLang" Style="{StaticResource BtnGhost}" Width="46" Height="28" FontSize="11.5" FontWeight="SemiBold" Margin="0,0,6,0"/>
            <Button x:Name="btnMin" Style="{StaticResource BtnGhost}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE921;"/>
            <Button x:Name="btnX" Style="{StaticResource BtnGhostClose}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE8BB;"/>
          </StackPanel>
          <!-- Thin progress overlay: does not affect layout -->
          <ProgressBar x:Name="progress" Height="2" VerticalAlignment="Bottom" Margin="0,0,0,0"
                       IsIndeterminate="True" Visibility="Collapsed"
                       Background="Transparent" BorderThickness="0" Foreground="#48DB9B"/>
        </Grid>

        <!-- Content -->
        <Grid Grid.Row="1" Margin="28,4,28,22">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>

          <StackPanel Grid.Row="0">
            <TextBlock x:Name="lAppTitle" FontSize="32" FontWeight="SemiBold">
              <TextBlock.Foreground>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                  <GradientStop Color="#63B3ED" Offset="0"/>
                  <GradientStop Color="#48DB9B" Offset="1"/>
                </LinearGradientBrush>
              </TextBlock.Foreground>
            </TextBlock>
            <TextBlock x:Name="lSub" FontSize="12.5" Foreground="#C6C6CC" Margin="0,4,0,0" TextWrapping="Wrap"/>
          </StackPanel>

          <!-- Settings header -->
          <Grid Grid.Row="1" Margin="2,22,0,10">
            <TextBlock x:Name="lSettingsTitle" FontSize="11" FontWeight="Bold" Foreground="#63B3ED" VerticalAlignment="Center"/>
            <TextBlock x:Name="lLegend" FontSize="11" Foreground="#F1A630" HorizontalAlignment="Right" VerticalAlignment="Center"/>
          </Grid>

          <!-- Settings (option cards are created in code) -->
          <ScrollViewer x:Name="svSettings" Grid.Row="2" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <Grid Margin="0,0,10,0">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="14"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <StackPanel x:Name="spL" Grid.Column="0"/>
              <StackPanel x:Name="spR" Grid.Column="2"/>
            </Grid>
          </ScrollViewer>

          <!-- Actions -->
          <StackPanel Grid.Row="3" Margin="0,10,0,0">
            <Button x:Name="btnSave" Style="{StaticResource BtnPrimary}" Height="46" Margin="0,0,0,10">
              <Button.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                  <GradientStop Color="#6CE8B0" Offset="0"/>
                  <GradientStop Color="#39B884" Offset="1"/>
                </LinearGradientBrush>
              </Button.Background>
              <StackPanel Orientation="Horizontal">
                <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE74E;" FontSize="18" VerticalAlignment="Center" Margin="0,0,10,0"/>
                <TextBlock x:Name="txtSave" FontSize="15" FontWeight="Bold" VerticalAlignment="Center"/>
              </StackPanel>
            </Button>

            <UniformGrid Columns="4">
              <Button x:Name="btnReload" Style="{StaticResource BtnSecondary}" Background="#2C4258" BorderBrush="#63B3ED" Height="46" Margin="0,0,10,0">
                <Grid Margin="12,0,12,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE72C;" Foreground="#63B3ED" FontSize="14" VerticalAlignment="Center" Margin="0,0,9,0"/>
                  <TextBlock x:Name="txtReload" Grid.Column="1" FontSize="12" TextWrapping="Wrap" TextAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
              </Button>
              <Button x:Name="btnRestore" Style="{StaticResource BtnSecondary}" Background="#4A3A1F" BorderBrush="#F1A630" Height="46" Margin="0,0,10,0">
                <Grid Margin="12,0,12,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE777;" Foreground="#F1A630" FontSize="14" VerticalAlignment="Center" Margin="0,0,9,0"/>
                  <TextBlock x:Name="txtRestore" Grid.Column="1" FontSize="12" TextWrapping="Wrap" TextAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
              </Button>
              <Button x:Name="btnSaveCustom" Style="{StaticResource BtnSecondary}" Background="#26493C" BorderBrush="#48DB9B" Height="46" Margin="0,0,10,0">
                <Grid Margin="12,0,12,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE78C;" Foreground="#48DB9B" FontSize="14" VerticalAlignment="Center" Margin="0,0,9,0"/>
                  <TextBlock x:Name="txtSaveCustom" Grid.Column="1" FontSize="12" TextWrapping="Wrap" TextAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
              </Button>
              <Button x:Name="btnImport" Style="{StaticResource BtnSecondary}" Background="#2C4258" BorderBrush="#63B3ED" Height="46">
                <Grid Margin="12,0,12,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE896;" Foreground="#63B3ED" FontSize="14" VerticalAlignment="Center" Margin="0,0,9,0"/>
                  <TextBlock x:Name="txtImport" Grid.Column="1" FontSize="12" TextWrapping="Wrap" TextAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
              </Button>
            </UniformGrid>
          </StackPanel>

          <TextBlock x:Name="lLogTitle" Grid.Row="4" FontSize="11" FontWeight="Bold" Foreground="#63B3ED" Margin="2,16,0,8"/>

          <Border Grid.Row="5" Height="50" Background="#444448" BorderBrush="#5E5E66" BorderThickness="1" CornerRadius="12" Padding="8,6,4,6">
            <RichTextBox x:Name="rtbLog" Background="Transparent" BorderThickness="0" IsReadOnly="True" Foreground="#EEEEF0" FontSize="12.5" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
              <RichTextBox.Resources>
                <Style TargetType="Paragraph">
                  <Setter Property="Margin" Value="0,0,0,4"/>
                </Style>
              </RichTextBox.Resources>
            </RichTextBox>
          </Border>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

# Small confirmation dialog in the same look (replaces the white system MessageBox)
$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="480" SizeToContent="Height" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        FontFamily="Segoe UI Variable Text, Segoe UI, Yu Gothic UI, Meiryo UI" UseLayoutRounding="True">
  <Window.Resources>
__STYLES__
  </Window.Resources>
  <Border x:Name="dBorder" CornerRadius="14" Background="#3A3A3E" BorderBrush="#63B3ED" BorderThickness="1" Padding="24,20,24,22">
    <StackPanel>
      <TextBlock x:Name="dTitle" FontSize="15" FontWeight="SemiBold" Foreground="#63B3ED"/>
      <TextBlock x:Name="dMsg" Margin="0,12,0,22" FontSize="13" Foreground="#EEEEF0" TextWrapping="Wrap"/>
      <UniformGrid Columns="2">
        <Button x:Name="dYes" Style="{StaticResource BtnPrimary}" Height="40" Margin="0,0,10,0" FontSize="13" FontWeight="Bold">
          <Button.Background>
            <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
              <GradientStop Color="#7CC4F4" Offset="0"/>
              <GradientStop Color="#4A98D6" Offset="1"/>
            </LinearGradientBrush>
          </Button.Background>
        </Button>
        <Button x:Name="dNo" Style="{StaticResource BtnSecondary}" Height="40" FontSize="13"/>
      </UniformGrid>
    </StackPanel>
  </Border>
</Window>
'@

$xaml = $xamlMain.Replace('__STYLES__', $stylesXaml)
try {
    $window = [System.Windows.Markup.XamlReader]::Parse($xaml)
} catch {
    [System.Windows.MessageBox]::Show(
        "XAML error:`r`n" + $_.Exception.Message,
        "Video Options", 'OK', 'Error') | Out-Null
    exit 1
}

$titleBar       = $window.FindName('titleBar')
$titleIconPlaceholder = $window.FindName('titleIconPlaceholder')
$titleIconImage       = $window.FindName('titleIconImage')
$btnLang        = $window.FindName('btnLang')
$btnMin         = $window.FindName('btnMin')
$btnX           = $window.FindName('btnX')
$lTitleBar      = $window.FindName('lTitleBar')
$lAppTitle      = $window.FindName('lAppTitle')
$lSub           = $window.FindName('lSub')
$progress       = $window.FindName('progress')
$lSettingsTitle = $window.FindName('lSettingsTitle')
$lLegend        = $window.FindName('lLegend')
$spL            = $window.FindName('spL')
$spR            = $window.FindName('spR')
$btnSave        = $window.FindName('btnSave')
$btnReload      = $window.FindName('btnReload')
$btnRestore     = $window.FindName('btnRestore')
$btnSaveCustom  = $window.FindName('btnSaveCustom')
$btnImport      = $window.FindName('btnImport')
$txtSave        = $window.FindName('txtSave')
$txtReload      = $window.FindName('txtReload')
$txtRestore     = $window.FindName('txtRestore')
$txtSaveCustom  = $window.FindName('txtSaveCustom')
$txtImport      = $window.FindName('txtImport')
$lLogTitle      = $window.FindName('lLogTitle')
$rtbLog         = $window.FindName('rtbLog')

$appIcon = Get-AppIcon
if ($appIcon) {
    try { $window.Icon = $appIcon } catch {}              # taskbar / Alt-Tab
    $titleIconImage.Source = $appIcon                     # titlebar
    $titleIconImage.Visibility = [System.Windows.Visibility]::Visible
    $titleIconPlaceholder.Visibility = [System.Windows.Visibility]::Collapsed
}

# Fit the window to small screens (the settings area scrolls)
try {
    $wa = [System.Windows.SystemParameters]::WorkArea
    # MaxHeight keeps the window from exceeding the screen when it auto-sizes
    $window.MaxHeight = [Math]::Max(560, $wa.Height - 16)
} catch {}

# ============================================================
#  STATE + LOG
# ============================================================
$script:LogEntries = New-Object System.Collections.ArrayList

# Translated text for a key (+ optional {0} {1} parameters)
function Get-Translated([string]$key, $params) {
    if ($params -and @($params).Count -gt 0) { return (TF $key $params) }
    return (T $key)
}

function Clear-Log {
    $script:LogEntries.Clear()
    $rtbLog.Document.Blocks.Clear()
}

# Builds one log line (time + icon + text). Icon is one of [+] [X] [!] [*]
function Add-LogParagraph([string]$time, [string]$icon, [string]$text, $color) {
    $code = 0xE946
    if ($icon -eq '[+]') { $code = 0xE73E }
    elseif ($icon -eq '[X]') { $code = 0xE711 }
    elseif ($icon -eq '[!]') { $code = 0xE7BA }
    $para = New-Object System.Windows.Documents.Paragraph
    $r0 = New-Object System.Windows.Documents.Run -ArgumentList ($time + "   ")
    $r0.Foreground = $script:MUTED
    $r0.FontSize = 11
    $r1 = New-Object System.Windows.Documents.Run -ArgumentList (([string][char]$code) + "   ")
    $r1.FontFamily = New-Object System.Windows.Media.FontFamily -ArgumentList 'Segoe MDL2 Assets'
    $r1.Foreground = $color
    $r2 = New-Object System.Windows.Documents.Run -ArgumentList $text
    $r2.Foreground = $script:TEXT
    $para.Inlines.Add($r0)
    $para.Inlines.Add($r1)
    $para.Inlines.Add($r2)
    $rtbLog.Document.Blocks.Add($para)
}

# Common part of Add-Log / Add-LogT: stores the entry and draws it
function Add-LogCore([string]$icon, [string]$key, $params, [string]$text, $color) {
    $time = (Get-Date).ToString('HH:mm:ss')
    if ($key) { $shown = (Get-Translated $key $params) } else { $shown = $text }
    [void]$script:LogEntries.Add([pscustomobject]@{ Time = $time; Icon = $icon; Key = $key; Params = $params; Text = $text; Color = $color })
    if ($script:LogEntries.Count -gt 300) {
        $script:LogEntries.RemoveAt(0)
        Refresh-Log
    } else {
        Add-LogParagraph $time $icon $shown $color
        $rtbLog.ScrollToEnd()
    }
    Pump-Ui
}

# Raw text line (not translatable: used for exception messages)
function Add-Log([string]$icon, [string]$text, $color) {
    Add-LogCore $icon $null @() $text $color
}

# Translatable line: remembers the key so it is re-translated when the language changes
function Add-LogT([string]$icon, [string]$key, $color, [object[]]$a) {
    Add-LogCore $icon $key $a $null $color
}

# Re-renders every log line in the current language
function Refresh-Log {
    $rtbLog.Document.Blocks.Clear()
    foreach ($e in $script:LogEntries) {
        if ($e.Key) { $t = Get-Translated $e.Key $e.Params } else { $t = $e.Text }
        Add-LogParagraph $e.Time $e.Icon $t $e.Color
    }
    $rtbLog.ScrollToEnd()
}

# Shows an exception: "KEY:<key>" messages are translatable, anything else is shown as is
function Report-Error([string]$msg) {
    if ($msg -like 'KEY:*') {
        $k = $msg.Substring(4)
        Add-LogT '[X]' $k $script:ERROR_C
    } else {
        Add-Log '[X]' $msg $script:ERROR_C
    }
}

function Set-Busy([bool]$busy) {
    foreach ($c in @($btnSave, $btnReload, $btnRestore, $btnSaveCustom, $btnImport, $btnLang)) { $c.IsEnabled = (-not $busy) }
    if ($busy) { $progress.Visibility = 'Visible' } else { $progress.Visibility = 'Collapsed' }
    Pump-Ui
}

# ============================================================
#  CONFIRM DIALOG
# ============================================================
function Show-Confirm([string]$title, [string]$msg) {
    $dxaml = $dlgXaml.Replace('__STYLES__', $stylesXaml)
    $script:Dlg = [System.Windows.Markup.XamlReader]::Parse($dxaml)
    $script:Dlg.Owner = $window
    $script:Dlg.FindName('dTitle').Text = $title
    $script:Dlg.FindName('dMsg').Text = $msg
    $dYes = $script:Dlg.FindName('dYes')
    $dNo  = $script:Dlg.FindName('dNo')
    $dYes.Content = (T '04_BtnYes')
    $dNo.Content  = (T '04_BtnNo')
    $dYes.Add_Click({ $script:Dlg.DialogResult = $true })
    $dNo.Add_Click({ $script:Dlg.DialogResult = $false })
    $script:Dlg.FindName('dBorder').Add_MouseLeftButtonDown({ try { $script:Dlg.DragMove() } catch {} })
    $r = $script:Dlg.ShowDialog()
    return ($r -eq $true)
}

# ============================================================
#  OPTION CARDS (created from $script:Opts)
#  Fixed MinHeight on every card -> uniform look.
# ============================================================
function Build-OptionCards {
    $spL.Children.Clear()
    $spR.Children.Clear()
    $script:OptCtl = @{}
    $chipDefault = $window.FindResource('ChipDefault')
    foreach ($o in $script:Opts) {
        $card = New-Object System.Windows.Controls.Border
        $card.Background = $script:SURFACE
        $card.BorderBrush = $script:BORDER
        $card.BorderThickness = New-Object System.Windows.Thickness -ArgumentList 1
        $card.CornerRadius = New-Object System.Windows.CornerRadius -ArgumentList 12
        $card.Padding = New-Object System.Windows.Thickness -ArgumentList 14, 8, 14, 6
        $card.Margin = New-Object System.Windows.Thickness -ArgumentList 0, 0, 0, 4
        $card.MinHeight = 100

        $sp = New-Object System.Windows.Controls.StackPanel

        $lbl = New-Object System.Windows.Controls.TextBlock
        $lbl.FontSize = 13
        $lbl.FontWeight = [System.Windows.FontWeights]::SemiBold
        $lbl.Foreground = $script:TEXT

        $hlp = New-Object System.Windows.Controls.TextBlock
        $hlp.FontSize = 11
        $hlp.Foreground = $script:ACCENT3
        $hlp.TextWrapping = 'Wrap'
        $hlp.Margin = New-Object System.Windows.Thickness -ArgumentList 0, 2, 0, 4

        $lb = New-Object System.Windows.Controls.ListBox
        $lb.SelectionMode = 'Single'
        foreach ($v in $o.Items) {
            $it = New-Object System.Windows.Controls.ListBoxItem
            $it.Tag = [string]$v
            if ([string]$v -eq '__AUTO__') {
                $it.Content = (T '04_Auto')
            } elseif ($o.Display -and $o.Display.ContainsKey([string]$v)) {
                $it.Content = [string]$o.Display[[string]$v]
            } else {
                $it.Content = [string]$v
            }
            if ([string]$v -eq [string]$o.Default) { $it.Style = $chipDefault }
            [void]$lb.Items.Add($it)
        }

        [void]$sp.Children.Add($lbl)
        [void]$sp.Children.Add($hlp)
        [void]$sp.Children.Add($lb)
        $card.Child = $sp
        if ($o.Col -eq 'L') { [void]$spL.Children.Add($card) } else { [void]$spR.Children.Add($card) }

        $script:OptCtl[$o.Key] = @{ Label = $lbl; Help = $hlp; List = $lb }
    }
}

# Value (logical, not the displayed text) of the selected chip
function Get-SelectedValue([string]$key) {
    $it = $script:OptCtl[$key].List.SelectedItem
    if ($null -eq $it) { return [string]$script:DefaultOptionMap[$key] }
    return [string]$it.Tag
}

# Selects the chip with that value. A value that is not in the list (edited by hand in the BAT)
# is added as an extra chip so Save does not silently replace it.
function Set-ListValue([string]$key, [string]$value, [bool]$warn) {
    $lb = $script:OptCtl[$key].List
    if ([string]::IsNullOrWhiteSpace($value)) {
        if ($lb.Items.Count -gt 0) { $lb.SelectedIndex = 0 }
        return
    }
    foreach ($it in $lb.Items) {
        if ([string]$it.Tag -eq $value) { $lb.SelectedItem = $it; return }
    }
    $new = New-Object System.Windows.Controls.ListBoxItem
    $new.Tag = $value
    $new.Content = $value
    [void]$lb.Items.Add($new)
    $lb.SelectedItem = $new
    if ($warn) { Add-LogT '[!]' '04_ValueNotInList' $script:WARNING $key, $value }
}

function Apply-ValuesToForm($v, [bool]$warn) {
    foreach ($o in $script:Opts) { Set-ListValue $o.Key ([string]$v[$o.Key]) $warn }
}

function Get-FormValues {
    $r = @{}
    foreach ($o in $script:Opts) { $r[$o.Key] = (Get-SelectedValue $o.Key) }
    return $r
}

# ============================================================
#  FILE OPERATIONS
# ============================================================
function Load-ValuesToForm {
    $lines = Load-BatLines
    $idx = Get-MpvLineIndex $lines
    if ($idx -lt 0) { throw 'KEY:04_MsgLineMissing' }
    $vals = Parse-LineToValues $lines[$idx]
    $vals.fps = Get-BatFpsValue $lines $vals.fps
    $vals.scaleMode = Get-ScaleModeValue
    Apply-ValuesToForm $vals $true
}

function Save-Bat {
    $lines = Load-BatLines
    $idx = Get-MpvLineIndex $lines
    if ($idx -lt 0) { throw 'KEY:04_MsgLineMissing' }
    $fv = Get-FormValues
    $lines[$idx] = Apply-ValuesToLine $lines[$idx] $fv
    $lines = [string[]](Set-BatFpsLines $lines $fv.fps)
    [IO.File]::WriteAllLines($script:BatPath, $lines, $script:Utf8NoBom)
    Set-ScaleModeValue $fv.scaleMode
}

function Apply-DefaultOptions {
    $lines = Load-BatLines
    $idx = Get-MpvLineIndex $lines
    if ($idx -lt 0) { throw 'KEY:04_MsgLineMissing' }
    $lines[$idx] = $script:DefaultLine
    $dfps = $script:DefaultOptionMap['fps']
    $lines = [string[]](Set-BatFpsLines $lines $dfps)
    [IO.File]::WriteAllLines($script:BatPath, $lines, $script:Utf8NoBom)
    $dv = Parse-LineToValues $script:DefaultLine
    $dv.fps = $dfps
    $dv.scaleMode = [string]$script:DefaultOptionMap['scaleMode']
    Set-ScaleModeValue $dv.scaleMode
    Apply-ValuesToForm $dv $false
}

function Save-CustomJson {
    New-Item -ItemType Directory -Path $script:UserDir -Force | Out-Null
    $json = Get-FormValues | ConvertTo-Json -Depth 4
    [IO.File]::WriteAllText($script:JsonPath, $json, $script:Utf8NoBom)
}

function Import-CustomJson {
    $ofd = New-Object Microsoft.Win32.OpenFileDialog
    $ofd.Filter = (T '04_JsonFilter')
    if (Test-Path -LiteralPath $script:UserDir) { $ofd.InitialDirectory = $script:UserDir }
    $res = $ofd.ShowDialog($window)
    if ($res -ne $true) { return $false }
    if (-not (Test-Path -LiteralPath $ofd.FileName)) { throw 'KEY:04_MsgJsonMissing' }

    $raw = [System.IO.File]::ReadAllText($ofd.FileName, [System.Text.Encoding]::UTF8)
    try { $obj = $raw | ConvertFrom-Json } catch { throw 'KEY:04_MsgJsonInvalid' }
    if ($null -eq $obj) { throw 'KEY:04_MsgJsonInvalid' }
    foreach ($name in @('rtbuf','videoSize','fps','threads','windowScale','demuxerThread','vo','hwdec','gpuApi','swapchainDepth')) {
        if ($null -eq $obj.$name) { throw 'KEY:04_MsgJsonInvalid' }
    }
    # inputFormat is optional for backward compatibility.
    $inputFormatVal = 'auto'
    if ($null -ne $obj.inputFormat -and -not [string]::IsNullOrWhiteSpace([string]$obj.inputFormat)) { $inputFormatVal = [string]$obj.inputFormat }

    $vals = @{
        rtbuf          = [string]$obj.rtbuf
        videoSize      = [string]$obj.videoSize
        inputFormat    = $inputFormatVal
        fps            = [string]$obj.fps
        threads        = [string]$obj.threads
        windowScale    = [string]$obj.windowScale
        demuxerThread  = [string]$obj.demuxerThread
        vo             = [string]$obj.vo
        hwdec          = [string]$obj.hwdec
        gpuApi         = [string]$obj.gpuApi
        swapchainDepth = [string]$obj.swapchainDepth
    }
    # The values end up inside a .bat line: only plain option values are accepted
    foreach ($k in $vals.Keys) {
        if ($vals[$k] -notmatch '^[A-Za-z0-9_.\-]+$') { throw 'KEY:04_MsgJsonInvalid' }
    }

    # scaleMode is optional (files saved before this option existed do not have it): the current one is kept then.
    $scaleVal = Get-ScaleModeValue
    if ($null -ne $obj.scaleMode -and -not [string]::IsNullOrWhiteSpace([string]$obj.scaleMode)) { $scaleVal = ([string]$obj.scaleMode).Trim().ToLower() }
    if ($scaleVal -notin @('cpu', 'gpu')) { throw 'KEY:04_MsgJsonInvalid' }
    $vals.scaleMode = $scaleVal

    $lines = Load-BatLines
    $idx = Get-MpvLineIndex $lines
    if ($idx -lt 0) { throw 'KEY:04_MsgLineMissing' }
    $lines[$idx] = Apply-ValuesToLine $lines[$idx] $vals
    $lines = [string[]](Set-BatFpsLines $lines $vals.fps)
    [IO.File]::WriteAllLines($script:BatPath, $lines, $script:Utf8NoBom)
    Set-ScaleModeValue $vals.scaleMode
    Apply-ValuesToForm $vals $true
    return $true
}

# ============================================================
#  LANGUAGE APPLY
# ============================================================
function Apply-Lang {
    $window.Title = (T '04_WindowTitle')
    $lTitleBar.Text = (T '04_WindowTitle')
    $lAppTitle.Text = (T '04_AppTitle')
    $lSub.Text = (T '04_Subtitle')
    $btnLang.Content = $script:CurrentLang.ToUpper()

    $lSettingsTitle.Text = (T '04_SettingsTitle')
    $lLegend.Text = (T '04_DefaultLegend')
    foreach ($o in $script:Opts) {
        $c = $script:OptCtl[$o.Key]
        if ($c) {
            $c.Label.Text = (T $o.Label)
            $c.Help.Text  = (T $o.Help)
        }
    }
    # Only the "Auto" chip of FPS has translated text; the other chips are plain values
    if ($script:OptCtl['fps']) {
        foreach ($it in $script:OptCtl['fps'].List.Items) {
            if ([string]$it.Tag -eq '__AUTO__') { $it.Content = (T '04_Auto') }
        }
    }

    $txtSave.Text       = (T '04_BtnSave')
    $txtReload.Text     = (T '04_BtnReload')
    $txtRestore.Text    = (T '04_BtnRestoreDefaults')
    $txtSaveCustom.Text = (T '04_BtnSaveCustom')
    $txtImport.Text     = (T '04_BtnImportCustom')
    $lLogTitle.Text     = (T '04_ActivityTitle')

    Refresh-Log
}

# ============================================================
#  ACTIONS
# ============================================================
# Runs an action with the busy UI state; any exception is shown in the activity log.
function Invoke-Busy([scriptblock]$Action) {
    Set-Busy $true
    try { & $Action } catch { Report-Error $_.Exception.Message } finally { Set-Busy $false }
}

function Do-Reload {
    Invoke-Busy {
        Load-ValuesToForm
        Add-LogT '[+]' '04_MsgReload' $script:SUCCESS
    }
}

function Do-Save {
    Invoke-Busy {
        Save-Bat
        Add-LogT '[+]' '04_MsgSaved' $script:SUCCESS
    }
}

function Do-RestoreDefaults {
    if (-not (Show-Confirm (T '04_MsgConfirmTitle') (T '04_MsgDefaultsConfirm'))) { return }
    Invoke-Busy {
        Apply-DefaultOptions
        Add-LogT '[+]' '04_MsgDefaultsApplied' $script:SUCCESS
    }
}

function Do-SaveCustom {
    Invoke-Busy {
        Save-CustomJson
        Add-LogT '[+]' '04_MsgJsonSaved' $script:SUCCESS $script:JsonPath
    }
}

function Do-ImportCustom {
    if (-not (Show-Confirm (T '04_MsgConfirmTitle') (T '04_MsgImportConfirm'))) { return }
    Invoke-Busy {
        if (Import-CustomJson) { Add-LogT '[+]' '04_MsgJsonImported' $script:SUCCESS }
    }
}

# ============================================================
#  EVENTS
# ============================================================
$btnSave.Add_Click({ Do-Save })
$btnReload.Add_Click({ Do-Reload })
$btnRestore.Add_Click({ Do-RestoreDefaults })
$btnSaveCustom.Add_Click({ Do-SaveCustom })
$btnImport.Add_Click({ Do-ImportCustom })
$btnLang.Add_Click({
    $avail = @(Get-AvailableLanguages)
    if ($avail.Count -eq 0) { return }
    $cur = Get-CurrentLanguage
    $idx = [array]::IndexOf($avail, $cur)
    $next = $avail[($idx + 1) % $avail.Count]
    if (-not (Set-CurrentLanguage -Lang $next)) {
        Add-LogT '[X]' '04_LanguageWriteFailed' $script:ERROR_C
        return
    }
    $script:CurrentLang = $next
    Load-LangDict $next
    Apply-Lang
    Add-LogT '[+]' 'shared_LanguageChanged' $script:SUCCESS
})
$btnMin.Add_Click({ $window.WindowState = 'Minimized' })
$btnX.Add_Click({ $window.Close() })
$titleBar.Add_MouseLeftButtonDown({ try { $window.DragMove() } catch {} })

# ============================================================
#  STARTUP
# ============================================================
$script:Started = $false
$window.Add_ContentRendered({
    if ($script:Started) { return }
    $script:Started = $true
    try {
        Do-Reload
    } catch {
        [System.Windows.MessageBox]::Show(
            "Startup (rendered) error:`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace,
            "Video Options", 'OK', 'Error') | Out-Null
    }
})

try {
    Clear-Log
    $script:CurrentLang = Get-CurrentLanguage
    Load-LangDict $script:CurrentLang
    Build-OptionCards
    Apply-Lang
    [void]$window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show(
        "Startup error:`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace,
        "Video Options", 'OK', 'Error') | Out-Null
    exit 1
}