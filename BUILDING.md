# Building Pacific Together

A practical guide to building, packaging, and validating Pacific Together from source on Windows.
For Epic/UE4SS submodule prerequisites and the Lua-only setup, see [docs/DEVELOPING.md](docs/DEVELOPING.md).
For release gates and versioning rules, see [docs/RELEASING.md](docs/RELEASING.md).

## Prerequisites

- **OS:** Windows 10/11 (x64)
- **Game:** *Pacific Drive* v1.15.0 on Steam (build `21896301`, executable hash in [CLAUDE.md](CLAUDE.md))
- **C++ Toolchain:** Visual Studio 2022 Build Tools with the C++ workload (`Microsoft.VisualStudio.Workload.VCTools`) and Windows SDK
- **Rust:** `stable-msvc` via `rustup` (required by UE4SS)
- **CMake & Ninja:** in `PATH` or installed via Visual Studio
- **Python 3:** used to build `PacificTogether.pak`
- **.NET Framework 4.0 `csc.exe`:** built into Windows (compiles `PacificTogether.exe`; no .NET SDK needed)
- **Git:** with long paths enabled (`git config --global core.longpaths true`) and a GitHub account linked to Epic Games for the UE4SS submodule

## 1. Clone and Submodules

Clone into a short path (e.g. `C:\dev\pacific-together`) so UE4SS's nested headers stay under the Windows path limit:

```powershell
git config --global core.longpaths true
git clone https://github.com/ikeepcalm/pacific-together.git
cd pacific-together
git -c url."https://github.com/".insteadOf="git@github.com:" submodule update --init --recursive
```

If you only work on Lua scripts and do not touch `native/`, you can skip the C++ toolchain and follow the **Lua-only setup** section in [docs/DEVELOPING.md](docs/DEVELOPING.md).

## 2. Build Components

### 2.1 Full Native Build (UE4SS + `PacificTogetherNative`)

```powershell
tools\build-native.cmd
```

This configures and builds `native\build\` and outputs `mod\PacificTogetherNative\dlls\main.dll`.
Run this once before using the fast rebuild script below, and again whenever UE4SS, CMake configuration, libraries, or compiler settings change.

### 2.2 Fast Incremental C++ Rebuild

Reuses an existing `native\build` (auto-discovers the main checkout's `native\build` when run from a git worktree, or pass `-MainBuild <dir>` explicitly):

```powershell
# Development build (includes test-only natives)
powershell -NoProfile -ExecutionPolicy Bypass -File tools\build-mod-fast.ps1

# Public release build (strips test-only natives, T08)
powershell -NoProfile -ExecutionPolicy Bypass -File tools\build-mod-fast.ps1 -Public -Out dist\main.dll
```

`tools\build-mod-fast.ps1` locates `ninja.exe` automatically from `CMakeCache.txt` (`CMAKE_MAKE_PROGRAM`), `PATH`, and Visual Studio's bundled directory.

### 2.3 Lua Scripts & Localization

Lua scripts live under `mod\PacificTogether\Scripts\` (organized by feature folder: `core/`, `vehicle/`, `player/`, `inventory/`, `stations/`, `world/`, `anomalies/`, `ui/`) and require no compilation.

- All localization tables live under `mod\PacificTogether\Scripts\i18n\` (`en.lua` as the base/fallback, plus `ru.lua`, `zh-CN.lua`, etc.) and are loaded by `mod\PacificTogether\Scripts\ui\lang.lua`. To add a language, add a file there and register one entry in `LOCALES` inside `ui\lang.lua`.

### 2.4 ARDA Installer (`PacificTogether.exe`)

`tools\package\app\Launcher.cs`, `Loc.cs`, and `app\i18n\` (`en.cs`, `ru.cs`, `zh-CN.cs`) target C# 5 (`.NET Framework 4.0 csc.exe`) and are compiled together with `/codepage:65001`:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\package\build-app.ps1 -Out local\PacificTogether.exe
```

You can render headless UI screenshots to check layout across tabs and languages (`0` Install, `1` Hotkeys, `2` Settings):

```powershell
local\PacificTogether.exe --shot local\install-en.png --tab 0 --lang en
local\PacificTogether.exe --shot local\hotkeys-zh.png --tab 1 --lang zh
local\PacificTogether.exe --shot local\settings-ru.png --tab 2 --lang ru
```

### 2.5 Unified Asset Pak (`PacificTogether.pak`)

```powershell
python tools\pak-patch\build_coop_pak.py --build-only
```

Outputs `local\pak_patch\PacificTogether.pak`.

## 3. Package & Validate

Before running the packager, make sure:

1. `mod\PacificTogetherNative\dlls\main.dll` exists (built from the current checkout).
2. `local\pak_patch\PacificTogether.pak` exists (or Python can build it automatically).
3. The pinned **regular** (non-zDEV) UE4SS archive is present at `local\cache\ue4ss\UE4SS_v3.0.1-1181-g83330635.zip` (hash verified in `tools\package\package.ps1`).
4. Changes under `mod\` are committed (or pass `-AllowDirty` for local test builds).

Build the release archives:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\package\package.ps1
```

Outputs under `dist\`:

- `PacificTogether-<version>-dev-<commit>.zip` — full archive with `PacificTogether.exe`, `install.ps1`, `install.cmd`, `README.txt`, `GUIDE.md`, `CHANGELOG.md`, `LICENSE`, `game/`, and `paks/PacificTogether.pak`.
- `PacificTogether-<version>-dev-<commit>-nexus.zip` — script-free, executable-free archive for Nexus Mods / Vortex.
- `SHA256SUMS.txt` — SHA-256 checksums for both archives.

Validate the packaged zip against an isolated copy (does not touch your game install or real saves):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\test-launcher-package.ps1 `
    -Installer dist\PacificTogether-<version>-dev-<commit>.zip `
    -GameExe "<game dir>\PenDriverPro\Binaries\Win64\PenDriverPro-Win64-Shipping.exe"
```

This checks archive layout, `Scripts\i18n\*.lua`, `PacificTogether.pak`, install/repair/uninstall isolation, save backup creation, `config.ini`, hotkeys normalization, settings persistence, and all languages registered in `Loc.SupportedLanguages`.

For automated in-game scenarios, see [docs/TESTING.md](docs/TESTING.md).

## 4. Troubleshooting

- **`ninja not found`**: `tools\build-mod-fast.ps1` searches `CMakeCache.txt`, `PATH`, and the Visual Studio installation path. Install Ninja or add the CMake/Ninja component in Visual Studio Installer.
- **`csc failed`**: `tools\package\app\Launcher.cs` must stay compatible with **C# 5** (avoid `$""` string interpolation, `?.`, `nameof()`, expression-bodied members, and auto-property initializers), and `build-app.ps1` must keep `/codepage:65001`.
- **`UE4SS zip hash mismatch`**: Use the pinned **regular** `UE4SS_v3.0.1-1181-g83330635.zip` archive (not `zDEV-UE4SS`), matching the SHA-256 hash in `tools\package\package.ps1`.
- **`Filename too long` during submodule checkout**: Run `git config --global core.longpaths true` and clone into a shorter directory path.
