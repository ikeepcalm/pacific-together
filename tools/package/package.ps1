# Builds dist\PacificTogether-<mod version>-dev-<commit>.zip (GitHub): the launcher PacificTogether.exe next to the package, and
# ...-nexus.zip, laid out to extract into the game folder (or install with Vortex), without the launcher and install scripts:
# VirusTotal flags the launcher (10/61 MSILHeracles, Bitdefender engines), not the rest (0/66 on 2026-11-11).
# Not one exe with the package embedded: Defender flagged that as Wacatac.C!ml (0.9.0).
# Bundles the regular UE4SS build (MIT, its LICENSE goes along). Its DLLs are identical to the zDEV build the tests run on; zDEV adds
# debugger mods and config folders named after ~57 other games, which got the Nexus upload reported.
param(
    [string]$UE4SSZip = "$PSScriptRoot\..\..\local\cache\ue4ss\UE4SS_v3.0.1-1181-g83330635.zip",
    [string]$UE4SSDir = "",
    [ValidatePattern('^[a-zA-Z0-9-]+$')][string]$BuildLabel,
    [switch]$AllowDirty
)
$ErrorActionPreference = "Stop"
$Repo = (Resolve-Path "$PSScriptRoot\..\..").Path
if (-not $UE4SSDir) {
    if ((Get-FileHash $UE4SSZip).Hash -ne "B9A166A756605B21058A64CDE93BCAAB1A855DBA3553E5C7E6CE0FA8FDFAD7B9") { throw "UE4SS zip hash mismatch: $UE4SSZip" }
}
$coopPak = Join-Path $Repo "local\pak_patch\PacificTogether.pak"
if (-not (Test-Path -LiteralPath $coopPak -PathType Leaf)) {
    & python "$Repo\tools\pak-patch\build_coop_pak.py" --build-only
    if ($LASTEXITCODE -or -not (Test-Path -LiteralPath $coopPak -PathType Leaf)) {
        throw "Failed to build unified PacificTogether.pak via tools/pak-patch/build_coop_pak.py --build-only"
    }
}
$mod = Join-Path $Repo "mod\PacificTogether"
$native = Join-Path $Repo "mod\PacificTogetherNative"
if (-not (Test-Path "$native\dlls\main.dll")) { throw "build the native layer first (tools\build-native.cmd)" }
if (-not $AllowDirty -and (git -C $Repo status --porcelain -- mod)) { throw "mod/ has uncommitted changes; commit first so the zip name matches its contents" }

$version = [regex]::Match((Get-Content "$mod\Scripts\core\common.lua" -Raw), 'MOD_VERSION = "([^"]+)"').Groups[1].Value
$name = "PacificTogether-$version-dev-$(git -C $Repo rev-parse --short HEAD)"
if ($BuildLabel) { $name = "$name-$BuildLabel" }
$stage = Join-Path $Repo "dist\$name"
if (Test-Path -LiteralPath $stage) {
    $dist = (Resolve-Path -LiteralPath (Join-Path $Repo 'dist')).Path
    $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
    if ((Split-Path $resolvedStage) -ne $dist -or (Get-Item -LiteralPath $stage).LinkType) {
        throw "Unexpected package staging directory: $resolvedStage"
    }
    Remove-Item -LiteralPath $resolvedStage -Recurse -Force
}
$game = New-Item -ItemType Directory -Force "$stage\game"

if ($UE4SSDir) {
    Copy-Item (Join-Path $UE4SSDir "dwmapi.dll") $game -Force
    Copy-Item (Join-Path $UE4SSDir "ue4ss") $game -Recurse -Force
    Remove-Item "$game\ue4ss\UE4SS.log", "$game\ue4ss\UE4SS.pdb", "$game\ue4ss\Docs", "$game\ue4ss\Changelog.md", "$game\ue4ss\README.md" -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item "$game\ue4ss\Mods\PacificTogether", "$game\ue4ss\Mods\PacificTogetherNative", "$game\ue4ss\Mods\PacificTogetherTest" -Recurse -Force -ErrorAction SilentlyContinue
} else {
    Expand-Archive $UE4SSZip $game
}
# players get no UE4SS console windows; the log still goes to ue4ss\UE4SS.log. The object array cache is on as in the tested zDEV settings.
$ini = "$game\ue4ss\UE4SS-settings.ini"
(Get-Content $ini) -replace '^(ConsoleEnabled|GuiConsoleEnabled|GuiConsoleVisible) = 1', '$1 = 0' -replace '^bUseUObjectArrayCache = false', 'bUseUObjectArrayCache = true' | Set-Content $ini -Encoding ascii

$dst = New-Item -ItemType Directory -Force "$game\ue4ss\Mods\PacificTogether"
Copy-Item "$mod\enabled.txt", "$mod\config.ini", "$mod\Scripts" $dst -Recurse
Copy-Item "$Repo\LICENSE" $dst
$ndst = New-Item -ItemType Directory -Force "$game\ue4ss\Mods\PacificTogetherNative"
Copy-Item "$native\enabled.txt" $ndst
# T08: players get main.dll without the test-only natives, built from this checkout
& "$Repo\tools\build-mod-fast.ps1" -Public -Root $Repo -Out "$ndst\dlls\main.dll"
if ($LASTEXITCODE) { throw "public native build failed ($LASTEXITCODE)" }
if ([IO.File]::ReadAllText("$ndst\dlls\main.dll", [Text.Encoding]::ASCII) -match 'PTNative_Test|PTNative_ReloadLua') { throw "public main.dll still has test natives" }
Set-Content "$dst\version.txt" $name -Encoding ascii  # install.ps1 skips the copy and backup when this matches
Copy-Item "$PSScriptRoot\install.ps1", "$PSScriptRoot\install.cmd", "$PSScriptRoot\README.txt", "$PSScriptRoot\GUIDE.md", "$Repo\CHANGELOG.md", "$Repo\LICENSE" $stage
$paksDst = New-Item -ItemType Directory -Force "$stage\paks"
Copy-Item $coopPak $paksDst -Force

& "$PSScriptRoot\build-app.ps1" -Out "$stage\PacificTogether.exe"
# tar (bsdtar, in Windows 10+) writes '/' separators; PowerShell 5.1's zip writes backslashes, which some unzip tools mangle
$zip = "$stage.zip"
Remove-Item $zip -Force -ErrorAction SilentlyContinue
tar -a -c -f $zip -C (Split-Path $stage) $name
if ($LASTEXITCODE) { throw "tar failed ($LASTEXITCODE)" }
$nexus = "$stage-nexus.zip"
Remove-Item $nexus -Force -ErrorAction SilentlyContinue
$nx = "$stage-nexus"
Remove-Item -LiteralPath $nx -Recurse -Force -ErrorAction SilentlyContinue
$nxBin = New-Item -ItemType Directory -Force "$nx\PenDriverPro\Binaries\Win64"
$nxPaks = New-Item -ItemType Directory -Force "$nx\PenDriverPro\Content\Paks\~mods"
Copy-Item "$game\*" $nxBin -Recurse
Copy-Item $coopPak $nxPaks
Copy-Item "$PSScriptRoot\README-NEXUS.txt", "$Repo\CHANGELOG.md", "$Repo\LICENSE" $nx
$banned = Get-ChildItem $nx -Recurse | Where-Object { $_.Extension -in '.exe', '.cmd', '.bat', '.ps1', '.zip', '.pdb' -or $_.Name -eq 'CustomGameConfigs' }
if ($banned) { throw "Nexus zip would contain files that get it flagged: $($banned.FullName -join ', ')" }
tar -a -c -f $nexus -C $nx PenDriverPro README-NEXUS.txt CHANGELOG.md LICENSE
if ($LASTEXITCODE) { throw "tar failed ($LASTEXITCODE)" }
$zip, $nexus | ForEach-Object { "$((Get-FileHash $_).Hash.ToLower())  $(Split-Path $_ -Leaf)" } | Set-Content "$Repo\dist\SHA256SUMS.txt" -Encoding ascii
$zip, $nexus | ForEach-Object { Write-Host "Built $_ ($([math]::Round((Get-Item $_).Length / 1MB, 1)) MB)" }
