# Run with Windows PowerShell: validates the release zip (-Installer) without touching an installed game or real saves.
param([Parameter(Mandatory)][string]$Installer, [Parameter(Mandatory)][string]$GameExe)
$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path "$PSScriptRoot\..").Path
$root = Join-Path $Repo ('local\launcher-package-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null
$env:LOCALAPPDATA = Join-Path $root 'localappdata'
$env:APPDATA = Join-Path $root 'appdata'
function Check($ok, $name) { if (-not $ok) { throw "FAIL $name" }; Write-Output "PASS $name" }
# the release zip unpacks to one folder: the launcher next to install.ps1, the docs and game/
$unzipped = Join-Path $root 'unzipped'
New-Item -ItemType Directory -Path $unzipped | Out-Null
tar -x -f (Resolve-Path $Installer).Path -C $unzipped
if ($LASTEXITCODE) { throw 'unzip failed' }
$cache = (Get-ChildItem -Directory $unzipped | Select-Object -First 1).FullName
Check (-not ((tar -t -f (Resolve-Path $Installer).Path) -like '*\*')) 'zip paths use forward slashes'
foreach ($f in 'PacificTogether.exe', 'install.ps1', 'README.txt', 'GUIDE.md', 'CHANGELOG.md', 'game\ue4ss\Mods\PacificTogether\config.ini', 'game\ue4ss\Mods\PacificTogether\version.txt', 'game\ue4ss\Mods\PacificTogetherNative\dlls\main.dll') {
    Check (Test-Path "$cache\$f") "package has $f"
}
$i18nDir = "$cache\game\ue4ss\Mods\PacificTogether\Scripts\i18n"
$localeFiles = @(Get-ChildItem -LiteralPath $i18nDir -Filter '*.lua' -File -ErrorAction SilentlyContinue)
Check ($localeFiles.Count -ge 1) 'package has Scripts\i18n\*.lua locale files'
Check (Test-Path -LiteralPath "$i18nDir\en.lua" -PathType Leaf) 'package has Scripts\i18n\en.lua base table'
$enLuaKeys = @([regex]::Matches((Get-Content -LiteralPath "$i18nDir\en.lua" -Raw -Encoding UTF8), '\["([^"]+)"\]\s*=') | ForEach-Object { $_.Groups[1].Value })
foreach ($lf in $localeFiles) {
    Check ($lf.Length -gt 0) "locale file is non-empty: $($lf.Name)"
    $lfKeys = @([regex]::Matches((Get-Content -LiteralPath $lf.FullName -Raw -Encoding UTF8), '\["([^"]+)"\]\s*=') | ForEach-Object { $_.Groups[1].Value })
    $missingLua = @($enLuaKeys | Where-Object { $lfKeys -notcontains $_ })
    Check ($lfKeys.Count -eq $enLuaKeys.Count -and $missingLua.Count -eq 0) "Lua i18n parity for $($lf.Name) ($($lfKeys.Count)/$($enLuaKeys.Count))"
}
$asm = [Reflection.Assembly]::LoadFile("$cache\PacificTogether.exe")
Check ($null -eq $asm.GetManifestResourceStream('payload.zip')) 'launcher carries no embedded payload'
Check ((Get-FileHash $GameExe).Hash -eq '568BB63476C6DE5FC2B1878572A655DD631DD25BB44FE304E3D96A51F6B98F7E') 'supported game executable'
$game = Join-Path $root 'Isolated Pacific Drive'
$gameBin = Join-Path $game 'PenDriverPro\Binaries\Win64'
New-Item -ItemType Directory -Force $gameBin | Out-Null
Copy-Item -LiteralPath $GameExe -Destination "$gameBin\PenDriverPro-Win64-Shipping.exe"
$savedSrc = Join-Path $env:LOCALAPPDATA 'PenDriverPro\Saved\SaveGames'
New-Item -ItemType Directory -Force $savedSrc | Out-Null
Set-Content (Join-Path $savedSrc 'slot1.sav') 'fake save'
$testBackupDir = Join-Path $root 'test-backups'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$cache\install.ps1" -GameDir $game -BackupDir $testBackupDir
if ($LASTEXITCODE) { throw 'isolated installation failed' }
$backups = Get-ChildItem -LiteralPath $testBackupDir -Filter 'PacificDrive-saves-backup-*.zip' -ErrorAction SilentlyContinue
Check ($backups.Count -ge 1) 'installer backs up saves under -BackupDir folder'
$module = Join-Path $gameBin 'ue4ss\Mods\PacificTogether\Scripts\world\worldclock.lua'
Check (Test-Path $module) 'mod installs into the isolated copy'
$installedPak = Join-Path $game 'PenDriverPro\Content\Paks\~mods\PacificTogether.pak'
Check (Test-Path -LiteralPath $installedPak) 'installer placed PacificTogether.pak in ~mods'
Check ((Get-FileHash -LiteralPath $installedPak).Hash -eq (Get-FileHash -LiteralPath "$cache\paks\PacificTogether.pak").Hash) 'installed PacificTogether.pak matches bundled file'
Check (!(Test-Path -LiteralPath (Join-Path $game 'PenDriverPro\Content\Paks\~mods\PT_Multiplayer_P.pak'))) 'legacy PT_Multiplayer_P.pak not left behind'
$otherMod = Join-Path $gameBin 'ue4ss\Mods\ExampleMod'
$otherPak = Join-Path $game 'PenDriverPro\Content\Paks\~mods\ExampleMod.pak'
$config = Join-Path $gameBin 'ue4ss\UE4SS-settings.ini'
$join = Join-Path $gameBin 'ue4ss\Mods\PacificTogether\join.txt'
$saves = Join-Path $game 'PenDriverPro\Saved\SaveGames'
New-Item -ItemType Directory -Path $otherMod, $saves | Out-Null
Set-Content (Join-Path $otherMod 'enabled.txt') 'enabled'
Set-Content $otherPak 'unrelated pak'
Set-Content (Join-Path $saves 'test.sav') 'test save'
Set-Content $join '127.0.0.1:7777'
Add-Content $config '; personal settings'
$settingsHash = (Get-FileHash -LiteralPath $config).Hash
$modConfig = Join-Path $gameBin 'ue4ss\Mods\PacificTogether\config.ini'
Add-Content -LiteralPath $modConfig -Value '# custom user setting'
$modConfigHash = (Get-FileHash -LiteralPath $modConfig).Hash
Remove-Item -LiteralPath $module
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$cache\install.ps1" -GameDir $game
if ($LASTEXITCODE) { throw 'isolated repair failed' }
Check (Test-Path $module) 'same-version install repairs missing feature files'
Check (!(Test-Path -LiteralPath $join)) 'upgrade clears legacy auto-join configuration'
Check ((Get-FileHash -LiteralPath $config).Hash -eq $settingsHash) 'repair keeps existing UE4SS settings'
Check ((Get-FileHash -LiteralPath $modConfig).Hash -eq $modConfigHash) 'repair keeps existing config.ini'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$cache\install.ps1" -GameDir $game -Uninstall
if ($LASTEXITCODE) { throw 'isolated uninstall failed' }
foreach ($mod in 'PacificTogether', 'PacificTogetherNative') {
    Check (!(Test-Path -LiteralPath "$gameBin\ue4ss\Mods\$mod")) "uninstall removed $mod"
}
foreach ($pak in 'PacificTogether.pak', 'PT_Coop_P.pak', 'PT_Multiplayer_P.pak') {
    Check (!(Test-Path -LiteralPath (Join-Path $game "PenDriverPro\Content\Paks\~mods\$pak"))) "uninstall removed $pak"
}
foreach ($kept in "$otherMod\enabled.txt", $otherPak, "$saves\test.sav", "$gameBin\ue4ss\UE4SS.dll", "$gameBin\dwmapi.dll") {
    Check (Test-Path -LiteralPath $kept -PathType Leaf) "uninstall kept $(Split-Path -Leaf $kept)"
}
Check ((Get-FileHash -LiteralPath $config).Hash -eq $settingsHash) 'uninstall keeps existing UE4SS settings'

# Reflection checks for localization, settings, and configurable hotkeys
$appType = $asm.GetType('App')
$inst = [Reflection.BindingFlags]'Instance,NonPublic'
$stat = [Reflection.BindingFlags]'Static,NonPublic'
$known = $appType.GetField('KnownKeys', $stat).GetValue($null)
Check ($known.ContainsKey('F9') -and $known.ContainsKey('ThumbMouseButton') -and $known.ContainsKey('ThumbMouseButton2') -and $known.ContainsKey('MiddleMouseButton')) 'installer knows UE key names'
$settingsDir = Join-Path $env:APPDATA 'PacificTogether'
New-Item -ItemType Directory -Force $settingsDir | Out-Null
Set-Content (Join-Path $settingsDir 'launcher.txt') $game -Encoding Ascii
New-Item -ItemType Directory -Force (Join-Path $gameBin 'ue4ss\Mods\PacificTogether') | Out-Null
$appType.GetMethod('ForceLanguage', [Reflection.BindingFlags]'Static,Public').Invoke($null, @('en'))
$ctor = $appType.GetConstructor([Reflection.BindingFlags]'Instance,Public', $null, [Type[]]@([int]), $null)
$form = $ctor.Invoke([object[]]@(1))
$langBtn = $appType.GetField('langButton', $inst).GetValue($form)
Check ($null -ne $langBtn) 'installer uses custom ARDA language button'
$inputs = $appType.GetMethod('ReadHotkeyInputs', $inst).Invoke($form, $null)
Check ($inputs.Length -eq 9 -and $inputs[0] -eq 'F9' -and $inputs[1] -eq 'F8,End' -and $inputs[2] -eq 'ThumbMouseButton,ThumbMouseButton2' -and $inputs[8] -eq 'L') 'hotkeys tab exposes all 9 default bindings'
$setHotkey = $appType.GetMethod('SetHotkeyValue', $inst)
$problem = [object[]]@($null)
$setHotkey.Invoke($form, [object[]]@([int]0, [string]'BogusKey'))
$ok = $appType.GetMethod('NormalizeHotkeys', $inst).Invoke($form, $problem)
Check ((-not $ok) -and ($problem[0] -match 'Unknown key')) 'unknown key is rejected'
$setHotkey.Invoke($form, [object[]]@([int]0, [string]'End'))
$problem = [object[]]@($null)
$ok = $appType.GetMethod('NormalizeHotkeys', $inst).Invoke($form, $problem)
Check ((-not $ok) -and ($problem[0] -match 'more than once')) 'duplicate key against secondary binding is rejected'
$setHotkey.Invoke($form, [object[]]@([int]0, [string]'f7, home'))
$setHotkey.Invoke($form, [object[]]@([int]2, [string]'middlemousebutton, thumbmousebutton2'))
$problem = [object[]]@($null)
$ok = $appType.GetMethod('NormalizeHotkeys', $inst).Invoke($form, $problem)
$inputs2 = $appType.GetMethod('ReadHotkeyInputs', $inst).Invoke($form, $null)
Check ($ok -and $inputs2[0] -eq 'F7,Home' -and $inputs2[2] -eq 'MiddleMouseButton,ThumbMouseButton2') 'key names are canonicalized including dual binds on any action'
$null = $form.Handle
$appType.GetMethod('ShowTab', $inst).Invoke($form, [object[]]@([int]1))
$states = $appType.GetField('hotkeyStates', $inst).GetValue($form)
Check ($states[0].Text -eq 'OK' -or $states[0].Text -eq 'IN USE') 'opening hotkeys tab runs automatic conflict detection'
$appType.GetField('savedHotkeys', $inst).SetValue($form, [string[]]$inputs2)
Check ([bool]$appType.GetMethod('WriteConfig', $inst).Invoke($form, $null)) 'config.ini written into installed mod'
$cfgPath = Join-Path $gameBin 'ue4ss\Mods\PacificTogether\config.ini'
$cfgText = Get-Content -LiteralPath $cfgPath -Raw
Check ($cfgText -match '(?m)^\[General\]\r?$' -and $cfgText -match '(?m)^language=en\r?$' -and $cfgText -match '(?m)^\[Keybinds\]\r?$' -and $cfgText -match '(?m)^rescue=F7,Home\r?$' -and $cfgText -match '(?m)^unstick=F8,End\r?$' -and $cfgText -match '(?m)^ping=MiddleMouseButton,ThumbMouseButton2\r?$' -and $cfgText -match '(?m)^gesture_point=L\r?$') 'config.ini has expected [General] and [Keybinds] entries'
$appType.GetMethod('SaveSettings', $inst).Invoke($form, $null)
$saved = Get-Content (Join-Path $settingsDir 'launcher.txt')
Check ($saved[0] -eq $game -and ($saved -contains 'lang=en') -and (-not ($saved -match '^backup=')) -and ($saved -contains 'key.rescue=F7,Home')) 'launcher.txt preserves folder on line 1 and stores lang + keys (default backup omitted)'
$backupBox = $appType.GetField('backupDir', $inst).GetValue($form)
$expectedDefaultBackup = [IO.Path]::GetFullPath([Environment]::GetFolderPath('MyDocuments'))
Check ([IO.Path]::IsPathRooted($backupBox.Text) -and $backupBox.Text -eq $expectedDefaultBackup) 'settings tab displays absolute default Documents backup path'
$customBackup = Join-Path $root 'custom-backups'
$backupBox.Text = $customBackup
$appType.GetMethod('SaveSettingsClick', $inst).Invoke($form, $null)
$saved2 = Get-Content (Join-Path $settingsDir 'launcher.txt')
Check ($saved2 -contains "backup=$customBackup") 'settings tab persists custom backup folder'
$resolvedBackup = $appType.GetMethod('ResolveBackupDir', $inst).Invoke($form, [object[]]@([string]$customBackup))
Check ($resolvedBackup -eq [IO.Path]::GetFullPath($customBackup)) 'ResolveBackupDir returns full custom path'
$backupBox.Text = 'backup'
$appType.GetMethod('LoadSettings', $inst).Invoke($form, $null)
Check ($backupBox.Text -eq [IO.Path]::GetFullPath($customBackup)) 'LoadSettings restores custom backup folder as absolute path'
$locType = $asm.GetType('Loc')
$supportedLangs = $locType.GetField('SupportedLanguages', [Reflection.BindingFlags]'Static,Public').GetValue($null)
$getTable = $locType.GetMethod('GetTable', [Reflection.BindingFlags]'Static,Public')
$enTable = $getTable.Invoke($null, [object[]]@('en'))
Check ($supportedLangs.Length -ge 2) 'installer registers multiple languages'
Check ($null -ne $enTable -and $enTable.Count -gt 0) 'launcher English base table is populated'
foreach ($langCode in $supportedLangs) {
    $tbl = $getTable.Invoke($null, [object[]]@([string]$langCode))
    $missing = @($enTable.Keys | Where-Object { -not $tbl.ContainsKey($_) -or [string]::IsNullOrEmpty($tbl[$_]) })
    Check ($null -ne $tbl -and $tbl.Count -eq $enTable.Count -and $missing.Count -eq 0) "launcher i18n parity for $langCode ($($tbl.Count)/$($enTable.Count))"
    $appType.GetMethod('ForceLanguage', [Reflection.BindingFlags]'Static,Public').Invoke($null, [object[]]@([string]$langCode))
    Check ([bool]$appType.GetMethod('WriteConfig', $inst).Invoke($form, $null)) "config.ini supports $langCode"
    $cfgLangText = Get-Content -LiteralPath $cfgPath -Raw
    Check ($cfgLangText -match "(?m)^language=$langCode\r?$") "config.ini contains language=$langCode"
}
$tr = $appType.GetMethod('TranslateScriptLine', $stat)
$forceLang = $appType.GetMethod('ForceLanguage', [Reflection.BindingFlags]'Static,Public')
$forceLang.Invoke($null, [object[]]@([string]'zh'))
$zhBackup = $tr.Invoke($null, [object[]]@([string]'Saves backed up to C:\tmp\b.zip'))
$zhPak = $tr.Invoke($null, [object[]]@([string]'Installed unified PacificTogether.pak into ~mods.'))
$zhDone = $tr.Invoke($null, [object[]]@([string]'Installed. In Pacific Drive, open Multiplayer to create or join a lobby.'))
$zhErr = $tr.Invoke($null, [object[]]@([string]'ERROR: close Pacific Drive first'))
Check ($zhBackup.Contains('C:\tmp\b.zip') -and $zhBackup -notmatch 'Saves backed up' -and $zhPak -notmatch 'Installed unified' -and $zhDone -notmatch 'open Multiplayer' -and $zhErr -notmatch 'close Pacific Drive') 'script output translates to zh preserving paths'
$forceLang.Invoke($null, [object[]]@([string]'ru'))
$ruBackup = $tr.Invoke($null, [object[]]@([string]'Saves backed up to C:\tmp\b.zip'))
$ruPak = $tr.Invoke($null, [object[]]@([string]'Installed unified PacificTogether.pak into ~mods.'))
$ruDone = $tr.Invoke($null, [object[]]@([string]'Installed. In Pacific Drive, open Multiplayer to create or join a lobby.'))
$ruErr = $tr.Invoke($null, [object[]]@([string]'ERROR: close Pacific Drive first'))
Check ($ruBackup.Contains('C:\tmp\b.zip') -and $ruBackup -notmatch 'Saves backed up' -and $ruPak -notmatch 'Installed unified' -and $ruDone -notmatch 'open Multiplayer' -and $ruErr -notmatch 'close Pacific Drive') 'script output translates to ru preserving paths'
$form.Dispose()
Write-Output "Results: $root"
