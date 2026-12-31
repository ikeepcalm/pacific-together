Pacific Together 0.9.8.5 - co-op for Pacific Drive
================================================

Play Pacific Drive with a friend: one drives, one rides shotgun, both scavenge.
Release 0.9.8.5: protocol 14. Both players need the same build and unified PacificTogether.pak.
Early access: fully playable, still being polished. If something breaks mid-run, press F9 for the rescue menu.

Both players need this same mod version (0.9.8.5, protocol 14) and the supported Pacific Drive build, v1.15.0 (build 21896301), on Windows.

Features
- One car, two players (up to 4 in a lobby): either player can drive or ride shotgun, use the key, shifter, dome light,
  wipers, headlights and radio. Fuel, battery, damage, parts and storage are shared; both can repair, refuel and swap parts.
- Scavenge together: containers, locks, doors, pickups, abandoned cars, garage storage and garage stations (Battery Charger,
  Matter Regenerator, Matter Deconstructor, Gas Pumps, etc.) are shared; items keep their condition.
- The same Zone for both: weather, time of day, storms, instability, gateways and anomalies.
- One run, start to finish: junctions and the way back to the garage together. Missions, radio, research, upgrades and
  the journal are shared; guests can use garage stations.
- See each other: a hooded body with a glowing face, native animated held tools (Scrapper, Vacuum, Impact Hammer,
  Blowtorch, Prybar, Flashlights, Gas Nozzle with stretching hose), name tag with health, and side-mouse-button pings.
- Your own health and backpack: the guest takes their own damage and radiation; on death their items wait in a crate
  and they respawn at the car. The host keeps the guest's backpack for next time.
- Native Multiplayer menu right on the title screen: join via Steam invites, local LAN discovery, or IPv4 address.
  The host owns the world and save; the guest's own saves are protected.

Install / Update
1. Close Pacific Drive. Extract PacificTogether-<version>.zip to a folder (right-click, Extract All) and open
   PacificTogether.exe inside it. Check the game folder it found. (If downloading the Nexus/Vortex archive without
   PacificTogether.exe, follow README-NEXUS.txt inside it.)
2. Click Install. The installer automatically backs up your saves to Documents\ (customizable in the Settings tab) on first install of a new build, cleanly replaces
   old script layouts, installs the single unified PacificTogether.pak into ~mods, and removes the mod's older .pak files.
   You can switch installer/mod language (English / Russian / Simplified Chinese) and customize all mod hotkeys in the Hotkeys tab.
   Windows may warn about an unknown publisher: More info, Run anyway.
3. Launch Pacific Drive through Steam and open Multiplayer below Play.

Play with a friend
- The host opens Multiplayer below Play, sets the player limit and visibility, then chooses Create lobby and selects a save.
- The guest opens Multiplayer, enters a nickname and selects the host under Local games or enters the host's IP address.
- To use Steam, both players launch through Steam and the host leaves Steam enabled in the lobby settings. The guest accepts
  the host's invite or picks Join game in the Steam friends list.
Run install.cmd from the extracted folder to install without the launcher. Then start Pacific Drive and open Multiplayer.

Controls
- E on the passenger door: get in (guest). X: get out.
- E on the key, the shifter or the radio from the passenger seat: engine on/off, P/D, radio on/off.
- H while looking at your friend up close: patch them up (40% health, once every 3 minutes each).
- F9 menu, item 5: performance mode on/off (for a CPU-limited PC: the car mirror and rain cameras redraw 10 times a second instead of every frame, shorter view and shadow distance, thinner foliage, no volumetric fog; the resolution stays; remembered).
- F9 menu, item 6: performance check (10 s): FPS as set and at half resolution, so you know whether the GPU or the CPU limits; the result is on screen and in the log.
- Mouse4 / Mouse5 (side buttons): ping a spot for your friend (configurable in installer).
- J / K / L: gestures (wave / come here / point; configurable in installer).
- F9: rescue menu (teleport to your friend, resync, unstick controls, complete a stuck story task; configurable in installer).
- F8 / End: unstick controls (configurable in installer; all mod hotkeys support up to 2 bindings). Host Esc pauses both games.

Known issues
- The Chrono Dilator is off in co-op.
- An anchor picked up by the guest can sometimes be deposited twice.
- A few anomalies are not visible to the guest; weather or time of day can differ between the players.
- Tutorial steps done by the guest alone do not count for the host. Mixed DLC between players is untested.

When something breaks
Attach UE4SS.log from both PCs and describe what you were doing at https://github.com/ikeepcalm/pacific-together/issues.
The log is in PenDriverPro\Binaries\Win64\ue4ss. More help is in GUIDE.md. Release notes are in CHANGELOG.md.

Uninstall
Close Pacific Drive and click Uninstall in the installer, or run install.cmd -Uninstall.
This removes Pacific Together's mod folders and PacificTogether.pak (plus its older .pak files). Saves, shared UE4SS files and other mods are kept.
Every first install of a build backs up your saves to Documents\PacificDrive-saves-backup-<date>.zip; to restore, close
the game and extract it over %LOCALAPPDATA%\PenDriverPro\.

Support the mod: https://www.patreon.com/cw/ikeepcalm
Built on UE4SS. A fan project, not affiliated with Ironwood Studios. PacificTogether.pak contains modified Pacific Drive assets.
