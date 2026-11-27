param(
  [string] $OutDir = (Split-Path -Parent $MyInvocation.MyCommand.Path),
  [string[]] $VsixSource = @(),
  [switch] $OnlyExtensionSettings
)

$ErrorActionPreference = 'Stop'
$VsixNamespaceUri = 'http://schemas.microsoft.com/developer/vsx-schema/2011'

function Show-Step([string] $Text) { Write-Host ('==> ' + $Text) -ForegroundColor Cyan }
function Show-Ok([string] $Text) { Write-Host ('    ' + $Text) -ForegroundColor Green }
function Show-Warning([string] $Text) { Write-Host ('  ! ' + $Text) -ForegroundColor Yellow }

function Invoke-Retry([scriptblock] $Block) {
  for ($Attempt = 0; $Attempt -lt 60; $Attempt++) {
    try { return & $Block }
    catch { if ($_.Exception.Message -match 'RPC_E_CALL_REJECTED|0x80010001|0x8001010A') { Start-Sleep -Milliseconds 700 } else { throw } }
  }
}

function Write-Utf8File([string] $Path, [string] $Text, [bool] $WithBom) {
  [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $WithBom))
}

function ConvertTo-PortableText([string] $Text) {
  if (-not $Text) { return $Text }
  $UserProfile = $env:USERPROFILE.TrimEnd('\')
  $Patterns = @(
    ([regex]::Escape($UserProfile.Replace('\', '\\')) + '(?=\\\\|"|$)'),
    ([regex]::Escape($UserProfile) + '(?=[\\/"<''\s;,]|$)'),
    ([regex]::Escape($UserProfile.Replace('\', '/')) + '(?=[/"<''\s;,]|$)')
  )
  foreach ($Pattern in $Patterns) { $Text = [regex]::Replace($Text, $Pattern, '%USERPROFILE%', 'IgnoreCase') }
  return $Text
}

function Remove-JsonProperty([string] $Text, [string] $Name) {
  $Key = [regex]::Escape('"' + $Name + '"') + '\s*:\s*(\[[^\]]*\]|"[^"]*"|true|false|-?\d+(\.\d+)?)'
  foreach ($Pattern in @(('\s*' + $Key + '\s*,'), (',\s*' + $Key), ('\s*' + $Key))) {
    $New = [regex]::Replace($Text, $Pattern, '')
    if ($New -cne $Text) { return $New }
  }
  return $Text
}

function ConvertTo-StandardScheme([string] $Text) {
  $Text = $Text.Replace('<ShortcutsScheme>Visual Studio Code Terminal</ShortcutsScheme>', '<ShortcutsScheme>Visual Studio Code</ShortcutsScheme>')
  if (-not $Text.Contains('</UserShortcuts>')) { return $Text }
  $Hungarian = '<Shortcut Command="View.Terminal" Scope="Global">Ctrl+ö</Shortcut>'
  $Zero = '<Shortcut Command="View.Terminal" Scope="Global">Ctrl+0</Shortcut>'
  if (-not $Text.Contains($Zero)) { $Text = $Text.Replace('</UserShortcuts>', $Zero + '</UserShortcuts>') }
  if (-not $Text.Contains($Hungarian)) { $Text = $Text.Replace($Zero, $Hungarian + $Zero) }
  return $Text
}

function Copy-PortableFile([string] $Source, [string] $Target, [bool] $WithBom) {
  $Text = Get-Content -LiteralPath $Source -Raw -Encoding UTF8
  $Portable = ConvertTo-PortableText $Text
  if ($Portable -ceq $Text) { Copy-Item -LiteralPath $Source -Destination $Target -Force }
  else { Write-Utf8File $Target $Portable $WithBom }
}

function Get-MachineHash {
  $Crypto = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Cryptography' -ErrorAction SilentlyContinue
  if (-not ($Crypto -and $Crypto.MachineGuid)) { return '' }
  $Temp = Join-Path $env:TEMP ('VS-Profile-Machine-{0}.tmp' -f $PID)
  Set-Content -LiteralPath $Temp -Value (([string]$Crypto.MachineGuid).Trim().ToLowerInvariant()) -Encoding Ascii -NoNewline
  try { return (Get-FileHash -LiteralPath $Temp -Algorithm SHA512).Hash.ToLowerInvariant() }
  finally { Remove-Item -LiteralPath $Temp -Force -ErrorAction SilentlyContinue }
}

function Remove-StaleFolders([string] $Folder, $Keep) {
  foreach ($Stale in @(Get-ChildItem -LiteralPath $Folder -Directory -ErrorAction SilentlyContinue | Where-Object { -not $Keep.ContainsKey($_.Name) })) {
    Remove-Item -LiteralPath $Stale.FullName -Recurse -Force
    Show-Warning ('A csomagból törölve, mert otthon már nincs meg: {0}\{1}' -f (Split-Path -Leaf $Folder), $Stale.Name)
  }
}

$VsWhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path -LiteralPath $VsWhere)) { throw 'Nem található a Visual Studio Installer (vswhere.exe).' }
$Vs = @((& $VsWhere -version '[18.0,19.0)' -latest -format json | Out-String) | ConvertFrom-Json | ForEach-Object { $_ })[0]
if (-not $Vs) { throw 'Nem található telepített Visual Studio 2026 (18.x).' }
$InstanceId = [string]$Vs.instanceId
$DataDir = Join-Path $env:LOCALAPPDATA ('Microsoft\VisualStudio\18.0_' + $InstanceId)
$DocumentsDir = [Environment]::GetFolderPath('MyDocuments')
$Session = (Get-Process -Id $PID).SessionId
$VsRoot = ([string]$Vs.installationPath).TrimEnd('\') + '\'
$VsRunning = [bool]@(Get-Process -Name devenv -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $Session -and (-not $_.Path -or $_.Path.StartsWith($VsRoot, [StringComparison]::OrdinalIgnoreCase)) }).Count
foreach ($Folder in $OutDir, (Join-Path $OutDir 'settings'), (Join-Path $OutDir 'extensions'), (Join-Path $OutDir 'snippets'), (Join-Path $OutDir 'textmate')) {
  New-Item -ItemType Directory -Force -Path $Folder | Out-Null
}
Show-Step ('Visual Studio {0} (példány: {1}) -> {2}' -f $Vs.catalog.productDisplayVersion, $InstanceId, $OutDir)

$HiveCode = @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;
public static class VsProfileHive {
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
  static extern int RegLoadAppKey(string file, out IntPtr hkey, int sam, int options, int reserved);
  public static RegistryKey Open(string file, bool write) {
    IntPtr handle; int result = RegLoadAppKey(file, out handle, write ? 0x2001F : 0x20019, 0, 0);
    if (result != 0) throw new System.ComponentModel.Win32Exception(result);
    return RegistryKey.FromHandle(new SafeRegistryHandle(handle, true));
  }
}
'@
if (-not ('VsProfileHive' -as [type])) { Add-Type $HiveCode }

$ExtensionCollections = @(
  'BetterComments', 'RainbowBraces.General', 'BookmarkStudio.General', 'GitHubActionsVS.ExtensionOptions',
  'CommentsVS.Options.General', 'VSPets.Options.General', 'MarkdownEditor2022.AdvancedOptions', 'InlineErrors',
  'ApplicationPrivateSettings\SelectionTodoHighlighter', 'ApplicationPrivateSettings\MaterialFolderIcons',
  'ApplicationPrivateSettings\InlineErrorAdornment', 'Text Editor\Global Options'
)
function Export-HiveKey($Key, [string] $Path, $List) {
  foreach ($Name in $Key.GetValueNames()) {
    if ($Name -eq 'RatingRequests') { continue }
    $Kind = $Key.GetValueKind($Name).ToString()
    $Value = $Key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
    if ($Kind -eq 'Binary') { $Value = [Convert]::ToBase64String([byte[]]$Value) }
    elseif ($Value -is [string]) { $Value = ConvertTo-PortableText $Value }
    $List.Add([ordered]@{ Key = $Path; Name = $Name; Kind = $Kind; Value = $Value })
  }
  foreach ($SubKeyName in $Key.GetSubKeyNames()) {
    $SubKey = $Key.OpenSubKey($SubKeyName)
    Export-HiveKey $SubKey ($Path + '\' + $SubKeyName) $List
    $SubKey.Close()
  }
}
$HiveFile = Join-Path $DataDir 'privateregistry.bin'
if ($VsRunning) {
  Show-Warning 'A Visual Studio 2026 fut, ezért a bővítmények saját beállításait most kihagyom (a fájl zárolva van).'
  Show-Warning 'Zárd be a VS 2026-ot, majd futtasd: Export.cmd -OnlyExtensionSettings'
} elseif (-not (Test-Path -LiteralPath $HiveFile)) {
  Show-Warning ('Nem található: ' + $HiveFile)
} else {
  Show-Step 'Bővítmények saját beállításai'
  $List = New-Object System.Collections.Generic.List[object]
  $HiveRoot = $null
  for ($Attempt = 1; -not $HiveRoot; $Attempt++) {
    try { $HiveRoot = [VsProfileHive]::Open($HiveFile, $false) }
    catch { if ($Attempt -ge 45) { throw }; Start-Sleep -Seconds 2 }
  }
  try {
    $Base = $HiveRoot.OpenSubKey('Software\Microsoft\VisualStudio\18.0_' + $InstanceId)
    foreach ($Collection in $ExtensionCollections) {
      $Key = $Base.OpenSubKey($Collection)
      if ($Key) { Export-HiveKey $Key $Collection $List; $Key.Close() }
    }
    $Base.Close()
  } finally { $HiveRoot.Close() }
  Write-Utf8File (Join-Path $OutDir 'settings\extension-settings.json') (ConvertTo-Json -InputObject $List.ToArray() -Depth 4) $false
  Show-Ok ('{0} érték -> settings\extension-settings.json' -f $List.Count)
}
if ($OnlyExtensionSettings) { Show-Step 'Kész (csak a bővítmények saját beállításai).'; return }

$Dte = $null
if ($VsRunning) { try { $Dte = [Runtime.InteropServices.Marshal]::GetActiveObject('VisualStudio.DTE.18.0') } catch { } }
if ($Dte) {
  Show-Step 'Teljes VS-beállítás exportálása (.vssettings)'
  $VsSettings = Join-Path $OutDir 'settings\VS2026-Profile.vssettings'
  Invoke-Retry { $Dte.ExecuteCommand('Tools.ImportandExportSettings', ('/export:"' + $VsSettings + '"')) } | Out-Null
  $Text = Get-Content -LiteralPath $VsSettings -Raw -Encoding UTF8
  foreach ($Bad in 'ESLintProbePath', 'AutoImportFileExcludePatterns', 'FallbackLocation', 'ClangFormatExePath', 'ToolFileSearchPaths') {
    $Text = $Text -replace ('<PropertyValue name="' + $Bad + '">0</PropertyValue>'), ''
  }
  $Text = $Text -replace '(?s)<ToolsOptionsSubCategory name="Import and Export Settings".*?</ToolsOptionsSubCategory>', ''
  $Text = (ConvertTo-PortableText $Text) -replace '<PropertyValue name="DefaultRepositoryPath">%USERPROFILE%\\source\\repos</PropertyValue>', ''
  $Text = ConvertTo-StandardScheme $Text
  Write-Utf8File $VsSettings $Text $true
  Show-Ok ('settings\VS2026-Profile.vssettings ({0} KB)' -f [math]::Round((Get-Item -LiteralPath $VsSettings).Length / 1KB))
} elseif ($VsRunning) {
  Show-Warning 'A futó VS 2026-hoz nem tudok kapcsolódni (például rendszergazdaként fut), ezért a .vssettings exportot kihagyom.'
} else {
  Show-Warning 'A VS 2026 nem fut, ezért a .vssettings exportot kihagyom (indítsd el a VS 2026-ot, és futtasd újra).'
}
foreach ($Name in 'VSCode-parity.vssettings', 'VSCode-extensions.vssettings') {
  $Path = Join-Path $DocumentsDir ('Visual Studio 18\Settings\' + $Name)
  if (Test-Path -LiteralPath $Path) { Copy-PortableFile $Path (Join-Path $OutDir ('settings\' + $Name)) $true }
}

$MachineSpecificSettings = @('environment.security.trust.locations')
$SettingsJson = Join-Path $DataDir 'settings.json'
if (Test-Path -LiteralPath $SettingsJson) {
  $Text = (ConvertTo-PortableText (Get-Content -LiteralPath $SettingsJson -Raw -Encoding UTF8)) -replace '\A/\* Visual Studio Settings File \*/\r?\n', ''
  $Trimmed = $Text
  foreach ($Name in $MachineSpecificSettings) { $Trimmed = Remove-JsonProperty $Trimmed $Name }
  try { ($Trimmed -replace '("(?:\\.|[^"\\])*")|/\*[\s\S]*?\*/|//[^\r\n]*', '$1') | ConvertFrom-Json | Out-Null; $Text = $Trimmed }
  catch { Show-Warning 'A gépfüggő beállítások kivétele után a settings.json nem lett érvényes, ezért változatlanul mentem.' }
  Write-Utf8File (Join-Path $OutDir 'settings\settings.json') $Text $false
  Show-Ok 'settings\settings.json (VS 2026 Unified Settings, a gépfüggő megbízható mappák nélkül)'
}

$ColorThemesSource = Join-Path $DataDir 'ColorThemes'
if (Test-Path -LiteralPath $ColorThemesSource) {
  $ColorThemesTarget = Join-Path $OutDir 'settings\ColorThemes'
  New-Item -ItemType Directory -Path $ColorThemesTarget -Force | Out-Null
  $ColorThemeFiles = @(Get-ChildItem -LiteralPath $ColorThemesSource -Filter '*.json' -File)
  foreach ($File in $ColorThemeFiles) { Copy-PortableFile $File.FullName (Join-Path $ColorThemesTarget $File.Name) $false }
  Show-Ok ('settings\ColorThemes ({0} fájl: a VS 2026 panelszínei)' -f $ColorThemeFiles.Count)
}

$Vs2026File = Join-Path $OutDir 'settings\VS2026-Profile.vssettings'
if (Test-Path -LiteralPath $Vs2026File) {
  $Vs2022Text = & {
    . (Join-Path $PSScriptRoot 'Install-VSProfile.ps1')
    $Unified = (Remove-JsonComments (Get-Content -LiteralPath (Join-Path $OutDir 'settings\settings.json') -Raw -Encoding UTF8)) | ConvertFrom-Json
    $Text = (Get-Content -LiteralPath $Vs2026File -Raw -Encoding UTF8) -replace '(?s)<ToolsOptionsSubCategory name="Import and Export Settings".*?</ToolsOptionsSubCategory>', ''
    Convert-VsSettingsForVs2022 $Text
  }
  Write-Utf8File (Join-Path $OutDir 'settings\VS2022-Profile.vssettings') $Vs2022Text $true
  Show-Ok 'settings\VS2022-Profile.vssettings (VS 2022-höz átalakítva, kézi importhoz)'
}

$FileSettings = @(
  @{ Base = 'LocalAppData'; Relative = 'VisualStudioDiscordRPC\settings.json' },
  @{ Base = 'LocalAppData'; Relative = 'VisualStudioDiscordRPC\secret_solutions.json' },
  @{ Base = 'LocalAppData'; Relative = 'VisualStudioDiscordRPC\custom_plugs.json' },
  @{ Base = 'LocalAppData'; Relative = 'ClaudeCodeExtension\claudecode-settings.json'; Strip = @('PromptHistory', 'WorkspaceChatTabs', 'SessionCustomTitles', 'SessionAutoTitleIds', 'SessionTitleColors', 'LastUsageJson', 'LastUsageTimestamp', 'ModelCatalogs', 'LastSeenCliVersions', 'ProjectWorkingDirectories', 'CustomWorkingDirectory', 'CustomExecutablePaths', 'ProjectAgentFinish', 'SplitterPosition') },
  @{ Base = 'AppData'; Relative = 'VSPets\pets.json' }
)
$FileCount = 0
foreach ($Item in $FileSettings) {
  $Source = Join-Path $(if ($Item.Base -eq 'AppData') { $env:APPDATA } else { $env:LOCALAPPDATA }) $Item.Relative
  if (-not (Test-Path -LiteralPath $Source)) { continue }
  $Target = Join-Path $OutDir ('settings\extension-files\{0}\{1}' -f $Item.Base, $Item.Relative)
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Target) | Out-Null
  if ($Item.Strip) {
    $Data = Get-Content -LiteralPath $Source -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($Name in $Item.Strip) { $Data.PSObject.Properties.Remove($Name) }
    Write-Utf8File $Target (ConvertTo-PortableText (ConvertTo-Json $Data -Depth 20)) $false
  } else { Copy-PortableFile $Source $Target $false }
  $FileCount++
}
Show-Ok ('{0} fájlban tárolt bővítménybeállítás -> settings\extension-files' -f $FileCount)

$Git = (Get-Command git -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $Git) { $Git = Join-Path $Vs.installationPath 'Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\Git\cmd\git.exe' }
$GitConfig = [ordered]@{}
if (Test-Path -LiteralPath $Git) {
  foreach ($Name in 'init.defaultBranch', 'fetch.prune', 'pull.rebase', 'http.sslBackend', 'core.excludesFile') {
    $Value = & $Git config --global --get $Name
    if ($Value) { $GitConfig[$Name] = ConvertTo-PortableText ([string]$Value) }
  }
}
$GitIgnore = Join-Path $env:USERPROFILE '.gitignore_global'
if (Test-Path -LiteralPath $GitIgnore) { Copy-Item -LiteralPath $GitIgnore -Destination (Join-Path $OutDir 'settings\gitignore_global') -Force }
Show-Ok ('{0} Git-beállítás (a nevet és az e-mail-címet szándékosan nem)' -f $GitConfig.Count)

Show-Step 'Snippetek és TextMate-nyelvtanok'
$SnippetRoot = Join-Path $DocumentsDir 'Visual Studio 18\Code Snippets'
$SnippetCount = 0
$SnippetLanguages = @{}
foreach ($Language in Get-ChildItem -LiteralPath $SnippetRoot -Directory -ErrorAction SilentlyContinue) {
  $Mine = Join-Path $Language.FullName 'My Code Snippets'
  $Files = @(Get-ChildItem -LiteralPath $Mine -Recurse -File -Filter '*.snippet' -ErrorAction SilentlyContinue)
  if (-not $Files.Count) { continue }
  $Target = Join-Path $OutDir ('snippets\{0}\My Code Snippets' -f $Language.Name)
  if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $Target | Out-Null
  Copy-Item -Path (Join-Path $Mine '*') -Destination $Target -Recurse -Force
  $SnippetCount += $Files.Count
  $SnippetLanguages[$Language.Name] = $true
}
if ($SnippetLanguages.Count) {
  Remove-StaleFolders (Join-Path $OutDir 'snippets') $SnippetLanguages
  Show-Ok ('{0} snippet' -f $SnippetCount)
} else {
  Show-Warning ('Nem találtam saját snippetet itt: {0} – a csomag snippetjeit változatlanul hagyom.' -f $SnippetRoot)
}
$TextMate = Join-Path $env:USERPROFILE '.vs\Extensions'
$Bundles = @(Get-ChildItem -LiteralPath $TextMate -Directory -ErrorAction SilentlyContinue | Where-Object { @(Get-ChildItem -LiteralPath $_.FullName -Recurse -File).Count })
if ($Bundles.Count) {
  $BundleNames = @{}
  foreach ($Bundle in $Bundles) {
    $Target = Join-Path $OutDir ('textmate\' + $Bundle.Name)
    if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Recurse -Force }
    Copy-Item -LiteralPath $Bundle.FullName -Destination $Target -Recurse -Force
    $BundleNames[$Bundle.Name] = $true
  }
  Remove-StaleFolders (Join-Path $OutDir 'textmate') $BundleNames
  Show-Ok ('TextMate: ' + (($Bundles | ForEach-Object { $_.Name }) -join ', '))
} else {
  Show-Warning ('Nem találtam TextMate-nyelvtant itt: {0} – a csomagban lévőket változatlanul hagyom.' -f $TextMate)
}

Show-Step 'Bővítmények'
Add-Type -AssemblyName System.IO.Compression.FileSystem
function Read-VsixInfo([string] $Path) {
  $Zip = [IO.Compression.ZipFile]::OpenRead($Path)
  try {
    $Entry = $Zip.Entries | Where-Object { $_.FullName -eq 'extension.vsixmanifest' } | Select-Object -First 1
    $Reader = New-Object IO.StreamReader($Entry.Open())
    [xml]$Xml = $Reader.ReadToEnd()
    $Reader.Close()
    $Namespaces = New-Object Xml.XmlNamespaceManager $Xml.NameTable
    $Namespaces.AddNamespace('v', $VsixNamespaceUri)
    $Identity = $Xml.SelectSingleNode('//v:Identity', $Namespaces)
    return [ordered]@{
      Id            = [string]$Identity.Id
      Version       = [string]$Identity.Version
      Targets       = @($Xml.SelectNodes('//v:InstallationTarget', $Namespaces) | ForEach-Object { [string]$_.Version } | Select-Object -Unique)
      Prerequisites = @($Xml.SelectNodes('//v:Prerequisite', $Namespaces) | ForEach-Object { [string]$_.Id })
    }
  } finally { $Zip.Dispose() }
}
function ConvertTo-SafeVersion([string] $Text) { try { return [version]$Text } catch { return [version]'0.0' } }

$MainVsix = @{}
$LegacyVsix = @{}
foreach ($Folder in @($VsixSource) + (Join-Path $OutDir 'extensions')) {
  foreach ($File in Get-ChildItem -LiteralPath $Folder -Filter '*.vsix' -File -ErrorAction SilentlyContinue) {
    try { $Info = Read-VsixInfo $File.FullName } catch { continue }
    $Info.Path = $File.FullName
    if (-not $MainVsix.ContainsKey($Info.Id) -or (ConvertTo-SafeVersion $MainVsix[$Info.Id].Version) -lt (ConvertTo-SafeVersion $Info.Version)) { $MainVsix[$Info.Id] = $Info }
  }
}
foreach ($File in Get-ChildItem -LiteralPath (Join-Path $OutDir 'extensions\legacy') -Filter '*.vsix' -File -ErrorAction SilentlyContinue) {
  try { $Info = Read-VsixInfo $File.FullName } catch { continue }
  $Info.Vsix = 'extensions\legacy\' + $File.Name
  if (-not $LegacyVsix.ContainsKey($Info.Id)) { $LegacyVsix[$Info.Id] = @() }
  $LegacyVsix[$Info.Id] += $Info
}

$Extensions = New-Object System.Collections.Generic.List[object]
$MissingVsix = New-Object System.Collections.Generic.List[string]
foreach ($ManifestFile in Get-ChildItem -LiteralPath (Join-Path $DataDir 'Extensions') -Recurse -Depth 1 -Filter 'extension.vsixmanifest' -ErrorAction SilentlyContinue) {
  [xml]$Xml = Get-Content -LiteralPath $ManifestFile.FullName -Raw
  $Namespaces = New-Object Xml.XmlNamespaceManager $Xml.NameTable
  $Namespaces.AddNamespace('v', $VsixNamespaceUri)
  $Identity = $Xml.SelectSingleNode('//v:Identity', $Namespaces)
  $Id = [string]$Identity.Id
  $Name = $Xml.SelectSingleNode('//v:DisplayName', $Namespaces).InnerText
  $Entry = [ordered]@{ Name = $Name; Id = $Id; Version = [string]$Identity.Version; Marketplace = $null; Packages = @() }
  if ($MainVsix.ContainsKey($Id)) {
    $Info = $MainVsix[$Id]
    $FileName = Split-Path -Leaf $Info.Path
    $Target = Join-Path (Join-Path $OutDir 'extensions') $FileName
    if ($Info.Path -ne $Target) { Copy-Item -LiteralPath $Info.Path -Destination $Target -Force }
    if ($FileName -match '^([^.]+)\.(.+)\.vsix$') { $Entry.Marketplace = '{0}.{1}' -f $Matches[1], $Matches[2] }
    $Entry.Packages += [ordered]@{ Vsix = 'extensions\' + $FileName; Version = $Info.Version; Targets = $Info.Targets; Prerequisites = $Info.Prerequisites }
    if ((ConvertTo-SafeVersion $Info.Version) -lt (ConvertTo-SafeVersion $Entry.Version)) {
      Show-Warning ('A csomagban régebbi VSIX van ehhez: {0} ({1}, telepítve: {2}) – a Marketplace-ről letöltheted az újat.' -f $Name, $Info.Version, $Entry.Version)
    }
  } else { $MissingVsix.Add($Name) }
  if ($LegacyVsix.ContainsKey($Id)) {
    foreach ($Info in $LegacyVsix[$Id]) { $Entry.Packages += [ordered]@{ Vsix = $Info.Vsix; Version = $Info.Version; Targets = $Info.Targets; Prerequisites = $Info.Prerequisites } }
  }
  $Extensions.Add($Entry)
}
Show-Ok ('{0} telepített bővítmény, ebből {1} VSIX a csomagban' -f $Extensions.Count, ($Extensions.Count - $MissingVsix.Count))
foreach ($Name in $MissingVsix) { Show-Warning ('Nincs VSIX ehhez: {0} (töltsd le a Marketplace-ről a csomag extensions mappájába)' -f $Name) }

$StateFile = Join-Path $env:ProgramData ('Microsoft\VisualStudio\Packages\_Instances\{0}\state.json' -f $InstanceId)
$Components = @()
if (Test-Path -LiteralPath $StateFile) {
  $Components = @((Get-Content -LiteralPath $StateFile -Raw -Encoding UTF8 | ConvertFrom-Json).selectedPackages | Where-Object { $_.id -notlike 'Microsoft.VisualStudio.Product.*' } | ForEach-Object { $_.id })
}
$VsConfig = [ordered]@{
  version    = '1.0'
  components = $Components
  extensions = @($Extensions | Where-Object { $_.Marketplace } | ForEach-Object { 'https://marketplace.visualstudio.com/items?itemName=' + $_.Marketplace })
}
Write-Utf8File (Join-Path $OutDir 'VS2026-Profile.vsconfig') (ConvertTo-Json -InputObject $VsConfig -Depth 4) $false
Show-Ok ('VS2026-Profile.vsconfig ({0} komponens, {1} bővítmény)' -f $Components.Count, $VsConfig.extensions.Count)

$Meta = [ordered]@{
  ExportedAt      = (Get-Date).ToString('yyyy-MM-dd HH:mm')
  VisualStudio    = [string]$Vs.catalog.productDisplayVersion
  InstanceId      = $InstanceId
  SourceMachineHash = Get-MachineHash
  GitConfig       = $GitConfig
  ExtensionSettingsKeys = $ExtensionCollections
  Extensions      = $Extensions.ToArray()
}
Write-Utf8File (Join-Path $OutDir 'profile.json') (ConvertTo-Json -InputObject $Meta -Depth 6) $false
Show-Step 'Export kész.'
