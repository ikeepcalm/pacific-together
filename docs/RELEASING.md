# Releases

Current preview: **0.9.8.4**, protocol **14** (2026-12-30). Version constants live in
`mod/PacificTogether/Scripts/core/common.lua`; the native runtime version is `NATIVE_VERSION` in `dllmain.cpp`.
`ModVersion` in the same file must match. Changes go in
[../CHANGELOG.md](../CHANGELOG.md).

## Visibility and versioning

- Before 1.0, builds are developer/friend previews. GitHub releases stay **draft**, visible only to collaborators;
  1.0 is the first public release. Nexus publishing is a later owner decision.
- Tags use `vX.Y.Z` on `main`; prerelease tags may use `vX.Y.Z-beta.N`.
- Use semantic versions going forward: patches for compatible fixes, minor versions for features or protocol changes,
  major versions for breaking changes after 1.0. Existing 0.0.x previews predate that discipline; milestone IDs do not
  prescribe version numbers.
- Increment `PROTOCOL_VERSION` for wire changes. Both players need matching mod, protocol and game builds. DLC
  compatibility is still a validation gap; the current handshake does not establish mixed-DLC support.

## Release gate

Record the evidence for the candidate commit; implementation alone does not satisfy a gate.

1. Run the full configured regression suite on the merged candidate. Include the summary and explain any missing
   coverage; the suite is the list in `tools/run-suite.ps1`, not every scenario in the repository.
2. New gameplay checks have failing mutations. Core scenarios pass at 150 ms lag and 2% loss through the tunnel.
3. Complete the human full-run playtest and two-account Steam join check. Historical passes do not validate a new build.
4. Update the changelog; verify the game build/hash in [../CLAUDE.md](../CLAUDE.md) and the pinned UE4SS archive hash.
5. Before 1.0, finish the two-hour soak, the firewalled crash-upload proof (test-only natives are out of the packaged DLL since 2026-11-17, T08).

See [TESTING.md](TESTING.md) for commands and [TASKS.md](TASKS.md) for outstanding work.

## Build the preview

Build the native mod first, then run:

```powershell
tools\package\package.ps1
```

The script requires a clean `mod/` tree, `local/pak_patch/PacificTogether.pak` and the pinned **regular** UE4SS zip (override with
`-UE4SSZip`; upstream keeps it in the `experimental` archive release). It produces
`dist/PacificTogether-<version>-dev-<commit>.zip` and `dist/SHA256SUMS.txt`: the folder below with the launcher
`PacificTogether.exe` at its top (`dist/PacificTogether-<version>-dev-<commit>/` is the same package unpacked). The launcher
no longer embeds the package: Defender's ML heuristic flagged the 0.9.0 single exe as `Trojan:Win32/Wacatac.C!ml`.
Check a candidate with `tools\test-launcher-package.ps1 -Installer <zip> -GameExe <tested exe>`.
It copies the existing native DLL; it does not prove that DLL was rebuilt from the current commit.

```text
PacificTogether.exe                 launcher
install.cmd / install.ps1           command-line installer
README.txt / GUIDE.md / CHANGELOG.md player documentation
game/                               payload installed into PenDriverPro/Binaries/Win64/
  ue4ss/                            pinned UE4SS, settings and license
    Mods/PacificTogether/           Lua scripts and version.txt
    Mods/PacificTogetherNative/      dlls/main.dll
```

`...-nexus.zip` is the upload for Nexus Mods: no `.exe`, no scripts, laid out as `PenDriverPro/...`. Do not package the zDEV UE4SS:
its `CustomGameConfigs` names ~57 other games and got the upload reported. `package.ps1` refuses such files.

`PacificTogether.pak` must be installed in `Paks/~mods`: without a `_P` suffix it overrides the stock files only because `~mods` sorts
before `pakchunk*` (UE 4.27.2 `IPlatformFilePak.cpp`); another mod's `_P` pak wins over it. In 0.9.8.4 it is `PT_Coop_P.pak` from
Everelsu's v0.9.8.3 release, renamed, SHA-256
`55ac41e777ab9b224040894348654273fa3ef9f70400501538acab3e483d4653`. After 0.9.8.4 its four `SK_Rogue*` files were replaced with
`tools/pak/pak.py repack` (cooked files in git), SHA-256 `4aea3370b6ce5f9b71f6351a8de775842dd67010e60384a962cb0061de31d934`.
Rebuilding all of it needs UnrealPak and `local/navbuild/cabin.json`
(from Everelsu). On 2026-12-30 every file in it matched a rebuild from the stock game or the cooked files in git, except
`SM_PlayerCar_Interior_01`, which needs that JSON.

The package disables UE4SS's console windows. No test bots ship.
Test-only native functions are gated at runtime by `PT_SCENARIO`; `package.ps1` also builds main.dll with `PT_PUBLIC` (T08), which leaves them out, and fails if they are present.

The installer verifies the game exe hash, backs up saves on the first install of each build and writes the chosen join
address. Uninstall removes the mod's folders and pak, and keeps UE4SS and other mods. Player instructions live in
[../tools/package/GUIDE.md](../tools/package/GUIDE.md).

## Release notes

Include: mod/protocol version, supported game build and exe hash, UE4SS pin/hash, changes, known issues, test summary,
human-playtest results and artifact checksum. Do not label a preview as a public release or turn unrun checks into passes.

Protocol 6 is set by the repository author (PLAN D26). Keep PT1/PT1A and protocol-6 payload compatibility; new capabilities must negotiate support. Ship the matching Lua plus native DLL and the common `LICENSE`. Integration evidence is in [PT10](spikes/PT10-cloud-local-integration.md); selected validation does not replace the full release suite.
