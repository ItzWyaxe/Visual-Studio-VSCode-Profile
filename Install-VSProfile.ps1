[CmdletBinding()]
param(
  [ValidateSet('All', '2026', '2022')]
  [string] $Version = 'All',
  [switch] $DryRun,
  [switch] $SkipExtensions,
  [switch] $OnlySettings,
  [switch] $NoLaunch
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Script:Skipped = @()
$Script:FailedWrites = 0
$Script:ErrorCount = 0
$Script:HiveCache = @{}
$Script:IsSourceMachine = $false
$VsixNamespace = @{ v = 'http://schemas.microsoft.com/developer/vsx-schema/2011' }
$TerminalSchemeName = 'Visual Studio Code Terminal'

function Show-Step([string] $Text) { Write-Host ('==> ' + $Text) -ForegroundColor Cyan }
function Show-Title([string] $Text) { Write-Host ''; Write-Host ('=== ' + $Text + ' ===') -ForegroundColor White }
function Show-Ok([string] $Text) { Write-Host ('    ' + $Text) -ForegroundColor Green }
function Show-Note([string] $Text) { Write-Host ('    ' + $Text) -ForegroundColor Gray }
function Show-Warning([string] $Text) { Write-Host ('  ! ' + $Text) -ForegroundColor Yellow }

function Invoke-Change([string] $ChangeDescription, [scriptblock] $ChangeAction) {
  if ($DryRun) { Write-Host ('    [próba] ' + $ChangeDescription) -ForegroundColor DarkGray } else { & $ChangeAction }
}

function Invoke-NativeCommand([string] $FilePath, [string[]] $ArgumentList) {
  $OldPreference = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { & $FilePath @ArgumentList 2>&1 | ForEach-Object { [string]$_ } }
  finally { $ErrorActionPreference = $OldPreference }
}

function ConvertTo-NativeArgument([string] $Text) {
  if ($Text -and $Text -notmatch '[\s"]') { return $Text }
  return '"' + (($Text -replace '(\\*)"', '$1$1\"') -replace '(\\+)\z', '$1$1') + '"'
}

function Invoke-NativeCommandLine([string] $FilePath, [string[]] $ArgumentList) {
  $OldPreference = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $env:VSProfileCommandLine = ($ArgumentList | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' '
  try {
    & $FilePath 2>&1 --% %VSProfileCommandLine% | ForEach-Object { [string]$_ }
  } finally {
    $ErrorActionPreference = $OldPreference
    $env:VSProfileCommandLine = $null
  }
}

function Remove-JsonComments([string] $Text) {
  return ($Text -replace '("(?:\\.|[^"\\])*")|/\*[\s\S]*?\*/|//[^\r\n]*', '$1')
}

function Read-JsonFile([string] $Path) {
  return ((Remove-JsonComments (Get-Content -LiteralPath $Path -Raw -Encoding UTF8)) | ConvertFrom-Json)
}

function ConvertTo-AsciiJson([string] $Text) {
  $Parts = foreach ($Char in $Text.ToCharArray()) {
    $Code = [int]$Char
    if ($Code -gt 126) { '\u{0:x4}' -f $Code } else { [string]$Char }
  }
  return ($Parts -join '')
}

function ConvertTo-SafeVersion([string] $Text) {
  try { return [version]$Text } catch { return [version]'0.0' }
}

function Test-VersionRange([version] $VsVersion, [string] $Range) {
  if ($Range -notmatch '^\s*([\[\(])\s*([\d.]*)\s*(?:,\s*([\d.]*))?\s*([\]\)])\s*$') { return $true }
  $Open = $Matches[1]; $Low = $Matches[2]; $High = $Matches[3]; $Close = $Matches[4]
  if ($Low -and -not $Low.Contains('.')) { $Low += '.0' }
  if ($High -and -not $High.Contains('.')) { $High += '.0' }
  if ($Low) {
    $LowVersion = [version]$Low
    if ($Open -eq '[' -and $VsVersion -lt $LowVersion) { return $false }
    if ($Open -eq '(' -and $VsVersion -le $LowVersion) { return $false }
  }
  if ($High) {
    $HighVersion = [version]$High
    if ($Close -eq ')' -and $VsVersion -ge $HighVersion) { return $false }
    if ($Close -eq ']' -and $VsVersion -gt $HighVersion) { return $false }
  }
  return $true
}

function Get-UnifiedValue($Unified, [string] $Name) {
  if (-not $Unified) { return $null }
  $Property = $Unified.PSObject.Properties[$Name]
  if ($Property) { return $Property.Value }
  return $null
}

function Convert-ProfilePaths([string] $Text, [bool] $JsonEscaped, [bool] $XmlEscaped = $false) {
  $Current = if ($JsonEscaped) { $env:USERPROFILE.Replace('\', '\\') } else { $env:USERPROFILE }
  if ($XmlEscaped) { $Current = $Current.Replace('&', '&amp;') }
  $Text = $Text -replace '%USERPROFILE%', $Current.Replace('$', '$$')
  $Source = [string]$Meta.SourceUserProfile
  if (-not $Source -or $Source -eq $env:USERPROFILE) { return $Text }
  if ($JsonEscaped) { return ($Text -replace [regex]::Escape($Source.Replace('\', '\\')), $Current.Replace('$', '$$')) }
  return ($Text -replace [regex]::Escape($Source), $Current.Replace('$', '$$'))
}

function Convert-VsSettingsPaths([string] $Text) {
  $JsonPath = $env:USERPROFILE.Replace('\', '\\').Replace('&', '&amp;').Replace('$', '$$')
  $Text = $Text -replace '(?<=>[\[{][^<]*)%USERPROFILE%', $JsonPath
  return (Convert-ProfilePaths $Text $false $true)
}

function Get-DefaultKeyboardLayout {
  $Preload = Get-ItemProperty -LiteralPath 'HKCU:\Keyboard Layout\Preload' -ErrorAction SilentlyContinue
  $Substitutes = Get-ItemProperty -LiteralPath 'HKCU:\Keyboard Layout\Substitutes' -ErrorAction SilentlyContinue
  $Layouts = @()
  if ($Preload) {
    foreach ($Property in @($Preload.PSObject.Properties | Where-Object { $_.Name -match '^\d+$' -and $_.Value } | Sort-Object { [int]$_.Name })) {
      $Layout = [string]$Property.Value
      if ($Substitutes) {
        $Substitute = @($Substitutes.PSObject.Properties | Where-Object { $_.Name -eq $Layout -and $_.Value })
        if ($Substitute.Count) { $Layout = [string]$Substitute[0].Value }
      }
      $Layouts += $Layout.ToUpperInvariant()
    }
  }
  $International = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\International\User Profile' -ErrorAction SilentlyContinue
  if ($International -and ([string]$International.InputMethodOverride) -match '^[0-9A-Fa-f]{4}:([0-9A-Fa-f]{8})$') {
    $Override = $Matches[1].ToUpperInvariant()
    if ($Layouts -contains $Override) { return $Override }
  }
  if ($Layouts.Count) { return $Layouts[0] }
  return ''
}

function Convert-ShortcutsForLayout([string] $Text) {
  $Layout = Get-DefaultKeyboardLayout
  $Language = if ($Layout.Length -ge 4) { $Layout.Substring($Layout.Length - 4) } else { '' }
  if (-not $Language -or @('040E', '0407', '0C07', '0807', '1007', '1407') -contains $Language) { return $Text }
  if ($Language -eq '0409') {
    Show-Note 'Amerikai (US) billentyűzetkiosztás: a terminált itt a Ctrl+` és a Ctrl+0 nyitja meg (a Ctrl+ö helyett).'
    return $Text.Replace('>Ctrl+ö</Shortcut>', '>Ctrl+`</Shortcut>')
  }
  Show-Note ('A gép billentyűzetkiosztásán ({0}) nincs „ö” billentyű: a terminált itt a Ctrl+0 nyitja meg.' -f $Layout)
  return $Text.Replace('<Shortcut Command="View.Terminal" Scope="Global">Ctrl+ö</Shortcut>', '')
}

function Read-ByteFile([string] $Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  return ,([byte[]](Get-Content -LiteralPath $Path -Encoding Byte -ReadCount 0))
}

function Test-SameBytes($Left, $Right) {
  if ($null -eq $Left -or $null -eq $Right -or $Left.Length -ne $Right.Length) { return $false }
  for ($Index = 0; $Index -lt $Left.Length; $Index++) { if ($Left[$Index] -ne $Right[$Index]) { return $false } }
  return $true
}

function New-TerminalSchemeBytes($Instance) {
  $Bytes = Read-ByteFile (Join-Path (Split-Path -Parent $Instance.DevEnv) 'Visual Studio Code.vsk')
  if ($null -eq $Bytes -or $Bytes.Length -lt 12 -or $Bytes[0] -ne 0x12 -or $Bytes[1] -ne 0x06 -or $Bytes[2] -ne 0x07 -or $Bytes[3] -ne 0x20) { return $null }
  $Count = $Bytes[8] + 256 * $Bytes[9] + 65536 * $Bytes[10] + 16777216 * $Bytes[11]
  if ($Bytes.Length -ne 12 + 61 * $Count) { return $null }
  $Console = ([guid]'1e8a55f6-c18d-407f-91c8-94b02ae1ced6').ToByteArray()
  $Terminal = ([guid]'aacf025c-9916-4fbb-9b72-fa9f639f253f').ToByteArray()
  $Patched = 0
  for ($Record = 0; $Record -lt $Count; $Record++) {
    $Offset = 12 + 61 * $Record
    if ($Bytes[$Offset + 16] -ne 0 -or $Bytes[$Offset + 17] -ne 1 -or $Bytes[$Offset + 18] -ne 0 -or $Bytes[$Offset + 19] -ne 0) { continue }
    if ($Bytes[$Offset + 52] -ne 0xC0 -or $Bytes[$Offset + 53] -ne 0x04 -or $Bytes[$Offset + 54] -ne 0 -or $Bytes[$Offset + 55] -ne 0) { continue }
    $Same = $true
    for ($Index = 0; $Index -lt 16; $Index++) { if ($Bytes[$Offset + $Index] -ne $Console[$Index]) { $Same = $false; break } }
    if (-not $Same) { continue }
    for ($Index = 0; $Index -lt 16; $Index++) { $Bytes[$Offset + $Index] = $Terminal[$Index] }
    $Patched++
  }
  if ($Patched -ne 1) { return $null }
  return ,$Bytes
}

function Install-TerminalSchemes($Instances) {
  if (-not $Script:IsSourceMachine) { return }
  Show-Step 'Saját billentyűséma (hogy a terminál Ctrl+Ö-je más kiosztással indított VS-ben se vesszen el)'
  $Pending = @()
  foreach ($Instance in $Instances) {
    $Bytes = New-TerminalSchemeBytes $Instance
    if ($null -eq $Bytes) { Show-Warning ('{0}: a VS Code-billentyűséma nem a várt formátumú, ezért marad a szöveges Ctrl+Ö.' -f $Instance.Label); continue }
    $Target = Join-Path (Split-Path -Parent $Instance.DevEnv) ($TerminalSchemeName + '.vsk')
    if (Test-SameBytes (Read-ByteFile $Target) $Bytes) { $Instance.TerminalScheme = $true; Show-Ok ('{0}: megvan ({1})' -f $Instance.Label, $Target); continue }
    $Pending += @{ Instance = $Instance; Bytes = $Bytes; Target = $Target; Temp = (Join-Path $env:TEMP ('VS-Profile-Scheme-{0}.vsk' -f $Instance.InstanceId)) }
  }
  if (-not $Pending.Count) { return }
  Invoke-Change ('rendszergazdai engedéllyel (UAC) bemásolom: ' + (($Pending | ForEach-Object { $_.Target }) -join ', ')) {
    foreach ($Item in $Pending) { Set-Content -LiteralPath $Item.Temp -Value $Item.Bytes -Encoding Byte }
    $Commands = @($Pending | ForEach-Object { 'Copy-Item -LiteralPath ''{0}'' -Destination ''{1}'' -Force' -f $_.Temp.Replace('''', ''''''), $_.Target.Replace('''', '''''') }) -join '; '
    Show-Note 'A Windows most rendszergazdai engedélyt kér (UAC). Ha nemet mondasz, a terminálnál marad a szöveges Ctrl+Ö.'
    try { Start-Process -FilePath 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "' + $Commands + '"') -Verb RunAs -Wait -WindowStyle Hidden }
    catch { Show-Warning ('Nem kaptam rendszergazdai engedélyt: ' + $_.Exception.Message) }
    foreach ($Item in $Pending) {
      if (Test-SameBytes (Read-ByteFile $Item.Target) $Item.Bytes) { $Item.Instance.TerminalScheme = $true; Show-Ok ('{0}: telepítve ({1})' -f $Item.Instance.Label, $Item.Target) }
      else { Show-Warning ('{0}: a saját billentyűséma nem került fel, ezért marad a szöveges Ctrl+Ö.' -f $Item.Instance.Label) }
      Remove-Item -LiteralPath $Item.Temp -Force -ErrorAction SilentlyContinue
    }
  }
}

function Convert-KeyboardScheme($Instance, [string] $Text) {
  $StandardScheme = '<ShortcutsScheme>Visual Studio Code</ShortcutsScheme>'
  if (-not ($Instance.TerminalScheme -and $Text.Contains($StandardScheme))) { return (Convert-ShortcutsForLayout $Text) }
  Show-Note ('Billentyűséma: {0} – a terminált a Ctrl+Ö (US kiosztáson Ctrl+`) és a Ctrl+0 nyitja meg, a kiosztástól függetlenül.' -f $TerminalSchemeName)
  return $Text.Replace($StandardScheme, ('<ShortcutsScheme>' + $TerminalSchemeName + '</ShortcutsScheme>')).Replace('<Shortcut Command="View.Terminal" Scope="Global">Ctrl+ö</Shortcut>', '')
}

function Get-MachineId {
  $Crypto = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Cryptography' -ErrorAction SilentlyContinue
  if ($Crypto -and $Crypto.MachineGuid) { return [string]$Crypto.MachineGuid }
  return ''
}

function Get-MachineHash {
  $Id = Get-MachineId
  if (-not $Id) { return '' }
  $Temp = Join-Path $env:TEMP ('VS-Profile-Machine-{0}.tmp' -f $PID)
  Set-Content -LiteralPath $Temp -Value ($Id.Trim().ToLowerInvariant()) -Encoding Ascii -NoNewline
  try {
    foreach ($Line in (Invoke-NativeCommand 'certutil.exe' @('-hashfile', $Temp, 'SHA512'))) {
      $Hex = $Line.Replace(' ', '').ToLowerInvariant()
      if ($Hex -match '^[0-9a-f]{128}$') { return $Hex }
    }
    return ''
  } finally { Remove-Item -LiteralPath $Temp -Force -ErrorAction SilentlyContinue }
}

function Test-SourceMachine {
  if ($Meta.SourceMachineHash) { return ((Get-MachineHash) -eq [string]$Meta.SourceMachineHash) }
  if ($Meta.SourceMachineId) { return ((Get-MachineId) -eq [string]$Meta.SourceMachineId) }
  return $false
}

function Clear-InstallLeftovers($Instances, [string] $LogFile) {
  $Removed = 0
  foreach ($Instance in $Instances) {
    foreach ($Name in 'privateregistry.bin', 'settings.json') {
      $Pattern = $Name + '.bak-*'
      foreach ($File in @(Get-ChildItem -LiteralPath $Instance.DataDir -Filter $Pattern -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $Pattern })) {
        Remove-Item -LiteralPath $File.FullName -Force -ErrorAction SilentlyContinue
        $Removed++
      }
    }
  }
  $KeepName = Split-Path -Leaf $LogFile
  foreach ($File in @(Get-ChildItem -LiteralPath $env:TEMP -Filter 'VS-profil*' -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -ne $KeepName -and ($_.Name -like 'VS-Profile-*.log' -or $_.Name -like 'VS-Profile-Import-*.vssettings' -or
          $_.Name -like 'VS-profil-*.log' -or $_.Name -like 'VS-profil-import-*.vssettings') })) {
    Remove-Item -LiteralPath $File.FullName -Force -ErrorAction SilentlyContinue
    $Removed++
  }
  Show-Ok ('Sikeres telepítés: {0} biztonsági mentés és régi napló törölve, csak ez a napló maradt meg: {1}' -f $Removed, $LogFile)
}

function Get-OwnDevEnv {
  $Session = (Get-Process -Id $PID).SessionId
  return @(Get-Process -Name devenv -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $Session })
}

function Wait-VsClosed([string] $Reason) {
  while (@(Get-OwnDevEnv).Count) {
    if ($DryRun) { Show-Warning 'A Visual Studio fut – próba módban ez nem gond.'; return }
    Read-Host ('  A Visual Studio fut. {0} Zárd be (mentsd a munkádat), majd nyomj Entert' -f $Reason) | Out-Null
  }
}

function Wait-AllVsExited {
  while (@(Get-OwnDevEnv).Count) { Start-Sleep -Seconds 2 }
}

function Backup-HiveFile([string] $HiveFile) {
  $Backup = '{0}.bak-{1}' -f $HiveFile, (Get-Date -Format 'yyyyMMddHHmmss')
  for ($Attempt = 1; $Attempt -le 45; $Attempt++) {
    try {
      Copy-Item -LiteralPath $HiveFile -Destination $Backup -ErrorAction Stop
      return $Backup
    } catch {
      if ($Attempt -eq 1) { Show-Note 'A VS háttérfolyamatai még használják a beállításfájlt – megvárom, amíg elengedik…' }
      Start-Sleep -Seconds 2
    }
  }
  return $null
}

function Remove-OldBackups([string] $FilePath, [int] $Keep = 2) {
  $Folder = Split-Path -Parent $FilePath
  $Pattern = (Split-Path -Leaf $FilePath) + '.bak-*'
  $Old = @(Get-ChildItem -LiteralPath $Folder -Filter $Pattern -File -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -like $Pattern } | Sort-Object Name -Descending | Select-Object -Skip $Keep)
  foreach ($File in $Old) { Remove-Item -LiteralPath $File.FullName -Force -ErrorAction SilentlyContinue }
  if ($Old.Count) { Show-Note ('{0} régebbi mentés törölve, a legutóbbi {1} megmaradt ({2}).' -f $Old.Count, $Keep, $Pattern) }
}

function Backup-SettingsFiles($Instance, [string] $BackupNote) {
  $HiveFile = Join-Path $Instance.DataDir 'privateregistry.bin'
  $JsonFile = Join-Path $Instance.DataDir 'settings.json'
  if (-not (Test-Path -LiteralPath $HiveFile)) { return }
  Invoke-Change ('biztonsági mentés a módosítások előtt: {0}.bak-... ({1})' -f $HiveFile, $BackupNote) {
    $HiveBackup = Backup-HiveFile $HiveFile
    if ($HiveBackup) {
      Show-Note ('Biztonsági mentés: ' + $HiveBackup)
      Remove-OldBackups $HiveFile
    }
    else { Show-Warning 'A beállításfájlról nem sikerült biztonsági mentést készíteni (még használja egy VS-folyamat) – folytatom.' }
    if (Test-Path -LiteralPath $JsonFile) {
      $JsonBackup = '{0}.bak-{1}' -f $JsonFile, (Get-Date -Format 'yyyyMMddHHmmss')
      Copy-Item -LiteralPath $JsonFile -Destination $JsonBackup
      Show-Note ('Biztonsági mentés: ' + $JsonBackup)
      Remove-OldBackups $JsonFile
    }
  }
}

function Get-VsInstances {
  $VsWhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (-not (Test-Path -LiteralPath $VsWhere)) { return @() }
  $Json = (& $VsWhere -all -prerelease -format json | Out-String)
  $Items = @(($Json | ConvertFrom-Json) | ForEach-Object { $_ } | Where-Object { $_ -and $_.installationVersion })
  $Result = @()
  foreach ($Item in $Items) {
    $InstanceVersion = ConvertTo-SafeVersion $Item.installationVersion
    $Major = $InstanceVersion.Major
    if ($Major -ne 17 -and $Major -ne 18) { continue }
    if ($Version -eq '2026' -and $Major -ne 18) { continue }
    if ($Version -eq '2022' -and $Major -ne 17) { continue }
    $Ide = Join-Path $Item.installationPath 'Common7\IDE'
    if (-not (Test-Path -LiteralPath (Join-Path $Ide 'devenv.exe'))) { continue }
    $Result += @{
      Name           = [string]$Item.displayName
      Version        = $InstanceVersion
      Major          = $Major
      DisplayVersion = [string]$Item.catalog.productDisplayVersion
      InstanceId     = [string]$Item.instanceId
      Path           = [string]$Item.installationPath
      DevEnv         = Join-Path $Ide 'devenv.exe'
      VsRegEdit      = Join-Path $Ide 'vsregedit.exe'
      VsixInstaller  = Join-Path $Ide 'VSIXInstaller.exe'
      DataDir        = Join-Path $env:LOCALAPPDATA ('Microsoft\VisualStudio\{0}.0_{1}' -f $Major, $Item.instanceId)
      DocsDir        = Join-Path $DocumentsDir $(if ($Major -eq 18) { 'Visual Studio 18' } else { 'Visual Studio 2022' })
      Label          = $(if ($Major -eq 18) { 'VS 2026' } else { 'VS 2022' })
    }
  }
  return @($Result | Sort-Object { $_.Version } -Descending)
}

function Get-InstalledComponents($Instance) {
  $Components = @{}
  $State = Join-Path $env:ProgramData ('Microsoft\VisualStudio\Packages\_Instances\{0}\state.json' -f $Instance.InstanceId)
  if (-not (Test-Path -LiteralPath $State)) { return $Components }
  try {
    foreach ($Package in (Get-Content -LiteralPath $State -Raw -Encoding UTF8 | ConvertFrom-Json).selectedPackages) { $Components[[string]$Package.id] = $true }
  } catch { Show-Warning ('A telepítési adatok nem olvashatók: ' + $_.Exception.Message) }
  return $Components
}

function Test-Components($Instance, $Components) {
  Show-Step 'VS-komponensek'
  $ConfigPath = Join-Path $Root 'VS2026-Profile.vsconfig'
  if (-not $Components.Count) { Show-Warning 'A telepített komponensek listája nem olvasható – ezt a lépést kihagyom.'; return }
  if (-not (Test-Path -LiteralPath $ConfigPath)) { return }
  $Wanted = @((Read-JsonFile $ConfigPath).components | ForEach-Object { $_ } | Where-Object { $_ })
  $Missing = @($Wanted | Where-Object { -not $Components.ContainsKey($_) })
  if (-not $Missing.Count) { Show-Ok 'Minden komponens megvan.'; return }
  $WorkloadNames = @{
    'ManagedDesktop' = '.NET asztali fejlesztés'; 'NetWeb' = 'ASP.NET és webfejlesztés'; 'Python' = 'Python-fejlesztés'
    'Data' = 'Adattárolás és -feldolgozás'; 'NativeDesktop' = 'C++ asztali fejlesztés'; 'Node' = 'Node.js-fejlesztés'
    'CoreEditor' = 'Alapszerkesztő'; 'Azure' = 'Azure-fejlesztés'; 'NetCrossPlat' = '.NET MAUI'
  }
  $Workloads = @($Missing | Where-Object { $_ -like 'Microsoft.VisualStudio.Workload.*' } | ForEach-Object {
      $Short = $_ -replace '^Microsoft\.VisualStudio\.Workload\.', ''
      if ($WorkloadNames.ContainsKey($Short)) { $WorkloadNames[$Short] } else { $Short } })
  $Others = $Missing.Count - $Workloads.Count
  if ($Workloads.Count) { Show-Warning ('Hiányzó munkaterhelés: ' + ($Workloads -join ', ')) }
  if ($Others) { Show-Warning ('Hiányzik {0} további komponens a profil gépéhez képest (a VS 2022-ben ezek egy része nem is létezik).' -f $Others) }
  Show-Note 'Ezekhez rendszergazda kell, a telepítő nem telepíti őket. Ami nélkülük nem megy, azt a bővítményeknél kiírom.'
  Show-Note 'Otthon: Visual Studio Installer > More > Import configuration > VS2026-Profile.vsconfig'
}

function Get-InstalledExtensions($Instance) {
  $Installed = @{}
  $Folder = Join-Path $Instance.DataDir 'Extensions'
  if (-not (Test-Path -LiteralPath $Folder)) { return $Installed }
  foreach ($Manifest in Get-ChildItem -LiteralPath $Folder -Recurse -Depth 2 -Filter 'extension.vsixmanifest' -ErrorAction SilentlyContinue) {
    $Node = Select-Xml -LiteralPath $Manifest.FullName -XPath '//v:Identity' -Namespace $VsixNamespace | Select-Object -First 1
    if (-not $Node) { continue }
    $Id = [string]$Node.Node.Id
    $FoundVersion = ConvertTo-SafeVersion $Node.Node.Version
    if (-not $Installed.ContainsKey($Id) -or $Installed[$Id] -lt $FoundVersion) { $Installed[$Id] = $FoundVersion }
  }
  return $Installed
}

function Get-InstalledExtensionNames($Instance) {
  $Names = @{}
  $Folder = Join-Path $Instance.DataDir 'Extensions'
  if (-not (Test-Path -LiteralPath $Folder)) { return $Names }
  foreach ($Manifest in Get-ChildItem -LiteralPath $Folder -Recurse -Depth 2 -Filter 'extension.vsixmanifest' -ErrorAction SilentlyContinue) {
    $Identity = Select-Xml -LiteralPath $Manifest.FullName -XPath '//v:Identity' -Namespace $VsixNamespace | Select-Object -First 1
    if (-not $Identity) { continue }
    $Display = Select-Xml -LiteralPath $Manifest.FullName -XPath '//v:DisplayName' -Namespace $VsixNamespace | Select-Object -First 1
    $Names[[string]$Identity.Node.Id] = $(if ($Display) { [string]$Display.Node.InnerText } else { [string]$Identity.Node.Id })
  }
  return $Names
}

function Test-ExtensionEnabled($Instance, [string] $Id) {
  $Enabled = Get-HiveValues $Instance 'ExtensionManager\EnabledExtensions'
  return [bool]@($Enabled.Keys | Where-Object { $_ -like ($Id + ',*') }).Count
}

function Remove-ExtraExtensions($Instance) {
  $Wanted = @{}
  foreach ($Entry in @($Meta.Extensions | ForEach-Object { $_ } | Where-Object { $_ })) { $Wanted[[string]$Entry.Id] = $true }
  $Installed = Get-InstalledExtensionNames $Instance
  $Extra = @($Installed.Keys | Where-Object { -not $Wanted.ContainsKey($_) } | Sort-Object { $Installed[$_] })
  if (-not $Extra.Count) { return }
  Show-Step 'Régi, profilon kívüli bővítmények'
  if ($Script:IsSourceMachine) {
    foreach ($Id in $Extra) { Show-Warning ('nincs a profilban, de itthon nem törlöm: {0} – exportáld (Export.cmd), vagy töröld kézzel' -f $Installed[$Id]) }
    return
  }
  foreach ($Id in $Extra) {
    $Name = $Installed[$Id]
    Invoke-Change ('eltávolítás: ' + $Name) {
      $Process = Start-Process -FilePath $Instance.VsixInstaller -ArgumentList @('/quiet', ('/instanceIds:' + $Instance.InstanceId), ('/uninstall:' + $Id)) -Wait -PassThru
      if ($Process.ExitCode -eq 0) { Show-Ok ('eltávolítva: ' + $Name) }
      else {
        $Script:ErrorCount++
        $Script:Skipped += ('{0}: {1} – nem sikerült eltávolítani (VSIXInstaller hibakód {2})' -f $Instance.Label, $Name, $Process.ExitCode)
        Show-Warning ('nem sikerült eltávolítani: {0} (VSIXInstaller hibakód {1})' -f $Name, $Process.ExitCode)
      }
    }
  }
}

function Get-ExtensionPackages($Entry) {
  $Packages = @($Entry.Packages | ForEach-Object { $_ } | Where-Object { $_ })
  if ($Packages.Count) { return $Packages }
  if (-not $Entry.Vsix) { return @() }
  $Package = New-Object PSObject
  Add-Member -InputObject $Package -NotePropertyName 'Vsix' -NotePropertyValue $Entry.Vsix
  Add-Member -InputObject $Package -NotePropertyName 'Version' -NotePropertyValue $Entry.Version
  Add-Member -InputObject $Package -NotePropertyName 'Targets' -NotePropertyValue @($Entry.Targets | ForEach-Object { $_ })
  Add-Member -InputObject $Package -NotePropertyName 'Prerequisites' -NotePropertyValue @($Entry.Prerequisites | ForEach-Object { $_ })
  return @($Package)
}

function Test-PackageTarget($Package, $Instance) {
  $Targets = @($Package.Targets | ForEach-Object { $_ } | Where-Object { $_ })
  if (-not $Targets.Count) { return $true }
  foreach ($Range in $Targets) {
    if (Test-VersionRange $Instance.Version $Range) { return $true }
    if ($Instance.Major -eq 18 -and $Range -match '^\s*\[\s*17\.') { return $true }
  }
  return $false
}

function Get-MissingPrerequisites($Package, $Components) {
  if (-not $Components.Count) { return @() }
  return @($Package.Prerequisites | ForEach-Object { $_ } | Where-Object {
      $_ -and $_ -ne 'Microsoft.VisualStudio.Component.CoreEditor' -and -not $Components.ContainsKey($_) })
}

function Select-ExtensionPackage($Entry, $Instance, $Components) {
  $Packages = @(Get-ExtensionPackages $Entry)
  if (-not $Packages.Count) { return @{ Package = $null; Reason = 'nincs VSIX a csomagban' } }
  $Compatible = @($Packages | Where-Object { Test-PackageTarget $_ $Instance })
  if (-not $Compatible.Count) {
    $AllTargets = @($Packages | ForEach-Object { $_.Targets } | ForEach-Object { $_ } | Select-Object -Unique) -join ' '
    return @{ Package = $null; Reason = ('ehhez a VS-verzióhoz ({0}) nincs megfelelő változat, kell: {1}' -f $Instance.Version, $AllTargets) }
  }
  $Usable = @($Compatible | Where-Object { -not (Get-MissingPrerequisites $_ $Components).Count })
  if (-not $Usable.Count) {
    $Needs = @(Get-MissingPrerequisites $Compatible[0] $Components)
    return @{ Package = $null; Reason = ('hiányzó VS-komponens: ' + ($Needs -join ', ')) }
  }
  $Best = $Usable | Sort-Object { ConvertTo-SafeVersion $_.Version } -Descending | Select-Object -First 1
  return @{ Package = $Best; Reason = $null }
}

function Install-Extensions($Instance, $Components) {
  Show-Step 'Bővítmények (saját fiókba, rendszergazda nélkül)'
  $Installed = Get-InstalledExtensions $Instance
  $Entries = @($Meta.Extensions | ForEach-Object { $_ } | Where-Object { $_ })
  $Index = 0
  foreach ($Entry in $Entries) {
    $Index++
    $Tag = '({0}/{1}) {2}' -f $Index, $Entries.Count, $Entry.Name
    $Choice = Select-ExtensionPackage $Entry $Instance $Components
    if (-not $Choice.Package) {
      $Script:Skipped += ('{0}: {1} – {2}' -f $Instance.Label, $Entry.Name, $Choice.Reason)
      Show-Warning ('kimarad: {0} – {1}' -f $Tag, $Choice.Reason)
      continue
    }
    $Package = $Choice.Package
    $PackageVersion = ConvertTo-SafeVersion $Package.Version
    if ($Installed.ContainsKey([string]$Entry.Id) -and $Installed[[string]$Entry.Id] -ge $PackageVersion) {
      if (Test-ExtensionEnabled $Instance ([string]$Entry.Id)) { Show-Ok ('megvan: ' + $Tag); continue }
      if ($Script:IsSourceMachine) { Show-Warning ('le van tiltva, itthon nem kapcsolom vissza: ' + $Tag); continue }
      Show-Note ('le van tiltva, ezért újratelepítem, hogy újra bekapcsoljon: ' + $Tag)
      Invoke-Change ('eltávolítás az újratelepítéshez: ' + $Tag) {
        $Removal = Start-Process -FilePath $Instance.VsixInstaller -ArgumentList @('/quiet', ('/instanceIds:' + $Instance.InstanceId), ('/uninstall:' + [string]$Entry.Id)) -Wait -PassThru
        if ($Removal.ExitCode -ne 0) { $Script:ErrorCount++; Show-Warning ('{0}: az eltávolítás nem sikerült (VSIXInstaller hibakód {1})' -f $Tag, $Removal.ExitCode) }
      }
      $Installed.Remove([string]$Entry.Id)
    }
    $File = Join-Path $Root $Package.Vsix
    if (-not (Test-Path -LiteralPath $File)) {
      $Script:Skipped += ('{0}: {1} – hiányzik a csomagból: {2}' -f $Instance.Label, $Entry.Name, $Package.Vsix)
      Show-Warning ('kimarad: {0} – hiányzik a csomagból: {1}' -f $Tag, $Package.Vsix)
      continue
    }
    $Verb = if ($Installed.ContainsKey([string]$Entry.Id)) { 'frissítés' } else { 'telepítés' }
    Invoke-Change ('{0}: {1} ({2})' -f $Verb, $Tag, $Package.Version) {
      $LogName = 'VS-Profile-{0}-{1}.log' -f $Instance.InstanceId, ([string]$Entry.Id -replace '[^\w.-]', '_')
      $Arguments = @('/quiet', ('/instanceIds:' + $Instance.InstanceId), ('/logFile:' + $LogName), ('"' + $File + '"'))
      $Process = Start-Process -FilePath $Instance.VsixInstaller -ArgumentList $Arguments -Wait -PassThru
      if ($Process.ExitCode -eq 0) { Show-Ok ('telepítve: {0} ({1})' -f $Tag, $Package.Version) }
      elseif ($Process.ExitCode -eq 1001) { Show-Ok ('már telepítve: ' + $Tag) }
      else {
        $LogPath = Join-Path $env:TEMP $LogName
        $Script:ErrorCount++
        $Script:Skipped += ('{0}: {1} – VSIXInstaller hibakód {2}' -f $Instance.Label, $Entry.Name, $Process.ExitCode)
        Show-Warning ('{0}: VSIXInstaller hibakód {1} – napló: {2}' -f $Tag, $Process.ExitCode, $LogPath)
        if (Test-Path -LiteralPath $LogPath) {
          Get-Content -LiteralPath $LogPath | Select-String -Pattern 'error|fail|exception|prerequisite|elevat|admin' |
            Select-Object -Last 3 | ForEach-Object { Show-Warning ('    ' + $_.Line.Trim()) }
        }
      }
    }
  }
}

function Get-ProfileFileList([string] $Source, [string] $ManifestName) {
  return @(Get-ChildItem -LiteralPath $Source -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne $ManifestName } |
      ForEach-Object { $_.FullName.Substring($Source.Length + 1) })
}

function Get-StaleProfileFiles([string] $Source, [string] $Target, [string] $ManifestName) {
  $Wanted = @{}
  foreach ($Relative in (Get-ProfileFileList $Source $ManifestName)) { $Wanted[$Relative] = $true }
  $Manifest = Join-Path $Target $ManifestName
  if (-not (Test-Path -LiteralPath $Manifest)) { return @() }
  return @(Get-Content -LiteralPath $Manifest -Encoding UTF8 | Where-Object {
      $_ -and $_ -notmatch '(^|\\)\.\.(\\|$)|^[A-Za-z]:|^\\' -and -not $Wanted.ContainsKey($_) -and (Test-Path -LiteralPath (Join-Path $Target $_) -PathType Leaf) })
}

function Sync-ProfileFiles([string] $Source, [string] $Target, [string] $ManifestName) {
  $Stale = @(Get-StaleProfileFiles $Source $Target $ManifestName)
  New-Item -ItemType Directory -Force -Path $Target | Out-Null
  foreach ($Item in @(Get-ChildItem -LiteralPath $Source -Force | Where-Object { $_.Name -ne $ManifestName })) {
    Copy-Item -LiteralPath $Item.FullName -Destination $Target -Recurse -Force
  }
  foreach ($Relative in $Stale) { Remove-Item -LiteralPath (Join-Path $Target $Relative) -Force }
  Set-Content -LiteralPath (Join-Path $Target $ManifestName) -Value (Get-ProfileFileList $Source $ManifestName) -Encoding UTF8
}

function Copy-Snippets($Instance) {
  Show-Step 'Saját snippetek'
  $Source = Join-Path $Root 'snippets'
  $Target = Join-Path $Instance.DocsDir 'Code Snippets'
  $Manifest = 'VS-Profile-files.txt'
  $Count = @(Get-ChildItem -LiteralPath $Source -Recurse -File -Filter '*.snippet' -ErrorAction SilentlyContinue).Count
  $Stale = @(Get-StaleProfileFiles $Source $Target $Manifest)
  Invoke-Change ('{0} snippet -> {1}' -f $Count, $Target) {
    Sync-ProfileFiles $Source $Target $Manifest
    Remove-LegacySnippetFolder $Target
  }
  if ($Stale.Count) { Show-Note ('{0} régi snippet {1}, amely már nincs a csomagban (otthon átnevezted vagy törölted): {2}' -f $Stale.Count, $(if ($DryRun) { 'törlődne' } else { 'törölve' }), (($Stale | ForEach-Object { Split-Path -Leaf $_ }) -join ', ')) }
  Show-Ok ('{0} snippet' -f $Count)
}

function Remove-LegacySnippetFolder([string] $Target) {
  $Legacy = Join-Path $Target 'Visual C#\My Code Snippets\Sajat'
  $Current = Join-Path $Root 'snippets\Visual C#\My Code Snippets\Custom'
  if (-not (Test-Path -LiteralPath $Legacy) -or -not (Test-Path -LiteralPath $Current)) { return }
  $Names = @{}
  foreach ($File in Get-ChildItem -LiteralPath $Current -File) { $Names[$File.Name] = $true }
  foreach ($File in Get-ChildItem -LiteralPath $Legacy -File) { if ($Names.ContainsKey($File.Name)) { Remove-Item -LiteralPath $File.FullName -Force } }
  if (-not @(Get-ChildItem -LiteralPath $Legacy -Force).Count) { Remove-Item -LiteralPath $Legacy -Force }
  Show-Note 'A régi „Sajat” snippetmappa helyett mostantól a „Custom” mappa van használatban.'
}

function Copy-TextMateBundles {
  Show-Step 'TextMate-nyelvtanok (közös a VS 2026 és a VS 2022 között)'
  $Source = Join-Path $Root 'textmate'
  $Target = Join-Path $env:USERPROFILE '.vs\Extensions'
  $Manifest = 'VS-Profile-files.txt'
  $Names = @(Get-ChildItem -LiteralPath $Source -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
  $Stale = @(Get-StaleProfileFiles $Source $Target $Manifest)
  Invoke-Change ('TextMate -> ' + $Target) { Sync-ProfileFiles $Source $Target $Manifest }
  if ($Stale.Count) { Show-Note ('{0} régi TextMate-fájl {1}, amely már nincs a csomagban.' -f $Stale.Count, $(if ($DryRun) { 'törlődne' } else { 'törölve' })) }
  Show-Ok ('TextMate: ' + ($Names -join ', '))
}

function Convert-VsSettingsForVs2022([string] $Text) {
  $Text = $Text -replace '<ApplicationIdentity version="18\.0"\s*/>', '<ApplicationIdentity version="17.0"/>'
  $Text = $Text -replace '<Version>18(\.\d+){1,3}</Version>', '<Version>17.0.0.0</Version>'
  $LanguageIds = @{
    'PlainText' = 'plainText'; 'XML' = 'xml'; 'C/C++' = 'cpp'; 'SQL Server Tools' = 'sqlServerTools'; 'T-SQL90' = 't-sql90'
    'CSharp' = 'csharp'; 'Basic' = 'basic'; 'FSharp' = 'fsharp'; 'CSS' = 'css'; 'HTML' = 'html'; 'JSON' = 'json'
    'TypeScript' = 'typescript'; 'XAML' = 'xaml'; 'YAML' = 'yaml'; 'Razor' = 'razor'; 'Rest' = 'rest'; 'LESS' = 'less'
    'SCSS' = 'scss'; 'WebForms' = 'webForms'; 'Jade' = 'jade'; 'XOML' = 'xoml'
  }
  $TabsDefault = Get-UnifiedValue $Unified 'languages.defaults.tabs.character'
  $ScrollDefault = Get-UnifiedValue $Unified 'languages.defaults.scrollbars.verticalScrollBarMode'
  $Chunks = $Text -split '(?=<ToolsOptionsSubCategory )'
  $Output = foreach ($Chunk in $Chunks) {
    $Match = [regex]::Match($Chunk, '^<ToolsOptionsSubCategory name="([^"]+)"')
    if (-not $Match.Success) { $Chunk; continue }
    $Tabs = $TabsDefault
    $Scroll = $ScrollDefault
    $LanguageId = $LanguageIds[$Match.Groups[1].Value]
    if ($LanguageId) {
      $OwnTabs = Get-UnifiedValue $Unified ('languages.{0}.tabs.character' -f $LanguageId)
      if ($OwnTabs) { $Tabs = $OwnTabs }
      $OwnScroll = Get-UnifiedValue $Unified ('languages.{0}.scrollbars.verticalScrollBarMode' -f $LanguageId)
      if ($OwnScroll) { $Scroll = $OwnScroll }
    }
    if ($Tabs -eq 'space' -or $Tabs -eq 'tab') {
      $InsertTabs = if ($Tabs -eq 'tab') { 'true' } else { 'false' }
      $Chunk = $Chunk -replace '<PropertyValue name="InsertTabs">(true|false)</PropertyValue>', ('<PropertyValue name="InsertTabs">' + $InsertTabs + '</PropertyValue>')
    }
    if ($Scroll -eq 'map' -or $Scroll -eq 'bar') {
      $MapMode = if ($Scroll -eq 'map') { 'true' } else { 'false' }
      $Chunk = $Chunk -replace '<PropertyValue name="UseMapMode">(true|false)</PropertyValue>', ('<PropertyValue name="UseMapMode">' + $MapMode + '</PropertyValue>')
    }
    $Chunk
  }
  return ($Output -join '')
}

function Invoke-SettingsImport($Instance, [string] $File) {
  $Process = Start-Process -FilePath $Instance.DevEnv -ArgumentList @('/ResetSettings', ('"' + $File + '"'), '/Command', 'File.Exit') -PassThru
  Wait-Process -Id $Process.Id -ErrorAction SilentlyContinue
  Wait-AllVsExited
}

function Start-WarmupLaunch($Instance) {
  $Process = Start-Process -FilePath $Instance.DevEnv -PassThru
  $Deadline = (Get-Date).AddSeconds(240)
  do {
    Start-Sleep -Seconds 2
    $Current = Get-Process -Id $Process.Id -ErrorAction SilentlyContinue
  } while ($Current -and -not ($Current.MainWindowTitle -and $Current.Responding) -and (Get-Date) -lt $Deadline)
  Start-Sleep -Seconds 20
  if (Get-Process -Id $Process.Id -ErrorAction SilentlyContinue) { Invoke-NativeCommand 'taskkill.exe' @('/PID', [string]$Process.Id) | Out-Null }
  $Deadline = (Get-Date).AddSeconds(120)
  while ((Get-Process -Id $Process.Id -ErrorAction SilentlyContinue) -and (Get-Date) -lt $Deadline) { Start-Sleep -Seconds 2 }
  if (Get-Process -Id $Process.Id -ErrorAction SilentlyContinue) { Show-Warning 'A Visual Studio nem zárult be magától – zárd be te, és a telepítés folytatódik.' }
  Wait-AllVsExited
}

function Import-VsSettingsFile($Instance, [bool] $FirstRun) {
  $Source = Join-Path $Root 'settings\VS2026-Profile.vssettings'
  if (-not (Test-Path -LiteralPath $Source)) { Show-Warning 'Nincs .vssettings a csomagban – kihagyom.'; return }
  Show-Step 'Teljes VS-beállítás (.vssettings: színek, téma, billentyűk, opciók)'
  Invoke-Change 'a Visual Studio elindul, beolvassa a beállításokat, majd magától bezárul' {
    $Text = Convert-VsSettingsPaths (Get-Content -LiteralPath $Source -Raw -Encoding UTF8)
    $Text = $Text -replace '(?s)<ToolsOptionsSubCategory name="Import and Export Settings".*?</ToolsOptionsSubCategory>', ''
    if ($Instance.Major -eq 17) { $Text = Convert-VsSettingsForVs2022 $Text }
    $Text = Convert-KeyboardScheme $Instance $Text
    $Temp = Join-Path $env:TEMP ('VS-Profile-Import-{0}.vssettings' -f $Instance.InstanceId)
    Set-Content -LiteralPath $Temp -Value $Text -Encoding UTF8
    Show-Note 'A Visual Studio most elindul, beolvassa a profilt, majd magától bezárul. Ha bejelentkezést kér, jelentkezz'
    Show-Note 'be, vagy válaszd a "Skip and add accounts later" lehetőséget. Ha nem zárul be, zárd be te, amikor betöltött.'
    Invoke-SettingsImport $Instance $Temp
    if ($FirstRun) {
      Show-Note 'Ezen a fiókon most indul először ez a VS. Egyszer rendesen is elindítom, majd bezárom és újra beolvasom a profilt,'
      Show-Note 'mert a VS az első indítás előtt a VS Code-billentyűket még nem rendezi el (enélkül a Ctrl+ö nem a terminált nyitná).'
      Start-WarmupLaunch $Instance
      Invoke-SettingsImport $Instance $Temp
    }
    Remove-Item -LiteralPath $Temp -Force -ErrorAction SilentlyContinue
    Show-Ok 'Beolvasva.'
  }
  if ($Instance.Major -eq 17) { Show-Note 'VS 2022-höz igazítva: verziószámok (a billentyűparancsoké is), valamint behúzás és görgetősáv minden nyelvre.' }
}

function Get-HiveValues($Instance, [string] $Key) {
  $CacheKey = $Instance.InstanceId + '|' + $Key
  if ($Script:HiveCache.ContainsKey($CacheKey)) { return $Script:HiveCache[$CacheKey] }
  $Values = @{}
  foreach ($Line in (Invoke-NativeCommand $Instance.VsRegEdit @('enum', $Instance.Path, 'HKCU', $Key))) {
    if ($Line -match '^\s{4}(.+?)\s{4}(\w+)\s{4}(.*)$') { $Values[$Matches[1]] = @{ Type = $Matches[2]; Data = $Matches[3] } }
  }
  $Script:HiveCache[$CacheKey] = $Values
  return $Values
}

function Set-HiveValue($Instance, [string] $Key, [string] $Name, [string] $RegType, [string] $Data) {
  $Output = @(Invoke-NativeCommandLine $Instance.VsRegEdit @('set', $Instance.Path, 'HKCU', $Key, $Name, $RegType, $Data))
  if ($LASTEXITCODE -ne 0) {
    Show-Warning ('nem sikerült: {0}\{1} – {2}' -f $Key, $Name, ($Output | Select-Object -Last 1))
    return $false
  }
  (Get-HiveValues $Instance $Key)[$Name] = @{ Type = $RegType; Data = $Data }
  return $true
}

function Write-HiveBatch($Instance, $Writes, [string] $What, [int] $Total = -1) {
  if ($Total -lt 0) { $Total = @($Writes).Count }
  $Changed = 0
  $Script:FailedWrites = 0
  foreach ($Write in $Writes) {
    $Current = (Get-HiveValues $Instance $Write.Key)[$Write.Name]
    if ($Current -and [string]$Current.Data -ceq [string]$Write.Data) { continue }
    $Changed++
    Invoke-Change ('{0}\{1} = {2}' -f $Write.Key, $Write.Name, $Write.Data) {
      if (-not (Set-HiveValue $Instance $Write.Key $Write.Name $Write.RegType $Write.Data)) { $Script:FailedWrites++; $Script:ErrorCount++ }
    }
  }
  $Suffix = ''
  if ($Changed -and -not $DryRun) { $Suffix = ' – beírva' }
  if ($Script:FailedWrites) { $Suffix += (', {0} hibás' -f $Script:FailedWrites) }
  Show-Ok ('{0}: {1} értékből {2} tért el{3}' -f $What, $Total, $Changed, $Suffix)
}

function Copy-ColorThemeCustomizations($Instance) {
  if ($Instance.Major -ne 18) { return }
  $Source = Join-Path $Root 'settings\ColorThemes'
  if (-not (Test-Path -LiteralPath $Source)) { return }
  Show-Step 'Panelszínek (hogy a téma a VS 2026 egész felületén látsszon, ne csak a szerkesztőben)'
  $Target = Join-Path $Instance.DataDir 'ColorThemes'
  $Total = 0
  $Changed = 0
  foreach ($File in @(Get-ChildItem -LiteralPath $Source -Filter '*.json' -File)) {
    $Total++
    $Destination = Join-Path $Target $File.Name
    $Wanted = Get-Content -LiteralPath $File.FullName -Raw -Encoding UTF8
    $Existing = if (Test-Path -LiteralPath $Destination) { Get-Content -LiteralPath $Destination -Raw -Encoding UTF8 } else { $null }
    if ($Existing -ceq $Wanted) { continue }
    $Changed++
    Invoke-Change ('{0} -> {1}' -f $File.Name, $Target) {
      if (-not (Test-Path -LiteralPath $Target)) { New-Item -ItemType Directory -Path $Target -Force | Out-Null }
      Copy-Item -LiteralPath $File.FullName -Destination $Destination -Force
    }
  }
  $Suffix = if ($Changed -and -not $DryRun) { ' – bemásolva' } else { '' }
  Show-Ok ('Panelszínek: {0} fájlból {1} tért el{2}' -f $Total, $Changed, $Suffix)
}

function Set-TaskListTokens($Instance) {
  $Source = Join-Path $Root 'settings\VS2026-Profile.vssettings'
  if (-not (Test-Path -LiteralPath $Source)) { return }
  $Section = [regex]::Match((Get-Content -LiteralPath $Source -Raw -Encoding UTF8), '(?s)<ToolsOptionsSubCategory name="TaskList".*?</ToolsOptionsSubCategory>').Value
  $Tokens = @([regex]::Matches($Section, '<PropertyValue name="\d+">([^<]+)</PropertyValue>') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -match '^[^\s"\\:]+:[1-3]$' })
  if (-not $Tokens.Count) { return }
  Show-Step 'Task List-szavak (TODO, BUG, FIXME…)'
  $Key = 'ApplicationPrivateSettings\Microsoft\VisualStudio\ErrorListPkg\Shims\TaskListOptions'
  $Wanted = '0[' + (($Tokens | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']'
  $Current = (Get-HiveValues $Instance $Key)['CommentTokens']
  if ($Current -and ([string]$Current.Data) -match '^0\[(.*)\]$') {
    $Existing = @([regex]::Matches($Matches[1], '"([^"]*)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
    if ((@($Tokens | Sort-Object) -join ',') -ceq ($Existing -join ',')) { $Wanted = [string]$Current.Data }
  }
  Write-HiveBatch $Instance @(@{ Key = $Key; Name = 'CommentTokens'; RegType = 'string'; Data = $Wanted }) 'Task List-szavak'
}

function Test-HiveKey($Instance, [string] $Key) {
  $Output = @(Invoke-NativeCommand $Instance.VsRegEdit @('enum', $Instance.Path, 'HKCU', $Key))
  return -not @($Output -match 'Unable to open key').Count
}

function Get-HiveSubKeys($Instance, [string] $Key) {
  $Prefix = $Key + '\'
  return @(Invoke-NativeCommand $Instance.VsRegEdit @('enum', $Instance.Path, 'HKCU', $Key) | Where-Object { $_ -and $_ -notmatch '^\s' -and $_.StartsWith($Prefix) } | ForEach-Object { $_.Trim() })
}

function Test-ExtensionKeyClean($Instance, [string] $Key, $Expected) {
  $Names = $Expected[$Key]
  foreach ($Name in @((Get-HiveValues $Instance $Key).Keys)) {
    if ($Name -eq 'RatingRequests') { continue }
    if (-not $Names -or -not $Names.ContainsKey($Name)) { return $false }
  }
  foreach ($SubKey in (Get-HiveSubKeys $Instance $Key)) {
    $Known = @($Expected.Keys | Where-Object { $_ -eq $SubKey -or $_.StartsWith($SubKey + '\') }).Count
    if (-not $Known -or -not (Test-ExtensionKeyClean $Instance $SubKey $Expected)) { return $false }
  }
  return $true
}

function Clear-ExtensionSettingKeys($Instance, $Items) {
  if ($Script:IsSourceMachine) { return }
  $Keys = @($Meta.ExtensionSettingsKeys | ForEach-Object { $_ } | Where-Object { $_ })
  if (-not $Keys.Count) { $Keys = @($Items | ForEach-Object { [string]$_.Key } | Select-Object -Unique) }
  $Targets = @($Keys | Where-Object { $_ -ne 'Text Editor\Global Options' })
  $Expected = @{}
  foreach ($Item in $Items) {
    $ItemKey = [string]$Item.Key
    if ($Instance.Major -eq 17 -and $ItemKey -match '^ApplicationPrivateSettings\\(.+)$') {
      $DialogKey = 'DialogPage\' + ($Matches[1] -replace '\\', '.')
      if (-not $Expected.ContainsKey($DialogKey)) { $Expected[$DialogKey] = @{}; $Targets += $DialogKey }
      $Expected[$DialogKey][[string]$Item.Name] = $true
    }
    if (-not $Expected.ContainsKey($ItemKey)) { $Expected[$ItemKey] = @{} }
    $Expected[$ItemKey][[string]$Item.Name] = $true
  }
  $Deleted = 0
  foreach ($Target in @($Targets | Select-Object -Unique)) {
    if (-not (Test-HiveKey $Instance $Target)) { continue }
    if (Test-ExtensionKeyClean $Instance $Target $Expected) { continue }
    $Index = $Target.LastIndexOf('\')
    $Parent = if ($Index -gt 0) { $Target.Substring(0, $Index) } else { '""' }
    $Name = $Target.Substring($Index + 1)
    $Deleted++
    Invoke-Change ('régi bővítménybeállítások törlése: ' + $Target) {
      $Output = @(Invoke-NativeCommand $Instance.VsRegEdit @('delete', $Instance.Path, 'HKCU', $Parent, $Name))
      if ($LASTEXITCODE -ne 0) { Show-Warning ('nem sikerült törölni: {0} – {1}' -f $Target, ($Output | Select-Object -Last 1)); $Script:ErrorCount++ }
    }
  }
  $Script:HiveCache.Clear()
  if ($Deleted) { Show-Note ('{0} bővítménybeállítás-csoport régi tartalmát {1}, helyükre a profil szerinti kerül.' -f $Deleted, $(if ($DryRun) { 'törölném' } else { 'töröltem' })) }
}

function Set-ExtensionSettings($Instance) {
  $Source = Join-Path $Root 'settings\extension-settings.json'
  if (-not (Test-Path -LiteralPath $Source)) { return }
  Show-Step 'Bővítmények saját beállításai'
  $Writes = @()
  $Removes = @()
  $Items = @(Read-JsonFile $Source | ForEach-Object { $_ })
  Clear-ExtensionSettingKeys $Instance $Items
  foreach ($Item in $Items) {
    if ([string]$Item.Name -eq 'RatingRequests') { continue }
    $RegType = switch ([string]$Item.Kind) { 'DWord' { 'dword' } 'String' { 'string' } default { $null } }
    if (-not $RegType) { Show-Warning ('kihagyva (nem támogatott típus: {0}): {1}\{2}' -f $Item.Kind, $Item.Key, $Item.Name); continue }
    $Key = [string]$Item.Key
    $Data = Convert-ProfilePaths ([string]$Item.Value) $false
    if ($Instance.Major -eq 17 -and $Key -match '^ApplicationPrivateSettings\\(.+)$') {
      $TypeName = $Matches[1] -replace '\\', '.'
      if ($Data -match '^\d+\*[\w.]+\*(.*)$') {
        $Writes += @{ Key = 'DialogPage\' + $TypeName; Name = [string]$Item.Name; RegType = 'string'; Data = $Matches[1] }
        $Current = (Get-HiveValues $Instance $Key)[[string]$Item.Name]
        if ($Current -and ([string]$Current.Data) -match '^[2-9]\*') { $Removes += @{ Key = $Key; Name = [string]$Item.Name } }
        continue
      }
    }
    $Writes += @{ Key = $Key; Name = [string]$Item.Name; RegType = $RegType; Data = $Data }
  }
  Write-HiveBatch $Instance $Writes 'Bővítménybeállítások'
  if ($Removes.Count) {
    foreach ($Remove in $Removes) {
      Invoke-Change ('törlés: {0}\{1} (VS 2026-os formátum, a VS 2022 nem tudja olvasni)' -f $Remove.Key, $Remove.Name) {
        $Output = @(Invoke-NativeCommand $Instance.VsRegEdit @('remove', $Instance.Path, 'HKCU', $Remove.Key, $Remove.Name))
        if ($LASTEXITCODE -ne 0) { Show-Warning ('nem sikerült törölni: {0}\{1} – {2}' -f $Remove.Key, $Remove.Name, ($Output | Select-Object -Last 1)); $Script:ErrorCount++ }
      }
    }
    Show-Ok ('{0} VS 2026-os formátumú bővítményérték {1} (a VS 2022 ezektől összeomlott)' -f $Removes.Count, $(if ($DryRun) { 'törlődne' } else { 'törölve' }))
  }
}

function Merge-UnifiedSettings($Instance) {
  $Target = Join-Path $Instance.DataDir 'settings.json'
  Show-Step 'VS 2026 settings.json'
  $Current = $null
  if (Test-Path -LiteralPath $Target) {
    try { $Current = Read-JsonFile $Target }
    catch { Show-Warning ('A meglévő settings.json hibás (nem érvényes JSON), ezért a profil szerintire cserélem: ' + $_.Exception.Message) }
  }
  $MachineSpecific = @{ 'environment.security.trust.locations' = $true }
  $Merged = New-Object PSObject
  $Seen = @{}
  $Different = 0
  $Dropped = 0
  $Extra = @()
  if ($Current) {
    foreach ($Property in $Current.PSObject.Properties) {
      $Seen[$Property.Name] = $true
      $Wanted = $Unified.PSObject.Properties[$Property.Name]
      if ($Wanted -and -not ($Wanted.Value -is [string] -and $Wanted.Value -eq '0')) {
        if ((ConvertTo-Json $Property.Value -Compress -Depth 20) -cne (ConvertTo-Json $Wanted.Value -Compress -Depth 20)) { $Different++ }
        Add-Member -InputObject $Merged -NotePropertyName $Property.Name -NotePropertyValue $Wanted.Value
      } elseif ($Property.Value -is [string] -and $Property.Value -eq '0') {
        $Dropped++
      } elseif (-not $Script:IsSourceMachine -and -not $MachineSpecific.ContainsKey($Property.Name)) {
        $Extra += $Property.Name
      } else {
        Add-Member -InputObject $Merged -NotePropertyName $Property.Name -NotePropertyValue $Property.Value
      }
    }
  }
  foreach ($Property in $Unified.PSObject.Properties) {
    if ($Seen.ContainsKey($Property.Name) -or ($Property.Value -is [string] -and $Property.Value -eq '0')) { continue }
    Add-Member -InputObject $Merged -NotePropertyName $Property.Name -NotePropertyValue $Property.Value
    $Different++
  }
  if ($Different -or $Dropped -or $Extra.Count) {
    Invoke-Change ('{0} beállítás frissítése, {1} hibás és {2} profilon kívüli törlése: {3}' -f $Different, $Dropped, $Extra.Count, $Target) {
      $Json = ConvertTo-AsciiJson (ConvertTo-Json $Merged -Depth 20)
      Set-Content -LiteralPath $Target -Value ("/* Visual Studio Settings File */`r`n" + $Json) -Encoding Ascii
    }
  }
  $Removed = if ($DryRun) { 'törlődne' } else { 'törölve' }
  $Suffix = if ($Dropped) { ', {0} hibás érték {1}' -f $Dropped, $Removed } else { '' }
  if ($Extra.Count) { $Suffix += (', {0} régi, profilon kívüli beállítás {1}' -f $Extra.Count, $Removed) }
  Show-Ok ('{0} beállításból {1} tért el{2}' -f @($Unified.PSObject.Properties).Count, $Different, $Suffix)
  if ($Extra.Count) { Show-Note ('{0} régi beállítások: {1}' -f $(if ($DryRun) { 'Törlendő' } else { 'Törölt' }), ($Extra -join ', ')) }
}

function ConvertTo-LegacyText($Value, $MapEntry) {
  if ($null -eq $Value -or $Value -is [array] -or $Value -is [System.Management.Automation.PSCustomObject]) { return $null }
  $Text = if ($Value -is [bool]) { if ($Value) { 'True' } else { 'False' } } else { [string]$Value }
  if ($MapEntry.Map) {
    $Hit = $MapEntry.Map.PSObject.Properties[$Text]
    if (-not $Hit) { return $null }
    return [string]$Hit.Value
  }
  return $Text
}

function ConvertTo-DwordText([string] $Text) {
  if ($Text -eq 'True') { return '1' }
  if ($Text -eq 'False') { return '0' }
  if ($Text -match '^\d+$') { return $Text }
  return $null
}

function Test-TypeFits([string] $Text, [string] $TypeName) {
  switch ($TypeName) {
    'System.Boolean' { return ($Text -match '^(True|False|0|1)$') }
    'System.UInt32' { return ($Text -match '^\d+$') }
    'System.Int32' { return ($Text -match '^-?\d+$') }
    'System.Int64' { return ($Text -match '^-?\d+$') }
    'System.Double' { return ($Text -match '^-?\d+(\.\d+)?$') }
    'System.Guid' { return ($Text -match '^\{?[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\}?$') }
  }
  return $true
}

function Format-LegacyText([string] $Text, [string] $TypeName) {
  if ($TypeName -eq 'System.Boolean') {
    if ($Text -eq '1' -or $Text -eq 'True') { return 'True' }
    return 'False'
  }
  if ($TypeName -eq 'System.Guid') { return $Text.Trim('{', '}') }
  return $Text
}

function Test-SameLegacyValue([string] $Left, [string] $Right, [string] $TypeName) {
  if ($TypeName -eq 'System.Boolean' -or $TypeName -eq 'System.Guid') { return ((Format-LegacyText $Left $TypeName) -eq (Format-LegacyText $Right $TypeName)) }
  if ($TypeName -eq 'System.Double' -and (Test-TypeFits $Left $TypeName) -and (Test-TypeFits $Right $TypeName)) { return ([double]$Left -eq [double]$Right) }
  return ($Left -ceq $Right)
}

function Get-SettingsManagerWrite($Instance, [string] $Key, [string] $Name, [string] $TypeName, [string] $Text) {
  $Current = (Get-HiveValues $Instance $Key)[$Name]
  $Prefix = if ($Instance.Major -eq 18) { '4' } else { '0' }
  if ($Current -and ([string]$Current.Data) -match '^(\d+)\*([\w.]+)\*(.*)$') {
    $CurrentPrefix = $Matches[1]; $CurrentType = $Matches[2]; $CurrentText = $Matches[3]
    if (Test-TypeFits $Text $CurrentType) { $TypeName = $CurrentType }
    elseif ($Instance.Major -eq 17) { return $null }
    if ($Instance.Major -eq 17) { $Prefix = $CurrentPrefix }
    if ($CurrentType -eq $TypeName -and (Test-SameLegacyValue $CurrentText $Text $TypeName)) { return $null }
  }
  if (-not (Test-TypeFits $Text $TypeName)) { return $null }
  return @{ Key = $Key; Name = $Name; RegType = 'string'; Data = ('{0}*{1}*{2}' -f $Prefix, $TypeName, (Format-LegacyText $Text $TypeName)) }
}

function Set-LegacySettings($Instance) {
  $MapFile = Join-Path $Root 'settings\legacy-map.json'
  if (-not (Test-Path -LiteralPath $MapFile)) { Show-Warning 'Hiányzik a settings\legacy-map.json – ezt a lépést kihagyom.'; return }
  if ($Instance.Major -eq 18) { Show-Step 'Régi beállítás-tárolók (hogy a VS 2026 indításkor ne írja vissza a régi értékeket)' }
  else { Show-Step 'VS 2026-os beállítások a VS 2022 saját helyén' }
  $LegacyMap = (Read-JsonFile $MapFile).Settings
  $Writes = @()
  $OnlyInVs2026 = 0
  $Checked = 0
  foreach ($Property in $Unified.PSObject.Properties) {
    $MapProperty = $LegacyMap.PSObject.Properties[$Property.Name]
    if (-not $MapProperty) { $OnlyInVs2026++; continue }
    $MapEntry = $MapProperty.Value
    if ($Instance.Major -eq 17 -and $MapEntry.InVsSettings) { continue }
    $Text = ConvertTo-LegacyText $Property.Value $MapEntry
    if ($null -eq $Text) { continue }
    $Checked++
    $Current = (Get-HiveValues $Instance $MapEntry.Key)[$MapEntry.Name]
    if ($MapEntry.Store -eq 'VsUserSettingsRegistry') {
      $RegType = if ($Current) { [string]$Current.Type } else { [string]$MapEntry.Type }
      if ($RegType -eq 'dword') { $Text = ConvertTo-DwordText $Text; if ($null -eq $Text) { continue } }
      $Writes += @{ Key = [string]$MapEntry.Key; Name = [string]$MapEntry.Name; RegType = $RegType; Data = $Text }
      continue
    }
    $Write = Get-SettingsManagerWrite $Instance ([string]$MapEntry.Key) ([string]$MapEntry.Name) ([string]$MapEntry.Type) $Text
    if ($Write) { $Writes += $Write }
  }
  $ThemeEntry = $LegacyMap.PSObject.Properties['environment.visualExperience.colorTheme']
  $ThemeValue = [string](Get-UnifiedValue $Unified 'environment.visualExperience.colorTheme')
  $VsSettingsFile = Join-Path $Root 'settings\VS2026-Profile.vssettings'
  if ($Instance.Major -eq 18 -and $ThemeEntry -and $ThemeValue -and $ThemeEntry.Value.Map -and -not $ThemeEntry.Value.Map.PSObject.Properties[$ThemeValue] -and (Test-Path -LiteralPath $VsSettingsFile)) {
    $ThemeId = [regex]::Match((Get-Content -LiteralPath $VsSettingsFile -Raw -Encoding UTF8), '<Theme Id="\{([0-9A-Fa-f-]{36})\}"').Groups[1].Value
    if ($ThemeId) {
      $Checked++
      $Write = Get-SettingsManagerWrite $Instance ([string]$ThemeEntry.Value.Key) ([string]$ThemeEntry.Value.Name) 'System.Guid' $ThemeId.ToLowerInvariant()
      if ($Write) { $Writes += $Write }
    }
  }
  $Providers = Get-UnifiedValue $Unified 'textEditor.codeCompletions.general.codeCompletionsProviders'
  if ($Instance.Major -eq 17 -and $null -ne $Providers) {
    $Enabled = @($Providers | ForEach-Object { [string]$_ })
    $ProviderSwitches = @(
      @{ Ids = @('copilot-completions'); Key = 'ApplicationPrivateSettings\Microsoft\VisualStudio\Conversations'; Name = 'AreCopilotCompletionsEnabled' },
      @{ Ids = @('copilot-completions', 'intellicode'); Key = 'ApplicationPrivateSettings\Microsoft\VisualStudio\IntelliCode'; Name = 'ShowAICompletions' }
    )
    foreach ($Switch in $ProviderSwitches) {
      $Checked++
      $IsOn = @($Switch.Ids | Where-Object { $Enabled -contains $_ }).Count -gt 0
      $Text = if ($IsOn) { '1' } else { '2' }
      $Write = Get-SettingsManagerWrite $Instance $Switch.Key $Switch.Name 'System.Int32' $Text
      if ($Write) { $Writes += $Write }
    }
  }
  Write-HiveBatch $Instance $Writes 'Régi tárolók' $Checked
  if ($Instance.Major -eq 17 -and $OnlyInVs2026) { Show-Note ('{0} beállításnak nincs külön VS 2022-es helye: ezeket a .vssettings hozza (pl. a színek, a behúzás), vagy csak a VS 2026-ban léteznek (pl. a keresési kizárások).' -f $OnlyInVs2026) }
}

function ConvertFrom-JsonText([string] $Text) {
  if (-not $Text) { return $null }
  try { return ($Text | ConvertFrom-Json) } catch { return $null }
}

function Merge-JsonSettings([string] $ExistingText, [string] $WantedText) {
  if (-not $ExistingText -or -not $WantedText -or -not $ExistingText.TrimStart().StartsWith('{') -or -not $WantedText.TrimStart().StartsWith('{')) { return $null }
  $Existing = ConvertFrom-JsonText $ExistingText
  $Wanted = ConvertFrom-JsonText $WantedText
  if (-not ($Existing -is [System.Management.Automation.PSCustomObject]) -or -not ($Wanted -is [System.Management.Automation.PSCustomObject])) { return $null }
  $Changed = 0
  foreach ($Property in $Wanted.PSObject.Properties) {
    $Current = $Existing.PSObject.Properties[$Property.Name]
    if ($Current -and (ConvertTo-Json $Current.Value -Compress -Depth 20) -ceq (ConvertTo-Json $Property.Value -Compress -Depth 20)) { continue }
    Add-Member -InputObject $Existing -NotePropertyName $Property.Name -NotePropertyValue $Property.Value -Force
    $Changed++
  }
  return @{ Changed = $Changed; Text = (ConvertTo-AsciiJson (ConvertTo-Json $Existing -Depth 20)) }
}

function Test-SameJsonText([string] $Left, [string] $Right) {
  if ($Left -ceq $Right) { return $true }
  $LeftObject = ConvertFrom-JsonText $Left
  $RightObject = ConvertFrom-JsonText $Right
  if ($null -eq $LeftObject -or $null -eq $RightObject) { return $false }
  return ((ConvertTo-Json $LeftObject -Compress -Depth 20) -ceq (ConvertTo-Json $RightObject -Compress -Depth 20))
}

function Restore-ExtensionFiles {
  $Source = Join-Path $Root 'settings\extension-files'
  if (-not (Test-Path -LiteralPath $Source)) { return }
  Show-Step 'Fájlban tárolt bővítménybeállítások (Discord, Claude Code, VS Pets)'
  foreach ($File in Get-ChildItem -LiteralPath $Source -Recurse -File) {
    $Relative = $File.FullName.Substring($Source.Length + 1)
    $BaseName = $Relative.Split('\')[0]
    $Rest = $Relative.Substring($BaseName.Length + 1)
    $Target = Join-Path $(if ($BaseName -eq 'AppData') { $env:APPDATA } else { $env:LOCALAPPDATA }) $Rest
    $IsJson = $File.Extension -eq '.json'
    $Content = Get-Content -LiteralPath $File.FullName -Raw -Encoding UTF8
    if ($Content -and $Content -match '%USERPROFILE%') { $Content = Convert-ProfilePaths $Content $IsJson }
    $Note = 'beírva'
    if (Test-Path -LiteralPath $Target) {
      $Existing = Get-Content -LiteralPath $Target -Raw -Encoding UTF8
      $Merge = if ($IsJson) { Merge-JsonSettings $Existing $Content } else { $null }
      if ($Merge) {
        if (-not $Merge.Changed) { Show-Ok ('egyezik a profillal: ' + $Rest); continue }
        $Content = $Merge.Text
        $Note = '{0} beállítás átírva, a többi (pl. előzmények) megmaradt' -f $Merge.Changed
      } else {
        if (($IsJson -and (Test-SameJsonText $Existing $Content)) -or (-not $IsJson -and $Existing -ceq $Content)) { Show-Ok ('egyezik a profillal: ' + $Rest); continue }
        $Note = 'lecserélve a profil szerintire'
      }
    }
    Invoke-Change ('{0}: {1}' -f $Rest, $Note) {
      New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Target) | Out-Null
      if ($IsJson) { Set-Content -LiteralPath $Target -Value (ConvertTo-AsciiJson $Content) -Encoding Ascii -NoNewline }
      else { Set-Content -LiteralPath $Target -Value $Content -Encoding UTF8 -NoNewline }
      Show-Ok ('{0}: {1}' -f $Rest, $Note)
    }
  }
}

function Set-GitConfig($FallbackInstance) {
  if (-not $Meta.GitConfig) { return }
  $Git = $null
  $Command = Get-Command git -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($Command) { $Git = $Command.Source }
  if (-not $Git -and $FallbackInstance) { $Git = Join-Path $FallbackInstance.Path 'Common7\IDE\CommonExtensions\Microsoft\TeamFoundation\Team Explorer\Git\cmd\git.exe' }
  if (-not $Git -or -not (Test-Path -LiteralPath $Git)) { Show-Warning 'Nem találtam Git-et – a Git-beállításokat kihagyom.'; return }
  Show-Step 'Git-beállítások (~/.gitconfig)'
  foreach ($Property in $Meta.GitConfig.PSObject.Properties) {
    $Wanted = Convert-ProfilePaths ([string]$Property.Value) $false
    $Existing = [string](Invoke-NativeCommand $Git @('config', '--global', '--get', $Property.Name))
    if ($Existing -eq $Wanted) { continue }
    $Note = if ($Existing) { '{0} = {1} (eddig: {2})' -f $Property.Name, $Wanted, $Existing } else { '{0} = {1}' -f $Property.Name, $Wanted }
    Invoke-Change ('git config --global ' + $Note) {
      $Output = @(Invoke-NativeCommand $Git @('config', '--global', $Property.Name, $Wanted))
      if ($LASTEXITCODE -eq 0) { Show-Ok ('beállítva: ' + $Note) }
      else { $Script:ErrorCount++; Show-Warning ('nem sikerült: git config --global {0} – {1}' -f $Property.Name, ($Output | Select-Object -Last 1)) }
    }
  }
  $GitIgnore = Join-Path $env:USERPROFILE '.gitignore_global'
  $ExcludesFile = [string](Invoke-NativeCommand $Git @('config', '--global', '--path', '--get', 'core.excludesFile'))
  if ($ExcludesFile -match '^[A-Za-z]:[\\/]') { $GitIgnore = $ExcludesFile.Trim().Replace('/', '\') }
  $GitIgnoreSource = Join-Path $Root 'settings\gitignore_global'
  if (Test-Path -LiteralPath $GitIgnoreSource) {
    $Lines = @(Get-Content -LiteralPath $GitIgnoreSource -Encoding UTF8 | Where-Object { $_.Trim() })
    $Present = if (Test-Path -LiteralPath $GitIgnore) { @(Get-Content -LiteralPath $GitIgnore -Encoding UTF8 | ForEach-Object { $_.Trim() }) } else { @() }
    $Missing = @($Lines | Where-Object { $Present -notcontains $_.Trim() })
    if ($Missing.Count) {
      Invoke-Change ('globális .gitignore: ' + ($Missing -join ', ')) {
        if (Test-Path -LiteralPath $GitIgnore) {
          $Raw = [string](Get-Content -LiteralPath $GitIgnore -Raw -Encoding UTF8)
          $Separator = if ($Raw -and -not $Raw.EndsWith("`n")) { "`r`n" } else { '' }
          Set-Content -LiteralPath $GitIgnore -Value ($Raw + $Separator + ($Missing -join "`r`n") + "`r`n") -Encoding UTF8 -NoNewline
        } else { Copy-Item -LiteralPath $GitIgnoreSource -Destination $GitIgnore }
      }
    }
  }
  Show-Ok 'Git kész. A nevedet és az e-mail-címedet a git config --global user.name / user.email paranccsal állíthatod be.'
}

function Invoke-Installation {
  $LogFile = Join-Path $env:TEMP 'VS-Profile-Install.log'
  $Transcript = $false
  try { Start-Transcript -LiteralPath $LogFile -Force | Out-Null; $Transcript = $true } catch { }
  try {
    Show-Title 'Visual Studio profil telepítése (VS 2026 / VS 2022, rendszergazda nélkül)'
    $Mode = if ($DryRun) { '  [PRÓBA MÓD – semmit nem módosítok]' } else { '' }
    Show-Step ('Profil: {0}, VS {1}{2}' -f $Meta.ExportedAt, $Meta.VisualStudio, $Mode)
    if (whoami /groups | Select-String -SimpleMatch 'S-1-16-12288') {
      Show-Warning 'Rendszergazdaként fut. Erre nincs szükség, sőt: ha másik fiókkal emelted, annak a VS-ét állítaná be. Sima dupla kattintással indítsd.'
    }
    if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
      Show-Note ('PowerShell-mód: {0} (korlátozott gép – a telepítő így is működik).' -f $ExecutionContext.SessionState.LanguageMode)
    }

    $Instances = @(Get-VsInstances)
    if (-not $Instances.Count) {
      $Wanted = if ($Version -eq 'All') { 'Visual Studio 2026-ot vagy 2022-t' } else { 'Visual Studio {0}-t' -f $Version }
      Show-Warning ('Nem találtam {0} ezen a gépen. A Visual Studio telepítéséhez rendszergazda kell.' -f $Wanted)
      return
    }
    foreach ($Instance in $Instances) { Show-Ok ('Megtalálva: {0} {1} ({2})' -f $Instance.Name, $Instance.DisplayVersion, $Instance.InstanceId) }
    $IsSourceMachine = Test-SourceMachine
    $Script:IsSourceMachine = $IsSourceMachine
    if ($IsSourceMachine) {
      $BackupNote = 'a legutóbbi 2 marad meg'
      Show-Note 'Ez az a gép, amelyiken a profil készült: a legutóbbi 2 biztonsági mentés megmarad.'
    } else {
      $BackupNote = 'sikeres telepítés után törlődik'
      Show-Note ('Másik gép (pl. iskolai): sikeres telepítés után a biztonsági mentéseket és a régi naplókat törlöm, csak ez a napló marad: ' + $LogFile)
    }
    Wait-VsClosed 'A telepítés alatt zárva kell lennie.'

    Copy-TextMateBundles
    Restore-ExtensionFiles
    Set-GitConfig $Instances[0]
    Install-TerminalSchemes $Instances

    foreach ($Instance in $Instances) {
      Show-Title ('{0}: {1} {2}' -f $Instance.Label, $Instance.Name, $Instance.DisplayVersion)
      $FirstRun = -not (Test-Path -LiteralPath (Join-Path $Instance.DataDir 'privateregistry.bin'))
      Backup-SettingsFiles $Instance $BackupNote
      $Components = Get-InstalledComponents $Instance
      if (-not $OnlySettings) { Test-Components $Instance $Components }
      if (-not ($SkipExtensions -or $OnlySettings)) { Remove-ExtraExtensions $Instance; Install-Extensions $Instance $Components }
      Copy-Snippets $Instance
      Import-VsSettingsFile $Instance $FirstRun
      if (-not (Test-Path -LiteralPath (Join-Path $Instance.DataDir 'privateregistry.bin'))) {
        if ($DryRun) { Show-Note 'Ez a VS még nem futott ezen a fiókon: élesben a .vssettings-import hozza létre a beállításfájlját.' }
        else { Show-Warning 'Ennek a VS-nek még nincs beállításfájlja. Indítsd el egyszer, zárd be, majd futtasd újra: Install.cmd -OnlySettings' }
        continue
      }
      Wait-VsClosed 'A beállításfájlja most zárolva van.'
      if ($Instance.Major -eq 18) { Merge-UnifiedSettings $Instance; Copy-ColorThemeCustomizations $Instance }
      Set-LegacySettings $Instance
      Set-TaskListTokens $Instance
      Set-ExtensionSettings $Instance
    }

    Show-Title 'Befejezés'
    if (-not $DryRun -and -not $IsSourceMachine) {
      if ($Script:ErrorCount -eq 0) { Clear-InstallLeftovers $Instances $LogFile }
      else { Show-Warning ('Hiba történt ({0} db), ezért a biztonsági mentéseket és a naplókat megtartottam.' -f $Script:ErrorCount) }
    }
    if ($DryRun) { Show-Ok 'Próba mód: semmit nem módosítottam.' }
    elseif ($NoLaunch) { Show-Ok 'A VS-t nem indítom el (-NoLaunch).' }
    else {
      Show-Step ('Visual Studio indítása: {0} {1}' -f $Instances[0].Name, $Instances[0].DisplayVersion)
      Start-Process -FilePath $Instances[0].DevEnv
    }
    if ($Script:Skipped.Count) {
      Write-Host ''
      Write-Host '  Kimaradt (rendszergazda vagy más VS-verzió kellene hozzá):' -ForegroundColor Yellow
      foreach ($Line in $Script:Skipped) { Write-Host ('   - ' + $Line) -ForegroundColor Yellow }
    }
    Write-Host ''
    Write-Host '  Nem része a VS-nek, de rendszergazda nélkül telepíthető:' -ForegroundColor Gray
    Write-Host '   - Claude Code CLI:  irm https://claude.ai/install.ps1 | iex   (a Claude Code bővítményhez)' -ForegroundColor Gray
    Write-Host '   - Python 3.12:      a python.org telepítője, "Install for all users" nélkül (vagy a Microsoft Store-ból)' -ForegroundColor Gray
    if ($Transcript) { Write-Host ('  Napló: ' + $LogFile) -ForegroundColor Gray }
    Show-Step 'Kész.'
  } finally {
    if ($Transcript) { try { Stop-Transcript | Out-Null } catch { } }
  }
}

$ShellFolders = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders' -ErrorAction SilentlyContinue
$DocumentsDir = if ($ShellFolders -and $ShellFolders.Personal) { [string]$ShellFolders.Personal } else { Join-Path $env:USERPROFILE 'Documents' }
$Meta = Read-JsonFile (Join-Path $Root 'profile.json')
$UnifiedSource = Join-Path $Root 'settings\settings.json'
$Unified = if (Test-Path -LiteralPath $UnifiedSource) { (Remove-JsonComments (Convert-ProfilePaths (Get-Content -LiteralPath $UnifiedSource -Raw -Encoding UTF8) $true)) | ConvertFrom-Json } else { New-Object PSObject }

if ($MyInvocation.InvocationName -ne '.') { Invoke-Installation }
