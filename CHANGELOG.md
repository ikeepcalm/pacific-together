# Changelog

**Language:** **English** | [Русский](i18n/ru/CHANGELOG.md) | [简体中文](i18n/zh-CN/CHANGELOG.md)

What changed in Pacific Together, in plain words. Newest first. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Builds before 1.0 are previews for the developers and friends.

## [Unreleased]

### Added
- **Multi-language localization (extensible; `ui/lang.lua`, `Scripts/i18n/`, `app/Loc.cs`, `app/i18n/`):** All mod locale tables live under `Scripts/i18n/` (`en.lua`, `ru.lua`, `zh-CN.lua`) loaded by `ui/lang.lua`, and the ARDA installer uses the same structure (`app/Loc.cs` + `app/i18n/{en,ru,zh-CN}.cs`) including translated deployment console output and a custom dark language menu. Covers the in-game Multiplayer menu, F9 rescue/session menu, overlay cancel bar, and gameplay hints (`heal`, `health`, `gestures`, `perf`, `car_sync`, `world`).
- **Installer Settings tab & custom backup folder:** Added a **Settings** tab in `PacificTogether.exe` and `-BackupDir` in `install.ps1` so players can pick a custom save backup folder (defaults to `Documents`).
- **Configurable dual keybinds (`config.ini`, ARDA installer Hotkeys tab):** All 9 mod keybinds (`rescue`, `unstick` default `F8,End`, `ping` default `ThumbMouseButton,ThumbMouseButton2`, `heal`, `revive`, `giveup`, `gesture_wave`, `gesture_come`, `gesture_point`) support up to 2 keys (Primary + optional Secondary) via interactive click-to-rebind keycaps with duplicate checking and automatic Win32 global hotkey conflict detection. Ships a default `mod/PacificTogether/config.ini` that `install.ps1` preserves during repairs/upgrades.
- **Localized story task titles:** Story task rows resolve the game's localized `FText` titles locally while keeping the 5-column `g.rescue.tasks` wire format compatible with vanilla 0.9.8.5.
- **Build tools & i18n docs:** `build-mod-fast.ps1` auto-discovers `ninja.exe` and worktree main builds, and localized documentation lives under `i18n/ru/` and `i18n/zh-CN/`.

## [0.9.8.5] - 2026-12-30 (preview)

Network protocol **14**. The host and all guests need this same version (a 0.9.8.4 player cannot join).
Supports Pacific Drive v1.15.0 (Steam build 21896301).

### Fixed

- **No more crash when you quit:** the game aborted while shutting down, in builds since 0.9.8.
- **Updating by unzipping over an older version works.** Script files left by 0.9.7 and older were loaded instead of the new ones, so
  0.9.8.4 ran half as an old version and most Multiplayer buttons did nothing.
- **The CO-OP LOBBY panel shows in the save list** when you host. It never appeared before.

### Changed

- **Player models:** holes in the body are closed, trousers no longer poke through the jacket, and arms move smoothly between poses.
- "Choose save slot" is now **Host a solo save**, and the save list says that co-op progress is written to the save you pick.

## [0.9.8.4] - 2026-12-30 (preview, not tested)

Network protocol **14**. The host and all guests need this same version (a 0.9.8.3 player cannot join).
Supports Pacific Drive v1.15.0 (Steam build 21896301).

This release brings in Everelsu's fork (0.9.8 to 0.9.8.3 below): the in-game Multiplayer menu, shared storage, downed players and
revives, prologue, story and route map sync, and new car sync. Thank you, Everelsu!

### Changed

- **New .pak name:** `PT_Coop_P.pak` is now `PacificTogether.pak`. The installer removes the old one; if you install by hand, delete it.
- **Cleaner download:** the package no longer carries UE4SS developer files (debugger mods, settings for dozens of other games).
- **Nexus download:** extracts straight into the game folder and has no programs or scripts in it. UE4SS is included.
- **Nickname:** the default name comes from Steam itself; the mod no longer reads Steam's login file.

## [0.9.8.3] - 2026-12-29

Network protocol **14**. The host and all guests need the same build.
Supports Pacific Drive v1.15.0 (Steam build 21896301).

### Added

- **MEGA Route Planner Map Sync v3 (`world/routemap.lua`, `core/net.lua`, `main.lua`):** Full synchronization of `MaxRevealDepth`, per-leg rolled `DestinationRoute` (`URouteProfile`), tombstones, bidirectional junction scanning and rerolling (`g.rmap.act` / `g.rmap.fx`), live details-monitor tab and hovered-junction mirroring (`g.rmap.tbl` / `g.rmap.hover`), and remote wall-map projector/screen lighting without stealing the other player's camera.
- **Ping System v2 (`ui/ping.lua`):** Rebound pings to side mouse buttons (`ThumbMouseButton` / `ThumbMouseButton2`) with smart interactable detection (`CurrentHighlight`, `LineTraceSingle` hit actor, and ray-nearest items/containers/stations), localized object names (`ItemArchetype.Title`, `TextHighlightData.Label`), colored native CustomDepth outlines (Host cyan-blue, Guest neon green) via `M_SelectionOutline_01` that preserve and restore original pre-ping CustomDepth/stencil values on expiry/replacement, and no vertical beam on outlined objects.
- **Radiation Sync v3 (`player/radiation.lua`):** Deferred `BP_VolCascade_Radiation_C` spawning with `LoadAsset` fallback (works in the Garage), bidirectional 5 Hz held-anchor radiation streaming (`g.rad.held`), and client `APlayerCameraManager` actor-location sync so Guest's radiation HUD matches Host natively.
- **Fabricator, Fax Machine, Z.E.T.I. & Garage Breaker Sync (`stations/stations_fx.lua`, `stations/garage.lua`):** Full state and live animation/Wwise sync for `BP_Garage_InventingBench` (tube door open angle, crafted items inside the open tube, blueprint chute, screen), `BP_Garage_Faxmachine` (blinking ready light, message text, shared read progression), `BP_Garage_RouteTuner` (Z.E.T.I. installation and boot sequence), and `BP_Garage_LightSwitch` (ON/OFF power breaker lever and audio).
- **Mid/Late-Game Zone Story Mechanisms (`world/story_props.lua`, `core/net.lua`, `main.lua`):** Bidirectional interaction forwarding and visual state sync for Stabilizer Towers (`BP_BuildingFrame_Closed_Stabilizer`), Observation Tower buttons and facility switches (`BP_Frob_ObservationTower_Button`, `BP_Frob_Base`), Deep-Zone Barrier / Golden Gobbler Charge Arch (`BP_GoldenGobblerChargeArch`), Q06 Multi-Mural (`BP_multiMural`), world audio logs (`BP_Spawn_Resource_Grab_AudioLog`), and story tag triggers (`BP_TagSetterTrigger`).
- **Bidirectional LogBook Sync (`world/progression.lua`, `core/net.lua`):** Guest scans (`C`), lore pickups, and audio tapes now sync Guest → Host (`g.prog.lbadd`, with automatic retry if delivery fails) so both players share every discovery in the authoritative LogBook.
- **Crafting Bench, Garage Cosmetics & Spray Paint Live FX (`stations/stations_fx.lua`, `inventory/storage.lua`, `player/hands.lua`):**
  - 3D crafting audio and sparks (`g.st.craftfx`) across the Garage Workbench, Car Trunk Crafting Mat, and World Crafting Bench.
  - Full bidirectional sync and native visual refresh (`OnItemMounted`/`OnItemDismounted`, lights, and ambient audio) for all garage wall mounts (`BP_Garage_Cosmetic_FramedMount`: posters, neon signs, banners, guitars, trophies), plus `BP_Garage_CosmeticPrinter` and `BP_Garage_CosmeticsStation` screen/button sync.
  - Live 3rd-person spray paint stream (`NS_Cosmetic_PaintSpray` with exact `PaintColor`) and Wwise audio for paint cans, paint strippers, and decals.
- **World Friendly Dumpster Native Animations (`stations/stations.lua`):** Mirrors `Start Chargeup`, `SpawnItemFX` (lid bounce, spotlight, Niagara burst, Wwise SFX), and `FxWindDown` to Guests (`g.st.dumpfx`) without spawning duplicate loot.
- **Remnant Tombstone Co-op Looting (`inventory/storage.lua`):** Registers `BP_Lootable_Tombstone_C.EquipmentContainer` (`NamedItemContainer`) under StorageSync v2.1 (`T:@x,y,z`) with safe Guest container initialization so two players can loot a fallen remnant simultaneously with zero dupes.

### Fixed

- **Transfer Tube & InOutBox Story Package Tray Sync (`stations/stations_fx.lua`, `inventory/storage.lua`):** Replaced Guest `StartLaunching` with visual-only launch smoke/SFX (`g.st.tubefx`), synchronized tray LEDs and `InOutBox` blinking (`g.st.tubes`), and triggered Host `OnItemCountChanged_Inbox` / `OnTransactionEnd_*` whenever Guest directly grabs or deposits story deliveries (e.g. Francis's Z.E.T.I. kit).
- **High-Ping Custom Music & Prologue Car Radio Sync (`vehicle/radio.lua`):** Added half-RTT compensation, adaptive jitter-tolerant seek threshold, faster 3 s custom-track position heartbeats, immediate track-label refreshes, and full Prologue car (`BP_PlayerCar_Intro_C`) radio power, station-skip, and exterior-muffle sync.
- **Version Alignment (`native/PacificTogetherNative/dllmain.cpp`, `tools/package/app/Launcher.cs`):** Aligned native `main.dll` and installer launcher versions to `0.9.8.3` to match Lua scripts.
- **Upgrade Kit & Blueprint Node Preservation (`core/ids.lua`, `inventory/loot.lua`, `inventory/storage.lua`, `stations/stations.lua`):** Serialized `IP_ItemUpgrade` (`:u...`) and `IP_Blueprint` (`:r...`) with colon-safe encoding (`~`) and native `CreateUpgradeItem` / `CreateBlueprintItem` reconstruction so Upgrade Kits picked up, dropped, or stored by Guests never lose their upgrade node and can be installed by both players.
- **Instant 0 ms Garage Upgrade Build Animation (`stations/garage.lua`, `stations/stations.lua`):** Hooked `BP_GarageInstallation_Spawner:On Status Effect Added to Some Item` on both Host and Guest so Upgrade Kit installations play the native `BP_scaffoldAssetBuild` hologram and VFX immediately instead of waiting for the 2.5 s poll.
- **ARC Anchor Insertion Animation & Anchor Light Colors (`player/guestact.lua`, `player/hands.lua`, `player/radiation.lua`):** Hooked `BP_Carpart_Internal_Gobbler:AnchorAdded` for 0 ms bidirectional dissolve animations (`g.act.arcfx`), matched `ANCHOR_LIGHT` to exact `BP_HandManifestation_Anchor:SetupAnchorLight` colors, and turned off the green radiation `PointLight` on mirrored held anchors.
- **Story/Expedition HUD, Oppy Map VO Loop & Radio Interstitial Label (`world/story.lua`, `world/progression.lua`, `vehicle/radio.lua`):** Hooked C++ `BaseDialogueManager:PlaySequence` / `DispatchEvent` with a guest watchdog and synced `*.OpenedRoutePlanner` tags to stop Oppy's Route Planner guide VO from replaying on Guests; synced objective visibility and `UpdateObjectiveVisualList` / safe `ExpandInitialState()` (fixing missing Expeditions objectives/waypoints and the `0x110` join crash); synced `BP_MusicManager:IsPlayingInterstitial()` so `"NOW PLAYING:"` shows `???` on Guests during radio broadcasts; and hid leftover `SM_repair_GodRays` on reset.

## [0.9.8.2] - 2026-12-29

Network protocol **14**. The host and all guests need the same build.
Supports Pacific Drive v1.15.0 (Steam build 21896301).

### Added

- The co-op prologue pauses and shows a ready count before the first guest connects. The host presses Enter to start with the connected players. Everyone must vote with E to skip the opening credits.
- Mirror the garage route planner opening and show native construction effects for upgrades built during a session.
- Replicate anomaly spawns and their native animation, sound and particle cues. Smooth the movement of articulated hazard parts.

### Fixed

- Restore walking, free look and on-foot controls for guests after the prologue crash.
- Clear throttle, brake, steering, headlight and wiper tutorial hints for guests when the host completes them. Guest headlight and wiper changes now reach the host in the tutorial car.
- Guests follow the tutorial car's headlights, wipers, horn, engine shutdown and passage through the wall. The guest runs the level's vacuum shutdown and particle cues locally.
- Guests now arrive on foot at the crash site. Clear the leftover white transition and prevent repeated driver/passenger swaps during wakeup.
- Prevented the guest's loading map from opening an offline garage while reconnecting to the host.
- Ignore delayed wiper updates immediately after a passenger changes the switch. Replicate the off state too.
- Disabled the guest driver camera spring arm sweep and position lag while driving. Reduced high-speed turn prediction. Ignore stale door angles while the driver door is closing after entry.
- Restore displaced bobbleheads and mirror ornaments relative to their mounts on guests, keeping local physics enabled.
- In a new game, the first guest sits on the passenger side during the opening credits and keeps that view when the drive begins. Additional guests get separate rear seats.
- Limited vertical camera lag for guests in both front seats during abrupt car movements and network corrections.
- Joining guests receive the host's active story and journal history sooner. Guest task reports retry until the host shows completion, and reports are matched to the current mission.
- A prologue skip waits briefly for the other player's scene to become ready and expires on map changes. Story scenes wait for streamed actors and verify the sequence asset before playback.
- Keep the driver's seat socket on its current side while occupied and suppress replicated passenger movement that can disturb the seated pose. Added logs for camera offsets and fades during fast turns. The intermittent black frame on hard right turns with nitro has yet to be verified in the Zone.
- Smooth loose item movement on guests and prevent local item copies from generating duplicate spawn reports.
- Keep guest health across map transitions and clear carryover backpack contents, journal entries and upgrades when joining a fresh save without those records.
- Sync dialogue skips in both directions. Use the host's weather presets and suppress independent weather changes on guests.
- Synchronize quirk cures with the host and clear stale station state across map changes.

## [0.9.8.1] - 2026-12-28

Network protocol **13**. Install the matching Lua scripts, native DLL, and unified
`PT_Coop_P.pak` on the host and all guests. Supports Pacific Drive v1.15.0
(Steam build 21896301).

### Fixed

- Patch up only appears for an injured teammate with a recent health report.
- When a guest opens a wreck trunk, the host now plays the lid animation once the lock is cleared.
- Picking up an anchor refreshes the guest's ARC insertion prompt, including after an inactive highlight.
- The thermal vacuum now follows the first-person light and particle timelines through changes of direction. The remote vacuum now uses the original Niagara emitters and game materials with first-person FOV correction disabled for the observer. Missing VFX packages no longer show a floating first-person effect.
- A guest's request to swing a door cannot remove the host's lock. Lock work and electronic unlocks use the remaining resistance, with shared wreck part IDs for trunks and truck parts. Building snapshots include partial lock progress.
- ARC Doc tracks each seated guest's healing and battery cost separately. A guest already receiving native treatment skips the shared tick.
- **Dome Light v3 (`vehicle/car.lua`, `vehicle/upgrades.lua`):** Removed the legacy conflicting `interiorTick()` / `g.up.i` loop from `upgrades.lua` and rebuilt interior dome light synchronization on `car.lua`'s gearbox/ignition model (`M.lastObservedTopLight`, `g.car.anim` `toplight=0|1`, spam-proof coalescer, zero ping-pong).
- **Smooth Guest Driver Door Close (`vehicle/car.lua`, `vehicle/car_sync.lua`):** Stopped `applyState` and `ensureCarBodiesHealthy` from snapping closed doors on the same frame as `AttemptShut()`, added per-slot local close windows (`M.doorLocalUntil`), and guarded `CommandEnterCar` so Host state never fights Guest door swings.
- **Post-Transition Passenger Door Exit (`vehicle/car.lua`):** Added `M.applySeatSideSockets(car, me, seat)` to mirror `TempSocket_Seat`, `TempExitLocation`, `UICollision_ExitHandle*`, `DoorInteriorHighlightMesh`, and `OptionalTriggeringDoorRef` whenever Host or Guest is placed seamlessly into seat `P`/`D` after a map transition (and guarded on `Exit Car`), preventing the first passenger exit from clipping through the closed right door.
- **Car Map Zoom on Guest (`vehicle/car.lua`):** Fixed `guestTick` camera self-heal (`car.lua`) so it only restores `ViewTarget` when stuck on the on-foot pawn, never yanking the camera off `BP_Carpart_Internal_GobblerScreen` when zooming into the map screen.
- **Passenger-Seat Twin-Antenna Box Removed (`vehicle/car.lua`):** Automatically hides `BP_Attach_GoldenGobbler_C` (`SM_CarPart_Internal_GoldenGobbler_01`) on both Host and Guest while keeping full Golden Gobbler upgrade functionality intact.
- **Garage Return Preserves Guest Driver Seat (`vehicle/car.lua`):** Removed the `RB_Garage` exclusion on `M.prevGuestSeat` auto-reenter so returning from a run keeps the Guest seated in the driver's seat instead of ejecting them on foot.
- **ItemsSync v3 World-Item Physics (`inventory/loot.lua`):** Upgraded loose ground-item synchronization to 30 Hz multi-batch binary UDP Frame 7 streaming (`v3.hot`, >16 items safe, 0.5 cm / 0.3° threshold, zero redundant text spam), 60 FPS C++ cubic Hermite interpolation (`v3.remote`), 140 ms smooth takeover blend for Guest throws/drops (zero backward RTT snap), and 80 ms authoritative final settle glide (zero hovering).
- **BioLantern Smooth Glow-Rod Cool-Down (`player/hands.lua`, `inventory/itemlight.lua`):** Preserved the partner's `M_BioBulb` mirror on toggle-off and smoothly faded `light_on` + light intensity over 2.0 s (matching `BP_Tool_Toggle_Biolantern`'s native `off` timeline) both in hand and on `BP_WorldItem_Biolantern`.
- **Garage Radio Reliability (`vehicle/radio.lua`):** Cleared stale per-map `last` / `playing` / `savedVol` state on map load and added a post-load guest grace window so returning to Garage never sends default `gs=0;cr=0;vol=80` intents that turn off the Host's garage stereo or leave volume muted.
- **Simultaneous Anchor Grab Anti-Dupe (`player/visual.lua`):** Added Host-authoritative `claimedAnchors`, instant 50 ms `g.vis.anchortaken` broadcast, and `g.vis.anchordeny` rollback that immediately strips any duplicate `IA_Resource_Anchor_*` from the losing Guest's hand/backpack.
- **Mirror Hanging Ornament Attachment on Guest (`vehicle/car_cosmetics.lua`):** Snaps `BP_CarPart_Hanging_Base_C`'s `HangingMesh` back to `PhysicsConstraint_Tree` before binding to `car.Chassis` (every 250 ms, with >25 cm drift self-heal), fixing ornaments hanging near the ignition key on Guest.
- **Thermal Vacuum T2 3rd-Person Fiery Core & Smooth Light (`player/hands.lua`):** Binds `NS_Extractor2_core`'s `GoalBP` parameter and keeps it active in 3rd person, keeps `SpotLight` at `IntensityScale = 0.0` while idle, and drives native `T2SpinUpStart`/`T2SpinDownStart` (`lightAnim` + `Timeline_0`) so both the red orb vortex and smooth light fade match 1st person.
- **DLC Items in Containers & World Drops (`inventory/storage.lua`, `inventory/loot.lua`, `inventory/itemtint.lua`, `inventory/itemmesh.lua`):** Expanded asset path validation from `/Game/...` to any valid non-Engine Unreal mount root (e.g. `/PDFeature_Fig/...`) so Guests can put DLC items back into containers and sync DLC paints/decals/meshes.
- **Garage Wall Mount Hold-E Anti-Dupe (`inventory/storage.lua`, `inventory/loot.lua`):** Hooked `BP_Garage_Cosmetic_FramedMount:OnItemDismounted`/`OnItemMounted` and `UItemSlot:RemoveItem`/`RemoveAllItems`/`AddItem` so holding `E` to remove mounted garage cosmetics immediately syncs to Host and prevents duplication.
- **Dynamic Thermal Vacuum T2 Plasma Core (`player/hands.lua`):** Added counter-rotating dual-layer fiery core + outer glow halo + internal orb `PointLight` animating continuously at 60 FPS with turbulence breathing, thermal color shift (deep red -> molten orange-gold), and spin/light intensity ramp matching 1st person.
- **Accurate Remote Player Turning & Head Look (`player/survivor.lua`, `player/hands.lua`):** Replicated each player's real camera `ControlRotation` (`g.surv.aim`, 20 Hz) to smoothly align the remote Rogue body, head pitch/yaw, held tools, and flashlight beams with where the player is actually looking (eliminating ALS's ±70° Turn-in-Place capsule lag).

## [0.9.8] - 2026-12-27

Network protocol **12**: requires matching **0.9.8** mod scripts, native DLL, and unified `PT_Coop_P.pak` installed in `PenDriverPro\Content\Paks\~mods` on both host and guests.

### Added

- **Unified single-pak distribution (`PT_Coop_P.pak`):**
  - Merged native car/seating/character patches, cooked 68-bone continuous Rogue player skins (`SK_RogueHost`, `SK_RogueGuest`), cooked native multiplayer menu widgets (`WBP_*`), and native world door bytecode patches (`BP_Door_Single`, `BP_Door_Double`) into a single `PT_Coop_P.pak`.
  - Open **Multiplayer** directly below **Play** on the main menu: newspaper layout with numbered LAN rows, custom LAN lobby names, F1–F6 shortcuts, Steam invite/join or direct IPv4, and native save picker hosting (2–4 players).
- **StorageSync v2.1 (`inventory/storage.lua`, `inventory/loot.lua`, `core/ids.lua`):**
  - Slot-delta, conservation-of-mass synchronization across all shared containers (`I:` garage/trunks/racks/lockers/regenerator, `L:` zone lootables, and `U:` auto-discovered static/DLC containers) with live 50–100 ms updates while both players have the same container open.
  - Per-slot author/revision conflict resolution, atomic intra-container move guard, Guest backpack reconciliation (`g.stor.fix` anti-dupe/anti-loss), physical 2×2/3×2 grid overflow return (`g.stor.grid` + `g.stor.ret`), and per-batch `reqSeq` ACK cleanup (`g.stor.ack`) without RTT self-echo.
  - Added automated 14-scenario Lua 5.4 simulation suite (`tools/tests/test-storage-v2.lua`) and co-op integration scenario (`scenarios/storagev2.lua`).
- **2-Bone Analytical Arm IK, Tool Grips & Liberator Projectiles (`player/survivor.lua`, `player/hands.lua`):**
  - Analytical 2-bone arm IK with finger curl: remote drivers grip the real steering wheel rim, and both arms bend naturally onto the handles of two-handed tools, car doors, panels, wheels, and storage racks.
  - Native `BP_Tool_Target_*_C` tool mirrors (Scrapper T1/T2, Vacuum T1/T2, Impact Hammer T1/T2, Blowtorch T1/T2a) driven by real first-person UE4 animation timelines (`g.hands.pose`) and actual rotor spin speed (`g.hands.spin`), plus visual-only Liberator T1/T2 sticky charges and explosions (`g.hands.shot`) with zero duplicate damage.
  - Automated geometric grip verification scenario (`scenarios/grips.lua`).
- **Native Doors v3 (`world/doors.lua`, `stations/garage.lua`, `PT_Coop_P.pak`):**
  - Bytecode-level directional door opening (`CalcPlayerDotProduct` override) so single and double doors swing away from whichever player opens them.
  - Full lock-state, highlight, and `ActionText` sync on `BP_Door_Single` and `BP_Door_Double`, plus 60 Hz garage roll-up door and wall button (`BP_BackDoorButton_01`) synchronization.
- **Containers, Universal Locks & Garage Stations v3 (`inventory/containers.lua`, `stations/stations_fx.lua`, `stations/stations.lua`):**
  - Multi-hit lock prying/cutting/smashing (`BP_LockedComponent:WorkLock`) and container open/empty visual state sync.
  - Full Garage Station v3 sync: Battery Charger (`MID_ChargeBar`, sparks, lever pull), Matter Regenerator (`BP_Garage_PartIncubator_01` bidirectional container, timeline-aware door, green god-rays, `RECORDING` light, and piano kicks), T1/T2 Matter Deconstructor (`BP_Garage_PartShredder` bidirectional throw-into-hoop laser grab & levitation `g.st.shredthrow`, rate-matched dissolve `g.st.shredrate`, and clean Blueprint Gate reset), real stretching-hose Gas Pump nozzles (`BP_Garage_GasPump` and `BP_Resource_GasPumpBase`) tracked on `hand_r` at 60 Hz, plus Car Repairer, Lucky Junk Heap, Auto-Store Vacuum, In/Out Box, and Transfer Tube.
- **Fast Zone-Gate Crossing Safeguard (`core/transition.lua`):**
  - 3D swept-segment vs. `ExitVolume` AABB intersection (`segHitsAABB`) with cached gate list and Guest `g.trans.gate` fallback so high-speed crossings never miss the zone exit trigger.
- **Weather, Storm, Lights & Anomalies v3 (`world/world.lua`, `world/world_lights.lua`, `anomalies/anommove.lua`, `anomalies/smhost.lua`):**
  - Weather preset sync with `LoadAsset`, 60 Hz storm wall interpolation, garage light switch (`BP_Garage_LightSwitch`) and guest Time-of-Day pause, plus 30 Hz binary UDP anomaly motion (`PTNative_EntityMotionStage`) with 60 Hz C++ interpolation.
- **Redesigned ARDA Installer (`PacificTogether.exe`, `tools/package/app/Launcher.cs`):**
  - Rebuilt the Windows `.exe` installer in Pacific Drive's ARDA / Olympic Exclusion Zone terminal aesthetic with caution hazard stripes, live 4-module installation diagnostics (`GAME BINARY`, `UE4SS + LUA`, `NATIVE C++`, `PT_COOP_P.PAK`), `OPEN FOLDER` shortcut, and dark CRT deployment console.

### Changed

- **Organized Lua module layout (`mod/PacificTogether/Scripts/`):**
  - Reorganized all 73 feature modules into 8 domain folders (`core/`, `vehicle/`, `player/`, `inventory/`, `stations/`, `world/`, `anomalies/`, `ui/`) loaded transparently via `main.lua` (`package.path`).
  - Removed dead legacy modules (`hudmap.lua`, `wheelmotion.lua`) and runtime clutter from the repository.
- **Installer & packaging overhaul (`tools/package/`):**
  - `install.ps1` installs the single `PT_Coop_P.pak`, automatically removes the legacy `PT_Multiplayer_P.pak`, and cleanly replaces `Mods\PacificTogether\Scripts` on upgrade while preserving `nickname.txt`, `player_id.txt`, and user saves.
  - Updated `package.ps1`, `package-full.ps1`, `package-nexus.ps1`, and `test-launcher-package.ps1` for the unified `.pak` and domain folder layout.

### Fixed

- **Ghost floating car parts on Guest (`player/visual.lua`, `player/hands.lua`):**
  - Fixed `visual.lua` scanning Host's `StaticMeshActor` hand mirrors (wheels, doors, panels, roof racks, and Liberator shots) and replicating them back to the Guest as frozen floating props in midair (`hands.isMirrorActor` + full attach-parent chain exclusion including `PDP_MainCharacter`).
- **Matter Deconstructor & Matter Regenerator (`stations/stations_fx.lua`, `stations/stations.lua`, `inventory/storage.lua`):**
  - Fixed `BP_Garage_PartShredder` permanently locking its internal `OnTransactionEnd` Gate on Guest after the first shred (now cleanly re-opened via `OnDispenserEvent`), restored `ShreddedItemMesh` visibility and `EffectLight` scale across runs, and eliminated the 1.4 s Guest-to-Host shred lag.
  - Fixed `BP_Garage_PartIncubator_01` door closing → reopening → closing bounce when Guest deposits a damaged part by reading playing `CloseTimeline`/`OpenTimeline` states instead of stale `DoorOpen`, adding a confirmation grace window, and triggering `CheckHealthState()` immediately on `I:PartsLocker.Incubator.1` sync.
  - Fixed wrong `BFL_ItemPropertyUtilityFns` path in `loot.lua` and `stations_fx.lua` (now uses `ids.bfl()`).
- **Character, tools & grips (`player/survivor.lua`, `player/hands.lua`, `core/session.lua`):**
  - Continuous 68-bone skinned Rogue variants eliminate wrist/sleeve/hood seams; calibrated grips for doors, panels, wheels, storage racks, Liberators, flare guns, BioLantern, flashlights, medkits, and canned food; Plasma Scrapper disc stays anchored to `DrillHead` and idles on remote players; flashlight bulbs and emitters follow the held object.
  - Eliminated orphaned looping Niagara VFX/audio, isolated Host `BP_MainCharacterManager` sprint velocity so Guest running no longer shakes Host's held tool, and fixed duplicate 4-arm/4-leg survivor meshes.
  - The Golden ARC upgrade follows the relocated ARC in co-op; the antenna physics cube stays hidden independently of the visible antenna.
- **Storage & inventory reliability (`inventory/storage.lua`, `core/ids.lua`, `inventory/loot.lua`):**
  - Fixed Guest's first container edit being swallowed due to unseeded `e.map`, prevented overlapping item dupes and UE4 `404-52A` errors (`EmplaceSlot` passes `bAllowOverlap = false`), fixed pipelined `g.stor.ack` `inFlight` cleanup, and eliminated 40–68 ms periodic hitches by caching `partLockers()` and throttling background seeding.
- **Vehicle, transitions, map & stability:**
  - Car simulation stays on the host by default while seated guests can drive smoothly; fixed cabin interaction debouncing (dome light, gear shifter hold-to-shift, ignition), guest map markers and arrow direction, host-authoritative difficulty settings, smooth passenger boarding camera, and guest camera/movement recovery after zone transitions.
  - Search all active IPv4 broadcast interfaces for local games (including behind VPNs), sanitize repeated guest handshakes, mirror garage quest markers and checkpoint lamp colors, and suppress false fall impacts while walking on the stationary car.

## [0.9.7-dev-c077e32] - 2026-12-24

Network protocol **11**: requires matching mod version and `PT_Coop_P.pak` installed in `PenDriverPro\Content\Paks\~mods` on both host and guests.

### Added

- **Native `.pak` passenger & seating overhaul (`PT_Coop_P.pak`, `tools/pak-patch/build_coop_pak.py`):**
  - Full native entry, exit, interior camera, door highlight, and hold-open/close support on both front doors (`SLOT_FrontLeftDoor` and `SLOT_FrontRightDoor`), including doorless entry with the translucent ghost-door outline (`bInteractableWhenEmpty`).
  - Unfolded passenger seat with relocated ARC device and map screen baked directly into the cabin assets.
  - Native passenger-seat input guards blocking throttle, steering, handbrake, and car abilities while seated on the passenger side.
  - Native `CharMoveComp.bEnablePhysicsInteraction = false` so players on foot no longer shove the simulating car chassis around.
- **Interactive cabin & radio polish (`car.lua`, `car_cosmetics.lua`, `radio.lua`):**
  - Two-way interior dome light sync (`SetCarTopLightVariable` + idempotent `TopLightUpdate(true)`), usable from inside the cabin or beside an open door.
  - Two-way bobblehead poke sync (`g.car.bobble`): guests can poke the dashboard bobblehead to apply a real physics impulse and sound on the host (streamed back at 20 Hz), and host pokes play the click sound on guests.
  - Real-time smooth animations for the ignition key (`TL_KeyTurnStart`, jiggle, starter rev, early-release cancel) and gear shifter (`TL_GearBox` + shift sounds) during the interaction instead of snapping after completion.
  - Exact FM radio frequency dial sync (`UMG_HighlightRadioWidget`) so host and guests always see the same station frequency (e.g. `98.7` on both sides) with smooth dial interpolation on channel changes.
- **Co-op gameplay & character systems:**
  - Downed/revive system (`health.lua`, `heal.lua`), car quirks sync (`quirks.lua`), survivor gestures & driver hands on the steering wheel (`gestures.lua`, `survivor.lua`), route state & teleport FX sync, dashboard screens sync, and localization support (`lang.lua`).
  - In-game session management in the **F9** menu (`[9] Session`): view role, transport/Steam lobby, tunnel ping/jitter, connected guests, kick a guest cleanly, and close/reopen the session to new joins (`session.lua`, `steam.lua`, `rescue.lua`, scenario `sessionctl`).
  - Native Steam DLC query (`steam.cpp`: `PTNative_SteamDlcs` via optional `ISteamApps`) and optional `dlc=` handshake field in `session.lua`, warning the host on join when installed DLCs differ.
  - Expanded guest tutorial task reporting in `story.lua` to cover `BPMT_PlayerInCar_C`, `BPMT_HasLogEntryBeenScanned_C`, `BPMT_CraftedItem_C`, and `BPMT_CarPartInstalled_C`.
- **Native C++ transport & motion lanes:**
  - Binary unreliable motion lanes: car (`car-motion-bin`, frame 4, 57 B), wheels & suspension (`wheel-motion-bin`, frame 5, 144 B), batched cosmetics & antenna (`cosmetic-motion-bin`, frame 6, 113 B), universal entities & loose items (`entity-motion-bin`, frame 7), and batched doors/hood/trunk (`door-motion-bin`, frame 8, 161 B).
  - Dedicated 2 ms background C++ network pump thread (`transport.cpp`), hybrid Steam + Direct-IP UDP sideband (`direct-udp`), C++ pre-hook blocklist, O(1) actor index (`objindex.cpp`), and native Wwise `AK::SoundEngine` query & seek (`wwise.cpp`) for ~350 ms built-in radio track sync.
- **Packaging, tooling & tests:**
  - `package.ps1` and `install.ps1` now bundle, verify, install, and uninstall `PT_Coop_P.pak` alongside UE4SS and the native DLL; added `-UE4SSDir` and `-AllowDirty` flags to `package.ps1` for local packaging.
  - Manual GitHub Actions release workflow (`.github/workflows/release.yml`, `workflow_dispatch` only), local garage quick-launch (`tools/play-garage.cmd`), and automated native-seat & dashboard co-op test scenario (`test/PacificTogetherTest/Scripts/scenarios/nativeseats.lua`).

### Changed

- Removed ~1,800 lines of legacy Lua seating/camera workarounds (`car_hostpass.lua`, `car_boarding.lua`, `car_sway.lua`, `navigator.lua`, `passenger.lua`) in favor of `PT_Coop_P.pak` native seating.
- Refactored `car.lua` into focused submodules: `car_wheels.lua`, `car_cosmetics.lua`, `car_doors.lua`, `car_drive.lua`, and `car_motion_lua.lua`.

### Fixed

- **Seating & exit stability:**
  - Enforced occupied-seat locking (`g.car.occ`, `g.car.seatAck`, and side-aware `CommandEnterCar` muting) so two players cannot sit in the same seat.
  - Fixed car flipping on guest exit (host now detaches and moves the guest outside the chassis before re-enabling collision), guest hovering mid-air on exit (lowered park Z and accept `Walking`/`Falling` landing modes), and exit-door `FadeToBlack` lockups.
  - Fixed bolted side fenders/panels falling off when a guest takes the driver's seat (`guestauth.lua` now restricts `BP_Panel_Base_C` physics wake to `SLOT_Hood` only).
  - Fixed dashboard wiper/headlight toggles being reverted by delayed host snapshots, inverted gearbox animation direction, ignition turning back on when switched off, and dome light flickering.
- **Motion, networking & stability:**
  - Fixed `car.lua` host tick throwing `attempt to index a boolean value` every 250 ms after a guest disconnects or is kicked (`valid(o)` now rejects booleans).
  - Upgraded `CarMotionEngine` (`car_motion.cpp`) and `WheelMotionEngine` (`motion_bin.cpp`): real `rtt_jitter` ingestion, asymmetric min-filter clock PLL with >0.5 s pause/hitch re-anchoring, FPS-independent fast-attack/slow-release jitter buffer, anti-overshoot clamped Hermite splines, teleport snap protection, damped extrapolation, and smooth 85 ms error-decay recovery.
  - Unified car motion timestamps onto native QPC (`PTNative_QpcNow`), stopped the 4 Hz `g.guestauth.car` RPC heartbeat from polluting active 30 Hz binary streams, and forwarded the guest driver's real velocity when relaying to 3rd/4th players.
  - Unreliable motion datagrams now broadcast to all mapped peers (fixing 3–4 player lobbies where `g_key_to_fake.size() != 1` previously dropped datagrams).
  - Fixed guest death-latch edge case in `health.lua`, suppressed `NextInterstitialTimer` on guests in `radio.lua`, and hardened `perf.lua` against streaming/map-unload crashes.
  - Lit flares and the crude flashlight show their light and burning effects to the other player, including after being dropped and when they burn out; the guest's car antenna follows the host's cosmetic physics instead of drifting away.

## [0.9.7] - 2026-11-20 (preview, not yet hand-tested)

Network protocol **10**: everyone needs 0.9.7 (a 0.9.6 player cannot join).

### Fixed

- **Missing loot for the guest on a laggy connection:** on a slow or lossy link the guest could miss whole containers (backpacks,
  crates) the host has, for the rest of the zone. The guest's loot list no longer drops lines while it is still working through them.
- **Guest death noticed late:** a guest killed right after arriving in a zone could wait up to 80 s for the death screen and
  respawn. It now comes within a few seconds. A guest who is merely low on health is not treated as dead.
- **Blacksmith:** it slams for both players (it only stalls inside a safe area, as in single player).
- **Abductor:** besides the car it also hunts loose items and throws them, as in single player.
- **Nudge pad:** a guest who walks onto one is launched in an arc toward a nearby anomaly, like the host, not straight up.
- **Bollards:** a spawned Bollard faces the same way on the guest's screen.
- **Pickpocket:** it reaches for a guest from as far as it reaches for the host (1500 instead of 1200).
- A host crash when an anomaly the Blacksmith spawned vanished mid-update is guarded against (not proven by a test).
- A guest error on zone loads that could leave stale visual copies behind is guarded against.

### Known issues

- The Interloper (DLC) is not tested: it cannot be spawned in the test world.
- A guest leaving the car while the host drives fast sometimes does not land beside the car (also in 0.9.6).
- In a test that spawns every anomaly at once, the guest crashed in 1 of 3 runs (seen before 0.9.7 too; cause unknown).

## [0.9.6] - 2026-11-18 (preview, not yet hand-tested)

Network protocol **9**, as in 0.9.5; everyone needs 0.9.6 (the mod version must match).

### Fixed

- **Anomalies frozen in co-op:** in a hosted game many anomalies never got past their first step, for the host too. Affected:
  Can Opener, Blacksmith, Titan's Bone, Bubblegum Buddy, Ticking Tumbler, Bollards, Pufferfish, Abductor. They now behave as in
  single player.
- **Abductor:** it hunts the car and drags it, and the guest sees the grabber, its cable and the car move with it instead of a
  grabber sitting on the ground.
- **Can Opener:** the saw runs its track and cuts for both players; the guest sees the blade move.
- **Tourists:** a guest's kick explodes a Tourist (the host's game applies the kick). A thrown item reaches the host in flight.
- **Bunnies:** the guest's bunnies stay where the host's are, and a bunny leaps at and bites a guest near it.
- **Moving parts for the guest:** Titan's Bone spears, Bollards, Bubblegum Buddy, the Ticking Tumbler and the Minuteman show their
  movement on the guest; Lightning Squall strikes and meteors appear for the guest when they hit, not a second later.
- **Double damage:** a host standing in an acid or electric cloud together with the guest no longer gets the guest's copy of
  the hits on top of its own.
- **Detailing:** a cosmetic the guest fits at the Detailing station goes on the shared car.
- **Tinker:** a hint the guest buys is paid once from the host's anchor energy and shows for both.
- A guest crash seen in long test runs while containers stream in is guarded (not proven).

### Known issues

- The Blacksmith rises but never slams (for host and guest).
- The Abductor drags the car along the ground; it does not go after loose items.
- Spawned Bollards can face a different way on the guest's screen.
- The Minuteman pops up for the guest instead of rising, and vanishes instead of sinking.
- A thrown item did not explode a Tourist in tests, for the host either.
- Long automated runs found no crash today, but the earlier guest loot crash is only guarded, not proven fixed.

## [0.9.5] - 2026-11-17 (preview, not yet hand-tested)

Network protocol **9**, as in 0.9.4; everyone needs 0.9.5 (the mod version must match).

### Fixed

- **Trunk after a junction:** the guest's trunk keeps its cells and items after travel and after a Tier 2/3 trunk upgrade
  (no more empty grid until a rejoin, no items spilling).
- **Energy after a run:** an anchor the guest feeds into the ARC is now banked as garage energy when the run ends.
- **Duplicated loot:** taking an item right after opening a container no longer leaves a copy for both players.
- **World stations for the guest:** the Lucky Junk Heap (friendly dumpster) works for the guest and both see the prizes; the
  repair (Health) shelter and acid puddles show for the guest.
- **Jumper on the charge port:** a guest charging the car through the charge port charges the host's batteries.
- **Leaving the car after a junction:** the guest can get out about a second after the car arrives instead of waiting up to
  half a minute.
- **Repairs and part swaps** a guest makes right after joining are no longer undone by the host's car state.
- **Tutorial:** the guest opening the route planner or looking at mechanic mode ticks the host's objective.
- **Anomalies when you split up:** a guest far from the host now gets bunnies, bounce pads and nudge pads like the host does
  (Spark Towers, grabbers and part stealers already did).
- **Smoother sessions:** less Lua work every frame for both players (foliage, loot, hazards, parked car); the guest's logged
  Lua time dropped about a fifth in tests.
- Two crash-like errors seen in long test runs while new areas stream in are now avoided (not proven on real hardware).

### Changed

- Release builds leave out the test-only native functions.

### Known issues

- Long automated runs still crash now and then on the guest while a new area streams in (loot tick); the crash marker now names
  the exact step, please send the crash folder.
- The guest's charge-port jumper works only some of the time in tests.

## [0.9.4.1] - 2026-11-16

Network protocol **9**, as in 0.9.4; everyone needs 0.9.4.1 (the mod version must match).

### Fixed

- **ARC screen from the driver's seat:** the screen between the seats is turned toward the driver, so opening it shows the whole
  screen instead of the back of the driver's seat covering most of it.

## [0.9.4] - 2026-11-16

Guest experience: shared radio, maps, guest driving, doors. Network protocol **9**: everyone needs 0.9.4; a 0.9.3.x player cannot join.

### Added

- **Map in the corner:** while you sit in the car in a zone, the ARC screen's map shows in the bottom-right corner (view only),
  so the driver still sees it with a passenger in the seat. Your partner's waypoint pin shows on it in their colour.
- **Route map for the guest:** when the host drives into a junction and picks the next route, the guest sees the same route
  map (read-only); it closes when the host confirms.

### Fixed

- **Radio:** the host's custom songs no longer restart or skip every few seconds after a guest joins. The guest now plays the
  host's custom song from the host's position (kept within about a second), and a guest with their own custom music folder no
  longer hops through their own songs while the host plays a built-in track.
- **Guest driving:** driving into a junction with the guest at the wheel now starts the transition (the game used to park the
  car). Getting out of a moving car puts the guest beside the car where it is now, not back where E was pressed; above about
  5 m/s E waits until the car slows. One E press no longer gets out and straight back in. Pressing start while the engine is
  starting finishes the start instead of sticking.
- **Battery jumper:** a guest using the jumper on the car's charge port now charges the batteries.
- **Doors:** car doors and the hood close with a swing and the game's own sounds on the guest; the garage doors play their
  start/stop sounds.
- **Scrapping:** a guest scrapping a part sees its health drop hit by hit instead of 100 % until it breaks.
- Host log: car part health hooks no longer raise thousands of errors per session.

### Known issues

- The trunk can have no grid for the guest after a zone change until they rejoin.
- The corner map slightly overlaps the bottom of the status text at 1080p.
- Not tested yet by hand: the guest route map's look and Esc on it, the radio over a real VPN, guest at the wheel through a
  junction with the host as passenger.

## [0.9.3.2] - 2026-11-14

Host performance and a song transfer bar. Network protocol **8**, as in 0.9.3.1; everyone needs 0.9.3.2 (the mod version must match).

### Added

- Custom radio songs: while one travels to a player, a small bar in the bottom right shows "Receiving song: <name>" (the host
  sees "Sending song: <name>" with the slowest player's progress).

### Changed

- Less host stutter: the loot checks that held a host's frame for 23-35 ms at a time now do at most 4 ms per tick and continue
  on the next one; the car, the player list and the game's feedback system are looked up far less often.
- The performance log (`PT|perf`, once a minute) lists every part of the mod that took more than 10 ms, not only the top 8, and
  names any step of the zone props mirror that takes over 8 ms.

## [0.9.3.1] - 2026-11-14

Preview for 3-4 player testing. Network protocol **8**: everyone needs 0.9.3.1; a 0.9.3 player cannot join.

### Added

- 3-4 players: the Steam lobby takes a host and up to three guests. Every guest sees every other player, their held tool,
  their health under the name tag and their map marker (the host passes each guest's own state on to the others). Heal
  (H) patches up the player you look at. The third player rides on the rear seat behind the driver (next to the ARC body);
  a fourth stays outside and gets "The car is full". The host's loading screen waits for every guest. Feed lines name the
  player who did it.
- Performance mode is automatic by default: when your FPS stays under 25 for 30 seconds it switches on by itself, and switches
  off again (for 10 minutes) if it did not help. F9 5 cycles automatic, on, off; your own choice always wins. (A player who
  toggled it in an earlier build has that choice saved: press F9 5 until it shows "auto".)
- F9 8 (host): co-op weather on/off. Off gives the game's own weather at midday, to compare FPS with the darker co-op weather.

### Changed

- The mod's text matches the game's HUD: the same cream as the health box and key prompts, no teal or green, a lighter shadow.
  Name tags too. The heal hint is a key box like the game's own prompts ("H" in an outlined box, then "Patch up <name>").
- The "Pacific Together <version>" label only shows in the main menu, for 10 s after a load and with the F9 menu open; the
  session status line stays.
- A guest who joins later sees the other players' map markers at once.

### Fixed

- The loading screen's "WAITING FOR HOST..." ran off the right edge of the screen; the box now grows to the left.
- The host's loading screen after a zone change waited about 30 s for the guest since 0.9.1; it now lets go once every guest's
  character is in and its clock synced (about 1-4 s).
- Loot with more than one guest: a dropped item could be taken over by the wrong guest, a guest joining while another got
  the full item list only got its tail, and loot stopped flowing to the others when the first guest left.

## [0.9.3] - 2026-11-12

Convenience build for the evening session. Network protocol **7**, as in 0.9.2. Both players need 0.9.3; a different
mod version refuses the join.

### Added

- Guest driving, guest-side (experimental, **off by default**): the guest turns it on with F9, then 7. When the guest
  sits at the wheel in a zone, the guest's own game then runs the car's physics, so the car answers the keys at once with
  no ping delay, and the host's car follows. Leaving the wheel, the host taking it, or a dropped connection hands the car
  back to the host. In the garage the host still runs the car. **While it is on, the host must not sit in the passenger
  seat: the car gets launched** (not fixed yet). Crash damage and anomaly pushes do not reach the car while the guest drives
  this way. Doors open and shut normally (an early build tore them off).
- Own map marker for each player: both of you can place a waypoint and see both. Host blue, guest green, on the map pins
  and the partner-position icons.
- Heal hint: "[H] Patch up <name>" under the crosshair, only while you look at your partner within reach and the heal is ready.
- FPS in the log: `PT|perf fps` once a minute with the number of players, to track slowdowns while hosting.

### Changed

- Middle-click ping: the game's own objective marker (stays on screen at the edge, name, item and distance) and a tall
  beam of light at the spot, blue for the host's ping and green for the guest's.

### Fixed

- Breakables the host's car hits now break for the guest at once: signs, barrels, cones, fences, barricades, benches and
  floating rocks (they used to break 5-11 s late without flying). Trees and shrubs fall over on the guest instead of vanishing.

## [0.9.2] - 2026-11-11

Guest driving test build. Network protocol **7**, as in 0.9.1. Both players should use 0.9.2.

### Added

- Guest driving: whoever sits at the wheel drives. The guest gets in by the driver's door (when the host is not driving)
  and drives with W/S/A/D, Space for the handbrake; E on the key and the shifter as before. The host can ride as passenger
  with E on the passenger door, and E on that door again (or E at nothing) gets out. If the host gets in by the driver's
  door, they take the wheel and the guest moves to the passenger seat. The host's game still runs the car, so the guest
  driver feels their ping. Keyboard only for now.

- A seated guest can use the headlights, wipers and horn with their usual keys.
- A second download without the launcher, for Nexus Mods: install it with `install.cmd`. Antivirus scanners on
  VirusTotal flagged the launcher as `MSILHeracles` (10 of 61, a heuristic guess); the mod without it scans clean.
- ARC Doc (the Doctor ARC's car ability) now heals a guest sitting in the car too, at the ability's own rate (10 HP/s),
  and the car battery pays the ability's own price for it (0.4 battery per HP the guest gains).

### Fixed

- Guest driving: the car now speeds up, steers smoothly and reverses on S as when the host drives (the host's own idle
  controls cancelled the guest's throttle every frame, and the steering skipped the game's smoothing). The steering wheel
  turns for the guest, keys react sooner, and the driver's door shuts behind a guest who gets in by it.
- The guest's headlights and dashboard no longer flicker as if the car could not start: they follow the host's car.
- A sealed car now shields a seated guest from radiation as it does the host (the game only counted the host as inside).
- The guest now sees Salamander nest eggs and the other grab clusters the zone spawns (they existed on the host only).
  Each player can harvest a cluster once for now.
- Less stutter on the host near many wrecks (wreck paint and trunk state were re-read every half second), and on the
  guest when radiation zones update.
- Buildings such as the science trailers look the same for the guest as for the host: the guest's copy rolled its own
  foundation, so the stairs could be missing or different, and walking into the trailer pulled the guest back.
- A crash report now names the part of the mod that was running, to find the rare crash after returning to the garage.
- The ARC no longer sits inside the guest in the passenger seat: its screen unit is between the front seats and its body
  (where anchors go) on the rear seat behind the guest. The game puts both on the passenger seat.
- In the garage the guest can now use attachments the host installed on racks (side tanks, roof and seat storage): they had
  no outline for the guest until the next zone.

## [0.9.1] - 2026-11-08

Quick fix. Network protocol **7**, as in 0.9.0. Both players should use 0.9.1.

### Changed

- The download is now a zip: extract it and open `PacificTogether.exe` inside. The 0.9.0 single exe carried the whole mod
  inside itself, and Microsoft Defender flagged it as `Trojan:Win32/Wacatac.C!ml` (a machine-learning guess, not a real
  trojan). The new launcher is a small program without anything packed inside it.
- A joining guest's loading screen waits at most 30 s for the host's world props (it waited 55-80 s); the remaining props
  appear during play, nearest first.

### Fixed

- The launcher no longer fails to open when its unpacked files were left incomplete.
- A guest who dies while sitting in the car is revived in their own seat instead of the driver's seat.

## [0.9.0] - 2026-11-07

Network protocol **7**; the Everelsu fork's additions are negotiated between the two games. Both players should use 0.9.0.

### Added

- Automatic sharing of the host's custom MP3, WAV and OGG radio tracks; guests no longer need to copy matching files manually.

### Changed

- Smoother car movement, wheel rotation, steering and suspension on the guest.
- Passengers use the game's car camera, including bumps, rotational lag and free look.
- Passenger entry and exit use the game's animation curves, right-side door handle and obstacle-aware exit search.
- The bobblehead, hanging ornament and ignition key follow the host's motion.
- Smoother thrown-item movement, preserving throw velocity and rotation.
- The guest's day clock follows the host through loading; time synchronization is confirmed before the loading screen clears.

### Fixed

- Entering before initial world synchronization finishes waits for the host, preventing an unconfirmed local passenger seat.
- Prevented duplicate door items from client-side hinge breakage and part removal during passenger entry or exit. Normal removal outside the car remains available.
- Removed car parts keep their paint and decals in hands, on the ground, after pickup and when installed again. Other players see the same appearance.
- Dropped items and car parts retain health, durability, fuel and battery charge instead of returning to full condition.
- Part lockers and shared containers load their contents on joining and synchronize item placement and changes.
- Abandoned cars match the host's paint, decals, part condition, trunk state and stored-item layout.
- Car doors, hood and trunk follow the host's opening and closing actions. Passengers cannot select the hood or windshield from inside.
- Bushes and small trees cleared by the host no longer remain standing on the guest.
- Lucky Junk Heap interactions, rewards, animations, sounds and lid position follow the host.
- Corrected the other player's bio-lantern light color, intensity and range.
- Prevented repeated custom-song restarts and overlapping radio playback.
- The installer restores missing files. The launcher supports direct launch of the selected copy or launch through Steam.
- Less stutter: the guest's game froze for about a tenth of a second every 2 s for the whole session (wreck parts looking for
  their car body); a few other per-frame and twice-a-second costs on both sides are smaller.
- What the guest does in the first ~40 s of a zone join (taking from a car trunk, scrapping a part, picking things up) is no
  longer lost: it is sent once the guest's world has loaded.
- A new guest sees what is inside abandoned cars' trunks and storage soon after loading instead of up to a minute later.
- F9 > 3 (Reset controls) also clears a stuck ARC screen: interaction prompts, hands and HUD come back.

## [0.8.9] - 2026-11-04

Network protocol **7**: both players need 0.8.9.

### Changed

- The guest's map is the host's: closed junctions, buildings, the gateway and quest markers look the same on both screens,
  and the map is turned the same way (each side used to pick its own north).
- The guest leaves the car through the passenger door; the X key and the "X Exit car" / "E Radio on/off" text are gone.
  **End**/**F8** in the seat also gets the guest out (for a car without its passenger door).
- The guest gets the radio's own outline and panel from the passenger seat (station, track, volume, power).
- The intro movies are skipped while the mod is installed (they come back on uninstall).

### Fixed

- "Wake the main story" (F9) now also starts the next mission, with its task and map marker.
- An old mission's green marker no longer stays on the guest's map.
- The car radio no longer sounds muffled to the guest in the seat.
- The research machine's screen no longer stays white the first time it is opened (a short flash remains).
- The guest sees the host's anchor energy and mechanic XP, so it can research; the energy board beside the machine shows it too.
- A car without a radio no longer causes errors on the guest.
- The guest finds the zone's gateway by its place instead of its name, which differs between the two games (not yet seen in
  a real zone).
- After joining, the guest clears its own lootables a few at a time instead of all at once (aimed at the join stutter; not yet
  checked by hand).

### Known issues

- An upgrade kit printed by the research machine loses its upgrade when the other player picks it up: that copy shows no place
  to install it. Let the player at the machine take and install the kit.
- After "Wake the main story" Oppy does not say the next mission's lines.

## [0.8.8] - 2026-11-02

Network protocol **6** in this integration; optional extensions negotiate support. Both players need 0.8.8. Includes the Everelsu fork's three commits (garage systems, passenger sway
and controls, message lifetimes; native layer rebuilt).

### Changed

- The release is one exe: the launcher carries the whole package and unpacks it by itself. **Install & play** starts the
  game through Steam when Steam is installed.
- **Copy logs** (was Collect logs) packs everything into one Desktop zip: the game log now and of earlier runs, the mod's own
  log of each of the last 10 runs (kept however the game was started; the game's log only ever held the last run), engine
  logs and crashes of the last week, saves, game settings, performance check results and a system summary.

### Fixed

- From the 2026-11-01 friend session (owner as guest; see NOTES "2026-11-02"):
  - The guest no longer "dies" a moment after every junction arrival and gets put next to the car. A likely cause of
    items vanishing from the guest's hands at junctions; not yet confirmed in play.
  - A gateway summoned by the host now shows on the guest's side (beam, lights, sound, map icon).
  - Blueprints the host unlocks mid-session reach the guest's benches and crafting lists without a rejoin.
  - The car radio no longer sounds muffled ("behind a wall") to a seated guest.
  - Guest crash while the host's garage storage changed (expansion install, shredder output): the guest's sliced refill
    stops when the storage it was filling is gone.
  - The launcher's "collect logs" also saves the engine's crash context (native call stack) next to each crash marker.
- Guest responsiveness (owner request 2026-11-02, "playing as a guest is not immersive"):
  - Getting into the car: the guest's walk to the seat starts the moment the door is pressed (driver's door too) and it sits
    down on its own; the host confirms. Before, every entry waited 2.1-2.3 s for the host's walk-in. Without the host's
    confirmation the guest stands up by the door again after 4 s.
  - Scrapping as the guest: the resources that drop stay put. They used to vanish within a second and come back as the host's
    copies a few seconds later.
  - Door keypads (the red lights by locked doors) exist for the guest too, and its press works the host's keypad.
  - The host pulling an ARC anchor: the guest's copy plays the take (sound, fade) at once and stays as a pulled anchor, instead
    of disappearing silently seconds later.
- Delayed car actions and handshake/body-refresh callbacks stop at a world change. A previous passenger exit cannot
  repossess an old character after that controller has received a replacement pawn.
- Message buffers are cleared before map loads; incomplete messages follow controller identities instead of reused addresses,
  and queued messages from expired controllers are discarded.
- Passenger camera sway settles at low FPS instead of amplifying tiny parked-car movements into sustained shaking.
- Passenger ignition and P/D interaction again use the game's native highlight and dashboard selection.
- Passenger look follows car turns while preserving free look, and returns to world-space control after leaving.
- Joining guests restore logbook history quietly; new discoveries still show notifications.
- Remote damage is intercepted before local health and HUD feedback run, preventing the host's red damage frame for a guest hit.
- A seated passenger can interact with the front passenger door to open it and leave on that side.
- Research uses the inventory manager's saved unlock graph instead of transient chart graphs; the guest UI cannot print a second reward.
- Pneumatic-mail inbox, outbox and return queue follow the host; guest tubes do not launch duplicate pickups.
- Loose items receive pitch, yaw and roll, including rotation without translation; guest copies follow host physics.
- Initial connection waiting covers long host loads; increasing address-resolution waiting alone left the game's 60-second cutoff active.
- Healer and Charging boons reach the guest, including remaining power and depletion; guest-local duplicates and resource simulation are suppressed.
- Already replicated anomalies also receive movement and distance-relevance settings. The three replication passes share idempotent setup.
- Lag/loss tests route auto-joining guests through the tunnel; previously only delayed probes used it while gameplay could bypass it.

## [0.8.7] - 2026-11-01

Fixes from the owner's live two-client test of 0.8.6 (each checked by hand on a test pair; zone travel, the Ida trader and
fuel barrels not yet).

### Added

- Performance check (F9 menu, item 6): 10 s of FPS as set and at half resolution tell whether the GPU or the CPU holds the
  game back, with the settings that matter (resolution, DLSS, FPS cap, mirrors), on screen and in the log.

### Changed

- Performance mode is aimed at a CPU-limited PC: the car mirror and the two rain cameras redraw the scene 10 times a second
  instead of every frame, and the render resolution is no longer lowered (it does not help such a PC and looked worse). The gain
  could not be measured on the developer's PC (too fast); the performance check on the slow PC will tell.

### Fixed

- Custom music: both players now hear the same custom song (checked by hand on a test pair, 2026-11-01). The guest plays the
  host's file from its own music folder and checks twice a second that it still does; before, songs kept changing, two
  played at once, or the guest drifted to its own. Songs with accented names play too. A song only the host has is skipped.
- Performance mode moved from F10 (it opened the console) to the F9 menu, item 5.
- Partner heal (H): the message now shows on screen, and healing a partner at full health tells you so instead of using up
  the cooldown.
- The garage status monitor stayed black for the guest.
- The seated guest's key, shifter and car radio did nothing: E reached only the first of two features listening for it. Fixed,
  and the control the guest looks at now gets the game's outline. The ARC screen in front of the shifter no longer takes the E
  meant for the shifter; looking straight at the ARC still opens it.
- E in the garage no longer fills the log with cutscene-skip errors.
- A Scrapper appeared on the host's screen for good once the guest scrapped something on the car.
- The garage battery charger: either player's pull now shows and charges on both sides.
- Radiation areas glowed brightly on the guest's ground while the host saw almost nothing: the guest's copies now match.
- FPS: in a zone the mod's steady work fell from about 2.1 s to 0.9 s a minute on the host and from 1.1 s to 0.55 s on the
  guest (distant wreck parts and resources are checked a few at a time, the host's prop sweep rests 5 s between passes).

### Checked by hand (0.8.6 fixes)

- No crash with both players in the trunk; no Hot Dust trail behind a carried ARC anchor; the guest's Settings, crafting and
  fuel nozzle work; partner heal and performance mode work.

## [0.8.6] - 2026-11-01

Fixes from the second two-hour friend session (friend hosting). Not yet tested by hand; see "Not checked" below.

### Added

- Patch up your friend: look at them up close and press H to give them 40% of their health back, once every 3 minutes
  each. A stopgap while the remaining causes of the host's health drain are tracked down.
- Performance mode (F10): lower render scale, shorter view and shadow distance, thinner foliage, no volumetric fog,
  reflections, ambient occlusion or motion blur. It can run faster than the unmodded game, at a visual cost. It is
  remembered for the next start; turning it off applies your own graphics settings again.
- The guest can turn the car radio on and off from the passenger seat (E while looking at it), and the key and shifter
  are easier to aim at.
- Ida's trader now appears for the guest too (each player's copy has its own stock).

### Changed

- The mod's text uses the game's own HUD fonts, and the F9 rescue menu is a framed card on the left like the game's.

### Fixed

- FPS dropped further the longer you played: the guest smoothed every hazard of the Zone each frame (6 ms a frame after
  two hours), and the host re-read every container and item twice a second (30-40 ms hitches). Now only nearby hazards
  are smoothed, and containers are read when they change.
- Custom music was skipped: the guest's game only knows a custom file once it is about to play it, so the host thought
  the guest lacked nearly all of them. The guest now looks in its own music folder.
- The guest crashed when both players had the trunk open and the other one moved items: the other player's changes to a
  container you have open now wait until you close it (your own changes still go through). If you both move items in
  the same container at the same moment, one of you may see an item come back.
- An unbreakable PC (and radio) appeared in the middle of the garage for the guest: copies of the game's hidden templates.
- The garage fuel nozzle vanished for the guest (and the pump got three nozzles): each player now keeps their own nozzle.
- A trail of Hot Dust behind a host carrying an ARC anchor: the guest's copy of the anchor's radiation now moves with it
  instead of leaving a new field every few metres.
- The host took a 60-point hit out of nowhere: bumps of the host's body in the guest's game are no longer passed on.
- The guest's held Scrapper could stick on the host's screen over the hotbar.
- Items in the car's storage racks and crates are now shared, so they no longer vanish when the next Zone loads.

### Not checked

- Custom music with real files, the trunk crash, the Scrapper on the host's screen and the car rack items were not
  reproduced in tests; they follow the logs. Still open: the guest's Settings crash, crafting disappearing for the guest,
  the charging station not showing "Connected" for the guest, fuel barrels missing for the guest, the guest stuck in the driver's seat after the Sierra mission.


## [0.8.5] - 2026-10-31

### Added

- A new look for the other player: a hooded rogue instead of the crude survivor, with a glowing face on a black mask.
  The host and the guest look different (an amber grin for the host, green round eyes and a zigzag mouth for the guest,
  and different jacket colours), so you always know who is who.
- The other player sits properly in the car: their legs fold into a seated pose when they get in and stretch out again
  when they get out, in both seats. Before, the driver stood in the seat with the legs through the floor.

### Changed

- New README for players: what the mod does, how to install and join, controls, known issues.

## [0.8.4] - 2026-10-30

### Added

- Rescue menu (F9) for glitches and softlocks: teleport to the other player, resync with the host, reset stuck controls,
  and complete a story task the game will not tick by itself (for example Q01's "Take the Anchor"), for both players.
  When a quest is finished but the next one never starts (Q01 to Q015), the menu offers to start it.

### Fixed

- The guest sees the rain again: falling drops and splashes now follow the guest's character, as they do for the host.
- Tools in the other player's hand (Scrapper, Impact Hammer, blowtorch and the rest) are held level at their real size,
  instead of pointing up over the shoulder or jumping around while the other player moved.

## [0.8.3] - 2026-10-30

### Added

- You hear the same scares: whispers, the static ghost, drones, startled birds and the rest now happen for both players at
  the same spot (the host's game picks them).
- One ARC waypoint for both: a waypoint either player places, moves or clears on the ARC map shows for the other too, on
  the map and in the world (the passenger can mark the next turn for the driver).

### Changed

- The other player's name tag stays out of the way: no tag when they stand in plain sight nearby, it shows when they are
  far off or behind something, and their health shows only when they are hurt.
- The overlay no longer narrates what you can see (entered the car, picked up an item, repaired, anomaly hits); it keeps
  what matters to you (the other player loading, your backpack, lost items, connection).

## [0.8.2] - 2026-10-30

### Added

- Co-op weather is spookier: while you play together the host's game keeps the sky overcast (fog, wind, light rain and
  darkness never drop below a floor, the game's own storms still come through), nights last longer and days pass faster,
  a map that loads in daylight starts late in the afternoon, and a storm, heavy rain, darkness or fog rolls in every 5-9
  minutes. Back to normal when the guest leaves.
- Riding as the guest feels like a car: the guest's head sways with the car (back on throttle, forward on braking, out in
  turns, down over bumps).

### Fixed

- The guest sees the rain: falling rain, splashes and the radiation haze were never set up for the guest.
- The car interior no longer shakes against the guest's view at speed (the car was placed a frame after the camera).
- Tools in the other player's hand look like the tools (Impact Hammer, Scrapper and the rest): their real model, size
  and textures instead of a jumble of first-person parts.

## [0.8.1] - 2026-10-30

### Added

- The guest in the passenger seat can turn the ignition key and move the shifter between P and D (P holds the parking
  brake): look at the key or the shifter and press **E** (the hint above the hotbar says which). The host applies it;
  the key turns without its animation and never fails to start.

### Fixed

- The antenna quest (Q01) no longer restarts after every run when the guest takes the anchor: what the guest does
  for a quest step (holding the anchor, carrying an item) now counts for the host's story.
- Radiation around an anchor (Hot Dust) no longer stays on the guest after the anchor is pulled: the guest's radiation
  now follows the host's, including clouds that disappear.
- Direct IP no longer depends on Steam: a different Steam build id (or none) no longer refuses the join, only a
  different game version, mod version or protocol does; the host logs the difference. A guest without Steam keeps their backpack on the host across launches
  through `player_id.txt` in the mod folder, like PDCoopNet. Steam invites work as before.
- The launcher's Install & play starts the game's exe directly instead of through Steam; the installer adds
  `steam_appid.txt` next to the exe (removed on uninstall) so it does not restart itself through Steam.

## [0.0.8] - 2026-10-25

Network protocol **4**: both players need 0.0.8.

### Added

- Map transitions look like a co-op game's: the guest fades out with the host and sees the game's own loading screen from the
  host's map load until both are in; the host's loading screen waits for the guest (60 s at most) so neither sees the world alone.
  Notices: "Host is choosing a route", "Host is travelling", "Waiting for <name> to load".
- "ARC <collected> / <required>" on the overlay in run maps: the device sits behind the seats in co-op, out of view.
- The guest can use the car radio and the garage stereo through the host, and both hear the same track, started together
  on every track change, join and map load. A custom track the other player does not have (matched by file name) is skipped.

### Fixed

- Weather and lighting follow the host on the guest: the guest's sky simulation never took the host's weather changes.
- An anchor the guest pulls is taken on the host too (and one the host pulls disappears for the guest), so it can be
  deposited only once.
- The host no longer takes a 20-60 point hit each time the guest rejoins after a junction (the game seating the guest jolted
  the car on the guest's side and that hit was forwarded to the host). Not reproduced in tests yet.

### Known issues

- Some anomalies are invisible to the guest: the noisy one that repairs the car, and the "tictac" (owner hand play 2026-10-24).
- Radio position can drift within a track (the game has no seek); real custom-music files are untested.
- Tutorial steps done by the guest alone do not advance the host.

## [0.0.7] - 2026-10-24

Network protocol **3**: both players need 0.0.7.

### Added

- Animated survivor bodies; seated legs hidden; Cyrillic name tags.
- Guest Esc menu, loading/seat prompts and fades, and End/F8 control reset.
- Only host Esc pauses both games; the guest sees "Paused by host".
- Host player upgrades, garage-door locks/state, zone buildings/props, radiation, flat tyres, ARC structures,
  broken plasma generators, portals and story pickups reach the guest.
- Spark Towers, landmines, bollards and grabbers respond to guests far from the host.

### Fixed

- Join-buffer overflow: host traffic is paced and bulky messages wait for the guest's character.
  A measured post-junction character delay fell from 48 s to about 1 s.
- Guest seating, safe exit placement and restored walking/collision after junction travel; immediate seat correction
  prevents a respawned guest from colliding with and tearing apart the car.
- Car replication stays relevant when the host drives away, preventing a frozen guest car and unloaded exit area.
- Key handling now runs on the game thread, avoiding concurrent Lua-state corruption and join-time crashes.
- Cached/budgeted synchronization removes repeated zone stalls. Car state is sent at most twice a second;
  measured host car-tick cost fell from 3.9 to 1.0 ms.
- Corrected doubled guest garage-upgrade counts, repeated story lines, oversized Impact Hammer, persistent scrape
  sound and a stale-object crash when a seated guest rejoins.

### Known issues

- Guest-picked anchors can remain on the host and be deposited twice.
- Tutorial steps done by the guest alone do not advance the host.
- Driver-door re-entry showed the driver's pose once in hand play; tests have not reproduced it.

## [0.0.6] - 2026-10-22

### Added
- You see where the other player is: a marker on the ARC map in the car, and a blue marker with their name and distance on the HUD once they are more than 30 m away (closer, the name tag shows).
- Car upgrades show for the guest: when the host fires nitro, the jump rack, the shields or the juke, the guest sees and hears
  them on the car; bigger batteries and fuel tanks grow the guest's gauges too; the interior light follows the host. The
  Chrono Dilator still does nothing in co-op. The guest's car no longer rolls its own quirks.
- The guest's tools work on car parts and abandoned cars: Scrapper and Electric Scrapper, Hammer and Magnetic Hammer,
  Prybar, Explosive Cutter, Blowtorch and putty. The part breaks or heals for both players and its scrap drops once.
- The guest can take parts off the car, install parts, refuel and use the car's storage; the host's car takes the change.
- The garage stereo and the car radio are shared: either player switches them, changes the volume or skips a track.
- Riding along feels alive: the guest hears the engine follow the host's driving and sees the speedometer, horn,
  headlights and wipers.
- Part Stealers go for the guest too: one near the guest on foot takes a random item from their backpack. A Loot
  Creature's push hurts and shoves the guest.
- The guest sees the host's garage stations (fax machine, Part Shredder, Destabilizer and the rest), and the garage
  doors open and close for both players, from either player's button press.
- You see what the other player holds: their tool or item in their hand, their flashlight's beam, a car part they
  carry, and a swing when they use a tool.
- The guest can use the garage stations: the Part Shredder, research, garage upgrades, fabrication and curing car
  quirks. The host's shared materials are spent once and the result shows for both players. Both see the same car quirks.
- Join through Steam: the host's game opens a friends-only lobby, the guest uses "Join game" in the friends list or
  an invite, and names come from Steam (not tested between two PCs yet; joining by IP works as before).
- The guest's journal lists the host's finished missions, and a quest item the guest picks up counts for the host.
- Ping: look at something and press the middle mouse button. Both players see a marker there for about 8 seconds with
  your name, the distance and, for an item or container, its name, and hear a short HUD sound. One ping per player.
- The guest sees the garage's Fig decorations and the paint and decals of the car's parts as the host does. (Copying
  the zone's buildings and props to the guest is built but switched off: it slowed the guest's loot sync too much.)

### Fixed
- The host's game crashed when the host pressed Esc with a guest connected (with "Pause game while in menus" on or off).
  The real cause was the guest's controller on the host having no input object; fixed. The host's pause menu pauses
  the game for both players.
- The garage doors never opened in co-op, so the car couldn't leave the garage.
- A guest who was stuck "dead" after a car door or the game's own kill lost their materials and got no death crate.
  Every guest death now ends in the death crate with crafted items intact, and the guest comes back.
- An item the guest dropped existed twice (one for each player to pick up).
- Loot in abandoned cars' trunks and truck beds wasn't shared.
- Dropped items floated in the air on the guest's screen.
- The guest's repairs and scrapping on car parts snapped back and left ghost items on the guest's side.
- Pressing X to leave the car left the guest stuck inside on their own screen.
- The ARC device between the seats blocked the starter key and some panels; it now sits behind the front seats.
- The overlay moved higher; it overlapped the game's HUD at the bottom right.

## [0.0.5] - 2026-10-21

### Added
- A proper launcher app (PacificTogether.exe) replaces the small window: pick Host or Join, install, uninstall, open the
  log folder, collect your logs into one zip on the Desktop, and read what's new, what is not done yet and how to connect.
- An in-game overlay: "Pacific Together" and its version at the bottom right, the session status with ping, and a short
  feed of what the other player does.
- The launcher shows the build in this download and the build installed in your game.
- The guest's game shows the host's progress while joined: garage upgrades, research, the route on the map and the
  logbook. A failed run costs the guest items too, as it does the host.
- More anomalies act on the guest: Leech leaps, BombRock blasts and Physics Grabbers. Tourists stop while either player
  looks at them.
- The story is shared: the guest sees the host's mission and objectives on the HUD and in the journal, and hears the
  host's radio transmissions and voice lines with subtitles.
- The guest can repair the car with putty, charge its battery, refuel from a fuel can, deposit anchors and pick the
  gateway at the ARC.
- Abandoned cars and their parts are shared; scrapping and siphoning fuel happen once for both. Handed-over items keep
  their durability, fuel and battery. Opened and emptied containers look that way for both players, and garage storage
  is really shared now.
- The guest's backpack is kept by the host and comes back when the guest rejoins. A guest who dies drops their items in a
  crate that either player can loot.

### Fixed
- The host's game crashed when the host opened the pause menu with a guest connected, and the guest couldn't open the
  pause menu at all. Pausing now works: the host's pause menu pauses the game for both players.
- The guest "died" a few seconds after every map change, dropping their backpack as a crate. Fixed.
- A failed run's item loss for the guest could be undone when they rejoined. Fixed.
- An anomaly hitting the guest took the host's health instead of the guest's. It now hurts the guest.

## [0.0.4] - 2026-10-21

### Added
- The guest rides in the host's car: in through the passenger door, smooth movement, out with the X key. Car parts, their
  health, fuel and battery are the same for both players, and the guest's dashboard shows the host's fuel and battery.
- Loot is shared: the guest sees the host's containers and items with the same contents. Taking or putting items in a
  container, the car trunk or garage storage changes it for both. An item picked up from the ground is gone for both.
- The run is shared: the same time of day, weather, instability, storm, gateway and anomalies for both players.
- Each player sees the other's health under their name tag. A guest who dies comes back at the car; the host's run goes on.
- The guest stays out of the story: missions, radio and cutscenes play for the host.

### Changed
- Under the hood: a message channel between host and guest carries all of the above.

## [0.0.3] - 2026-10-20

### Fixed
- The guest's field of view could be squeezed to a narrow slit after joining the host. It stays normal now.
- When the game crashes, the mod now writes down what it was doing at that moment, so a crash report says more.

## [0.0.2] - 2026-10-20

### Fixed
- The host getting into the car no longer drags the guest along with them.
- When the host changes map, the guest follows straight into it without a trip through the main menu.

## [0.0.1] - 2026-10-19

First preview.

### Added
- The guest joins the host by IP address from the main menu (UDP port 7777).
- You see each other's bodies and name tags, in the garage and out on a run.
- The guest follows the host through every map change: starting a run, the gateway home, death, run failure and the host's
  save and quit. If the guest's game drops or crashes, the host keeps going and the guest can join again.
- The host can get in and out of the car.
- Only the host's save is used. The guest's own saves are never written while joined.
- Pausing and the Chrono Dilator no longer freeze the game while a guest is connected.
- The game's crash upload to the developer is switched off while the mod is installed.
- The installer checks your game build, backs up your saves before the first install and can remove the mod again.
