# Setup_MSCGUI.ps1 - By TyRaS-SW
# Setup wizard for MPV-SW-Capture (WPF, EN/ES/JP, PowerShell 5+ / Win 10-11)
# Translations: STPAPP_<lang>.dat (keys "01_"); active lang: data\lang\OSDLang.dat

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
        "Setup", 'OK', 'Error') | Out-Null
    exit 1
}

# ============================================================
#  APPMODELID
# ============================================================
Add-Type @"
using System;
using System.Runtime.InteropServices;

public static class TaskbarAppId {
    [DllImport("shell32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
    public static extern int SetCurrentProcessExplicitAppUserModelID(string AppID);
}
"@

$script:AppUserModelID = "TyRaS.MPVSWCapture.Setup"
try {
    [TaskbarAppId]::SetCurrentProcessExplicitAppUserModelID($script:AppUserModelID) | Out-Null
} catch {}

# ============================================================
#  NATIVE SHORTCUT CREATOR (C#)
# ============================================================
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class ShortcutCreator
{
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    private class ShellLink { }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
    private interface IShellLink
    {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cchMaxPath, out IntPtr pfd, int fFlags);
        void GetIDList(out IntPtr ppidl);
        void SetIDList(IntPtr pidl);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cchMaxName);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cchMaxPath);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cchMaxPath);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
        void GetHotkey(out short pwHotkey);
        void SetHotkey(short wHotkey);
        void GetShowCmd(out int piShowCmd);
        void SetShowCmd(int iShowCmd);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cchIconPath, out int piIcon);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, int dwReserved);
        void Resolve(IntPtr hwnd, int fFlags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("0000010B-0000-0000-C000-000000000046")]
    private interface IPersistFile
    {
        void GetClassID(out Guid pClassID);
        void IsDirty();
        void Load([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, int dwMode);
        void Save([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, bool fRemember);
        void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string pszFileName);
        void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string ppszFileName);
    }

    public static void CreateShortcut(string lnkPath, string targetPath, string workingDir, string iconPath, int iconIndex = 0)
    {
        Type shellLinkType = Type.GetTypeFromCLSID(new Guid("00021401-0000-0000-C000-000000000046"));
        object shellLink = Activator.CreateInstance(shellLinkType);
        IShellLink link = (IShellLink)shellLink;
        IPersistFile persist = (IPersistFile)shellLink;

        link.SetPath(targetPath);
        link.SetWorkingDirectory(workingDir);
        if (!string.IsNullOrEmpty(iconPath))
            link.SetIconLocation(iconPath, iconIndex);

        persist.Save(lnkPath, true);
        Marshal.ReleaseComObject(shellLink);
    }
}
"@ -ReferencedAssemblies "System.Runtime.InteropServices"

# ============================================================
#  ROOT DIRECTORY DETECTION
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
    return $scriptDir
}
$script:RootDir = Get-RootDir

# Global UTF8 without BOM encoding
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ============================================================
#  PATHS
# ============================================================
$script:AudioModePath   = Join-Path $script:RootDir "data\menu\audio_mode.txt"
$script:HoverVolumePath = Join-Path $script:RootDir "data\menu\hover_volume.txt"

# ============================================================
#  AUDIO MODE (data\menu\audio_mode.txt)
# ============================================================
function Get-AudioModeSetting {
    if (-not (Test-Path $script:AudioModePath)) { return "plugin" }
    try {
        $content = (Get-Content $script:AudioModePath -Encoding UTF8 -Raw).Trim().ToLower()
        if ($content -eq "ffplay") { return "ffplay" }
        return "plugin"
    } catch { return "plugin" }
}

function Set-AudioModeSetting([string]$mode) {
    $dir = Split-Path -Parent $script:AudioModePath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $value = if ($mode -eq "ffplay") { "ffplay" } else { "plugin" }
    [System.IO.File]::WriteAllText($script:AudioModePath, $value, $script:Utf8NoBom)
}

# ============================================================
#  HOVER VOLUME (data\menu\hover_volume.txt)
# ============================================================
function Get-HoverVolumeSetting {
    if (-not (Test-Path $script:HoverVolumePath)) { return "no" }
    try {
        $content = (Get-Content $script:HoverVolumePath -Encoding UTF8 -Raw).Trim().ToLower()
        if ($content -eq "yes") { return "yes" }
        return "no"
    } catch { return "no" }
}

function Set-HoverVolumeSetting([string]$value) {
    $dir = Split-Path -Parent $script:HoverVolumePath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $v = if ($value -eq "yes") { "yes" } else { "no" }
    [System.IO.File]::WriteAllText($script:HoverVolumePath, $v, $script:Utf8NoBom)
}

# ============================================================
#  LANGUAGE (STPAPP_xx.dat system, prefix "02_")
# ============================================================
$script:LangDir      = Join-Path $script:RootDir "data\lang"
$script:OSDLangFile  = Join-Path $script:LangDir "OSDLang.dat"
$script:LangListFile = Join-Path $script:LangDir "language_list.dat"
$script:LangPrefix   = "STPAPP"
$script:KeyPrefix    = "02_"
$script:LangDict     = @{}
$script:CurrentLang  = "en"

function Get-CurrentLanguage {
    if (-not (Test-Path $script:OSDLangFile)) { return "en" }
    try {
        $content = [System.IO.File]::ReadAllText($script:OSDLangFile, [System.Text.Encoding]::UTF8)
        $content = $content.Trim().TrimStart([char]0xFEFF).ToLower()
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
    $fallback = @("en", "es")
    if (-not (Test-Path $script:LangListFile)) { return $fallback }
    $langs = @()
    try {
        foreach ($line in [System.IO.File]::ReadAllLines($script:LangListFile, [System.Text.Encoding]::UTF8)) {
            $clean = $line.Trim().TrimStart([char]0xFEFF).ToLower()
            if ($clean -ne "" -and -not $clean.StartsWith("#")) {
                if ($langs -notcontains $clean) { $langs += $clean }
            }
        }
    } catch { }
    if ($langs.Count -eq 0) { return $fallback }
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
                $v = $v.Replace('`r`n', "`r`n").Replace('`n', "`n")
                if (-not $script:LangDict.ContainsKey($k)) { $script:LangDict[$k] = $v }
            }
        } catch { }
    }
}

function T {
    param([string]$Key)
    $LookupKey = if ($Key -match '^\d\d_') { $Key } else { $script:KeyPrefix + $Key }
    if ($script:LangDict.ContainsKey($LookupKey)) { return $script:LangDict[$LookupKey] }
    if ($script:LangDict.ContainsKey($Key)) { return $script:LangDict[$Key] }
    return $Key
}

function TK {
    param([string]$Key)
    return ('{T:' + $Key + '}')
}
function TKA {
    param([string]$Key, [object[]]$FmtArgs)
    return [PSCustomObject]@{ TKey = $Key; TArgs = $FmtArgs }
}

function Resolve-FmtArgs {
    param($ArgList)
    if ($null -eq $ArgList) { return ,@() }
    $out = New-Object System.Collections.ArrayList
    foreach ($a in @($ArgList)) {
        if ($a -is [string] -and $a -match '^\{T:(\w+)\}$') {
            [void]$out.Add((T $Matches[1]))
        } elseif (($null -ne $a) -and ($a -isnot [string]) -and ($null -ne $a.PSObject.Properties['TKey'])) {
            [void]$out.Add((Format-TKey $a.TKey $a.TArgs))
        } else {
            [void]$out.Add($a)
        }
    }
    return ,($out.ToArray())
}

function Format-TKey {
    param([string]$Key, $ArgList)
    $t = T $Key
    $fa = Resolve-FmtArgs $ArgList
    if (($null -ne $fa) -and ($fa.Count -gt 0)) {
        try { $t = [string]::Format($t, [object[]]$fa) } catch {}
    }
    return $t
}

function New-KeyedException {
    param([string]$Key, [object[]]$FmtArgs)
    $ex = New-Object System.Exception $Key
    $ex.Data['tkey']  = $Key
    $ex.Data['targs'] = $(if ($null -ne $FmtArgs) { $FmtArgs } else { @() })
    return $ex
}

function Get-ExceptionArg {
    param($Ex)
    $cur = $Ex
    while ($null -ne $cur) {
        try {
            if ($cur.Data.Contains('tkey')) { return (TKA $cur.Data['tkey'] $cur.Data['targs']) }
        } catch {}
        $cur = $cur.InnerException
    }
    return $Ex.Message
}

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

$script:ACCENT3 = New-Brush '#F1A630'
$script:MUTED   = New-Brush '#828296'
$script:SUCCESS = New-Brush '#48C774'
$script:ERROR_C = New-Brush '#FF6464'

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

function Show-Msg([string]$Text, [string]$Title, $Buttons = 'OK', $Icon = 'None') {
    try { return [System.Windows.MessageBox]::Show($script:window, $Text, $Title, $Buttons, $Icon) }
    catch { return [System.Windows.MessageBox]::Show($Text, $Title, $Buttons, $Icon) }
}

# ============================================================
#  WPF WINDOW
# ============================================================
$stylesXaml = @'
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="#262630"/>
      <Setter Property="BorderBrush" Value="#63B3ED"/>
      <Setter Property="BorderThickness" Value="0,3,0,0"/>
      <Setter Property="CornerRadius" Value="10"/>
      <Setter Property="Padding" Value="16,12,16,14"/>
    </Style>

    <Style x:Key="BtnPrimary" TargetType="Button">
      <Setter Property="Background" Value="#63B3ED"/>
      <Setter Property="Foreground" Value="#121216"/>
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

    <Style x:Key="BtnGhost" TargetType="Button">
      <Setter Property="Foreground" Value="#828296"/>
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
                <Setter TargetName="bd" Property="Background" Value="#262630"/>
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
      <Setter Property="Foreground" Value="#DCDCE6"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Grid Background="Transparent">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <Border x:Name="box" Width="14" Height="14" Background="#1C1C23" BorderBrush="#828296" BorderThickness="1" CornerRadius="7" Margin="0,1,6,0" VerticalAlignment="Top">
                <Ellipse x:Name="check" Width="6" Height="6" Fill="#63B3ED" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
              </Border>
              <ContentPresenter Grid.Column="1" VerticalAlignment="Top" TextElement.Foreground="{TemplateBinding Foreground}">
                <ContentPresenter.Resources>
                  <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style>
                </ContentPresenter.Resources>
              </ContentPresenter>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="box" Property="BorderBrush" Value="#63B3ED"/>
                <Setter TargetName="check" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="ComboBox">
      <Setter Property="Background" Value="#1C1C23"/>
      <Setter Property="Foreground" Value="#DCDCE6"/>
      <Setter Property="BorderBrush" Value="#828296"/>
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
              <ContentPresenter x:Name="ContentSite" IsHitTestVisible="False" Content="{TemplateBinding SelectionBoxItem}" ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}" TextElement.Foreground="{TemplateBinding Foreground}" Margin="8,0,24,0" VerticalAlignment="Center" HorizontalAlignment="Left"/>
              <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="#828296" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,8,0" IsHitTestVisible="False"/>
              <Popup x:Name="PART_Popup" AllowsTransparency="True" Placement="Bottom" IsOpen="{TemplateBinding IsDropDownOpen}" PopupAnimation="Slide">
                <Border Background="#1C1C23" BorderBrush="#828296" BorderThickness="1" CornerRadius="6" Margin="0,2,0,0" MinWidth="{TemplateBinding ActualWidth}">
                  <ScrollViewer MaxHeight="220">
                    <ItemsPresenter/>
                  </ScrollViewer>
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

    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="#DCDCE6"/>
      <Setter Property="Padding" Value="8,4"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ComboBoxItem">
            <Border x:Name="bd" Background="Transparent" Padding="{TemplateBinding Padding}">
              <ContentPresenter TextElement.Foreground="{TemplateBinding Foreground}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#33333F"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#63B3ED"/>
                <Setter Property="Foreground" Value="#121216"/>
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
                        <Border Background="#4A4A5C" CornerRadius="4" Margin="2,0,2,0"/>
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
        x:Name="win" Title="" Width="1180" Height="750"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI Variable Text, Segoe UI" UseLayoutRounding="True">
  <Window.Resources>
__STYLES__
  </Window.Resources>

  <Grid>
    <Border CornerRadius="16" Background="#121216" BorderBrush="#262630" BorderThickness="1">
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
                  <GradientStop Color="#63B3ED" Offset="0"/>
                  <GradientStop Color="#48DB9B" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
            </Border>
            <Image x:Name="icoImg" Width="18" Height="18" Margin="0,0,10,0" Visibility="Collapsed" RenderOptions.BitmapScalingMode="HighQuality"/>
            <TextBlock x:Name="lTitleBar" FontSize="12" FontWeight="SemiBold" Foreground="#828296" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
            <Button x:Name="btnLang" Style="{StaticResource BtnGhost}" Foreground="#63B3ED" Width="46" Height="28" FontSize="11.5" FontWeight="Bold" Margin="0,0,8,0"/>
            <Button x:Name="btnMin" Style="{StaticResource BtnGhost}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE921;"/>
            <Button x:Name="btnX" Style="{StaticResource BtnGhostClose}" Width="38" Height="28" FontFamily="Segoe MDL2 Assets" FontSize="10" Content="&#xE8BB;"/>
          </StackPanel>
        </Grid>

        <!-- Content -->
        <Grid Grid.Row="1" Margin="20,0,12,14">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
          </Grid.RowDefinitions>

          <!-- Header -->
          <Grid Grid.Row="0" Margin="0,0,8,12">
            <StackPanel>
              <TextBlock x:Name="lAppTitle" FontSize="26" FontWeight="Bold" Foreground="#63B3ED"/>
              <TextBlock x:Name="lAppSub" FontSize="12.5" Foreground="#828296" Margin="0,2,0,0" TextWrapping="Wrap"/>
              <TextBlock x:Name="lHeaderNote" FontSize="11" Foreground="#F1A630" Margin="0,3,0,0" TextWrapping="Wrap"/>
            </StackPanel>
          </Grid>

          <!-- Cards (Grid layout for exact alignment) -->
          <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Focusable="False">
            <Grid Margin="0,0,8,0">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="16"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
              </Grid.RowDefinitions>

              <!-- LEFT COLUMN -->
              <!-- Row 0: Devices -->
              <Border Grid.Row="0" Grid.Column="0" Style="{StaticResource Card}" Margin="0,0,0,14">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                  </Grid.RowDefinitions>
                  <TextBlock x:Name="lS1Title" Grid.ColumnSpan="2" FontSize="13" FontWeight="Bold" Foreground="#63B3ED" TextWrapping="Wrap" Margin="0,0,0,8"/>
                  <StackPanel Grid.Row="1" Grid.Column="0" Margin="0,0,16,0">
                    <TextBlock x:Name="lVidLbl" FontSize="11" FontWeight="Bold" Foreground="#DCDCE6" Margin="0,0,0,4"/>
                    <ComboBox x:Name="cbVideo" Height="28" FontSize="11" Margin="0,0,0,10"/>
                    <TextBlock x:Name="lAudLbl" FontSize="11" FontWeight="Bold" Foreground="#DCDCE6" Margin="0,0,0,4"/>
                    <ComboBox x:Name="cbAudio" Height="28" FontSize="11"/>
                  </StackPanel>
                  <StackPanel Grid.Row="1" Grid.Column="1" Width="180" VerticalAlignment="Top" Margin="0,18,0,0">
                    <Button x:Name="btnScan" Style="{StaticResource BtnPrimary}" Background="#63B3ED" Height="32" FontSize="12"/>
                    <TextBlock x:Name="lScanStatus" FontSize="10.5" Foreground="#828296" TextWrapping="Wrap" Margin="0,8,0,0"/>
                  </StackPanel>
                </Grid>
              </Border>

              <!-- Row 1 & 2: Other Options -->
              <Border Grid.Row="1" Grid.RowSpan="2" Grid.Column="0" Style="{StaticResource Card}" Margin="0,0,0,14">
                <StackPanel Grid.IsSharedSizeScope="True">
                  <TextBlock x:Name="lS5Title" FontSize="13" FontWeight="Bold" Foreground="#63B3ED" TextWrapping="Wrap" Margin="0,0,0,10"/>
                  <Grid Margin="0,0,0,7">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColA"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColB"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColC"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lAudioModeLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbAudioModeWasapi" Grid.Column="2" GroupName="AudioMode" IsChecked="True" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbAudioModeFfplay" Grid.Column="3" GroupName="AudioMode" VerticalAlignment="Center"/>
                  </Grid>
                  <Grid Margin="0,0,0,7">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColA"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColB"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColC"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lScLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbScNo" Grid.Column="2" GroupName="Shortcut" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbScYes" Grid.Column="3" GroupName="Shortcut" IsChecked="True" VerticalAlignment="Center"/>
                  </Grid>
                  <Grid Margin="0,0,0,7">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColA"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColB"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColC"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lIccLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbIccNo" Grid.Column="2" GroupName="Icc" IsChecked="True" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbIccYes" Grid.Column="3" GroupName="Icc" VerticalAlignment="Center"/>
                  </Grid>
                  <Grid Margin="0,0,0,7">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColA"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColB"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColC"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lOsdLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbOsdNo" Grid.Column="2" GroupName="Osd" IsChecked="True" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbOsdYes" Grid.Column="3" GroupName="Osd" VerticalAlignment="Center"/>
                  </Grid>
                  <Grid Margin="0,0,0,7">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColA"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColB"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColC"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lBorderLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbBorderNo" Grid.Column="1" GroupName="Border" IsChecked="True" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbBorderOnly" Grid.Column="2" GroupName="Border" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbBorderBoth" Grid.Column="3" GroupName="Border" VerticalAlignment="Center"/>
                  </Grid>
                  <Grid Margin="0,0,0,7">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColA"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColB"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColC"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lAutoCheckLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbAutoCheckNo" Grid.Column="2" GroupName="AutoCheck" IsChecked="True" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbAutoCheckYes" Grid.Column="3" GroupName="AutoCheck" VerticalAlignment="Center"/>
                  </Grid>
                  <Grid Margin="0,0,0,7">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColA"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColB"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColC"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lHoverVolumeLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbHoverVolumeNo" Grid.Column="2" GroupName="HoverVolume" IsChecked="True" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbHoverVolumeYes" Grid.Column="3" GroupName="HoverVolume" VerticalAlignment="Center"/>
                  </Grid>
                  <Grid Margin="0,0,0,0">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColA"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColB"/>
                      <ColumnDefinition Width="Auto" SharedSizeGroup="ColC"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lVideoFormatLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <ComboBox x:Name="cbVideoFormat" Grid.Column="1" Grid.ColumnSpan="3" Height="26" FontSize="11" HorizontalAlignment="Stretch"/>
                  </Grid>
                </StackPanel>
              </Border>

              <!-- Row 3: Date Format -->
              <Border Grid.Row="3" Grid.Column="0" Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock x:Name="lS2Title" FontSize="13" FontWeight="Bold" Foreground="#63B3ED" TextWrapping="Wrap" Margin="0,0,0,8"/>
                  <RadioButton x:Name="rbEU" GroupName="DateFmt" IsChecked="True" Margin="0,0,0,6"/>
                  <RadioButton x:Name="rbISO" GroupName="DateFmt" Margin="0,0,0,6"/>
                  <RadioButton x:Name="rbUS" GroupName="DateFmt"/>
                </StackPanel>
              </Border>

              <!-- RIGHT COLUMN -->
              <!-- Row 0: Record Time -->
              <Border Grid.Row="0" Grid.Column="2" Style="{StaticResource Card}" Margin="0,0,0,14">
                <StackPanel>
                  <TextBlock x:Name="lS4Title" FontSize="13" FontWeight="Bold" Foreground="#63B3ED" TextWrapping="Wrap" Margin="0,0,0,6"/>
                  <TextBlock x:Name="lS4Note" FontSize="11.5" Foreground="#DCC882" TextWrapping="Wrap" Margin="0,0,0,10"/>
                  <RadioButton x:Name="rbRec30" GroupName="RecTime" IsChecked="True" Margin="0,0,0,6"/>
                  <RadioButton x:Name="rbRec60" GroupName="RecTime" Margin="0,0,0,6"/>
                  <RadioButton x:Name="rbRec90" GroupName="RecTime" Margin="0,0,0,6"/>
                  <RadioButton x:Name="rbRec120" GroupName="RecTime"/>
                </StackPanel>
              </Border>

              <!-- Row 1: Shaders -->
              <Border Grid.Row="1" Grid.Column="2" Style="{StaticResource Card}" Margin="0,0,0,14">
                <StackPanel>
                  <TextBlock x:Name="lS3Title" FontSize="13" FontWeight="Bold" Foreground="#63B3ED" TextWrapping="Wrap" Margin="0,0,0,6"/>
                  <TextBlock x:Name="lS3Note" FontSize="11.5" Foreground="#DCC882" TextWrapping="Wrap" Margin="0,0,0,10"/>
                  <RadioButton x:Name="rbShOff" GroupName="Shader" IsChecked="True" Margin="0,0,0,6"/>
                  <Grid>
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <RadioButton x:Name="rbShOnS" Grid.Column="0" GroupName="Shader" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbShOnA" Grid.Column="1" GroupName="Shader"/>
                  </Grid>
                </StackPanel>
              </Border>

              <!-- Row 2: Audio Options -->
              <Border Grid.Row="2" Grid.Column="2" Style="{StaticResource Card}" Margin="0,0,0,14">
                <StackPanel>
                  <TextBlock x:Name="lS4AudioTitle" FontSize="13" FontWeight="Bold" Foreground="#63B3ED" TextWrapping="Wrap" Margin="0,0,0,10"/>
                  <TextBlock x:Name="lPeriodLabel" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" Margin="0,0,0,5"/>
                  <WrapPanel Margin="0,0,0,10">
                    <RadioButton x:Name="rbPeriodMin" GroupName="Period" IsChecked="True" Margin="0,0,16,4"/>
                    <RadioButton x:Name="rbPeriodFund" GroupName="Period" Margin="0,0,16,4"/>
                    <RadioButton x:Name="rbPeriodDef" GroupName="Period" Margin="0,0,16,4"/>
                    <RadioButton x:Name="rbPeriodMax" GroupName="Period" Margin="0,0,0,4"/>
                  </WrapPanel>
                  <Grid Margin="0,0,0,10">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="200"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lBufferSizeLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <ComboBox x:Name="cbBufferSize" Grid.Column="1" Height="26" FontSize="11"/>
                  </Grid>
                  <Grid>
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto"/>
                      <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="lZeroFillLabel" Grid.Column="0" FontSize="10.5" FontWeight="Bold" Foreground="#F1A630" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <RadioButton x:Name="rbZeroFillPop" Grid.Column="1" GroupName="ZeroFill" IsChecked="True" VerticalAlignment="Center" Margin="0,0,14,0"/>
                    <RadioButton x:Name="rbZeroFillSilence" Grid.Column="2" GroupName="ZeroFill" VerticalAlignment="Center"/>
                  </Grid>
                </StackPanel>
              </Border>

              <!-- Row 3: Actions -->
              <Border Grid.Row="3" Grid.Column="2" Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock x:Name="lActTitle" FontSize="13" FontWeight="Bold" Foreground="#63B3ED" Margin="0,0,0,8"/>
                  <Grid>
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="88"/>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <ComboBox x:Name="cbMenuLang" Grid.Column="0" Height="36" FontSize="12" Margin="0,0,8,0"/>
                    <Button x:Name="btnMenuToggle" Grid.Column="1" Style="{StaticResource BtnPrimary}" Background="#F1A630" Height="36" FontSize="12" Margin="0,0,8,0"/>
                    <Button x:Name="btnDefaultOpts" Grid.Column="2" Style="{StaticResource BtnPrimary}" Background="#828296" Height="36" FontSize="12" Margin="0,0,8,0"/>
                    <Button x:Name="btnApply" Grid.Column="3" Style="{StaticResource BtnPrimary}" Background="#48DB9B" Height="36" FontSize="12"/>
                  </Grid>
                  <TextBlock x:Name="lStatus" FontSize="12" Foreground="#828296" TextWrapping="Wrap" TextAlignment="Center" MinHeight="20" Margin="0,10,0,0"/>
                </StackPanel>
              </Border>

            </Grid>
          </ScrollViewer>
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
    'titleBar','btnLang','btnMin','btnX','lTitleBar','icoBadge','icoImg','lAppTitle','lAppSub','lHeaderNote',
    'lS1Title','lVidLbl','cbVideo','lAudLbl','cbAudio','btnScan','lScanStatus',
    'lS5Title','lAudioModeLabel','rbAudioModeWasapi','rbAudioModeFfplay','lScLabel','rbScNo','rbScYes',
    'lIccLabel','rbIccNo','rbIccYes','lOsdLabel','rbOsdNo','rbOsdYes','lBorderLabel','rbBorderNo',
    'rbBorderOnly','rbBorderBoth','lAutoCheckLabel','rbAutoCheckNo','rbAutoCheckYes','lHoverVolumeLabel',
    'rbHoverVolumeNo','rbHoverVolumeYes','lVideoFormatLabel','cbVideoFormat','lS2Title','rbEU','rbISO','rbUS',
    'lS4Title','lS4Note','rbRec30','rbRec60','rbRec90','rbRec120','lS3Title','lS3Note','rbShOff','rbShOnS',
    'rbShOnA','lS4AudioTitle','lPeriodLabel','rbPeriodMin','rbPeriodFund','rbPeriodDef','rbPeriodMax',
    'lBufferSizeLabel','cbBufferSize','lZeroFillLabel','rbZeroFillPop','rbZeroFillSilence','lActTitle',
    'cbMenuLang','btnMenuToggle','btnDefaultOpts','btnApply','lStatus'
)
foreach ($n in $controlNames) { Set-Variable -Name $n -Value $window.FindName($n) -Scope Script }

# ============================================================
#  WINDOW ICON + Height Fit
# ============================================================
$script:IconPath = $null
foreach ($cand in @(
    (Join-Path $script:RootDir 'data\icon\setupmsc.ico'),
    $(if ($PSScriptRoot) { Join-Path $PSScriptRoot '..\icon\setupmsc.ico' }),
    $(if ($PSScriptRoot) { Join-Path $PSScriptRoot 'icon\setupmsc.ico' })
)) {
    if ($cand -and (Test-Path -LiteralPath $cand)) { $script:IconPath = (Resolve-Path -LiteralPath $cand).Path; break }
}
if ($script:IconPath) {
    try {
        $icoBytes = [System.IO.File]::ReadAllBytes($script:IconPath)
        $icoStream = New-Object System.IO.MemoryStream(,$icoBytes)
        $icoDecoder = New-Object System.Windows.Media.Imaging.IconBitmapDecoder($icoStream, [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat, [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $frames = @($icoDecoder.Frames)
        if ($frames.Count -gt 0) {
            $window.Icon = $frames[0]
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
    if ($window.Height -gt ($wa.Height - 16)) { $window.Height = [math]::Max(560, $wa.Height - 16) }
    if ($window.Width  -gt ($wa.Width  - 16)) { $window.Width  = [math]::Max(900, $wa.Width  - 16) }
} catch { }

# ============================================================
#  STATE + STATUS LINES
# ============================================================
$script:Closing     = $false
$script:StatusKey   = 'StatusReady'
$script:StatusArgs  = @()
$script:StatusBrush = $script:MUTED
$script:ScanKey     = $null
$script:ScanArgs    = @()
$script:ScanBrush   = $script:MUTED

function Render-Status {
    $script:lStatus.Text = Format-TKey $script:StatusKey $script:StatusArgs
    $script:lStatus.Foreground = $script:StatusBrush
}
function Set-Status([string]$Key, $Brush, [object[]]$FmtArgs) {
    $script:StatusKey   = $Key
    $script:StatusArgs  = $FmtArgs
    $script:StatusBrush = if ($Brush) { $Brush } else { $script:MUTED }
    Render-Status
}

function Render-ScanStatus {
    if ($script:ScanKey) { $script:lScanStatus.Text = Format-TKey $script:ScanKey $script:ScanArgs }
    else { $script:lScanStatus.Text = '' }
    $script:lScanStatus.Foreground = $script:ScanBrush
}
function Set-ScanStatus([string]$Key, $Brush, [object[]]$FmtArgs) {
    $script:ScanKey   = $Key
    $script:ScanArgs  = $FmtArgs
    $script:ScanBrush = if ($Brush) { $Brush } else { $script:MUTED }
    Render-ScanStatus
}

# ============================================================
#  COMBOBOXES
# ============================================================
function New-ComboItem([string]$Content, [string]$Tag) {
    $i = New-Object System.Windows.Controls.ComboBoxItem
    $i.Content = $Content
    $i.Tag = $Tag
    return $i
}

function Fill-BufferCombo {
    $idx = $script:cbBufferSize.SelectedIndex
    $script:cbBufferSize.Items.Clear()
    $opts = @( @('12','S5BufOpt1'), @('20','S5BufOpt2'), @('25','S5BufOpt3'), @('30','S5BufOpt4'), @('50','S5BufOpt5'), @('100','S5BufOpt6') )
    foreach ($o in $opts) { [void]$script:cbBufferSize.Items.Add((New-ComboItem (T $o[1]) $o[0])) }
    if ($idx -ge 0 -and $idx -lt $script:cbBufferSize.Items.Count) { $script:cbBufferSize.SelectedIndex = $idx }
    else { $script:cbBufferSize.SelectedIndex = 2 }
}

function Fill-VideoFormatCombo {
    $idx = $script:cbVideoFormat.SelectedIndex
    $script:cbVideoFormat.Items.Clear()
    foreach ($f in @('auto','mjpeg','yuyv422','nv12','i420','h264')) {
        $shown = if ($f -eq 'auto') { T 'S5VideoFormatAuto' } else { $f }
        [void]$script:cbVideoFormat.Items.Add((New-ComboItem $shown $f))
    }
    if ($idx -ge 0 -and $idx -lt $script:cbVideoFormat.Items.Count) { $script:cbVideoFormat.SelectedIndex = $idx }
    else { $script:cbVideoFormat.SelectedIndex = 0 }
}

function Fill-LangCombo {
    $script:cbMenuLang.Items.Clear()
    foreach ($l in (Get-AvailableLanguages)) { [void]$script:cbMenuLang.Items.Add($l.ToUpper()) }
    Select-LangCombo $script:CurrentLang
}
function Select-LangCombo([string]$lang) {
    if (-not $script:cbMenuLang) { return }
    $lang = ("" + $lang).ToLower()
    for ($i = 0; $i -lt $script:cbMenuLang.Items.Count; $i++) {
        if ($script:cbMenuLang.Items[$i].ToString().ToLower() -eq $lang) {
            $script:cbMenuLang.SelectedIndex = $i
            return
        }
    }
    if ($script:cbMenuLang.Items.Count -gt 0 -and $script:cbMenuLang.SelectedIndex -lt 0) {
        $script:cbMenuLang.SelectedIndex = 0
    }
}

# ============================================================
#  APPLY LANGUAGE
# ============================================================
function Apply-Lang {
    $window.Title    = T 'Title'
    $lTitleBar.Text  = T 'Title'
    $btnLang.Content = $script:CurrentLang.ToUpper()

    $lAppTitle.Text   = T 'AppTitle'
    $lAppSub.Text     = T 'HeaderSub'
    $lHeaderNote.Text = T 'HeaderNote'

    $lS1Title.Text      = T 'S1Title'
    $lS5Title.Text      = T 'S5Title'
    $lS2Title.Text      = T 'S2Title'
    $lS4Title.Text      = T 'S4Title'
    $lS3Title.Text      = T 'S3Title'
    $lS4AudioTitle.Text = T 'S4AudioTitle'
    $lActTitle.Text     = T 'ActionsTitle'

    $lVidLbl.Text    = T 'S1VidLbl'
    $lAudLbl.Text    = T 'S1AudLbl'
    $btnScan.Content = T 'S1ScanBtn'

    $rbISO.Content = T 'S2Opt1'
    $rbEU.Content  = T 'S2Opt2'
    $rbUS.Content  = T 'S2Opt3'

    $lS3Note.Text    = T 'S3Note'
    $rbShOff.Content = T 'S3No'
    $rbShOnS.Content = T 'S3Sharpen'
    $rbShOnA.Content = T 'S3AA'

    $lS4Note.Text     = T 'S4Note'
    $rbRec30.Content  = T 'S4Opt1'
    $rbRec60.Content  = T 'S4Opt2'
    $rbRec90.Content  = T 'S4Opt3'
    $rbRec120.Content = T 'S4Opt4'

    $lAudioModeLabel.Text      = T 'S5AudioModeTitle'
    $rbAudioModeWasapi.Content = T 'S5AudioModeWasapi'
    $rbAudioModeFfplay.Content = T 'S5AudioModeFfplay'
    $lScLabel.Text             = T 'S5Shortcut'
    $lIccLabel.Text            = T 'S5IccTitle'
    $lOsdLabel.Text            = T 'S5OsdTitle'
    $lBorderLabel.Text         = T 'S5BorderTitle'
    $lAutoCheckLabel.Text      = T 'S5AutoCheckTitle'
    $lHoverVolumeLabel.Text    = T 'S5HoverVolumeTitle'
    $lVideoFormatLabel.Text    = T 'S5VideoFormatTitle'

    $rbScNo.Content         = T 'S5No'
    $rbScYes.Content        = T 'S5Yes'
    $rbIccNo.Content        = T 'S5No'
    $rbIccYes.Content       = T 'S5Yes'
    $rbOsdNo.Content        = T 'S5No'
    $rbOsdYes.Content       = T 'S5Yes'
    $rbBorderNo.Content     = T 'S5No'
    $rbBorderOnly.Content   = T 'S5BorderOnly'
    $rbBorderBoth.Content   = T 'S5BorderBoth'
    $rbAutoCheckNo.Content  = T 'S5No'
    $rbAutoCheckYes.Content = T 'S5Yes'
    $rbHoverVolumeNo.Content  = T 'S5No'
    $rbHoverVolumeYes.Content = T 'S5Yes'

    $lPeriodLabel.Text     = T 'S5PeriodTitle'
    $rbPeriodMin.Content   = T 'S5PeriodMin'
    $rbPeriodFund.Content  = T 'S5PeriodFund'
    $rbPeriodDef.Content   = T 'S5PeriodDef'
    $rbPeriodMax.Content   = T 'S5PeriodMax'
    $lBufferSizeLabel.Text = T 'S5BufferTitle'
    $lZeroFillLabel.Text   = T 'S5ZeroFillTitle'
    $rbZeroFillPop.Content     = T 'S5ZeroPop'
    $rbZeroFillSilence.Content = T 'S5ZeroSilence'

    Fill-BufferCombo
    Fill-VideoFormatCombo

    $btnApply.Content       = T 'ApplyBtn'
    $btnMenuToggle.Content  = T 'ApplyLangBtn'
    $btnDefaultOpts.Content = T 'BtnDefaultOpts'

    Render-ScanStatus
    Render-Status
    Select-LangCombo $script:CurrentLang
}

# ============================================================
#  FILE HELPERS
# ============================================================
# Filled while Apply runs so the final message can report what really happened
$script:ApplyWritten      = New-Object System.Collections.Generic.List[string]
$script:ApplySkipped      = New-Object System.Collections.Generic.List[string]
$script:ApplyUrlFallbacks = New-Object System.Collections.Generic.List[string]

function Get-RelPath([string]$path) {
    if ($path.StartsWith($script:RootDir, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $path.Substring($script:RootDir.Length).TrimStart('\')
    }
    return $path
}

function Update-File([string]$path, [hashtable]$map) {
    if (-not (Test-Path $path)) { [void]$script:ApplySkipped.Add((Get-RelPath $path)); return }
    $c = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    foreach ($k in $map.Keys) { $c = $c -replace $k, $map[$k] }
    [System.IO.File]::WriteAllText($path, $c, $script:Utf8NoBom)
    [void]$script:ApplyWritten.Add((Get-RelPath $path))
}

function Ensure-Shortcut([string]$destPath, [string]$targetExe, [string]$workingDir, [string]$iconPath) {
    try {
        [ShortcutCreator]::CreateShortcut($destPath, $targetExe, $workingDir, $iconPath, 0)
        return
    } catch {
        [void]$script:ApplyUrlFallbacks.Add($destPath)
    }
    $urlContent = @"
[InternetShortcut]
URL=file:///$($workingDir.Replace('\','/'))/mpv.exe
IconIndex=0
IconFile=$iconPath
"@
    $urlPath = [System.IO.Path]::ChangeExtension($destPath, '.url')
    [System.IO.File]::WriteAllText($urlPath, $urlContent, [System.Text.Encoding]::UTF8)
}

# ============================================================
#  EVENTS
# ============================================================
$btnMin.Add_Click({ $window.WindowState = 'Minimized' })
$btnX.Add_Click({ $window.Close() })
$titleBar.Add_MouseLeftButtonDown({ try { $window.DragMove() } catch {} })
$window.Add_Closing({ $script:Closing = $true })

$btnLang.Add_Click({
    $avail = @(Get-AvailableLanguages)
    if ($avail.Count -eq 0) { return }
    $idx = -1
    for ($i = 0; $i -lt $avail.Count; $i++) { if ($avail[$i] -ieq $script:CurrentLang) { $idx = $i; break } }
    $next = $avail[($idx + 1) % $avail.Count]
    if (-not (Set-CurrentLanguage -Lang $next)) {
        Set-Status 'ErrStatus' $script:ERROR_C @((TK 'ErrLangSave'))
        return
    }
    $script:CurrentLang = $next
    Load-LangDict $next
    Apply-Lang
})

$btnMenuToggle.Add_Click({
    if ($cbMenuLang.SelectedIndex -lt 0) { return }
    $targetLang = ("" + $cbMenuLang.SelectedItem).Trim().ToLower()
    if ($targetLang -eq "") { return }
    if (-not (Set-CurrentLanguage -Lang $targetLang)) {
        Set-Status 'ErrStatus' $script:ERROR_C @((TK 'ErrLangSave'))
        return
    }
    $script:CurrentLang = $targetLang
    Load-LangDict $targetLang
    Set-Status 'MenuToLanguage' $script:SUCCESS @($targetLang.ToUpper())
    Apply-Lang
})

# ============================================================
#  SCAN DEVICES
# ============================================================
$btnScan.Add_Click({
    if ($script:ScanKey -eq 'S1Scanning') { return }
    $btnScan.IsEnabled  = $false
    $btnApply.IsEnabled = $false
    Set-ScanStatus 'S1Scanning' $script:MUTED
    Pump-Ui

    $proc = $null

    try {
        $ffplayLocal = Join-Path $script:RootDir "ffplay.exe"
        if (-not (Test-Path $ffplayLocal)) {
            throw (New-KeyedException 'ErrFfplayNotFoundRoot' @($script:RootDir))
        }
        $ffplayCmd = $ffplayLocal

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $ffplayCmd
        $psi.Arguments = '-hide_banner -list_devices true -f dshow -i dummy'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardOutput = $true
        $psi.StandardOutputEncoding = $script:Utf8NoBom
        $psi.StandardErrorEncoding  = $script:Utf8NoBom

        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        [void]$proc.Start()

        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $scanClock  = [System.Diagnostics.Stopwatch]::StartNew()

        while (-not ($proc.HasExited -and $stdoutTask.IsCompleted -and $stderrTask.IsCompleted)) {
            if ($scanClock.Elapsed.TotalSeconds -ge 30) {
                throw (New-KeyedException 'ErrScanTimeout' @())
            }
            Pump-Ui
            if ($script:Closing) { return }
            Start-Sleep -Milliseconds 25
        }

        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        $content = ($stdout + "`r`n" + $stderr)

        $vD = @()
        $aD = @()
        $inVideo = $false
        $inAudio = $false

        foreach ($line in $content -split "`r?`n") {
            if ($line -match 'DirectShow video devices') { $inVideo = $true; $inAudio = $false; continue }
            if ($line -match 'DirectShow audio devices') { $inVideo = $false; $inAudio = $true; continue }

            $m = [regex]::Match($line, '"([^"]+)"')
            if ($m.Success) {
                $name = $m.Groups[1].Value.Trim()
                if ($line -match 'Alternative name') { continue }
                if ($inVideo) { $vD += $name; continue }
                if ($inAudio) { $aD += $name; continue }
                if ($line -match '\(video\)') { $vD += $name; continue }
                if ($line -match '\(audio\)') { $aD += $name; continue }
            }
        }

        $vD = @($vD | Select-Object -Unique)
        $aD = @($aD | Select-Object -Unique)

        $cbVideo.Items.Clear()
        $cbAudio.Items.Clear()
        foreach ($d in $vD) { [void]$cbVideo.Items.Add($d) }
        foreach ($d in $aD) { [void]$cbAudio.Items.Add($d) }

        if ($cbVideo.Items.Count -gt 0) { $cbVideo.SelectedIndex = 0 }
        if ($cbAudio.Items.Count -gt 0) { $cbAudio.SelectedIndex = 0 }

        if ($vD.Count -eq 0 -and $aD.Count -eq 0) {
            Set-ScanStatus 'S1NoDevices' $script:ERROR_C
        } else {
            Set-ScanStatus 'S1Found' $script:SUCCESS @($vD.Count, $aD.Count)
        }
    }
    catch {
        Set-ScanStatus 'ErrStatus' $script:ERROR_C @((Get-ExceptionArg $_.Exception))
    }
    finally {
        if ($null -ne $proc) {
            try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}
            try { $proc.Dispose() } catch {}
        }
        if (-not $script:Closing) {
            $btnScan.IsEnabled  = $true
            $btnApply.IsEnabled = $true
        }
    }
})

# ============================================================
#  DEFAULT OPTIONS BUTTON
# ============================================================
$btnDefaultOpts.Add_Click({
    $rbAudioModeWasapi.IsChecked = $true
    $rbScYes.IsChecked = $true
    $rbIccNo.IsChecked = $true
    $rbOsdNo.IsChecked = $true
    $rbBorderNo.IsChecked = $true
    $rbAutoCheckNo.IsChecked = $true
    $rbHoverVolumeNo.IsChecked = $true
    $cbVideoFormat.SelectedIndex = 0

    $rbPeriodMin.IsChecked = $true
    $cbBufferSize.SelectedIndex = 2
    $rbZeroFillPop.IsChecked = $true

    $rbRec30.IsChecked = $true
    $rbEU.IsChecked = $true
    $rbShOff.IsChecked = $true

    Set-Status 'StatusDefaultsLoaded' $script:ACCENT3
})

# ============================================================
#  APPLY BUTTON (Optimized I/O: reads and writes .bat once)
# ============================================================
$btnApply.Add_Click({
    if ($cbVideo.SelectedIndex -lt 0 -or $cbAudio.SelectedIndex -lt 0) {
        Set-Status 'ErrSelect' $script:ERROR_C
        return
    }

    $vDev  = $cbVideo.SelectedItem
    $aDev  = $cbAudio.SelectedItem
    $psFmt = if ($rbISO.IsChecked) { "yyyy-MM-dd" } elseif ($rbUS.IsChecked) { "MM-dd-yyyy" } else { "dd-MM-yyyy" }
    $tpl   = if ($psFmt -eq "yyyy-MM-dd") { "MSC_%tY-%tm-%td_%tH%tM%tS" } elseif ($psFmt -eq "MM-dd-yyyy") { "MSC_%tm-%td-%tY_%tH%tM%tS" } else { "MSC_%td-%tm-%tY_%tH%tM%tS" }
    
    $shMode = "no"
    if ($rbShOnS.IsChecked) { $shMode = "sharpen" }
    elseif ($rbShOnA.IsChecked) { $shMode = "aa" }

    $shInit = "none"
    if ($shMode -eq "sharpen") { $shInit = "SH_SPN_1" }
    elseif ($shMode -eq "aa") { $shInit = "SH_AA_1" }

    $recSec = if ($rbRec30.IsChecked) { 30 } elseif ($rbRec60.IsChecked) { 60 } elseif ($rbRec90.IsChecked) { 90 } else { 120 }
    $recLua = $recSec.ToString("0.0", [System.Globalization.CultureInfo]::InvariantCulture)

    $root    = $script:RootDir
    $batPath = Join-Path $root "data\MPV-SW-Capture.bat"
    $batContent = ""
    $script:ApplyWritten.Clear()
    $script:ApplySkipped.Clear()
    $script:ApplyUrlFallbacks.Clear()

    try {
        # Read the batch file once
        if (Test-Path $batPath) {
            $batContent = [System.IO.File]::ReadAllText($batPath, [System.Text.Encoding]::UTF8)
        }

        # --- 1. Devices in .bat and usb3.lua ---
        if ($batContent) {
            $batContent = $batContent -replace '(SET "video_device=)[^"]*"', ('${1}' + $vDev + '"')
            $batContent = $batContent -replace '(SET "audio_device=)[^"]*"', ('${1}' + $aDev + '"')
        }

        Update-File (Join-Path $root "scripts\usb3.lua") @{
            '(data\.video_device\s*=\s*")[^"]*"' = ('${1}' + $vDev + '"')
            '(data\.audio_device\s*=\s*")[^"]*"' = ('${1}' + $aDev + '"')
        }

        # --- 2. mpv.conf (screenshot template, shader, ICC, OSD) ---
        $cf = Join-Path $root "mpv.conf"
        if (Test-Path $cf) {
            $c = [System.IO.File]::ReadAllText($cf, [System.Text.Encoding]::UTF8)
            $c = $c -replace 'screenshot-template=.*', ('screenshot-template="' + $tpl + '"')

            if ($shMode -ne "no") {
                $shaderPath = if ($shMode -eq "sharpen") { "~~/shaders/sharpen/sharpen_lite_msc.glsl" } else { "~~/shaders/aa/aa_lite_msc.glsl" }
                $c = $c -replace '(?m)^#?\s*deband=.*(?:\r?\n|$)', ''
                $c = $c -replace '(?m)^#?\s*glsl-shader=.*(?:\r?\n|$)', ''
                $shaderLines = "glsl-shader=`"$shaderPath`"`r`ndeband=no`r`n"
                if ($c -match '(?m)(# ===========================\r?\n# LAUNCH SHADER.*?\r?\n# ===========================\r?\n)') {
                    $c = $c -replace '(?m)(# ===========================\r?\n# LAUNCH SHADER.*?\r?\n# ===========================\r?\n)', "`$1$shaderLines"
                } else {
                    $c = $c.TrimEnd() + "`r`n# ===========================`r`n# LAUNCH SHADER (You will start with this when launch MPV)`r`n# ===========================`r`n$shaderLines"
                }
            } else {
                $c = $c -replace '(?m)^\s*#?\s*deband=.*(?:\r?\n|$)', "# deband=yes`r`n"
                $c = $c -replace '(?m)^\s*#?\s*glsl-shader=.*(?:\r?\n|$)', "# glsl-shader=`"~~/shaders/sharpen/sharpen_lite_msc.glsl`"`r`n"
            }

            $c = $c -replace '(\r?\n){3,}', "`r`n`r`n"
            $c = $c.TrimEnd() + "`r`n"

            $iccVal = if ($rbIccYes.IsChecked) { "yes" } else { "no" }
            if ($c -match 'icc-profile-auto=') {
                $c = $c -replace 'icc-profile-auto=\S+', ('icc-profile-auto=' + $iccVal)
            } else {
                $c = $c.TrimEnd() + "`r`nicc-profile-auto=$iccVal`r`n"
            }
            $osdVal = if ($rbOsdYes.IsChecked) { "0" } else { "1000" }
            if ($c -match 'osd-duration=') {
                $c = $c -replace 'osd-duration=\d+', ('osd-duration=' + $osdVal)
            } else {
                $c = $c.TrimEnd() + "`r`nosd-duration=$osdVal`r`n"
            }
            [System.IO.File]::WriteAllText($cf, $c, $script:Utf8NoBom)
            [void]$script:ApplyWritten.Add('mpv.conf')
        } else {
            [void]$script:ApplySkipped.Add('mpv.conf')
        }

        # --- 3. Border / Title bar in .bat ---
        if ($batContent) {
            if ($rbBorderNo.IsChecked) {
                $borderArg = "--no-border"
                $titleArg  = ""
            } elseif ($rbBorderOnly.IsChecked) {
                $borderArg = "--border"
                $titleArg  = "--title-bar=no"
            } else {
                $borderArg = "--border"
                $titleArg  = ""
            }

            $batContent = $batContent -replace '--no-border ', ''
            $batContent = $batContent -replace '--no-border', ''
            $batContent = $batContent -replace '--border ', ''
            $batContent = $batContent -replace '--border', ''
            $batContent = $batContent -replace '--title-bar=\S+ ', ''
            $batContent = $batContent -replace '--title-bar=\S+', ''

            $pattern = '(start "" /b "%prog1_path%" )'
            $replacement = '${1}' + $borderArg + ' ' + $titleArg + ' '
            $batContent = $batContent -replace $pattern, $replacement
            $batContent = $batContent -replace '  +', ' '
        }

        # --- 4. Auto-check for updates in .bat ---
        if ($batContent) {
            $autoCheckVal = if ($rbAutoCheckYes.IsChecked) { "1" } else { "0" }
            if ($batContent -match '(--script-opts=msc_check_version_auto=\d)') {
                $batContent = $batContent -replace '--script-opts=msc_check_version_auto=\d', ('--script-opts=msc_check_version_auto=' + $autoCheckVal)
            } else {
                $batContent = $batContent -replace '(start "" /b "%prog1_path%.*?)(\s*$|(?= --))', ('$1 --script-opts=msc_check_version_auto=' + $autoCheckVal)
            }
        }

        # --- 5. Date format in autocompress.lua ---
        $luaDateFmt = if ($psFmt -eq "yyyy-MM-dd") { "%Y-%m-%d_%H%M%S" } elseif ($psFmt -eq "MM-dd-yyyy") { "%m-%d-%Y_%H%M%S" } else { "%d-%m-%Y_%H%M%S" }
        Update-File (Join-Path $root "scripts\autocompress.lua") @{
            'os\.date\("%[^"]+"\)' = ('os.date("' + $luaDateFmt + '")')
        }

        # --- 6. shader_init.lua ---
        $shaderInitPath = Join-Path $root "scripts\shader_init.lua"
        if (Test-Path $shaderInitPath) {
            $content = [System.IO.File]::ReadAllText($shaderInitPath, [System.Text.Encoding]::UTF8)
            $content = $content -replace 'mp\.set_property\("user-data/active_shader",\s*"[^"]*"\)', ('mp.set_property("user-data/active_shader", "' + $shInit + '")')
            [System.IO.File]::WriteAllText($shaderInitPath, $content, $script:Utf8NoBom)
            [void]$script:ApplyWritten.Add('scripts\shader_init.lua')
        } else {
            $shaderInitContent = @"
-- shader_init.lua - Initialization of shader and OSD control
local current_lang = "en"

mp.set_property("user-data/active_shader", "$shInit")

local function toggle_osd()
    local dur = mp.get_property_number("osd-duration")
    if dur == 0 then
        mp.set_property_number("osd-duration", 1000)
        if current_lang == "es" then
            mp.osd_message("Mostrar OSD", 1, 0)
        else
            mp.osd_message("OSD Show Mode", 1, 0)
        end
    else
        mp.set_property_number("osd-duration", 0)
        if current_lang == "es" then
            mp.osd_message("Ocultar OSD", 1, 0)
        else
            mp.osd_message("OSD Hidden Mode", 1, 0)
        end
    end
end
mp.register_script_message("toggle-osd", toggle_osd)
"@
            [System.IO.File]::WriteAllText($shaderInitPath, $shaderInitContent, $script:Utf8NoBom)
            [void]$script:ApplyWritten.Add('scripts\shader_init.lua')
        }

        # --- 7. menu.conf and record.lua ---
        Update-File (Join-Path $root "menu.conf") @{
            'Limit=\d+ Sec' = ('Limit=' + $recSec + ' Sec')
        }
        Update-File (Join-Path $root "scripts\record.lua") @{
            '(data\.max_record_time\s*=\s*)\d+(?:\.\d+)?' = ('${1}' + $recLua)
        }

        # --- 8. Audio mode / hover volume ---
        $audioModeValue = if ($rbAudioModeFfplay.IsChecked) { "ffplay" } else { "plugin" }
        Set-AudioModeSetting $audioModeValue
        [void]$script:ApplyWritten.Add('data\menu\audio_mode.txt')

        $hoverValue = if ($rbHoverVolumeYes.IsChecked) { "yes" } else { "no" }
        Set-HoverVolumeSetting $hoverValue
        [void]$script:ApplyWritten.Add('data\menu\hover_volume.txt')

        # --- 9. WASAPI period / buffer / zero-fill in .bat ---
        if ($batContent) {
            $periodValue = if     ($rbPeriodMin.IsChecked)  { "minimum" } `
                      elseif ($rbPeriodFund.IsChecked) { "fundamental" } `
                      elseif ($rbPeriodDef.IsChecked)  { "default" } `
                      else                           { "maximum" }

            $bufferValue   = [string]$cbBufferSize.SelectedItem.Tag
            $zeroFillValue = if ($rbZeroFillSilence.IsChecked) { "1" } else { "0" }

            if ($batContent -match 'set "MSC_AUDIO_PERIOD=[^"]*"') {
                $batContent = $batContent -replace 'set "MSC_AUDIO_PERIOD=[^"]*"', ('set "MSC_AUDIO_PERIOD=' + $periodValue + '"')
            } else {
                $insert = ':: --- WASAPI capture period (plugin audio mode only) ---' + "`r`n" +
                          ':: Options: minimum | fundamental | default | maximum' + "`r`n" +
                          ":: If removed or empty, the DLL falls back to 'minimum'." + "`r`n" +
                          'set "MSC_AUDIO_PERIOD=' + $periodValue + '"'
                $batContent = $batContent -replace '(?i)(SET "audio_device=[^"]*")', ('$1' + "`r`n`r`n" + $insert)
            }

            if ($batContent -match 'set "MSC_AUDIO_BUFFER_MS=[^"]*"') {
                $batContent = $batContent -replace 'set "MSC_AUDIO_BUFFER_MS=[^"]*"', ('set "MSC_AUDIO_BUFFER_MS=' + $bufferValue + '"')
            } else {
                $insertBuf = ':: --- Audio buffer size in milliseconds ---' + "`r`n" +
                             'set "MSC_AUDIO_BUFFER_MS=' + $bufferValue + '"'
                $batContent = $batContent -replace '(?i)(set "MSC_AUDIO_PERIOD=[^"]*")', ('$1' + "`r`n" + $insertBuf)
            }

            if ($batContent -match 'set "MSC_AUDIO_ZERO_FILL=[^"]*"') {
                $batContent = $batContent -replace 'set "MSC_AUDIO_ZERO_FILL=[^"]*"', ('set "MSC_AUDIO_ZERO_FILL=' + $zeroFillValue + '"')
            } else {
                $insertZero = ':: --- Underrun behavior: 1=Silence, 0=Pop ---' + "`r`n" +
                              'set "MSC_AUDIO_ZERO_FILL=' + $zeroFillValue + '"'
                $batContent = $batContent -replace '(?i)(set "MSC_AUDIO_BUFFER_MS=[^"]*")', ('$1' + "`r`n" + $insertZero)
            }
        }

        # --- 10. Input Video Format: line-based edit ---
        if ($batContent) {
            $selectedFormat = [string]$cbVideoFormat.SelectedItem.Tag
            $batLines = $batContent -split "`r?`n"
            $mpvLineIdx = -1

            for ($i = 0; $i -lt $batLines.Count; $i++) {
                if ($batLines[$i] -like '*start "" /b "%prog1_path%"*' -and $batLines[$i] -like '*--profile=low-latency*') {
                    $mpvLineIdx = $i
                    break
                }
            }

            if ($mpvLineIdx -ge 0) {
                $line = $batLines[$mpvLineIdx]
                $optMatch = [regex]::Match($line, '(?i)--demuxer-lavf-o(?:ptions)?=(?:"([^"]*)"|([^\s]+))')

                if ($optMatch.Success) {
                    $optValue = if ($optMatch.Groups[1].Success) { $optMatch.Groups[1].Value } else { $optMatch.Groups[2].Value }

                    $parts = @()
                    if (-not [string]::IsNullOrWhiteSpace($optValue)) {
                        $parts = @($optValue -split ',' |
                            ForEach-Object { $_.Trim() } |
                            Where-Object { $_ -ne "" -and $_ -notmatch '(?i)^(vcodec|pixel_format)=' })
                    }

                    if ($selectedFormat -eq 'mjpeg' -or $selectedFormat -eq 'h264') {
                        $parts += "vcodec=$selectedFormat"
                    } elseif ($selectedFormat -ne 'auto') {
                        $parts += "pixel_format=$selectedFormat"
                    }

                    $newOptsStr = ($parts | Where-Object { $_ -ne "" }) -join ','

                    if ($newOptsStr -eq "") {
                        $before = $line.Substring(0, $optMatch.Index)
                        $after  = $line.Substring($optMatch.Index + $optMatch.Length)
                        if ($before.EndsWith(' ') -and $after.StartsWith(' ')) {
                            $after = $after.Substring(1)
                        }
                        $line = $before + $after
                    } else {
                        $newOpt = "--demuxer-lavf-o=`"$newOptsStr`""
                        $line = $line.Substring(0, $optMatch.Index) + $newOpt + $line.Substring($optMatch.Index + $optMatch.Length)
                    }
                } else {
                    if ($selectedFormat -ne 'auto') {
                        $newOpt = if ($selectedFormat -eq 'mjpeg' -or $selectedFormat -eq 'h264') {
                            "--demuxer-lavf-o=`"vcodec=$selectedFormat`""
                        } else {
                            "--demuxer-lavf-o=`"pixel_format=$selectedFormat`""
                        }

                        $anchorMatch = [regex]::Match($line, '(?i)start "" /b "%prog1_path%"')
                        if ($anchorMatch.Success) {
                            $insertPos = $anchorMatch.Index + $anchorMatch.Length
                            $line = $line.Substring(0, $insertPos) + " " + $newOpt + $line.Substring($insertPos)
                        }
                    }
                }

                $batLines[$mpvLineIdx] = $line
                $batContent = $batLines -join "`r`n"
            }
        }

        # --- 11. Write .bat back to disk once ---
        if ($batContent) {
            [System.IO.File]::WriteAllText($batPath, $batContent, $script:Utf8NoBom)
            [void]$script:ApplyWritten.Add('data\MPV-SW-Capture.bat')
        } else {
            [void]$script:ApplySkipped.Add('data\MPV-SW-Capture.bat')
        }

        # --- 12. Create Shortcuts ---
        if ($rbScYes.IsChecked) {
            $targetExe     = Join-Path $root "mpv.exe"
            $icoPath       = Join-Path $root "data\icon\msc-shortcut.ico"
            $desktopFolder = [Environment]::GetFolderPath("Desktop")

            Ensure-Shortcut (Join-Path $desktopFolder "MPV-SW-Capture.lnk") $targetExe $root $icoPath
            Ensure-Shortcut (Join-Path $root "MPV-SW-Capture.lnk")          $targetExe $root $icoPath
        }

        $warnLines = New-Object System.Collections.Generic.List[string]
        foreach ($f in $script:ApplySkipped)      { [void]$warnLines.Add((Format-TKey 'WarnFileMissing' @($f))) }
        foreach ($f in $script:ApplyUrlFallbacks) { [void]$warnLines.Add((Format-TKey 'WarnShortcutUrl' @($f))) }

        if ($warnLines.Count -gt 0) {
            Set-Status 'DoneWarnStatus' $script:ACCENT3 @($warnLines.Count)
            Show-Msg (Format-TKey 'DoneWarnMsg' @(($warnLines -join "`r`n"))) (T 'DoneWarnTitle') 'OK' 'Warning' | Out-Null
        } else {
            Set-Status 'DoneStatus' $script:SUCCESS
            Show-Msg (T 'DoneMsg') (T 'DoneTitle') 'OK' 'Information' | Out-Null
        }
    }
    catch {
        $errArg = Get-ExceptionArg $_.Exception
        Set-Status 'ErrStatus' $script:ERROR_C @($errArg)
        # Files are written one by one: tell the user what was already changed before the error
        if ($script:ApplyWritten.Count -gt 0) {
            $doneList = ($script:ApplyWritten | ForEach-Object { '- ' + $_ }) -join "`r`n"
            Show-Msg (Format-TKey 'ErrApplyPartialMsg' @((Format-TKey 'ErrStatus' @($errArg)), $doneList)) (T 'MsgErrorTitle') 'OK' 'Error' | Out-Null
        }
    }
})

# ============================================================
#  INIT
# ============================================================
Fill-BufferCombo
Fill-VideoFormatCombo
Fill-LangCombo

if ((Get-AudioModeSetting) -eq "ffplay") {
    $rbAudioModeFfplay.IsChecked = $true
} else {
    $rbAudioModeWasapi.IsChecked = $true
}

if ((Get-HoverVolumeSetting) -eq "yes") {
    $rbHoverVolumeYes.IsChecked = $true
} else {
    $rbHoverVolumeNo.IsChecked = $true
}

$script:InitReadFailed = New-Object System.Collections.Generic.List[string]
$periodMode = "minimum"
$batPath = Join-Path $script:RootDir "data\MPV-SW-Capture.bat"
if (Test-Path $batPath) {
    try {
        $batContent = [System.IO.File]::ReadAllText($batPath, [System.Text.Encoding]::UTF8)

        if ($batContent -match 'set "MSC_AUDIO_PERIOD=([^"]*)"') {
            $candidate = $matches[1].Trim().ToLower()
            if ($candidate -in @("minimum","fundamental","default","maximum")) {
                $periodMode = $candidate
            }
        }

        if ($batContent -match 'set "MSC_AUDIO_BUFFER_MS=([^"]*)"') {
            $bufVal = $matches[1].Trim()
            switch ($bufVal) {
                "12"  { $cbBufferSize.SelectedIndex = 0 }
                "20"  { $cbBufferSize.SelectedIndex = 1 }
                "25"  { $cbBufferSize.SelectedIndex = 2 }
                "30"  { $cbBufferSize.SelectedIndex = 3 }
                "50"  { $cbBufferSize.SelectedIndex = 4 }
                "100" { $cbBufferSize.SelectedIndex = 5 }
                default { $cbBufferSize.SelectedIndex = 2 }
            }
        }

        if ($batContent -match 'set "MSC_AUDIO_ZERO_FILL=([^"]*)"') {
            if ($matches[1].Trim() -eq "1") { $rbZeroFillSilence.IsChecked = $true }
            else { $rbZeroFillPop.IsChecked = $true }
        } else {
            $rbZeroFillPop.IsChecked = $true
        }

        $formatVal = "auto"
        if ($batContent -match '(?i)--demuxer-lavf-o(?:ptions)?=(?:"([^"]*)"|([^\s]+))') {
            $optsStr = if ($matches[1]) { $matches[1] } else { $matches[2] }
            if ($optsStr -match '(?i)(?:^|,)\s*vcodec\s*=\s*([^,]+)') { $formatVal = $matches[1].Trim() }
            elseif ($optsStr -match '(?i)(?:^|,)\s*pixel_format\s*=\s*([^,]+)') { $formatVal = $matches[1].Trim() }
        }
        $fmtIdx = -1
        for ($i = 0; $i -lt $cbVideoFormat.Items.Count; $i++) {
            if ([string]$cbVideoFormat.Items[$i].Tag -eq $formatVal) { $fmtIdx = $i; break }
        }
        if ($fmtIdx -ge 0) { $cbVideoFormat.SelectedIndex = $fmtIdx } else { $cbVideoFormat.SelectedIndex = 0 }

    } catch {
        [void]$script:InitReadFailed.Add('data\MPV-SW-Capture.bat')
    }
}

switch ($periodMode) {
    "minimum"     { $rbPeriodMin.IsChecked  = $true }
    "fundamental" { $rbPeriodFund.IsChecked = $true }
    "default"     { $rbPeriodDef.IsChecked  = $true }
    "maximum"     { $rbPeriodMax.IsChecked  = $true }
    default       { $rbPeriodMin.IsChecked  = $true }
}

$menuConfPath = Join-Path $script:RootDir "menu.conf"
if (Test-Path $menuConfPath) {
    try {
        $mc = [System.IO.File]::ReadAllText($menuConfPath, [System.Text.Encoding]::UTF8)
        if ($mc -match 'Limit=(\d+) Sec') {
            switch ($matches[1]) {
                "30"  { $rbRec30.IsChecked  = $true }
                "60"  { $rbRec60.IsChecked  = $true }
                "90"  { $rbRec90.IsChecked  = $true }
                "120" { $rbRec120.IsChecked = $true }
            }
        }
    } catch {
        [void]$script:InitReadFailed.Add('menu.conf')
    }
}

Apply-Lang
if ($script:InitReadFailed.Count -gt 0) {
    Set-Status 'WarnReadSettings' $script:ACCENT3 @(($script:InitReadFailed -join ', '))
} else {
    Set-Status 'StatusReady' $script:MUTED
}

try {
    [void]$window.ShowDialog()
} catch {
    [System.Windows.MessageBox]::Show((T 'MsgStartupError') + "`r`n" + $_.Exception.Message + "`r`n`r`n" + $_.ScriptStackTrace, (T 'MsgErrorTitle'), 'OK', 'Error') | Out-Null
    exit 1
}