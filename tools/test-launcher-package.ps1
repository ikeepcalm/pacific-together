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
foreach ($f in 'PacificTogether.exe', 'install.ps1', 'README.txt', 'GUIDE.md', 'CHANGELOG.md', 'game\ue4ss\Mods\PacificTogether\version.txt', 'game\ue4ss\Mods\PacificTogetherNative\dlls\main.dll') {
    Check (Test-Path "$cache\$f") "package has $f"
}
$asm = [Reflection.Assembly]::LoadFile("$cache\PacificTogether.exe")
Check ($null -eq $asm.GetManifestResourceStream('payload.zip')) 'launcher carries no embedded payload'
Check ((Get-FileHash $GameExe).Hash -eq '568BB63476C6DE5FC2B1878572A655DD631DD25BB44FE304E3D96A51F6B98F7E') 'supported game executable'
$game = Join-Path $root 'Isolated Pacific Drive'
$gameBin = Join-Path $game 'PenDriverPro\Binaries\Win64'
New-Item -ItemType Directory -Force $gameBin | Out-Null
Copy-Item -LiteralPath $GameExe -Destination "$gameBin\PenDriverPro-Win64-Shipping.exe"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$cache\install.ps1" -GameDir $game
if ($LASTEXITCODE) { throw 'isolated installation failed' }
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
Remove-Item -LiteralPath $module
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$cache\install.ps1" -GameDir $game
if ($LASTEXITCODE) { throw 'isolated repair failed' }
Check (Test-Path $module) 'same-version install repairs missing feature files'
Check (!(Test-Path -LiteralPath $join)) 'upgrade clears legacy auto-join configuration'
Check ((Get-FileHash -LiteralPath $config).Hash -eq $settingsHash) 'repair keeps existing UE4SS settings'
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
Write-Output "Results: $root"
