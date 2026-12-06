# FFPlayStream_MSCGUI.ps1 - By TyRaS-SW
# GUI Tool for OBS + win-capture-audio integration (FFPlay mode only)
# Multi-language GUI - PowerShell 5+ (Windows 10/11)
# Modern WPF UI with a custom title bar.
# Uses the shared EXTAPP_<lang>.dat translation system (key prefix "06_").
# Active language from data\lang\OSDLang.dat, list from data\lang\language_list.dat.
# The log history is retranslated live when the language changes.

# WPF needs an STA thread
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $staError = $null
    if ($PSCommandPath) {
        try {
            $relaunch = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $PSCommandPath + '"'
            Start-Process -FilePath 'powershell.exe' -ArgumentList $relaunch -ErrorAction Stop
            exit
        } catch { $staError = $_.Exception.Message }
    } else {
        $staError = 'The script path is unknown (run it from a .ps1 file).'
    }
    Add-Type -AssemblyName PresentationFramework
    [System.Windows.MessageBox]::Show(
        "Could not relaunch the tool in STA mode (required by the WPF window).`r`n`r`n$staError`r`n`r`nStart it manually with: powershell.exe -STA -File <script path>",
        'FFPlayStream', 'OK', 'Error') | Out-Null
    exit 1
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms # For FolderBrowserDialog

# Own AppUserModelID: the taskbar shows this window's icon instead of grouping it under PowerShell
try {
    Add-Type -Namespace FSH -Name Shell -MemberDefinition '[System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern void SetCurrentProcessExplicitAppUserModelID(string appID);' -ErrorAction Stop
    [FSH.Shell]::SetCurrentProcessExplicitAppUserModelID('TyRaSSW.MPVSWCapture.FFPlayStreamHelper')
} catch { }

# Single UTF-8 (no BOM) encoder used for every file this script writes
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ============================================================
# ROOT DIRECTORY DETECTION
# ============================================================
function Get-RootDir {
    $scriptDir = if ($PSCommandPath) { Split-Path -Parent $PSCommandPath } else { (Get-Location).Path }
    if ((Split-Path $scriptDir -Leaf) -eq 'script' -and (Split-Path (Split-Path $scriptDir -Parent) -Leaf) -eq 'data') {
        return Split-Path -Parent (Split-Path -Parent $scriptDir)
    }
    return $scriptDir
}
$script:RootDir = Get-RootDir
$script:ToolsDir = Join-Path $script:RootDir "tools"
$script:AudioModePath = Join-Path $script:RootDir "data\menu\audio_mode.txt"

# ============================================================
# LANGUAGE (EXTAPP_xx.dat system, prefix "06_")
# ============================================================
$script:LangDir      = Join-Path $script:RootDir "data\lang"
$script:OSDLangFile  = Join-Path $script:LangDir "OSDLang.dat"
$script:LangListFile = Join-Path $script:LangDir "language_list.dat"
$script:LangPrefix   = "EXTAPP"
$script:LangDict     = @{}
$script:CurrentLang  = "en"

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
                # the .dat files may write line breaks as PowerShell escapes
                $v = $v.Replace('`r`n', "`r`n").Replace('`n', "`n")
                if (-not $script:LangDict.ContainsKey($k)) { $script:LangDict[$k] = $v }
            }
        } catch { }
    }
}

function T {
    param([string]$Key)
    $LookupKey = if ($Key -match '^\d\d_') { $Key } else { "06_$Key" }
    if ($script:LangDict.ContainsKey($LookupKey)) { return $script:LangDict[$LookupKey] }
    if ($LookupKey -match '^\d\d_(.+)$') {
        $base = $Matches[1]
        foreach ($k in @("shared_$base", "SHARED_$base", $base, $Key)) {
            if ($script:LangDict.ContainsKey($k)) { return $script:LangDict[$k] }
        }
    }
    return $Key
}

# ============================================================
# COLOR PALETTE
# ============================================================
function New-Brush([string]$hex) {
    $b = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
    try { if ($b.CanFreeze) { $b.Freeze() } } catch {}
    return $b
}

$script:ACCENT3 = New-Brush '#FBC02D'
$script:TEXT    = New-Brush '#F5F0E1'
$script:MUTED   = New-Brush '#B4AA96'
$script:SUCCESS = New-Brush '#48C774'
$script:ERROR_C = New-Brush '#FF6464'
$script:NOTE_C  = New-Brush '#F0D278'

# ============================================================
# UI HELPERS
# ============================================================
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

# ============================================================
# AUDIO MODE DETECTION
# ============================================================
function Get-AudioMode {
    if (-not (Test-Path $script:AudioModePath)) { return "plugin" }
    try {
        $content = (Get-Content $script:AudioModePath -Encoding UTF8 -Raw).Trim().ToLower()
        if ($content -eq "ffplay") { return "ffplay" }
        return "plugin"
    } catch { return "plugin" }
}

function Set-AudioModeFFplay {
    try {
        $dir = Split-Path -Parent $script:AudioModePath
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [IO.File]::WriteAllText($script:AudioModePath, "ffplay", $script:Utf8NoBom)
        return $true
    } catch { return $false }
}

# ============================================================
# PERSISTENT CONFIG
# ============================================================
$script:UserDir = Join-Path $script:ToolsDir "user"
$script:ConfigFile = Join-Path $script:UserDir "user-ffplaystream.json"
$script:OldConfigFile = Join-Path $script:ToolsDir "user-stream.json"
$script:BackupDir = Join-Path $script:UserDir "BKP_OBS"
$script:OldBackupDir = Join-Path $script:ToolsDir "BKP_OBS"
$script:CurrentOBSMode = "Installed"
$script:OBSRootInstalled = $null
$script:OBSRootPortable = $null
$script:OBSRoot = $null

if (-not (Test-Path $script:ToolsDir)) { New-Item -ItemType Directory -Path $script:ToolsDir | Out-Null }
if (-not (Test-Path $script:UserDir)) { New-Item -ItemType Directory -Path $script:UserDir -Force | Out-Null }
# One-time migration of the old config file (tools\user-stream.json) to the new location
if (-not (Test-Path $script:ConfigFile) -and (Test-Path $script:OldConfigFile)) {
    try { Move-Item -Path $script:OldConfigFile -Destination $script:ConfigFile -Force } catch { }
}

function Load-OBSConfig {
    if (Test-Path $script:ConfigFile) {
        try {
            $json = Get-Content $script:ConfigFile -Encoding UTF8 | ConvertFrom-Json
            $inst = $json.OBSRootInstalled
            $port = $json.OBSRootPortable
            $mode = $json.OBSMode
            if ($inst -and (Test-Path (Join-Path $inst "bin\64bit\obs64.exe"))) { $script:OBSRootInstalled = $inst } else { $script:OBSRootInstalled = $null }
            if ($port -and (Test-Path (Join-Path $port "bin\64bit\obs64.exe"))) { $script:OBSRootPortable = $port } else { $script:OBSRootPortable = $null }
            if ($mode -eq "Installed" -or $mode -eq "Portable") { $script:CurrentOBSMode = $mode } else { $script:CurrentOBSMode = "Installed" }
            if ($json.OBSRoot -and -not $inst -and -not $port) {
                $root = $json.OBSRoot
                if (Test-Path (Join-Path $root "bin\64bit\obs64.exe")) {
                    if ($json.OBSMode -eq "Portable") { $script:OBSRootPortable = $root } else { $script:OBSRootInstalled = $root }
                }
            }
            if ($script:CurrentOBSMode -eq "Installed") { $script:OBSRoot = $script:OBSRootInstalled } else { $script:OBSRoot = $script:OBSRootPortable }
            return $script:OBSRoot
        } catch { Log-Warn "[Config] Could not read $($script:ConfigFile): $($_.Exception.Message)" }
    }
    $script:OBSRoot = $null
    return $null
}

function Save-OBSConfig([string]$root) {
    if ($root) {
        if ($script:CurrentOBSMode -eq "Installed") { $script:OBSRootInstalled = $root } else { $script:OBSRootPortable = $root }
        $script:OBSRoot = $root
    }
    $obj = @{ OBSRootInstalled = $script:OBSRootInstalled; OBSRootPortable = $script:OBSRootPortable; OBSMode = $script:CurrentOBSMode }
    try {
        if (-not (Test-Path $script:UserDir)) { New-Item -ItemType Directory -Path $script:UserDir -Force -ErrorAction Stop | Out-Null }
        $jsonText = $obj | ConvertTo-Json
        [System.IO.File]::WriteAllText($script:ConfigFile, $jsonText, $script:Utf8NoBom)
    } catch {
        Log-Error "[Config] Could not save settings to $($script:ConfigFile): $($_.Exception.Message)"
    }
}

# OBS backups live in tools\user\BKP_OBS. A backup folder from the old location (tools\BKP_OBS) is moved there once.
function Get-BackupDir {
    if (-not (Test-Path $script:BackupDir) -and (Test-Path $script:OldBackupDir)) {
        try {
            Move-Item -Path $script:OldBackupDir -Destination $script:BackupDir -ErrorAction Stop
            Log-Info "[Backup] Moved old backup folder to: $($script:BackupDir)"
        } catch {
            Log-Warn "[Backup] Could not move old backup folder: $($_.Exception.Message)"
        }
    }
    if (-not (Test-Path $script:BackupDir)) {
        try {
            New-Item -ItemType Directory -Path $script:BackupDir -Force -ErrorAction Stop | Out-Null
            Log-Info "[Backup] Created backup directory: $($script:BackupDir)"
        } catch {
            Log-Error "[Backup] Could not create backup directory: $($_.Exception.Message)"
            return $null
        }
    }
    return $script:BackupDir
}

# ============================================================
# OBS DETECTION & CONFIG
# ============================================================
function Get-OBSUserConfig {
    param([bool]$Silent = $false)
    if ($script:OBSRoot) {
        $portableCandidates = @((Join-Path $script:OBSRoot "config\obs-studio"), (Join-Path $script:OBSRoot "config"))
        foreach ($candidate in $portableCandidates) {
            if (Test-Path $candidate) {
                if (-not $Silent) { Log-Info "[Config] Using config path: $candidate" }
                return $candidate
            }
        }
    }
    $config = "$env:APPDATA\obs-studio"
    if (Test-Path $config) { if (-not $Silent) { Log-Info "[Config] Using APPDATA: $config" }; return $config }
    if (-not $Silent) { Log-Warn "[Config] No OBS config folder found." }
    return $null
}

function Get-AllSceneCollections {
    $configPath = Get-OBSUserConfig -Silent $true
    if (-not $configPath) { return @() }
    $scenesDir = Join-Path $configPath "basic\scenes"
    if (-not (Test-Path $scenesDir)) { return @() }
    $collections = @()
    Get-ChildItem -Path $scenesDir -Filter "*.json" | ForEach-Object { $collections += $_.BaseName }
    return $collections
}

# global.ini helpers: sections and keys are edited in place so the rest of the file is kept
function Get-IniValue {
    param($Lines, [string]$Section, [string]$Key)
    $inSection = $false
    foreach ($line in $Lines) {
        if ($line -match '^\s*\[(.+?)\]\s*$') { $inSection = ($Matches[1] -eq $Section); continue }
        if ($inSection -and $line -match '^\s*([^=;#\s][^=]*?)\s*=\s*(.*)$' -and $Matches[1] -ceq $Key) { return $Matches[2].Trim() }
    }
    return $null
}

# Returns $true when the value was added or changed, $false when it was already set
function Set-IniValue {
    param([System.Collections.Generic.List[string]]$Lines, [string]$Section, [string]$Key, [string]$Value)
    $newLine = "$Key=$Value"
    $start = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^\s*\[(.+?)\]\s*$' -and $Matches[1] -eq $Section) { $start = $i; break }
    }
    if ($start -lt 0) {
        if ($Lines.Count -gt 0 -and $Lines[$Lines.Count - 1].Trim() -ne '') { $Lines.Add('') }
        $Lines.Add("[$Section]")
        $Lines.Add($newLine)
        return $true
    }
    $end = $Lines.Count
    for ($i = $start + 1; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^\s*\[.+?\]\s*$') { $end = $i; break }
        if ($Lines[$i] -match '^\s*([^=;#\s][^=]*?)\s*=\s*(.*)$' -and $Matches[1] -ceq $Key) {
            if ($Matches[2].Trim() -eq $Value) { return $false }
            $Lines[$i] = $newLine
            return $true
        }
    }
    $insertAt = $end
    while ($insertAt -gt ($start + 1) -and $Lines[$insertAt - 1].Trim() -eq '') { $insertAt-- }
    $Lines.Insert($insertAt, $newLine)
    return $true
}

function Get-ActiveSceneCollection {
    $configPath = Get-OBSUserConfig -Silent $true
    if (-not $configPath) { return $null }
    $globalIni = Join-Path $configPath "global.ini"
    if (Test-Path $globalIni) {
        try {
            $lines = [System.IO.File]::ReadAllLines($globalIni, $script:Utf8NoBom)
            $name = Get-IniValue -Lines $lines -Section 'Basic' -Key 'SceneCollection'
            # Older versions of this tool wrote the value under [General]
            if (-not $name) { $name = Get-IniValue -Lines $lines -Section 'General' -Key 'SceneCollection' }
            if ($name) { return $name }
        } catch {}
    }
    $collections = Get-AllSceneCollections
    if ($collections.Count -gt 0) { return $collections[0] }
    return $null
}

function Get-ScenesJsonPathForCollection {
    param([string]$collectionName)
    $configPath = Get-OBSUserConfig -Silent $true
    if (-not $configPath -or -not $collectionName) { return $null }
    $scenesPath = Join-Path $configPath "basic\scenes\$collectionName.json"
    if (Test-Path $scenesPath) { return $scenesPath }
    return $null
}

# Sets the active scene collection in OBS global.ini ([Basic] SceneCollection + SceneCollectionFile).
# Only those two lines are touched; every other OBS option in the file is kept.
function Ensure-GlobalIni {
    param([string]$configPath, [string]$collectionName)
    $globalIni = Join-Path $configPath "global.ini"
    try {
        $lines = New-Object 'System.Collections.Generic.List[string]'
        if (Test-Path $globalIni) {
            foreach ($l in [System.IO.File]::ReadAllLines($globalIni, $script:Utf8NoBom)) { $lines.Add($l) }
        }
        $changedName = Set-IniValue -Lines $lines -Section 'Basic' -Key 'SceneCollection' -Value $collectionName
        $changedFile = Set-IniValue -Lines $lines -Section 'Basic' -Key 'SceneCollectionFile' -Value $collectionName
        if (-not ($changedName -or $changedFile)) {
            Log-Info "[Config] global.ini already has SceneCollection=$collectionName"
            return $true
        }
        $iniText = ($lines -join "`r`n") + "`r`n"
        [System.IO.File]::WriteAllText($globalIni, $iniText, $script:Utf8NoBom)
        Log-OK "[Config] Updated global.ini with SceneCollection=$collectionName"
        return $true
    } catch {
        Log-Error "[Config] Could not update global.ini: $($_.Exception.Message)"
        return $false
    }
}

# ============================================================
# JSON TEMPLATE
# ============================================================
$script:SceneTemplate = @'
{
    "name": "{collection_name}",
    "sources": [
        {
            "prev_ver": 537001985,
            "name": "MPV-SW-Window",
            "uuid": "bed744e1-4c60-4eb0-bb28-34df2a1f9c1c",
            "id": "window_capture",
            "versioned_id": "window_capture",
            "settings": { "window": "MPV-SW-Capture:mpv:mpv.exe", "method": 2 },
            "mixers": 255, "sync": 0, "flags": 0, "volume": 1.0, "balance": 0.5,
            "enabled": true, "muted": false, "push-to-mute": false, "push-to-mute-delay": 0,
            "push-to-talk": false, "push-to-talk-delay": 0,
            "hotkeys": { "libobs.mute": [], "libobs.unmute": [], "libobs.push-to-mute": [], "libobs.push-to-talk": [] },
            "deinterlace_mode": 0, "deinterlace_field_order": 0, "monitoring_type": 0, "private_settings": {}
        },
        {
            "prev_ver": 537001985,
            "name": "MPV-SW-Audio",
            "uuid": "f61e952f-2148-41a4-b02c-f4b9b1347ddf",
            "id": "audio_capture",
            "versioned_id": "audio_capture",
            "settings": { "executable_list": [ { "hidden": false, "selected": false, "value": "ffplay.exe", "uuid": "23777547-c201-4606-9ad3-cf22b24f0a04" } ], "active_session_list": "" },
            "mixers": 255, "sync": 0, "flags": 0, "volume": 1.0, "balance": 0.5,
            "enabled": true, "muted": false, "push-to-mute": false, "push-to-mute-delay": 0,
            "push-to-talk": false, "push-to-talk-delay": 0,
            "hotkeys": { "libobs.mute": [], "libobs.unmute": [], "libobs.push-to-mute": [], "libobs.push-to-talk": [], "hotkey_start": [], "hotkey_stop": [] },
            "deinterlace_mode": 0, "deinterlace_field_order": 0, "monitoring_type": 0, "private_settings": {}
        },
        {
            "prev_ver": 537001985,
            "name": "Escena",
            "uuid": "f928b26f-e8c8-418d-97f4-e7c5444ad7f3",
            "id": "scene",
            "versioned_id": "scene",
            "settings": {
                "id_counter": 3, "custom_size": false,
                "items": [
                    {
                        "name": "MPV-SW-Window",
                        "source_uuid": "bed744e1-4c60-4eb0-bb28-34df2a1f9c1c",
                        "visible": true,
                        "locked": false,
                        "rot": 0.0,
                        "align": 5,
                        "bounds_type": 0,
                        "bounds_align": 0,
                        "bounds_crop": false,
                        "crop_left": 0,
                        "crop_top": 0,
                        "crop_right": 0,
                        "crop_bottom": 0,
                        "id": 2,
                        "group_item_backup": false,
                        "pos": {
                            "x": 0.0,
                            "y": 0.0
                        },
                        "scale": {
                            "x": 1.0,
                            "y": 1.0
                        },
                        "bounds": {
                            "x": 0.0,
                            "y": 0.0
                        },
                        "scale_filter": "disable",
                        "blend_method": "default",
                        "blend_type": "normal",
                        "show_transition": {
                            "duration": 300
                        },
                        "hide_transition": {
                            "duration": 300
                        },
                        "private_settings": {}
                    },
                    {
                        "name": "MPV-SW-Audio",
                        "source_uuid": "f61e952f-2148-41a4-b02c-f4b9b1347ddf",
                        "visible": true,
                        "locked": false,
                        "rot": 0.0,
                        "align": 5,
                        "bounds_type": 0,
                        "bounds_align": 0,
                        "bounds_crop": false,
                        "crop_left": 0,
                        "crop_top": 0,
                        "crop_right": 0,
                        "crop_bottom": 0,
                        "id": 3,
                        "group_item_backup": false,
                        "pos": {
                            "x": 0.0,
                            "y": 0.0
                        },
                        "scale": {
                            "x": 1.0,
                            "y": 1.0
                        },
                        "bounds": {
                            "x": 0.0,
                            "y": 0.0
                        },
                        "scale_filter": "disable",
                        "blend_method": "default",
                        "blend_type": "normal",
                        "show_transition": {
                            "duration": 300
                        },
                        "hide_transition": {
                            "duration": 300
                        },
                        "private_settings": {}
                    }
                ]
            },
            "mixers": 0, "sync": 0, "flags": 0, "volume": 1.0, "balance": 0.5,
            "enabled": true, "muted": false, "push-to-mute": false, "push-to-mute-delay": 0,
            "push-to-talk": false, "push-to-talk-delay": 0,
            "hotkeys": { "OBSBasic.SelectScene": [], "libobs.show_scene_item.2": [], "libobs.hide_scene_item.2": [], "libobs.show_scene_item.3": [], "libobs.hide_scene_item.3": [] },
            "deinterlace_mode": 0, "deinterlace_field_order": 0, "monitoring_type": 0, "canvas_uuid": "6c69626f-6273-4c00-9d88-c5136d61696e", "private_settings": {}
        }
    ],
    "groups": [],
    "scene_order": [ { "name": "Escena" } ],
    "current_scene": "Escena",
    "current_program_scene": "Escena",
    "canvases": [],
    "current_transition": "Desvanecimiento",
    "transition_duration": 300,
    "transitions": [],
    "quick_transitions": [],
    "saved_projectors": [],
    "preview_locked": false,
    "scaling_enabled": false,
    "scaling_level": -20,
    "scaling_off_x": 0.0,
    "scaling_off_y": 0.0,
    "modules": {
        "captions": { "source": "", "enabled": false, "lang_id": 2058, "provider": "mssapi" },
        "output-timer": {
            "streamTimerHours": 0,
            "streamTimerMinutes": 0,
            "streamTimerSeconds": 0,
            "recordTimerHours": 0,
            "recordTimerMinutes": 0,
            "recordTimerSeconds": 0,
            "autoStartStreamTimer": false,
            "autoStartRecordTimer": false,
            "pauseRecordTimer": false
        },
        "auto-scene-switcher": { "interval": 300, "non_matching_scene": "", "switch_if_not_matching": false, "active": false, "switches": [] },
        "scripts-tool": []
    },
    "version": 1
}
'@

# ============================================================
# OSD STREAMER MODE
# ============================================================
function Get-OSDStatus {
    $confPath = Join-Path $script:RootDir "mpv.conf"
    if (-not (Test-Path $confPath)) { return @{ enabled = $false; value = 1000 } }
    try {
        $lines = Get-Content $confPath -Encoding UTF8
        foreach ($line in $lines) {
            if ($line -match '^\s*osd-duration\s*=\s*(\d+)') {
                $val = [int]$Matches[1]
                return @{ enabled = ($val -eq 0); value = $val }
            }
        }
    } catch {}
    return @{ enabled = $false; value = 1000 }
}

function Set-OSDStatus {
    param([int]$newValue)
    $confPath = Join-Path $script:RootDir "mpv.conf"
    if (-not (Test-Path $confPath)) {
        [System.IO.File]::WriteAllText($confPath, "osd-duration=$newValue", $script:Utf8NoBom)
        return
    }
    try {
        $content = [System.IO.File]::ReadAllText($confPath, [System.Text.Encoding]::UTF8)
        if ($content -match '(?m)^\s*osd-duration\s*=\s*\d+') {
            $content = $content -replace '(?m)^\s*osd-duration\s*=\s*\d+', "osd-duration=$newValue"
        } else {
            if ($content -and -not $content.EndsWith("`r`n") -and -not $content.EndsWith("`n")) { $content += "`r`n" }
            $content += "osd-duration=$newValue"
        }
        [System.IO.File]::WriteAllText($confPath, $content, $script:Utf8NoBom)
    } catch { throw $_.Exception.Message }
}

# ============================================================
# SCENE INSTALLATION
# ============================================================
function Install-NewSceneCollection {
    param([string]$collectionName)
    if (-not $script:OBSRoot) { Log-Error "[New] OBS not found. Please select OBS folder first."; return $false }
    $configPath = Get-OBSUserConfig
    if (-not $configPath) { Log-Error "[New] Could not find OBS config folder."; return $false }
    if (-not $collectionName) { $collectionName = "MPVSWCapture" }
    $scenesDir = Join-Path $configPath "basic\scenes"
    if (-not (Test-Path $scenesDir)) { New-Item -ItemType Directory -Path $scenesDir -Force | Out-Null; Log-Info "[New] Created scenes directory" }
    $jsonPath = Join-Path $scenesDir "$collectionName.json"
    if (Test-Path $jsonPath) {
        $counter = 1
        while (Test-Path $jsonPath) {
            $newName = "$collectionName-$counter"
            $jsonPath = Join-Path $scenesDir "$newName.json"
            $counter++
        }
        Log-Info "[New] File exists, using $newName"
        $collectionName = $newName
    }
    Log-Info "[New] Creating new collection: $collectionName"
    try {
        $templateContent = $script:SceneTemplate -replace '{collection_name}', $collectionName
        [System.IO.File]::WriteAllText($jsonPath, $templateContent, $script:Utf8NoBom)
        Log-OK "[JSON] Template saved: $jsonPath"
        $content = Get-Content $jsonPath -Encoding UTF8 -Raw
        if ($content) { Log-OK "[JSON] File size: $($content.Length) bytes" } else { Log-Error "[JSON] File appears empty after saving."; return $false }
        if (-not (Ensure-GlobalIni -configPath $configPath -collectionName $collectionName)) {
            Log-WarnT "LogSceneNoAutoSelect"
        }
        Log-OKT "LogSceneInstalled"
        [System.Windows.MessageBox]::Show(([string]::Format((T "MsgSceneInstalled"), $collectionName)), (T "Title"), 'OK', 'Information') | Out-Null
        return $true
    } catch {
        Log-ErrorT "LogSceneErr" @($_.Exception.Message)
        return $false
    }
}

function Add-SourcesToCollection {
    param([string]$collectionName, [string]$sceneName)
    if (-not $script:OBSRoot) { Log-Error "[Add] OBS not found. Please select OBS folder first."; return $false }
    $jsonPath = Get-ScenesJsonPathForCollection -collectionName $collectionName
    if (-not $jsonPath -or -not (Test-Path $jsonPath)) { Log-Error "[Add] Scene collection '$collectionName' not found."; return $false }
    Log-Info "[Add] Modifying: $jsonPath"
    $backup = $jsonPath + ".backup"
    Copy-Item $jsonPath $backup -Force
    Log-OK "[Add] Backup created: $backup"
    try {
        $jsonContent = Get-Content $jsonPath -Encoding UTF8 -Raw
        if ([string]::IsNullOrWhiteSpace($jsonContent)) { Log-Error "[Add] JSON file is empty."; return $false }
        $json = $jsonContent | ConvertFrom-Json
        $isOldFormat = ($json.PSObject.Properties.Name -contains "name" -and $json.PSObject.Properties.Name -contains "sources")
        $hasScenes = ($json.PSObject.Properties.Name -contains "scenes")
        $template = $script:SceneTemplate | ConvertFrom-Json
        $templateSources = $template.sources
        $sourceNames = @("MPV-SW-Window", "MPV-SW-Audio")
        $sourcesToAdd = @()
        foreach ($src in $templateSources) { if ($sourceNames -contains $src.name) { $sourcesToAdd += $src } }
        if ($sourcesToAdd.Count -eq 0) { Log-Error "[Add] No sources found in template."; return $false }
        if ($isOldFormat) {
            $currentSources = $json.sources
            $existingNames = @()
            foreach ($src in $currentSources) { $existingNames += $src.name }
            $sceneSource = $null
            foreach ($src in $currentSources) { if ($src.id -eq "scene") { $sceneSource = $src; break } }
            if (-not $sceneSource) { Log-Error "[Add] No scene source found in this collection."; return $false }
            if (-not $sceneSource.settings) { $sceneSource | Add-Member -MemberType NoteProperty -Name "settings" -Value @{} -Force }
            if (-not $sceneSource.settings.items) { $sceneSource.settings | Add-Member -MemberType NoteProperty -Name "items" -Value @() -Force }
            $nextId = $sceneSource.settings.items.Count
            if ($sceneSource.settings.id_counter) { $nextId = $sceneSource.settings.id_counter }
            $addedCount = 0
            foreach ($newSrc in $sourcesToAdd) {
                if ($existingNames -notcontains $newSrc.name) {
                    $newUuid = [guid]::NewGuid().ToString()
                    $newSrc.uuid = $newUuid
                    $currentSources += $newSrc
                    $existingNames += $newSrc.name
                    $newItem = [PSCustomObject]@{
                        name = $newSrc.name; source_uuid = $newUuid; visible = $true; locked = $false;
                        rot = 0.0; align = 5; bounds_type = 0; bounds_align = 0; bounds_crop = $false;
                        crop_left = 0; crop_top = 0; crop_right = 0; crop_bottom = 0; id = $nextId;
                        group_item_backup = $false; pos = @{ x = 0.0; y = 0.0 }; scale = @{ x = 1.0; y = 1.0 };
                        bounds = @{ x = 0.0; y = 0.0 }; scale_filter = "disable"; blend_method = "default";
                        blend_type = "normal"; show_transition = @{ duration = 300 }; hide_transition = @{ duration = 300 };
                        private_settings = @{}
                    }
                    $sceneSource.settings.items += $newItem
                    $nextId++
                    $addedCount++
                    Log-Info "[Add] Added source: $($newSrc.name) with UUID $newUuid"
                } else { Log-Info "[Add] Source already exists: $($newSrc.name)" }
            }
            $sceneSource.settings.id_counter = $nextId
            $json.sources = $currentSources
            if (-not $json.current_scene) { $json.current_scene = $sceneSource.name; $json.current_program_scene = $sceneSource.name }
        } elseif ($hasScenes) {
            if (-not $json.scenes -or $json.scenes.Count -eq 0) { Log-Error "[Add] No scenes found in JSON."; return $false }
            $targetScene = $null
            if ($sceneName) { $targetScene = $json.scenes | Where-Object { $_.name -eq $sceneName } | Select-Object -First 1 }
            if (-not $targetScene) { $targetScene = $json.scenes | Where-Object { $_.name -eq $json.current_scene } | Select-Object -First 1 }
            if (-not $targetScene) { $targetScene = $json.scenes[0] }
            if (-not $targetScene.sources) { $targetScene | Add-Member -MemberType NoteProperty -Name "sources" -Value @() -Force }
            $existingNames = @()
            foreach ($src in $targetScene.sources) { $existingNames += $src.name }
            $addedCount = 0
            foreach ($newSrc in $sourcesToAdd) {
                if ($existingNames -notcontains $newSrc.name) {
                    $newUuid = [guid]::NewGuid().ToString()
                    $newSrc.uuid = $newUuid
                    $targetScene.sources += $newSrc
                    $existingNames += $newSrc.name
                    $addedCount++
                    Log-Info "[Add] Added source: $($newSrc.name) with UUID $newUuid"
                } else { Log-Info "[Add] Source already exists: $($newSrc.name)" }
            }
            $json.current_scene = $targetScene.name
            $json.current_program_scene = $targetScene.name
        } else { Log-Error "[Add] Unknown JSON format."; return $false }
        if ($addedCount -eq 0) { Log-Info "[Add] No new sources to add." }
        $jsonString = $json | ConvertTo-Json -Depth 10
        [System.IO.File]::WriteAllText($jsonPath, $jsonString, $script:Utf8NoBom)
        Log-OK "[Add] JSON saved successfully."
        Log-OKT "LogSceneAdd" @($collectionName)
        return $true
    } catch {
        Log-Error "[Add] Error: $($_.Exception.Message)"
        return $false
    }
}

# ============================================================
# BACKUP AND RESTORE
# ============================================================
function Backup-OBSConfiguration {
    param([string]$obsRoot)
    $configPath = Get-OBSUserConfig
    if (-not $configPath) { Log-Error "[Backup] Could not find OBS config folder."; return $false }
    $backupDir = Get-BackupDir
    if (-not $backupDir) { Log-Error "[Backup] Could not prepare the backup folder."; return $false }
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $backupFile = Join-Path $backupDir "obs_backup_$timestamp.zip"
    Log-InfoT "LogBackupStart"
    Log-Info "[Backup] Config path: $configPath"
    $filesToBackup = @()
    $globalIni = Join-Path $configPath "global.ini"
    $userIni = Join-Path $configPath "user.ini"
    if (Test-Path $globalIni) { $filesToBackup += $globalIni; Log-Info "[Backup] Adding: $globalIni" } else { Log-Warn "[Backup] global.ini not found." }
    if (Test-Path $userIni) { $filesToBackup += $userIni; Log-Info "[Backup] Adding: $userIni" } else { Log-Warn "[Backup] user.ini not found." }
    $scenesDir = Join-Path $configPath "basic\scenes"
    if (Test-Path $scenesDir) {
        $sceneFiles = Get-ChildItem -Path $scenesDir -Filter "*.json"
        if ($sceneFiles.Count -eq 0) { Log-Warn "[Backup] No .json files found in $scenesDir" }
        else { foreach ($file in $sceneFiles) { $filesToBackup += $file.FullName; Log-Info "[Backup] Adding scene file: $($file.Name)" } }
    } else { Log-Warn "[Backup] Scenes directory not found: $scenesDir" }
    if ($filesToBackup.Count -eq 0) { Log-Error "[Backup] No files found to backup. Aborting."; return $false }
    Log-Info "[Backup] Total files to backup: $($filesToBackup.Count)"
    try {
        $tempDir = Join-Path $env:TEMP "obs_backup_temp_$([guid]::NewGuid().ToString().Substring(0,8))"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        foreach ($file in $filesToBackup) {
            $relativePath = $file.Substring($configPath.Length + 1)
            $destFile = Join-Path $tempDir $relativePath
            $destDir = Split-Path -Parent $destFile
            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
            Copy-Item -Path $file -Destination $destFile -Force
        }
        Compress-Archive -Path "$tempDir\*" -DestinationPath $backupFile -CompressionLevel Optimal -Force
        if (Test-Path $tempDir) { Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue }
        if (Test-Path $backupFile) {
            $zipSize = (Get-Item $backupFile).Length
            Log-OK "[Backup] ZIP created: $backupFile (Size: $([math]::Round($zipSize/1KB, 2)) KB)"
            return $backupFile
        } else { Log-Error "[Backup] ZIP file not created."; return $false }
    } catch {
        Log-ErrorT "LogBackupErr" @($_.Exception.Message)
        return $false
    }
}

# Puts back the original OBS files after a failed restore: first from the temporary copy, then from the security backup zip
function Restore-ExistingOBSFiles {
    param([string]$SourceDir, [string]$SecurityZip, [string]$ConfigPath)
    try {
        if (-not (Test-Path $SourceDir) -or @(Get-ChildItem -Path $SourceDir -Recurse -File).Count -eq 0) { return $true }
        Copy-Item -Path (Join-Path $SourceDir '*') -Destination $ConfigPath -Recurse -Force -ErrorAction Stop
        Log-Info "[Restore] Original files restored from the temporary copy."
        return $true
    } catch { Log-Error "[Restore] Could not restore the original files from the temporary copy: $($_.Exception.Message)" }
    try {
        if ($SecurityZip -and (Test-Path $SecurityZip)) {
            Expand-Archive -Path $SecurityZip -DestinationPath $ConfigPath -Force -ErrorAction Stop
            Log-Info "[Restore] Original files restored from the security backup."
            return $true
        }
    } catch { Log-Error "[Restore] Could not restore the original files from the security backup: $($_.Exception.Message)" }
    Log-Error "[Restore] The original files could NOT be restored automatically. Security backup: $SecurityZip"
    return $false
}

function Restore-OBSConfiguration {
    param([string]$zipPath)
    $configPath = Get-OBSUserConfig
    if (-not $configPath) { Log-Error "[Restore] Could not find OBS config folder."; return $false }
    if (-not (Test-Path $zipPath)) { Log-Error "[Restore] ZIP file not found: $zipPath"; return $false }
    Log-InfoT "LogRestoreStart" @($zipPath)
    Log-Info "[Restore] Config path: $configPath"
    Log-Info "[Restore] ZIP file size: $([math]::Round((Get-Item $zipPath).Length/1KB, 2)) KB"
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $backupDir = Get-BackupDir
    if (-not $backupDir) { Log-Error "[Restore] Could not prepare the backup folder for the security backup."; return $false }
    $securityBackup = Join-Path $backupDir "pre_restore_backup_$timestamp.zip"
    $filesToBackup = @()
    $globalIni = Join-Path $configPath "global.ini"
    $userIni = Join-Path $configPath "user.ini"
    if (Test-Path $globalIni) { $filesToBackup += $globalIni }
    if (Test-Path $userIni) { $filesToBackup += $userIni }
    $scenesDir = Join-Path $configPath "basic\scenes"
    if (Test-Path $scenesDir) { Get-ChildItem -Path $scenesDir -Filter "*.json" | ForEach-Object { $filesToBackup += $_.FullName } }
    if ($filesToBackup.Count -gt 0) {
        try {
            $tempDir = Join-Path $env:TEMP "pre_restore_backup_temp_$([guid]::NewGuid().ToString().Substring(0,8))"
            New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
            foreach ($file in $filesToBackup) {
                $relativePath = $file.Substring($configPath.Length + 1)
                $destFile = Join-Path $tempDir $relativePath
                $destDir = Split-Path -Parent $destFile
                if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
                Copy-Item -Path $file -Destination $destFile -Force
            }
            Compress-Archive -Path "$tempDir\*" -DestinationPath $securityBackup -CompressionLevel Optimal -Force
            if (Test-Path $tempDir) { Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue }
            Log-Info "[Restore] Security backup created: $securityBackup"
        } catch { Log-Warn "[Restore] Could not create security backup: $($_.Exception.Message)" }
    }
    $backupExistingDir = Join-Path $env:TEMP "obs_existing_backup_$([guid]::NewGuid().ToString().Substring(0,8))"
    try { New-Item -ItemType Directory -Path $backupExistingDir -Force -ErrorAction Stop | Out-Null }
    catch { Log-Error "[Restore] Could not create temporary folder: $($_.Exception.Message)"; return $false }
    $filesToMove = @()
    if (Test-Path $globalIni) { $filesToMove += $globalIni }
    if (Test-Path $userIni) { $filesToMove += $userIni }
    if (Test-Path $scenesDir) { Get-ChildItem -Path $scenesDir -Recurse -File | ForEach-Object { $filesToMove += $_.FullName } }
    $moveFailed = 0
    foreach ($file in $filesToMove) {
        $rel = $file.Substring($configPath.Length + 1)
        $dest = Join-Path $backupExistingDir $rel
        $destDir = Split-Path -Parent $dest
        try {
            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force -ErrorAction Stop | Out-Null }
            Move-Item -Path $file -Destination $dest -Force -ErrorAction Stop
            Log-Info "[Restore] Moved existing: $rel -> $dest"
        } catch {
            $moveFailed++
            Log-Error "[Restore] Could not move existing file '$rel': $($_.Exception.Message)"
        }
    }
    if ($moveFailed -gt 0) {
        Log-Error "[Restore] $moveFailed existing file(s) could not be moved (is OBS still open?). Restore aborted."
        if (Restore-ExistingOBSFiles -SourceDir $backupExistingDir -SecurityZip $securityBackup -ConfigPath $configPath) {
            Remove-Item -Recurse -Force $backupExistingDir -ErrorAction SilentlyContinue
        } else { Log-Warn "[Restore] Original files kept in: $backupExistingDir" }
        return $false
    }
    try {
        Log-Info "[Restore] Extracting ZIP directly to $configPath..."
        Expand-Archive -Path $zipPath -DestinationPath $configPath -Force -ErrorAction Stop
        Log-OK "[Restore] ZIP extracted successfully."
    } catch {
        Log-Error "[Restore] Failed to extract ZIP: $($_.Exception.Message)"
        Log-Warn "[Restore] Restoring the original files..."
        if (Restore-ExistingOBSFiles -SourceDir $backupExistingDir -SecurityZip $securityBackup -ConfigPath $configPath) {
            Remove-Item -Recurse -Force $backupExistingDir -ErrorAction SilentlyContinue
        } else { Log-Warn "[Restore] Original files kept in: $backupExistingDir" }
        return $false
    }
    $verifyGlobal = Join-Path $configPath "global.ini"
    $verifyUser = Join-Path $configPath "user.ini"
    $verifyScenes = Join-Path $configPath "basic\scenes"
    $allOk = $true
    if (Test-Path $verifyGlobal) { Log-OK "[Restore] Verified: global.ini exists" } else { Log-Error "[Restore] global.ini missing!"; $allOk = $false }
    if (Test-Path $verifyUser) { Log-OK "[Restore] Verified: user.ini exists" } else { Log-Error "[Restore] user.ini missing!"; $allOk = $false }
    if (Test-Path $verifyScenes) {
        $sceneCount = (Get-ChildItem -Path $verifyScenes -Filter "*.json").Count
        Log-OK "[Restore] Verified: $sceneCount scene file(s)"
    } else { Log-Error "[Restore] basic\scenes missing!"; $allOk = $false }
    if (Test-Path $backupExistingDir) { Remove-Item -Recurse -Force $backupExistingDir -ErrorAction SilentlyContinue }
    if ($allOk) { Log-OKT "LogRestoreOK"; return $true } else { Log-Warn "[Restore] Some files may not have been restored."; return $false }
}

# ============================================================
# PLUGIN FUNCTIONS
# ============================================================
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Download-FileSecure {
    param([string]$url, [string]$out)
    try {
        $client = New-Object System.Net.WebClient
        $client.Headers.Add("User-Agent", "MPV-SW-Capture-StreamManager/1.0")
        $client.DownloadFile($url, $out)
        return $true
    } catch { Log-Error $_.Exception.Message; return $false }
}

function Install-WinCaptureAudio {
    param([string]$obsRoot)
    $dll = Join-Path $obsRoot "obs-plugins\64bit\win-capture-audio.dll"
    if (Test-Path $dll) {
        Log-OKT "LogPluginFound"
        $script:lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginFound")
        $script:lPluginStatus.Foreground = $script:SUCCESS
        return $true
    }
    Log-InfoT "LogPluginDL"
    $repoOwner = "bozbez"
    $repoName = "win-capture-audio"
    $apiUrl = "https://api.github.com/repos/$repoOwner/$repoName/releases"
    $releasesPage = "https://github.com/$repoOwner/$repoName/releases"
    try {
        $headers = @{ 'User-Agent' = 'MPV-SW-Capture-StreamManager/1.0'; 'Accept' = 'application/vnd.github+json' }
        Log-Info "[Plugin] Fetching releases from GitHub API..."
        $response = Invoke-RestMethod -Uri $apiUrl -Headers $headers -Method Get -TimeoutSec 10
        if (-not $response -or $response.Count -eq 0) { Log-Error "[Plugin] No releases found."; return $false }
        $latestRelease = $response[0]
        Log-Info "[Plugin] Latest release: $($latestRelease.name)"
        if (-not $latestRelease.assets) { Log-Error "[Plugin] No assets found."; return $false }
        $asset = $latestRelease.assets | Where-Object { $_.name -match '\.zip$' -and $_.name -match 'win-capture-audio' } | Select-Object -First 1
        if (-not $asset) { Log-Error "[Plugin] No .zip asset found."; return $false }
        $downloadUrl = $asset.browser_download_url
        Log-Info "[Plugin] Download URL: $downloadUrl"
        $tempDir = Join-Path $env:TEMP "win-capture-audio-install"
        if (Test-Path $tempDir) { Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue }
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        $zipPath = Join-Path $tempDir $asset.name
        Log-Info "[Plugin] Downloading: $($asset.name) ($([math]::Round($asset.size/1MB, 2)) MB)"
        if (-not (Download-FileSecure $downloadUrl $zipPath)) { Log-Error "[Plugin] Download failed."; return $false }
        if (-not (Test-Path $zipPath) -or (Get-Item $zipPath).Length -eq 0) { Log-Error "[Plugin] Downloaded file is empty."; return $false }
        Log-Info "[Plugin] Downloaded $((Get-Item $zipPath).Length) bytes"
        Log-InfoT "LogPluginExtract"
        $extractPath = Join-Path $tempDir "extracted"
        New-Item -ItemType Directory -Path $extractPath -Force | Out-Null
        try { Expand-Archive -Path $zipPath -DestinationPath $extractPath -Force -ErrorAction Stop }
        catch { Log-Error "[Plugin] Failed to extract ZIP: $($_.Exception.Message)"; return $false }
        $foundDll = Get-ChildItem -Path $extractPath -Recurse -Filter "win-capture-audio.dll" -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $foundDll) { Log-Error "[Plugin] win-capture-audio.dll not found in extracted files."; return $false }
        Log-Info "[Plugin] Found DLL at: $($foundDll.FullName)"
        $dllDir = $foundDll.Directory
        $rootExtract = $null
        $currentDir = $dllDir
        while ($currentDir -and $currentDir.FullName -ne $extractPath) {
            if (Test-Path (Join-Path $currentDir.FullName "obs-plugins")) { $rootExtract = $currentDir.FullName; break }
            $currentDir = $currentDir.Parent
        }
        if (-not $rootExtract) {
            $parent = $dllDir.Parent.Parent
            if ($parent -and $parent.Name -eq "obs-plugins") { $rootExtract = $parent.Parent.FullName }
            else { $rootExtract = $extractPath }
        }
        $files = @(Get-ChildItem -Path $rootExtract -Recurse -File)
        $copiedCount = 0
        $failedCount = 0
        foreach ($file in $files) {
            $relativePath = $file.FullName.Substring($rootExtract.Length + 1)
            if ([string]::IsNullOrEmpty($relativePath)) { continue }
            $destFile = Join-Path $obsRoot $relativePath
            $destDir = Split-Path -Parent $destFile
            try {
                if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force -ErrorAction Stop | Out-Null }
                Copy-Item -Path $file.FullName -Destination $destFile -Force -ErrorAction Stop
                $copiedCount++
            } catch {
                $failedCount++
                Log-Error "[Plugin] Could not copy '$relativePath': $($_.Exception.Message)"
            }
        }
        Log-Info "[Plugin] Copied $copiedCount of $($files.Count) files to OBS root"
        if ($failedCount -gt 0) {
            Log-Error "[Plugin] $failedCount file(s) could not be copied. If OBS is in Program Files, close OBS and run this tool as administrator."
            $script:lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginNotFound")
            $script:lPluginStatus.Foreground = $script:ERROR_C
            if (Test-Path $tempDir) { Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue }
            return $false
        }
        $finalDll = Join-Path $obsRoot "obs-plugins\64bit\win-capture-audio.dll"
        if (Test-Path $finalDll) {
            Log-OKT "LogPluginOK"
            $script:lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginOK")
            $script:lPluginStatus.Foreground = $script:SUCCESS
            if (Test-Path $tempDir) { Remove-Item -Recurse -Force $tempDir -ErrorAction SilentlyContinue }
            return $true
        } else {
            Log-Error "[Plugin] Plugin DLL not found after extraction. Expected: $finalDll"
            return $false
        }
    } catch {
        $errorMsg = $_.Exception.Message
        $statusCode = $null
        if ($_.Exception.Response) { try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {} }
        if ($errorMsg -match "429" -or $errorMsg -match "rate limit" -or $statusCode -eq 429) { Log-Error "[Plugin] GitHub API rate limit reached. Wait a few minutes." }
        elseif ($errorMsg -match "403" -or $statusCode -eq 403) { Log-Error "[Plugin] GitHub API access denied (403)." }
        elseif ($errorMsg -match "404" -or $statusCode -eq 404) {
            Log-Error "[Plugin] Plugin not found. Opening releases page..."
            try { Start-Process $releasesPage } catch {}
        } else { Log-Error "[Plugin] Error: $errorMsg" }
        $script:lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginNotFound")
        $script:lPluginStatus.Foreground = $script:ERROR_C
        return $false
    }
}

function Uninstall-WinCaptureAudio {
    param([string]$obsRoot)
    $dllPath = Join-Path $obsRoot "obs-plugins\64bit\win-capture-audio.dll"
    $pluginDir = Join-Path $obsRoot "obs-plugins\64bit"
    $dataDir = Join-Path $obsRoot "data\obs-plugins\win-capture-audio"
    $uninstalled = $false
    if (Test-Path $dllPath) {
        try {
            Remove-Item -Path $dllPath -Force -ErrorAction Stop
            Log-Info "[Uninstall] Removed DLL: $dllPath"
            $uninstalled = $true
        } catch {
            Log-Error "[Uninstall] Could not remove DLL: $($_.Exception.Message)"
        }
    }
    if (Test-Path $dataDir) {
        try {
            Remove-Item -Path $dataDir -Recurse -Force -ErrorAction Stop
            Log-Info "[Uninstall] Removed data folder: $dataDir"
            $uninstalled = $true
        } catch {
            Log-Error "[Uninstall] Could not remove data folder: $($_.Exception.Message)"
        }
    }
    $pluginFolder = Join-Path $pluginDir "win-capture-audio"
    if (Test-Path $pluginFolder) {
        try {
            Remove-Item -Path $pluginFolder -Recurse -Force -ErrorAction Stop
            Log-Info "[Uninstall] Removed plugin folder: $pluginFolder"
            $uninstalled = $true
        } catch {
            Log-Error "[Uninstall] Could not remove plugin folder: $($_.Exception.Message)"
        }
    }
    if ($uninstalled) {
        Log-OKT "LogPluginUninstalled"
        $script:lPluginStatus.Foreground = $script:ERROR_C
        $script:lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginNotFound")
        return $true
    } else { Log-Warn "[Uninstall] No plugin files found to remove."; return $false }
}

# ============================================================
# WPF WINDOW
# ============================================================
$stylesXaml = @'
    <Style x:Key="BtnPrimary" TargetType="Button">
      <Setter Property="Foreground" Value="#28261E"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8">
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
      <Setter Property="Foreground" Value="#F5F0E1"/>
      <Setter Property="Background" Value="#464236"/>
      <Setter Property="BorderBrush" Value="#FFD700"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8">
              <Grid>
                <Border x:Name="hv" Background="#FFFFFF" Opacity="0" CornerRadius="7" IsHitTestVisible="False"/>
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
      <Setter Property="Foreground" Value="#B4AA96"/>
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
                <Setter TargetName="bd" Property="Background" Value="#37342A"/>
                <Setter Property="Foreground" Value="#F5F0E1"/>
              </Trigger>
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
                <Setter TargetName="bd" Property="Background" Value="#FF6464"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="#F5F0E1"/>
    </Style>

    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="#F5F0E1"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <StackPanel Orientation="Horizontal">
              <Border x:Name="box" Width="14" Height="14" Background="#37342A" BorderBrush="#B4AA96" BorderThickness="1" CornerRadius="7" Margin="0,0,6,0">
                <Ellipse x:Name="check" Width="6" Height="6" Fill="#FFD700" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
              </Border>
              <ContentPresenter VerticalAlignment="Center"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="BorderBrush" Value="#FFD700"/>
                <Setter TargetName="check" Property="Visibility" Value="Visible"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ComboBox">
      <Setter Property="Background" Value="#37342A"/>
      <Setter Property="Foreground" Value="#F5F0E1"/>
      <Setter Property="BorderBrush" Value="#B4AA96"/>
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBox">
            <Grid>
              <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6"/>
              <ToggleButton x:Name="ToggleButton" Background="Transparent" BorderThickness="0" IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}" ClickMode="Press">
                <ToggleButton.Template>
                  <ControlTemplate TargetType="ToggleButton">
                    <Border Background="Transparent"/>
                  </ControlTemplate>
                </ToggleButton.Template>
              </ToggleButton>
              <ContentPresenter x:Name="ContentSite" IsHitTestVisible="False" Content="{TemplateBinding SelectionBoxItem}" ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}" Margin="8,0,24,0" VerticalAlignment="Center" HorizontalAlignment="Left"/>
              <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="#B4AA96" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,8,0" IsHitTestVisible="False"/>
              <Popup x:Name="PART_Popup" AllowsTransparency="True" Placement="Bottom" IsOpen="{TemplateBinding IsDropDownOpen}" PopupAnimation="Slide">
                <Border Background="#37342A" BorderBrush="#B4AA96" BorderThickness="1" CornerRadius="6" Margin="0,2,0,0" MinWidth="{TemplateBinding ActualWidth}">
                  <ScrollViewer MaxHeight="200">
                    <ItemsPresenter/>
                  </ScrollViewer>
                </Border>
              </Popup>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="#F5F0E1"/>
      <Setter Property="Padding" Value="8,4"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBoxItem">
            <Border x:Name="bd" Background="Transparent" Padding="{TemplateBinding Padding}">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#464236"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#FFD700"/>
                <Setter Property="Foreground" Value="#28261E"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="8"/>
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
                        <Border Background="#5E5646" CornerRadius="4" Margin="2,0,2,0"/>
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
'@

$xamlMain = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="win" Title="FFPlay Stream Helper" Width="1020" Height="880"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI Variable Text, Segoe UI" UseLayoutRounding="True">
  <Window.Resources>
__STYLES__
  </Window.Resources>

  <Grid>
    <Border CornerRadius="16" Background="#28261E" BorderBrush="#37342A" BorderThickness="1">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="46"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>

        <!-- Title bar -->
        <Grid x:Name="titleBar" Grid.Row="0" Background="Transparent">
          <StackPanel Orientation="Horizontal" Margin="20,0,0,0" VerticalAlignment="Center">
            <Border x:Name="icoBadge" Width="18" Height="18" CornerRadius="5" Margin="0,0,10,0">
              <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                  <GradientStop Color="#FFD700" Offset="0"/>
                  <GradientStop Color="#F9A825" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
            </Border>
            <Image x:Name="icoImg" Width="18" Height="18" Margin="0,0,10,0" Visibility="Collapsed" RenderOptions.BitmapScalingMode="HighQuality"/>
            <TextBlock x:Name="lTitleBar" FontSize="12" FontWeight="SemiBold" Foreground="#B4AA96" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
            <Button x:Name="btnLang" Style="{StaticResource BtnGhost}" Width="46" Height="28" FontSize="11.5" FontWeight="SemiBold" Margin="0,0,8,0"/>
            <Button x:Name="btnMin" Style="{StaticResource BtnGhost}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE921;"/>
            <Button x:Name="btnX" Style="{StaticResource BtnGhostClose}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE8BB;"/>
          </StackPanel>
        </Grid>

        <!-- Content -->
        <Grid Grid.Row="1" Margin="20,0,20,20">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          
          <!-- Header -->
          <StackPanel Grid.Row="0" Margin="0,0,0,16">
            <TextBlock x:Name="lAppTitle" FontSize="28" FontWeight="Bold" Foreground="#FFD700"/>
            <TextBlock x:Name="lAppSub" FontSize="13" Foreground="#B4AA96" Margin="0,4,0,0"/>
            <TextBlock x:Name="lHeaderNote" FontSize="11" Foreground="#FBC02D" Margin="0,4,0,0"/>
          </StackPanel>

          <!-- Cards Grid -->
          <Grid Grid.Row="1" Margin="0,0,0,10">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="16"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="16"/>
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <!-- Card 1: OBS Installation -->
            <Border Grid.Row="0" Grid.Column="0" Background="#464236" CornerRadius="12" Padding="16">
              <StackPanel>
                <TextBlock x:Name="lS1Title" FontSize="13" FontWeight="Bold" Foreground="#FFD700" Margin="0,0,0,8"/>
                <TextBlock x:Name="lOBSDesc" FontSize="11" Foreground="#B4AA96" Margin="0,0,0,8"/>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,8">
                  <TextBlock x:Name="lModeChoice" FontSize="11" FontWeight="SemiBold" Foreground="#B4AA96" VerticalAlignment="Center" Margin="0,0,10,0"/>
                  <RadioButton x:Name="rbModeInstalled" GroupName="OBSMode" Margin="0,0,10,0"/>
                  <RadioButton x:Name="rbModePortable" GroupName="OBSMode"/>
                </StackPanel>
                <TextBlock x:Name="lOBSStatus" FontSize="12" FontWeight="Bold" Foreground="#B4AA96" Margin="0,0,0,4"/>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,4">
                  <TextBlock x:Name="lOBSPathLabel" FontSize="11" FontWeight="SemiBold" Foreground="#B4AA96" Width="80"/>
                  <TextBlock x:Name="lOBSPath" FontSize="11" Foreground="#F5F0E1" TextTrimming="CharacterEllipsis" Width="340"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,8">
                  <TextBlock x:Name="lOBSModeLabel" FontSize="11" FontWeight="SemiBold" Foreground="#B4AA96" Width="80"/>
                  <TextBlock x:Name="lOBSMode" FontSize="11" Foreground="#F5F0E1"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,8">
                  <Button x:Name="btnOBSBrowse" Style="{StaticResource BtnSecondary}" Height="28" Width="180" Margin="0,0,8,0" FontSize="11"/>
                  <Button x:Name="btnOBSOpen" Style="{StaticResource BtnSecondary}" Height="28" Width="110" FontSize="11"/>
                </StackPanel>
                <Button x:Name="btnOBSDL" Style="{StaticResource BtnPrimary}" Background="#FBC02D" Height="28" Margin="0,0,0,8" FontSize="11"/>
                <Button x:Name="btnOBSDLPortable" Style="{StaticResource BtnPrimary}" Background="#4285F4" Foreground="#FFFFFF" Height="28" Margin="0,0,0,8" FontSize="11"/>
                <StackPanel Orientation="Horizontal">
                  <TextBlock x:Name="lArchLabel" FontSize="11" FontWeight="SemiBold" Foreground="#B4AA96" VerticalAlignment="Center" Margin="0,0,10,0"/>
                  <RadioButton x:Name="rbArchX64" Content="x64" GroupName="Arch" IsChecked="True" Margin="0,0,10,0"/>
                  <RadioButton x:Name="rbArchArm64" Content="arm64" GroupName="Arch"/>
                </StackPanel>
              </StackPanel>
            </Border>

            <!-- Card 2: Plugin -->
            <Border Grid.Row="0" Grid.Column="2" Background="#464236" CornerRadius="12" Padding="16">
              <StackPanel>
                <TextBlock x:Name="lS2Title" FontSize="13" FontWeight="Bold" Foreground="#FFD700" Margin="0,0,0,8"/>
                <TextBlock x:Name="lPluginDesc" FontSize="11" Foreground="#B4AA96" Margin="0,0,0,8"/>
                <TextBlock x:Name="lPluginStatus" FontSize="12" FontWeight="Bold" Foreground="#B4AA96" Margin="0,0,0,8"/>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,8">
                  <Button x:Name="btnPluginCheck" Style="{StaticResource BtnSecondary}" Height="28" Width="130" Margin="0,0,8,0" FontSize="11"/>
                  <Button x:Name="btnPluginInstall" Style="{StaticResource BtnPrimary}" Background="#FFD700" Height="28" Width="130" Margin="0,0,8,0" FontSize="11"/>
                  <Button x:Name="btnPluginUninstall" Style="{StaticResource BtnPrimary}" Background="#FF6464" Foreground="#FFFFFF" Height="28" Width="130" FontSize="11"/>
                </StackPanel>
                <Button x:Name="btnPluginManual" Style="{StaticResource BtnPrimary}" Background="#F9A825" Height="28" Margin="0,0,0,16" FontSize="11"/>
                
                <TextBlock x:Name="lOSDTitle" FontSize="12" FontWeight="Bold" Foreground="#FFD700" Margin="0,0,0,4"/>
                <TextBlock x:Name="lOSDDesc" FontSize="11" Foreground="#B4AA96" Margin="0,0,0,4"/>
                <TextBlock x:Name="lOSDStatus" FontSize="12" FontWeight="Bold" Foreground="#B4AA96" Margin="0,0,0,8"/>
                <StackPanel Orientation="Horizontal">
                  <Button x:Name="btnOSDCheck" Style="{StaticResource BtnSecondary}" Height="28" Width="130" Margin="0,0,8,0" FontSize="11"/>
                  <Button x:Name="btnOSDActivate" Style="{StaticResource BtnPrimary}" Background="#FFD700" Height="28" Width="130" Margin="0,0,8,0" FontSize="11"/>
                  <Button x:Name="btnOSDDeactivate" Style="{StaticResource BtnPrimary}" Background="#FF6464" Foreground="#FFFFFF" Height="28" Width="130" FontSize="11"/>
                </StackPanel>
              </StackPanel>
            </Border>

            <!-- Card 3: Scene Configuration -->
            <Border Grid.Row="2" Grid.Column="0" Background="#464236" CornerRadius="12" Padding="16">
              <StackPanel>
                <TextBlock x:Name="lS3Title" FontSize="13" FontWeight="Bold" Foreground="#FFD700" Margin="0,0,0,8"/>
                <TextBlock x:Name="lSceneDesc" FontSize="11" Foreground="#F5F0E1" Margin="0,0,0,4"/>
                <TextBlock x:Name="lSceneNote" FontSize="11" FontWeight="Bold" Foreground="#F0D278" Margin="0,0,0,4"/>
                <TextBlock x:Name="lSceneNote2" FontSize="11" FontWeight="Bold" Foreground="#F0D278" Margin="0,0,0,8"/>
                <TextBlock x:Name="lSceneStatus" FontSize="12" FontWeight="Bold" Foreground="#B4AA96" Margin="0,0,0,8"/>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,8">
                  <TextBlock x:Name="lSceneLbl" FontSize="11" FontWeight="SemiBold" Foreground="#B4AA96" VerticalAlignment="Center" Width="140"/>
                  <ComboBox x:Name="cbScenes" Width="270" Height="26"/>
                </StackPanel>
                <Button x:Name="btnSceneNew" Style="{StaticResource BtnPrimary}" Background="#FFD700" Height="28" Margin="0,0,0,8" FontSize="11"/>
                <Button x:Name="btnSceneAdd" Style="{StaticResource BtnPrimary}" Background="#F9A825" Height="28" Margin="0,0,0,16" FontSize="11"/>
                <Button x:Name="btnBackup" Style="{StaticResource BtnPrimary}" Background="#4285F4" Foreground="#FFFFFF" Height="28" Margin="0,0,0,8" FontSize="11"/>
                <Button x:Name="btnRestore" Style="{StaticResource BtnPrimary}" Background="#48C774" Height="28" FontSize="11"/>
              </StackPanel>
            </Border>

            <!-- Card 4: Log -->
            <Border Grid.Row="2" Grid.Column="2" Background="#464236" CornerRadius="12" Padding="16">
              <Grid>
                <Grid.RowDefinitions>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="*"/>
                  <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <TextBlock x:Name="lCard4Title" Grid.Row="0" FontSize="13" FontWeight="Bold" Foreground="#FFD700" Margin="0,0,0,8"/>
                <Border Grid.Row="1" Background="#161510" CornerRadius="6" Padding="4" Margin="0,0,0,8">
                  <RichTextBox x:Name="rtbLog" Background="Transparent" BorderThickness="0" IsReadOnly="True" Foreground="#F5F0E1" FontFamily="Consolas" FontSize="11" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                    <RichTextBox.Resources>
                      <Style TargetType="Paragraph">
                        <Setter Property="Margin" Value="0,0,0,2"/>
                      </Style>
                    </RichTextBox.Resources>
                  </RichTextBox>
                </Border>
                <TextBlock x:Name="lStatus" Grid.Row="2" FontSize="11" Foreground="#B4AA96" TextWrapping="Wrap" Height="34"/>
              </Grid>
            </Border>
          </Grid>

          <!-- Bottom Audio Notice Banner -->
          <Border x:Name="pnlNotice" Grid.Row="2" Background="#37342A" BorderBrush="#B4AA96" BorderThickness="1" CornerRadius="8" Padding="14,10" Margin="0,4,0,0" MinHeight="44" VerticalAlignment="Bottom">
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock x:Name="lAudioNotice" FontSize="12" FontWeight="Bold" Foreground="#F5F0E1" VerticalAlignment="Center" TextWrapping="Wrap"/>
              <Button x:Name="btnSwitchFfplay" Grid.Column="1" Style="{StaticResource BtnPrimary}" Background="#FFD700" Height="28" Width="200" FontSize="11" Margin="12,0,0,0" Visibility="Collapsed"/>
            </Grid>
          </Border>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

$xaml = $xamlMain.Replace('__STYLES__', $stylesXaml)
try {
    $window = [System.Windows.Markup.XamlReader]::Parse($xaml)
} catch {
    [System.Windows.MessageBox]::Show("XAML error:`r`n" + $_.Exception.Message, "Error", 'OK', 'Error') | Out-Null
    exit 1
}

# Find all controls
$titleBar       = $window.FindName('titleBar')
$btnLang        = $window.FindName('btnLang')
$btnMin         = $window.FindName('btnMin')
$btnX           = $window.FindName('btnX')
$lTitleBar      = $window.FindName('lTitleBar')
$icoBadge       = $window.FindName('icoBadge')
$icoImg         = $window.FindName('icoImg')
# ============================================================
# WINDOW ICON (data\icon\fshelpmsc.ico) + height fit
# ============================================================
$script:IconPath = $null
foreach ($cand in @(
    (Join-Path $script:RootDir 'data\icon\fshelpmsc.ico'),
    $(if ($PSScriptRoot) { Join-Path $PSScriptRoot '..\icon\fshelpmsc.ico' }),
    $(if ($PSScriptRoot) { Join-Path $PSScriptRoot 'icon\fshelpmsc.ico' })
)) {
    if ($cand -and (Test-Path -LiteralPath $cand)) { $script:IconPath = (Resolve-Path -LiteralPath $cand).Path; break }
}
if ($script:IconPath) {
    try {
        # Load fully into memory so the file is not locked and works from any path
        $icoBytes = [System.IO.File]::ReadAllBytes($script:IconPath)
        $icoStream = New-Object System.IO.MemoryStream(,$icoBytes)
        $icoDecoder = New-Object System.Windows.Media.Imaging.IconBitmapDecoder($icoStream, [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat, [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $frames = @($icoDecoder.Frames)
        if ($frames.Count -gt 0) {
            # Taskbar / Alt-Tab icon (WPF picks the best frame size from the .ico)
            $window.Icon = $frames[0]
            # Title bar icon: smallest frame >= 36 px (18 DIP at 200%), else the largest one
            $big = @($frames | Where-Object { $_.PixelWidth -ge 36 } | Sort-Object { $_.PixelWidth })
            $pick = if ($big.Count -gt 0) { $big[0] } else { ($frames | Sort-Object { $_.PixelWidth } | Select-Object -Last 1) }
            $icoImg.Source = $pick
            $icoImg.Visibility = 'Visible'
            $icoBadge.Visibility = 'Collapsed'
        }
    } catch { }
}

# Never taller than the screen work area (the notice banner must stay visible)
try {
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($window.Height -gt ($wa.Height - 16)) { $window.Height = [math]::Max(640, $wa.Height - 16) }
} catch { }

$lAppTitle      = $window.FindName('lAppTitle')
$lAppSub        = $window.FindName('lAppSub')
$lHeaderNote    = $window.FindName('lHeaderNote')
$lS1Title       = $window.FindName('lS1Title')
$lOBSDesc       = $window.FindName('lOBSDesc')
$lModeChoice    = $window.FindName('lModeChoice')
$rbModeInstalled = $window.FindName('rbModeInstalled')
$rbModePortable = $window.FindName('rbModePortable')
$lOBSStatus     = $window.FindName('lOBSStatus')
$lOBSPathLabel  = $window.FindName('lOBSPathLabel')
$lOBSPath       = $window.FindName('lOBSPath')
$lOBSModeLabel  = $window.FindName('lOBSModeLabel')
$lOBSMode       = $window.FindName('lOBSMode')
$btnOBSBrowse   = $window.FindName('btnOBSBrowse')
$btnOBSOpen     = $window.FindName('btnOBSOpen')
$btnOBSDL       = $window.FindName('btnOBSDL')
$btnOBSDLPortable = $window.FindName('btnOBSDLPortable')
$lArchLabel     = $window.FindName('lArchLabel')
$rbArchX64      = $window.FindName('rbArchX64')
$rbArchArm64    = $window.FindName('rbArchArm64')
$lS2Title       = $window.FindName('lS2Title')
$lPluginDesc    = $window.FindName('lPluginDesc')
$lPluginStatus  = $window.FindName('lPluginStatus')
$btnPluginCheck = $window.FindName('btnPluginCheck')
$btnPluginInstall = $window.FindName('btnPluginInstall')
$btnPluginUninstall = $window.FindName('btnPluginUninstall')
$btnPluginManual = $window.FindName('btnPluginManual')
$lOSDTitle      = $window.FindName('lOSDTitle')
$lOSDDesc       = $window.FindName('lOSDDesc')
$lOSDStatus     = $window.FindName('lOSDStatus')
$btnOSDCheck    = $window.FindName('btnOSDCheck')
$btnOSDActivate = $window.FindName('btnOSDActivate')
$btnOSDDeactivate = $window.FindName('btnOSDDeactivate')
$lS3Title       = $window.FindName('lS3Title')
$lSceneDesc     = $window.FindName('lSceneDesc')
$lSceneNote     = $window.FindName('lSceneNote')
$lSceneNote2    = $window.FindName('lSceneNote2')
$lSceneStatus   = $window.FindName('lSceneStatus')
$lSceneLbl      = $window.FindName('lSceneLbl')
$cbScenes       = $window.FindName('cbScenes')
$btnSceneNew    = $window.FindName('btnSceneNew')
$btnSceneAdd    = $window.FindName('btnSceneAdd')
$btnBackup      = $window.FindName('btnBackup')
$btnRestore     = $window.FindName('btnRestore')
$lCard4Title    = $window.FindName('lCard4Title')
$rtbLog         = $window.FindName('rtbLog')
$lStatus        = $window.FindName('lStatus')
$pnlNotice      = $window.FindName('pnlNotice')
$lAudioNotice   = $window.FindName('lAudioNotice')
$btnSwitchFfplay = $window.FindName('btnSwitchFfplay')

# ============================================================
# LOGGING & STATUS
# ============================================================
$script:LogHistory = New-Object System.Collections.ArrayList
$script:MaxLogEntries = 200

function New-LogEntry {
    param(
        [ValidateSet('Translated','Raw')][string]$Type,
        [string]$Key,
        [object[]]$FmtArgs,
        [string]$Text,
        $Brush
    )
    $entry = [PSCustomObject]@{
        Type    = $Type
        Key     = $Key
        FmtArgs = $FmtArgs
        Text    = $Text
        Brush   = $Brush
    }
    [void]$script:LogHistory.Add($entry)
    while ($script:LogHistory.Count -gt $script:MaxLogEntries) {
        $script:LogHistory.RemoveAt(0)
    }
    return $entry
}

function Get-LogEntryDisplayText {
    param($Entry)
    if ($Entry.Type -eq 'Translated' -and $Entry.Key) {
        $t = T $Entry.Key
        if ($Entry.FmtArgs -and $Entry.FmtArgs.Count -gt 0) {
            try { $t = [string]::Format($t, [object[]]$Entry.FmtArgs) } catch {}
        }
        return $t
    }
    return $Entry.Text
}

function Write-LogEntryToUi {
    param($Entry)
    try {
        $displayText = Get-LogEntryDisplayText $Entry
        $para = New-Object System.Windows.Documents.Paragraph
        $run = New-Object System.Windows.Documents.Run -ArgumentList $displayText
        $run.Foreground = if ($Entry.Brush) { $Entry.Brush } else { $script:TEXT }
        $para.Inlines.Add($run) | Out-Null
        $rtbLog.Document.Blocks.Add($para) | Out-Null
    } catch {}
}

function Add-LogAndShow {
    param($Entry)
    Write-LogEntryToUi $Entry
    while ($rtbLog.Document.Blocks.Count -gt $script:MaxLogEntries) {
        $rtbLog.Document.Blocks.Remove($rtbLog.Document.Blocks.FirstBlock) | Out-Null
    }
    $rtbLog.ScrollToEnd()
    Pump-Ui
}

function Refresh-LogDisplay {
    try {
        $rtbLog.Document.Blocks.Clear()
        foreach ($entry in $script:LogHistory) { Write-LogEntryToUi $entry }
        if ($rtbLog.Document.Blocks.Count -gt 0) { $rtbLog.ScrollToEnd() }
        Pump-Ui
    } catch {}
}

# Raw (fixed text, not translatable)
function Log-Info([string]$m)  { Add-LogAndShow (New-LogEntry -Type 'Raw' -Text $m -Brush $script:TEXT) }
function Log-OK([string]$m)    { Add-LogAndShow (New-LogEntry -Type 'Raw' -Text $m -Brush $script:SUCCESS) }
function Log-Warn([string]$m)  { Add-LogAndShow (New-LogEntry -Type 'Raw' -Text $m -Brush $script:NOTE_C) }
function Log-Error([string]$m) { Add-LogAndShow (New-LogEntry -Type 'Raw' -Text $m -Brush $script:ERROR_C) }

# Translatable (key + optional arguments)
function Log-InfoT([string]$Key, [object[]]$FmtArgs)  { Add-LogAndShow (New-LogEntry -Type 'Translated' -Key $Key -FmtArgs $FmtArgs -Brush $script:TEXT) }
function Log-OKT([string]$Key, [object[]]$FmtArgs)    { Add-LogAndShow (New-LogEntry -Type 'Translated' -Key $Key -FmtArgs $FmtArgs -Brush $script:SUCCESS) }
function Log-WarnT([string]$Key, [object[]]$FmtArgs)  { Add-LogAndShow (New-LogEntry -Type 'Translated' -Key $Key -FmtArgs $FmtArgs -Brush $script:NOTE_C) }
function Log-ErrorT([string]$Key, [object[]]$FmtArgs) { Add-LogAndShow (New-LogEntry -Type 'Translated' -Key $Key -FmtArgs $FmtArgs -Brush $script:ERROR_C) }

$script:StatusBrush = $script:MUTED
function Set-Status([string]$msg, $brush) {
    $script:StatusBrush = if ($brush) { $brush } else { $script:MUTED }
    $lStatus.Text = $msg
    $lStatus.Foreground = $script:StatusBrush
    Pump-Ui
}

function Test-AdminRights {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Update-AudioModeNotice {
    $mode = Get-AudioMode
    if ($mode -eq "ffplay") {
        $lAudioNotice.Text = T "S2AudioNoticeFfplay"
        $lAudioNotice.Foreground = $script:SUCCESS
        $pnlNotice.Background = New-Brush "#1E3C28"
        $btnSwitchFfplay.Visibility = 'Collapsed'
    } else {
        $lAudioNotice.Text = T "S2AudioNoticeWasapi"
        $lAudioNotice.Foreground = $script:ACCENT3
        $pnlNotice.Background = New-Brush "#503214"
        $btnSwitchFfplay.Visibility = 'Visible'
    }
}

function Update-OSDDisplay {
    $status = Get-OSDStatus
    if ($status.enabled) {
        $lOSDStatus.Text = (T "S2OSDStatus") + " " + (T "S2OSDEnabled")
        $lOSDStatus.Foreground = $script:SUCCESS
    } else {
        $lOSDStatus.Text = (T "S2OSDStatus") + " " + (T "S2OSDDisabled")
        $lOSDStatus.Foreground = $script:ERROR_C
    }
}

function Update-OBSDisplay {
    param([bool]$Silent = $false)
    $root = $script:OBSRoot
    if ($root -and (Test-Path (Join-Path $root "bin\64bit\obs64.exe"))) {
        $lOBSStatus.Text = (T "S1Status") + " " + (T "S1StatusFound")
        $lOBSStatus.Foreground = $script:SUCCESS
        $lOBSPath.Text = $root
        $lOBSPath.Foreground = $script:TEXT
        $btnOBSOpen.IsEnabled = $true
        if ($script:CurrentOBSMode -eq "Portable") { $lOBSMode.Text = "Portable"; $lOBSMode.Foreground = $script:ACCENT3 }
        else { $lOBSMode.Text = "Installed"; $lOBSMode.Foreground = $script:SUCCESS }
        
        $allCollections = Get-AllSceneCollections
        if ($allCollections.Count -gt 0) {
            $cbScenes.Items.Clear()
            foreach ($coll in $allCollections) { [void]$cbScenes.Items.Add($coll) }
            $activeCollection = Get-ActiveSceneCollection
            if ($activeCollection -and $allCollections -contains $activeCollection) { $cbScenes.SelectedItem = $activeCollection }
            else { $cbScenes.SelectedIndex = 0 }
            if (-not $Silent) { Log-InfoT "LogSceneLoaded" @($allCollections.Count) }
        } else {
            $cbScenes.Items.Clear()
            if (-not $Silent) { Log-WarnT "LogSceneNoCollections" }
        }
        
        $dll = Join-Path $root "obs-plugins\64bit\win-capture-audio.dll"
        if (Test-Path $dll) {
            $lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginFound")
            $lPluginStatus.Foreground = $script:SUCCESS
        } else {
            $lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginNotFound")
            $lPluginStatus.Foreground = $script:ERROR_C
        }
        Save-OBSConfig $root
    } else {
        $lOBSStatus.Text = (T "S1Status") + " " + (T "S1StatusNotFound")
        $lOBSStatus.Foreground = $script:ERROR_C
        $lOBSPath.Text = "Not found"
        $lOBSPath.Foreground = $script:ERROR_C
        if ($script:CurrentOBSMode -eq "Portable") { $lOBSMode.Text = "Portable"; $lOBSMode.Foreground = $script:ACCENT3 }
        else { $lOBSMode.Text = "Installed"; $lOBSMode.Foreground = $script:SUCCESS }
        $btnOBSOpen.IsEnabled = $false
        $cbScenes.Items.Clear()
        $lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginNotFound")
        $lPluginStatus.Foreground = $script:ERROR_C
    }
    Update-OSDDisplay
}

# ============================================================
# EVENT HANDLERS
# ============================================================
$rbModeInstalled.Add_Checked({ 
    if ($rbModeInstalled.IsChecked) {
        $script:CurrentOBSMode = "Installed"
        $root = $script:OBSRootInstalled
        if ($root -and (Test-Path (Join-Path $root "bin\64bit\obs64.exe"))) { $script:OBSRoot = $root }
        else { $script:OBSRoot = $null; Log-WarnT "LogOBSNoInstalledPath" }
        Update-OBSDisplay
        Set-Status (T "StatusReady") $script:MUTED
    }
})
$rbModePortable.Add_Checked({ 
    if ($rbModePortable.IsChecked) {
        $script:CurrentOBSMode = "Portable"
        $root = $script:OBSRootPortable
        if ($root -and (Test-Path (Join-Path $root "bin\64bit\obs64.exe"))) { $script:OBSRoot = $root }
        else { $script:OBSRoot = $null; Log-WarnT "LogOBSNoPortablePath" }
        Update-OBSDisplay
        Set-Status (T "StatusReady") $script:MUTED
    }
})

$btnOBSBrowse.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = "Select the OBS Studio folder (e.g., C:\Program Files\obs-studio)"
    $dialog.ShowNewFolderButton = $false
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $root = $dialog.SelectedPath
        if (Test-Path (Join-Path $root "bin\64bit\obs64.exe")) {
            $script:OBSRoot = $root
            if ($script:CurrentOBSMode -eq "Installed") { $script:OBSRootInstalled = $root } else { $script:OBSRootPortable = $root }
            Log-OKT "LogOBSManualSelection" @($root)
            Save-OBSConfig $root
            Update-OBSDisplay
            Set-Status (T "StatusReady") $script:MUTED
        } else {
            Log-ErrorT "LogOBSInvalidFolder"
            [System.Windows.MessageBox]::Show((T "MsgInvalidOBSFolder"), (T "MsgInvalidOBSFolderTitle"), 'OK', 'Error') | Out-Null
        }
    }
})

$btnOBSOpen.Add_Click({
    if ($script:OBSRoot -and (Test-Path (Join-Path $script:OBSRoot "bin\64bit\obs64.exe"))) {
        $obsExe = Join-Path $script:OBSRoot "bin\64bit\obs64.exe"
        $workingDir = Join-Path $script:OBSRoot "bin\64bit"
        $args = if ($script:CurrentOBSMode -eq "Portable") { "--portable" } else { $null }
        try {
            if ([string]::IsNullOrWhiteSpace($args)) { Start-Process -FilePath $obsExe -WorkingDirectory $workingDir }
            else { Start-Process -FilePath $obsExe -WorkingDirectory $workingDir -ArgumentList $args }
            Log-InfoT "LogOBSOpened" @($workingDir)
        } catch {
            Log-ErrorT "LogOBSCouldNotOpen" @($_.Exception.Message)
            [System.Windows.MessageBox]::Show(([string]::Format((T "MsgOBSOpenFailed"), $obsExe)), (T "Title"), 'OK', 'Warning') | Out-Null
        }
    } else {
        Log-ErrorT "LogOBSExeNotFound"
        [System.Windows.MessageBox]::Show((T "MsgOBSNotFoundDialog"), (T "Title"), 'OK', 'Warning') | Out-Null
    }
})

$btnOBSDL.Add_Click({
    Set-Status (T "StatusDownload") $script:NOTE_C
    Log-InfoT "LogDL"
    try {
        $headers = @{ 'User-Agent' = 'MPV-SW-Capture-StreamManager/1.0'; 'Accept' = 'application/vnd.github+json' }
        $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/obsproject/obs-studio/releases/latest" -Headers $headers
        if (-not $rel) { Log-ErrorT "LogOBSCouldNotFetchRelease"; return }
        $asset = $rel.assets | Where-Object { $_.name -match 'OBS-Studio-.*\.exe$' } | Select-Object -First 1
        if (-not $asset) { Log-ErrorT "LogOBSNoInstallerAsset"; return }
        $savePath = Join-Path $env:USERPROFILE "Downloads\$($asset.name)"
        if (Download-FileSecure $asset.browser_download_url $savePath) {
            Log-OKT "LogDLOK" @($savePath)
        }
    } catch { Log-Error $_.Exception.Message }
    Set-Status (T "StatusReady") $script:MUTED
})

$btnOBSDLPortable.Add_Click({
    $arch = if ($rbArchX64.IsChecked) { "x64" } else { "arm64" }
    Log-InfoT "LogOBSArchSelected" @($arch)
    $folderDialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $folderDialog.Description = "Select folder where OBS Portable will be installed (ZIP extraction)"
    $folderDialog.ShowNewFolderButton = $true
    if ($script:OBSRoot -and (Test-Path $script:OBSRoot)) { $folderDialog.SelectedPath = $script:OBSRoot } else { $folderDialog.SelectedPath = $env:UserProfile }
    if ($folderDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $destFolder = $folderDialog.SelectedPath
        Log-InfoT "LogOBSInstallingPortable" @($arch, $destFolder)
        Set-Status (T "StatusDownload") $script:NOTE_C
        try {
            $headers = @{ 'User-Agent' = 'MPV-SW-Capture-StreamManager/1.0'; 'Accept' = 'application/vnd.github+json' }
            $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/obsproject/obs-studio/releases/latest" -Headers $headers
            if (-not $rel) { Log-ErrorT "LogOBSCouldNotFetchRelease"; return }
            $asset = $rel.assets | Where-Object { $_.name -match '\.zip$' -and $_.name -match 'windows' -and $_.name -match $arch -and $_.name -notmatch 'PDB' } | Select-Object -First 1
            if (-not $asset) { Log-ErrorT "LogOBSNoZipForArch" @($arch); Set-Status (T "LogDLCancel") $script:ERROR_C; return }
            $zipPath = Join-Path $env:TEMP "obs_portable.zip"
            Log-InfoT "LogOBSDownloadingAsset" @($asset.name)
            $ProgressPreference = 'SilentlyContinue'
            Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath -TimeoutSec 60
            $ProgressPreference = 'Continue'
            if (-not (Test-Path $zipPath) -or (Get-Item $zipPath).Length -eq 0) { Log-ErrorT "LogOBSDownloadedEmpty"; return }
            Log-InfoT "LogOBSExtractingZip" @($destFolder)
            Expand-Archive -Path $zipPath -DestinationPath $destFolder -Force -ErrorAction Stop
            $extractedDirs = Get-ChildItem -Path $destFolder -Directory | Where-Object { $_.Name -match 'obs-studio' }
            if ($extractedDirs.Count -gt 0) {
                $extractedDir = $extractedDirs[0]
                Get-ChildItem -Path $extractedDir.FullName -Recurse | Move-Item -Destination $destFolder -Force -ErrorAction SilentlyContinue
                Remove-Item $extractedDir.FullName -Force -ErrorAction SilentlyContinue
            }
            $portableFile = Join-Path $destFolder "portable_mode"
            New-Item -ItemType File -Path $portableFile -Force | Out-Null
            $configDir = Join-Path $destFolder "config"
            if (-not (Test-Path $configDir)) { New-Item -ItemType Directory -Path $configDir -Force | Out-Null }
            $obsExe = Join-Path $destFolder "bin\64bit\obs64.exe"
            if (Test-Path $obsExe) {
                $script:OBSRoot = $destFolder
                $script:OBSRootPortable = $destFolder
                $script:CurrentOBSMode = "Portable"
                $rbModePortable.IsChecked = $true
                Save-OBSConfig $destFolder
                Log-OKT "LogOBSPortableInstalled" @($arch)
                Update-OBSDisplay
                Set-Status (T "StatusDone") $script:SUCCESS
            } else {
                Log-WarnT "LogOBSExeNotFoundManual"
            }
            if (Test-Path $zipPath) { Remove-Item $zipPath -Force -ErrorAction SilentlyContinue }
        } catch {
            Log-ErrorT "LogOBSPortableError" @($_.Exception.Message)
            Set-Status (T "LogDLCancel") $script:ERROR_C
        }
    } else { Log-InfoT "LogOBSPortableCancelled" }
})

$btnPluginCheck.Add_Click({
    if (-not $script:OBSRoot) { Log-WarnT "LogPluginNoOBSRoot"; return }
    $dll = Join-Path $script:OBSRoot "obs-plugins\64bit\win-capture-audio.dll"
    if (Test-Path $dll) {
        Log-OKT "LogPluginFound"
        $lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginFound")
        $lPluginStatus.Foreground = $script:SUCCESS
    } else {
        Log-WarnT "LogPluginNotFound"
        $lPluginStatus.Text = (T "S2Status") + " " + (T "LogPluginNotFound")
        $lPluginStatus.Foreground = $script:ERROR_C
    }
})

$btnPluginInstall.Add_Click({
    if (-not $script:OBSRoot) { Log-ErrorT "LogPluginOBSNotFound"; return }
    if ($script:OBSRoot -match "Program Files" -or $script:OBSRoot -match "ProgramFiles") {
        if (-not (Test-AdminRights)) {
            $msg = [string]::Format((T "MsgAdminRequired"), [Environment]::NewLine)
            [System.Windows.MessageBox]::Show($msg, (T "MsgAdminTitle"), 'OK', 'Warning') | Out-Null
            Log-WarnT "LogPluginInstallAbortedAdmin"
            return
        }
    }
    Set-Status (T "StatusDownload") $script:NOTE_C
    if (Install-WinCaptureAudio $script:OBSRoot) { Set-Status (T "StatusDone") $script:SUCCESS; Update-OBSDisplay }
    else { Set-Status (T "LogPluginErr") $script:ERROR_C }
})

$btnPluginUninstall.Add_Click({
    if (-not $script:OBSRoot) { Log-ErrorT "LogUninstallOBSNotFound"; return }
    if ($script:OBSRoot -match "Program Files" -or $script:OBSRoot -match "ProgramFiles") {
        if (-not (Test-AdminRights)) {
            $msg = [string]::Format((T "MsgAdminRequired"), [Environment]::NewLine)
            [System.Windows.MessageBox]::Show($msg, (T "MsgAdminTitle"), 'OK', 'Warning') | Out-Null
            Log-WarnT "LogPluginUninstallAbortedAdmin"
            return
        }
    }
    $result = [System.Windows.MessageBox]::Show((T "ConfirmUninstallPlugin"), (T "ConfirmTitle"), 'YesNo', 'Warning')
    if ($result -ne 'Yes') { return }
    Set-Status (T "StatusChecking") $script:NOTE_C
    if (Uninstall-WinCaptureAudio $script:OBSRoot) { Set-Status (T "StatusDone") $script:SUCCESS; Update-OBSDisplay }
    else { Set-Status (T "LogPluginErr") $script:ERROR_C }
})

$btnPluginManual.Add_Click({
    $url = "https://github.com/bozbez/win-capture-audio/releases"
    Log-InfoT "LogPluginOpeningPage" @($url)
    try { Start-Process $url }
    catch {
        Log-ErrorT "LogPluginCouldNotOpenBrowser" @($_.Exception.Message)
        [System.Windows.MessageBox]::Show(([string]::Format((T "MsgCouldNotOpenBrowser"), $url)), (T "Title"), 'OK', 'Information') | Out-Null
    }
})

$btnOSDCheck.Add_Click({
    Log-InfoT "S2OSDLogCheck"
    $status = Get-OSDStatus
    if ($status.enabled) { Log-OKT "S2OSDLogEnabled" } else { Log-OKT "S2OSDLogDisabled" }
    Update-OSDDisplay
})

$btnOSDActivate.Add_Click({
    try {
        Set-OSDStatus 0
        Log-OKT "S2OSDLogActivated"
        $lOSDStatus.Text = (T "S2OSDStatus") + " " + (T "S2OSDEnabled")
        $lOSDStatus.Foreground = $script:SUCCESS
    } catch { Log-ErrorT "S2OSDLogError" @($_.Exception.Message) }
})

$btnOSDDeactivate.Add_Click({
    try {
        Set-OSDStatus 1000
        Log-OKT "S2OSDLogDeactivated"
        $lOSDStatus.Text = (T "S2OSDStatus") + " " + (T "S2OSDDisabled")
        $lOSDStatus.Foreground = $script:ERROR_C
    } catch { Log-ErrorT "S2OSDLogError" @($_.Exception.Message) }
})

$btnSceneNew.Add_Click({
    if (-not $script:OBSRoot) { Log-ErrorT "LogNewOBSNotFound"; [System.Windows.MessageBox]::Show((T "MsgOBSNotFoundSimple"), (T "MsgErrorTitle"), 'OK', 'Warning') | Out-Null; return }
    if (Get-Process -Name "obs64" -ErrorAction SilentlyContinue) {
        $result = [System.Windows.MessageBox]::Show((T "ConfirmCloseOBS"), (T "ConfirmTitle"), 'OKCancel', 'Warning')
        if ($result -eq 'Cancel') { return }
    }
    Set-Status (T "StatusChecking") $script:NOTE_C
    Log-InfoT "LogNewInstallingLong"
    $lSceneStatus.Text = T "LogNewInstalling"
    $lSceneStatus.Foreground = $script:NOTE_C
    if (Install-NewSceneCollection) {
        Log-OKT "LogNewDone"
        $lSceneStatus.Text = (T "S3Status") + " " + (T "StatusDone")
        $lSceneStatus.Foreground = $script:SUCCESS
        Set-Status (T "StatusDone") $script:SUCCESS
        Update-OBSDisplay
    } else {
        $lSceneStatus.Text = (T "S3Status") + " " + (T "LogSceneErr")
        $lSceneStatus.Foreground = $script:ERROR_C
        Set-Status (T "LogSceneErr") $script:ERROR_C
    }
})

$btnSceneAdd.Add_Click({
    if (-not $script:OBSRoot) { Log-ErrorT "LogAddOBSNotFound"; [System.Windows.MessageBox]::Show((T "MsgOBSNotFoundSimple"), (T "MsgErrorTitle"), 'OK', 'Warning') | Out-Null; return }
    if (Get-Process -Name "obs64" -ErrorAction SilentlyContinue) {
        $result = [System.Windows.MessageBox]::Show((T "ConfirmCloseOBS"), (T "ConfirmTitle"), 'OKCancel', 'Warning')
        if ($result -eq 'Cancel') { return }
    }
    $selectedCollection = $cbScenes.SelectedItem
    if (-not $selectedCollection) { Log-ErrorT "LogAddNoCollectionSelected"; return }
    Set-Status (T "StatusChecking") $script:NOTE_C
    Log-InfoT "LogAddAddingLong" @($selectedCollection)
    $lSceneStatus.Text = T "LogAddAdding"
    $lSceneStatus.Foreground = $script:NOTE_C
    if (Add-SourcesToCollection -collectionName $selectedCollection) {
        Log-OKT "LogAddDone"
        $lSceneStatus.Text = (T "S3Status") + " " + (T "StatusDone")
        $lSceneStatus.Foreground = $script:SUCCESS
        Set-Status (T "StatusDone") $script:SUCCESS
        Update-OBSDisplay
        [System.Windows.MessageBox]::Show(([string]::Format((T "MsgSourcesAdded"), $selectedCollection)), (T "MsgSuccessTitle"), 'OK', 'Information') | Out-Null
    } else {
        $lSceneStatus.Text = (T "S3Status") + " " + (T "LogSceneErr")
        $lSceneStatus.Foreground = $script:ERROR_C
        Set-Status (T "LogSceneErr") $script:ERROR_C
    }
})

$btnBackup.Add_Click({
    if (-not $script:OBSRoot) { Log-ErrorT "LogBackupOBSNotFound"; [System.Windows.MessageBox]::Show((T "MsgOBSNotFoundSimple"), (T "MsgErrorTitle"), 'OK', 'Warning') | Out-Null; return }
    if (Get-Process -Name "obs64" -ErrorAction SilentlyContinue) {
        $result = [System.Windows.MessageBox]::Show((T "ConfirmCloseOBS"), (T "ConfirmTitle"), 'OKCancel', 'Warning')
        if ($result -eq 'Cancel') { return }
    }
    Set-Status (T "StatusChecking") $script:NOTE_C
    $lSceneStatus.Text = T "LogBackupCreating"
    $lSceneStatus.Foreground = $script:NOTE_C
    $backupFile = Backup-OBSConfiguration -obsRoot $script:OBSRoot
    if ($backupFile) {
        $lSceneStatus.Text = (T "S3Status") + " " + (T "StatusDone")
        $lSceneStatus.Foreground = $script:SUCCESS
        Set-Status (T "StatusDone") $script:SUCCESS
        [System.Windows.MessageBox]::Show(([string]::Format((T "MsgBackupCreated"), $backupFile)), (T "MsgSuccessTitle"), 'OK', 'Information') | Out-Null
    } else {
        $lSceneStatus.Text = (T "S3Status") + " " + (T "LogBackupErr")
        $lSceneStatus.Foreground = $script:ERROR_C
        Set-Status (T "LogBackupErr") $script:ERROR_C
    }
})

$btnRestore.Add_Click({
    if (-not $script:OBSRoot) { Log-ErrorT "LogRestoreOBSNotFound"; [System.Windows.MessageBox]::Show((T "MsgOBSNotFoundSimple"), (T "MsgErrorTitle"), 'OK', 'Warning') | Out-Null; return }
    if (Get-Process -Name "obs64" -ErrorAction SilentlyContinue) {
        $result = [System.Windows.MessageBox]::Show((T "ConfirmCloseOBS"), (T "ConfirmTitle"), 'OKCancel', 'Warning')
        if ($result -eq 'Cancel') { return }
    }
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Title = "Select OBS Backup ZIP file"
    $dialog.Filter = "ZIP files (*.zip)|*.zip|All files (*.*)|*.*"
    $backupDir = Get-BackupDir
    if ($backupDir) { $dialog.InitialDirectory = $backupDir } else { $dialog.InitialDirectory = $script:UserDir }
    if ($dialog.ShowDialog() -ne $true) { return }
    $zipPath = $dialog.FileName
    $result = [System.Windows.MessageBox]::Show((T "ConfirmRestore"), (T "ConfirmTitle"), 'YesNo', 'Warning')
    if ($result -ne 'Yes') { return }
    Set-Status (T "StatusChecking") $script:NOTE_C
    $lSceneStatus.Text = T "LogRestoreRestoring"
    $lSceneStatus.Foreground = $script:NOTE_C
    if (Restore-OBSConfiguration -zipPath $zipPath) {
        $lSceneStatus.Text = (T "S3Status") + " " + (T "StatusDone")
        $lSceneStatus.Foreground = $script:SUCCESS
        Set-Status (T "StatusDone") $script:SUCCESS
        Update-OBSDisplay
        [System.Windows.MessageBox]::Show((T "MsgRestoreSuccess"), (T "MsgSuccessTitle"), 'OK', 'Information') | Out-Null
    } else {
        $lSceneStatus.Text = (T "S3Status") + " " + (T "LogRestoreErr")
        $lSceneStatus.Foreground = $script:ERROR_C
        Set-Status (T "LogRestoreErr") $script:ERROR_C
    }
})

$btnSwitchFfplay.Add_Click({
    $result = [System.Windows.MessageBox]::Show((T "S2AudioSwitchConfirm"), (T "ConfirmTitle"), 'YesNo', 'Question')
    if ($result -eq 'Yes') {
        if (Set-AudioModeFFplay) {
            Log-OKT "S2AudioSwitchDone"
            [System.Windows.MessageBox]::Show((T "S2AudioSwitchDone"), (T "ConfirmTitle"), 'OK', 'Information') | Out-Null
            Update-AudioModeNotice
        } else {
            $msg = [string]::Format((T "S2AudioSwitchErr"), "unknown error")
            Log-ErrorT "S2AudioSwitchErr" @("unknown error")
            [System.Windows.MessageBox]::Show($msg, (T "ConfirmTitle"), 'OK', 'Error') | Out-Null
        }
    }
})

# ============================================================
# APPLY LANGUAGE
# ============================================================
function Apply-Lang {
    $window.Title = T 'Title'
    $lTitleBar.Text = T 'Title'
    $lAppTitle.Text = T 'AppTitle'
    $btnLang.Content = $script:CurrentLang.ToUpper()
    
    $lAppSub.Text = T "HeaderSub"
    $lHeaderNote.Text = T "HeaderNote"
    $lS1Title.Text = T "S1Title"
    $lOBSDesc.Text = T "S1Desc"
    $lModeChoice.Text = T "S1ModeChoice"
    $rbModeInstalled.Content = T "S1ModeInstalled"
    $rbModePortable.Content = T "S1ModePortable"
    $lOBSPathLabel.Text = T "S1PathLabel"
    $lOBSModeLabel.Text = T "S1ModeLabel"
    $btnOBSBrowse.Content = T "S1BrowseBtn"
    $btnOBSDL.Content = T "S1DownloadBtn"
    $btnOBSDLPortable.Content = T "S1DownloadPortableBtn"
    $btnOBSOpen.Content = T "S1OpenBtn"
    $lArchLabel.Text = T "S1ArchLabel"
    
    $lS2Title.Text = T "S2Title"
    $lPluginDesc.Text = T "S2Desc"
    $btnPluginCheck.Content = T "S2DetectBtn"
    $btnPluginInstall.Content = T "S2InstallBtn"
    $btnPluginUninstall.Content = T "S2UninstallBtn"
    $btnPluginManual.Content = T "S2ManualBtn"
    
    $lOSDTitle.Text = T "S2OSDTitle"
    $lOSDDesc.Text = T "S2OSDDesc"
    $btnOSDCheck.Content = T "S2OSDCheckBtn"
    $btnOSDActivate.Content = T "S2OSDActivateBtn"
    $btnOSDDeactivate.Content = T "S2OSDDeactivateBtn"
    Update-OSDDisplay
    
    $lS3Title.Text = T "S3Title"
    $lSceneDesc.Text = T "S3Desc"
    $lSceneNote.Text = T "S3Note"
    $lSceneNote2.Text = T "S3Note2"
    $lSceneLbl.Text = T "S3SceneLbl"
    $btnSceneNew.Content = T "S3BtnNew"
    $btnSceneAdd.Content = T "S3BtnAdd"
    $btnBackup.Content = T "S3BtnBackup"
    $btnRestore.Content = T "S3BtnRestore"
    
    $lCard4Title.Text = T "ActionsTitle"
    $btnSwitchFfplay.Content = T "S2AudioSwitchBtn"
    
    Set-Status (T "StatusReady") $script:MUTED
    Update-AudioModeNotice
    Update-OBSDisplay -Silent $true
    Refresh-LogDisplay 
}

$btnLang.Add_Click({
    $avail = @(Get-AvailableLanguages)
    if ($avail.Count -eq 0) { return }
    $cur = Get-CurrentLanguage
    $idx = [array]::IndexOf($avail, $cur)
    $next = $avail[($idx + 1) % $avail.Count]
    if (-not (Set-CurrentLanguage -Lang $next)) {
        Set-Status "Could not save the language file." $script:ERROR_C
        return
    }
    $script:CurrentLang = $next
    Load-LangDict $next
    Apply-Lang
})

$btnMin.Add_Click({ $window.WindowState = 'Minimized' })
$btnX.Add_Click({ $window.Close() })
$titleBar.Add_MouseLeftButtonDown({ try { $window.DragMove() } catch {} })

# ============================================================
# INIT
# ============================================================
$script:CurrentLang = Get-CurrentLanguage
Load-LangDict $script:CurrentLang
Apply-Lang
Log-InfoT "LogReady"

$audioMode = Get-AudioMode
if ($audioMode -eq "ffplay") { Log-OKT "LogAudioModeFfplay" } else { Log-WarnT "LogAudioModeWasapi" }

$savedRoot = Load-OBSConfig
if ($savedRoot) {
    $script:OBSRoot = $savedRoot
    Log-InfoT "LogOBSLoadedPath" @($savedRoot)
} else {
    $script:OBSRoot = $null
    Log-WarnT "LogOBSNoPath"
}
if ($script:CurrentOBSMode -eq "Installed") { $rbModeInstalled.IsChecked = $true } else { $rbModePortable.IsChecked = $true }
Update-OBSDisplay
Update-AudioModeNotice

try {
    [void]$window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show("Startup error:`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace, "Error", 'OK', 'Error') | Out-Null
    exit 1
}