Pacific Together 0.9.8.4 - co-op for Pacific Drive (Nexus / Vortex package)
====================================================================

Needs Pacific Drive v1.15.0 on Steam (build 21896301). Every player in the lobby needs this same version.

Install
- Vortex: install this zip for Pacific Drive.
- By hand: close the game and extract the PenDriverPro folder into your Pacific Drive folder, merging with the one there.
- Updating: first delete PenDriverPro\Binaries\Win64\ue4ss\Mods\PacificTogether\Scripts and, if you have them,
  PT_Coop_P.pak and PT_Multiplayer_P.pak in PenDriverPro\Content\Paks\~mods.
Back up %LOCALAPPDATA%\PenDriverPro\Saved first: this package has no installer that does it for you.

What is inside
- PenDriverPro\Binaries\Win64\dwmapi.dll and ue4ss\: UE4SS v3.0.1-1181, unmodified except for its settings file.
  The mod is built for exactly this version. It replaces another UE4SS version if you have one.
- ue4ss\Mods\PacificTogether and PacificTogetherNative: the mod. Source: https://github.com/ikeepcalm/pacific-together
- PenDriverPro\Content\Paks\~mods\PacificTogether.pak: menu, player models and patched car, door and player assets.

Play
Start the game through Steam and open Multiplayer below Play.

Uninstall
Delete the two mod folders and PacificTogether.pak. If no other mod uses UE4SS, also delete dwmapi.dll and the ue4ss folder.
