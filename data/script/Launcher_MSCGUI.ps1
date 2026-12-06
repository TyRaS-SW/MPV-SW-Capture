# Launcher_MSCGUI.ps1 - By TyRaS-SW
# Launcher for MPV-SW-Capture: opens the Installer, Setup and every external tool from one window.
# PowerShell 5+ / Windows 10-11. Does not need administrator rights (CaptureRescue asks for it by itself).
# Programs are started exactly like their .vbs shortcuts do: hidden mpv.exe + mscl_*.lua as the
# "catalyst" (mpv.exe is signed, so no Mark-of-the-Web prompts / extra windows).
# Translations: titles and descriptions are read from EXTAPP_<lang>.dat and STPAPP_<lang>.dat
#               (the two files share the "01_" / "02_" prefixes, so they are loaded separately).
#               The launcher's own texts are the keys "07_*" of EXTAPP_<lang>.dat.

# ============================================================
#  STA (WPF needs it). If we were started in MTA, relaunch ourselves.
# ============================================================
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    if ($PSCommandPath) {
        try {
            Start-Process -FilePath 'powershell.exe' -ArgumentList ('-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $PSCommandPath) -ErrorAction Stop
            exit
        } catch {}
    }
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# ============================================================
#  APP MODEL ID (own taskbar button / icon grouping)
# ============================================================
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class LauncherAppId {
    [DllImport("shell32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
    public static extern int SetCurrentProcessExplicitAppUserModelID(string AppID);
}
"@
try { [LauncherAppId]::SetCurrentProcessExplicitAppUserModelID("TyRaS.MPVSWCapture.Launcher") | Out-Null } catch {}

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
$script:RootDir   = Get-RootDir
$script:DataDir   = Join-Path $script:RootDir "data"
$script:ScriptDir = Join-Path $script:DataDir "script"
$script:ToolsDir  = Join-Path $script:RootDir "tools"
$script:SettingsFile = Join-Path $script:ToolsDir "user\MSC_Launcher.json"
$script:MpvExe    = Join-Path $script:RootDir "mpv.exe"
$script:LangDir   = Join-Path $script:DataDir "lang"
$script:OSDLangFile  = Join-Path $script:LangDir "OSDLang.dat"
$script:LangListFile = Join-Path $script:LangDir "language_list.dat"

# ============================================================
#  LANGUAGE (same system as the other apps: OSDLang.dat + language_list.dat)
# ============================================================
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

# --- .dat files (EXTAPP / STPAPP): one dictionary per file ---
$script:Dat = @{}

function Load-Dat([string]$Prefix, [string]$Lang) {
    $dict = @{}
    foreach ($l in @($Lang, "en")) {
        $file = Join-Path $script:LangDir ($Prefix + "_" + $l + ".dat")
        if (-not (Test-Path -LiteralPath $file)) { continue }
        try {
            $content = [System.IO.File]::ReadAllText($file, [System.Text.Encoding]::UTF8)
            foreach ($line in ($content -split "`r?`n")) {
                $line = $line.Trim().TrimStart([char]0xFEFF)
                if ($line -eq "" -or $line.StartsWith("#")) { continue }
                $eq = $line.IndexOf("=")
                if ($eq -lt 1) { continue }
                $k = $line.Substring(0, $eq).Trim()
                $v = $line.Substring($eq + 1).Trim()
                if (-not $dict.ContainsKey($k)) { $dict[$k] = $v }
            }
        } catch { }
    }
    return $dict
}

function Load-AllDats([string]$Lang) {
    foreach ($p in @('EXTAPP', 'STPAPP')) { $script:Dat[$p] = Load-Dat $p $Lang }
}

# Reads a key of a given .dat; returns $Fallback when missing so the UI never shows a raw key.
function TD([string]$Dat, [string]$Key, [string]$Fallback) {
    $d = $script:Dat[$Dat]
    if ($d -and $d.ContainsKey($Key)) {
        # literal "`r`n" / "`n" markers inside a value become a space (cards are short)
        return ($d[$Key] -replace '`r`n|`n', ' ')
    }
    return $Fallback
}

# --- Launcher's own texts: keys "07_*" of EXTAPP_<lang>.dat (English here is only a safety net) ---
$script:Fallback = @{
    '07_WindowTitle'       = 'MPV-SW-Capture: Launcher'
    '07_AppTitle'          = 'Launcher'
    '07_Subtitle'          = 'Open the installer, the setup and every external tool from one place.'
    '07_SecSetup'          = 'INSTALL & SETUP'
    '07_SecTools'          = 'EXTERNAL TOOLS'
    '07_CloseAfter'        = 'Close this launcher after opening a tool'
    '07_StatusReady'       = 'Ready.'
    '07_Opened'            = 'Opened: {0}'
    '07_ScriptNotFound'    = 'File not found: {0}'
    '07_NotFoundShort'     = 'Not found'
    '07_LaunchFailed'      = 'Could not open {0}: {1}'
    '07_LanguageWriteFailed' = 'Could not save the language.'
    '07_SettingsWriteFailed' = 'Could not save the setting.'
    'shared_LanguageChanged' = 'Language changed'
}
$script:CurrentLang = "en"

function L([string]$Key) {
    $d = $script:Dat['EXTAPP']
    if ($d -and $d.ContainsKey($Key)) { return $d[$Key] }
    if ($script:Fallback.ContainsKey($Key)) { return $script:Fallback[$Key] }
    return $Key
}
function LF([string]$Key, [object[]]$a) {
    $fmt = L $Key
    try { return [string]::Format($fmt, $a) } catch { return $fmt }
}

# ============================================================
#  APP CATALOG  (mirrors the .vbs files)
#    Dir     : root  -> MPV-SW-Capture_INSTALLER.vbs / _SETUP.vbs   (run from the root folder, ".\data\...")
#              tools -> /tools/MSC_*.vbs                              (run from /tools,          "..\data\...")
#    Lua     : mscl_*.lua started by mpv.exe. $null = the .vbs starts PowerShell directly (StreamMenu)
#    Ps1     : the program itself (data\script) - also used to detect a missing install
#    Dat     : which .dat file holds the texts (EXTAPP / STPAPP)
#    FixCase : the title comes in ALL CAPS in the .dat -> show as "Sentence case"
# ============================================================
$script:Apps = @(
    @{ Section='setup'; Dir='root';  Lua='mscl_install.lua';       Ps1='Install_MSCGUI.ps1';
       Dat='STPAPP'; TitleKey='01_AppTitle';        DescKey='01_HeaderSub';
       Fallback='Installer / Updater';   Glyph='E896'; Acc='#64C882'; Bg='#0F2E21' },
    @{ Section='setup'; Dir='root';  Lua='mscl_setup.lua';         Ps1='Setup_MSCGUI.ps1';
       Dat='STPAPP'; TitleKey='02_AppTitle';        DescKey='02_HeaderSub';
       Fallback='Setup';                 Glyph='E713'; Acc='#78C8DC'; Bg='#10303A' },

    @{ Section='tools'; Dir='tools'; Lua='mscl_capturerescue.lua'; Ps1='CaptureRescue_MSCGUI.ps1';
       Dat='EXTAPP'; TitleKey='01_AppTitle';        DescKey='01_Subtitle';
       Fallback='Capture Rescue';        Glyph='E895'; Acc='#EB6E6E'; Bg='#33161A' },
    @{ Section='tools'; Dir='tools'; Lua=$null;                    Ps1='StreamMenu_MSC.ps1';
       Dat='EXTAPP'; TitleKey='02_StreamMenuTitle'; DescKey='02_StreamMenuSubtitle';
       Fallback='Stream Menu';           Glyph='E7F4'; Acc='#4FD1C5'; Bg='#0F2F33'; FixCase=$true },
    @{ Section='tools'; Dir='tools'; Lua='mscl_cardcheck.lua';     Ps1='CardCheck_MSCGUI.ps1';
       Dat='EXTAPP'; TitleKey='03_WindowTitle';     DescKey='03_Subtitle';
       Fallback='Capture Card Check';    Glyph='E9D9'; Acc='#F0B464'; Bg='#3A2E12' },
    @{ Section='tools'; Dir='tools'; Lua='mscl_video.lua';         Ps1='Video_MSCGUI.ps1';
       Dat='EXTAPP'; TitleKey='04_AppTitle';        DescKey='04_Subtitle';
       Fallback='Video Options';         Glyph='E714'; Acc='#5CC0F0'; Bg='#123246' },
    @{ Section='tools'; Dir='tools'; Lua='mscl_bezel.lua';         Ps1='Bezel_MSCGUI.ps1';
       Dat='EXTAPP'; TitleKey='05_AppTitle';        DescKey='05_HeaderSub';
       Fallback='Bezel Manager';         Glyph='E8B9'; Acc='#F5D04A'; Bg='#2B2710' },
    @{ Section='tools'; Dir='tools'; Lua='mscl_ffplaystream.lua';  Ps1='FFPlayStream_MSCGUI.ps1';
       Dat='EXTAPP'; TitleKey='06_AppTitle';        DescKey='06_HeaderSub';
       Fallback='FFPlay Stream Helper';  Glyph='E768'; Acc='#E58AC8'; Bg='#3A1B2E' }
)

# ============================================================
#  BRUSHES AND ICON
# ============================================================
function New-Brush([string]$hex) {
    $b = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
    try { if ($b.CanFreeze) { $b.Freeze() } } catch {}
    return $b
}
$script:MUTED   = New-Brush '#9AA3D6'
$script:SUCCESS = New-Brush '#64C882'
$script:WARNING = New-Brush '#F0B464'
$script:ERROR_C = New-Brush '#EB6E6E'

# Returns @{ Small; Large } frames of data\icon\msclauncher.ico (or $null if missing / invalid).
#   Large -> window icon (taskbar, Alt-Tab)    Small -> title bar
function Get-AppIcons {
    $p = Join-Path $script:RootDir "data\icon\msclauncher.ico"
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
            $small = $frames | Sort-Object { [math]::Abs($_.PixelWidth - 32) } | Select-Object -First 1
            $large = $frames | Sort-Object { $_.PixelWidth } -Descending | Select-Object -First 1
            foreach ($f in @($small, $large)) { if ($f.CanFreeze) { $f.Freeze() } }
            return @{ Small = $small; Large = $large }
        } finally { $stream.Dispose() }
    } catch { return $null }
}

# ============================================================
#  XAML
# ============================================================
$cardTpl = @'
<Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Margin="5" MinHeight="98" HorizontalContentAlignment="Stretch" VerticalContentAlignment="Stretch">
  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="52"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>
    <Border Grid.Column="0" Width="48" Height="48" CornerRadius="13" VerticalAlignment="Top"
            Background="__BG__" BorderBrush="__ACC__" BorderThickness="1">
      <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#x__GLYPH__;" FontSize="22" Foreground="__ACC__"
                 HorizontalAlignment="Center" VerticalAlignment="Center"/>
    </Border>
    <StackPanel Grid.Column="1" Margin="14,1,0,0">
      <Grid>
        <TextBlock x:Name="tTitle" FontSize="15" FontWeight="SemiBold" Foreground="#E8EAF0" TextTrimming="CharacterEllipsis"/>
      </Grid>
      <TextBlock x:Name="tDesc" FontSize="12" Foreground="#9AA3D6" TextWrapping="Wrap" Margin="0,5,0,0"/>
      <TextBlock x:Name="tState" FontSize="11" FontWeight="SemiBold" Foreground="#EB6E6E" Margin="0,6,0,0" Visibility="Collapsed"/>
    </StackPanel>
  </Grid>
</Button>
'@

$xamlMain = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="win" Title="MPV-SW-Capture Launcher" Width="880" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI Variable Text, Segoe UI, Yu Gothic UI, Meiryo UI" UseLayoutRounding="True">
  <Window.Resources>

    <Style x:Key="CardBtn" TargetType="Button">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="#12143A" BorderBrush="#2A2E66" BorderThickness="1" CornerRadius="14" Padding="16,15,16,15">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#1C2052"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#5A64C8"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="bd" Property="BorderBrush" Value="#8FA8FF"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#0D0F2B"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="BtnGhost" TargetType="Button">
      <Setter Property="Foreground" Value="#9AA3D6"/>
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
                <Setter TargetName="bd" Property="Background" Value="#232866"/>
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
      <Setter Property="Foreground" Value="#D3D8F2"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" Background="Transparent">
              <Grid Width="40" Height="22" VerticalAlignment="Center">
                <Border x:Name="track" CornerRadius="11" Background="#1C2052" BorderBrush="#3A428F" BorderThickness="1"/>
                <Ellipse x:Name="knob" Width="14" Height="14" Fill="#9AA3D6" HorizontalAlignment="Left" Margin="4,0,0,0"/>
              </Grid>
              <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="track" Property="Background" Value="#5B6CFF"/>
                <Setter TargetName="track" Property="BorderBrush" Value="#8F9BFF"/>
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
                        <Border Background="#3A428F" CornerRadius="4" Margin="2,0,2,0"/>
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
    <Border CornerRadius="16" Background="#0A0B1F" BorderBrush="#2A2E66" BorderThickness="1">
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
                    <GradientStop Color="#8FA8FF" Offset="0"/>
                    <GradientStop Color="#C39BFF" Offset="1"/>
                  </LinearGradientBrush>
                </Border.Background>
              </Border>
              <Image x:Name="titleIconImage" Stretch="Uniform" Visibility="Collapsed"/>
            </Grid>
            <TextBlock x:Name="lTitleBar" FontSize="12" FontWeight="SemiBold" Foreground="#9AA3D6" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
            <Button x:Name="btnLang" Style="{StaticResource BtnGhost}" Width="46" Height="28" FontSize="11.5" FontWeight="SemiBold" Margin="0,0,6,0"/>
            <Button x:Name="btnMin" Style="{StaticResource BtnGhost}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE921;"/>
            <Button x:Name="btnX" Style="{StaticResource BtnGhostClose}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE8BB;"/>
          </StackPanel>
        </Grid>

        <!-- Content -->
        <Grid Grid.Row="1" Margin="28,4,28,20">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>

          <!-- Header -->
          <StackPanel Grid.Row="0" Margin="0,0,0,16">
            <TextBlock x:Name="lHead" FontSize="28" FontWeight="Bold">
              <TextBlock.Foreground>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                  <GradientStop Color="#8FA8FF" Offset="0"/>
                  <GradientStop Color="#C39BFF" Offset="1"/>
                </LinearGradientBrush>
              </TextBlock.Foreground>
            </TextBlock>
            <TextBlock x:Name="lSub" FontSize="13" Foreground="#9AA3D6" TextWrapping="Wrap" Margin="0,4,0,0"/>
          </StackPanel>

          <!-- Cards -->
          <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Margin="-5,0,-5,12">
            <StackPanel Margin="0,0,4,0">
              <TextBlock x:Name="lSecSetup" FontSize="11" FontWeight="Bold" Foreground="#8FA8FF" Margin="10,2,0,4"/>
              <UniformGrid x:Name="gridSetup" Columns="2"/>
              <TextBlock x:Name="lSecTools" FontSize="11" FontWeight="Bold" Foreground="#F0B464" Margin="10,14,0,4"/>
              <UniformGrid x:Name="gridTools" Columns="2"/>
            </StackPanel>
          </ScrollViewer>

          <!-- Footer -->
          <Border Grid.Row="2" Background="#0D0F2B" BorderBrush="#23275A" BorderThickness="1" CornerRadius="12" Padding="16,11,16,11">
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <CheckBox x:Name="chkClose" Grid.Column="0" Style="{StaticResource ToggleSwitch}" VerticalAlignment="Center"/>
              <Grid Grid.Column="1" Margin="24,0,0,0" VerticalAlignment="Center">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock x:Name="lStatus" Grid.Column="0" FontSize="12.5" Foreground="#9AA3D6" TextAlignment="Right"
                           TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
                <Ellipse x:Name="statusDot" Grid.Column="1" Width="8" Height="8" Fill="#64C882" VerticalAlignment="Center" Margin="9,1,0,0"/>
              </Grid>
            </Grid>
          </Border>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

try {
    $window = [System.Windows.Markup.XamlReader]::Parse($xamlMain)
} catch {
    [System.Windows.MessageBox]::Show(
        "XAML error:`r`n" + $_.Exception.Message,
        "MPV-SW-Capture Launcher", 'OK', 'Error') | Out-Null
    exit 1
}

# ---- Controls ----
$titleBar  = $window.FindName('titleBar')
$btnLang   = $window.FindName('btnLang')
$btnMin    = $window.FindName('btnMin')
$btnX      = $window.FindName('btnX')
$lTitleBar = $window.FindName('lTitleBar')
$lHead     = $window.FindName('lHead')
$lSub      = $window.FindName('lSub')
$lSecSetup = $window.FindName('lSecSetup')
$lSecTools = $window.FindName('lSecTools')
$gridSetup = $window.FindName('gridSetup')
$gridTools = $window.FindName('gridTools')
$chkClose  = $window.FindName('chkClose')
$lStatus   = $window.FindName('lStatus')
$statusDot = $window.FindName('statusDot')

$titleIconPlaceholder = $window.FindName('titleIconPlaceholder')
$titleIconImage       = $window.FindName('titleIconImage')
$appIcons = Get-AppIcons
if ($appIcons) {
    try { $window.Icon = $appIcons.Large } catch {}
    $titleIconImage.Source = $appIcons.Small
    $titleIconImage.Visibility = [System.Windows.Visibility]::Visible
    $titleIconPlaceholder.Visibility = [System.Windows.Visibility]::Collapsed
}

# ---- Status line ----
function Set-Status([string]$Text, $Brush) {
    $lStatus.Text = $Text
    $lStatus.ToolTip = $Text
    $statusDot.Fill = $Brush
}

# ---- Build the cards ----
$cardStyle = $window.FindResource('CardBtn')
foreach ($app in $script:Apps) {
    $app.Ps1Path = Join-Path $script:ScriptDir $app.Ps1
    if ($app.Dir -eq 'root') { $app.WorkDir = $script:RootDir;  $luaPrefix = '.\' }
    else                     { $app.WorkDir = $script:ToolsDir; $luaPrefix = '..\' }
    if ($app.Lua) {
        $app.LuaPath = Join-Path $script:ScriptDir $app.Lua
        $app.LuaRel  = $luaPrefix + 'data\script\' + $app.Lua      # same relative path the .vbs uses
    }

    $xaml = $cardTpl.Replace('__GLYPH__', $app.Glyph).Replace('__ACC__', $app.Acc).Replace('__BG__', $app.Bg)
    $btn = [System.Windows.Markup.XamlReader]::Parse($xaml)
    $btn.Style = $cardStyle
    $btn.Tag   = $app

    $app.Btn   = $btn
    $app.TTitle = $btn.FindName('tTitle')
    $app.TDesc  = $btn.FindName('tDesc')
    $app.TState = $btn.FindName('tState')

    $btn.Add_Click({ param($s, $e) Start-App $s.Tag })

    if ($app.Section -eq 'setup') { [void]$gridSetup.Children.Add($btn) }
    else                          { [void]$gridTools.Children.Add($btn) }
}

# ---- What is missing to start a program? (returns the file name, or $null if all is there) ----
function Get-MissingFile($app) {
    if (-not (Test-Path -LiteralPath $app.Ps1Path)) { return $app.Ps1 }
    if ($app.Lua) {
        if (-not (Test-Path -LiteralPath $script:MpvExe)) { return 'mpv.exe' }
        if (-not (Test-Path -LiteralPath $app.LuaPath))   { return $app.Lua }
    }
    if (-not (Test-Path -LiteralPath $app.WorkDir)) { return (Split-Path $app.WorkDir -Leaf) }
    return $null
}

# ---- Launch a program the same way its .vbs does ----
function Start-App($app) {
    if (-not $app) { return }
    $name = $app.TTitle.Text
    $missing = Get-MissingFile $app
    if ($missing) {
        Set-Status (LF '07_ScriptNotFound' @($missing)) $script:ERROR_C
        return
    }
    $sp = @{
        WorkingDirectory = $app.WorkDir      # the .vbs rely on this (relative paths)
        WindowStyle      = 'Hidden'          # = objShell.Run(..., 0, False)
        ErrorAction      = 'Stop'
    }
    if ($app.Lua) {
        # mpv.exe as catalyst: mpv.exe --script="<rel>\mscl_x.lua" --script-opts=skip=1
        $sp['FilePath']     = $script:MpvExe
        $sp['ArgumentList'] = '--script="{0}" --script-opts=skip=1' -f $app.LuaRel
    } else {
        # StreamMenu: its .vbs starts PowerShell directly
        $sp['FilePath']     = 'powershell.exe'
        $sp['ArgumentList'] = '-STA -ExecutionPolicy Bypass -NoProfile -WindowStyle Hidden -File "{0}"' -f $app.Ps1Path
    }
    try {
        Start-Process @sp
        Set-Status (LF '07_Opened' @($name)) $script:SUCCESS
        if ($chkClose.IsChecked) { $window.Close() }
    } catch {
        Set-Status (LF '07_LaunchFailed' @($name, $_.Exception.Message)) $script:ERROR_C
    }
}

# ---- Apply texts for the current language ----
function Apply-Lang {
    $window.Title    = L '07_WindowTitle'
    $lTitleBar.Text  = L '07_WindowTitle'
    $lHead.Text      = L '07_AppTitle'
    $lSub.Text       = L '07_Subtitle'
    $lSecSetup.Text  = L '07_SecSetup'
    $lSecTools.Text  = L '07_SecTools'
    $chkClose.Content = L '07_CloseAfter'
    $btnLang.Content = $script:CurrentLang.ToUpper()

    foreach ($app in $script:Apps) {
        $t = TD $app.Dat $app.TitleKey $app.Fallback
        if ($app.FixCase -and $t.Length -gt 1 -and $t -ceq $t.ToUpper()) {
            $t = $t.Substring(0, 1).ToUpper() + $t.Substring(1).ToLower()
        }
        $app.TTitle.Text = $t
        $app.TDesc.Text  = TD $app.Dat $app.DescKey ''

        $missing = Get-MissingFile $app
        if (-not $missing) {
            $app.Btn.IsEnabled = $true
            $app.TState.Visibility = [System.Windows.Visibility]::Collapsed
        } else {
            $app.Btn.IsEnabled = $false
            $app.TState.Text = (L '07_NotFoundShort') + ': ' + $missing
            $app.TState.Visibility = [System.Windows.Visibility]::Visible
        }
    }
}

# ---- Events ----
$titleBar.Add_MouseLeftButtonDown({ try { $window.DragMove() } catch {} })
$btnMin.Add_Click({ $window.WindowState = [System.Windows.WindowState]::Minimized })
$btnX.Add_Click({ $window.Close() })

$btnLang.Add_Click({
    $avail = @(Get-AvailableLanguages)
    if ($avail.Count -eq 0) { return }
    $cur = Get-CurrentLanguage
    $i = [array]::IndexOf($avail, $cur)
    $next = $avail[($i + 1) % $avail.Count]
    if (-not (Set-CurrentLanguage -Lang $next)) {
        Set-Status (L '07_LanguageWriteFailed') $script:ERROR_C
        return
    }
    $script:CurrentLang = $next
    Load-AllDats $next
    Apply-Lang
    Set-Status (L 'shared_LanguageChanged') $script:SUCCESS
})

# Esc closes the launcher
$window.Add_PreviewKeyDown({
    param($s, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Escape) { $window.Close(); $e.Handled = $true }
})

# ---- Saved option: tools\user\MSC_Launcher.json ----
function Load-Settings {
    $st = [ordered]@{ closeAfterOpen = $false }          # default: off
    if (Test-Path -LiteralPath $script:SettingsFile) {
        try {
            $raw = [System.IO.File]::ReadAllText($script:SettingsFile, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
            $obj = $raw | ConvertFrom-Json
            foreach ($p in $obj.PSObject.Properties) { $st[$p.Name] = $p.Value }
        } catch { }
    }
    return $st
}

function Save-Settings {
    try {
        $dir = Split-Path -Parent $script:SettingsFile
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [System.IO.File]::WriteAllText($script:SettingsFile, ($script:Settings | ConvertTo-Json), $script:Utf8NoBom)
        return $true
    } catch { return $false }
}

$script:Settings = Load-Settings
$closeSaved = $script:Settings['closeAfterOpen']
$chkClose.IsChecked = (($closeSaved -is [bool]) -and $closeSaved)

# Click only fires from the user (not from the line above), so loading never rewrites the file
$chkClose.Add_Click({
    $script:Settings['closeAfterOpen'] = [bool]$chkClose.IsChecked
    if (-not (Save-Settings)) { Set-Status (L '07_SettingsWriteFailed') $script:ERROR_C }
})

# ============================================================
#  STARTUP
# ============================================================
try {
    $script:CurrentLang = Get-CurrentLanguage
    Load-AllDats $script:CurrentLang
    Apply-Lang
    $window.MaxHeight = [System.Windows.SystemParameters]::WorkArea.Height
    Set-Status (L '07_StatusReady') $script:SUCCESS
    [void]$window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show(
        "Startup error:`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace,
        "MPV-SW-Capture Launcher", 'OK', 'Error') | Out-Null
    exit 1
}
