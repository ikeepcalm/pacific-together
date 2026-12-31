# Installs (or removes) Pacific Together into the Steam copy of Pacific Drive. Run from the unpacked zip:
#   install.cmd                      installs or repairs the mod
#   install.cmd -Uninstall           removes Pacific Together
#   install.ps1 -Find                prints the detected game folder
param(
    [string]$Join = "",
    [string]$GameDir = "",
    [string]$BackupDir = "",
    [switch]$Uninstall,
    [switch]$Force,
    [switch]$Find
)
$ErrorActionPreference = "Stop"
trap { Write-Host "ERROR: $($_.Exception.Message)"; exit 1 }  # one clean line for the launcher app and install.cmd
$ExeSha = "568BB63476C6DE5FC2B1878572A655DD631DD25BB44FE304E3D96A51F6B98F7E"  # Steam build 21896301 (v1.15.0)

if (-not $GameDir) {
    $steam = (Get-ItemProperty "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue).SteamPath
    $libs = @()
    if ($steam) {
        $libs += $steam
        $vdf = Join-Path $steam "steamapps\libraryfolders.vdf"
        if (Test-Path $vdf) { $libs += [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"') | ForEach-Object { $_.Groups[1].Value -replace '\\\\', '\' } }
    }
    $GameDir = $libs | ForEach-Object { Join-Path $_ "steamapps\common\Pacific Drive" } | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($Find) { return $GameDir }
    if (-not $GameDir) { throw "Pacific Drive not found in your Steam libraries. Run again with -GameDir `"<folder with PenDriverPro>`"" }
}
$GameDir = (Resolve-Path -LiteralPath $GameDir).ProviderPath
$bin = Join-Path $GameDir "PenDriverPro\Binaries\Win64"
$exe = Join-Path $bin "PenDriverPro-Win64-Shipping.exe"
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "not a Pacific Drive folder: $GameDir" }
if (Get-Process PenDriverPro* -ErrorAction SilentlyContinue | Where-Object { !$_.Path -or $_.Path -eq $exe }) { throw "close Pacific Drive first" }
Write-Host "Game: $GameDir"

$modNames = @('PacificTogether', 'PacificTogetherNative')
$modDir = Join-Path $bin 'ue4ss\Mods'
$modsDir = Join-Path $GameDir 'PenDriverPro\Content\Paks\~mods'
$pakNames = @('PacificTogether.pak')
$legacyPakNames = @('PT_Multiplayer_P.pak', 'PT_Coop_P.pak')  # PT_Coop_P.pak: the name before 0.9.8.4
$movies = Join-Path $GameDir "PenDriverPro\Content\Movies"
$skipped = Join-Path $movies "PacificTogether-skipped"

function Assert-GamePath($path) {
    $current = [IO.Path]::GetFullPath($path)
    if (!$current.StartsWith($GameDir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "Path is outside the selected game folder: $current"
    }
    while ($current -ne $GameDir) {
        if (Test-Path -LiteralPath $current) {
            $item = Get-Item -LiteralPath $current -Force
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Path is redirected: $current" }
        }
        $parent = Split-Path -LiteralPath $current
        $current = $parent
    }
}

function Assert-PlainTree($path) {
    if (!(Test-Path -LiteralPath $path -PathType Container)) { return }
    foreach ($item in Get-ChildItem -LiteralPath $path -Force) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Path is redirected: $($item.FullName)" }
        if ($item.PSIsContainer) { Assert-PlainTree $item.FullName }
    }
}

foreach ($mod in $modNames) {
    $path = Join-Path $modDir $mod
    Assert-GamePath $path
    Assert-PlainTree $path
}
foreach ($pak in ($pakNames + $legacyPakNames)) { Assert-GamePath (Join-Path $modsDir $pak) }

if ($Uninstall) {
    # Older installers moved the intro movies. Restore missing originals without replacing existing files.
    Assert-GamePath $skipped
    if (Test-Path -LiteralPath $skipped -PathType Container) {
        foreach ($intro in Get-ChildItem -LiteralPath $skipped -File -Filter 'Intro_Segment_*') {
            $target = Join-Path $movies $intro.Name
            if (!(Test-Path -LiteralPath $target)) { Move-Item -LiteralPath $intro.FullName -Destination $target }
        }
        if (!(Get-ChildItem -LiteralPath $skipped -Force)) { Remove-Item -LiteralPath $skipped }
    }
    foreach ($mod in $modNames) {
        $path = Join-Path $modDir $mod
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
    foreach ($pak in ($pakNames + $legacyPakNames)) {
        $path = Join-Path $modsDir $pak
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
    }
    Write-Host "Pacific Together removed. Saves and other UE4SS mods were kept."
    exit 0
}

if ((Get-FileHash $exe).Hash -ne $ExeSha -and -not $Force) {
    throw "your game build differs from the one this mod was tested on (Steam probably updated it). Wait for a new mod build, or run with -Force at your own risk."
}

$source = Join-Path $PSScriptRoot 'game'
foreach ($packed in @('game\dwmapi.dll', 'game\ue4ss\UE4SS.dll',
    'game\ue4ss\Mods\PacificTogether\Scripts\main.lua', 'game\ue4ss\Mods\PacificTogether\version.txt',
    'game\ue4ss\Mods\PacificTogetherNative\dlls\main.dll') + @($pakNames | ForEach-Object { "paks\$_" })) {
    if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot $packed) -PathType Leaf)) { throw "Package incomplete: $packed" }
}
$stamp = "ue4ss\Mods\PacificTogether\version.txt"
$installed = Get-Content -LiteralPath (Join-Path $bin $stamp) -Raw -ErrorAction SilentlyContinue
if ($installed -ne (Get-Content -LiteralPath (Join-Path $source $stamp) -Raw)) {
    # one backup per install of a new build, before the modded game ever runs
    $saved = Join-Path $env:LOCALAPPDATA "PenDriverPro\Saved"
    if (Test-Path $saved) {
        if ([string]::IsNullOrWhiteSpace($BackupDir)) {
            $resolvedBackupDir = [Environment]::GetFolderPath("MyDocuments")
        } elseif ([IO.Path]::IsPathRooted($BackupDir)) {
            $resolvedBackupDir = [IO.Path]::GetFullPath($BackupDir)
        } else {
            $resolvedBackupDir = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot $BackupDir))
        }
        New-Item -ItemType Directory -Path $resolvedBackupDir -Force | Out-Null
        $backup = Join-Path $resolvedBackupDir ("PacificDrive-saves-backup-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".zip")
        Compress-Archive -Path $saved -DestinationPath $backup
        Write-Host "Saves backed up to $backup"
    }
}
$loader = Join-Path $bin 'dwmapi.dll'
Assert-GamePath $loader
if (!(Test-Path -LiteralPath $loader)) { Copy-Item -LiteralPath (Join-Path $source 'dwmapi.dll') -Destination $loader }
$runtime = Join-Path $bin 'ue4ss'
if (!(Test-Path -LiteralPath $runtime)) {
    Copy-Item -LiteralPath (Join-Path $source 'ue4ss') -Destination $runtime -Recurse
} elseif (!(Test-Path -LiteralPath (Join-Path $runtime 'UE4SS.dll') -PathType Leaf)) {
    Copy-Item -LiteralPath (Join-Path $source 'ue4ss\UE4SS.dll') -Destination $runtime
}
New-Item -ItemType Directory -Force -Path $modDir | Out-Null
# Cleanly replace Scripts/ so stale flat .lua files from older versions cannot shadow the organized subfolders,
# while preserving user files (config.ini, nickname.txt, player_id.txt) in Mods\PacificTogether\.
$userConfig = Join-Path $modDir 'PacificTogether\config.ini'
$savedConfigBytes = if (Test-Path -LiteralPath $userConfig -PathType Leaf) { [IO.File]::ReadAllBytes($userConfig) } else { $null }
$oldScripts = Join-Path $modDir 'PacificTogether\Scripts'
if (Test-Path -LiteralPath $oldScripts -PathType Container) {
    Remove-Item -LiteralPath $oldScripts -Recurse -Force
}
foreach ($mod in $modNames) {
    Copy-Item -LiteralPath (Join-Path $source "ue4ss\Mods\$mod") -Destination $modDir -Recurse -Force
}
if ($null -ne $savedConfigBytes) {
    [IO.File]::WriteAllBytes($userConfig, $savedConfigBytes)
}
# The current native module ships separately, while early versions stored main.dll under the Lua mod.
$legacyDll = Join-Path $modDir 'PacificTogether\dlls\main.dll'
if (Test-Path -LiteralPath $legacyDll -PathType Leaf) { Remove-Item -LiteralPath $legacyDll -Force }
New-Item -ItemType Directory -Force -Path $modsDir | Out-Null
# Remove legacy split paks now merged into PacificTogether.pak so they never conflict.
foreach ($oldPak in $legacyPakNames) {
    $oldPath = Join-Path $modsDir $oldPak
    if (Test-Path -LiteralPath $oldPath -PathType Leaf) {
        Remove-Item -LiteralPath $oldPath -Force
        Write-Host "Removed legacy $oldPak (now merged into PacificTogether.pak)."
    }
}
foreach ($pak in $pakNames) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "paks\$pak") -Destination (Join-Path $modsDir $pak) -Force
}
Write-Host "Installed unified PacificTogether.pak into ~mods."
$joinFile = Join-Path $bin "ue4ss\Mods\PacificTogether\join.txt"
if ($Join) {
    [IO.File]::WriteAllText($joinFile, $Join)
    Write-Host "Installed as GUEST: the game joins $Join from the main menu."
} else {
    Remove-Item $joinFile -Force -ErrorAction SilentlyContinue
    Write-Host "Installed. In Pacific Drive, open Multiplayer to create or join a lobby."
}
