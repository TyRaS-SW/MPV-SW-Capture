# Install_MSCGUI.ps1 - By TyRaS-SW
# Installer/Updater for MPV-SW-Capture (WPF GUI, EN/ES/JP, PowerShell 5+ / Win 10-11)
# Translations: STPAPP_<lang>.dat (keys "01_"); active lang: data\lang\OSDLang.dat + language_list.dat
# All UI text and log lines are translation keys, so the whole window re-translates live.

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
        "Installer", 'OK', 'Error') | Out-Null
    exit 1
}

# Own AppUserModelID: the taskbar shows this window's icon instead of grouping it under PowerShell
try {
    Add-Type -Namespace INSTMSC -Name Shell -MemberDefinition '[System.Runtime.InteropServices.DllImport("shell32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern void SetCurrentProcessExplicitAppUserModelID(string appID);' -ErrorAction Stop
    [INSTMSC.Shell]::SetCurrentProcessExplicitAppUserModelID('TyRaSSW.MPVSWCapture.InstallerUpdater')
} catch { }

# ============================================================
#  ROBUST PATH DETECTION
# ============================================================
function Get-ScriptDir {
    if ($PSCommandPath) { return (Split-Path -Parent $PSCommandPath) }
    return (Get-Location).Path
}

function Get-RootDir {
    $scriptDir = Get-ScriptDir
    # If the script sits inside data\script\, walk two levels up to find root.
    if ((Split-Path $scriptDir -Leaf) -eq 'script' -and (Split-Path (Split-Path $scriptDir -Parent) -Leaf) -eq 'data') {
        $root = Split-Path -Parent (Split-Path -Parent $scriptDir)
        return $root
    }
    return $scriptDir
}

$script:RootDir = Get-RootDir

# DAT and JSON files are written without BOM.
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ============================================================
#  LANGUAGE (STPAPP_xx.dat system, prefix "01_")
# ============================================================
$script:LangDir      = Join-Path $script:RootDir "data\lang"
$script:OSDLangFile  = Join-Path $script:LangDir "OSDLang.dat"
$script:LangListFile = Join-Path $script:LangDir "language_list.dat"
$script:LangPrefix   = "STPAPP"
$script:KeyPrefix    = "01_"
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
    # Selected language first, then English fills any missing key.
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
                # the .dat files write line breaks as PowerShell escapes
                $v = $v.Replace('`r`n', "`r`n").Replace('`n', "`n")
                if (-not $script:LangDict.ContainsKey($k)) { $script:LangDict[$k] = $v }
            }
        } catch { }
    }
}

# T "Key" -> text of "01_Key" in the active language (falls back to English, then to the key itself)
function T {
    param([string]$Key)
    $LookupKey = if ($Key -match '^\d\d_') { $Key } else { $script:KeyPrefix + $Key }
    if ($script:LangDict.ContainsKey($LookupKey)) { return $script:LangDict[$LookupKey] }
    if ($script:LangDict.ContainsKey($Key)) { return $script:LangDict[$Key] }
    return $Key
}

# TK "Key" -> marker used as a log/format ARGUMENT that must be translated when the log is
# drawn (so it follows the language even after a language switch).
function TK {
    param([string]$Key)
    return ('{T:' + $Key + '}')
}

# Replaces every {T:Key} marker found in a list of format arguments with its translation.
function Resolve-FmtArgs {
    param($ArgList)
    if ($null -eq $ArgList) { return ,@() }
    $out = New-Object System.Collections.ArrayList
    foreach ($a in @($ArgList)) {
        if ($a -is [string] -and $a -match '^\{T:(\w+)\}$') { [void]$out.Add((T $Matches[1])) }
        else { [void]$out.Add($a) }
    }
    return ,($out.ToArray())
}

# Active language is loaded now so that even startup errors can be translated.
$script:CurrentLang = Get-CurrentLanguage
Load-LangDict $script:CurrentLang

# ============================================================
#  COLOR PALETTE
# ============================================================
function New-Brush([string]$hex) {
    $b = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
    try { if ($b.CanFreeze) { $b.Freeze() } } catch {}
    return $b
}

$script:ACCENT3 = New-Brush '#FB923C'   # (251,146,60)
$script:TEXT    = New-Brush '#E6E1D2'   # (230,225,210)
$script:MUTED   = New-Brush '#8C826E'   # (140,130,110)
$script:SUCCESS = New-Brush '#48C774'   # (72,199,116)
$script:ERROR_C = New-Brush '#FF6464'   # (255,100,100)
$script:NOTE_C  = New-Brush '#DCC882'   # (220,200,130)

# ============================================================
#  UI PUMP (DoEvents equivalent for WPF)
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
#  PATHS & APIS
# ============================================================
$script:SD               = $script:RootDir
$script:TempDir          = Join-Path $script:RootDir "_temp_installer"
$script:VersionFile      = Join-Path $script:RootDir "data\.installed-versions.json"
$script:GitHubTokenFile  = Join-Path $script:RootDir "data\.github-token.txt"

$FFmpegApiUrl       = "https://api.github.com/repos/GyanD/codexffmpeg/releases?per_page=10"
$FFmpegStableApiUrl = "https://api.github.com/repos/GyanD/codexffmpeg/releases/latest"
$MpvApiUrl          = "https://api.github.com/repos/zhongfly/mpv-winbuild/releases/latest"
$MyRepoApiUrl       = "https://api.github.com/repos/TyRaS-SW/MPV-SW-Capture/releases/latest"
$FFmpegLatestPage   = "https://github.com/GyanD/codexffmpeg/releases/latest"
$FFmpegReleasesPage = "https://github.com/GyanD/codexffmpeg/releases"
$MpvLatestPage      = "https://github.com/zhongfly/mpv-winbuild/releases/latest"
$MyLatestPage       = "https://github.com/TyRaS-SW/MPV-SW-Capture/releases/latest"

$script:CacheFFVersion      = $null
$script:CacheFFUrl          = $null
$script:CacheFFMode         = $null
$script:CacheMpvRelease     = $null
$script:CacheMyRelease      = $null
$script:CheckedFFAvailable  = $null
$script:CheckedMpvAvailable = $null
$script:CheckedMyAvailable  = $null
$script:GitHubRateLimited   = $false
$script:ExtraToolsZipPattern = "*TOOLS*.zip"
$script:Cached7zrExe        = $null
$script:CleanInstallDone    = $null

function Get-GitHubToken {
    if ($env:GITHUB_TOKEN) { return $env:GITHUB_TOKEN.Trim() }
    if (Test-Path $script:GitHubTokenFile) {
        try { return (Get-Content $script:GitHubTokenFile -Raw -Encoding UTF8).Trim() } catch {}
    }
    return $null
}
function Get-GitHubHeaders {
    $h = @{ 'User-Agent'='MPV-SW-Installer/1.0'; 'Accept'='application/vnd.github+json' }
    $tok = Get-GitHubToken
    if ($tok) { $h['Authorization'] = 'Bearer ' + $tok }
    return $h
}

function Get-FFmpegMode {
    if ($script:rbFFStable -and ($script:rbFFStable.IsChecked -eq $true)) { return 'stable' }
    return 'daily'
}

# ============================================================
#  VERSION FILE HELPERS
# ============================================================
# Single place that writes the version file. Errors are NOT swallowed: callers decide how to report them.
function Write-VersionFile($Obj, [string]$Path = $script:VersionFile) {
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    [System.IO.File]::WriteAllText($Path, ($Obj | ConvertTo-Json -Depth 4), $script:Utf8NoBom)
}

function Get-InstalledVersions {
    $default = [PSCustomObject]@{ ffmpeg=""; mpv=""; mpvVariant=""; mpvsw=""; tools="" }
    New-Item -ItemType Directory -Path (Join-Path $script:SD "data") -Force | Out-Null
    if (Test-Path $script:VersionFile) {
        try {
            $obj = Get-Content $script:VersionFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($obj -is [System.Management.Automation.PSCustomObject]) { return $obj }
        } catch {}
        # Empty or corrupt file: silently replace it with a clean one (versions are re-detected from the installed files)
        try { Write-VersionFile $default } catch {}
    }
    return $default
}

function Save-InstalledVersions {
    param(
        [string]$ffmpeg,
        [string]$mpv,
        [string]$mpvVariant,
        [string]$mpvsw,
        [string]$tools
    )
    $e = Get-InstalledVersions
    foreach ($name in 'ffmpeg', 'mpv', 'mpvVariant', 'mpvsw', 'tools') {
        if ($PSBoundParameters.ContainsKey($name)) {
            $e | Add-Member -Force -NotePropertyName $name -NotePropertyValue $PSBoundParameters[$name]
        }
    }
    Write-VersionFile $e
}

function Get-MpvSwOfflineVersion {
    # The current MPV-SW-Capture version is stored as a comment near the
    # top of mpv.conf, e.g. "# v5.2.0".
    $conf = Join-Path $script:SD 'mpv.conf'
    if (-not (Test-Path $conf)) { return $null }
    try {
        $lines = Get-Content $conf -Encoding UTF8 -TotalCount 8
        foreach ($line in $lines) {
            if ($line -match '^\s*#\s*(v\d+\.\d+\.\d+)\s*$') {
                return $Matches[1]
            }
        }
    } catch {}
    return $null
}

function Get-FFmpegOfflineVersion {
    $ff = Join-Path $script:SD 'ffmpeg.exe'
    $fp = Join-Path $script:SD 'ffplay.exe'
    if (-not ((Test-Path $ff) -and (Test-Path $fp))) { return $null }
    try {
        $ver = (& $ff -version 2>$null | Select-Object -First 1)
        if ($ver -match 'ffmpeg version\s+([^\s]+)') {
            return $Matches[1]
        }
    } catch {}
    return '__present__'
}

function Sync-FFmpegVersionFromOffline {
    $offline = Get-FFmpegOfflineVersion
    if (-not $offline) { return $false }
    if ($offline -eq '__present__') { return $false }
    $json = Get-InstalledVersions
    $offlineCanon = Get-FFmpegDisplayVersion $offline
    if (-not $offlineCanon) { $offlineCanon = $offline }
    if ($json.ffmpeg -eq $offlineCanon) { return $false }
    try { Save-InstalledVersions -ffmpeg $offlineCanon -mpv $json.mpv -mpvVariant $json.mpvVariant -mpvsw $json.mpvsw } catch { return $false }
    return $true
}

function Get-MpvOfflineVersion {
    $mpv = Join-Path $script:SD 'mpv.exe'
    if (-not (Test-Path $mpv)) { return $null }
    try {
        $ver = (& $mpv '--version' 2>$null | Select-Object -First 1)
        if ($ver -match 'mpv\s+([\S]+)') {
            return $Matches[1]
        }
    } catch {}
    return '__present__'
}

function Sync-MpvExeVersionFromOffline {
    $offline = Get-MpvOfflineVersion
    if (-not $offline) { return $false }
    if ($offline -eq '__present__') { return $false }
    $json = Get-InstalledVersions
    if ($json.mpv -eq $offline) { return $false }
    if ($json.mpv -and $json.mpv -ne '') { return $false }
    try { Save-InstalledVersions -ffmpeg $json.ffmpeg -mpv $offline -mpvVariant $json.mpvVariant -mpvsw $json.mpvsw } catch { return $false }
    return $true
}

function Sync-MpvSwVersionFromOffline {
    $offline = Get-MpvSwOfflineVersion
    if (-not $offline) { return $false }
    $json = Get-InstalledVersions
    if ($json.mpvsw -eq $offline) { return $false }
    try { Save-InstalledVersions -ffmpeg $json.ffmpeg -mpv $json.mpv -mpvVariant $json.mpvVariant -mpvsw $offline } catch { return $false }
    return $true
}

# Best effort: if the version file cannot be written, the install functions report it
function Sync-OfflineInstalledVersions {
    $changed = $false
    if (Sync-FFmpegVersionFromOffline) { $changed = $true }
    if (Sync-MpvExeVersionFromOffline) { $changed = $true }
    if (Sync-MpvSwVersionFromOffline)  { $changed = $true }
    return $changed
}

function Get-MpvHashFragment([string]$v) {
    if (-not $v) { return $null }
    $h = $null
    if ($v -match '-g([0-9a-fA-F]{7,})') { $h = $Matches[1].ToLower() }
    elseif ($v -match '-(g?[0-9a-fA-F]{7,})[a-fA-F0-9]*$') { $h = $Matches[1].ToLower() }
    if ($h) { return ($h -replace '^g','') }
    return $null
}

function Rewrite-MpvJsonToOnlineTag([string]$onlineTag) {
    if (-not $onlineTag) { return $false }
    $json = Get-InstalledVersions
    $current = $json.mpv
    if (-not $current) { return $false }
    if ($current -eq $onlineTag) { return $false }

    $localHash  = Get-MpvHashFragment $current
    $remoteHash = Get-MpvHashFragment $onlineTag
    if (-not $localHash -or -not $remoteHash) {
        Log-WarnT 'LogMpvHashMissing' @($current, $onlineTag)
        return $false
    }
    if (-not ($localHash.StartsWith($remoteHash) -or $remoteHash.StartsWith($localHash))) {
        Log-WarnT 'LogMpvHashMismatch' @($localHash, $remoteHash)
        return $false
    }

    $obj = [PSCustomObject]@{
        ffmpeg     = $json.ffmpeg
        mpv        = $onlineTag
        mpvVariant = $(if ($json.mpvVariant) { $json.mpvVariant } else { 'x86_64' })
        mpvsw      = $json.mpvsw
        tools      = $(if ($json.tools) { $json.tools } else { '' })
    }
    try { Write-VersionFile $obj } catch { return $false }
    Log-OKT 'LogMpvJsonCanon' @($onlineTag)
    return $true
}

function Rewrite-FFmpegJsonToOnlineTag([string]$onlineTag) {
    if (-not $onlineTag) { return $false }
    $json = Get-InstalledVersions
    $current = $json.ffmpeg
    if (-not $current) { return $false }
    if ($current -eq $onlineTag) { return $false }

    $localDisplay  = Get-FFmpegDisplayVersion $current
    $remoteDisplay = Get-FFmpegDisplayVersion $onlineTag

    if (-not $localDisplay -or -not $remoteDisplay) {
        Log-WarnT 'LogFFVersionMissing' @($current, $onlineTag)
        return $false
    }
    if ($localDisplay -ne $remoteDisplay) {
        Log-WarnT 'LogFFVersionMismatch' @($localDisplay, $remoteDisplay)
        return $false
    }

    $obj = [PSCustomObject]@{
        ffmpeg     = $onlineTag
        mpv        = $json.mpv
        mpvVariant = $(if ($json.mpvVariant) { $json.mpvVariant } else { '' })
        mpvsw      = $json.mpvsw
        tools      = $(if ($json.tools) { $json.tools } else { '' })
    }
    try { Write-VersionFile $obj } catch { return $false }
    Log-OKT 'LogFFJsonCanon' @($onlineTag)
    return $true
}

# ============================================================
#  DOWNLOAD / EXTRACT
# ============================================================
function Ensure-TempDir {
    if (-not (Test-Path $script:TempDir)) { New-Item -ItemType Directory -Path $script:TempDir | Out-Null }
}
function Remove-TempDir {
    if (Test-Path $script:TempDir) { Remove-Item -Recurse -Force $script:TempDir -ErrorAction SilentlyContinue }
}

function Open-Url([string]$url) {
    try {
        Start-Process $url | Out-Null
        return $true
    } catch {}
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $url
        $psi.UseShellExecute = $true
        [System.Diagnostics.Process]::Start($psi) | Out-Null
        return $true
    } catch {}
    try { [System.Windows.Clipboard]::SetText($url) } catch {}
    Show-Msg ([string]::Format((T 'MsgBrowserFail'), $url)) (T 'MsgTitle') 'OK' 'Warning' | Out-Null
    return $false
}

function Invoke-GitHubJson([string]$url) {
    try {
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Method = 'GET'
        $req.UserAgent = 'MPV-SW-Installer/1.0'
        $req.Accept = 'application/vnd.github+json'
        $req.Timeout = 15000
        $req.ReadWriteTimeout = 15000
        $headers = Get-GitHubHeaders
        if ($headers.ContainsKey('Authorization')) {
            $req.Headers['Authorization'] = $headers['Authorization']
        }
        $resp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $json = $sr.ReadToEnd()
            $sr.Close()
            $script:GitHubRateLimited = $false
            return ($json | ConvertFrom-Json)
        } finally {
            $resp.Close()
        }
    } catch {
        $msg = $_.Exception.Message
        if ($msg -match 'rate limit' -or $msg -match '403') { $script:GitHubRateLimited = $true }
        return $null
    }
}

function Get-FFmpegLatest {
    $mode = Get-FFmpegMode
    if ($script:CacheFFVersion -and $script:CacheFFUrl -and $script:CacheFFMode -eq $mode) {
        $a = [PSCustomObject]@{
            name = [System.IO.Path]::GetFileName($script:CacheFFUrl)
            browser_download_url = $script:CacheFFUrl
        }
        return $script:CacheFFVersion, $a
    }

    if ($mode -eq 'stable') {
        $rel = Invoke-GitHubJson $FFmpegStableApiUrl
        if (-not $rel -or -not $rel.assets) { return $null, $null }
        $asset = $rel.assets | Where-Object {
            $_.name -match '^ffmpeg-.*essentials_build\.7z$' -and $_.name -notmatch 'git'
        } | Select-Object -First 1
        if ($asset) {
            $script:CacheFFVersion = $rel.tag_name
            $script:CacheFFUrl     = $asset.browser_download_url
            $script:CacheFFMode    = $mode
            return $rel.tag_name, $asset
        }
        return $null, $null
    }

    $releases = Invoke-GitHubJson $FFmpegApiUrl
    if (-not $releases) { return $null, $null }
    foreach ($rel in $releases) {
        if (-not $rel.assets) { continue }
        $asset = $rel.assets | Where-Object {
            $_.name -match '^ffmpeg-.*git-.*essentials_build\.7z$'
        } | Select-Object -First 1
        if ($asset) {
            $script:CacheFFVersion = $rel.tag_name
            $script:CacheFFUrl     = $asset.browser_download_url
            $script:CacheFFMode    = $mode
            return $rel.tag_name, $asset
        }
    }
    return $null, $null
}

function Get-MpvLatestRelease {
    if ($script:CacheMpvRelease) { return $script:CacheMpvRelease }
    $r = Invoke-GitHubJson $MpvApiUrl
    if ($r) { $script:CacheMpvRelease = $r }
    return $r
}

function Get-MpvAssetForVariant($release,[string]$variant) {
    if (-not $release -or -not $release.assets) { return $null }
    switch ($variant) {
        'x86_64'    { return ($release.assets | Where-Object { $_.name -match '^mpv-x86_64-\d{8}-git-[A-Za-z0-9]+\.7z$' } | Select-Object -First 1) }
        'x86_64-v3' { return ($release.assets | Where-Object { $_.name -match '^mpv-x86_64-v3-\d{8}-git-[A-Za-z0-9]+\.7z$' } | Select-Object -First 1) }
        'aarch64'   { return ($release.assets | Where-Object { $_.name -match '^mpv-aarch64-\d{8}-git-[A-Za-z0-9]+\.7z$' } | Select-Object -First 1) }
        default     { return ($release.assets | Where-Object { $_.name -match '^mpv-x86_64-\d{8}-git-[A-Za-z0-9]+\.7z$' } | Select-Object -First 1) }
    }
}

function Get-MpvVersionForVariant([string]$variant) {
    $r = Get-MpvLatestRelease
    if (-not $r) { return $null, $null }
    $asset = Get-MpvAssetForVariant $r $variant
    if (-not $asset) { return $r.tag_name, $null }

    $variantVer = $r.tag_name
    if ($asset.name -match '^(mpv-[^-]+(?:-[^-]+)?)-(\d{8})-git-([A-Za-z0-9]+)\.7z$') {
        $variantVer = ($Matches[2] + '-git-' + $Matches[3])
    }
    return $variantVer, $asset
}

function Update-MpvAvailableForSelection {
    $variant = Get-SelectedMpvVariant
    $ver, $asset = Get-MpvVersionForVariant $variant
    if ($ver) {
        $script:CheckedMpvAvailable = $ver
        if ($script:lMpv_Avail) {
            $script:lMpv_Avail.Text = (T 'S2Available') + '  ' + $ver
            $script:lMpv_Avail.Foreground = $script:SUCCESS
        }
    } else {
        $script:CheckedMpvAvailable = $null
        if ($script:lMpv_Avail) {
            $script:lMpv_Avail.Text = (T 'S2Available') + '  ' + (T 'ValueUnknown')
            $script:lMpv_Avail.Foreground = $script:ERROR_C
        }
    }
    if ($script:lMpv_Result) {
        $iv = (Get-InstalledVersions).mpv
        $script:lMpv_Result.Text = $(if ($script:CheckedMpvAvailable) { (Get-ResultIcon $iv $script:CheckedMpvAvailable) } else { (T 'IconUnknown') }) +
            ' ' + (T 'S2Result') + '  ' +
            $(if ($script:CheckedMpvAvailable) { (Get-ResultMessage $iv $script:CheckedMpvAvailable) } else { (T 'ResUnknown') })
    }
    Refresh-SummaryCard
}

function Get-MyLatestRelease {
    if ($script:CacheMyRelease) { return $script:CacheMyRelease }
    $r = Invoke-GitHubJson $MyRepoApiUrl
    if ($r) { $script:CacheMyRelease = $r }
    return $r
}

function Clear-RemoteCache {
    $script:CacheFFVersion  = $null
    $script:CacheFFUrl      = $null
    $script:CacheFFMode     = $null
    $script:CacheMpvRelease = $null
    $script:CacheMyRelease  = $null
}

function Get-SelectedMpvVariant {
    if ($script:rbV2 -and ($script:rbV2.IsChecked -eq $true)) { return 'x86_64-v3' }
    if ($script:rbV3 -and ($script:rbV3.IsChecked -eq $true)) { return 'aarch64' }
    return 'x86_64'
}

# ============================================================
#  EXTRACTION FUNCTIONS (tar.exe with 7zr fallback)
# ============================================================
function Get-7zrExe {
    if ($script:Cached7zrExe -and (Test-Path -LiteralPath $script:Cached7zrExe)) {
        return $script:Cached7zrExe
    }

    # Download 7zr.exe once and cache it in %LOCALAPPDATA%. We deliberately
    # do NOT scan for an already-installed 7-Zip: enumerating Program Files
    # and executing third-party binaries found there can trip antivirus
    # heuristics. Relying on a single known upstream source keeps behaviour
    # predictable and the detection profile clean.
    $cacheDir = Join-Path $env:LOCALAPPDATA 'MPV-SW-Capture'
    if (-not (Test-Path -LiteralPath $cacheDir)) {
        New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
    }
    $sevenZr = Join-Path $cacheDir '7zr.exe'
    if (Test-Path -LiteralPath $sevenZr) {
        $script:Cached7zrExe = $sevenZr
        return $sevenZr
    }

    Log-InfoT 'Log7zDownloading'
    try {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri 'https://www.7-zip.org/a/7zr.exe' -OutFile $sevenZr -UseBasicParsing
        $ProgressPreference = 'Continue'
    } catch {
        Log-ErrorT 'Log7zError' @($_.Exception.Message)
        return $null
    }
    if (-not (Test-Path -LiteralPath $sevenZr)) {
        Log-ErrorT 'Log7zError' @((TK 'ErrDownloadNoFile'))
        return $null
    }
    $script:Cached7zrExe = $sevenZr
    return $sevenZr
}

function Expand-Archive7z {
    param([string]$archive, [string]$dest)

    if (-not (Test-Path $dest)) {
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
    }

    # --- Attempt 1: tar.exe (fast, always present on Windows 10/11) ---
    try {
        $tarExe = if (Test-Path "$env:SystemRoot\System32\tar.exe") { "$env:SystemRoot\System32\tar.exe" } else { "tar.exe" }
        $p = Start-Process -FilePath $tarExe `
            -ArgumentList @("-xf", "`"$archive`"", "-C", "`"$dest`"") `
            -Wait -PassThru -WindowStyle Minimized

        if ($p.ExitCode -eq 0) {
            return $true
        }
        Log-WarnT 'LogTarFailedCode' @($p.ExitCode)
    } catch {
        Log-WarnT 'LogTarError' @($_.Exception.Message)
    }

    # --- Attempt 2: 7zr fallback ---
    # tar may have extracted some files before failing. Clear the destination
    # so 7zr starts from a clean state and we don't end up with a mix of
    # partial extracts.
    try {
        if (Test-Path -LiteralPath $dest) {
            Get-ChildItem -LiteralPath $dest -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    } catch {}

    $sevenZr = Get-7zrExe
    if (-not $sevenZr) {
        Log-ErrorT 'Log7zNoExtractor'
        return $false
    }

    try {
        # 7zr syntax: 7zr.exe x <archive> -o<dest> -y
        # -o<dest> has no space between the flag and the path.
        $outFlag = "-o" + $dest.TrimEnd('\')
        $p = Start-Process -FilePath $sevenZr `
            -ArgumentList @('x', "`"$archive`"", $outFlag, '-y') `
            -Wait -PassThru -WindowStyle Minimized

        if ($p.ExitCode -eq 0) {
            Log-OKT 'Log7zFallbackOK'
            return $true
        }
        Log-ErrorT 'Log7zFallbackCode' @($p.ExitCode)
        return $false
    } catch {
        Log-ErrorT 'Log7zFallbackError' @($_.Exception.Message)
        return $false
    }
}

function Expand-ArchiveZip {
    param([string]$archive, [string]$dest)
    try {
        if (-not (Test-Path $dest)) {
            New-Item -ItemType Directory -Path $dest -Force | Out-Null
        }
        Expand-Archive -Path $archive -DestinationPath $dest -Force -ErrorAction Stop
        return $true
    } catch {
        Log-ErrorT 'LogZipError' @($_.Exception.Message)
        return $false
    }
}

function Download-File([string]$url,[string]$out,[string]$logKey) {
    Log-InfoT $logKey @([System.IO.Path]::GetFileName($out))
    try {
        $ProgressPreference='SilentlyContinue'
        Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing
        $ProgressPreference='Continue'; return $true
    } catch { Log-Error $_.Exception.Message; return $false }
}

# ============================================================
#  CLEAN INSTALL
# ============================================================
# Copies the staging tree into the root dir, preserving relative paths.
# Extracted from the original Do-InstallMySW loop so both the clean
# install path and the normal path can reuse it.
function Copy-StagingToRoot([string]$SourceRoot) {
    $files = Get-ChildItem -Path $SourceRoot -Recurse -File
    if (-not $files -or $files.Count -eq 0) {
        Log-ErrorT 'LogMySWError' @((TK 'ErrZipNoFiles'))
        return $false
    }
    try {
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($SourceRoot.Length).TrimStart('\','/')
            if ([string]::IsNullOrWhiteSpace($rel)) { continue }
            $dest = Join-Path $script:SD $rel
            $destDir = Split-Path -Parent $dest
            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
            Copy-Item -Path $f.FullName -Destination $dest -Force -ErrorAction Stop
        }
        return $true
    } catch {
        Log-ErrorT 'LogMySWError' @($_.Exception.Message)
        return $false
    }
}

# Performs a staged clean install with a fixed-name OLDMSC folder:
#   1. Backs up tools\*.json (user configs) to _temp_installer\_tools_backup
#   2. Writes the merged .installed-versions.json into the STAGING tree
#      under data\ (so the running session never needs to write it after
#      the swap)
#   3. Deletes any previous OLDMSC folder and creates a fresh one
#   4. Moves root -> OLDMSC (excluding the 3 exes, _temp_installer,
#      and any pre-existing OLDMSC* folder)
#   5. Copies staging -> root
#   6. Restores tools\*.json from the backup
# Returns the OLDMSC path on success, $null on failure.
function Invoke-CleanInstall {
    param(
        [string]$StagingRoot,
        [string]$NewVersion
    )
    try {
        # 1. Snapshot current JSON before touching anything
        $oldJson = Get-InstalledVersions

        # 2. Back up user files to _temp_installer\_tools_backup: tools\**\*.json, tools\user\results\*.txt
        #    and the GitHub token (data\.github-token.txt)
        $toolsDir         = Join-Path $script:SD 'tools'
        $toolsBackup      = Join-Path $script:TempDir '_tools_backup'
        $toolsBackupCount = 0
        if (Test-Path $toolsDir) {
            if (Test-Path $toolsBackup) { Remove-Item -Recurse -Force $toolsBackup -ErrorAction SilentlyContinue }
            New-Item -ItemType Directory -Path $toolsBackup -Force | Out-Null
            $userFiles = @(Get-ChildItem -Path $toolsDir -Recurse -Filter '*.json' -File)
            $reportsDir = Join-Path $toolsDir 'user\results'
            if (Test-Path $reportsDir) { $userFiles += @(Get-ChildItem -Path $reportsDir -Filter '*.txt' -File) }
            foreach ($jf in $userFiles) {
                $rel = $jf.FullName.Substring($toolsDir.Length).TrimStart('\','/')
                $dest = Join-Path $toolsBackup $rel
                $destDir = Split-Path -Parent $dest
                if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
                Copy-Item -LiteralPath $jf.FullName -Destination $dest -Force
                $toolsBackupCount++
            }
            if ($toolsBackupCount -gt 0) {
                Log-InfoT 'CleanInstallLogToolsBackup' @($toolsBackupCount)
            }
        }

        $tokenBackup = Join-Path $script:TempDir '_github-token.bak'
        if (Test-Path $script:GitHubTokenFile) {
            Ensure-TempDir
            Copy-Item -LiteralPath $script:GitHubTokenFile -Destination $tokenBackup -Force
        }

        # 3. Write merged JSON into staging (before the move)
        $merged = [PSCustomObject]@{
            ffmpeg     = $oldJson.ffmpeg
            mpv        = $oldJson.mpv
            mpvVariant = $(if ($oldJson.mpvVariant) { $oldJson.mpvVariant } else { '' })
            mpvsw      = $NewVersion
            tools      = $(if ($oldJson.tools) { $oldJson.tools } else { '' })
        }
        Write-VersionFile $merged (Join-Path $StagingRoot 'data\.installed-versions.json')

        # 4. Prepare OLDMSC (fixed name). Wipe the previous one so it always
        #    holds exactly the state that existed before this clean install.
        $oldDir = Join-Path $script:SD 'OLDMSC'
        if (Test-Path $oldDir) {
            Remove-Item -LiteralPath $oldDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        New-Item -ItemType Directory -Path $oldDir -Force | Out-Null

        # 5. Move root -> OLDMSC (with minimal exclusions)
        $keep = @('ffmpeg.exe','ffplay.exe','mpv.exe','_temp_installer','_record','_screenshots')
        $items = Get-ChildItem -Path $script:SD -Force | Where-Object {
            $n = $_.Name
            if ($keep -contains $n) { return $false }
            if ($n -like 'OLDMSC*') { return $false }
            return $true
        }
        $moved = 0
        foreach ($it in $items) {
            try {
                Move-Item -LiteralPath $it.FullName -Destination $oldDir -Force -ErrorAction Stop
                $moved++
            } catch {
                Log-WarnT 'CleanInstallLogFailed' @($it.Name, $_.Exception.Message)
            }
        }
        if ($moved -eq 0) {
            Log-InfoT 'CleanInstallLogNothing'
        } else {
            Log-OKT 'CleanInstallLogMoved' @($moved, 'OLDMSC')
        }

        # 6. Copy staging -> root
        if (-not (Copy-StagingToRoot $StagingRoot)) {
            Log-ErrorT 'CleanInstallLogError' @((TK 'ErrCopyStagingFailed'))
            return $null
        }

        # 7. Restore the files backed up in step 2
        if ($toolsBackupCount -gt 0 -and (Test-Path $toolsBackup)) {
            $restored = 0
            $newToolsDir = Join-Path $script:SD 'tools'
            if (-not (Test-Path $newToolsDir)) {
                New-Item -ItemType Directory -Path $newToolsDir -Force | Out-Null
            }
            $backupFiles = Get-ChildItem -Path $toolsBackup -Recurse -File
            foreach ($bf in $backupFiles) {
                $rel = $bf.FullName.Substring($toolsBackup.Length).TrimStart('\','/')
                $dest = Join-Path $newToolsDir $rel
                $destDir = Split-Path -Parent $dest
                if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
                try {
                    Copy-Item -LiteralPath $bf.FullName -Destination $dest -Force -ErrorAction Stop
                    $restored++
                } catch {
                    Log-WarnT 'CleanInstallLogRestoreFailed' @($rel, $_.Exception.Message)
                }
            }
            Log-OKT 'CleanInstallLogToolsRestore' @($restored)
        }

        if (Test-Path $tokenBackup) {
            try {
                New-Item -ItemType Directory -Path (Split-Path -Parent $script:GitHubTokenFile) -Force | Out-Null
                Copy-Item -LiteralPath $tokenBackup -Destination $script:GitHubTokenFile -Force -ErrorAction Stop
            } catch {
                Log-WarnT 'CleanInstallLogRestoreFailed' @('data\.github-token.txt', $_.Exception.Message)
            }
        }

        Log-OKT 'CleanInstallLogDone' @('OLDMSC')
        return $oldDir
    } catch {
        Log-ErrorT 'CleanInstallLogError' @($_.Exception.Message)
        return $null
    }
}

# ============================================================
#  INSTALLATION FUNCTIONS
# ============================================================
function Do-InstallFFmpeg([bool]$force) {
    Log-InfoT 'LogCheckingFF'
    $installed = (Get-InstalledVersions).ffmpeg
    $remoteVer, $asset = Get-FFmpegLatest
    if (-not $asset -or -not $remoteVer) {
        if ($script:GitHubRateLimited) { Log-WarnT 'LogRateLimit' }
        Log-ErrorT 'LogFFNotFound'
        return $false
    }
    $state = Get-VersionState $installed $remoteVer
    if (-not $force -and $installed -and ($state -eq 'latest' -or $state -eq 'newer')) {
        Log-OKT 'LogFFUpToDate' @($installed)
        $script:CheckedFFAvailable = $remoteVer
        Refresh-VersionLabels
        return $true
    }
    Ensure-TempDir
    $archPath = Join-Path $script:TempDir $asset.name
    $extPath  = Join-Path $script:TempDir 'ffmpeg_extracted'
    if (Test-Path $extPath) { Remove-Item -Recurse -Force $extPath -ErrorAction SilentlyContinue }
    if (-not (Download-File $asset.browser_download_url $archPath 'LogFFDownload')) { return $false }
    Log-InfoT 'LogFFExtracting'
    if (Expand-Archive7z $archPath $extPath) {
        $fe = Get-ChildItem -Path $extPath -Recurse -Filter 'ffmpeg.exe' | Select-Object -First 1
        $fp = Get-ChildItem -Path $extPath -Recurse -Filter 'ffplay.exe' | Select-Object -First 1
        if ($fe -and $fp) {
            Copy-Item $fe.FullName -Destination (Join-Path $script:SD 'ffmpeg.exe') -Force
            Copy-Item $fp.FullName -Destination (Join-Path $script:SD 'ffplay.exe') -Force
            try { Save-InstalledVersions -ffmpeg $remoteVer }
            catch { Log-ErrorT 'LogFFError' @($_.Exception.Message); return $false }
            $script:CheckedFFAvailable = $remoteVer
            Log-OKT 'LogFFDone' @($remoteVer)
            Refresh-VersionLabels
            return $true
        }
        Log-ErrorT 'LogFFNotFound'
        return $false
    }
    Log-ErrorT 'LogFFError' @((TK 'ErrExtractionFailed'))
    return $false
}

function Do-InstallMPV([string]$variant,[bool]$force) {
    Log-InfoT 'LogCheckingMpv'
    $installed = (Get-InstalledVersions).mpv
    $r = Get-MpvLatestRelease
    if (-not $r) {
        if ($script:GitHubRateLimited) { Log-WarnT 'LogRateLimit' }
        Log-ErrorT 'LogApiError' @((TK 'NameMpv'), (TK 'ErrLatestUnavailable'))
        return $false
    }
    $remoteVer, $asset = Get-MpvVersionForVariant $variant
    if (-not $asset) {
        Log-ErrorT 'LogMpvNotFound' @($variant)
        return $false
    }
    $state = Get-VersionState $installed $remoteVer
    if (-not $force -and $installed -and ($state -eq 'latest' -or $state -eq 'newer')) {
        Log-OKT 'LogMpvUpToDate' @($installed)
        $script:CheckedMpvAvailable = $remoteVer
        Refresh-VersionLabels
        return $true
    }
    Ensure-TempDir
    $archPath = Join-Path $script:TempDir $asset.name
    $extPath  = Join-Path $script:TempDir 'mpv_extracted'
    if (Test-Path $extPath) { Remove-Item -Recurse -Force $extPath -ErrorAction SilentlyContinue }
    if (-not (Download-File $asset.browser_download_url $archPath 'LogMpvDownload')) { return $false }
    Log-InfoT 'LogMpvExtracting'
    if (Expand-Archive7z $archPath $extPath) {
        $exe = Get-ChildItem -Path $extPath -Recurse -File | Where-Object { $_.Name -ieq 'mpv.exe' } | Select-Object -First 1
        if (-not $exe) {
            $candidateDir = Get-ChildItem -Path $extPath -Recurse -Directory | Where-Object { $_.Name -match '^mpv($|[\-_])' } | Select-Object -First 1
            if ($candidateDir) {
                $directExe = Join-Path $candidateDir.FullName 'mpv.exe'
                if (Test-Path $directExe) { $exe = Get-Item $directExe }
            }
        }
        if (-not $exe) {
            Log-ErrorT 'LogMpvError' @((TK 'ErrMpvExeNotFound'))
            return $false
        }
        Copy-Item $exe.FullName -Destination (Join-Path $script:SD 'mpv.exe') -Force
        try { Save-InstalledVersions -mpv $remoteVer -mpvVariant $variant }
        catch { Log-ErrorT 'LogMpvError' @($_.Exception.Message); return $false }
        $script:CheckedMpvAvailable = $remoteVer
        Log-OKT 'LogMpvDone' @($remoteVer, $variant)
        Refresh-VersionLabels
        return $true
    }
    Log-ErrorT 'LogMpvError' @((TK 'ErrExtractionFailed'))
    return $false
}

function Do-InstallMySW([bool]$force) {
    Log-InfoT 'LogCheckingMySW'
    [void](Sync-MpvSwVersionFromOffline)
    $installed = (Get-InstalledVersions).mpvsw
    $r = Get-MyLatestRelease
    if (-not $r) {
        if ($script:GitHubRateLimited) { Log-WarnT 'LogRateLimit' }
        Log-ErrorT 'LogApiError' @((TK 'AppTitle'), (TK 'ErrLatestUnavailable'))
        return $false
    }
    $remoteVer = $r.tag_name
    $state = Get-VersionState $installed $remoteVer
    if (-not $force -and $installed -and ($state -eq 'latest' -or $state -eq 'newer')) {
        Log-OKT 'LogMySWUpToDate' @($installed)
        $script:CheckedMyAvailable = $remoteVer
        Refresh-VersionLabels
        return $true
    }
    $asset = $r.assets | Where-Object { $_.name -match '\.zip$' } | Select-Object -First 1
    if (-not $asset) {
        Log-ErrorT 'LogMySWNotFound'
        return $false
    }
    Ensure-TempDir
    $zipPath = Join-Path $script:TempDir $asset.name
    $extPath = Join-Path $script:TempDir 'mpvsw_extracted'
    if (Test-Path $extPath) { Remove-Item -Recurse -Force $extPath -ErrorAction SilentlyContinue }
    if (-not (Download-File $asset.browser_download_url $zipPath 'LogMySWDownload')) { return $false }
    Log-InfoT 'LogMySWExtracting'
    if (Expand-ArchiveZip $zipPath $extPath) {
        # Detect whether the ZIP wraps its payload in a single root folder
        $items       = Get-ChildItem -Path $extPath -Force
        $directories = $items | Where-Object { $_.PSIsContainer }
        $files       = $items | Where-Object { -not $_.PSIsContainer }
        $sourceRoot  = $extPath
        if ($directories.Count -eq 1 -and $files.Count -eq 0) {
            $sourceRoot = $directories[0].FullName
            Log-InfoT 'LogExtractRootFolder' @($directories[0].Name)
        } else {
            Log-InfoT 'LogExtractRootFiles'
        }

        # --- Clean install branch ---
        $cleanWanted = ($script:chkCleanInstall.IsChecked -eq $true) -and $installed
        if ($cleanWanted -and ($state -eq 'outdated' -or $force)) {
            Log-InfoT 'LogCleanRequested'
            $oldDir = Invoke-CleanInstall -StagingRoot $sourceRoot -NewVersion $remoteVer
            if ($oldDir) {
                $script:CheckedMyAvailable = $remoteVer
                $script:CleanInstallDone   = $oldDir
                return $true
            }
            Log-WarnT 'LogCleanFallback'
        }

        if (-not (Copy-StagingToRoot $sourceRoot)) { return $false }
        try { Save-InstalledVersions -mpvsw $remoteVer }
        catch { Log-ErrorT 'LogMySWError' @($_.Exception.Message); return $false }
        $script:CheckedMyAvailable = $remoteVer
        Log-OKT 'LogMySWDone' @($remoteVer)
        Refresh-VersionLabels
        return $true
    }
    Log-ErrorT 'LogMySWError' @((TK 'ErrExtractionFailed'))
    return $false
}

# ============================================================
#  EXTRA TOOLS INSTALLATION (WITH VERSION CHECK)
# ============================================================
function Do-InstallExtraTools([bool]$force) {
    Log-InfoT 'ExtraToolsLogInstall'

    $r = Get-MyLatestRelease
    if (-not $r) {
        if ($script:GitHubRateLimited) { Log-WarnT 'LogRateLimit' }
        Log-ErrorT 'LogApiError' @((TK 'AppTitle'), (TK 'ErrLatestUnavailable'))
        return $false
    }

    $asset = $r.assets | Where-Object { $_.name -like $script:ExtraToolsZipPattern } | Select-Object -First 1
    if (-not $asset) {
        Log-ErrorT 'ExtraToolsNotFound'
        return $false
    }

    # Extract version from asset name (e.g. TOOLS-MSC-v5.0.0.zip -> v5.0.0).
    # Fallback to release tag_name if the pattern is not recognized.
    $remoteVer = $r.tag_name
    if ($asset.name -match '(v\d+\.\d+\.\d+)') {
        $remoteVer = $Matches[1]
    }

    $json = Get-InstalledVersions
    $installedVer = $json.tools
    if (-not $force -and $installedVer -and $installedVer -eq $remoteVer) {
        Log-OKT 'ExtraToolsAlreadyInstalled'
        return $true
    }

    Ensure-TempDir
    $zipPath = Join-Path $script:TempDir $asset.name
    $extPath = Join-Path $script:TempDir 'extratools_extracted'
    if (Test-Path $extPath) { Remove-Item -Recurse -Force $extPath -ErrorAction SilentlyContinue }
    if (-not (Download-File $asset.browser_download_url $zipPath 'ExtraToolsLogDownload')) { return $false }
    Log-InfoT 'ExtraToolsLogExtracting'
    if (Expand-ArchiveZip $zipPath $extPath) {
        $items       = Get-ChildItem -Path $extPath -Force
        $directories = $items | Where-Object { $_.PSIsContainer }
        $files       = $items | Where-Object { -not $_.PSIsContainer }
        $sourceRoot  = $extPath
        if ($directories.Count -eq 1 -and $files.Count -eq 0) {
            $sourceRoot = $directories[0].FullName
            Log-InfoT 'LogExtraExtractRootFolder' @($directories[0].Name)
        } else {
            Log-InfoT 'LogExtraExtractRootFiles'
        }

        $allFiles = Get-ChildItem -Path $sourceRoot -Recurse -File
        if (-not $allFiles -or $allFiles.Count -eq 0) {
            Log-ErrorT 'ExtraToolsLogError' @((TK 'ErrZipNoFilesTools'))
            return $false
        }

        $copied = 0
        foreach ($f in $allFiles) {
            $relPath = $f.FullName.Substring($sourceRoot.Length).TrimStart('\','/')
            if ([string]::IsNullOrWhiteSpace($relPath)) { continue }

            $destFile = Join-Path $script:SD $relPath
            $destDir  = Split-Path -Parent $destFile
            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
            Copy-Item -Path $f.FullName -Destination $destFile -Force
            $copied++
        }

        if ($copied -gt 0) {
            try { Save-InstalledVersions -tools $remoteVer }
            catch { Log-ErrorT 'ExtraToolsLogError' @($_.Exception.Message); return $false }
            Log-OKT 'ExtraToolsInstalled'
            return $true
        }
        Log-WarnT 'ExtraToolsLogNoFiles'
        return $false
    }
    Log-ErrorT 'ExtraToolsLogError' @((TK 'ErrExtractionFailed'))
    return $false
}

# ============================================================
#  VERSION STATUS HELPERS
# ============================================================
function Normalize-VersionForCompare([string]$v) {
    if (-not $v) { return -1 }
    if ($v -match '^v?(\d+)\.(\d+)\.(\d+)$') {
        return [int]$Matches[1] * 1000000 + [int]$Matches[2] * 1000 + [int]$Matches[3]
    }
    if ($v -match '^(\d{4})-(\d{2})-(\d{2})') {
        return [int](($Matches[1] + $Matches[2] + $Matches[3]) -join '')
    }
    if ($v -match '^(\d{8})') {
        return [int]$Matches[1]
    }
    return -1
}

function Get-VersionState([string]$installed,[string]$available) {
    if (-not $installed) { return 'missing' }
    $i = Normalize-VersionForCompare $installed
    $a = Normalize-VersionForCompare $available
    if ($i -lt 0 -or $a -lt 0) {
        if ($installed -eq $available) { return 'latest' }
        return 'outdated'
    }
    if ($i -eq $a) { return 'latest' }
    if ($i -lt $a) { return 'outdated' }
    return 'newer'
}

function Get-ResultMessage([string]$installed,[string]$available) {
    switch (Get-VersionState $installed $available) {
        'latest'   { return T 'ResLatest' }
        'outdated' { return T 'ResUpdate' }
        'newer'    { return T 'ResNewer' }
        default    { return T 'ResMissing' }
    }
}

function Get-ResultIcon([string]$installed,[string]$available) {
    switch (Get-VersionState $installed $available) {
        'latest'   { return T 'IconLatest' }
        'outdated' { return T 'IconUpdate' }
        'newer'    { return T 'IconNewer' }
        default    { return T 'IconMissing' }
    }
}

function Get-FFmpegDisplayVersion([string]$v) {
    if (-not $v) { return $v }
    if ($v -match '^([0-9]+(\.[0-9]+){1,3})') {
        return $Matches[1]
    }
    return $v
}

# ============================================================
#  WPF WINDOW
# ============================================================
$stylesXaml = @'
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="#26231A"/>
      <Setter Property="BorderBrush" Value="#FBBF24"/>
      <Setter Property="BorderThickness" Value="0,3,0,0"/>
      <Setter Property="CornerRadius" Value="10"/>
      <Setter Property="Padding" Value="16,12,16,14"/>
    </Style>

    <Style x:Key="BtnPrimary" TargetType="Button">
      <Setter Property="Background" Value="#FBBF24"/>
      <Setter Property="Foreground" Value="#12110E"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" TextElement.Foreground="{TemplateBinding Foreground}"/>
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
      <Setter Property="Foreground" Value="#FBBF24"/>
      <Setter Property="Background" Value="#1C1A14"/>
      <Setter Property="BorderBrush" Value="#FBBF24"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8">
              <Grid>
                <Border x:Name="hv" Background="#FFFFFF" Opacity="0" CornerRadius="7" IsHitTestVisible="False"/>
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" TextElement.Foreground="{TemplateBinding Foreground}"/>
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

    <Style x:Key="BtnManual" TargetType="Button" BasedOn="{StaticResource BtnSecondary}">
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="Background" Value="#2D261A"/>
      <Setter Property="BorderBrush" Value="#FB923C"/>
    </Style>

    <Style x:Key="BtnGhost" TargetType="Button">
      <Setter Property="Foreground" Value="#8C826E"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" TextElement.Foreground="{TemplateBinding Foreground}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#26231A"/>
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
              <ContentPresenter x:Name="cp" HorizontalAlignment="Center" VerticalAlignment="Center" TextElement.Foreground="{TemplateBinding Foreground}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#FF6464"/>
                <Setter TargetName="cp" Property="TextElement.Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="#E6E1D2"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <StackPanel Orientation="Horizontal" Background="Transparent">
              <Border x:Name="box" Width="14" Height="14" Background="#1C1A14" BorderBrush="#8C826E" BorderThickness="1" CornerRadius="7" Margin="0,0,6,0" VerticalAlignment="Center">
                <Ellipse x:Name="check" Width="6" Height="6" Fill="#FBBF24" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
              </Border>
              <ContentPresenter VerticalAlignment="Center" TextElement.Foreground="{TemplateBinding Foreground}"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="BorderBrush" Value="#FBBF24"/>
                <Setter TargetName="check" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#E6E1D2"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" Background="Transparent">
              <Border x:Name="box" Width="15" Height="15" Background="#1C1A14" BorderBrush="#8C826E" BorderThickness="1" CornerRadius="4" Margin="0,0,7,0" VerticalAlignment="Center">
                <Path x:Name="check" Data="M3,7.5 L6,10.5 L11.5,4" Stroke="#FBBF24" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Visibility="Collapsed" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <ContentPresenter VerticalAlignment="Center" TextElement.Foreground="{TemplateBinding Foreground}"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="BorderBrush" Value="#FBBF24"/>
                <Setter TargetName="check" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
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
                        <Border Background="#4D4636" CornerRadius="4" Margin="2,0,2,0"/>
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
        x:Name="win" Title="" Width="1160" Height="800"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI Variable Text, Segoe UI" UseLayoutRounding="True">
  <Window.Resources>
__STYLES__
  </Window.Resources>

  <Grid>
    <Border CornerRadius="16" Background="#12110E" BorderBrush="#26231A" BorderThickness="1">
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
                  <GradientStop Color="#FBBF24" Offset="0"/>
                  <GradientStop Color="#FB923C" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
            </Border>
            <Image x:Name="icoImg" Width="18" Height="18" Margin="0,0,10,0" Visibility="Collapsed" RenderOptions.BitmapScalingMode="HighQuality"/>
            <TextBlock x:Name="lTitleBar" FontSize="12" FontWeight="SemiBold" Foreground="#8C826E" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
            <Button x:Name="btnLang" Style="{StaticResource BtnGhost}" Foreground="#FBBF24" Width="46" Height="28" FontSize="11.5" FontWeight="Bold" Margin="0,0,8,0"/>
            <Button x:Name="btnMin" Style="{StaticResource BtnGhost}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE921;"/>
            <Button x:Name="btnX" Style="{StaticResource BtnGhostClose}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE8BB;"/>
          </StackPanel>
        </Grid>

        <!-- Content -->
        <Grid Grid.Row="1" Margin="20,0,20,20">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
          </Grid.RowDefinitions>

          <!-- Header -->
          <StackPanel Grid.Row="0" Margin="0,0,0,14">
            <TextBlock x:Name="lAppTitle" FontSize="26" FontWeight="Bold" Foreground="#FBBF24"/>
            <TextBlock x:Name="lAppSub" FontSize="12.5" Foreground="#8C826E" Margin="0,2,0,0"/>
            <TextBlock x:Name="lHeaderNote" FontSize="11" Foreground="#FB923C" Margin="0,3,0,0"/>
          </StackPanel>

          <!-- Cards -->
          <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/>
              <ColumnDefinition Width="16"/>
              <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="14"/>
              <RowDefinition Height="*"/>
              <RowDefinition Height="14"/>
              <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>

            <!-- Card 1: ffmpeg + ffplay -->
            <Border Grid.Row="0" Grid.Column="0" Style="{StaticResource Card}">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Grid.RowDefinitions>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <TextBlock x:Name="lS1Title" Grid.ColumnSpan="2" FontSize="13" FontWeight="Bold" Foreground="#FBBF24" Margin="0,0,0,4"/>
                <TextBlock x:Name="lFF_Desc" Grid.Row="1" Grid.ColumnSpan="2" FontSize="11" Foreground="#8C826E" TextWrapping="Wrap" Margin="0,0,0,10"/>
                <StackPanel Grid.Row="2" Grid.Column="0" Margin="0,0,14,0">
                  <TextBlock x:Name="lFF_Inst" FontSize="12" FontWeight="Bold" Foreground="#DCC882" TextWrapping="Wrap" Margin="0,0,0,4"/>
                  <TextBlock x:Name="lFF_Avail" FontSize="11" Foreground="#8C826E" TextWrapping="Wrap" Margin="0,0,0,6"/>
                  <TextBlock x:Name="lFF_Result" FontSize="11" FontWeight="Bold" Foreground="#E6E1D2" TextWrapping="Wrap"/>
                </StackPanel>
                <StackPanel Grid.Row="2" Grid.Column="1" Width="180">
                  <Button x:Name="btnFF_C" Style="{StaticResource BtnSecondary}" Height="28" FontSize="11" Margin="0,0,0,6"/>
                  <Button x:Name="btnFF_I" Style="{StaticResource BtnPrimary}" Background="#FBBF24" Height="32" FontSize="12" Margin="0,0,0,6"/>
                  <Button x:Name="btnFF_M" Style="{StaticResource BtnManual}" Height="28" FontSize="11"/>
                </StackPanel>
                <StackPanel Grid.Row="3" Grid.ColumnSpan="2" Orientation="Horizontal" Margin="0,10,0,0">
                  <TextBlock x:Name="lFFMode" FontSize="11" FontWeight="Bold" Foreground="#8C826E" VerticalAlignment="Center" Margin="0,0,10,0"/>
                  <RadioButton x:Name="rbFFStable" GroupName="FFMode" IsChecked="True" FontWeight="SemiBold" Margin="0,0,16,0"/>
                  <RadioButton x:Name="rbFFDaily" GroupName="FFMode" FontWeight="SemiBold"/>
                </StackPanel>
              </Grid>
            </Border>

            <!-- Card 2: mpv -->
            <Border Grid.Row="0" Grid.Column="2" Style="{StaticResource Card}">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Grid.RowDefinitions>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <TextBlock x:Name="lS2Title" Grid.ColumnSpan="2" FontSize="13" FontWeight="Bold" Foreground="#FBBF24" Margin="0,0,0,4"/>
                <TextBlock x:Name="lMpv_Desc" Grid.Row="1" Grid.ColumnSpan="2" FontSize="11" Foreground="#8C826E" TextWrapping="Wrap" Margin="0,0,0,10"/>
                <StackPanel Grid.Row="2" Grid.Column="0" Margin="0,0,14,0">
                  <TextBlock x:Name="lMpv_Inst" FontSize="12" FontWeight="Bold" Foreground="#DCC882" TextWrapping="Wrap" Margin="0,0,0,4"/>
                  <TextBlock x:Name="lMpv_Avail" FontSize="11" Foreground="#8C826E" TextWrapping="Wrap" Margin="0,0,0,6"/>
                  <TextBlock x:Name="lMpv_Result" FontSize="11" FontWeight="Bold" Foreground="#E6E1D2" TextWrapping="Wrap"/>
                </StackPanel>
                <StackPanel Grid.Row="2" Grid.Column="1" Width="180">
                  <Button x:Name="btnMpv_C" Style="{StaticResource BtnSecondary}" Height="28" FontSize="11" Margin="0,0,0,6"/>
                  <Button x:Name="btnMpv_I" Style="{StaticResource BtnPrimary}" Background="#FBBF24" Height="32" FontSize="12" Margin="0,0,0,6"/>
                  <Button x:Name="btnMpv_M" Style="{StaticResource BtnManual}" Height="28" FontSize="11"/>
                </StackPanel>
                <WrapPanel Grid.Row="3" Grid.ColumnSpan="2" Margin="0,10,0,0">
                  <TextBlock x:Name="lVarLbl" FontSize="11" FontWeight="Bold" Foreground="#8C826E" VerticalAlignment="Center" Margin="0,0,10,4"/>
                  <RadioButton x:Name="rbV1" GroupName="MpvVariant" IsChecked="True" Margin="0,0,14,4"/>
                  <RadioButton x:Name="rbV2" GroupName="MpvVariant" Margin="0,0,14,4"/>
                  <RadioButton x:Name="rbV3" GroupName="MpvVariant" Margin="0,0,0,4"/>
                </WrapPanel>
              </Grid>
            </Border>

            <!-- Card 3: MPV-SW-Capture + clean install + extra tools -->
            <Border Grid.Row="2" Grid.Column="0" Style="{StaticResource Card}">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Grid.RowDefinitions>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <TextBlock x:Name="lS3Title" Grid.ColumnSpan="2" FontSize="13" FontWeight="Bold" Foreground="#FBBF24" Margin="0,0,0,4"/>
                <TextBlock x:Name="lMySW_Desc" Grid.Row="1" Grid.ColumnSpan="2" FontSize="11" Foreground="#8C826E" TextWrapping="Wrap" Margin="0,0,0,10"/>
                <StackPanel Grid.Row="2" Grid.Column="0" Margin="0,0,14,0">
                  <TextBlock x:Name="lMySW_Inst" FontSize="12" FontWeight="Bold" Foreground="#DCC882" TextWrapping="Wrap" Margin="0,0,0,4"/>
                  <TextBlock x:Name="lMySW_Avail" FontSize="11" Foreground="#8C826E" TextWrapping="Wrap" Margin="0,0,0,6"/>
                  <TextBlock x:Name="lMySW_Result" FontSize="11" FontWeight="Bold" Foreground="#E6E1D2" TextWrapping="Wrap"/>
                </StackPanel>
                <StackPanel Grid.Row="2" Grid.Column="1" Width="180">
                  <Button x:Name="btnMySW_C" Style="{StaticResource BtnSecondary}" Height="28" FontSize="11" Margin="0,0,0,6"/>
                  <Button x:Name="btnMySW_I" Style="{StaticResource BtnPrimary}" Background="#FBBF24" Height="32" FontSize="12" Margin="0,0,0,6"/>
                  <Button x:Name="btnMySW_M" Style="{StaticResource BtnManual}" Height="28" FontSize="11"/>
                </StackPanel>
                <StackPanel Grid.Row="3" Grid.ColumnSpan="2" Margin="0,12,0,0">
                  <CheckBox x:Name="chkCleanInstall" IsChecked="True" FontWeight="SemiBold" Margin="0,0,0,12"/>
                  <TextBlock x:Name="lExtraToolsTitle" FontSize="12" FontWeight="Bold" Foreground="#4ADE80" Margin="0,0,0,6"/>
                  <Button x:Name="btnExtraInstall" Style="{StaticResource BtnPrimary}" Background="#4ADE80" Height="32" MinWidth="220" HorizontalAlignment="Left" FontSize="12" Padding="14,0" Margin="0,0,0,8"/>
                  <CheckBox x:Name="chkExtraWithAll" IsChecked="True"/>
                </StackPanel>
              </Grid>
            </Border>

            <!-- Card 4: installed versions + log -->
            <Border Grid.Row="2" Grid.Column="2" Style="{StaticResource Card}">
              <Grid>
                <Grid.RowDefinitions>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="Auto"/>
                  <RowDefinition Height="*"/>
                </Grid.RowDefinitions>
                <TextBlock x:Name="lS4Title" Grid.Row="0" FontSize="13" FontWeight="Bold" Foreground="#FBBF24" Margin="0,0,0,4"/>
                <TextBlock x:Name="lS4Lbl" Grid.Row="1" FontSize="11" Foreground="#8C826E" TextWrapping="Wrap" Margin="0,0,0,6"/>
                <RichTextBox x:Name="rtbSummary" Grid.Row="2" Height="98" Background="Transparent" BorderThickness="0" IsReadOnly="True" Foreground="#FBBF24" FontFamily="Consolas" FontSize="11" Padding="0" VerticalScrollBarVisibility="Disabled" HorizontalScrollBarVisibility="Disabled" Margin="0,0,0,8">
                  <RichTextBox.Resources>
                    <Style TargetType="Paragraph"><Setter Property="Margin" Value="0"/></Style>
                  </RichTextBox.Resources>
                </RichTextBox>
                <TextBlock x:Name="lLogLbl" Grid.Row="3" FontSize="11" FontWeight="Bold" Foreground="#8C826E" Margin="0,0,0,4"/>
                <Border Grid.Row="4" Background="#16140F" CornerRadius="6" Padding="4" MinHeight="70">
                  <RichTextBox x:Name="rtbLog" Background="Transparent" BorderThickness="0" IsReadOnly="True" Foreground="#E6E1D2" FontFamily="Consolas" FontSize="11" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                    <RichTextBox.Resources>
                      <Style TargetType="Paragraph"><Setter Property="Margin" Value="0,0,0,2"/></Style>
                    </RichTextBox.Resources>
                  </RichTextBox>
                </Border>
              </Grid>
            </Border>

            <!-- Card 5: actions -->
            <Border Grid.Row="4" Grid.Column="0" Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock x:Name="lActTitle" FontSize="13" FontWeight="Bold" Foreground="#FBBF24" Margin="0,0,0,8"/>
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="1.3*"/>
                    <ColumnDefinition Width="1.2*"/>
                  </Grid.ColumnDefinitions>
                  <Button x:Name="btnCheckAll" Grid.Column="0" Style="{StaticResource BtnSecondary}" Height="32" FontSize="12" Margin="0,0,8,0"/>
                  <Button x:Name="btnUpdateAll" Grid.Column="1" Style="{StaticResource BtnPrimary}" Background="#4ADE80" Height="32" FontSize="12" Margin="0,0,8,0"/>
                  <Button x:Name="btnForce" Grid.Column="2" Style="{StaticResource BtnSecondary}" Foreground="#FF6464" BorderBrush="#FF6464" Height="32" FontSize="12"/>
                </Grid>
              </StackPanel>
            </Border>

            <!-- Card 6: status -->
            <Border Grid.Row="4" Grid.Column="2" Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock x:Name="lStatusTitle" FontSize="13" FontWeight="Bold" Foreground="#FBBF24" Margin="0,0,0,8"/>
                <TextBlock x:Name="lStatus" FontSize="12" Foreground="#8C826E" TextWrapping="Wrap" MinHeight="32"/>
              </StackPanel>
            </Border>
          </Grid>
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
    [System.Windows.MessageBox]::Show((T 'MsgXamlError') + "`r`n" + $_.Exception.Message, (T 'MsgErrorTitle'), 'OK', 'Error') | Out-Null
    exit 1
}
$script:window = $window

# Find all controls (each one becomes a script-scope variable with the same name)
$controlNames = @(
    'titleBar','btnLang','btnMin','btnX','lTitleBar','icoBadge','icoImg',
    'lAppTitle','lAppSub','lHeaderNote',
    'lS1Title','lFF_Desc','lFF_Inst','lFF_Avail','lFF_Result','btnFF_C','btnFF_I','btnFF_M','lFFMode','rbFFStable','rbFFDaily',
    'lS2Title','lMpv_Desc','lMpv_Inst','lMpv_Avail','lMpv_Result','btnMpv_C','btnMpv_I','btnMpv_M','lVarLbl','rbV1','rbV2','rbV3',
    'lS3Title','lMySW_Desc','lMySW_Inst','lMySW_Avail','lMySW_Result','btnMySW_C','btnMySW_I','btnMySW_M',
    'chkCleanInstall','lExtraToolsTitle','btnExtraInstall','chkExtraWithAll',
    'lS4Title','lS4Lbl','rtbSummary','lLogLbl','rtbLog',
    'lActTitle','btnCheckAll','btnUpdateAll','btnForce','lStatusTitle','lStatus'
)
foreach ($n in $controlNames) { Set-Variable -Name $n -Value $window.FindName($n) -Scope Script }

# ============================================================
#  WINDOW ICON (data\icon\installmsc.ico) + height fit
# ============================================================
$script:IconPath = $null
foreach ($cand in @(
    (Join-Path $script:RootDir 'data\icon\installmsc.ico'),
    $(if ($PSScriptRoot) { Join-Path $PSScriptRoot '..\icon\installmsc.ico' }),
    $(if ($PSScriptRoot) { Join-Path $PSScriptRoot 'icon\installmsc.ico' })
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

# Never bigger than the screen work area
try {
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($window.Height -gt ($wa.Height - 16)) { $window.Height = [math]::Max(600, $wa.Height - 16) }
    if ($window.Width  -gt ($wa.Width  - 16)) { $window.Width  = [math]::Max(900, $wa.Width  - 16) }
} catch { }

# ============================================================
#  LOGGING & STATUS (history keeps translation KEYS)
# ============================================================
$script:LogHistory = New-Object System.Collections.ArrayList
$script:MaxLogEntries = 300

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
        $fa = Resolve-FmtArgs $Entry.FmtArgs
        if (($null -ne $fa) -and ($fa.Count -gt 0)) {
            try { $t = [string]::Format($t, [object[]]$fa) } catch {}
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
        $script:rtbLog.Document.Blocks.Add($para) | Out-Null
    } catch {}
}

function Add-LogAndShow {
    param($Entry)
    Write-LogEntryToUi $Entry
    while ($script:rtbLog.Document.Blocks.Count -gt $script:MaxLogEntries) {
        $script:rtbLog.Document.Blocks.Remove($script:rtbLog.Document.Blocks.FirstBlock) | Out-Null
    }
    $script:rtbLog.ScrollToEnd()
    Pump-Ui
}

# Clears the log box and redraws the whole history in the ACTIVE language
function Refresh-LogDisplay {
    try {
        $script:rtbLog.Document.Blocks.Clear()
        foreach ($entry in $script:LogHistory) { Write-LogEntryToUi $entry }
        if ($script:rtbLog.Document.Blocks.Count -gt 0) { $script:rtbLog.ScrollToEnd() }
        Pump-Ui
    } catch {}
}

# Raw (fixed text, NOT translatable: only for system/exception messages)
function Log-Info([string]$m)  { Add-LogAndShow (New-LogEntry -Type 'Raw' -Text $m -Brush $script:TEXT) }
function Log-OK([string]$m)    { Add-LogAndShow (New-LogEntry -Type 'Raw' -Text $m -Brush $script:SUCCESS) }
function Log-Warn([string]$m)  { Add-LogAndShow (New-LogEntry -Type 'Raw' -Text $m -Brush $script:NOTE_C) }
function Log-Error([string]$m) { Add-LogAndShow (New-LogEntry -Type 'Raw' -Text $m -Brush $script:ERROR_C) }

# Translatable (key + optional format arguments; an argument may be (TK 'Key') to be translated too)
function Log-InfoT([string]$Key, [object[]]$FmtArgs)  { Add-LogAndShow (New-LogEntry -Type 'Translated' -Key $Key -FmtArgs $FmtArgs -Brush $script:TEXT) }
function Log-OKT([string]$Key, [object[]]$FmtArgs)    { Add-LogAndShow (New-LogEntry -Type 'Translated' -Key $Key -FmtArgs $FmtArgs -Brush $script:SUCCESS) }
function Log-WarnT([string]$Key, [object[]]$FmtArgs)  { Add-LogAndShow (New-LogEntry -Type 'Translated' -Key $Key -FmtArgs $FmtArgs -Brush $script:NOTE_C) }
function Log-ErrorT([string]$Key, [object[]]$FmtArgs) { Add-LogAndShow (New-LogEntry -Type 'Translated' -Key $Key -FmtArgs $FmtArgs -Brush $script:ERROR_C) }

# Status line also stores a KEY, so it is retranslated when the language changes
$script:StatusKey   = 'StatusReady'
$script:StatusBrush = $script:MUTED

function Render-Status {
    $script:lStatus.Text = T $script:StatusKey
    $script:lStatus.Foreground = $script:StatusBrush
}
function Set-Status([string]$Key, $Brush) {
    if ($script:GitHubRateLimited -and $Key -ne 'StatusRateLimitInline') {
        $Key = 'StatusRateLimitInline'
        $Brush = $script:NOTE_C
    }
    $script:StatusKey   = $Key
    $script:StatusBrush = if ($Brush) { $Brush } else { $script:MUTED }
    Render-Status
    Pump-Ui
}
function Set-BlockedStatus {
    $script:GitHubRateLimited = $true
    $script:StatusKey   = 'StatusRateLimitInline'
    $script:StatusBrush = $script:NOTE_C
    Render-Status
    Pump-Ui
}
function Set-ApiStatus([string]$Key, $Brush) {
    if ($Key) {
        $script:StatusKey   = $Key
        $script:StatusBrush = if ($Brush) { $Brush } else { $script:MUTED }
        Render-Status
    }
    Pump-Ui
}

function Show-Msg([string]$Text, [string]$Title, $Buttons = 'OK', $Icon = 'None') {
    try { return [System.Windows.MessageBox]::Show($script:window, $Text, $Title, $Buttons, $Icon) }
    catch { return [System.Windows.MessageBox]::Show($Text, $Title, $Buttons, $Icon) }
}

function Test-AllAvailUnknown {
    return (-not ($script:CheckedFFAvailable -or $script:CheckedMpvAvailable -or $script:CheckedMyAvailable))
}

# ============================================================
#  VERSION CARDS
# ============================================================
function Add-RtbLine {
    param($Rtb, [string]$Text, $Brush)
    $p = New-Object System.Windows.Documents.Paragraph
    $p.Margin = [System.Windows.Thickness]::new(0)
    $r = New-Object System.Windows.Documents.Run -ArgumentList $Text
    $r.Foreground = $Brush
    [void]$p.Inlines.Add($r)
    [void]$Rtb.Document.Blocks.Add($p)
}

function Refresh-SummaryCard {
    if ($null -eq $script:rtbSummary) { return }
    $v = Get-InstalledVersions
    $script:rtbSummary.Document.Blocks.Clear()
    $myOff = Get-MpvSwOfflineVersion
    $dash  = T 'ValueNone'

    # Ver = '' when nothing is installed (so the state becomes 'missing'); Show = text to display
    $myVer = if ($myOff) { $myOff } elseif ($v.mpvsw) { $v.mpvsw } else { '' }
    $items = @(
        @{
            Name  = (T 'NameFFmpeg')
            Ver   = $(if ($v.ffmpeg) { $v.ffmpeg } else { '' })
            Show  = $(if ($v.ffmpeg) { Get-FFmpegDisplayVersion $v.ffmpeg } else { $dash })
            Avail = $script:CheckedFFAvailable
        },
        @{
            Name  = (T 'NameMpv')
            Ver   = $(if ($v.mpv) { $v.mpv } else { '' })
            Show  = $(if ($v.mpv) { "$($v.mpv) [$($v.mpvVariant)]" } else { $dash })
            Avail = $script:CheckedMpvAvailable
        },
        @{
            Name  = (T 'NameMpvSw')
            Ver   = $myVer
            Show  = $(if ($myVer) { $myVer } else { $dash })
            Avail = $script:CheckedMyAvailable
        }
    )

    foreach ($it in $items) {
        if (-not $it.Avail) {
            $icon = T 'IconUnknown'
            $lineBrush = $script:MUTED
            $msg = T 'SumUnknown'
        }
        else {
            $state = Get-VersionState $it.Ver $it.Avail
            switch ($state) {
                'latest'   { $icon = T 'IconLatest';  $lineBrush = $script:SUCCESS; $msg = T 'SumLatest' }
                'outdated' { $icon = T 'IconUpdate';  $lineBrush = $script:NOTE_C;   $msg = T 'SumOutdated' }
                'newer'    { $icon = T 'IconNewer';   $lineBrush = $script:ACCENT3;  $msg = T 'SumNewer' }
                default    { $icon = T 'IconMissing'; $lineBrush = $script:ERROR_C;  $msg = T 'SumMissing' }
            }
        }
        Add-RtbLine $script:rtbSummary ("{0} {1,-10} {2}" -f $icon, $it.Name, $it.Show) $lineBrush
        Add-RtbLine $script:rtbSummary ("   {0}" -f $msg) $script:MUTED
    }
    Pump-Ui
}

function Update-ButtonStates {
    $v = Get-InstalledVersions
    $ffState = Get-VersionState $v.ffmpeg $script:CheckedFFAvailable
    if ($script:btnFF_I) { $script:btnFF_I.IsEnabled = (-not ($ffState -eq 'latest' -or $ffState -eq 'newer')) }

    $mpvState = Get-VersionState $v.mpv $script:CheckedMpvAvailable
    if ($script:btnMpv_I) { $script:btnMpv_I.IsEnabled = (-not ($mpvState -eq 'latest' -or $mpvState -eq 'newer')) }

    $myState = Get-VersionState $v.mpvsw $script:CheckedMyAvailable
    if ($script:btnMySW_I) { $script:btnMySW_I.IsEnabled = (-not ($myState -eq 'latest' -or $myState -eq 'newer')) }

    # Clean install checkbox is only meaningful if something is already installed.
    if ($script:chkCleanInstall) {
        $hasInstalled = [bool]$v.mpvsw
        $script:chkCleanInstall.IsEnabled = $hasInstalled
        if (-not $hasInstalled) { $script:chkCleanInstall.IsChecked = $false }
    }
}

function Refresh-VersionLabels {
    [void](Sync-OfflineInstalledVersions)
    $v     = Get-InstalledVersions
    $myOff = Get-MpvSwOfflineVersion
    $unk   = T 'ValueUnknown'
    $icoU  = T 'IconUnknown'

    $ffRaw      = if ($v.ffmpeg) { Get-FFmpegDisplayVersion $v.ffmpeg } else { T 'S1None' }
    $ffInstTxt  = if ($ffRaw.Length -gt 36) { $ffRaw.Substring(0,34) + '..' } else { $ffRaw }
    $mpvRaw     = if ($v.mpv) { $v.mpv } else { T 'S2None' }
    $mpvInstTxt = if ($mpvRaw.Length -gt 36) { $mpvRaw.Substring(0,34) + '..' } else { $mpvRaw }
    $myRaw      = if ($myOff) { $myOff } elseif ($v.mpvsw) { $v.mpvsw } else { T 'S3None' }
    $myInstTxt  = if ($myRaw.Length -gt 36) { $myRaw.Substring(0,34) + '..' } else { $myRaw }

    $script:lFF_Inst.Text   = (T 'S1Installed') + '  ' + $ffInstTxt
    $script:lMpv_Inst.Text  = (T 'S2Installed') + '  ' + $mpvInstTxt
    $script:lMySW_Inst.Text = (T 'S3Installed') + '  ' + $myInstTxt

    $script:lFF_Avail.Text   = (T 'S1Available') + '  ' + $(if ($script:CheckedFFAvailable)  { $script:CheckedFFAvailable }  else { $unk })
    $script:lMpv_Avail.Text  = (T 'S2Available') + '  ' + $(if ($script:CheckedMpvAvailable) { $script:CheckedMpvAvailable } else { $unk })
    $script:lMySW_Avail.Text = (T 'S3Available') + '  ' + $(if ($script:CheckedMyAvailable)  { $script:CheckedMyAvailable }  else { $unk })

    $script:lFF_Result.Text = $(if ($script:CheckedFFAvailable) { (Get-ResultIcon $v.ffmpeg $script:CheckedFFAvailable) } else { $icoU }) +
        ' ' + (T 'S1Result') + '  ' +
        $(if ($script:CheckedFFAvailable) { (Get-ResultMessage $v.ffmpeg $script:CheckedFFAvailable) } else { (T 'ResUnknown') })
    $script:lMpv_Result.Text = $(if ($script:CheckedMpvAvailable) { (Get-ResultIcon $v.mpv $script:CheckedMpvAvailable) } else { $icoU }) +
        ' ' + (T 'S2Result') + '  ' +
        $(if ($script:CheckedMpvAvailable) { (Get-ResultMessage $v.mpv $script:CheckedMpvAvailable) } else { (T 'ResUnknown') })
    $script:lMySW_Result.Text = $(if ($script:CheckedMyAvailable) { (Get-ResultIcon $v.mpvsw $script:CheckedMyAvailable) } else { $icoU }) +
        ' ' + (T 'S3Result') + '  ' +
        $(if ($script:CheckedMyAvailable) { (Get-ResultMessage $v.mpvsw $script:CheckedMyAvailable) } else { (T 'ResUnknown') })

    $script:lFF_Result.Foreground   = $script:TEXT
    $script:lMpv_Result.Foreground  = $script:TEXT
    $script:lMySW_Result.Foreground = $script:TEXT

    Update-ButtonStates
    Refresh-SummaryCard
}

function Refresh-InstalledNow {
    [void](Sync-OfflineInstalledVersions)
    Refresh-VersionLabels
    Pump-Ui
}

function Run-WithLock([scriptblock]$action) {
    $btns = @($script:btnCheckAll,$script:btnUpdateAll,$script:btnForce,
              $script:btnFF_I,$script:btnMpv_I,$script:btnMySW_I,$script:btnExtraInstall)
    foreach ($b in $btns) { $b.IsEnabled = $false }
    try {
        & $action
    } finally {
        Remove-TempDir
        foreach ($b in $btns) { $b.IsEnabled = $true }
        Update-ButtonStates
    }
}

# ============================================================
#  APPLY LANGUAGE (every visible text comes from STPAPP_<lang>.dat)
# ============================================================
function Apply-Lang {
    $window.Title    = T 'Title'
    $lTitleBar.Text  = T 'Title'
    $btnLang.Content = $script:CurrentLang.ToUpper()

    $lAppTitle.Text   = T 'AppTitle'
    $lAppSub.Text     = T 'HeaderSub'
    $lHeaderNote.Text = T 'HeaderNote'

    $lS1Title.Text  = T 'S1Title'
    $lFF_Desc.Text  = T 'S1Desc'
    $btnFF_C.Content = T 'S1BtnCheck'
    $btnFF_I.Content = T 'S1BtnInstall'
    $btnFF_M.Content = T 'ManualBtn'
    $lFFMode.Text    = T 'S1ModeLabel'
    $rbFFStable.Content = T 'S1ModeStable'
    $rbFFDaily.Content  = T 'S1ModeDaily'

    $lS2Title.Text   = T 'S2Title'
    $lMpv_Desc.Text  = T 'S2Desc'
    $btnMpv_C.Content = T 'S2BtnCheck'
    $btnMpv_I.Content = T 'S2BtnInstall'
    $btnMpv_M.Content = T 'ManualBtn'
    $lVarLbl.Text    = T 'S2VariantLbl'
    $rbV1.Content = T 'S2V1'
    $rbV2.Content = T 'S2V2'
    $rbV3.Content = T 'S2V3'

    $lS3Title.Text    = T 'S3Title'
    $lMySW_Desc.Text  = T 'S3Desc'
    $btnMySW_C.Content = T 'S3BtnCheck'
    $btnMySW_I.Content = T 'S3BtnInstall'
    $btnMySW_M.Content = T 'ManualBtn'
    $chkCleanInstall.Content = T 'CleanInstallCheckbox'
    $lExtraToolsTitle.Text   = T 'ExtraToolsTitle'
    $btnExtraInstall.Content = T 'ExtraToolsInstall'
    $chkExtraWithAll.Content = T 'ExtraToolsCheckbox'

    $lS4Title.Text = T 'S4Title'
    $lS4Lbl.Text   = T 'S4Label'
    $lLogLbl.Text  = T 'LogLbl'

    $lActTitle.Text     = T 'ActionsTitle'
    $btnCheckAll.Content  = T 'ActCheckAll'
    $btnUpdateAll.Content = T 'ActUpdateAll'
    $btnForce.Content     = T 'ActForce'
    $lStatusTitle.Text  = T 'StatusLbl'

    # Status line: redrawn from its stored key (keeps the current state, just translated)
    Render-Status
    # Version labels + summary are rebuilt from the current state
    Refresh-VersionLabels
    # ACTIONS/LOG: clear and redraw the whole history in the new language
    Refresh-LogDisplay
}

# ============================================================
#  INITIAL CONTROL STATE
# ============================================================
# Remember the mpv variant used last time
$_sv = (Get-InstalledVersions).mpvVariant
if ($_sv -eq 'x86_64-v3') { $rbV1.IsChecked = $false; $rbV2.IsChecked = $true }
elseif ($_sv -eq 'aarch64') { $rbV1.IsChecked = $false; $rbV3.IsChecked = $true }

# ============================================================
#  BUTTON EVENTS
# ============================================================
$btnFF_C.Add_Click({
    [void](Sync-OfflineInstalledVersions)
    if ($script:GitHubRateLimited) {
        Set-ApiStatus 'StatusRateLimitInline' $script:NOTE_C
        Log-WarnT 'LogRateLimit'
        return
    }
    $script:lFF_Avail.Text = T 'S1Checking'; Pump-Ui
    $ver,$a = Get-FFmpegLatest
    if ($a -and $ver) {
        $script:CheckedFFAvailable = $ver
        $script:lFF_Avail.Text = (T 'S1Available') + '  ' + $ver
        $script:lFF_Avail.Foreground = $script:SUCCESS
        $didCanon = Rewrite-FFmpegJsonToOnlineTag $ver
        $iv = (Get-InstalledVersions).ffmpeg
        $ivDisplay  = Get-FFmpegDisplayVersion $iv
        $verDisplay = Get-FFmpegDisplayVersion $ver
        if ($didCanon -or ($ivDisplay -and $verDisplay -and $ivDisplay -eq $verDisplay)) {
            $script:lFF_Result.Text = (T 'IconLatest') + ' ' + (T 'S1Result') + '  ' + (T 'ResLatest')
        } else {
            $script:lFF_Result.Text = (Get-ResultIcon $iv $ver) + ' ' + (T 'S1Result') + '  ' + (Get-ResultMessage $iv $ver)
        }
        $script:lFF_Result.Foreground = $script:TEXT
        Refresh-VersionLabels
    } else {
        $script:CheckedFFAvailable = $null
        $script:lFF_Avail.Text = (T 'S1Available') + '  ' + (T 'ValueUnknown')
        $script:lFF_Avail.Foreground = $script:ERROR_C
        if ($script:GitHubRateLimited) {
            Log-WarnT 'LogRateLimit'; Set-BlockedStatus
            Set-ApiStatus 'StatusRateLimit' $script:NOTE_C
        } elseif (Test-AllAvailUnknown) {
            Set-ApiStatus 'StatusRateLimit' $script:NOTE_C
        }
    }
})

$btnMpv_C.Add_Click({
    [void](Sync-OfflineInstalledVersions)
    $script:lMpv_Avail.Text = T 'S2Checking'
    Pump-Ui
    $r = Get-MpvLatestRelease
    if ($r) {
        $script:CheckedMpvAvailable = $r.tag_name
        $didCanon = Rewrite-MpvJsonToOnlineTag $r.tag_name
        $script:lMpv_Avail.Text = (T 'S2Available') + '  ' + $r.tag_name
        $script:lMpv_Avail.Foreground = $script:SUCCESS
        $iv = (Get-InstalledVersions).mpv
        $ivHash = Get-MpvHashFragment $iv
        $rHash  = Get-MpvHashFragment $r.tag_name
        if ($didCanon) {
            $script:lMpv_Result.Text = (T 'IconLatest') + ' ' + (T 'S2Result') + '  ' + (T 'ResLatest')
        } elseif ($ivHash -and $rHash -and ($ivHash.StartsWith($rHash) -or $rHash.StartsWith($ivHash))) {
            $script:lMpv_Result.Text = (T 'IconLatest') + ' ' + (T 'S2Result') + '  ' + (T 'ResLatest')
        } else {
            $script:lMpv_Result.Text = (Get-ResultIcon $iv $r.tag_name) + ' ' + (T 'S2Result') + '  ' + (Get-ResultMessage $iv $r.tag_name)
        }
        $script:lMpv_Result.Foreground = $script:TEXT
        Refresh-VersionLabels
    } else {
        $script:CheckedMpvAvailable = $null
        $script:lMpv_Avail.Text = (T 'S2Available') + '  ' + (T 'ValueUnknown')
        $script:lMpv_Avail.Foreground = $script:ERROR_C
        if ($script:GitHubRateLimited) {
            Log-WarnT 'LogRateLimit'; Set-BlockedStatus
            Set-ApiStatus 'StatusRateLimit' $script:NOTE_C
        } elseif (Test-AllAvailUnknown) {
            Set-ApiStatus 'StatusRateLimit' $script:NOTE_C
        }
        Refresh-VersionLabels
    }
})

$btnMySW_C.Add_Click({
    [void](Sync-OfflineInstalledVersions)
    $script:lMySW_Avail.Text = T 'S3Checking'; Pump-Ui
    $r = Get-MyLatestRelease
    if ($r) {
        $script:CheckedMyAvailable = $r.tag_name
        $script:lMySW_Avail.Text = (T 'S3Available') + '  ' + $r.tag_name
        $script:lMySW_Avail.Foreground = $script:SUCCESS
        $iv = (Get-InstalledVersions).mpvsw
        $script:lMySW_Result.Text = (Get-ResultIcon $iv $r.tag_name) + ' ' + (T 'S3Result') + '  ' + (Get-ResultMessage $iv $r.tag_name)
        $script:lMySW_Result.Foreground = $script:TEXT
        Refresh-SummaryCard
    } else {
        $script:CheckedMyAvailable = $null
        $script:lMySW_Avail.Text = (T 'S3Available') + '  ' + (T 'ValueUnknown')
        $script:lMySW_Avail.Foreground = $script:ERROR_C
        if ($script:GitHubRateLimited) {
            Log-WarnT 'LogRateLimit'; Set-BlockedStatus
            Set-ApiStatus 'StatusRateLimit' $script:NOTE_C
        } elseif (Test-AllAvailUnknown) {
            Set-ApiStatus 'StatusRateLimit' $script:NOTE_C
        }
    }
})

$btnFF_M.Add_Click({
    $u = $(if ((Get-FFmpegMode) -eq 'stable') { $FFmpegLatestPage } else { $FFmpegReleasesPage })
    Log-InfoT 'LogManualOpening' @($u)
    if (-not (Open-Url $u)) { Log-WarnT 'LogManualBrowserFail' }
})
$btnMpv_M.Add_Click({
    Log-InfoT 'LogManualOpening' @($MpvLatestPage)
    if (-not (Open-Url $MpvLatestPage)) { Log-WarnT 'LogManualBrowserFail' }
})
$btnMySW_M.Add_Click({
    Log-InfoT 'LogManualOpening' @($MyLatestPage)
    if (-not (Open-Url $MyLatestPage)) { Log-WarnT 'LogManualBrowserFail' }
})

$btnFF_I.Add_Click({
    Run-WithLock {
        Set-Status 'StatusDownloading' $script:NOTE_C
        Do-InstallFFmpeg $false
        Refresh-InstalledNow
        if ($script:GitHubRateLimited) { Set-ApiStatus 'StatusRateLimitInline' $script:NOTE_C }
        Set-Status 'StatusDone' $script:SUCCESS
    }
})
$btnMpv_I.Add_Click({
    $v = Get-SelectedMpvVariant
    Run-WithLock {
        Set-Status 'StatusDownloading' $script:NOTE_C
        Do-InstallMPV $v $false
        if ($script:GitHubRateLimited) { Set-ApiStatus 'StatusRateLimitInline' $script:NOTE_C }
        Set-Status 'StatusDone' $script:SUCCESS
    }
})

# Individual MPV-SW install: short-circuit normal refresh if clean install ran.
$btnMySW_I.Add_Click({
    $script:CleanInstallDone = $null
    Run-WithLock {
        Set-Status 'StatusDownloading' $script:NOTE_C
        Do-InstallMySW $false
        if ($script:CleanInstallDone) {
            $msg = [string]::Format((T 'CleanInstallDoneText'), (Split-Path $script:CleanInstallDone -Leaf))
            Show-Msg $msg (T 'CleanInstallDoneTitle') 'OK' 'Information' | Out-Null
            return
        }
        if ($script:GitHubRateLimited) { Set-ApiStatus 'StatusRateLimitInline' $script:NOTE_C }
        Set-Status 'StatusDone' $script:SUCCESS
    }
})

$btnExtraInstall.Add_Click({
    Run-WithLock {
        Set-Status 'StatusDownloading' $script:NOTE_C
        Do-InstallExtraTools $true
        if ($script:GitHubRateLimited) { Set-ApiStatus 'StatusRateLimitInline' $script:NOTE_C }
        Set-Status 'StatusDone' $script:SUCCESS
    }
})

$btnCheckAll.Add_Click({
    [void](Sync-OfflineInstalledVersions)
    Clear-RemoteCache
    Set-Status 'StatusChecking' $script:NOTE_C

    $ver,$a = Get-FFmpegLatest
    if ($a -and $ver) {
        $script:CheckedFFAvailable = $ver
        $script:lFF_Avail.Text = (T 'S1Available') + '  ' + $ver
        $script:lFF_Avail.Foreground = $script:SUCCESS
        $iv = (Get-InstalledVersions).ffmpeg
        $script:lFF_Result.Text = (Get-ResultIcon $iv $ver) + ' ' + (T 'S1Result') + '  ' + (Get-ResultMessage $iv $ver)
    } else {
        $script:CheckedFFAvailable = $null
        $script:lFF_Avail.Text = (T 'S1Available') + '  ' + (T 'ValueUnknown')
        $script:lFF_Avail.Foreground = $script:ERROR_C
    }

    $r2 = Get-MpvLatestRelease
    if ($r2) {
        $variant = Get-SelectedMpvVariant
        $variantVer, $variantAsset = Get-MpvVersionForVariant $variant
        $script:CheckedMpvAvailable = $(if ($variantVer) { $variantVer } else { $r2.tag_name })
        $didCanon = Rewrite-MpvJsonToOnlineTag $script:CheckedMpvAvailable
        $script:lMpv_Avail.Text = (T 'S2Available') + '  ' + $script:CheckedMpvAvailable
        $script:lMpv_Avail.Foreground = $script:SUCCESS
        $iv = (Get-InstalledVersions).mpv
        $ivHash = Get-MpvHashFragment $iv
        $rHash  = Get-MpvHashFragment $script:CheckedMpvAvailable
        if ($didCanon -or ($ivHash -and $rHash -and ($ivHash.StartsWith($rHash) -or $rHash.StartsWith($ivHash)))) {
            $script:lMpv_Result.Text = (T 'IconLatest') + ' ' + (T 'S2Result') + '  ' + (T 'ResLatest')
            Refresh-VersionLabels
        } else {
            $script:lMpv_Result.Text = (Get-ResultIcon $iv $script:CheckedMpvAvailable) + ' ' + (T 'S2Result') + '  ' + (Get-ResultMessage $iv $script:CheckedMpvAvailable)
        }
    } else {
        $script:CheckedMpvAvailable = $null
        $script:lMpv_Avail.Text = (T 'S2Available') + '  ' + (T 'ValueUnknown')
        $script:lMpv_Avail.Foreground = $script:ERROR_C
    }

    $r3 = Get-MyLatestRelease
    if ($r3) {
        $script:CheckedMyAvailable = $r3.tag_name
        $script:lMySW_Avail.Text = (T 'S3Available') + '  ' + $r3.tag_name
        $script:lMySW_Avail.Foreground = $script:SUCCESS
        $iv = (Get-InstalledVersions).mpvsw
        $script:lMySW_Result.Text = (Get-ResultIcon $iv $r3.tag_name) + ' ' + (T 'S3Result') + '  ' + (Get-ResultMessage $iv $r3.tag_name)
    } else {
        $script:CheckedMyAvailable = $null
        $script:lMySW_Avail.Text = (T 'S3Available') + '  ' + (T 'ValueUnknown')
        $script:lMySW_Avail.Foreground = $script:ERROR_C
    }

    Refresh-SummaryCard
    Update-ButtonStates
    if ($script:GitHubRateLimited -or (Test-AllAvailUnknown)) {
        Log-WarnT 'LogRateLimit'
        Set-ApiStatus 'StatusRateLimit' $script:NOTE_C
    }
    Set-Status 'StatusReady' $script:MUTED
})

# Install ALL: skip the normal refresh if a clean install ran.
$btnUpdateAll.Add_Click({
    $v = Get-SelectedMpvVariant
    $script:CleanInstallDone = $null
    Run-WithLock {
        Set-Status 'StatusDownloading' $script:NOTE_C
        Do-InstallFFmpeg $false
        Do-InstallMPV $v $false
        Do-InstallMySW $false
        if ($script:chkExtraWithAll.IsChecked -eq $true) {
            Do-InstallExtraTools $false
        }
        if ($script:CleanInstallDone) {
            $msg = [string]::Format((T 'CleanInstallDoneText'), (Split-Path $script:CleanInstallDone -Leaf))
            Show-Msg $msg (T 'CleanInstallDoneTitle') 'OK' 'Information' | Out-Null
            return
        }
        Refresh-InstalledNow
        if ($script:GitHubRateLimited) { Set-ApiStatus 'StatusRateLimitInline' $script:NOTE_C }
        Log-OKT 'LogAllDone'
        Set-Status 'StatusDone' $script:SUCCESS
    }
})

# Force reinstall ALL: same clean install handling.
$btnForce.Add_Click({
    $resp = Show-Msg (T 'ForceConfirmText') (T 'ForceConfirmTitle') 'YesNo' 'Warning'
    if ($resp -ne [System.Windows.MessageBoxResult]::Yes) { return }

    if (Test-Path $script:VersionFile) { Remove-Item $script:VersionFile -Force }
    $v = Get-SelectedMpvVariant
    Refresh-VersionLabels
    Log-WarnT 'LogForced'

    $script:CleanInstallDone = $null
    Run-WithLock {
        Set-Status 'StatusDownloading' $script:NOTE_C
        Do-InstallFFmpeg $true
        Do-InstallMPV $v $true
        Do-InstallMySW $true
        if ($script:chkExtraWithAll.IsChecked -eq $true) {
            Do-InstallExtraTools $true
        }
        if ($script:CleanInstallDone) {
            $msg = [string]::Format((T 'CleanInstallDoneText'), (Split-Path $script:CleanInstallDone -Leaf))
            Show-Msg $msg (T 'CleanInstallDoneTitle') 'OK' 'Information' | Out-Null
            return
        }
        Refresh-InstalledNow
        if ($script:GitHubRateLimited) { Set-ApiStatus 'StatusRateLimitInline' $script:NOTE_C }
        Log-OKT 'LogAllDone'
        Set-Status 'StatusDone' $script:SUCCESS
    }
})

# ============================================================
#  LANGUAGE BUTTON + WINDOW EVENTS
# ============================================================
$btnLang.Add_Click({
    $avail = @(Get-AvailableLanguages)
    if ($avail.Count -eq 0) { return }
    $idx = -1
    for ($i = 0; $i -lt $avail.Count; $i++) { if ($avail[$i] -ieq $script:CurrentLang) { $idx = $i; break } }
    $next = $avail[($idx + 1) % $avail.Count]
    if (-not (Set-CurrentLanguage -Lang $next)) {
        Set-Status 'StatusLangSaveError' $script:ERROR_C
        return
    }
    $script:CurrentLang = $next
    Load-LangDict $next
    Apply-Lang
})

$btnMin.Add_Click({ $window.WindowState = 'Minimized' })
$btnX.Add_Click({ $window.Close() })
$titleBar.Add_MouseLeftButtonDown({ try { $window.DragMove() } catch {} })

# mpv variant radios: refresh the "available" version for the chosen variant
$rbV1.Add_Checked({ Update-MpvAvailableForSelection })
$rbV2.Add_Checked({ Update-MpvAvailableForSelection })
$rbV3.Add_Checked({ Update-MpvAvailableForSelection })

# ============================================================
#  INIT
# ============================================================
[void](Sync-OfflineInstalledVersions)
Apply-Lang
Set-Status 'StatusReady' $script:MUTED
Log-InfoT 'LogReady'

try {
    [void]$window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show((T 'MsgStartupError') + "`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace, (T 'MsgErrorTitle'), 'OK', 'Error') | Out-Null
    exit 1
}
