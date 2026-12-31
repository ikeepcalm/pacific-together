# Pacific Together

**Language:** **English** | [Русский](i18n/ru/README.md) | [简体中文](i18n/zh-CN/README.md)

Pacific Together adds online co-op for 2–4 players to *Pacific Drive*. Share one station wagon, swap drivers, and take the host’s save from the garage into the Zone. You can start with the prologue or load an existing save.

**Playtest build 0.9.8.5** · Windows · *Pacific Drive* 1.15.0 on Steam (build 21896301). Everyone in the lobby needs the same mod build.

[Download the mod](https://github.com/ikeepcalm/pacific-together/releases/tag/v0.9.8.5) · [Changelog](CHANGELOG.md)

## Screenshots

![Host and guest survivor models](docs/images/survivors.jpg)

| Guest driving | Thermal Vacuum seen by a teammate |
| --- | --- |
| ![View from the driver’s seat on the guest’s screen](docs/images/guest-driving.png) | ![Teammate holding the Thermal Vacuum](docs/images/coop-tools.png) |

![Two players working in the garage](docs/images/garage-coop.png)

## What you can do together

- **Take turns driving.** Passengers can reach the ignition, shifter, lights, wipers, and radio. The wagon’s fuel, battery, parts, paint, and quirks are shared.
- **Scavenge and work on the car.** Open the same container, loot a Remnant Tombstone, or split up the work at the garage. You can see your teammate use tools, and the mod syncs effects such as crafting sparks and spray paint.
- **Plan a run.** Share junction reveals and rerolls on the wall map. Scans, lore notes, and recordings found by guests go into the host’s Logbook.
- **Play through the story.** Start the prologue together or pick up the host’s campaign. Story events, dialogue, anomalies, and weather are synchronized.
- **Listen to the same radio.** The host can share custom MP3, WAV, or OGG tracks with guests.

The host owns the world and saves. Guests can join through Steam, LAN discovery, or direct IP.

## Install

1. Close the game. Download the ZIP that contains `PacificTogether.exe` and extract it.
2. Run `PacificTogether.exe`, check the game folder, and click **Install mod**. You can also run `install.cmd` from the extracted folder.
3. Launch *Pacific Drive* through Steam. Open **Multiplayer** below **Play**.

The release also has a `-nexus.zip` without the launcher: install it with Vortex or extract it into the game folder. It includes the required UE4SS build.

## Play together

**Steam.** Both players launch the game through Steam. The host opens **Multiplayer → Create lobby**, leaves **Steam** enabled, sets the player limit, and picks a save. The limit includes the host. Guests accept an invite or choose **Join game** from Steam Friends.

**LAN or direct IP.** The host creates a lobby. Guests open **Multiplayer** and select it under **Local games**, or enter the host’s IPv4 address. LAN discovery uses UDP `37779`. For direct IP over the internet, forward UDP `7777` to the host PC.

## Controls

Mod hotkeys can be rebound (up to 2 keys per action) in `PacificTogether.exe` → **Hotkeys** (stored in `ue4ss\Mods\PacificTogether\config.ini`, applied on game restart).

| Key | Action |
| --- | --- |
| **E** on a car door | Get into or out of the corresponding seat |
| **E** on a dashboard control | Use the ignition, shifter, lights, wipers, or radio |
| **Mouse4 / Mouse5** | Ping a spot or outline an item, container, or station (configurable in installer) |
| **H** near a teammate | Patch them up while looking at them (configurable in installer) |
| **E** (hold) / **R** (hold) | Revive a downed teammate / give up while downed (configurable in installer) |
| **J / K / L** | Gestures: Wave / Come here / Point (configurable in installer) |
| **F9** | Open the rescue and session menu (configurable in installer) |
| **F8 / End** | Reset stuck controls (configurable in installer) |
| **Esc** as host | Pause for everyone |

## Known limitations

- The Chrono Dilator is disabled in co-op.
- DLC-only areas with mixed DLC ownership still need testing.
- Shopping lists and pinned recipes are local to each player.

If you find a bug, include the mod version, which player saw it, and what you were doing just before it happened. Logs from both PCs help track down a desync. The main log is at `PenDriverPro\Binaries\Win64\ue4ss\UE4SS.log` inside the game folder. [Report a bug](https://github.com/ikeepcalm/pacific-together/issues)

## Uninstall

Close the game, then click **Uninstall** in `PacificTogether.exe` or run `install.cmd -Uninstall`. Your saves and other UE4SS mods stay in place. The installer backs up existing saves to `Documents\PacificDrive-saves-backup-<date>.zip` by default (customizable in the **Settings** tab) when you install a new build.

## Credits and development

By [ikeepcalm](https://github.com/ikeepcalm) and [Everelsu](https://github.com/Everelsu/pacific-together), whose fork is the basis of 0.9.8. Built on [RE-UE4SS](https://github.com/UE4SS-RE/RE-UE4SS). *Pacific Drive* is by Ironwood Studios. Pacific Together is an unofficial fan mod; `PacificTogether.pak` contains modified game assets.

[License](LICENSE) · [Building](BUILDING.md) · [Development](docs/DEVELOPING.md) · [Testing](docs/TESTING.md) · [Releasing](docs/RELEASING.md)
