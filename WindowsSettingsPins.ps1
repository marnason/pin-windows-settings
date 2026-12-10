#Requires -Version 5.1
<#
.SYNOPSIS
A portable Windows 11 Settings page pinning GUI.
.DESCRIPTION
Uses built-in WPF, PowerShell runspaces, GDI+ and Windows shell APIs only.
The private secondary-tile ABI was exercised for Installed apps on one Windows 11 build.
Other pages and the consolidated GUI are experimental. No policy or registry writes.
Run as the interactive user, without elevation. Windows PowerShell 5.1 or PowerShell 7.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'Windows 11 is required.' }
if ([int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuild -lt 22000) { throw 'Windows 11 is required.' }
if (-not [Environment]::Is64BitProcess) { throw 'Use a 64-bit PowerShell process.' }
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
	$exe = (Get-Process -Id $PID).Path
	if ((Split-Path $exe -Leaf) -notin @('powershell.exe','pwsh.exe')) { throw 'Launch this script in powershell.exe or pwsh.exe with -STA.' }
	Start-Process -FilePath $exe -ArgumentList ('-NoProfile -STA -File "{0}"' -f $PSCommandPath)
	return
}
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

$nativeSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

// The tile-store and pinnable-surface ABI is undocumented and build-dependent.
public sealed class SettingsPinGuiNativeV1 : IDisposable
{
    const string AppId = "windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel";
    [DllImport("combase.dll")] static extern int RoInitialize(uint type);
    [DllImport("combase.dll")] static extern void RoUninitialize();
    [DllImport("combase.dll")] static extern int WindowsCreateString([MarshalAs(UnmanagedType.LPWStr)] string value, uint length, out IntPtr result);
    [DllImport("combase.dll")] static extern int WindowsDeleteString(IntPtr value);
    [DllImport("combase.dll")] static extern int RoActivateInstance(IntPtr name, out IntPtr instance);
    [DllImport("combase.dll")] static extern int RoGetActivationFactory(IntPtr name, ref Guid iid, out IntPtr factory);
    [DllImport("shlwapi.dll", CharSet=CharSet.Unicode)] static extern int SHLoadIndirectString(string source, StringBuilder output, uint capacity, IntPtr reserved);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int SetValue(IntPtr self, IntPtr value);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int Simple(IntPtr self);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetObject(IntPtr self, out IntPtr result);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int CreateObject(IntPtr self, IntPtr value, out IntPtr result);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetInt(IntPtr self, out int result);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetBool(IntPtr self, out byte result);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int TileCheck(IntPtr self, IntPtr appId, IntPtr tileOrId, out byte result);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int PinTile(IntPtr self, IntPtr appId, IntPtr tile);
    [ComImport, Guid("2E941141-7F97-4756-BA1D-9DECDE894A3D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IActivationManager {
        [PreserveSig] int ActivateApplication([MarshalAs(UnmanagedType.LPWStr)] string appId, [MarshalAs(UnmanagedType.LPWStr)] string arguments, uint options, out uint processId);
    }
    readonly List<IntPtr> objects = new List<IntPtr>();
    readonly List<IntPtr> strings = new List<IntPtr>();
    readonly int init;
    SettingsPinGuiNativeV1() {
        init = RoInitialize(1);
        if (init < 0 && init != unchecked((int)0x80010106)) Check("RoInitialize", init);
    }
    public static Action TextAction(object target, string text) {
        // A CLR delegate (not a PowerShell script block) is safe on the WPF dispatcher thread.
        return delegate { target.GetType().GetProperty("Text").SetValue(target, text, null); };
    }
    public static string ResolveName(string source) {
        if (String.IsNullOrEmpty(source) || !source.StartsWith("@")) return source;
        StringBuilder buffer = new StringBuilder(2048);
        return SHLoadIndirectString(source, buffer, (uint)buffer.Capacity, IntPtr.Zero) == 0 ? buffer.ToString() : null;
    }
    public static uint OpenPage(string page) {
        object obj = Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("45BA127D-10A8-46EA-8AB7-56EA9078943C")));
        try { uint pid; Check("ActivateApplication", ((IActivationManager)obj).ActivateApplication(AppId, "page=" + page, 0, out pid)); return pid; }
        finally { Marshal.ReleaseComObject(obj); }
    }
    static T Method<T>(IntPtr obj, int slot) where T : class {
        if (obj == IntPtr.Zero) throw new InvalidOperationException("Windows returned an empty interface.");
        return (T)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(Marshal.ReadIntPtr(obj), slot * IntPtr.Size), typeof(T));
    }
    static void Check(string name, int hr) {
        if (hr < 0) throw new COMException(name + " failed (0x" + hr.ToString("X8") + ").", hr);
    }
    IntPtr Keep(IntPtr p) { if (p == IntPtr.Zero) throw new InvalidOperationException("Windows returned an empty object."); objects.Add(p); return p; }
    IntPtr Str(string s) { IntPtr p; Check("WindowsCreateString", WindowsCreateString(s, (uint)s.Length, out p)); strings.Add(p); return p; }
    IntPtr Query(IntPtr obj, string guid) { Guid iid = new Guid(guid); IntPtr p; Check("QueryInterface " + guid, Marshal.QueryInterface(obj, ref iid, out p)); return Keep(p); }
    IntPtr Factory(string name, string guid) { Guid iid = new Guid(guid); IntPtr p; Check("RoGetActivationFactory " + name, RoGetActivationFactory(Str(name), ref iid, out p)); return Keep(p); }
    IntPtr Activate(string name) { IntPtr p; Check("RoActivateInstance " + name, RoActivateInstance(Str(name), out p)); return Keep(p); }
    IntPtr Get(IntPtr obj, int slot, string name) { IntPtr p; Check(name, Method<GetObject>(obj, slot)(obj, out p)); return Keep(p); }
    void Set(IntPtr obj, int slot, string name, string value) { Check(name, Method<SetValue>(obj, slot)(obj, Str(value))); }
    IntPtr Uri(string value) { IntPtr factory = Factory("Windows.Foundation.Uri", "44A9796F-723E-4FDF-A218-033E75B0C084"); IntPtr p; Check("CreateUri", Method<CreateObject>(factory, 6)(factory, Str(value), out p)); return Keep(p); }
    public static bool Run(string mode, string page, string name, string icon, string largeIcon, string wideIcon) {
        using (SettingsPinGuiNativeV1 native = new SettingsPinGuiNativeV1()) { return native.Execute(mode, page, name, icon, largeIcon, wideIcon); }
    }
    bool Execute(string mode, string page, string name, string icon, string largeIcon, string wideIcon) {
        IntPtr app = Str(AppId);
        string id = "SystemSettings_L2_" + page;
        IntPtr idString = Str(id);
        IntPtr surface = Get(Factory("Windows.Internal.ApplicationModel.StartPinnableSurface", "F27684E4-E634-4807-BE9A-4838381FCBFC"), 6, "GetCurrent");
        byte pinned;
        Check("IsTilePinned", Method<TileCheck>(surface, 9)(surface, app, idString, out pinned));
        if (mode == "Status") return pinned != 0;
        if (mode != "Update" && mode != "Register" && mode != "Pin") throw new ArgumentException("Unknown operation.");
        if (mode != "Update" && pinned != 0) return true;
        if (mode == "Update" && pinned == 0) throw new InvalidOperationException("Tile is not pinned; refusing to update.");
        IntPtr instance = Activate("Windows.UI.StartScreen.SecondaryTile");
        IntPtr tile = Query(instance, "9E9E51E0-2BB5-4BC0-BB8D-42B23ABCC88D");
        IntPtr priv = Query(instance, "2D7F0D3B-EC36-463B-9F69-D7238D77C122");
        IntPtr tile2 = Query(instance, "B2F6CC35-3250-4990-923C-294AB4B694DD");
        Check("PopulateIdentity", Method<SetValue>(priv, 6)(priv, app));
        Check("RefreshPropertiesFromPrimaryTile", Method<Simple>(priv, 8)(priv));
        Set(tile, 6, "SetTileId", id);
        Set(tile, 8, "SetArguments", "page=" + page);
        Set(tile, 10, "SetShortName", name);
        Set(tile, 12, "SetDisplayName", name);
        IntPtr elements = Get(tile2, 8, "GetVisualElements");
        IntPtr visual = Query(elements, "1D8DF333-815E-413F-9F50-A81DA70A96B2");
        IntPtr visual3 = Query(elements, "56B55AD6-D15C-40F4-81E7-57FFD8F8A4E9");
        Check("SetSquare150x150Logo", Method<SetValue>(visual, 10)(visual, Uri(largeIcon)));
        Check("SetWide310x150Logo", Method<SetValue>(visual, 12)(visual, Uri(wideIcon)));
        if (mode == "Update") Check("SetSquare44x44Logo", Method<SetValue>(visual3, 6)(visual3, Uri(icon)));
        Check("ValidatePropertiesForCreate", Method<Simple>(priv, 12)(priv));
        if (mode == "Register" || mode == "Pin") {
            byte allowed;
            Check("CanPinTile", Method<TileCheck>(surface, 6)(surface, app, tile, out allowed));
            if (allowed == 0) throw new InvalidOperationException("Windows refused pin eligibility.");
            if (mode == "Register") { Check("CreateInTileStore", Method<Simple>(priv, 13)(priv)); return true; }
            Check("PinTile", Method<PinTile>(surface, 8)(surface, app, tile));
            Check("IsTilePinned", Method<TileCheck>(surface, 9)(surface, app, idString, out pinned));
            if (pinned == 0) throw new InvalidOperationException("Windows did not confirm pin placement.");
            return true;
        }
        IntPtr operation = Get(tile, 38, "UpdateAsync");
        IntPtr info = Query(operation, "00000036-0000-0000-C000-000000000046");
        IntPtr result = Query(operation, "CDB5EFB3-5788-509D-9BE1-71CCB8A3362A");
        int status = 0;
        for (int i = 0; i < 150; i++) { Check("Get async status", Method<GetInt>(info, 7)(info, out status)); if (status != 0) break; Thread.Sleep(100); }
        if (status == 3) { int error; Check("GetErrorCode", Method<GetInt>(info, 8)(info, out error)); Check("AsyncError", error); }
        if (status != 1) throw new InvalidOperationException("Icon update not confirmed (async status " + status + ").");
        byte updated; Check("GetResults", Method<GetBool>(result, 8)(result, out updated));
        if (updated == 0) throw new InvalidOperationException("Windows did not confirm the icon update.");
        return true;
    }
    public void Dispose() {
        objects.Reverse(); foreach (IntPtr p in objects) if (p != IntPtr.Zero) Marshal.Release(p);
        foreach (IntPtr p in strings) if (p != IntPtr.Zero) WindowsDeleteString(p);
        if (init >= 0) RoUninitialize();
    }
}
'@

# The worker contains all catalogue parsing, native calls and image generation.
# Only CLR actions dispatched to WPF can touch its controls from this runspace.
$worker = {
	param($Sync, [string]$Operation, $Entry, [string]$Name, [string]$NativeSource)
	$ErrorActionPreference = 'Stop'
	function Report([string]$Text) {
		$Sync.ProgressText = $Text
		$action = [SettingsPinGuiNativeV1]::TextAction($Sync.StatusControl, $Text)
		$Sync.Window.Dispatcher.Invoke($action)
	}
	function Humanize([string]$Id) {
		$t = $Id -replace '^SettingsPage','' -replace '([a-z0-9])([A-Z])','$1 $2' -replace '([A-Z])([A-Z][a-z])','$1 $2' -replace '_',' '
		if ($t.Length -eq 0) { return $Id }
		return $t
	}
	function New-PageCatalogue {
		$root = Join-Path $env:windir 'ImmersiveControlPanel\Settings'
		$byId = @{}
		foreach ($file in Get-ChildItem -LiteralPath $root -Filter 'AllSystemSettings_*.xml' -File) {
			[xml]$doc = Get-Content -LiteralPath $file.FullName -Raw
			foreach ($node in $doc.SelectNodes('//*[local-name()="SearchableContent"]')) {
				$info = $node.SelectSingleNode('ApplicationInformation')
				if (!$info -or !$info.Glyph -or !$info.FontFamily) { continue }
				foreach ($path in $node.SelectNodes('SettingIdentity/SettingPaths/Path')) {
					$page = $path.SelectSingleNode('PageID | Node[@Type="Page"]')
					if (!$page -or $path.SelectSingleNode('GroupID | SettingID | Node[@Type="Group" or @Type="Setting"]')) { continue }
					$id = [string]$page.InnerText
					if ($id -notmatch '^SettingsPage[A-Za-z0-9_]+$') { continue }
					$font = [string]$info.FontFamily
					$glyph = [string]$info.Glyph
					$fontFile = [Environment]::ExpandEnvironmentVariables([string]$info.FontFilePath)
					if ($fontFile -and !(Test-Path -LiteralPath $fontFile -PathType Leaf)) { continue }
					$desc = [string]$node.SettingInformation.Description
					$rank = 0
					if (!$node.HasAttribute('IncludeWithFeature') -and !$node.HasAttribute('ExcludeWithFeature')) { $rank += 2 }
					# Multiple XML files can describe the same page. Prefer unconditional entries.
					if ($byId.ContainsKey($id) -and $byId[$id].Rank -ge $rank) { continue }
					$label = [SettingsPinGuiNativeV1]::ResolveName($desc)
					$labelSource = 'Windows resource'
					if ([string]::IsNullOrWhiteSpace($label) -or $label.StartsWith('@')) { $label = Humanize $id; $labelSource = 'Inferred from page ID' }
					$previewFont = $font
					$previewGlyph = $glyph
					if ($fontFile) { $previewFont = 'Segoe Fluent Icons'; $previewGlyph = [string][char]0xE713 }
					$byId[$id] = [pscustomobject]@{
						Id=$id; Title=$label; Font=$font; Glyph=$glyph; FontFile=$fontFile
						PreviewFont=$previewFont; PreviewGlyph=$previewGlyph; Source=$labelSource; Rank=$rank
					}
				}
			}
		}
		# Known-good page: exact metadata verified on the target Windows installation.
		if (!$byId.ContainsKey('SettingsPageInstalledApps')) {
			$byId['SettingsPageInstalledApps'] = [pscustomobject]@{
				Id='SettingsPageInstalledApps'; Title='Installed apps'; Font='Segoe Fluent Icons'; Glyph=[string][char]0xE71D; FontFile=''
				PreviewFont='Segoe Fluent Icons'; PreviewGlyph=[string][char]0xE71D; Source='Verified page metadata'; Rank=3
			}
		}
		$known = $byId['SettingsPageInstalledApps']
		if ($known.Source -eq 'Inferred from page ID') { $known.Title = 'Installed apps' }
		return @($byId.Values | Sort-Object Title, Id)
	}
	function New-GlyphAssets($Page, [string]$Prefix) {
		if ($PSVersionTable.PSEdition -eq 'Core') { Add-Type -AssemblyName System.Drawing.Common } else { Add-Type -AssemblyName System.Drawing }
		$root = Join-Path $env:LOCALAPPDATA 'Packages\windows.immersivecontrolpanel_cw5n1h2txyewy\LocalState\SettingsTiles'
		New-Item -Path $root -ItemType Directory -Force | Out-Null
		$collection = $null; $font = $null
		try {
			if ($Page.FontFile) {
				$collection = New-Object System.Drawing.Text.PrivateFontCollection
				$collection.AddFontFile($Page.FontFile)
				$font = $collection.Families | Where-Object Name -eq $Page.Font | Select-Object -First 1
				if (!$font) { $font = $collection.Families | Select-Object -First 1 }
			} else { $font = [System.Drawing.FontFamily]::new($Page.Font) }
			if (!$font) { throw 'Icon font unavailable.' }
			function Draw-Glyph([int]$Size, [System.Drawing.Color]$Color, [string]$File) {
				$dest = Join-Path $root $File
				if (Test-Path -LiteralPath $dest -PathType Leaf) { return }
				$bitmap = [System.Drawing.Bitmap]::new($Size,$Size)
				$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
				$path = [System.Drawing.Drawing2D.GraphicsPath]::new()
				$brush = [System.Drawing.SolidBrush]::new($Color)
				$matrix = $null
				try {
					$graphics.Clear([System.Drawing.Color]::Transparent)
					$graphics.SmoothingMode = 'AntiAlias'; $graphics.PixelOffsetMode = 'HighQuality'
					$path.AddString($Page.Glyph,$font,0,100,[System.Drawing.PointF]::new(0,0),[System.Drawing.StringFormat]::GenericTypographic)
					$b = $path.GetBounds(); $extent = [Math]::Max($b.Width,$b.Height)
					if ($extent -le 0) { throw 'The glyph has no visible outline.' }
					$s = ($Size * 0.88) / $extent
					$x = ($Size - $b.Width*$s)/2 - $b.X*$s; $y = ($Size - $b.Height*$s)/2 - $b.Y*$s
					$matrix = [System.Drawing.Drawing2D.Matrix]::new($s,0,0,$s,$x,$y)
					$path.Transform($matrix); $graphics.FillPath($brush,$path)
					$bitmap.Save($dest,[System.Drawing.Imaging.ImageFormat]::Png)
				} finally { if ($matrix) { $matrix.Dispose() }; $brush.Dispose(); $path.Dispose(); $graphics.Dispose(); $bitmap.Dispose() }
			}
			foreach ($size in @(16,20,24,30,32,36,40,44,48,60,64,72,80,96,256)) {
				Draw-Glyph $size ([System.Drawing.Color]::White) "$Prefix.targetsize-$size.png"
				Draw-Glyph $size ([System.Drawing.Color]::White) "$Prefix.targetsize-${size}_altform-unplated.png"
				Draw-Glyph $size ([System.Drawing.Color]::Black) "$Prefix.targetsize-${size}_altform-lightunplated.png"
			}
			Draw-Glyph 44 ([System.Drawing.Color]::White) "$Prefix.png"
		} finally { if ($font) { $font.Dispose() }; if ($collection) { $collection.Dispose() } }
	}
	try {
		if (!('SettingsPinGuiNativeV1' -as [type])) { Add-Type -TypeDefinition $NativeSource -IgnoreWarnings }
		if ($Operation -eq 'Load') {
			$Sync.Catalogue = @(New-PageCatalogue)
			$Sync.Result = 'Catalogue loaded.'
		} elseif ($Operation -eq 'Open') {
			Report 'Opening the selected Settings page...'
			[void][SettingsPinGuiNativeV1]::OpenPage($Entry.Id)
			$Sync.Result = 'Activation requested. Verify that the correct page opens.'
		} elseif ($Operation -eq 'Pin') {
			if ($Entry.Id -notmatch '^SettingsPage[A-Za-z0-9_]+$' -or [string]::IsNullOrWhiteSpace($Name)) { throw 'Invalid page or display name.' }
			$prefix = 'NativeSettingsGui_' + $Entry.Id
			$large = 'DefaultPinTile.png'; $wide = 'wide.DefaultPinTile.png'
			if ($Entry.Id -eq 'SettingsPageInstalledApps') { $large='Apps.png'; $wide='wide.Apps.png' }
			$images = Join-Path $env:windir 'ImmersiveControlPanel\images'
			foreach ($asset in @($large,$wide)) { if (!(Test-Path -LiteralPath (Join-Path $images $asset) -PathType Leaf)) { throw "Missing native tile asset: $asset" } }
			$iconUri = "ms-appdata:///local/SettingsTiles/$prefix.png"
			$largeUri = "ms-appx:///images/$large"; $wideUri = "ms-appx:///images/$wide"
			Report 'Checking the existing Start pin...'
			$pinned = [SettingsPinGuiNativeV1]::Run('Status',$Entry.Id,$Name,$iconUri,$largeUri,$wideUri)
			Report 'Generating adaptive icon assets...'
			New-GlyphAssets $Entry $prefix
			if (!$pinned) {
				Report 'Registering the individual Settings tile...'
				[void][SettingsPinGuiNativeV1]::Run('Register',$Entry.Id,$Name,$iconUri,$largeUri,$wideUri)
				$Sync.Registered = $true
				Report 'Pinning the tile to Start...'
				[void][SettingsPinGuiNativeV1]::Run('Pin',$Entry.Id,$Name,$iconUri,$largeUri,$wideUri)
				$Sync.PinPlaced = $true
			}
			Report 'Applying the adaptive icon...'
			[void][SettingsPinGuiNativeV1]::Run('Update',$Entry.Id,$Name,$iconUri,$largeUri,$wideUri)
			$Sync.Result = if ($pinned) { "Updated existing pin: $Name" } else { "Pinned to Start: $Name" }
		} else { throw 'Unknown operation.' }
	} catch {
		$Sync.Failure = $_.Exception.GetBaseException().Message
		if ($Sync.PinPlaced) { $Sync.Failure += ' The new pin was placed, but its icon update may not have completed. Retry Pin / update.' }
		elseif ($Sync.Registered) { $Sync.Failure += ' Tile registration succeeded, but placement was not confirmed. A registration may remain.' }
	}
}

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:sys="clr-namespace:System;assembly=mscorlib"
        Title="Settings pins" Width="980" Height="700" MinWidth="780" MinHeight="610"
        WindowStartupLocation="CenterScreen" Background="#181A1F" Foreground="#F1F3F7"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True">
  <Window.Resources>
    <SolidColorBrush x:Key="Panel" Color="#20232A"/>
    <SolidColorBrush x:Key="Edge" Color="#343943"/>
    <SolidColorBrush x:Key="Muted" Color="#A6AFBD"/>
    <SolidColorBrush x:Key="Accent" Color="#91C8FF"/>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="#F1F3F7"/>
    </Style>
    <Style x:Key="MutedText" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{StaticResource Muted}"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#303640"/>
      <Setter Property="Foreground" Value="#F1F3F7"/>
      <Setter Property="BorderBrush" Value="#454D59"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="16,10"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="MinHeight" Value="40"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Body" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="7" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Body" Property="Opacity" Value="0.88"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Body" Property="Opacity" Value="0.72"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Body" Property="BorderBrush" Value="#FFFFFF"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Body" Property="Opacity" Value="0.38"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="PrimaryButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#91C8FF"/><Setter Property="Foreground" Value="#132333"/><Setter Property="BorderBrush" Value="#91C8FF"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#181B20"/><Setter Property="Foreground" Value="#F1F3F7"/><Setter Property="CaretBrush" Value="#F1F3F7"/><Setter Property="BorderBrush" Value="#454D59"/><Setter Property="BorderThickness" Value="1"/><Setter Property="Padding" Value="12,9"/><Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="MinHeight" Value="40"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="TextBox"><Border x:Name="Frame" CornerRadius="7" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"><ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}"/></Border><ControlTemplate.Triggers><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Frame" Property="BorderBrush" Value="#91C8FF"/></Trigger><Trigger Property="IsEnabled" Value="False"><Setter TargetName="Frame" Property="Opacity" Value="0.5"/></Trigger></ControlTemplate.Triggers></ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Padding" Value="10,8"/><Setter Property="Margin" Value="3,2"/><Setter Property="Foreground" Value="#F1F3F7"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem"><Border x:Name="Row" Background="Transparent" CornerRadius="6" Padding="{TemplateBinding Padding}"><ContentPresenter/></Border><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Row" Property="Background" Value="#2A3039"/></Trigger><Trigger Property="IsSelected" Value="True"><Setter TargetName="Row" Property="Background" Value="#33485F"/></Trigger><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Row" Property="BorderBrush" Value="#91C8FF"/><Setter TargetName="Row" Property="BorderThickness" Value="1"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <!-- Shared dark scrollbar theme for the catalogue, detail panel and text fields. -->
    <Style x:Key="ScrollPageButton" TargetType="RepeatButton">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RepeatButton">
            <Border Background="{TemplateBinding Background}"/>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="ScrollThumb" TargetType="Thumb">
      <Setter Property="Background" Value="#647180"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Thumb">
            <Border Background="Transparent">
              <Border x:Name="Grip" Background="{TemplateBinding Background}" CornerRadius="4" Margin="3"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Grip" Property="Background" Value="#8B96A7"/>
              </Trigger>
              <Trigger Property="IsDragging" Value="True">
                <Setter TargetName="Grip" Property="Background" Value="{StaticResource Accent}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Grip" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Width" Value="12"/>
      <Setter Property="Height" Value="Auto"/>
      <Setter Property="MinWidth" Value="0"/>
      <Setter Property="MinHeight" Value="0"/>
      <Setter Property="Margin" Value="2,0,0,0"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Border x:Name="Rail" Background="{TemplateBinding Background}" CornerRadius="6" SnapsToDevicePixels="True">
              <Track x:Name="PART_Track" Orientation="{TemplateBinding Orientation}" IsDirectionReversed="True">
                <Track.Resources>
                  <!-- WPF uses half these values as the minimum thumb length. -->
                  <sys:Double x:Key="{x:Static SystemParameters.VerticalScrollBarButtonHeightKey}">88</sys:Double>
                  <sys:Double x:Key="{x:Static SystemParameters.HorizontalScrollBarButtonWidthKey}">88</sys:Double>
                </Track.Resources>
                <Track.DecreaseRepeatButton>
                  <RepeatButton x:Name="PageBefore" Style="{StaticResource ScrollPageButton}" Command="{x:Static ScrollBar.PageUpCommand}" CommandTarget="{Binding RelativeSource={RelativeSource TemplatedParent}}"/>
                </Track.DecreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Style="{StaticResource ScrollThumb}"/>
                </Track.Thumb>
                <Track.IncreaseRepeatButton>
                  <RepeatButton x:Name="PageAfter" Style="{StaticResource ScrollPageButton}" Command="{x:Static ScrollBar.PageDownCommand}" CommandTarget="{Binding RelativeSource={RelativeSource TemplatedParent}}"/>
                </Track.IncreaseRepeatButton>
              </Track>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="Orientation" Value="Horizontal">
                <Setter TargetName="PART_Track" Property="IsDirectionReversed" Value="False"/>
                <Setter TargetName="PageBefore" Property="Command" Value="{x:Static ScrollBar.PageLeftCommand}"/>
                <Setter TargetName="PageAfter" Property="Command" Value="{x:Static ScrollBar.PageRightCommand}"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Rail" Property="Background" Value="#2A3039"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Rail" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Width" Value="Auto"/>
          <Setter Property="Height" Value="12"/>
          <Setter Property="Margin" Value="0,2,0,0"/>
        </Trigger>
      </Style.Triggers>
    </Style>
  </Window.Resources>
  <Grid Margin="28,22,28,20">
    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <Grid Grid.Row="0" Margin="0,0,0,22">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <StackPanel><TextBlock FontSize="29" FontWeight="SemiBold" Text="Settings pins"/><TextBlock Style="{StaticResource MutedText}" Margin="0,6,0,0" Text="Pin individual Windows Settings pages directly to Start."/></StackPanel>
      <Border Grid.Column="1" Background="#252B34" CornerRadius="6" Padding="12,7" VerticalAlignment="Top"><TextBlock Text="WINDOWS 11  /  NATIVE" Foreground="#91C8FF" FontSize="11" FontWeight="SemiBold"/></Border>
    </Grid>
    <Grid Grid.Row="1">
      <Grid.ColumnDefinitions><ColumnDefinition Width="1.05*"/><ColumnDefinition Width="18"/><ColumnDefinition Width="1*"/></Grid.ColumnDefinitions>
      <Border Background="{StaticResource Panel}" BorderBrush="{StaticResource Edge}" BorderThickness="1" CornerRadius="12" Padding="15">
        <Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <StackPanel><TextBlock Text="Settings catalogue" FontSize="17" FontWeight="SemiBold"/><TextBlock x:Name="CountLabel" Text="Loading..." Style="{StaticResource MutedText}" Margin="0,4,0,13"/></StackPanel>
          <Grid Grid.Row="1" Margin="0,0,0,10"><TextBox x:Name="SearchBox" AutomationProperties.Name="Search settings pages"/><TextBlock x:Name="SearchHint" Text="Search by name or page ID" IsHitTestVisible="False" Foreground="#8B96A7" Margin="12,0" VerticalAlignment="Center"/></Grid>
          <ListBox x:Name="PageList" Grid.Row="2" Background="Transparent" BorderThickness="0" ScrollViewer.HorizontalScrollBarVisibility="Disabled" ScrollViewer.CanContentScroll="True" VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling" AutomationProperties.Name="Settings pages">
            <ListBox.ItemTemplate><DataTemplate><Grid><Grid.ColumnDefinitions><ColumnDefinition Width="34"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions><TextBlock Text="{Binding PreviewGlyph}" FontFamily="{Binding PreviewFont}" FontSize="21" VerticalAlignment="Center" HorizontalAlignment="Left"/><StackPanel Grid.Column="1"><TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/><TextBlock Text="{Binding Id}" FontSize="11" Foreground="#A6AFBD" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/></StackPanel></Grid></DataTemplate></ListBox.ItemTemplate>
          </ListBox>
        </Grid>
      </Border>
      <Border Grid.Column="2" Background="{StaticResource Panel}" BorderBrush="{StaticResource Edge}" BorderThickness="1" CornerRadius="12" Padding="20">
        <Grid><Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <StackPanel>
              <TextBlock x:Name="PageTitle" Text="Choose a Settings page" FontSize="24" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,5"/>
              <TextBlock x:Name="PageId" Style="{StaticResource MutedText}" FontSize="11"/>
              <TextBlock Text="Start icon preview" FontWeight="SemiBold" Margin="0,22,0,9"/>
              <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="10"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <Border Background="#17191D" CornerRadius="8" Padding="12,13"><StackPanel HorizontalAlignment="Center"><Border Background="#383A3E" CornerRadius="6" Width="48" Height="48"><TextBlock x:Name="DarkGlyph" HorizontalAlignment="Center" VerticalAlignment="Center" FontSize="29" Foreground="White"/></Border><TextBlock Text="Dark" Foreground="#A6AFBD" HorizontalAlignment="Center" Margin="0,9,0,0" FontSize="11"/></StackPanel></Border>
                <Border Grid.Column="2" Background="#F0F0F0" CornerRadius="8" Padding="12,13"><StackPanel HorizontalAlignment="Center"><Border Background="#E5E5E5" CornerRadius="6" Width="48" Height="48"><TextBlock x:Name="LightGlyph" HorizontalAlignment="Center" VerticalAlignment="Center" FontSize="29" Foreground="#151515"/></Border><TextBlock Text="Light" Foreground="#555B65" HorizontalAlignment="Center" Margin="0,9,0,0" FontSize="11"/></StackPanel></Border>
              </Grid>
              <TextBlock Text="Pin display name" FontWeight="SemiBold" Margin="0,18,0,7"/><TextBox x:Name="NameBox" MaxLength="128" AutomationProperties.Name="Pin display name"/>
            </StackPanel>
          </ScrollViewer>
          <StackPanel Grid.Row="1" Margin="0,16,0,0"><Button x:Name="OpenButton" Content="Open Settings page" Margin="0,0,0,8"/><Button x:Name="PinButton" Style="{StaticResource PrimaryButton}" Content="Pin / update in Start"/></StackPanel>
        </Grid>
      </Border>
    </Grid>
    <Grid Grid.Row="2" Margin="0,18,0,0">
      <StackPanel><TextBlock x:Name="StatusText" Text="Initialising..." FontWeight="SemiBold" TextWrapping="Wrap"/><TextBlock Text="Private Windows interfaces · No layout policies · Existing pins preserved by design" Style="{StaticResource MutedText}" FontSize="11" Margin="0,5,0,0"/><ProgressBar x:Name="BusyBar" Height="3" Margin="0,9,0,0" IsIndeterminate="True" Foreground="#91C8FF" Background="#303640" Visibility="Collapsed"/></StackPanel>
    </Grid>
  </Grid>
</Window>
'@
[xml]$xml = $xaml
$reader = New-Object System.Xml.XmlNodeReader $xml
try { $Window = [Windows.Markup.XamlReader]::Load($reader) } finally { $reader.Close() }
$ui = @{}
foreach ($n in @('CountLabel','SearchBox','SearchHint','PageList','PageTitle','PageId','DarkGlyph','LightGlyph','NameBox','OpenButton','PinButton','StatusText','BusyBar')) { $ui[$n] = $Window.FindName($n) }
$sync = [hashtable]::Synchronized(@{ Window=$Window; StatusControl=$ui.StatusText; Catalogue=@(); Failure=$null; Result=$null; PinPlaced=$false; Registered=$false; ProgressText=''; })
$script:job = $null
$script:catalogue = @()
$script:busy = $false
$script:initialLoadStarted = $false
$script:catalogueJob = $null
$script:catalogueReady = $false
$script:catalogueSignature = ''
$script:nextRefresh = [DateTime]::MinValue
$script:refreshInterval = [TimeSpan]::FromSeconds(60)
function Set-Enabled {
	$has = $null -ne $ui.PageList.SelectedItem
	$ui.SearchBox.IsEnabled = !$script:busy
	$ui.PageList.IsEnabled = !$script:busy
	$ui.NameBox.IsEnabled = !$script:busy -and $has
	$ui.OpenButton.IsEnabled = !$script:busy -and $has
	$ui.PinButton.IsEnabled = !$script:busy -and $has -and ![string]::IsNullOrWhiteSpace($ui.NameBox.Text)
	$ui.BusyBar.Visibility = if ($script:busy -or (!$script:catalogueReady -and $script:catalogueJob)) { 'Visible' } else { 'Collapsed' }
}
function Show-Selection {
	$item = $ui.PageList.SelectedItem
	if ($item) {
		$ui.PageTitle.Text = $item.Title; $ui.PageId.Text = $item.Id
		$ui.NameBox.Text = $item.Title
		foreach ($control in @($ui.DarkGlyph,$ui.LightGlyph)) {
			$control.FontFamily = [Windows.Media.FontFamily]::new($item.PreviewFont)
			$control.Text = $item.PreviewGlyph
		}
	} else {
		$ui.PageTitle.Text = 'Choose a Settings page'; $ui.PageId.Text = ''; $ui.NameBox.Text = ''
		$ui.DarkGlyph.Text = ''; $ui.LightGlyph.Text = ''
	}
	Set-Enabled
}
function Filter-Catalogue {
	$selected = $ui.PageList.SelectedItem
	$previousName = $ui.NameBox.Text
	$previous = if ($selected) { $selected.Id } else { 'SettingsPageInstalledApps' }
	$q = $ui.SearchBox.Text.Trim()
	$ui.SearchHint.Visibility = if ($q.Length -eq 0) { 'Visible' } else { 'Collapsed' }
	$items = @($script:catalogue | Where-Object { !$q -or $_.Title.IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or $_.Id.IndexOf($q,[StringComparison]::OrdinalIgnoreCase) -ge 0 })
	$ui.PageList.ItemsSource = $items
	$ui.CountLabel.Text = '{0} of {1} pages' -f $items.Count,$script:catalogue.Count
	$match = $items | Where-Object Id -eq $previous | Select-Object -First 1
	if ($match) { $ui.PageList.SelectedItem = $match; $ui.PageList.ScrollIntoView($match) } elseif ($items.Count) { $ui.PageList.SelectedIndex = 0 }
	Show-Selection
	if ($selected -and $ui.PageList.SelectedItem -and $ui.PageList.SelectedItem.Id -eq $selected.Id) {
		$ui.NameBox.Text = $previousName
	}
}
function Start-JobUI([string]$operation, $entry, [string]$name) {
	if ($script:busy) { return }
	$script:busy = $true; Set-Enabled
	$sync.Failure=$null; $sync.Result=$null; $sync.PinPlaced=$false; $sync.Registered=$false
	$ui.StatusText.Foreground = [Windows.Media.Brushes]::White
	$ui.StatusText.Text = 'Working...'
	$rs = $null; $ps = $null
	try {
		$rs = [runspacefactory]::CreateRunspace()
		$rs.ApartmentState = 'MTA'; $rs.ThreadOptions = 'ReuseThread'; $rs.Open()
		$ps = [powershell]::Create(); $ps.Runspace = $rs
		[void]$ps.AddScript($worker.ToString()).AddArgument($sync).AddArgument($operation).AddArgument($entry).AddArgument($name).AddArgument($nativeSource)
		$async = $ps.BeginInvoke()
		$script:job = @{ PS=$ps; Runspace=$rs; Async=$async; Operation=$operation }
	} catch {
		if ($ps) { $ps.Dispose() }; if ($rs) { $rs.Dispose() }
		$script:busy=$false; $ui.StatusText.Text=$_.Exception.Message; Set-Enabled
	}
}
function Start-CatalogueRefresh {
	if ($script:catalogueJob) { return }
	$state = [hashtable]::Synchronized(@{ Catalogue=@(); Failure=$null; Result=$null; PinPlaced=$false; Registered=$false })
	$rs = $null; $ps = $null
	try {
		$rs = [runspacefactory]::CreateRunspace()
		$rs.ApartmentState = 'MTA'; $rs.ThreadOptions = 'ReuseThread'; $rs.Open()
		$ps = [powershell]::Create(); $ps.Runspace = $rs
		[void]$ps.AddScript($worker.ToString()).AddArgument($state).AddArgument('Load').AddArgument($null).AddArgument('').AddArgument($nativeSource)
		$async = $ps.BeginInvoke()
		$script:catalogueJob = @{ PS=$ps; Runspace=$rs; Async=$async; State=$state }
		if (!$script:catalogueReady) { $ui.StatusText.Text = 'Reading Windows Settings catalogue...'; $ui.BusyBar.Visibility = 'Visible' }
	} catch {
		if ($ps) { $ps.Dispose() }; if ($rs) { $rs.Dispose() }
		$script:nextRefresh = [DateTime]::UtcNow.Add($script:refreshInterval)
		if (!$script:catalogueReady) { $ui.StatusText.Text = $_.Exception.Message; $ui.BusyBar.Visibility = 'Collapsed' }
	}
}
function Complete-CatalogueRefresh {
	if (!$script:catalogueJob -or !$script:catalogueJob.Async.IsCompleted -or $script:busy) { return }
	$j = $script:catalogueJob; $script:catalogueJob = $null
	$state = $j.State
	try {
		[void]$j.PS.EndInvoke($j.Async)
		if (!$state.Failure -and $j.PS.Streams.Error.Count) { $state.Failure = $j.PS.Streams.Error[0].ToString() }
	} catch { if (!$state.Failure) { $state.Failure = $_.Exception.GetBaseException().Message } }
	finally { $j.PS.Dispose(); $j.Runspace.Dispose() }
	$script:nextRefresh = [DateTime]::UtcNow.Add($script:refreshInterval)
	if ($state.Failure) {
		if (!$script:catalogueReady) { $ui.StatusText.Text = $state.Failure; $ui.CountLabel.Text = 'Load failed; retrying automatically'; Set-Enabled }
		$ui.CountLabel.ToolTip = 'Catalogue refresh failed: ' + $state.Failure + '. Retrying automatically.'
		return
	}
	$first = !$script:catalogueReady
	$script:catalogueReady = $true
	$ui.CountLabel.ToolTip = $null
	$items = @($state.Catalogue)
	$signature = ConvertTo-Json -InputObject $items -Depth 5 -Compress
	if ($first -or $signature -cne $script:catalogueSignature) {
		$script:catalogueSignature = $signature
		$script:catalogue = $items
		Filter-Catalogue
	}
	if ($first) { $ui.StatusText.Text = 'Catalogue loaded.'; Set-Enabled }
}
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(100)
$timer.Add_Tick({
	Complete-CatalogueRefresh
	if ($script:initialLoadStarted -and !$script:catalogueJob -and !$script:busy -and [DateTime]::UtcNow -ge $script:nextRefresh) { Start-CatalogueRefresh }
	if (!$script:job -or !$script:job.Async.IsCompleted) { return }
	$j = $script:job; $script:job = $null
	try { [void]$j.PS.EndInvoke($j.Async); if (!$sync.Failure -and $j.PS.Streams.Error.Count) { $sync.Failure = $j.PS.Streams.Error[0].ToString() } } catch { if (!$sync.Failure) { $sync.Failure = $_.Exception.GetBaseException().Message } }
	finally { $j.PS.Dispose(); $j.Runspace.Dispose() }
	$script:busy = $false
	if ($sync.Failure) { $ui.StatusText.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString('#FFB4AB'); $ui.StatusText.Text = $sync.Failure }
	else { $ui.StatusText.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString('#A8DAB5'); $ui.StatusText.Text = [string]$sync.Result }
	Set-Enabled
})
$ui.SearchBox.Add_TextChanged({ Filter-Catalogue })
$ui.PageList.Add_SelectionChanged({ Show-Selection })
$ui.NameBox.Add_TextChanged({ Set-Enabled })
$ui.OpenButton.Add_Click({ if ($ui.PageList.SelectedItem) { Start-JobUI 'Open' $ui.PageList.SelectedItem '' } })
$ui.PinButton.Add_Click({
	$item = $ui.PageList.SelectedItem; $name = $ui.NameBox.Text.Trim()
	if (!$item -or !$name) { return }
	Start-JobUI 'Pin' $item $name
})
$Window.Add_Closing({ param($sender,$e) if ($script:busy) { $e.Cancel=$true; $ui.StatusText.Text='An operation is in progress. Close after it completes.' } })
$Window.Add_ContentRendered({ if (!$script:initialLoadStarted) { $script:initialLoadStarted = $true; Start-CatalogueRefresh } })
Set-Enabled
$timer.Start()
try { [void]$Window.ShowDialog() } finally {
	$timer.Stop()
	if ($script:catalogueJob) {
		$j = $script:catalogueJob; $script:catalogueJob = $null
		try { if (!$j.Async.IsCompleted) { $j.PS.Stop() }; [void]$j.PS.EndInvoke($j.Async) } catch {} finally { $j.PS.Dispose(); $j.Runspace.Dispose() }
	}
}
