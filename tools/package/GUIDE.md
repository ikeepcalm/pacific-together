# Playtester guide

Developer/friend preview **0.9.8.5**, network protocol **14**. Both players need the same download and the supported Pacific Drive build,
v1.15.0 (build 21896301). The host owns the world and saves. Mixed DLC ownership is not yet verified.

## Install and connect

Close the game, extract `PacificTogether-<version>.zip`, and open `PacificTogether.exe`. Select the game folder and
click **Install**. Start Pacific Drive through Steam when the installer finishes.

In the game, choose **Multiplayer** below **Play**. Enter a nickname, set the lobby size and visibility, then choose
**Create lobby** and pick a save. The player limit includes the host.

**Steam.** Start both copies through Steam and keep Steam enabled in the host's lobby settings. The guest uses
Steam's **Join game** or accepts an invite.

**LAN or direct IP.** The guest opens **Multiplayer** and selects a session under **Local games** or enters the
host's IPv4 address. LAN discovery uses UDP 37779, and the default game port is UDP 7777. Allow the game through
Windows Firewall on the network used for the session.

To install without the launcher, run `install.cmd` from the extracted download, then start
`PenDriverPro\Binaries\Win64\PenDriverPro-Win64-Shipping.exe` or launch through Steam.
A game or mod version mismatch refuses the join; a different build number is only logged, and such a pair is untested. See `README.txt` for features and known issues.

## Custom music

Both players need the updated Lua mod and native DLL for automatic music sharing. Select custom music on the host as
usual: its currently selected MP3, WAV or OGG is sent to the guest when needed. Wait for **Shared music ready** on the
first download; then the song restarts for both players. The host chooses the music for the session.

Identical local files are reused. Different files with the same name stay separate; the guest's own music is preserved.
The received-song cache keeps at most 256 MB / 64 songs and accepts individual files up to 64 MB. Older peers need the song in
their own music folder, as before. Song timing is approximate; this is file sharing and coordinated playback, not live
audio streaming.

## Controls and playtest

- Either player can drive: open a front door with **E** and get in on that side. Open the door from the seat to get out. From the seat, look at the ignition key, the shifter or the radio and press **E** to start/stop the engine, switch P/D or turn the radio on/off; the radio's panel works as the driver's does.
- New game: **E** skips the opening for both players.
- **Mouse4 / Mouse5** (side buttons) ping; **J / K / L** gestures; **F8 / End** resets stuck controls (all mod hotkeys support up to 2 bindings in `PacificTogether.exe` -> **Hotkeys**).
- **F9** opens the rescue menu when something breaks: **1** teleport to the other player, **2** resync with the host,
  **3** reset controls, **4** story tasks (press a stuck task's number twice to complete it for both; when a quest is done but
  the next one never starts, the list offers to start it). **0** goes back, **F9** closes.
- Host **Esc** pauses both games; guest **Esc** opens their menu.
- Check garage interactions, a junction transition, scavenging, gateway return, death/failure and leave/rejoin.
  Record what you actually saw; automated checks do not cover every interaction.

## Report a problem

Include roles, mod version, time, steps, expected/actual behavior and whether it repeats. A short recording helps.
Use **Copy logs** on each PC to create one Desktop zip with everything: the game's log now and of earlier runs, the mod's own
log of each of the last 10 runs (however the game was started), engine logs and crashes of the last week, your saves, game
settings, performance check results and a system summary (`list.txt` in the zip lists it all). Restarting first is fine.

- Main log: `PenDriverPro\Binaries\Win64\ue4ss\UE4SS.log` (**Open log folder**); per-run copies: `ue4ss\Mods\PacificTogether\run-NN.log`.
- Crash marker: `%LOCALAPPDATA%\PenDriverPro\Saved\Crashes\<crash folder>\PacificTogether-crash.txt`.
- Report modded-game crashes to this project; the mod disables the game's uploader.

## Backups and uninstall

The first install of each build saves a backup at `Documents\PacificDrive-saves-backup-<date>.zip` by default (you can choose a custom folder in the installer's **Settings** tab).
To restore, close the game and extract it over `%LOCALAPPDATA%\PenDriverPro\`.
Uninstall removes the mod's two folders and `PacificTogether.pak`; saves, UE4SS and other mods stay.
