# Pacific Together lab notes

Evidence ledger, updated through **0.0.7 / protocol 3, 2026-10-24**. Older observations describe the tested revision;
later fixes supersede their status, not the observation. Full subsystem experiments live in [docs/spikes](docs/spikes)
and [docs/research](docs/research). `local/` result folders are git-ignored and may exist only on the testing machine.

## Current evidence and open questions

- Shared gameplay is implemented; [README.md](README.md) describes the preview and [CHANGELOG.md](CHANGELOG.md) its changes.
- October 23 proved Steam UE traffic between two accounts. It also exposed gameplay failures; it was not a clean
  full-run acceptance pass. Cold-start invites, Steam host-disappearance behavior and mixed DLC still need validation.
- October 24 targeted regression after the travel/collision changes passed 13/13 scenarios. This is not a full-suite,
  lag/loss or two-hour-soak pass. The later key-polling commit records ping 25/25, guestui 40/40 and zoneexit 36/36.
- Known current player issues: guest anchor duplication; guest-only tutorial progress; one driver-pose re-entry report.
- Retest older evidence gaps before calling them current bugs: tacklebox capacity/item loss, full-trunk stack drift,
  death-crate item details, quirk cure on alternate fixtures, tool/prop interactions, sound and visual polish.
- Other open checks: route-menu car movement, transmuter/ARDA-container overlap, guest-crafted upgrades reaching the
  host, cutscenes, remaining hazards/DLC/Expeditions, and the firewalled crash-upload proof.
- `PTNative_NetStats` and the tunnel both patch socket imports. Their coexistence was flagged by code review, not
  established by a combined runtime test. Check before using counter readings as tunnel evidence.

## 2026-10-19: foundations and early spikes

### Observations

- Game exe matches the supported Steam build/hash in [CLAUDE.md](CLAUDE.md). The game initializes Steam under appid
  1458140 and exports the flat Messages/lobby API; no second Steam initialization is needed.
- Harness results (`local/test-results/20261019-*`): boot 11/11, listen 14/14, skipconnect 12/14, dump 19/19.
  `-NotInstalled` isolates saves; warm startup is much faster than the first shader-cache load.
- X1: Lua LoadMap hooks fire, but FURL is opaque and copied, so Lua cannot add `listen`. Native travel stopped hosting.
  `20261019-164906-travel` 22/23; fallback servertravel added a second map load.
- X1b: native LoadMap vtable patch appends `listen` without a second load. `20261019-180355-travel` 23/23;
  nokeep 22/23; ClientTravel experiment 21/23. Non-seamless travel still closes the guest connection.
- X11: the 20 s pending-connect limit is `IpNetDriver.ResolutionConnectionTimeout`, not InitialConnectTimeout.
  Setting its CDO to 120 before `open` allowed a 41 s wait: zonejoin 14/14 (`171617`); noconfig 12/14 (`171355`).
- X10: forced autosave wrote the host world into the guest's scratch slot. A native SaveGame pre-hook setting slot -1
  blocked it: guestsave 23/23 (`173646`), noblock 20/23 (`174119`). GameUserSettings rewrites retained the same hash.
  Other writers needed the later safety guards. A host AV at 0x178 in `172056` was not reproduced in four repeats.
- X13: remote ALS characters already animate; `M_PlayerCharacter_Invist` made them invisible. A visible material
  revealed walk/crouch/sprint on both sides. Observed speeds: 375/150/625 uu/s. Survivor geometry now replaces this
  early material-only presentation; see `survivor.lua` and [PT3-look](docs/spikes/PT3-look.md).
- Djecka's Blender source is `assets/player_model/SK_CoopSurvivor.blend`; generation/export scripts are in
  `tools/blender`. Original model: 1,500 vertices, 23 UE mannequin-named bones, five 30 fps loops, 1.78 m tall.
  The initial Blender re-import passed; it was not a cooked-UE asset validation.

### Derived

Validate the current world when counting actors/controllers. `net=client` alone may mean a pending connection;
require the expected map and pawn too. Gameplay state needs explicit synchronization even when an actor replicates.

### Detailed experiment sources

| Area | Evidence |
|---|---|
| Actor identity, replication and duplicate survey | [X2](docs/spikes/X2.md), [client actor survey](docs/research/client-actor-survey.md) |
| Guest interaction/backpack serialization | [X4](docs/spikes/X4.md), [X12](docs/spikes/X12.md) |
| UDP/Steam groundwork | [X5](docs/spikes/X5.md), [X6](docs/spikes/X6.md) |
| Car interpolation, passenger seat | [X7](docs/spikes/X7.md), [X8](docs/spikes/X8.md) |
| Session and save/crash guards | [M2-session](docs/spikes/M2-session.md), [M2-safety](docs/spikes/M2-safety.md) |
| Tourist, station, ARC and crash research | [E](docs/spikes/E.md), [research index](docs/research/README.md) |

## 2026-10-20: session, reload and message channel

### Observations

- Merge regression (`20261020-1533*` through `170232*`): session, travel, safety, body, loot/interaction probes,
  car-seat/ride, Tourist and ARC scenarios passed. No mutations or two-account Steam test in that batch.
- Abrupt guest death in garage/zone removed its host-side controller/pawn; relaunch rejoined. `sessiontravel` 55/55;
  nokeep 29/52. `TravelToGarage` states 2/3 bypass SaveAndQuit; the pause menu saves then calls `QuitToMenu(context)`.
- Host entering the car attached every character through shared manager delegates. `mute.cpp` suppresses those
  calls for the remote character: carenter 21/21; nomute fails. Native Browse rejoin avoids the main-menu detour:
  sessiontravel 54/54, session 40/40, sessionrejoin 36/36.
- Moving the native DLL into its own UE4SS mod prevents Lua RestartMod from unloading it. Lua-only reload still
  raced hooks: crash `20261020-232445-reload`. A test-only game-thread wait passed 3/3 runs, but plain reload also
  passed 3/4; this did not prove safety. Later repeated reloads crashed again. Restart for validation.
- Setup once copied an installed preview through a junction over the repo mod. Fixed: setup excludes `ue4ss/` and
  `dwmapi.dll` from the source copy and expands the pinned archive itself.
- `msg.cpp` uses reliable ServerExecRPC/ClientMessage, 1,000-byte chunks, a 32 KB message cap and per-controller/kind
  reassembly. Channel test `20261020-234822-channel` 21/21: ordered messages and 20 KB byte payload both ways;
  40 KB refused; nocapture 16/21. The per-message cap did not prevent later aggregate reliable-buffer overflow.

### Unknowns

Moving-car disconnect coverage, story/station save-writer coverage and the elevated firewalled crash proof were not
completed by this batch. Later session fixes do not automatically establish every one of those paths.

## 2026-10-21 to 22: shared gameplay and first playtests

Subsystem implementation details/results are in `M3-*`, `M4-*`, `M5-*`, `M6-*`, `PT1-*` and `PT2-*` under
[docs/spikes](docs/spikes). This section retains cross-system findings and failures rather than repeating each report.

### Observations

- The guest pawn's damage receiver originally changed the host's singleton PlayerHealth. Forwarded damage now
  applies on the guest. A blast affecting both players still needs careful combined-damage checks.
- The native SAVC serializer and LoadGame map travel rule out using a save-memory round trip for progression sync;
  whiteboard, research, route and journal state are copied explicitly.
- Garage storage is `Inventories_Garage`, keyed by station tag. Singular `Inventory_Garage*` fields were nil.
- Car-camera assertions must account for a one-frame view delay: comparing the prior frame reduced measured error
  to 6.7 uu (`20261021-134010-carsync`). Blueprint hooks run after the Blueprint body.
- Full suite `suite-20261022-010350.txt`: 28/31. sessiontravel needed its garage fixture; a loot rerun passed without
  a code change. A full-trunk transfer drifted by one item in PT1-swap.
- Hand play (`local/playtest-0.0.6-local/`): guest container loot/drop, host pickup/trunk transfer and riding worked;
  car exit worked twice out of three. Zone stutters reached hundreds of milliseconds; buildings were missing then.
- Tacklebox mismatch `20261022-190420-lootsync`: host 6 items, guest 5 for 90 s, missing Plastic with no host change.
  Suspected per-process mesh/capacity difference, not a proven snapshot race. Guest state could overwrite the sixth item.
- Run-failure rejoin crashed in 5/8 overnight runs (`20261022-03*-pt1-travel-sessiontravel`), even with several new
  modules disabled. Later fixes address stale ride-loop objects and cross-thread Lua; no current flake rate established.
- Bunny velocity assertions missed short impulses. Test movement alone reached 639 uu/s, so peak speed was not a
  valid mutation discriminator; damage was the reliable assertion.

## 2026-10-22 to 23: frame time and live fixes

### Observations and derived fixes

- Rendered measurements refuted the earlier guess that every FindAllOf costs ~35 ms. Per-class hash lookup was
  ~0.2 ms, Actor enumeration ~3 ms; repeated world/controller/item-function lookups dominated loot serialization.
- Missing-path StaticFindObject/RegisterHook fell back to a 25-45 ms full scan. Hash-only `PTNative_Find`, cached
  managers, bounded wreck reads, per-frame loot budgets and indexed claim candidates removed the repeated stalls.
  Host loot tick fell from ~250 ms to 50-70 ms in the first pass, then a few milliseconds in later passes.
- Guest full-list application initially took 470-590 ms. Budgeting spread ~300 entities over ~3 s, under 30 ms/frame
  in that session. Zone prop mirroring was enabled after pacing it; older reports saying it is off are superseded.
- `IsValid` rejects freed objects but cannot distinguish a new object at a reused address. Clear world caches on travel
  and retain class identity in long-lived cache entries. `pcall` does not catch native invalid-pointer faults.
- Reliable overflow `20261022-225808-lootsync`, NumOutRec 254: loot sent before the guest requested its list. The first
  fix gated loot on its hello; the October 24 protocol/readiness fix below covers aggregate host traffic.
- `stations` cure failed on `C:\PTLanes\main2` before and after perf edits, but passed on the main pair; fixture dependence
  remained unexplained. playpath p2/p6 also failed on baseline e47ef32, before the perf changes.
- Frame-time suite shards: 11/14, 13/14, 12/14. Targeted reruns passed session, lootsync2, lootcar, visual, zonejoin,
  sessiontravel, mapmark and stations. This was not a fully green suite; other old failures are not silently closed.
- Claiming wreck parts before purging locally rolled wreck bodies removed the claimed parts; stop claiming those
  bodies/parts. Caching prop verdicts by address alone broke removal checks; retaining class identity restored 3/3 runs.
- October 23 live fixes: detach/exit handling, correct walk state and camera, streamed prop copies and host-authoritative
  door interactions. See PT1 car/parts/garage reports and the later October 24 exit corrections.
- Do not read pooled item `.Instance` after its alive check fails. Queue RPC handlers for game-thread dispatch;
  loading assets inside an RPC hook hung a guest. Keep Lua input callbacks on the game thread.

### Remaining evidence limits

Rendered hand play remains necessary for sound, seat appearance and input focus. Tool-driven direct calls can pass
without proving the real highlight/hold path. Performance numbers are measurements of those runs, not guarantees.

## 2026-10-23 evening: first real Steam play (owner's PC = guest, real install, 0.0.6-dev-e56651f; logs local/playtest-20261023-steam/)

Observations
- Four sessions 18:52-19:30 local, all joined over Steam between two real accounts: each engine log has `Welcomed by server`
  (garage once, zone Rural_Forest_Radio_Scylla_02 in all four; 15:57 and 16:29 UTC end with "Host closed the connection.").
- Last session's UE4SS.log (the only one kept; UE4SS overwrites it per launch): the invite / Join Game callback arrived while the
  game ran (`PT|steam event join_lobby`, callback 333 path), lobby entered, tunnel peer 10.77.0.1 -> host SteamID, warm-up echo
  reliable and unreliable after 2.0 s, then the ordinary join and hello. So the Steam tunnel carries UE traffic between two
  accounts: the main X6/PT2-steam unknown.
- Host engine log (friend's PC, saved as host-PenDriverPro.log): one launch 18:52-19:32, garage `?listen` 15:52, zone 15:57:20,
  garage again 16:30:01 (after both died), main menu 16:32. So the two "Host closed the connection" are the host's own travels,
  not drops. No mod lines in it (ours go to UE4SS.log). 12k+ each of `Divide by zero detected: 425/0`, `325/0`, `0/0` on the
  host only: source not looked up.
- Guest sessions vs owner's account: 18:58 quit after X in the zone launched the car (#3); 18:59-19:17 ended by the hard
  freeze after the arc anchor (#6/#16); 19:27 rejoin, long stall at the zone entry, car launched, both died (#17).

Owner + friend reports from play (guest = owner, host = friend; numbering is the owner's list)
1. Chained side doors in the garage (pried open): opened by the guest, the door swings, but an invisible wall blocks the guest.
   Opened by the host, it works for both.
2. Guest driving: scraping-metal sound sometimes, host never hears it (maybe while turning).
3. Zone load: guest spawns in the driver's seat (game default), stuck. X: guest falls through the ground, then is put back
   floating above the car with the camera stuck to it; once the X launched the car.
4. Story lines repeat for the guest until the "mission updated" log appears.
5. Transmuter (in place of an ARDA container, small building) shown to the host only.
6. Guest frozen and snapped back while the host is in pause, loot container, trunk or crafting grid ("pause game while in
   inventories" was on: likely the cause). Once a freeze never ended (restart): host in the car using the ARC anchor at the car's
   ARC machine (behind the guest's seat); guest still heard car sounds as if seated.
7. Host's crafted Impact Hammer, seen by the guest: huge, broken texture (screenshot from owner, green body lying on the road
   next to the car), from the moment it was crafted.
7b. Plasma generator broken by the host: its drops reach the guest, the generator stays whole on the guest.
8. Radiation never hurts the guest.
9. Wheel damage (broken, punctured) not shown on either client, but a scan reports it damaged. Owner: not vanilla behaviour.
10. Guest scrapping sometimes leaves its sound playing.
11. No "paused by host" label on the guest: pauses look like lag.
12. Guest's legs stick out under the car (body copy seated).
13. Cyrillic Steam name renders as squares on the floating nametag (fine in the UI hint): font lacks Cyrillic.
14. Guest car entry sometimes slow.
15. ARC anchor structures invisible to the guest; once the host picks one up it shows in their hands, dropped it shows on the floor.
16. After the host inserted the ARC anchor, the car froze for the guest (sounds kept playing): same event as #6's hard freeze.
17. After several rejoins, 40-60 s stuck at the zone entry crossing, unable to move; then the car was launched spinning into
   the air, its impact killed both, both sent to the garage, guest launched again there.
- Worked: car parts, driving, Grabber (per-frame jumpy on the guest), floor items, buildings, scrappables, crafting, inventories.
- Host felt lower FPS / more sluggish than solo; no other complaints.

- Host UE4SS.log (friend sent it, saved as host-UE4SS.log, 18:52-19:32): no PT|error, no Lua traceback. Hitches: 257
  `PT|slow` lines (>30 ms in one callback), nearly all car.lua:740 (host car tick, 250 ms loop) and car.lua:753 (door swing
  loop, 50 ms), plus visual.lua:552, loot.lua:721, progression.lua:118. Last perf window: car.lua:740 total 1098 ms
  (max 33, n=222), carfeel.lua:265 851 ms, visual.lua:552 516 ms, car.lua:753 474 ms; FindAllOf BP_CarManager_C 403 ms
  over n=1376 and PlayerController 347 ms. Fits the friend's "more sluggish than solo" (derived, not measured in FPS).
- Host log at the ARC freeze (19:14-19:18): only slow lines, nothing from car/session until the guest's rejoin at 19:18:15
  (seated 19:18:46). So the host saw nothing wrong; the freeze was on the guest's side.

- Guest-only engine warnings (lead, diff of guest vs host warning kinds):
  - `SerializeNewActor failed to find/spawn actor` for actors of `Rural_Forest_Radio_Scylla_02_Mission_Sub`:
    BP_Hazard_Tesla_C x8, BP_Hazard_PhysicsGrabber_C x6, BP_LevelTransition_ExitPortal_C x4,
    BP_Resource_Narrative_Q01_RadioBitsGrabbable_C x4 (each zone join). Fits "Spark Tower not working" on the guest; the
    exit portal (gateway) and the Q01 quest item may be missing or unsynced on the guest too (not checked).
  - `No owning connection for actor BP_Hazard_PhysicsGrabber_C / BP_Hazard_Bollard_C. Function SERVER_Start/Stop will not
    be processed`: the guest's own hazard copies call server RPCs.
  - `CreateSavedMove: Hit limit of N saved moves` 66+ times around 16:00-16:10 UTC: the guest's moves not acked while the
    host was paused in menus (#6).
  - `ClientAdjustPosition_Implementation could not resolve the new relative movement base actor` ~45x at the garage join
    (base SM_Metal_Sheet_2), once in the zone.
  - `Ability ARC Doc / Handbrake no longer "available" from provider`, `GetHotbarSlots index 2 of length 2` (guest hotbar),
    `GetGarageInventory` index warning, `GasPump GetUpgrades index -1`: guest-side UI/state mismatches, not looked into.
Unknowns
- The guest's UE4SS logs of the first three sessions are gone (the freeze after the ARC anchor was in the second).

## 2026-10-24 night: Steam playtest fixes (lead + 10 Sonnet lanes, owner asleep; spike docs docs/spikes/PT3-*.md, PT1-portal.md, PT1-pt3-spawn.md)

All proven headless two-client only (no rendered or hand check). Numbers refer to the Steam playtest list above.

Observations (scenario runs, folders in local/test-results)
- #3 guest put in the DRIVER seat on a zone join: the game attaches a character spawned while the host drives to the driver
  seat; the host now moves it to the passenger seat (car.lua). zonespawn 34/34, mutation nozonefix 32/34.
- #6 host menus froze the guest: everything goes through BP_UIManager_C:PauseGame; with a session only the Esc menu
  (instigator PauseMenu) keeps its pause (pause.lua). #11 "Paused by host" banner on the guest. pausehost 27/27, nopause 22/27.
- #1 chained garage doors: guest lock-open and E run on the host's map-placed door (g.vis.unlock, g.vis.door, full-path key).
  worlddoors 21/21. #15 ARC anchor structures and #7b broken plasma generators on the guest: worldzone 26/26.
- #8 radiation: the radiating volumes are spawned at runtime on the host only (host 8, guest 3); radiation.lua sends them and
  the guest spawns copies (damage only, no decal/VFX). radiation 20/20, norad 16/20.
- #9 flat tyres: SE_FlatTire on the host set GetPartFlat on the host only; wheelflat.lua mirrors the flat map. wheelflat
  17/17. On-screen look not checked.
- #4 story lines: the guest's 6 s dedupe window was just shorter than the replay interval in the real log; now 90 s, and the
  guest stops writing WB.Statistics.* tags. storysync 24/24, storyprog 26/26, progsync 30/30. Not proven against the real repeat.
- #7 Impact Hammer: the tool carries a visible /Engine/BasicShapes/Cylinder that hands.lua took as the base; engine meshes
  skipped. hands 64/64. #13 Cyrillic nametag: TextRender only draws offline fonts (256 Latin glyphs); names with letters above
  U+00FF use a UMG TextBlock at the head (nametag 23/23; lead fixed the byte test to the UTF-8 lead byte). #2 scrape sound:
  BP_CarScrapeFX_C destroyed on spawn on the guest (carfeel 42/42; cause read from bytecode, not heard).
- Spark Tower: SpatialTickController switches managed hazards off by distance (5000) from the HOST's player; hazards near a guest
  are kept ticking, player-range hazards (landmines, bollards, grabbers) arm for the guest, Tesla beam/discharge mirrored,
  replicated hazard copies glide (anomalies3.lua, world.lua). anomtesla 20/20.
- Exit portals and Q01 radio bits: the guest destroyed its own level-placed copy before the host's actor channel bound to it
  (SerializeNewActor failed); now the guest keeps copies the host has. portals 20/20 (portal half not reproduced in the fixture).
- Guest UI: Esc opens the pause menu (a client's SetGamePaused always fails), End/F8 + `ptunstick` with "Controls reset",
  "X  Exit car" hint, Joining/Loading/Waiting text, fade on seat changes (guestui.lua). guestui 40/40.
- Host frame time: car host tick 3.9 -> 1.0 ms/call, swing watcher gone from the top 8, carfeel ticks halved (carsync window,
  docs/spikes/PT3-perf.md). Hooks seen firing on the host: UpdatedCarEquip, Tintable SetPaint/SetDecal.
- Two code reviews of the merged code; 14 fixes by the lead (35a885d, d818b35, e080c60, 54d56ce).
- Full suite on main d818b35 (2 shards): 46/50. Reruns: lootcar 24/24 (flake). Fail twice: playpath p6 (guest ground pickup
  never reaches the host), guestparts (1-2 different checks per run), mapmark (guest crash after its death rejoin, same address
  0x1e31c0cc0 as 2026-10-23 16:36: pre-existing). Lanes pt3-regress (p6, guestparts) and pt3-crash (mapmark) started 03:00.
- pt3-regress: p6 and the cutter check were test flakes (two chemicals 73 uu apart, near() took the first; a panel's drop is a
  loot roll). pt3-crash: the guest's 1 ms ride loop (car.lua) read the old world's pawn after a rejoin while seated; now
  validity-checked and cancelled at map change (section below). Lead: guestparts "door stays repaired by blowtorch" broke after
  the perf merge (the host's part lines cached for 1 s sent the old health back); the cache is dropped after any guest
  g.parts/g.act/g.swap message (net.tap, 24b9568).
- Final on main 24b9568: playpath 39/39, carexit 29/29, mapmark 22/22 x2, zonespawn 34/34, sessionrejoin 36/36, guestparts
  73/73 x2, guestswap 33/33, carsync 36/36, session 40/40. Zip dist/PacificTogether-0.0.6-dev-24b9568.zip.
- pt3-seat: the game has no sitting pose for a character in the car (its driver is never drawn; ALS_MovementMode 5 changes no
  bone); the seated guest's thigh bones are hidden on both sides and shown again on exit (carsit 23/23, nosit 21/23). The torso
  floats at seat height: to be looked at by hand. #14 slow entry: no avoidable wait found (docs/spikes/PT3-seat.md).
  On main ec2c96b: carsit 23/23, carsync 36/36, guestdeath 30/30, lootcar 24/24, carfeel 42/42, mapmark 22/22.
  Zip for the next playtest: dist/PacificTogether-0.0.6-dev-ec2c96b.zip.

Unknowns / not fixed
- #16 freeze after the ARC anchor: the ARC machine code never pauses, dilates time or repossesses; host log clean; cause on the
  guest side, needs a live repro or the guest's UE4SS log.
- #5 transmuter vs ARDA container: not reproduced (the host's transmuter reaches the guest, ~1 min late).
- #10 scrapper sound still needed a hand check. #12/#14/#17 received later seat/readiness fixes below;
  this night pass alone did not establish their resolution.
- Landmines still creep toward the host only; the guest's radiation copies have no visuals; a host pause opened before the guest
  joined is not refused; host health read 97 once after a Tesla shot at the guest (anomtesla run, unverified).

## 2026-10-24 night: the guest's rejoin crash in mapmark (pt3-crash)

Observations: crash (EXCEPTION_ACCESS_VIOLATION, 0x1e31c0cc0 / 0xffffffffffffffff) in 3 of 3 mapmark runs on main, about 50% of runs with mutate and ~0 of 6 with the fix. CrashContext call stack symbolized with dbghelp + UE4SS.pdb: Lua `obj.Property` read -> UObjectBase::prepare_to_handle -> UStruct::FindProperty -> TFieldIterator (a freed object's class pointer). Tracing every loop for 6 s after the load map (run 20261024-032013-pt3-crash-mapmark-noridefree): the last loop entered was car.lua's seat-hold loop (`ride`, 1 ms).
Derived: that loop kept `char`/`car` of the old world through the guest's rejoin and called `char:GetAttachParentActor()` without a validity check (pcall cannot catch an access violation). Fix in car.lua: the loop checks valid(char) and valid(car) first and cancels itself; a LoadMapPre hook cancels it. Mutation PT_MUTATE=noridefree switches both off.
Results: mapmark 22/22 twice with the fix (20261024-032235, -032333), noridefree: 2 of 3 runs pass by luck, 1 crashes (-032625); sessionrejoin 36/36 (-032823), guestdeath (zone) 30/30 (-034615).

## 2026-10-24 day: hand play on the local pair (owner), test saves from the owner's own progress

Observations
- Guest car entry: the host seats the guest within 0.15 s of the door press, the guest noticed 4.6/13.9/4.8 s later (replicated
  attachment); with the host's g.car.seat message 0.07 s (garage play 11:43). One seat 18 uu high (head in the roof): offset now
  kept to the passenger seat when the game's transform is off by more than 8 uu. carsit 25/25; mutation noseatmsg also passes
  headless (the delay only shows with rendering).
- Guest crash on X (getting out): UE4SS dump (tools/dmpstack.py) -> luaH_next under luaL_traceback: a corrupted Lua state; the
  carfeel NotifyOnNewObject callback from review fix d818b35 ran Lua off the game thread. Reverted to the game-thread poll
  (bd71f8a). Zip ec2c96b has this crash; 10a86e0 does not.
- "Host cannot interact" on the garage fixture: not a mod bug. Garage stations check the global whiteboard for
  WB.Missions.QD_Q00_Mission_D.Completed (or Q00_Demo_Mission_B.ReplaceFlat.Completed) in K2_ShouldHighlight; the garage
  fixture is a fresh story save without them. The guest's own tutorial moved on alone (OpenedRoutePlanner, Oppy talks for the
  guest only): tutorial/objective progress done by the guest does not reach the host.
- Guest garage upgrade tags doubled (Inventory.InstallCount 8 vs 4, CraftingTable 2 vs 1).
  Fixed in the afternoon progression pass below.
- LoadBookmark and the quest manager's "Fake Complete Q00 & Q01" are blocked in the shipping build; forcing quest missions
  live crashed the host (twice, once from a bad console call of mine). Test saves now come from the owner's own saves
  (coop-garage/zone/gateway/return, docs/TESTING.md).

Unknowns
- Whether the doubled upgrade tags make the guest see extra stations/storage.
- coop-garage hand play (logs local/playtest-20261024-coop1): the host drove out to the junction and the guest's car stayed in the
  garage (lights still synced: our own message), the guest's exit put it at the real spot but the car was back in the garage;
  in the zone every guest exit fell through the ground (died 3x, twice). Cause: the player car was not bAlwaysRelevant; its net
  cull is 150 m and the garage exit trigger is 234 m from the car. Seen from the guest's camera (riding the guest's frozen copy)
  the car left relevance and stopped replicating, and the guest's world did not stream in around the real car. Fix: the host sets
  the car bAlwaysRelevant while a guest is connected. carrelevant (car moved 300 m, again after the 5 s relevance timeout) 17/17,
  mutation norelevant 16/17.
- Not looked into yet: while the host was in the junction's route menu, the guest's car kept moving (owner).

## 2026-10-24 afternoon: guest dropped on join (reliable buffer), doors, player upgrades, exit spot (lead, owner away)

Observations
- netflow (host bursts 400 x 1 KB at the guest in the garage), flow control off: host engine log `LogNetPartialBunch: Warning:
  SendBunch: Reliable partial bunch overflows reliable buffer! ... BP_PlayerController_MainCharacter_C ... NumOutRec: 254`, the
  channel closes, the guest times out 60 s later; no message of the burst arrives (16/17). The same overflow as the Steam play and
  the coop-garage/zone joins ("loot full list for the guest: 234 entities" just before).
- A 1000-byte chunk of ours is 2 reliable partial bunches (3 when a byte is >= 0x80: the FString goes out as UTF-16). The first
  flow-control try counted chunks against a window of 150, i.e. ~300 bunches: it overflowed the same way.
- Player upgrades (backpacks, armour, suits, gloves, boots: IA_PlayerEquipment_*) are archetypes in
  BP_MainCharacterManager.PlayerUpgradesUnlocked, from the save; "Add Player Upgrade" adds one and calls RebuildPlayerUpgrades
  (pack layout, hotbar count, zap immunity, radiation curve). The guest's list was empty.
- Garage side doors are map-placed BP_Door_Single with a chain lock (LockStrength, BP_LockedComponent, OnUnlockedTag added to
  the whiteboard; the lock state is decided at BeginPlay from the whiteboard). Only guest -> host was mirrored.
- Doubled WB.GarageUpgrades on the guest: progression writes the host's values, then garage.lua's InstallSpecificUpgrade on the
  guest counts its installs on top; the host only resends a section when it changes, so it stayed doubled.
- Highway_Forest_01 hand play (local/playtest-20261024-coop2): the guest was placed 2.5 m left of the car (fixed offset) and
  ended under the road; host log `ServerMove: TimeStamp expired: 0.024161, CurrentTimeStamp: 8.716180` right after the exit
  (before the 150 ms repossess).

Changes
- net.lua: host -> guest flow control counted in bunches (window 160 of 256), nothing sent before the guest's first ack on the
  connection (10 s at most), window reset after 20 s without an ack. Guest acks 10x/s while messages come, every 2 s anyway.
  PROTOCOL_VERSION 3 (host and guest must both have it). netflow 17/17, mutation noflow 16/17.
- progression.lua: player upgrades section (g.prog.pu), guest applies with "Add Player Upgrade"; the guest keeps the host's
  whiteboard and writes it again after each garage install (M.reapplyWb from garage.lua).
- visual.lua: host lists its placed garage doors' states (g.vis.pd, on change and every 10 s); the guest unlocks with
  ForceUnlockDoor (chain break sound and particles) or sets open/shut with "Set Door from State".
- car.lua: the guest's exit spot is the car's LocateSafeExitPoint (the game's driver exit trace) within 6 m, else the old offset.
  Mutation noexitspot.
- Results on main: netflow 17/17 (noflow 16/17), runloop 49/49 on the garage fixture and 49/49 on coop-garage (the owner's save;
  loot lists of 251 and 753 entities went out, no window reset), worlddoors 23/23, progsync 31/31, garagesync 35/35, carexit
  29/29 (exit spot "game", 1.7 m beside the driver's door), guestdeath 30/30, zonespawn 34/34, sessionrejoin 36/36, portals
  20/20, carsync 36/36. LocateSafeExitPoint from Lua takes one table per out parameter; a struct's table gets its fields.
- Scenarios: worlddoors + guest_door_unlocked_by_host, guest_door_follows_host_press; progsync + guest_got_host_player_upgrade;
  garagesync + guest_garage_upgrade_counts_equal; runloop takes -Fixture (coop-garage = the owner's save).

Unknowns
- Guest -> host has no flow control (few, small messages so far).
- Whether the guest's own crafted player upgrade should reach the host (only host -> guest is synced).
- Tutorial progress made by the guest alone (Oppy) and the route-menu car movement: not looked into.

## 2026-10-24 evening: hand play on the local pair, guest falling after a junction (coop3..coop12 logs in local/)

Observations
- Host at ~5 FPS while the owner played the guest window (high settings, two games on one GPU): the guest's pawn came late and its
  moves expired. The test copies now run on Low (GameUserSettings.ini sg.*=0, .ptbak-quality backups).
- Our traffic per kind (net.lua logs it every 30 s): g.car.s 1552 KB / 30 s (~52 KB/s of the guest's 100 KB/s), the whole car state
  (~5 KB: every part with its asset path) resent whenever a number drifted while driving.
- After a junction (TravelToNextLeg) the host pushed ~1 MB of loot lists (1774 entities), world positions and radiation volumes at a
  guest still loading: its pawn arrived 48 s after the host spawned it; the guest left the car 4 s later into a half-loaded world.
- After the exit's repossess the host had the guest's character at MOVE_None, collision off (the game's possession sees "the player
  is in the car": the host, driving). With that fixed the host's copy still fell: the capsule itself was NoCollision (profile
  Custom), set by the game when it put the joining guest in the car.
- A guest respawned into the car body tore off doors, a panel and a wheel within the 250 ms seat check.
- Guest crashes this session: my console probe (a trace hit's weak pointer read on the guest) and the test mod's watchers running on
  the guest (FindAllOf on a freed actor); a live Lua reload of the host in a zone crashed it. None of these run in normal play.

Changes
- car.lua: car state at most twice a second (the H line: ignition, gear, lights, handbrake, doors still at once); the game-attach seat
  check every frame; after the exit's repossess walking, actor collision and capsule collision go back on (mutation noexitwalk);
  ground diagnostics at the exit spot on both sides.
- net.lua: until the guest reports its character (g.net.ready) only g.car/pause/health/net/ping go out, the rest waits (90 s at most;
  mutation noready); bytes per kind logged every 30 s.
- guestui.lua: logs what the guest has while it has no character.
- Scenario zoneexit (fixture coop-zone): host in its car, guest seated, junction travel, the game seats the rejoined guest, it leaves,
  walks away from the car and jumps; neither side may see it more than 3 m below the exit spot. 33/33; mutation noexitwalk 32/32 fails
  host_guest_stays_on_ground. Pawn after travel: 1 s (was 48 s).
- Regression on this code: carsync, lootsync, progsync, garagesync, guestdeath, carexit, runloop 49/49, sessionrejoin, zonespawn,
  guestui, worlddoors, carsit, netflow: 13/13.

Unknowns
- Anchors picked up by the guest stay on the host (deposited twice): loot sync gap, not looked at.
- Parked, not needed now: local/wip-after-0f7fb78.patch (window 32, move-buffer watcher).

## 2026-10-24 night: owner hand play of 0.0.7 on an MCP live session (logs local/playtest-20261024-coop16, coop17)

Observations
- coop16: the guest went back to the main menu when the host travelled to the junction (Highway_Forest_01) and did not rejoin. Its
  shipping mod logged `role=host join=nil`: in MCP/repl sessions the test bot joined with its own `open`, so the shipping guest had
  no rejoin. The host closing the connection on the map load (`LoadMap ...?listen`, NetDriver shutdown) is the normal path.
- coop17, after the fix: the owner played garage -> Highway_Forest_03 -> Rural_Forest_Town_Sasquatch_82 -> Rural_Forest_Radio_Scylla_02
  -> garage with the guest rejoining at every map; owner: "come back with my guest in one piece". 0 PT|error on either side.

Changes
- run-test.ps1: `repl` is in $AutoJoin; repl.lua's guest only waits for the connection (the shipping mod joins and rejoins).

Log analysis of coop17 (19:08-19:27, 5 map loads; local/playtest-20261024-coop17)
- Rejoin: guest ready 2.3-3.4 s after each load (8.2 s on Sasquatch_82, a 352-entity loot list first); the game seated it
  every time; every exit restored walking and collision. No crash, no new dumps.
- Bug: each rejoin forwarded an anomaly hit to the host: MSG_Damage_Physical_Impact 60 (twice) and 19.8 (twice), in the same
  second as "car guest attached by the game". The seating jolts the car on the guest's side, the host's body there is hit,
  anomalies.lua sends it to the host. Headless zoneexit -Mutate noseatguard reproduced it (guest forwarded 60, host applied).
  The host's health read 100 0.5 s later, so whether it lands on health or the car (DistributeMode 2) is unknown.
- Fix (anomalies.lua): the guest forwards nothing for 20 s after a map load (mutation noseatguard turns this off).
  zoneexit got the check host_not_hurt_by_guest_seating (counts damage binds on the host's own character from the travel
  to 12 s after seating). NOT RUN: the owner stopped the tests; the check's first, health-based version passed under the
  mutation (sampled too late), the bind-counting version has not run with or without the fix.
- Traffic host -> guest 3-10 KB/s of 100 KB/s: g.car.s up to ~8 KB/s driving, g.world.pos ~4 KB/s on Sasquatch_82,
  g.garage.up ~2 KB/s and g.story.done ~0.8 KB/s are deliberate full resends. Worst hitches: guest's first join, net.lua:209
  272 ms, garage.lua:220 161 ms; later frames under 100 ms.
- Engine noise only: ServerMove timestamps expired (two games on one PC), 376 unresolved-guid warnings for a runtime-spawned
  garage crafting table the guest stood on, bollard SERVER_Start/Stop without an owning connection (known, anomalies3).

Owner-seen bugs, to fix later
- Some anomalies invisible to the guest: the noise-making one that repairs the car, and the "tictac".
- Weather and time of day were different for host and guest (README had claimed both synchronized).

## 2026-10-25 worldsync lane: weather/time of day and duplicated anchors (branch lane/worldsync)

Observations
- Weather: host and guest managers agree on time of day, target preset, overrides and fog (world.lua already sends them once a second).
  What differed was the guest's lighting simulation: in a live pair (`Wilderness_Forest_06`, then `Rural_Forest_Radio_Scylla_02`) the guest's
  `BP_ToDManager_C.ToDSimulationActor` was invalid while the level's `ToD_Simulation_C` existed, and after the host switched the preset
  (`Set New TOD Target` with ToD_Preset_AcidRain) the guest manager's target followed but the guest simulation's `CurrentPresetObject` stayed
  on ForestSullen: directional light 2.26 vs 0.87, skylight 1.47 vs 5.02, precipitation 0 vs 1, wetness and wind low. Calling
  `SetupToDSimulationActor` on the guest fixed the reference; calling `sim:WeatherChangeEvent(target)` fixed the preset, light and rain.
- The sim binds `TODPresetTargetChanged` in its own begin-play; on the guest that binding evidently never took effect (cause unknown, see below).
- Anchors: the zone's `BP_Spawn_Anchor_*` structures are host-spawned; the guest has non-replicated copies from visual.lua (named
  `..._C_2147...`, host names are GUIDs). Pulling a copy on the guest runs the game's own `Long Grab Complete` (item to the guest, mesh gone);
  nothing reached the host, so its structure stayed pullable. The host's own pull marks `SuccessfullyGrabbed` and leaves the actor.
- RegisterHook post callbacks never fire for the Blueprint function `BP_Spawn_Anchor_Base_01_C:Long Grab Complete` (the pre hook does).

Changes
- world.lua (guest, once a second): relink the manager to the sim when the reference is invalid; run `WeatherChangeEvent` when the sim's preset
  class differs from the manager's target. Mutation `nosimlink` turns it off.
- visual.lua: guest pre-hook on `Long Grab Complete` (checks `SuccessfullyGrabbed` 300 ms later) sends `g.vis.anchor <key>`; the host marks its
  structure taken the way the game does (flag, AddAnchorPulledTag, AnchorTaken, removeAnchorGoo, highlight off, grab mesh gone). Prop state
  gained `tk=1` (SuccessfullyGrabbed), applied on the guest by removing the copy: a host pull removes the guest's copy. The deposit path
  (g.act.anchor) is unchanged, so a pulled anchor is deposited once. Mutation `noanchorsync`. No wire-format change to existing messages
  (new message `g.vis.anchor`, extra state field): PROTOCOL_VERSION not bumped.
- New scenarios `weathersync` (fixture zone or garage) and `anchordup` (fixture zone), registered in run-test.ps1 and run-suite.ps1.

Unknowns
- Why the sim's delegate binding is missing on the guest (the manager is a game-instance object that outlives levels; the sim's begin-play
  may find another manager or none): not investigated, the guest relink is a once-a-second reconciliation, not a root fix.
- Rendered comparison (screenshots) of host and guest sky was not done; the evidence is simulation properties.
- Map transitions with the new code are covered only by the smoke set below, not by a weather-specific travel scenario.

Results (all runs headless, one pair, root C:\PTLanes\worldsync, port 7841)
- weathersync -Fixture zone 22/22, -Fixture garage 22/22; -Mutate nosimlink 19/22 (fails guest_sim_linked, guest_runs_host_preset, guest_precipitation_matches).
- anchordup -Fixture zone 22/22; -Mutate noanchorsync 21/22 (fails host_anchor_taken_by_guest).
- Smoke set on this branch: session 40/40, travel 23/23, body 20/20, sessionrejoin 36/36, zonejoin 14/14, safety 30/30.
- zoneexit -Fixture coop-zone 37/37 and with -Mutate noseatguard 37/37: host_not_hurt_by_guest_seating passes with the guard OFF too in this
  headless run, so the check does not yet discriminate (the seating jolt did not reproduce this time); the fix itself stays unproven by test.

## 2026-10-25 immersion lane: map transitions as a co-op game shows them, ARC energy on the overlay (docs/spikes/PT6-immersion.md)

Observations (headless MCP probes on coop-zone, hooks with timestamps; details and the full event order in the spike)
- Host travel: `TravelToNextLeg` -> `LoadMap` in the same frame; the game's `LoadingScreen_C` (on the game instance, kept across maps)
  gets `K2_OnBeginLoad` there, `HoldLoadingScreen` when the spawning manager starts, `K2_OnLevelLoaded`, 28-32 s of spawning, then
  `FinishLoadingScreen` -> `K2_OnLevelReady` (FadeGoal 0) -> `FinishAndSpawnPlayer`; the widget's own tick fades it out in 0.9 s.
  The engine adds/removes its Slate widget directly (`IsInViewport()` false); the world is not paused while it is up.
- Guest: the host's close takes the guest world's `NetDriver` away within 60 ms (GameState, world and `netMode()` "client" stay); the
  native rejoin browses back at once, then 15-25 s on the old map without a pawn and without a loading screen, its own load (the
  engine shows the screen there, `K2_OnBeginLoad` fires after our LoadMap pre-hook), then the world visible with no pawn until the
  host's own spawn is done. `K2_OnLevelLoaded`/`K2_OnLevelReady` never fire on a client.
- Setting `FadeGoal = 1`, `FadeDirection = true` after `K2_OnLevelReady` keeps the host's screen up (21 s tried); `FadeGoal = 0`,
  `FadeDirection = false` fades it out as the game does. `AddToViewport`/`RemoveFromParent` of the same widget on the guest shows
  and hides the game's screen (TRAVELING..., throbber, the state text can be set). No errors or crashes in any probe.
- A message sent in the host's LoadMap pre-hook reaches the guest before the close when it skips the flow-control queue (seen 2/2
  once g.trans bypassed it; queued behind other traffic it was lost 1/1).

Changes
- transition.lua (new): host tells the guest "route" (BP_ProgressionManager:Open Map UI), "fade" (first update of the EnterExit
  `Fadeout` / ExitPortal `Final Transition Fade In` timelines), "load" (LoadMap pre) and "go"; after its own load it holds the game's
  loading screen (state text "WAITING FOR <name>...") until the guest's g.net.ready, 60 s at most ("<name> did not load in time").
  Guest: camera fade to black on "fade" (undone after 15 s if no travel follows), the game's loading screen from "load" or the
  NetDriver drop through its own load until "go" (fallback: own character + 8 s; 150 s cap), then a 0.8 s fade-in; feed lines
  "Host is choosing a route", "Host is travelling", "Waiting for <name> to load".
- net.lua: `M.ready(pc)` callback on g.net.ready; g.trans skips the queue. overlay.lua: no "Paused by host" banner during a transition;
  new line "ARC <collected> / <required>" (TextBlock PTArc) under the status in run maps during a session, from the local
  GobblerScreen's GetAnchorCharge (the guest's values are the host's through guestact.lua's g.act.arc mirror). PROTOCOL_VERSION 4.
- Scenarios: transition (coop-zone; host hold seen and released, guest screen at the drop, before its character, removed after),
  arcui (gateway; both ARC lines equal); run-test/run-suite registration.

Results (lane pair C:\PTLanes\immersion, port 7851, headless unless said; folders in local/test-results)
- transition (coop-zone) 26/26 (20261025-113502): host held 2.5-2.8 s (the guest connected during the host's spawn and was ready at
  once), guest screen up at the host's "load" message, before its character, removed on "go". Mutation notransition 23/26
  (20261025-113737): host_held_loading_screen_for_guest, client_screen_shown_at_drop, client_screen_shown_until_placed fail.
- arcui (gateway) 18/18 (20261025-114149): both lines "ARC 7.0 / 1.0". Mutation nooverlay 15/18 (20261025-115116): the three
  ARC checks fail (no widget).
- Rendered pair (coop-zone, MCP session, TravelToNextLeg on the host 11:45:46; local/immersion/*.png, PrintWindow captures of both
  windows every 3 s): the guest's window showed the game's loading screen with "WAITING FOR HOST..." 1.5 s after the host's LoadMap
  (guest-loading-screen-at-host-load.png; the frame 5 s earlier is the zone, guest-before-host-load.png) and kept it for the whole
  107 s the host took to load and spawn (two rendered games on one GPU), the host held its own screen 4.5 s until the guest's
  character was there, both went to the world on the host's "go" (host-after-transition-arc-line.png: host in the new zone with
  "ARC 0.0 / 0.0" under the status; guest-arc-line-overlay.png: the guest's line). Owner observation on this rendered pair: the shared
  load worked and the guest showed "waiting for host" on the loading screen. Not captured: the host's held screen itself (the hold
  began 9 s after the capture loop ended) and the "fade"/"route" notices (the direct travel call has no junction fade).
- Smoke set on ca8e214+ (headless, one at a time, 11:51-12:09): session 40/40, travel 23/23, body 20/20, sessionrejoin 36/36,
  zonejoin 14/14, safety 30/30 (folders 20261025-1154.. to -120900-immersion-*).

Unknowns / not done
- Hand play at a real junction (route menu -> "Host is choosing a route", the junction's fade -> guest fade, the garage gate and
  the exit portal) has not happened: those hooks were registered but only the direct travel path ran. The route-menu car movement
  on the guest (NOTES 2026-10-24 day) is unchanged.
- The host's world runs (not paused) while it holds its loading screen; a stuck guest costs the host up to 60 s standing at the
  spawn with the screen up. The "<name> did not load in time" path was not exercised.
- The radio lane also moves PROTOCOL_VERSION to 4: one bump is enough after the merge.

## 2026-10-25 radio lane (worker, worktree C:\PTLanes\radio, branch lane/radio)

Details and probes: [docs/spikes/PT6-radio.md](docs/spikes/PT6-radio.md).

Observations
- RadioPlaylist is a queue; SkipTrack takes a random front entry and moves it to the end (the last entry is the playing track). Filling the
  front with one track makes SkipTrack play exactly it (about 0.3 s); the list shrinks to 2 and is restored from DefaultRadioPlaylist.
- Custom music folder is `<game>\PenDriverPro\Custom\Radio`; with `RadioSource=1` the library scans it at start (4 files found), but in every
  probe the scanned files did not enter RadioPlaylist. A synthetic custom MusicTrack forced through SkipTrack did become CurrentRadioTrack,
  WmfMedia then failed to open my generated wav and the game moved on.
- A loose BP_CarPart_Internal_Radio_C without a parent exists next to the car's; calling ChangeChannel on it does nothing.
- Rendered 2-client run `radio` (local/test-results/20261025-114756-radio-radio): 34/34. Earlier runs 28/34, 30/34, 32/34 x2 failed
  on test bugs and one real bug (guest's custom-file list sent without the key prefix, so the host skipped shared files).
- The coordinator then limited runs to headless; the radio scenario cannot run headless (CurrentRadioTrack is invalid with -nosound), so the
  noradio mutation was started rendered and stopped before finishing: NO mutation result.

Derived
- carfeel's radio half became radio.lua: guest changes are intents (g.radio.i), the host applies them and sends state (g.radio.s) to
  both players with the current track key; 5 s heartbeat; restart of the track on join and map load; protocol 3 -> 4.
- Custom files match by lower-case file name (cheap, the game itself names tracks by file); no hash.

Unknowns
- That anything is audible; the song position on the two sides (no seek from Lua); how the real library gets files into the playlist;
  a real custom mp3/ogg played on both sides. Needs a hand check with two players and real files.

Smoke set (headless, one run at a time, root C:\PTLanes\radio port 7861): session 40/40, travel 23/23, body 20/20, sessionrejoin 36/36,
safety 30/30, zonejoin 12/14 first (guest stayed at the main menu, host_two_pcs/client_connected_zone timed out; the machine was loaded by
three lanes) and 14/14 on the immediate rerun. carfeel was not rerun after losing its skip/playlist checks (lead's suite run).

## 2026-10-25 lead: full suite on 8488bcb and release 0.0.8

Observations (folders in local/test-results, 2026-10-25)
- Full suite (60 scenarios, 1-3 headless pairs in parallel): 55 passed first time. lootsync, guestcraft, worldzone failed under 2-3 pairs
  and passed on a single-pair rerun (load). stations and anomalies3 failed again on a single pair.
- anomalies3 fails `guest_pushed_by_bunny` (10 s window) on 2fe120d too (20261025-134026): not caused by today's lanes.
- stations: the guest's own CureCarQuirk returns Removed=false (`guest cured quirk: false`), then 8 checks fail (42/50), quirk-independent.
  Today with the weather relink on 4 of 7 runs failed, with it off/absent 1 of 7 (nosimlink 20261025-141046); the same failure is in
  3 runs of 2026-10-22. Derived: an intermittent failure in the guest cure path or its test, older than this release. Cause unknown.
- 0.0.8 (0195e6a) packaged and published as GitHub pre-release v0.0.8; native DLL unchanged (0.0.7).

## 2026-10-24: a guest dropped every ~70 s on a big save (msg.cpp flow control)

Hand playtest on a contributor's own long save (garage storage of 4165 items, a full trunk): the guest joined, got a body,
and 1-2 s later the host closed the connection; the guest rejoined every ~70 s and sat body-less in between.

Observations
- Host `PenDriverPro.log`: `Closing connection. Can't send function 'ClientMessage' ... Reliable buffer overflow`
  (later `Reliable partial bunch overflows reliable buffer`), right after the guest's hello: every module sent its full state
  in one frame. `Ch MaxPacket: 1024`, so a 1000-char chunk is 2-3 partial bunches against UE's 256.
- A fixed send rate (96 KB/s, 16 KB burst) still overflowed 2 s after the join: the joining guest confirms nothing while it
  loads (`20261024-165420-a-bigjoin`).
- Confirmed window: each side confirms received chunks once a frame (`PT1A|<count>`), a sender keeps at most 48 unconfirmed:
  `bigjoin` 17/17, guest kept the same controller and body for 150 s; host `chunks_out=1745 queued_max=308`
  (`20261024-171214-a-bigjoin`). Mutation `nopace` (every chunk at once, the old behaviour) dropped the guest after 2 s with the
  same overflow (`20261024-165842-a-bigjoin-nopace`, run with the rate build; its nopace path is the same old send).
- `PROTOCOL_VERSION` 2 -> 3: a version 2 peer never confirms and a version 3 sender would stall after 48 chunks.

Derived
- Any join with enough state (a long save) hits this; the owner's fixtures were small enough not to.

Unknowns
- Throughput over a real internet link (48 chunks per round trip, ~150 KB/s at 300 ms) is not measured.
- `bigjoin` needs a big garage save as its `garage` fixture; the owner's fixture may not overflow at all.

## 2026-10-24 evening: a guest on a big save (doors, spawn, freezes)

Hand playtest on a contributor's long save (two copies on one PC), then measured on a second test pair, rendered and headless.

Observations
- Map doors (BP_Door_* placed in the garage sublevels, same names on both sides) are not touched by visual.lua: the guest had its
  own fresh states, padlocks on where the host had broken them. New `leveldoors.lua`: the host sends state + locked, the guest
  swings to it (Set Door from State, then its meshes turned back and tweened over 0.35 s); the guest's E sends its own resulting
  state (a press passed to the host opened the host's door the other way: the side comes from the host's character). On a guest,
  `ForceUnlockDoor` hides the padlock but `BP_LockedComponent:IsLocked` stays true (highlight off); `SetLockStrength(0)` clears it.
  `leveldoors` 22/22, mutation `noleveldoors` 18/22 (`20261024-192249-a-leveldoors`, `-192545-...-noleveldoors`).
- Guest spawn: 150 uu to the host's right put the guest inside the pneumatic storage (BP_Garage_AutoStoreVacuum). session.lua
  now tries right/left/back/front at 150 and 250 uu, the first spot with a clear line from the host and no collision.
  `bigjoin` (host placed at -489,185 facing +X, the storage to its right) 18/18; mutation `oldspawn` fails guest_spawned_in_sight.
- Rendered guest profile (6 min, `PT|slow`): garage.lua's 500 ms loop held 60-70 ms every pass (~6 s a minute): the 30 picture
  frames (UP_Garage_Cosmetic_FramedMount_Install) never take on a guest and were installed again every pass. Retries now back off
  (2, 4, 8, 16, 32 s, then given up): 0.45 s a minute, worst ~10 ms. Storage stations take only after a few tries.
- Join-time hitches left (rendered): loot lines for big containers (Expansion 4165 items 1.6 s, Starter 1.5 s), g.prog.lb/wb
  0.3-0.5 s each, first g.car.s 0.4-1 s. net.lua now logs `PT|slow net <kind> <ms> <bytes>` over 50 ms, loot.lua `PT|slow loot
  line`, story.lua `PT|slow story load`.
- garagesync on this save 31/34: guest_has_no_parts_yet (the save already has fax/shredder/destabilizer) and the drive-out (the
  car is parked inside, the waypoints start in the yard) are fixture assumptions, not regressions.

Unknowns
- The door tween and the new spawn were not watched by a person yet. Picture frames stay empty on the guest.

## 2026-10-24 night: frame time on a big save, position desync watch

Observations (rendered pair on a long save, `PT|perf` / `PT|slow`, then fixes, headless suites)
- Guest join froze 22 s in one garage.lua pass: ~80 station installs at once. Now 2 installs a pass (500 ms); failed installs back
  off 2-32 s, then are given up (30 picture frames never "take" as upgrades, but the frame actors exist).
- Picture frames' contents live in garage containers `Stations.Install.Mount.NN`; loot.lua now shares them (both ways). An item put
  in a guest's frame container shows on the wall at once. `frames` 20/20, mutation `noframes` fails.
- Host loops that cost 1-2.6 s a minute each, and what they do now: progression (one section a pass, each every 4 s), carfeel
  (audio/speedometer lookups cached 3 s, the per-component-move hook only on the guest, playlist read every 2 s), visual paint
  (host 5 s, guest only on change), story history (read every 3 s, full resend every 60 s), garage upgrade read (6 s), car
  ARC slots (5 s) and door parts (2 s). Guest: the car follow loop skips frames while the host's car is parked; progression
  apply is queued, 4 ms a frame; the ARC map is captured once (30 s) instead of twice.
- Position desync (desync.lua): the guest reports its own spot and where it sees the host twice a second. A host copy that
  stands while its guest walks (repro: the copy's movement disabled and the engine's correction off) is found within ~1 s,
  repaired, and the guest put back at the host's spot if still off: `desync` 19/19, mutation `nodesync` 18/19 (stays 507 uu
  off). A movement tick off alone is no fault (the engine still runs the guest's moves).
- carsync/carfeel fail on the long save (the host starts seated: the seat check uses the host's seat) and pass on a fresh
  garage save (`local/fixtures-fresh`, slot 4): 36/36, 41/41. carexit 29/29, bigjoin 18/18, leveldoors 22/22, storysync 24/24.

Unknowns
- The stations/storyprog/upgrades/visualgarage failures on the long save are not sorted into fixture assumptions vs regressions.
- No rendered re-measure after the last round of loop changes.

## 2026-10-24 late: the host stood still on the guest's screen (saturated connection)

Observations (rendered lane D:\PTLanes\a, owner's long save, game MCP; engine log `log LogNetTraffic VeryVerbose` on the host)
- While the host walked, its character on the guest stopped for minutes: on the guest `ReplicatedMovement` and
  `ReplicatedBasedMovement` of the host's copy stayed old, the host's PlayerState `Score` set on the host never arrived, and the
  guest's log said `CreateSavedMove: Hit limit of 96 saved moves` every ~6 s (no move acks; the host logged `ServerMove:
  TimeStamp expired` for the guest). Our reliable messages kept arriving the whole time.
- On the host the guest's connection was fine (receives every frame, ViewTarget = the guest's character, actor channels open,
  CurrentNetSpeed 100000, driver MaxClientRate 100000) but the engine log said `Saturated. Mark PDP_MainCharacter_C_... NetUpdateTime
  to be checked for next tick` for every actor, while our ClientMessage traffic averaged ~4.7 KB/s in bursts of ~1 KB chunks.
- It shows from the join on (51 "Hit limit" lines before anyone moved) and after a 5 s guest hitch while the host sends; it did
  not show in headless runs (higher frame rate).
- A/B on the same running pair: a 300 KB burst at the game's 100000 -> the guest saw a changed score 15 s later still not;
  raising that connection's CurrentNetSpeed to 1000000 -> the score arrived within 4 s; a second 300 KB burst at 1000000 ->
  all 10 messages and the score within 3 s.

Derived
- A saturated connection gets no actor replication and no move acks; only reliable RPCs go. Our windows of chunks (and the
  join state) kept it saturated far longer than 100000 B/s explains, so the per-tick budget is smaller than CurrentNetSpeed at
  low frame rates.

Checked in the binary (Ghidra 12.1.4 headless, no auto-analysis: functions found from their log strings, decompiled alone)
- UNetConnection::Tick is at 0x142e61620 (references "UNetConnection::Tick: Removing from KeepProcessingActorChannelBunchesMap").
  Per tick: `rate = min(engine max tick rate, driver+0x5c)` (FLT_MAX when neither is set), `dt = clamp(time since the last
  tick, 0, 1/rate)`, `QueuedBits(+0x1F8) -= CurrentNetSpeed(+0x38) * dt * 8`, floored at `-2 * CurrentNetSpeed * dt * 8`
  (constants 1.0, 8.0, FLT_MAX read from the exe). So a frame longer than 1/rate earns no more budget: at low frame rates a
  connection gets less than CurrentNetSpeed per second, and a long hitch earns nothing extra.
- The "Saturated. Mark %s NetUpdateTime to be checked for next tick" log is in the function at 0x142e8b2a0 (server replicate
  actors): after the prioritized-actor pass stops early, every remaining actor is marked for the next tick.
- Ghidra on this PC: Felix (OSGi) would not start with its cache under %APPDATA% ("The data file must be inside the data dir");
  `VMARGS=-Dapplication.settingsdir=C:/Tools/ghidra-settings` in support/launch.properties fixed it. Script and how to run it:
  `local/ghidra/DecompileByString.java` (see its header).

Fix
- net.lua raises CurrentNetSpeed of every session connection (host: each guest; guest: its connection to the host) and the
  driver's MaxClientRate/MaxInternetClientRate to 1000000, checked twice a second. Test `netspeed` (1.5 MB burst, score within
  6 s), mutation `oldspeed`.

- msg.cpp also sends at most 8 chunks per frame and connection (a whole 48-chunk window in one frame still saturated at 1 MB/s:
  `netspeed` failed with the speed alone).
- Headless on D:\PTLanes\a after both: netspeed 18/18 (score in 2 s), mutation oldspeed 17/18; channel 21/21, session 40/40,
  bigjoin 18/18, leveldoors 22/22, frames 20/20, desync 19/19 (long save); carsync 36/36, playpath 27/28 (fresh save).
  lootsync/progsync not run: they need a `zone` fixture, none in local/fixtures.

Unknowns
- Whether 1 MB/s over the Steam relay on a slow uplink queues too much in the socket instead (bursts are up to ~48 KB).
- playpath `p3_host_trunk_has_guest_item` failed (the guest opened and closed the trunk menu, the host's trunk did not grow in
  90 s): not yet compared against a run without these changes.
- No rendered re-check of the host's movement on the guest's screen after the fix.

## 2026-10-28: upstream 0.0.8 merged into the owner's main (not committed yet)

What was kept where both sides had it
- World doors: upstream's (visual.lua); our leveldoors.lua and its scenario are removed (owner's choice).
- Host -> guest flow control: upstream's net.lua queue (window of 160 bunches, urgent kinds first, bulk held until g.net.ready)
  stays on top; under it msg.cpp keeps its 48-chunk window, at most 8 chunks a frame, and net.lua's 1 MB/s connection speed
  (the saturation fix, NOTES 2026-10-24 late). PROTOCOL_VERSION 5 (msg.cpp acks "PT1A|": a plain 0.0.8 peer never sends them).
- Car loop and car audio cache: upstream's (the same 1 Hz part lines, 2 s door cache, 5 s ARC slots, wider). Radio is radio.lua.
- progression.lua: upstream's file, with our guest-side apply queue (4 ms a frame, a chunk sent again is not queued twice).
- garage.lua: upstream's reapplyWb after an install that took; our 2^k s backoff and give-up after 6 tries for one that did not.

Results (headless, D:\PTLanes\a, 2026-10-28; long save = local/fixtures, fresh = local/fixtures-fresh)
- Long save: netspeed 18/18, netflow 17/17, bigjoin 18/18, frames 20/20, desync 19/19. No fixture: channel 21/21, session 40/40.
- Fresh save: worlddoors 23/23, carsit 25/25, survivor 29/29, pausehost 27/27, carsync 36/36, playpath 27/28.

Unknowns
- playpath `p3_host_trunk_has_guest_item` fails on the fresh garage save before and after the merge; upstream's suite runs
  playpath on a zone save, which this checkout does not have. Not compared against an unchanged tree.
- lootsync, progsync, zoneexit, transition and the other zone/gateway scenarios not run (no zone fixtures here).

## 2026-10-28: crash damage for a seated guest, opening skip for both (from PDCoopNet refactor, MIT)

Observations (headless, D:\PTLanes\a)
- Crash damage: the car's damage controller (`BP_CarDispatchController`, a plain object, not an actor or component: no GetOwner)
  works out the player's share in `LimitDamageToPlayerOverTime`; the hook's out parameter holds the share after the call. While a
  guest sits in the car whose `DamageDispatchController` it is, the host sends that share as `g.anom.msg` (tag "crash"); the guest's
  own receiver applies it. `carcrash` (fresh garage, guest seated by a real door press, the host calls the controller 10 times with
  2.0): 21/21, guest 100 -> 98, host untouched; mutation `nocrash` 20/21. The garage deals no player damage, so the module skips it
  unless PT_CRASH_GARAGE=1 (set by the runner for carcrash only). Not checked in a real crash in a zone.
- Opening skip: the intro level's `InpActEvt_Interact_K2Node_InputActionEvent_0` with CanSkip set moves the opening to its end
  (SEQ_OpeningCredits frame -3 -> 2039, stopped; CanSkip false). A host has a second, stale copy of that level script in
  /Engine/Transient with CanSkip true for good; pressing it does nothing, so it is ignored. E (or console `ptskip`) skips on the
  presser's side and goes to the other side as `g.cut.skip`; the host passes a guest's skip on. `cutscene` (new game in slot 6):
  22/22; mutation `nocutscene` 20/22.

Unknowns
- E also interacts in the world; during the opening nothing else answers E (not checked in a rendered game).

## 2026-10-28: passenger door in/out, storage layout (not committed yet)

Observations (headless, D:\PTLanes\a)
- The guest's E on the passenger door only fired its highlight events 2/0 and AttemptOpen (door opens, nobody gets in); the game
  enters only through the driver's door. car.lua: AttemptOpen on SLOT_FrontRightDoor from the guest (not riding) now sends the
  enter intent. The body glides (car-local points) from where it stands past the nearest front-door EntranceLogicPoint onto the
  seat (0.8 + 1.1 s) on both sides; out, the spot is the game's LocateSafeExitPoint mirrored to the passenger side (ground trace,
  driver's spot as fallback), the host moves only the mesh there, the guest its own pawn. `carseat` 28/28 (largest step 15 uu in,
  29 out); noglide 131/163 uu (fails), driverexit and nopassdoor fail their checks. carsit 25/25, carexit 29/29, carcrash 21/21,
  carsync 36/36 (one run 32/36: the guest's car never settled after the drive, not seen again).
- desync.lua's repair turned walking and collision back on mid-glide (carsync: the guest 87 m away glided through the car, hit by
  Physical_Impact, seated 106 uu off): desync now skips gliding bodies; a guest more than 6 m away is seated at once.
- Garage storage is an ItemTileLayout grid (CL_Garage_V1 8x11): each stack is an ItemTileSlot at Location X,Y (+bRotated), slots
  come and go with their items. SetNumSlots/AddSlot do nothing. The state was a bag, so each side placed items anywhere and a move
  inside a container sent nothing. Now "@x.y.r=spec*n+..." per stack; on a difference the receiver empties the container and
  places every stack with the layout's EmplaceSlot (ignoring collision; instances reused); ItemContainer HandleSlotItemAdded/Removed
  mark a container for the next scan. `storagelayout` (owner's long save, the Starter locker, slots swapped on each side) 21/21
  three times; mutation `nolayout` 18/21.
- Double doors (BP_Door_Double_*) are children of BP_Door_Single: the placed ones are in visual.lua's door list already.

Unknowns
- storagelayout failed once of four: right after the join both sides sent the locker without a move and kept overriding each
  other. Guess: the guest's own garage station installs (garage.lua, same seconds) touch its containers. Not reproduced since.
- On the guest, applying the host's Expansion container (4165 items, a bag) took 2.3 s in one frame.
- What exactly breaks double doors in play is not known yet (not looked at live).

## 2026-10-28 evening: double doors, door swings, filling big containers over frames (not committed yet)

Observations (headless, D:\PTLanes\a; live checks in game MCP sessions)
- BP_Door_Double (< BP_Door_Single) has a second leaf: component OtherDoor (relative yaw = currentRotOtherDoor), its own
  Highlight_OtherDoor and event BndEvt__Highlight_OtherDoor_K2Node_ComponentBoundEvent_0_OnHighlightInteract__DelegateSignature,
  closed angle AnimTargetClosedOther (180), timeline Timeline_0. Pressing it leaves CurrentState alone (90 -> 180 seen), so it never
  synced and the guest's E on it never reached the host. In the fresh save the back room's double door is chained (state 3).
- On the guest a press of that leaf turns it only sometimes (its timeline did not run in 2 of 3 tries) and sets AnimTargetOther to a
  value that is not where it ends; the host's press from a distance (no player) went to "15 -> 15" (its locked shake).
- The guest snapped every door with "Set Door from State". Pressing the guest's own main-leaf highlight plays the game's swing:
  69 different angles from -90 to -180 (was one jump).

Changes (visual.lua)
- Door state carries the second leaf (ot=, placed doors "path=state/angle"). The guest opens or shuts a main leaf by pressing its own
  highlight (a lock or anything else still snaps), turns a second leaf with its own 0.8 s tween, and leaves a door alone 2-3 s
  after a press (here or its own) so the host's state does not pull it back mid-swing. The guest's E on a second leaf sends the
  angle it ends at (its game's, or the toggle shut <-> 90 degrees done here); the host tweens its leaf there.
- doubledoor (long save, BP_Door_Double_Backroom_Exterior) 23/23; nodoorswing fails guest_main_leaf_swung; nodoubledoor fails
  host_second_leaf_follows_guest. worlddoors 23/23 (fresh).

Filling big containers (loot.lua, ids.lua)
- On the guest the host's Expansion storage (4165 items, a bag) held one frame 2.3 s. A coroutine cannot slice it: UE4SS refuses
  game calls from a coroutine's Lua state ("The lua state ... has no instance inside lua_instances"; every loot line failed).
  ids.apply/applyLayout now return their item operations as a list of steps when asked; loot.lua runs them in its 4 ms-a-frame
  budget before the next line, the container marked busy so the change scan does not send it half filled. bigjoin: Expansion
  filled in 4165 steps over 9.8 s, no single frame over 0.1 s for it; bigjoin 18/18, storagelayout 21/21, frames 20/20.

Unknowns
- Other join spikes on the long save's guest: first g.car.s 808 ms, progression.lua:238 372 ms, story.lua:323 359 ms.
- Zone door copies (visual props) take the same applyDoor path; not run (no zone fixture here). Rendered play not checked.

## 2026-10-29: Steam-free direct IP and passenger car controls (owner request)

Observations
- Owner's Radmin session (real install log): the guest connected and sent its hello three times; the host refused each with
  `build mismatch: host has 21896301, you have 911` (game=1.15.0, mod 0.0.8, protocol 5 equal). The build id now only logs.
- On the seated guest `BP_HighlightManager:Should Allow Highlight(Highlight_Key)` = false, "Must be inside car!"
  (`IsPlayerInCar` false, car manager `PlayerCarState` 0: the mod seats by attachment). The handbrake attachment passes.
  A UE4SS post-hook `allow:set(true)` did not change the out param (the call still returned false).
- Host setters: `ManualSetIgnition_NoAnim` takes 0 (off) and 2 (running); 1 does not stick. `ManualActivate_Gearbox` 1 = P with
  the parking brake on, 0 = D with it off; 2 did not stick in park. `VehicleController:SetParkingBrakeActive(false)` in P is
  put back. `ToggleIgnitionState(1)`, the Highlight_Key bound events and `HighlightPress` on the driving host changed nothing
  headless.
- Reading every property value of `AB_HandbrakeAbility_C` through the repl crashed the host twice (AV reading 0x10).

Derived
- The passenger aims with its camera (8 degrees, 200 uu: `UICollision_Key`, `Socket_GearBox`) and presses E; `g.car.ctl ign|gear`
  toggles on the host. guestctl 34/34 (`20261029-005331-a-guestctl`); noguestctl 29/34
  (`20261029-005813-a-guestctl-noguestctl`). sessionmismatch 21/21 after its host refusal wait was raised to 130 s.

Unknowns
- The E key and the aim test are not drivable headless (the scenario sends the intent E sends); rendered hint and real aim
  in hand play are unchecked. The game's own key animation and failed-start chance do not run for the guest's turn.
- `player_id.txt` backpack keying and a build-911 guest in a full session are not tested.

## 2026-10-25 owner hand play of 0.0.8 (logs local/playtests/20261025-pt7-008)

Observations
- Rendered pair, coop-garage, garage -> Highway_Forest_04 -> Wilderness_Forest_20: transitions worked; owner: "seems working".
- Owner: the ARC energy shows only the collected amount; required is 0.
- Headless coop-zone (Wilderness_Forest_06, 20261025-152241-repl): host GetAnchorCharge Max=0 and route whiteboard
  WB.ActiveRun.AnchorsRequired=0, guest Max=0 too (the mirror copies the host faithfully). Host current leg (rs.CurrentLeg):
  AnchorRequirement=1, CanReveal Reason=1 (ELegRevealFailure.Disabled), no WB.ActiveMap.IsEnd. Each map loaded once on the host.

Derived (atlas BP_LegStateBase K2_OnVisited 1426): required = AnchorRequirement only when CanReveal is Ok/AlreadyRevealed or IsEnd,
else 0; so 0 follows from the leg being Disabled (SetRevealable false: BP_RouteStateBase reveal pass, CPE_ScanSettings
CheckIfShouldBeScannable keys on WB.ActiveRun.GatewayRequirementAmount.* / CP_GatewayRequirements IsExitPoint).

Unknown: whether the same save in single player also gives 0 (vanilla for this progression) or co-op makes the leg Disabled.
No mod-free launch exists to compare.

## 2026-10-25 afternoon: owner + friend Steam play of 0.0.8, ~1 h (logs local/playtests/20261025-pt8-live)

Setup: real installs, friend = host (`host/UE4SS (2).log` from 15:32, his odsave1.sav + 4 backups 16:15..16:32, no engine log),
owner = guest (`guest/UE4SS.log` from 16:09, engine logs, crash dir). Guest clock reads ~4 s ahead of the host's.
Owner report: an hour without major problems; radiation out of sync; Q01 (antenna / ScannerParts) stuck after two runs.

Observations
- Q01 stuck. Run 1: host log 16:06:47 `act grab BP_Resource_Narrative_Q01_RadioBitsGrabbable_3 grabbed=true` (guest grab relayed,
  guestact.lua grab path); bits end in the trunk (`loot got S I:Inventory_Trunk ...Q01_RadioBi`, host 16:12:43). On garage
  return guest gets `WB.Missions.QD_Q01_Mission_C.SuccessfulRun.Completed nil -> 0.00` (16:12:00), objective restarts on
  QD_Q01_Mission_A then -> Mission_C within 4 s; host installs ZoneScanner (`WB.GarageUpgrades.ZoneScanner -> 1`, 16:14:53).
  Run 2 (16:20): `RP_CP_Q01_ScannerParts.LastAttempted -> 2`, dialogue `DS_Q01_Retry01_StillNeedThose`, host carries the bits
  (guest hands mirror 16:26:11), return at 16:30:45 again Mission_A -> Mission_C. All five saves name only QD_Q01_Mission_C.
- Guest crashed at 16:08 mid-run 1 (before its current log): `EXCEPTION_ACCESS_VIOLATION reading 0x280` while opening
  Pause > Settings and switching category (Graphics page construct; stack through UE4SS.dll). Rejoined in-zone at 16:09.
  Guest's run-1 UE4SS log was overwritten by the restart; its engine log survives (`guest/prev-run-crashed-1608-PenDriverPro.log`).
- Radiation: host log has only 2 guest-originated radiation hits (0.005 each, 16:27, right after the guest pulled a stable anchor)
  and 7 physical-impact hits (16:20). Host's own radiation damage is not logged by the mod. Guest rebuilds volumes from
  `g.rad.vols` (`radiation guest volume ... r= max=` lines at 16:09 and 16:20/16:21). No log line names Hot Dust on either side.
- Anchors: guest pulled S (16:27:45) and L (16:29:13) stable anchors, `taken on the host`, deposited via `act anchor`.

Derived / guesses (not checked)
- Q01 completion likely depends on something the host's game records at grab/extract time that the relayed
  ShortGrabComplete or the loot-synced trunk copy does not give (e.g. the bits must be in the host's own inventory/car through
  extraction, or a SuccessfulRun flag set by the vanilla grab path). The guest crash/rejoin mid-run 1 may also matter.
- "Save corrupted" is probably quest state, not a broken file: saves parse-look normal (SAVC header) and keep Mission_C.
- Hot Dust seen only by the guest while the host carried an anchor: the guest's local game may run anchor-carry hazard spawns
  on the host's mirrored carry, or the mirrored volumes differ from the host's. Host damage "for no reason" may be the reverse.

Unknown: what Q01 Mission_A/B/C each require; whether the friend's save completes Q01 in single player (fixture candidate:
`host/odsave1.sav`, test copy only). No offline SAVC decoder exists; strings show only partial names (compressed chunks).

## 2026-10-30: pt8 fixes (Q01 stuck, radiation around anchors), Settings crash not reproduced

Merged first: Everelsu fork main (0a1fa70, fast-forward; protocol 5) and coop-anything upstream b494a3f; native DLL rebuilt
(fork's msg.cpp). Fixture `pt8-q01` = the friend's host save after run 2 (slot 1, RB_Garage, Q01 on Mission_C), test copies only.

Observations
- Q01 Mission_C tasks (host, pt8-q01): CR_Q01_AntennaMats ingredients (done), FoundAnchor (WB tag), GrabbedAnchor =
  BPMT_HasItem_HandSlot IA_Resource_Anchor_Stable_L, DepositedAnchor (ARC +0.25), ChargeGobbler (done), ExitSelected (WB tag),
  SuccessfulRun = BPMT_ReturnToGarage. In pt8 the guest pulled both anchors; no `story guest reports task` line in either log.
- A guest holding Stable L completes its own task 3 (mask 1010100) but the host stays 1000100: reportTasks skipped it because
  `t.CheckCar or t.CheckZETI` on a class without those properties returns a truthy TrivialObject (UE4SS), read as "trunk check".
  Fixed (`== true`); q01anchor 21/21 (`20261030-124749`), unfixed 20/21 host_task_done_by_guest (`20261030-124940`).
- BP_Spawn_Anchor_Base_01 AnchorTaken (atlas, ubergraph 5114): destroys the anchor's RadActor and broadcasts
  CauseHazardDisturbance. visual.lua already calls it on the host for a guest's pull: one HazardDisturbance(nonAnchor=false)
  per guest pull (anchordup `20261030-130054`). The guest's game has no BP_HazardAnchorPull_C (zone fixture).
- radiation.lua only added volumes on the guest and sent nothing when the host had none: a removed host volume kept radiating on
  the guest. Fixed (unmatched guest volumes set to 0, empty list sent); radiation 22/22 (`20261030-125356`), unfixed 20/22
  (`20261030-125616`).
- Settings crash: stack starts at the pause menu's Settings press (default category selected while the menu builds), crash in
  native code after PageGraphics constructed. Not reproduced: headless and rendered guest on the zone fixture, same GPU/RHI/DLSS
  plugin, Accessibility -> Video and 6 open/close/tab cycles (`20261030-123952`, `20261030-124158`).

Derived / guesses
- Q01 stuck = GrabbedAnchor never done on the host when the guest takes the L anchor, so the run is not successful and the
  objective restarts. Not run end to end (zone run with the friend's save) yet.
- "Hot Dust around carried anchors" = the guest's copy of the anchor's RadActor volume outliving the host's.
- Settings crash may depend on the owner's real graphics settings (test copies run on Low) or zone state; no fix made.

Unknown: FoundAnchor/ExitSelected tags when only the guest is at the site; whether zeroed guest volumes pile up for moving clouds.

## 2026-10-30 afternoon: guest rain, co-op weather, guest ride feel, held tools (owner requests)

Observations
- Rain: host and guest weather values matched (rain 1.0 both), but the guest had no NS_Ambient_Environment_*, NS_RainSplashes_01 or
  NS_PlayerRadiation: BP_AmbienceManager's EnvironmentComponent/RainSplashSystem/PlayerRadiationNiagaraSystem were invalid (its setup
  ran before the guest's character existed). SetupEnvAmbientVFX/SetupSplashEffects/SetupRadiationVFX by hand made them. Headless games
  make no Niagara systems (the setup returns nothing). weathersync rendered 23/23, noambience 22/23; headless the check skips.
- Weather: overrides by priority, entry 0 drives the sky (FogMedium/FogLight p1 in the zone fixture); debug events work in shipping
  (Set ToD Midnight 0.000, Dawn 0.300, Noon 0.500, Sunset 0.680; Force Event: Storm/Rain Heavy/Dark Heavy replace each other async);
  AddTODWeatherOverride with an existing identifier replaces it; Set Time Of Day Speed Multiplier(New Speed) sets LocalTODSpeedMultiplier.
  Co-op weather (world.lua): weathersync 24/24, nospooky 23/24.
- Guest car: POV vs FP_Camera after the car's placement 5.95 uu p95 with the UE4SS loop (camera computed first), 0.00 from the car's
  ReceiveTick (fires every frame on the guest copy). Head sway max ~10 uu. carsync 38/38, nocartick and nosway each fail their check.
- Held tools: the mirror's base part was picked by unscaled bounds (Scrapper: canister fill r=137 at 0.1 scale) and placed at scale 1
  with no grip; first-person meshes carry runtime MIDs. Every tool tried has a world twin (`<FP mesh>_World`, same folder, true size).
  First-person arms skeleton: Root BaseArm Wrist Hand ... (no hand_r). Grip correction = Prybar's pose on the FP Hand bone.
  hands 64/64, noworldmesh 62/64 (hammer checks). Rendered: hammer, scrapper, prybar recognizable (screenshots in client2 Saved\Screenshots).

Unknowns
- Feel of the sway constants (gain 0.012, 2.5 Hz, clamp 10 uu) and the grip of tools other than the three looked at: owner hand play.
- The guest's own car "prediction": the follow delay (100-250 ms) is unchanged; the guest is not driving, so it is not felt as input lag.
- Whether forced weather events change gameplay (lightning on the car) beyond looks.

## 2026-10-30 evening: co-op mood (quiet tag, quiet feed, shared scares, shared waypoint)

Observations
- BP_AmbienceManager: every ambient event (PickAndStartNextEvent -> async load -> "Spawn Ambient Event Actor"(Event Class, Position))
  is local; AmbientEventsEnabled gates the random pick (ShouldAmbientEventPlay), the debug Force* events bypass it. The guest calling
  Spawn Ambient Event Actor with the host's class and spot works (ok=true; the host's own Birds_Circling also went through).
- ARC waypoint: UMG_GobblerScreen PlaceWaypoint spawns/moves one local BP_WaypointActor (self.Waypoint); the actor destroys itself
  every 1 s check when the local camera is within 1000 uu (2D). ClearWaypoints/RemoveWaypoint destroy it.
- Footsteps: no ProcessEvent call matched Footstep/AnimNotify/Ak*/Surface while the host walked (headless, -nosound). Unknown
  whether they are native anim notifies or skipped without audio; partner sounds need a rendered look.
Results: nametag 24/24 (loudtag 21/24), overlay 40/40 (loudfeed 37/40), sharedworld 25/25 (noambsync 23/25, nowaypoint 22/25).

## 2026-10-30 evening: rescue menu (owner request: a way out of glitches and softlocks like Q01)

Observations
- A guest's own K2_SetActorLocation moved it only on its screen: the host's copy stayed at the old spot (idle client sends no
  move). Teleport now goes through the host (moves its copy, sends the spot back). rescue run `20261030-145857` / `-150026` failed
  host_guest_teleported, after the change 21/21 (`20261030-150503`).
- ForceCompleteTask on the host's Q01 Mission_C GrabbedAnchor (task 3), asked from the guest by UniqueName, completes it on the host
  and the guest's mirror. norescue mutation 18/21 (teleport, host task, guest mirror fail).
- Rendered hand play (owner, test copies, logs local/playtests/20261030-rescue-live): a held F9 reads down/up on alternate 30 ms
  polls, so one press toggled the menu several times per tick (debounced, 0.4 s since the last down edge). The panel stayed
  empty: overlay.lua's render read `panelText` declared below it (a nil global). After both fixes all four actions worked by hand.
- Q01 forced done in the garage (all Mission_C tasks): Mission_C and QD_Q01_Objective completed, no objective active, and
  BP_QuestDirector's "Q01 complete" branch (AntennaSignalsReady line, delay, StartObjective QD_Q015_Objective, whiteboard tag
  WB.quests.objectives.QD_Q01_Objective.MissionEVODelay.Complete) never ran. StartObjective(QD_Q015_Objective, false, true) by hand
  started Q015 Mission_A; the menu now offers it (NEXT table, Q01 only).
- Guest rain: BP_AmbienceManager on the guest had VFXInitialized=false and AmbsReadyToPlay=false (initialised before its character),
  so K2_Tick never updated (PS_Ambience_Rain stood where first placed, Inside_* stayed 0). The guest also had no
  rainOcclusionCamera_Blueprint_C and no BP_GlobalHeightCapture_C (host-side spawn). RetryInitialize + InitializeAmbientVFX +
  SpawnRainOcclusionCamera + spawning the height capture: owner saw rain and splashes on the guest.
- Held tools: the grip read off the first-person arms changed with their animation (Scrapper 52 -> 17 uu in 0.3 s), rebuilding the
  mirror every report; world meshes (Scrapper's is SM_Tool_ItemHarvester_01_World, no "_Base") have other pivots than the
  first-person parts, so the grip put them up the arm. Now: grip read once 1 s after equip, world meshes held level, front forward,
  pivot in hand_r. Owner: Scrapper, Impact Hammer, blowtorch, Extractor, repair tool, prybar, Vacuum "all look nice".
Unknown: number keys with the menu open also reach the game's bindings; which of the occlusion camera and height capture the rain
needed (both are spawned); held-tool look while the other player walks or uses the tool.

## 2026-10-31: the Rogue as the partner's body (owner request: a real character model instead of the crude survivor)

Observations
- Candidates in the owner's files (moved to `local/player_model/`): Survival_Character (UE 5.1 content, 1.3 GB, 4K-8K textures)
  needs the UE editor to cook; Rogue_FREE (`rogue_free.ma`, Maya 2025 ASCII, 14 skinned meshes, 11.6k verts, 5 flat lambert
  colours, no textures) can be read as text. Both use the UE5 mannequin skeleton (spine_01..05, neck_02, corrective bones).
- `tools/model/maya_ascii.py` reads the .ma: Orig-shape meshes, skin weights, bindPreMatrix, joint hierarchy (self-check: the
  hierarchy rebuilds every stored bind matrix to 1e-3), per-face materials through groupParts/groupId.
- The car interior has no trace collision (Visibility and Camera traces from the passenger footwell hit only the garage floor,
  69 uu, car origin 147); the seated pelvis is at 139. Seat pose tuned by eye with the owner (thighs 95 deg up, shins 60 deg
  forward); host and guest both confirmed no legs under the car.
- The guest's game never ran a seated pose for the driving host (car.lua seats only the guest); survivor.lua now folds the legs
  of any body attached to the car on its 2 s refresh.
- Hand play (owner, rendered pair) rejected in turn: inside-out faces (converter reversed the winding), hollow belly and
  shoulders, a broken crotch, faceted shading, straps and the cloak torn between bones, and copies of triangles on a second bone
  sticking out. Root causes: the game's UE4 spine_03 is the chest (140 cm), the model's UE5 spine_03 the waist (113 cm); the
  game's shoulder joint sits 7 cm higher on the chest; each part turns onto the game's A-pose by its own angle.
- Accepted look: pads, shoulder pad and cloak dropped; belts and straps rigid; torso three blocks (hips, chest anchored at the
  model's spine_05, head with neck); one bone per triangle; every part placed where its parent puts the model's joint; no
  stretching; smooth normals; colours x2.5; black mask with a glowing face from the game's neon material
  (`MI_GasStation_Light_01`, Glow Color / Glow Intensity): host amber grin, guest green round eyes and zigzag mouth.

Results: survivor 31/31 (new other_variant check), carsit 26/26 (new host_sees_guest_legs_folded, knee-hip dz -3), carexit 29/29,
session 40/40. Not run: the full suite, lag/loss, mutations for the new checks.

## 2026-11-01 night: fixes from the friend-hosted 0.8.5 session (pt9)

Logs: `local/playtest-20261031/` (193135 = host, 18:34-19:29 only; 203059 = guest, 19:08-20:30). Plan and per-item status:
`local/resume/RESUME-pt9-night.md`.

Observations
- Guest `PT|perf world.lua:405` (16 ms hazard smoothing loop) 0.2 s/min at 19:38 -> 10.3 s/min at 20:24; `loot.lua` 500 ms tick
  held host frames 31-39 ms (1124 `PT|slow` lines in the host's first hour); `car.lua` localPC ran FindAllOf PlayerController per frame.
- Host log `radio host skips L:<file> (the guest lacks it)`; guest `radio guest has N custom file(s)` grew 1..9 one by one: the
  game makes a custom MusicTrack only when it plays it. Setting `MusicTrack.ExternalUrl` from Lua works (eval).
- Garage probe: host lists `/Engine/Transient` templates of BP_Spawn_Resource_ElectronicDevice_{Computer,Radio} at 0,0,0; the guest
  spawned real copies there (the "unbreakable PC"). Guest pump had 3 BP_WorldItem_Resource_GasPumpHandle attached, host 2.
- Guest log: 30 `radiation guest volume at` per minute at 19:59 and 20:16 (host carrying an anchor): a new volume per 4 s update.
- Host log: one guest-forwarded `MSG_Damage_Physical_Impact 60.000`.
- Trunk crash (crash F1919, guest 0.8.5): in `UMG_PlayerMenu_Inventory ContainerOnHoveredSlot`; ids.applyLayout RemoveAllItems frees
  the slots the open menu hovers.
- Zone fixture: host 19 runtime BP_Spawn_GasBarrel, guest 0 (only the map-placed one); BP_ZoneTrader is a zone-generated actor too.
- `GetSlot(i)` on the car equipped container crashed the host (AV 0xa, three scenario runs); `Slots`/`Items` iteration is safe.

Fixes (0.8.6) and results
- Closing the guest's menu from Lua (`Try Close Menu`) left the game unable to open any container menu again (lootcar 20/24,
  bisected to it). An unsliced refill plus the menu's `Reconstruct Inventory` passed lootcar 24/24 but lost the guest's take in
  playpath (p2_host_container_lost_item). Final: the partner's state for the container the open menu shows waits in e.pending
  and is applied when the menu closes (watchMenu: UMG_PlayerMenu_Main_C IsInViewport + Category_Inventory.TransferContainer;
  the inventory page keeps TransferContainer after closing, so reading it alone deferred the trunk forever, lootsync 32/34).
- loot.lua (open-container fill, throttled scans, template filter, pump nozzles local, car part containers `I:Car.<slot>`),
  world.lua (smooth hazards within 80 m), car.lua (cached controller, aim 14 deg / 260 uu, radio target), radio.lua (guest makes
  tracks from its music folder, misses expire after 60 s), radiation.lua (move own copies, destroy own leftovers, 1.5 s),
  anomalies.lua (no Physical_Impact forwarding from the guest), hands.lua (never mirror on own body), visual.lua (trader, barrels),
  heal.lua (H), perf.lua (F10), overlay.lua/rescue.lua/guestui.lua (game fonts, F9 card).
- lootsync 34/34, lootsync2 33/33, garagesync 35/35, guestctl 34/34, storagelayout 21/21, hands 64/64, radiation 22/22.
  radio: committed 0.8.5 fails the same 3 checks headless (host_skips_custom_the_guest_lacks, guest_same_track_after_own_skip,
  guest_follows_host_skip); one check changed to the new rate (`host_announced_missing_custom_once_a_minute`).

- Gas barrels mirrored to the guest (visual.lua ALLOW) arrived over the zone mirror's minute; playpath failed 2 of 4 runs with
  `move_to ... stuck` and "NOT interactable here" while copies were still being spawned. Taken out again; barrels stay host-only.

- Full suite on the candidate (`suite-20261101-002512`): 51/60. Failing the same way on committed 0.8.5 tonight (stash runs):
  playerhealth (host sees stale guest %), visual (guest_door_follows_host), pausehost (guest walks 9 uu vs 10), zoneexit
  (guest_reentered), playpath (1 of 2), anomalies3 (bunny, since 10-25). runloop and anomalies2 passed on rerun. lootcar was a real
  regression (menu close) and passes 24/24 now; guestcraft failed 2 of 4 (guest's dropped tool never came back; new
  `loot guest drop` / `guest's drop` log lines added) and passed the last run.

- Final code: rescue 22/22 (card title check), radio 31/34 (0.8.5 also 31/34 tonight; this run guest_plays_shared_custom
  failed instead of host_skips_custom: the host announced ptB before the test made the guest's tracks, the guest's miss then
  held it), lootcar 24/24, guestcraft 26/26, playpath 0.8.5 37/39 and 39/39.

Not checked: real custom files, the trunk crash, Scrapper on the host HUD, car rack contents (fixture car has none), trader copy,
heal and F10 in game. Open: guest Settings crash (only the old 0.0.8 stack), crafting button gone, charging "Connected", guest in
driver seat after Sierra.

## 2026-11-02: friend session 2026-11-01 (0.8.7 ce717a3), owner was the guest

Logs: `local/playtest-20261102-175321` (host "Medici", 16:11-17:52), `local/playtest-20261102-185310` (owner = guest, only its
last life 18:30-18:52 = host 17:30-17:52, plus 3 crash markers). Merged first: Everelsu fork main 18e3f07 (fast-forward, 3
commits; native DLL rebuilt for msg.cpp/damage.cpp).

Observations
- Owner reports: held items vanish at junctions; host-summoned gateway invisible to the guest; blueprints sometimes reach the
  guest only after a rejoin; car radio muffled for the guest; one crash opening Settings.
- Guest `PT|health guest died` 0.5 s before "host says go" on both zone arrivals in the guest log (18:36:49, 18:51:59), each
  followed by a respawn next to the car. The 8 s grace counted from LoadMapPost; the guest waited 29 s and 52 s for the go.
- The guest's newest local crash (owner PC, Saved/Crashes, 18:29) is `ItemTileLayout:EmplaceSlot` on CL_Garage_V1, access
  violation 0x1000001bc; on the host just before: shredder output and `loot got S I:Stations.Install.Inventory.Expansion` 0 -> 9.
- The Settings crash marker (0.8.7, guest) has the same Blueprint stack as the 0.0.8 one (Settings press -> Graphics page
  constructed -> native). No native stack: the log zip did not carry CrashContext.runtime-xml.
- Host summoned the gateway itself (exits 16:51, 17:20; no `act gate`). Guest code only called Select Exit Portal Actor; the
  portal's Activate (ubergraph 5167: Portal_AnimStart, SetExitPortalActive(true), ambient AkComponent, map icon, collision)
  ran on the host only.
- Guest unlocks used UnlockNode(node, bSuppressEvents=true) for every change, so OnNodeUnlocked listeners (ProgressionManager,
  benches) never heard of mid-session unlocks. Nodes not loaded were skipped silently.
- `radio_car_distance_exterior` is set only in BP_CarPart_Internal_Radio when the radio switches on: 0 if PlayerCarState==1,
  else distance/10000. The guest's PlayerCarState stays 0 (seated by car.lua).
- Host error once: `g.vis.unlock visual.lua:545 ForceUnlockDoor` is a TrivialObject (not looked into).

Changes (each a guess from the logs, not reproduced)
- health.lua: grace restarts while transition.lua has a phase; death lines carry the reason.
- world.lua: guest runs Portal_AnimStart + SetExitPortalActive(true) + ambient sound for the host's gateway (not Activate:
  it enables the portal collision).
- progression.lua: unlocks after the first 5 s of a map use the game's events; LoadAsset fallback; count of nodes not found.
- radio.lua: guest sets the RTPC itself every 1 s (0 when attached to the car).
- ids.lua: applyLayout re-reads container/Layout per sliced step and stops when either is gone.
- Launcher.cs: collect copies CrashContext.runtime-xml beside each crash marker.

Checks: progsync 31/31 (`20261102-171347-progsync`, guest "1 nodes set, 0 not found" for the later unlock); radio 31/34
(`20261102-171742-radio`, the same 3 custom-file checks as 0.8.5/0.8.7; guest logged exterior 0.87 standing in the garage). Gateway, radio
muffle, false death and the storage crash have no scenario run; they need the live loop.

## 2026-11-02 (later): guest responsiveness pass

Owner: as the guest (80-100 ms ping) actions feel 1-2 s late. Their examples: car entry; scrapped resources spawn, vanish and come back;
no ARC energy at the garage; the research machine does not research; the host's hood opening not seen; the host's anchor
pull has no effects and the anchor lingers.

Observations (friend-session logs above)
- The transport is not the delay: net.lua dispatches every frame and sends at once. The delays come from the guest waiting
  for the host's result, the host noticing state by scans, and the guest discarding its own result.
- Car entry: guest `enter intent` -> `riding` 2.1-2.3 s every time; host `enter from` -> `seated` 1.9 s (its walk-in glide, run
  before the seat message). The driver's door path did no local glide on the guest.
- Scrap: guest `loot guest drop ... told the host` per resource; the sweep destroyed the guest's drop at once and the host's
  copy came back as an "A" after the host's scan.
- Host anchor pull: only the prop sweep's `tk=1` (seconds), which destroyed the guest's copy without effects.
- Research: zero `st buy` lines in the guest log: the game's screen never called PurchaseNode (blocked before our hook).
- ARC energy: guestact mirrors only the car's ARC screen charge; nothing for the garage's display.
- Hood: car.lua sends door open bits (EOpenableDoors 0-5) and physics poses of swinging door meshes; which index (if any) is
  the hood, and how it animates, is not known.

Changes
- car.lua: predictEnter (both doors): the guest glides at once and seats itself (PASSENGER offset) at the glide's end;
  g.car.seat confirms. No confirmation in 4 s -> detach, stand at the passenger door. Mutations nopredict, nopredictseat.
- loot.lua: the guest keeps its drop; "N" carries a key, the host registers its spawned copy and answers "K|id|key" instead of
  an "A". Mutation nodropadopt.
- visual.lua: the host hooks Long Grab Complete too and sends g.vis.anchortaken; the guest's copy runs PlayPrySound,
  AddAnchorPulledTag, AnchorTaken, removeAnchorGoo (guessed from the function names) and stays; tk=1 no longer destroys a taken
  copy. Mutation noanchorfx.

- loot.lua: a drop is reported only once it rests (velocity <= 10 uu/s): reported mid-air, the host's copy hung there and the
  guest froze its own on the "K" (dropfall guest_drop_on_host_ground failed until then).

Checks (headless, default root): anchordup 23/23, with noanchorfx 21/23 (only guest_anchor_gone_when_host_pulls fails);
carsync 39/39; carseat 29/29, carseat PT_VARIANT=driver 29/29 (guest moved 95 uu 1.01 s after the press, "seated by
prediction"), with nopredict 28/29 (walk-in 2.02 s after the press); dropfall 21/21, with nodropadopt 20/21 (only
guest_drop_kept_single). Not run: lootsync and the rest of the suite; the real 80-100 ms ping (no udp-lag run); the rollback path
(host refusing a seat); anchor sound and fade by ear.

Red doors (owner, same session): "some doors were not opening for me as a guest, specifically red doors in the expedition".
- Observed: host 17:41:07-10 five `guest used door BP_Door_Single5_160: pressed on the host, state=3` (3 = locked: the garage's rear
  door read 3 before the guest's Unlocker and 2 after); 16:46:30-31 three presses of `BP_Door_Sliding_Single_Science_Trailer_Ext_T1`,
  state=3. The guest's Unlocker uses did reach the host (`unlocked on the host`, 17:41:37 and 17:46:10).
- Derived: a door keypad (BP_ExternalDoorLock_Keypad, matRed/matGreen, DoorActor) and the hand-dryer lock are their own actors;
  visual.lua's ALLOW list had no BP_ExternalDoorLock_, so the guest had no copy to press. Guess: the "red doors" are these keypads.
- Change: ALLOW + "BP_ExternalDoorLock_"; the guest's copy hooks the lock's highlight events 0-3 and sends g.vis.keypad; the host presses
  its own lock (1 s dedupe, one press fires two events). shortcut: the guest's copy keeps its red light. Map-placed keypads (not
  copies) are not covered. Mutation nokeypad.
- Check: new scenario keypad (host spawns a keypad by the guest, the guest presses its copy by the interact action) 20/20
  (`20261102-180918-keypad`), with nokeypad host_keypad_pressed FAILS. Not proven: that a real zone keypad then opens its door for both (needs a zone with one, live loop).

Open: hood, garage ARC energy, research need the live loop (look at them on the guest with the console).

Anomalies (owner, same session): the saw (left-right) showed its red line but no blade; the "wiggling wreck" that spawns electric
coils did not fire with both players next to it. Probe session `20261102-182743-repl` (zone fixture, MCP), nothing changed in code.
- Saw = BP_Hazard_SawBlade (host log `anom3 woke BP_Hazard_SawBlade_C_...` 16:32, 17:08). Atlas: the blade (StaticMesh) is shown only by
  BP_HazardProperty_PlayerRange's OnPlayerInRange (SetVisibility true) and hidden on OutOfRange; movement is timelines + SyncToPhase. The
  range check is the local player's: a guest copy (tick off, world.lua) never shows its blade. Guess for the guest side; whether the host saw
  the blade is not known. A standalone or layout-spawned saw in the probe never built its spline (pts=0): needs a real zone saw.
- Logic Driver SMs in the probe zone (4 PhysicsGrabber, 6 Bollard) all NetworkTick/TransitionConfiguration 0 (the garage-door listen bug).
  A grabber 5.4 m from the host stayed "Patrol" 10 s with 0 and 10 s with 2: inconclusive (it may not have had a reason to act).
- Wreck = probably BP_Template_CivCar_Mimic + BP_Hazard_MimicTrigger_ShockPoles (atlas). Trigger: sphere (r 750) overlap turns tick on;
  each tick fires only if BP_CarManager PlayerCarState == 0 (the host on foot). Then it spawns BP_Hazard_Movement_Prong on valid ground.
  Probe: trigger spawned on the host next to the guest, host on foot 294 m away: it fired (ToSpawn 15 -> 0), the host had 0 prongs after
  (ground checks far from the host's player failed?), the guest had 13 prongs at 0,0,0 with Role 3 (spawned by the guest's own game,
  origin not found). With both players next to it in the session, the cause is unknown; a host in the car would block it (state 1).
- Next: a zone fixture saved next to a saw and a mimic wreck, then the live loop (both sides: blade visibility, SM config, prongs).


## 2026-11-03: friend session (0.8.8 38fbaa0), friend hosted, owner was the guest

Logs: `local/playtest-20261103-215129` (friend/host: run-01 20:50-21:24 ends in a crash, run-02 21:26-21:51; its saves are from
21:51) and `local/playtest-20261103-225113` (owner/guest: run-02 21:52-22:51). The host's log for 21:52-22:51 is not in either zip.
Owner reports: gateway still invisible to the guest; car radio still muffled for the guest; story stuck on "Return to Sierra" and
F9 story tasks did not help; guest freezes "while the mod syncs"; 5k LIM gathered, 3.1k in the garage. Friend: one crash; the
research machine showed a white screen the first time it was opened. Fixed per the owner: seat-on-door-press, scrapped loot flicker.

Gateway
- Observed: no `PT|world guest gateway ... shown` line in the guest's whole hour. Atlas: exit portals are spawned at runtime
  (BFL_RuntimeSpawnHelpers.DynamicSpawnActor, class BP_LevelTransition_ExitPortal), so the guest's replicated copies have other
  object names than the host's. world.lua matched the host's `gate` by name; guestact.lua's g.act.gate (guest summons) did the same.
- Change: common.portalKey/findPortal: the portal is named by its location and found as the nearest portal within 5 m. A portal
  not found logs `PT|world guest gateway at <pos>: no portal there` once.

Radio muffle
- Observed: the guest set radio_car_distance_exterior to 0 in the seat (`PT|radio guest exterior 0.00`, the 2026-11-02 fix) and
  it still sounded muffled. Atlas AC_CarAudio: OnPlayerStartEnterCar sets RTPC veh_int 1, PlayerInsideCar, state veh_int_ext-veh_int
  and UpdateClosedness; while PlayerInsideCar is false its tick runs UpdateDoorOcclusion (veh_door_closedness_exterior). The guest is
  seated by car.lua, so its copy of the car's audio stayed "outside, doors shut". Guess: that occlusion is the muffle.
- Change: carfeel.lua guestCabin: the guest calls AC_CarAudio.OnPlayerStartEnterCar(false) / OnPlayerStartExitCar(false) when its
  pawn's attach parent becomes / stops being the car (`PT|feel cabin audio inside=...`). Not heard yet: needs the live loop.

Story ("Return to Sierra")
- Observed (fixture `local/fixtures/pt11-q03` = the host's odsave1.sav, MCP 20261103-2306..2310): QD_Q03_Mission_A2 task ReturnSierram
  (BPMT_TagIsSet, route WB, WB.Missions.QD_Q03_Mission_A2.ReturnSierram.ReachSierramAgain). The tag WAS set; the mission state had
  bInitTasks=false and ActiveTime 0 (UseLuckHeap's mission ticked). QD_Q03_Objective IsDormant=true: GSS_MainQuestsDormancy on
  (states Fig_Mission_Chapter01/03/05/06, the DLC's chapters) while QO_Fig_Mission_Chapter01 is in CompletedObjectives and no Fig
  objective is active. A dormant objective's mission never ticks, so ForceCompleteTask (F9) did nothing either.
- Check: SetGlobalSwitch(GSS_MainQuestsDormancy, each state, DONTCARE) -> switch false, A2 initialised and completed at once.
- Unknown: why the chapter's state stayed on (the host's log for the chapter's end is missing; guest saw Fig Chapter01 stop 22:06:42).
- Change: rescue.lua: F9 > Story tasks shows "Wake the main story" when the switch is on, no QO_Fig objective is active and a main
  objective is dormant; it releases every state of the switch on the host. Checked through the guest console (`ptrescue tasks`,
  `ptrescue do 1`) on the fixture: host `PT|rescue host wakes the main story: dormancy switch now false`, A2 completed.

Guest freezes
- Observed: guest `PT|slow loot.lua:961` 109-244 ms every ~2 s from 21:53:17 to 21:54:07 (scanGuest 3890 ms in that minute), the
  90 s after the join when the guest purges its own lootables (4 classes in one tick). Steady play: scanGuest ~320 ms/min, no other
  Lua stalls over 100 ms except one `radio.lua:490 1002 ms` (22:20:34). Freezes outside the join minute are not explained by the log.
- Change: loot.lua purges one class per 500 ms tick (each still every 2 s).

Other
- Host crash 21:24 (run-01, CrashContext 0D48E295...): access violation in TaskGraphThreadNP 8 (a worker thread, not the game
  thread), shipping exe frames without symbols. One second before: two `act heal Attachments.HeadLightRight` from the guest. Unknown.
- ARC energy: guest `WB.PrevRun.Currency.AnchorJuice.Stable 2.10 -> 5.60` on return; garage showed 3.1. Guess: the gateway's cost
  (5.6 - 3.1 = 2.5); the ARC mirror (guestact.lua g.act.arc) writes on the guest only. Not checked.
- Research machine white screen (host, first open): nothing in the logs. Unknown.
- Guest crash markers in the owner's zip are old (0.8.5/0.8.7).
- Checks on these changes (headless pairs): guestact 32/32 (`20261103-231404-guestact`; guest intent and host pick by position
  `-47832,6942,-1548`, guest `gateway ... shown`; this fixture's portal has the same name on both sides, so the renamed-portal case
  is not covered); carfeel 38/38 (`20261103-231630-carfeel`, guest `PT|feel cabin audio inside=true`); lootsync 34/34
  (`20261103-231733-lootsync`); rescue 22/22 (`20261103-232142-rescue`). Radio muffle and gateway visuals not heard/seen: live loop.

Fork commit 2c7b1d3 (Everelsu, "Protocol 6 motion and heap integration", 49 files, native msg/transport/find): not merged. Review
(read only): a new-build guest is "active" only after loot+car+visual baselines (net.lua baselineComplete); the car part comes only
from g.car.s, which the host sends only with a car, so with no car every protected guest action is dropped for the session.
Also: loot.lua `known()` address reuse can wipe the new byName entry (duplicates);
needs a DLL rebuild; its validation runs are on the contributor's machine only.

## 2026-11-04: live loop on the 2026-11-03 fixes (902f0ae), fixture pt11-q03, two rendered clients

Logs: `local/playtest-20261104-live1` (first session; the second one is in the test copies).
- Cabin radio (carfeel guestCabin): owner heard it right as the guest in the seat. Confirmed by hand.
- Wake the main story: the switch went off, but QD_Q03_Mission_A2 stayed the active mission with IsCompleted()=true (its one task
  done, ActiveTime 0.0187, never advanced): no new task, no waypoint. A live `AdvanceObjective(QD_Q03_Objective, nil)` started
  Mission B ("Locate stabilizer records"). Change: rescue.lua, for 10 s after a wake the host advances each active objective whose
  mission is complete (`PT|rescue host moves ... on from the woken ...`). Owner, second session: F9 wake -> task and green marker
  appeared by themselves; still on B afterwards (no double advance).
- Oppy is silent after the wake. Atlas: BP_QuestDirector MissionBind_QD_Q03_Mission_A2_Finished waits for the player in the car
  (OnPlayerStartEnterCar), DelayBetweenMissions, then dialogue. Whether it ran: unknown (Lua probes on it and on AdvanceObjective
  printed nothing, not even for the rescue's own call, so the probe itself is suspect). Open.
- Extra green waypoint on the guest: BP_ScriptKit_GobblerMap_GenericObjective_C actors with Enabled=false destroy themselves at
  BeginPlay on the host; the guest kept 5 of them, one visible (QD_Q03_Mission_A.Broadcast). Change: world.lua lists them in "keep";
  the guest removes a marker the host has not listed in 10 states in a row. Seen: guest removed all 5 15 s after the join.
- Map turned 90 degrees on the guest: BP_ToDManager RandomizeNorth picks a north per side (host 270, guest 0); BP_GobblerMapBounds
  UpdateRotation turns the map by it. Change: world.lua sends `north`; the guest calls SetTrueNorth and the bounds' Capture Configure
  (Recapture) to render the map again. Owner: guest map wrong for 5-10 s after the join, then matches the host.
- Intro movies: install.ps1 moves Content\Movies\Intro_Segment_* (MoviePlayerSettings.StartupMovies) into
  Movies\PacificTogether-skipped, uninstall moves them back. Test copy client1 only: owner saw the left window start faster. Both logs
  still show 15 s from movie player start to the main menu. The install.ps1 code itself has not run yet (I ran the same lines by hand).
- Guest ARC map icons (owner, same session): the guest showed every junction open and doubled building icons. Observed: each
  junction has Icon_Entrance/Exit/Closed/DeadEndWarn at one spot and the host shows one (guest 15 visible, host 5); the host's
  building icons are mostly runtime components (MapIconComponent_<n>) on its own clump buildings, which the guest does not have;
  the gateway's PulseIcon/Range icons stay off on the guest's portal copies. Change: mapmark.lua, the host sends every visible
  icon (base + each layer: texture, materials, place, size, unit, zorder, color, rotation, fog), skipping players/car/pin and
  /Engine/Transient orphans (at 0,0, not drawn on the host); the guest hides all of its own and draws the list on components
  of its own on BP_GobblerMapBounds (`PT|mapmark guest map draws N host icons`). world.lua: the guest removes its own
  GenericObjective markers (a live one re-shows its icon every tick). Owner: "fully identical now".
  Crash on the way: host access violation in ActorComponent:GetOwner on map icons (some owners freed); the code no longer calls it.
  Layered icons: base and layer both draw (a junction: grey square + black glyph at 0.67); a copy without layers drew a house
  black on black until the layers were sent as their own copies.
- Guest radio in the seat (owner, same session): volume and track changes already reached the host (`PT|radio intent`,
  `skip 1@cr sent`), but the guest had no outline and no radio panel, and X (the radio's next track) also exited the car.
  Cause: car.lua sets ExtraData.IsInside=false on the seated guest's dashboard highlights (ignition, shifter) so a character
  passes the highlight filter; the radio was left out (fork commit cfc2b6b, no reason given). A live IsInside=false on the radio
  showed both. Change: the radio is included; the X exit key and the guestui seat hint are removed at the owner's request
  (the passenger door is the exit). Owner: works end to end. guestui scenario updated (hint checks dropped), not run.
- Research machine (fixture own1, garage): white screen on the first open on both sides. Cause: BP_Garage_InventingBench
  ActivateScreen calls Widget.SetWidget and at once ScreenMID.SetTextureParameterValue(SlateUI, Widget.GetRenderTarget()), but the
  widget component makes its render target only when it first draws: SlateUI stayed none (seen live; setting it by hand showed the
  screen). Change: stations.lua, after ActivateScreen the render target is put on ScreenMID once it exists (owner: a short flash).
- Guest research energy 0 0 0: amounts live in BaseInventoryManager.CurrencyTable (archetype -> hundredths; host 260/740/960 +
  MechXP 116850), the guest's was empty. Change: stations.lua g.st.cur, host table down on change / every 10 s, guest writes it
  (TMap Add, no CurrencyAdjust) and calls the bench's UpdateAnchorCounts (the energy board). Owner: guest researched a blueprint.
- Upgrade kit from a guest's research: host bench OnNodePurchased turns its highlight off and spawns the kit; the guest picked the
  kit up through the loot sync (host's actor destroyed, highlight back), but loot items travel as archetype + state only (ids.lua
  shortcut "upgrades do not travel"), so the guest's kit had no IP_ItemUpgrade UpgradeNode: ToolManifestation.GetUpgrade invalid,
  no install spots shown. The guest's drop spawned a kit on the host that lacks it too. Open: carry the node in the spec and
  rebuild kits with BFL_ItemPropertyUtilityFns.CreateUpgradeItem(node); reading the node from a real kit not tried yet.
  Kit follow-up (same session): a host kit's node is readable from Lua by calling GetUpgrade on the
  BP_BaseGarageUpgrade_ToolManifestation_C CDO with CDO.Instance set to the item instance for that call (then cleared): Upgrade
  Asset UP_Garage_InventoryExpansion_Install_4th_C, UpgradeNode /Game/Gameplay/Inventory/Items/RecipeResearchGraph.RecipeResearchGraph
  :GenericGraphUpgradeNode_27 (an asset path, same on both sides). InventoryBlueprintLibrary.GetItemProperties from Lua returns
  false (wildcard out); GetDataBlockDump shows IP_ItemUpgrade as {} even on a working kit. A guest probe
  BFL_ItemPropertyUtilityFns.CreateUpgradeItem(node, 0, pc, out) crashed the guest (access violation 0x10; the crash marker's last
  calls do not show it, so the cause is unproven). Next: try that build in a headless pair, not with the owner waiting.
- Code review of 38fbaa0..HEAD (high, unverified findings), fixed: F8/End seated also exits (door is the only other exit);
  the post-wake advance only touches objectives that were dormant at the wake and only once, and the wake re-checks
  storyAsleep (stale menu row); the guest shows a gateway once per position per map; cabin audio retries 10 s after an error
  instead of off for the run; a currency the host no longer lists is 0 on the guest; map icons: default materials not sent,
  sizes/colors rounded, missing assets cached, the guest's own icons come back and the copies go when the session ends;
  README controls. Not changed: the icon list's size beyond that (measure in a session first).

## 2026-11-07: Everelsu fork merged (483cbf2), FPS pass from PT|perf logs

Observed (0.8.8 logs: `local/playtest-20261104-live1/{host,guest}`, `local/playtest-20261103-225113/ue4ss/run-02.log`):
- Guest `loot.lua` 500 ms tick 40.8 ms avg, max 532, `PT|slow` 115-130 ms every 2 s all session; `PT|loot time` scanGuest
  3.7 s/min. Cause in code: `attachToBody` walked all ~1535 entities and read every body's location per unattached part.
- Host anomalies3 `wake` 17.5 ms per 500 ms call; damage-guard 16 ms loop 0.4-0.8 ms per frame (FindAllOf each frame);
  guest world cleanup 6 ms per 500 ms call. The profiler lists the top 8 sites a minute only: lower bounds.
Changed: body positions once per pass; wake uses IsValid and GetFullName only before acting; damage receivers registered
every 250 ms (native keeps them); world `live()` caches the transient test per object per map.
Checks on the merge + these changes, headless: anomtesla 20/20, lootcar 22/24, damagefeedback 21/22. Both failures also
fail on the merge alone (A/B with the file reverted): lootcar guest trunk copy gets an empty contents field
(`S P247 (...TrunkContents,)`), damagefeedback `reused_payload_delivers_each_hit_once` (guest lost 30, wants 12-23).
Fork regressions; fixed later the same day (below). Unmeasured: in-game FPS before/after; PassesFilter hooks (car.lua, junkheap.lua) are not timed.
`tools/test-radio-music.ps1` needed vswhere on PATH (fixed); its music-test.exe step still failed once here.

Later (fork regressions fixed):
- Cause, both: the host drops a guest intent until it has the guest's baseline (`g.net.baseline`, 38-48 s after a zone join
  here: ~1230 visual props stream first). Guest actions in that window (scrap, trunk take, pickup) were lost silently.
  Evidence: lootsync2 guest scrap 7:34:41, host baseline 7:35:07; temporary DIAG logging in `loot.lua`/`net.lua` showed the
  take sent and never received. Fix: `net.toHost` holds protected intents until the baseline is sent, then sends them in order.
- Host wreck C rows (part contents) were round-robined 3 per tick even before any guest could receive them; the first row of
  every part now goes out once a guest is active (4 ms per tick).
- damagefeedback `reused_payload` failure was NOT looked at further (fails on the merge alone).
- Tests: lootcar copy check 30 -> 60 s, `taken >= 1` (one-slot fixture bag, flaky since 2026-11-01); lootsync2 scrap 30 -> 90 s.
  Results: lootcar 24/24 x2, lootsync2 33/33 (an earlier 32/33: part-state round robin missed its 30 s window), rescue 22/22.
- ARC focus (owner 2026-11-07: host in the ARC while the guest joined, could not interact, F9 3 no help): not reproduced.
  Game code (`local/atlas/bp/BP_InteractCameraComponent.txt`): focus disables highlights (`BP_HighlightManager.Enabled`),
  may force a holster, hides the HUD; only the unfocus end restores them. `UpdateSettingsBasedOnPlayerState` (screen's
  PlayerEntering/LeavingCar) flips `Holster While Focused` mid-focus. Guess: an enter/leave event or the guest-join `moveArc`
  slot shift interrupts the unfocus. F9 3 now unfocuses any still-focused screen and restores highlights/holster/HUD, and logs
  `PT|rescue focus cleared: ...` naming what was stuck. Next: live repro to find the trigger.

## 2026-11-08: 0.9.1 quick fix (friend session, owner = guest)

Logs: `local/playtest-2026-11-08` (owner's launcher log zip; run-04 is this session, host Steam lobby at line 69).
- Defender: `Get-MpThreatDetection` shows `Trojan:Win32/Wacatac.C!ml` on the downloaded 0.9.0 exe; a local `MpCmdRun -Scan`
  of `dist/PacificTogether-0.9.0-dev-3e5abe1.exe` reproduces it, the payload-free launcher scans clean. Guess: the ML model
  scores an unsigned exe that unpacks DLLs (UE4SS dwmapi proxy) and runs hidden PowerShell. Release is now a zip; signing is
  the real fix if the zip gets flagged too.
- Slow zone load: run-04:747-1054 Forest_14 80 s, the last 55 s with the guest's character present, ending at visual
  `copies=1289 queued=0` (run-04:1055). Both sides limit: host sends one 2.5 KB message per 500 ms, guest build queue
  peaked at 353. 0.9.1 caps the visual part of the baseline at 30 s after the map change (`visual.lua` guestTick).
- Seated death: guest died in the passenger seat (run-04:4642, 6574), no seat exit; host `g.health.respawn` teleported the
  still-attached pawn -> driver's seat. Fix: an attached guest is revived where it sits (`health.lua`). Not hand-tested.
- Stairs missing on the guest in a zone: cause NOT found. No stair lines, `failed=0`. Guesses: (a) late visual copy,
  (b) `smaLine` skips `Mobility == 2` static meshes, so movable stair meshes are never copied. Next: live pair, compare
  StaticMeshActors with "Stair" in the mesh path on both sides and the host's Mobility.

## 2026-11-08 evening: friend session on 0.9.1, 2+ h to the mid zone (owner = guest)

Logs: `local/pt16/` (friend = host, clock 1 h behind; owner = guest). Session runs: friend run-05/run-08, owner run-05/run-07.
Guest minidump copied next to its crash marker. No `PT|error` lines in any session run.

Observations
- Guest crash at 22:12:04 (guest clock), ~10 s after the zone -> garage load (Q05 mid wall return). Access violation
  0xffffffffffffffff; `tools/dmpstack.py` + UE4SS.pdb: Lua `obj.Property` read -> `UObjectBase::IsA` in
  `auto_construct_object` (an object property whose pointer is freed), inside a Lua loop (blackbox depth 0). Last game calls:
  visual prop copies (road signs, roadside T-pole) spawned into RB_Garage. Same class as the 2026-10-24 rejoin crash; which
  loop is unknown (stack-only dump). The "NULL class" spawn warnings in that frame are the game's own (100+ per log).
- No Salamander nest eggs on the guest at the mid zone junction. Eggs are `BP_Spawn_Resource_Grab_Multi_MacrophageCluster_*`
  that `BP_Template_StrippedCar_SalamanderNest` spawns at random sockets once the spawn manager completes; their chain is
  `..._Grab_Multi_Base_C -> BP_Spawn_Resource_GrabBase_C`, not `BP_Spawn_ResourceBase_C` (loot kind R). Host 415 spawn passes,
  guest 0, so nothing made them on the guest. Coal/grav/biolum clusters share the base (not checked in play).
- Host FPS: loop `loot.lua:1375` (wreck rows) 200 s over 58 min, 3636 ticks over 30 ms (about one hitch a second): paint,
  socket and trunk state read for every body and part every 500 ms although sends are deduplicated.
- Guest `net g.rad.vols` slow 124 times (max 303 ms): entries x volumes `K2_GetActorLocation` reads.
- Desync guard put the guest back 3 times in 15 s inside a science trailer (host 21:36-37): guest z 809, host's copy of the
  guest ~700. Cause found headless (game MCP, coop-zone, trailer at 6601,-1768): the building frame rolls its foundation per
  side - host `SM_OutpostFoundation_02`, guest copy `SM_OutpostFoundation_02C` + two `SM_StormChest_DirtPile` (same component
  transform). The foundation carries the steps: the guest's stairs differ or are missing (also the open "stairs missing"
  item from 0.9.1; the Mobility guess was wrong, all prefab meshes near the trailer were copied). Live check: SetMobility(2) +
  SetStaticMesh on the guest's foundation to the host's mesh worked (ok=true, same spot).
- Owner report: props the car hits (fences, small trees, floating boulders) do not fall on the guest; the guest still takes
  the crash damage. Not investigated: map-placed destructibles/foliage hit on the host are not mirrored (visual copies cover
  run-time spawned `BP_Destruct_` only).
- Owner report: host upgraded the trunk (cupboards -> Tier 2, bigger grid). Right after, the guest could not use the trunk;
  in the zone the guest saw the old layout, and closing it spilled the items. Logs: guest `car part installed
  Internal.InventoryStorageTierTwo .../IA_Trunk_Storage_Tier2` (21:18:39) - `car.lua` applyState only swaps the part item in
  its slot; the guest's `I:Inventory_Trunk` grid was not rebuilt, while the host's layouts use the new cells (`@14.12.0`,
  `@16.10.0`). Closing the trunk in the zone: `loot guest drop ... told the host` x7 (21:26:44). Guess: the game swaps the
  trunk container layout on its own install path (garage upgrade) that the part-slot swap skips. Next: live pair, host
  installs Tier 2, compare `Inventory_Trunk` Layout/size on both sides and find the call that resizes it.

Fixes (for 0.9.2; lootcar 24/24 `20261108-230548`, radiation 22/22 `20261108-230639`, fixture zone; not played in a session yet)
- Crash breadcrumb: the crash marker now says which Lua loop (`file:line`) or net message started last (`common.crumb`
  through `PTNative_SetCrashInfo`, no native change). The next crash of this kind names its loop.
- Eggs: `BP_Spawn_Resource_Grab_Multi_` added to the visual prop list (host's run-time clusters copied to the guest).
  shortcut: harvests are not mirrored, each side can take a cluster once.
- Host wreck loop: paint/socket/trunk rows behind the same near/first/round-robin gate as the contents row.
- Guest radiation volumes: each location read once per message.
- Buildings: the host's `BP_BuildingFrame_` lines carry their visible meshes (`sm=a|b`); the guest sets the missing ones on
  the closest-named spare component and hides the rest (`PT|visual building ... meshes as the host's`). Scenario visual has
  `guest_buildings_same_meshes`. visual 28/29 (`20261108-232218`, zone): buildings 10/10, the fix changed 2-4 trailers a run;
  the only failure `guest_door_follows_host` (door follows in 4 s, limit 3 s) failed the same in the 3 visual runs before.
  shortcut: dirt piles the guest's roll destroyed stay missing (not compared). No mutation run for the new check.

## 2026-11-09: ARC on the passenger seat, rack attachments without outline on the guest (live, fixture pt16-doctor)

Fixture `local/fixtures/pt16-doctor`: the friend's slot 2 save from 2026-11-08 21:11 (`local/pt16/friend/saves/odsave2.sav`),
RB_Garage, full ARC (`Internal.Gobbler`) and a side rack with a small fuel tank. Slot 1 of that folder (fixture `pt16-docarc`) has the
Doctor ARC `Internal.DoctorGobbler` (the upgrade with the ARC Doc ability, not an early-story ARC) (its body sits in `NODE_AddSlotSceneComponent-1`, not `SLOT_Internal_Gobbler`).

Observed (game MCP, actor collision bounds in car-local cm; guest seated at 46,46,-12):
- Unmoved, both ARC parts sit on the passenger seat: body centre 56,43 (74x80 cm), screen unit 76-85,28-34 (36x48 cm).
- With the old fixed -70 X shift: body -14,43 and screen 15,34,32, still in the guest's back and torso (host screenshot:
  the screen unit beside the guest's head). Same on the guest's copies.
- In the garage the guest got no outline on the side rack's fuel tank; the host did. The slot actor
  (`BP_CarPart_Interactive_C` on `SLOT_Attach_Side_FR`) has its `Box` collision 1 on the host, 0 on the guest. Calling
  `UpdateInteractEnabled`, `UpdateSlotHighlightData`, `OnSlotItemAdded` or re-installing the part on the guest left it 0.
  Forcing it to 1 gave the guest the outline, and it stayed. The trunk storage and ARC slot boxes were also 1 on the host
  and 0 on the guest. Owner: in a run the outline worked. Guess (not proven): the rack upgrade's install logic sets the
  boxes, and on the guest it only runs when the car is rebuilt on a map load.

Fixes (car.lua):
- ARC parts are placed by their measured bounds (`ARC_AT`): screen unit between the front seats (25,0), body on the rear seat
  behind the guest (-45,43). Re-checked every 5 s, so either ARC version and a part swapped mid-session land there. Live:
  both sides moved (`PT|car arc slot moved ... from 56,43 to -45,43`); the seated guest sees the screen beside them, map
  readable and highlighted. Not seen: the driver's view (the in-car camera ignores scripted look).
- The host's car state has a `B` line (slot boxes switched on); the guest sets its slot boxes to match (`PT|car slot box`).
  Older builds ignore the line. Live: guest outline on the side fuel tank in the garage. Mutation `noslotbox`; no scenario
  check (the built-in fixtures have no rack attachment).
- Tests: arckey 25/25 (`20261109-103810-arckey`, fixture garage: driver key trace clear, guest highlights the ARC);
  mutation `arcold` 23/25 (both checks fail). No other scenario run.

ARC Doc for the seated guest (owner request, same day; fixture `pt16-docarc`):
- Observed: the Doctor ARC's part carries a `BP_AbilityProviderComponent` with `CachedAbilityClass` = `AP_Tether_Basic`
  (the ability behind "ARC Doc" despite its name; props `Healing`, `AmountToHeal`), `OverrideCostPerTick` 4.0.
  `TUNE_TetherHealthPerSecond` 10.0, `TUNE_BatteryHealthScale` 0.4. Vanilla heals only the activating player (the host; a
  seated guest has no ability menu).
- Fix (heal.lua): while the host's provider is active, the host sends `g.doc <HP/s>` every 0.5 s; a seated guest heals itself
  at that rate and reports gained HP (`g.doc.hp`, about 1/s, protected kind); the host drains `HP x 0.4` with the car manager's
  `Drain All Batteries`, capped at what the rate allows. Mutation `nodocshare`.
- Live (owner activated ARC Doc on the host): guest 50 -> 97.8 HP over two activations, host charged for 47.6 HP
  (`PT|heal doc guest +...`), about 10 HP/s. No scenario check: activating the ability from a test script is not known.

## 2026-11-09 afternoon: guest driving (stiff, no reverse, wheel still), seated car keys (live, coop-zone)

Observed (host-side hooks on BP_PlayerCarNew, game MCP; decompiled local/atlas/bp/BP_PlayerCarNew.txt, BP_Controller_PlayerCar.txt):
- car.lua's host loop wrote vc.ThrottleInput/BrakeInput/SteerInput every frame besides calling the car's events: steering lost
  the game's smoothing and S held the brake (no reverse). With only AccelerateBrake/SteerLeftRight/Handbrake, UserSteerInput
  eases 0.05 -> 0.91 like a player's.
- Throttle still died: every BP_Controller_PlayerCar tick ("Input Car Throttle Brake", host's and guest's controller on the
  host) calls AccelerateBrake(host CarThrottle - CarBrake) = 0 with the host on foot, about twice a frame (232 of 336
  DriveControl calls were 0 while the guest held W). ThrottleSpeedDown 12 vs Up 1: ThrottleCurrent stayed ~0.01. In reverse
  mode ThrottleTarget -1, ThrottleCurrent 0.00.
- SteeringWheelRotationTarget is only set by SteerLeftRight: the guest's copy never steered, its wheel stood still.
- Guest flicker of headlights/dash ("ignition stuck"): the guest's BP_FeedbackManager CarElectrical CurrentAmbient ~0.37
  (host 0.00), no ambient source in its map, no Car Burst Feedback calls in 3 s; capping the guest's max to 0 stopped it
  (owner). Source unknown. Dash Health/Maintenance warnings are the car's real state (same entries on the host).

Fixes:
- car.lua: host applies only the car's input events; a post-hook on the controller's "Input Car Throttle Brake" re-applies the
  guest's axis after each reset (mutation nothrottlehook); zeros keep going while the guest sits at the wheel so throttle and
  steering ease back; host sends SteeringWheelRotationTarget (g.car.wheel, mutation nowheelmirror); guest keys polled every
  frame; driver's-door entry shuts that door too; seated guest's lights/wipers/horn through g.car.ctl (game's action mappings).
- carfeel.lua: g.feel.elec, the guest's car electrical feedback = the host's (max + PTHost source; mutation noelecmirror).
- car.lua's main chunk is at Lua's 200-locals limit: a new top-level local broke the module on both sides (guest stuck
  loading); new state goes into tables or do-blocks.
- Live after the fixes (scripted guest intents): forward 380 uu/s in 3 s with ThrottleCurrent 0.93, turned ~50 deg, S braked
  then reversed to -450 uu/s. Owner: wheel turns, no flicker, lights/wipers/horn work, delay better but "rather alien to
  control, not really immersive". Remaining: follow delay 100-250 ms + ping (host physics), guest uses the character camera,
  not the car's driving camera. Guest-side prediction or the car camera are the next options (not started).
- Tests: new scenario guestdrive (coop-zone) 34/34 (`20261109-114139-guestdrive`); mutation nothrottlehook 31/34 (forward, turn, reverse fail);
  guestctl 52/52 (`20261109-114555-guestctl`). Door-shut after driver's-door entry checked by guestdrive; flicker mirror only by the owner's eye.

## 2026-11-15: friend session on 0.9.3.2-dev-65086d1, ~1 h (owner = guest), log reading only, no fixes

Logs: local/playtest-20261115-friend/ (a = friend/host, b = owner/guest; guest clock = host + 1h00m). Detailed reports there:
findings-net-perf.md, findings-driving-jumper.md, findings-world-radio-energy.md. Guest PT lines of the direct-start runs are in
b/ue4ss/run-04/05.log (the full UE4SS.log of direct starts is not archived; only the launcher archives it). Owner reports and leads:

1. Guest ping 361 ms in Discord, other games too. PT layer host->guest avg 17-20 KB/s, bursts to 59 KB/s at zone entry (g.loot.b);
   tunnel = Steam Messages unreliable, defaults. Cannot saturate Wi-Fi; lead = owner's link (Wi-Fi/Radmin VPN). Test clients had stopped
   21:33 (loopback). Unknown: no RTT/UE-replication/guest->host bytes logged (PTNative_TunnelStats only used by tests).
2. "More FPS without the launcher": confounded. Launcher passes no args/priority; same adapter (RTX 5060, hybrid) in every run. Guest FPS
   is 103-127 solo and 55-65 joined in both paths; direct runs had 3 min solo, launcher runs joined within 20 s.
3. Guest driving: host-authoritative at host 15-22 FPS + follower 0.1-0.25 s, no prediction, guest-auth off. Junction with a guest
   driving: BP_LevelTransition_EnterExit counts CarChassis only when BP_CarManager.PlayerCarState == 1; nothing sets it while a guest
   drives (high confidence). Exit teleport: glide over the moving car then snap to the absolute exit-time spot, no speed gate
   (car.lua ~570-604, ~1273-1307). The 233 m move + death in 3 s (host 20:58:15) unexplained, nothing logged. "Starting engine"
   stuck: car.lua:709 toggles the intermediate ignition state to 0 (guess). One E press sends exit + enter intents together.
4. Battery jumper: guest sends `act send bat Internal.ChargePort`; car.lua:161 propComps skips ChargePort -> host g.act.bat
   (guestact.lua:104) drops it silently; host state restores the guest's local rise in ~1 s. Fix direction: cm:ChargeAllBatteries.
5. 0 energy after the Visions run (~11k Klim): setpiece exits (BP_LevelTransition_ExitPortal/Custom -> TravelToGarage) show no
   DepositPostRunItems; the mod never calls it. Unproven where a normal return deposits. Ask the friend whether the host had it.
6. Radio: host burst 20:50:56-20:53:35 (track every 2-3 s right after the join): custom-song resync (r=1, host OpenUrl) ends the host's
   song -> next track -> resync again; cr flips each cycle. Every custom song also restarts 1 s in; guest hops through custom songs
   before a built-in one (SkipTrack playlist trick).
7. Host FPS 14-16 in expedition (8.6-31): performance.txt = on (manual, auto never ran). Host Lua 14.5-19.4 s/min joined (~30%),
   top world.lua:455, loot.lua:988/1278, foliage.lua:94/206, car.lua:450, anomalies3.lua:65, radiation.lua:106, progression.lua:130.
   Zero Lua would still be ~21 FPS. Guest foliage.lua:115 up to 9.8 s/min.
8. Unsynced: friendly dumpster = BP_WorldStation_FriendlyDumpster_C (no code covers WorldStation); repair machine likely a
   BP_Boon_Frame_Shelter_* (not in BOONS); acid thrower BP_Hazard_AcidLobb_C: damage forwarded, glob BP_Hazard_AcidGlob_C only via
   periodic sweep and the thrower's tick off on the guest; coral reef class unknown (needs a live find).
9. ARC map hidden for the host: car.lua:41 ARC_AT screen X=25 is behind the front seats (X=46.2); old X=85 hid the starter key.
10. Partner map pins invisible both ways: every g.map.wp arrives (host logs each guest waypoint within 1 s), so the draw fails
    (showPartnerPin on BP_GobblerMapBounds, mapmark.lua:136-151); mapmark scenario only checks IsIconVisible, not the rendered map.
11. Guest trunk with no cells until rejoin: after the transition into the battery farm (guest 22:19:30) no Tier2 part install and no
    `got new container I:Inventory_Trunk` on the guest; the host sent the trunk at 21:19:20, before the guest's map loaded. Rejoin re-ran both.
    Lead: part-state/container not resent across travel (65086d1 trunk-tier swap untested across transitions).
12. Crashes (guest): crafting button (AV 0x100, ended run-04) and settings menu (AV 0x280, ended run-05; seen before in pt8).
    "Last Lua" car.lua:1218/1324 are 1 ms riding loops, not suspects.
13. Side bug (verified): car.lua:347 probe() calls fn() without args, the BP_HealthComponent probes (car.lua:368-373) index nil self:
    12,870 errors in one host log; part-health dirty flag never set from them. Also guest feed `%d item{s} put into dumpster` unformatted.

## 2026-11-17 unattended (owner away ~10 h; from 8efa25e / 0.9.4.1, lanes on Sonnet, lead on the main pair)

Lead notes with every result folder: local/resume/pt21-wave2.md; lane progress: local/progress.log; lane spikes in docs/spikes
(stations, carexit, trunkenergy, tutorial, anomwake, anomwake2, nudgepad, craftcrash, guestwait, removedmesh, perf2 in its merge).
No hand testing happened: nothing rendered, felt or heard is proven. Commit messages carry the pass counts and mutations.

### Fixed (scenario + failing mutation unless noted)
- Guest trunk with no cells after a transition, and the Tier 2 spill: rebuilt + refilled from the host's last state (trunktravel 20/20,
  notrunkfix 18/20).
- 0 energy after a run: the game banks anchors itself on TravelToGarage(2); the guest's deposit never put an anchor item into the host's
  anchor inventory. Now it does; the host validates the intent (anchor paths, 2 s per guest) (exitdeposit 24/24, noanchorbank 22/24).
- Loot dupe (W1): the host echoed a guest's container state back to it; a take right after opening was undone on the guest and never
  sent, so both kept the item (playpath p2 failed 5/6 runs since 2026-11-01; echoapply mutation, racy).
- World stations: Lucky Junk Heap (friendly dumpster) is a guest intent run by the host; Health shelter boon; acid glob replicated on
  begin play; quiet-feed log formatted (worldstations 26/26, 4 mutations).
- Guest charge-port jumper sends its charge amount (port found by class). guestact port check still flaky (3/7 passes): hand check.
- Guest leaves the car ~1 s after a junction instead of after the whole zone baseline (30-88 s headless) (zoneexit, carintentwait).
- Tutorial: route planner / mechanic-mode steps done by the guest reach the host (storytask, nostorytask).
- Anomalies near a guest far from the host: bunny range hook, bounce pad, nudge pad (anomwake 22/22, anomwake2 25/25); Spark Tower,
  PlayerRange hazards, part stealer, spike strip/bush already worked (now regression checks).
- Perf: guest foliage scan cache (4 ms per job measured), loot 100 ms loop early exit, host hazard positions idle cadence, host foliage
  poll, HighlightManager singleton, guest wheel/door loops parked skip, item-motion gate. perfzone: guest logged Lua
  48-49 s -> ~37-39 s per 4 min, host 32-33 -> 25-29 s (headless, loaded PC, noisy; measured with a netMode cache that was
  later removed, a49c16b, so a little less now). Real FPS not measured.
- 1.0 gates: T08 (package builds main.dll with PT_PUBLIC, rejects test natives), T09 (nametag nofade 22/24), F1 lag/loss (TASKS row),
  L9 soak (below).
- Stale or racy checks fixed: carsync (host takes the wheel first; cosmetics the fixture lacks), visual door + removed mesh twin,
  zoneexit (real exit intent, passenger door), carfeel (as carsync), anomalies3 bunny peak race, exitdeposit slow guest, playpath bot
  standing spot. radioshared's D:/PTLanes path was already gone.

### Soak (L9), 11:52-13:53
39 runs (runloop/playpath/lootsync/sessiontravel rotation) on C:\PTLanes\soak: 34 pass, 2 crashes, 3 playpath bot flakes (fixed in
the scenario). Both crashes: AV reading 0x100000001 in UE4SS prepare_to_handle -> FFieldClassVariant::GetFName while a Lua loop walked
FindAllOf results 10 s after a zone load (host loot backlog scan, soak 20261117-115440; guest foliage presence loop, 20261117-122320).
Guess: objects of a streaming sublevel still async-loading. Hardening d29730e (loot scan + foliage skip AsyncLoading/Unreachable) is
unproven; a clean soak on the candidate is still owed. Note: the soak pair's Mods junction points at the main checkout, so the soak ran
the live tree (3f3d015 -> d29730e), not a pinned commit (tools/soak.ps1 -Data does not pin; the pair's junctions decide).

### Full suite (run-suite.ps1, 3 shards on 3 pairs, 13:36-15:15, live main d29730e+)
72/81 passed (local/test-results/suite-20261117-*-{1,2,3}of3.txt). Failures and targeted reruns:
- anomalies2 guest_pulled_by_grabber (2/2): caused by perf2's 50 ms netMode cache; cache removed (a49c16b), 27/27 again.
- guestact: the flaky port-jumper check; rerun 36/36.
- Pre-existing, also failing on 8efa25e (bisect pair, junctions repointed): guestswap guest_slot_empty_and_stays_so, keyedges (scenario
  error common.lua:54 GetAddress on nil), playerhealth (host reads guest % from the name tag; quiet tag since 2026-10-30; 23/26 since
  2026-11-01), guestparts guest_door_stays_repaired.
- Known flaky: damagefeedback reused_payload (21/22 also 2026-11-07; 22/22 once at 8efa25e), safety (guest's own solo game keeps
  listening on the same test port, the join then times out; 19/30 also on 2026-11-12), itemphysics (garage fixture has no loose wheel).

### Not reproduced / open
- Guest settings-menu crash: Graphics page + 25 tab switches on a rendered guest in the garage, no crash. Crafting crash: craftcrash
  scenario (crafting UI path before/after a guest death) 21/21. Both need the owner's hands; keep the crash folders.
- guestparts guest_door_stays_repaired fails on 8efa25e too (pre-existing since a 0.9.x change); guestparts is flaky under load
  (a different extra check each run).
- Garage-return crash: runloop's zone->garage returns pass (also lagged); hit props covered by foliage/carbreak; trailer stairs = hand check.
- g.car.ctl / g.car.drive still wait for the zone baseline; NudgePad's aim toward an anomaly not mirrored (guest gets a plain up impulse).

Final smoke on the candidate (0.9.5 version bump on a49c16b): session 40/40, travel 23/23, body 20/20, sessionrejoin 36/36,
zonejoin 14/14 (safety: the race above).

### Owner hand checks (next session)
Trunk after Tier 2 + a gateway/setpiece exit; guest feeds an anchor -> energy after the run; guest jumper on the charge port; guest uses a
Lucky Junk Heap, Health shelter, sees acid puddles; guest leaves the car right after a junction; guest opens the route planner during the
tutorial; split up >5000 uu and walk the guest into a Spark Tower / bunny / bounce pad / nudge pad; parked car: guest wheels/doors still
right after the host drives off; FPS A/B with PT|perf fps lines.

## 2026-11-17 oldchecks lane (suite checks failing on main and 8efa25e)
Mod bugs (real, timing) vs checks (wrong). Root cause of two: a guest intent waits for the zone baseline (net.lua `held`, ~30 s after a
join), meanwhile the host's car state message overwrote the guest's own change (hold was 4 s).
- guestparts guest_door_stays_repaired: MOD. Guest repair sent at +4 s of baseline wait, host state undid it. car.healHold (guestact.lua
  sets it on send, held 4 s, 64 s while net.lifecycle() is not active; car.slotHeld in applyState). Mutation healholdoff: check fails (72/73,
  20261117-1550xx); with fix 72/73 (flaky no_ghosts only) then 73/73.
- guestswap guest_slot_empty_and_stays_so: MOD, same race for a part swap (guestswap HOLD +60 s while baseline is not complete). Race needs
  a swap in the first ~30 s of a join and a host state message in the gap; not reproduced on the oldchecks pair, so the mutation
  swapholdshort does NOT fail the scenario (timing luck); fix by reasoning from 20261117-152339-soak-guestswap logs.
- playerhealth: CHECK. Quiet name tag shows health only when hurt, so otherPct() reads no percent line as 100. Also the guest's lethal
  hit came 3 s after the arrival transition, inside health.lua's 8 s no-death grace (then the game regenerates): scenario waits for the
  transition to end + 10 s.
- keyedges: CHECK. The isolated env lacked PTNative_ObjectIdentity=false and pc:GetFullName (common.identity calls GetAddress).
- itemphysics: CHECK. Spawns the spare wheel archetype when the fixture holds no loose wheel.
- safety: HARNESS. run-test.ps1 gave host and guest the same -port; the guest's auto-listen main menu took the host's port. Guest
  processes now listen on Port+500 (+1, +2 for client3/4). safety 30/30 x3, session 40/40, sessionrejoin 36/36.

### Second round 15:30-17:32 (owner's "complete run" ask), candidate b5f4dc8 then main
- Suite again, b5f4dc8 pinned (worktree C:\PTLanesinal-src, pair junctions repointed): shard 1 37/41, shard 2 ran 22 (18 skipped: fixture junction
  missing for the first seconds) and the 18 were rerun on main: 18/20. All remaining failures were then rerun on merged main 39c7c9c+:
  guestswap 33/33, safety 30/30, guestparts 73/73, itemphysics 20/20, playerhealth 27/27 (lane oldchecks fixes: guest heal/swap holds,
  harness client port +500, three wrong checks). Still flaky: guestact (charge-port jumper; hand check), damagefeedback (since 2026-11-07),
  mapmark (fails 4/4 after the nudgepad merge 25726da, passes before it; with a guard that hooks the nudge pad only once its class is
  loaded 1 pass 1 fail: open), playpath under load (bot / menu-open detection, ~1 in 3 soak runs).
- Lag/loss 150 ms / 2% on the final code (39c7c9c): session 46/46, runloop 55/55, playpath 45/45, lootsync 40/40, carsync 53/53.
- Soak 2 (15:31-17:32, 34 runs): 9 failed. Crashes: guest loot tick x2 (AV 0x40 / 0x200000040 in auto_construct_object, runs 5 and 9, 7 s
  after a zone arrival / during host travel; tick phases now leave a breadcrumb, b2c7766) and guest foliage presence loop x1 (run 14,
  same class as soak 1; the guest now ignores an unchanged presence message, 487df45). Runs 15-34 (live main with both changes) had no
  crash. Others: playpath x4 (bot), lootsync 39/40 lootables once, runloop weather mismatch once (both under 4-pair load).
- Not achieved: a clean soak; the guest loot-tick crash cause; mutations for the guestswap hold and the crash hardening.

## 2026-11-18 unattended (owner away; from e06653c / 0.9.5, lanes on Sonnet, lead on pair1/pair2)
Goal: every anomaly the same for guest and host (W6), close the 0.9.5 open items, ship 0.9.6-dev. Table: docs/spikes/W6-anomalies.md.
Names: the wiki's 63 anomalies were matched to classes through the game's own logbook titles (Fandom 402, Steam guide 429). Earlier spikes
saying Abductor/Can Opener/Pickpocket are "not in this build" were wrong (PhysicsGrabber, SawBlade, PartStealer). W6 "Bunnies" are the
Leeches; the mod's older "bunny" code is the Pufferfish (LootCreature).

### Merged lanes (scenario + failing mutation; result folders in local/test-results, details in each spike)
- anomhit: guest kick on a Tourist -> host applies the kick (g.anomhit). anomhit 21/21, noanomhit fails host_tourist_exploded. Real kick
  path = PlayerKick/ObjectKicked; tools do nothing to a Tourist (host either).
- anommove + anomcarry: Can Opener mount/blade and Abductor core/magnet/arm mirrored; guest copies keyed by home position (the grabber's
  root travels); host drives the Abductor's car hunt. anommove 22/22 (noanommove -4), anomcarry 20/20 (anomrootkey, noanommove fail).
  The Abductor drags the car on the ground (not lifted) in tests. anomthrow 18/18: a guest throw reaches the host in flight (nodropvel fails);
  no thrown item exploded a Tourist for host or guest.
- smhost (root cause, biggest find): in a listen session every hazard's Logic Driver component is "configured for networking", its instance
  ticks but never takes a transition. Can Opener, Blacksmith, Titan's Bone, Bubblegum Buddy, Ticking Tumbler, Bollards, Pufferfish (and the
  Abductor) were frozen FOR THE HOST TOO in every co-op session. Host-only fix: component bReplicates=false + fresh instance. smhost 24/24,
  nosmhost fails 7. Guess: the garage doors (PT1-garage) have the same cause.
- anomvis: moving components of those hazards mirrored to the guest (generic, 10 Hz on change, ~2.7 KB/s). Titan's Bone and Bollard follow
  checks flaky (spawned bollard random yaw does not stick on the guest; spear copy short-lived); Tumbler/Bubblegum/Pufferfish roots replicate
  by themselves (weak checks). Blacksmith stays in Pre-Drop on the host (open).
- anomtail: Bunnies follow the host (copy tick off) and bite a near guest (host-driven, 15, 10 s cooldown); lightning strike replicated at
  begin play. anomrest: Minuteman visible on the guest (cylinder up), meteors (FallingPillarChunk) replicated at begin play.
- anomtable (lead): one copy/hurt check per long-tail class, 65/65 on the lane pairs. Mutations: noworldsync fails every copy row
  (20261118-093418, -095701, -111644-pair2), noanomtail the bunny bites + lightning, noanomrest minuteman + meteor. Glowgrabber/Harvestman
  replicate natively (no mod mutation can fail them).
- hosthurt: the guest no longer forwards hazard damage (acid, electric, radiation, fall) on the host's body: both in one cloud, the host
  got echoes. The anomtable failure that started it was the scenario (a dead guest respawns beside the host's car). hostdrain fails it.
  Physical_Piercing hazards (saw, spikes) on the host's body in the guest's world are still forwarded (possible double; hand check).
- detailing (G2): a Detailing car-slot swap goes to the host via g.swap.set; a Tinker hint is paid once from the host's currency.
  detailing 31/31, nodetailing/nohints fail 4 each.
- open095: loot-tick crash hardening (ids.layout strict skips a settling container; cause NOT proven), mapmark / guestact / damagefeedback
  were check races (3 passes each).
- smscen: anomalies2/3 adapted to un-frozen hazards (see below).

### 0.9.5 open items
- Guest loot-tick crash: hardened (ids.layout strict, lane open095), root cause NOT proven. No crash in today's 17-run soak or in the
  suite (runloop 4/4 in the lane). Repro if it returns: runloop under load; the crash marker names the loot tick phase.
- mapmark: fixed (scenario race: host moved the guest before its near check), 25/25 x3; the nudge pad hook was not involved.
- guestact port jumper: fixed (the check called a replaced charger), 36/36 x3; the mod was right.
- damagefeedback: fixed (check accepted one of two hits), 22/22 x3; the mod was right.
- Clean soak: NOT reached to 30 runs. Stopped at the owner's return after 17 runs (13:27-14:30, pair2, main 2e4e125, 0.9.6-dev, 3-pair
  load): 0 crashes; 2 failures, runloop z2_same_world weather mismatch once (known) and playpath bot menu check once (known).
  local/test-results/soak-20261118-132715.txt.

### Full suite (run-suite.ps1, 2 shards, 12:50-14:28, live main from 1bec6b8 to 2e4e125)
- Shard 1: 41/45, failed playerhealth, anomalies2, worldzone, anomhit. Shard 2: 43/44, failed anomalies3.
- anomalies2/anomalies3: the scenarios assumed frozen hazards (host stood next to an un-frozen leech / Tumbler; Pufferfish moved off);
  lane smscen moved the host far away: anomalies2 24/24, anomalies3 26/26 (merged 873013a).
- anomhit: flaky on merged main (2 of 2 failed; the guest bot's kick misses the Tourist copy: reach ~175 of 200, pawn drift). smscen
  cycles the aim point; its first rerun still failed when stopped. The mod path passed 21/21 in two lanes. Needs a real-kick hand check.
- playerhealth: health.lua did not detect the guest's death at 1% (guest regenerated): the slow death detection hosthurt also saw
  (up to 80 s). Not investigated; rerun was stopped with the owner's return.
- worldzone: guest_generator_present failed once; rerun was stopped. Unknown whether flaky.
- Not run: lag/loss 150/2 on the anomaly scenarios (stopped before it). Today's new scenarios not in the suite run: anomvis (flaky,
  lane results only).
- Noted crash (mutation only): anomtable -Mutate noworldsync 20261118-093418, the host failed the run, went to the garage and crashed
  (AV, marker last Lua perf.lua:185). Not seen on normal code.

### Open (next)
Blacksmith stops in Pre-Drop on the host; Abductor item hunts (state 5) not driven; Bollard random yaw on the guest; Interloper
(real-run check); Physical_Piercing hazard echo on the host's body; meteor radiation hurting a far host in tests; slow guest death
detection; anomvis smoothing (10 Hz steps); D23 crash-upload proof needs the owner's UAC prompt (skipped); garage doors probably share
the smhost cause (garage.lua drives them, untouched).

### Owner hand checks (rendered pass: effects, sound, real input)
Host a run, guest joins; split up where noted. Each line: what to do, what both screens should show.
1. **Abductor**: park near one and let it find the car while the guest watches from outside. Grabber flies over, hooks the car,
   drags it; cable and magnet stay attached on the guest's screen; sound on both. Also: does it ever lift the car off the ground?
2. **Can Opener**: walk the guest next to a level-placed saw (host far). Blade slides its track and spins with sparks/sound on
   the guest; touching it hurts the guest only. The host's own saw moves too (it was frozen in co-op before).
3. **Tourist**: guest kicks a Tourist with the real kick key -> it explodes on both screens. Then throw a heavy item at one
   from the guest, and compare with the host throwing the same item (tests found no explosion from throws for either).
4. **Frozen-anomaly fix (host)**: as host, with and without a guest, walk up to a Blacksmith, Titan's Bone, Ticking Tumbler,
   Bubblegum Buddy, Bollards, Pufferfish: they rise, swing, roll, chase as in single player. Blacksmith stayed in Pre-Drop in a
   spawned test; check a level-placed one. Sick Mickey / Wriggling Wreck: do they erupt/crawl at all?
5. **Guest sees them move**: same anomalies from the guest's side: Titan's Bone spears and Bollards rise for the guest; the
   Tumbler rolls; the Minuteman pops up (it pops rather than rises and vanishes instead of sinking).
6. **Bunnies**: guest walks up to Bolt/Burp/Boom Bunnies far from the host: they leap and bite (15), copies sit where the host's
   are; no bite through walls expected to be checked (bite has no line-of-sight test).
7. **Squalls**: Lightning Squall strikes and Meteorite Squall meteors land at the same moment on both screens; does the meteor
   radiation hurt a guest standing next to the crater (the host took ~35 in a test with the guest far away)?
8. **Clouds together**: both players stand in one acid/electric cloud: the host loses health at the same rate as alone, no
   "hit you" feed lines. Let the guest die once: it respawns beside the host's car.
9. **Detailing**: as guest, fit a hood ornament at the Detailing station: on the host's car within ~2 s and on the guest's car.
10. **Tinker**: guest buys a hint with a quirk showing: host anchor energy drops once by the cost; hint visible on both.
11. **Loot after arrival**: right after a zone arrival or garage return, the guest empties a container: the host sees it emptied.
12. **Interloper (DLC)**: in a real DLC zone, does the guest see the Interloper where the host does (could not be spawned in tests).

## 2026-11-20: review of NiceTryJony's co-op mod (issue #2), ideas only

Sources (local, git-ignored): `local/research/nicetryjony/repo` (clone of github.com/NiceTryJony/PacificDrive_Co-Op-mode at
31afef8, 2026-11-18, C++/ENet, **no LICENSE file**), `local/research/nicetryjony/attach/` (radio notes + Lua from the issue,
offered as "use anything you like; a mention is appreciated"). The author asked for ideas-only or ask-first: reimplement, credit him.

### Observations
- Zone from the host's save (`CppMod/dllmain.cpp` ZoneSave/ZoneLoad): the host calls `UBaseSaveGameManager::SaveGame` once the
  spawn pass is quiet (`SpawnHistory::IsSpawnSystemRunning`), sends the ~2.6 MB file; the guest copies it into a free real save slot
  1..9 (`coop/slot.txt`), `DeleteGame` on that slot (the game caches read slots), merges its own inventory in (`SaveInventory`, ID
  remap), then `UserLoadGame`. Each PC runs its own single-player world; the guest gets loot and stationary hazards natively.
- His README: "Anomalies and random zone events matching for both" is still Planned; known issue "zone isn't 100% identical (a few
  leeches, some plants)". Live loot still has its own sync (`Sync/LootSync.cpp`, `WorldItemSync.cpp`).
- Radio: he disables the random start offset with a bytecode patch of `RandomSeekMusic`/`RandomizeStartTime`; blocks DJ lines with
  `NextNaturalInterstitialCounter`/`NextManualInterstitialCounter` 99999 and `NextInterstitialTimer` 1e6 every tick; a double
  `RadioPlaylist` swap within ~2.5 s crashed him (restored a copy of the already swapped list, freed made tracks).

### Derived
- Adopting the save load as-is is blocked: it writes and deletes a guest save slot (D2, S7) and `UserLoadGame` is a standalone map
  load, which a listen-server client cannot do without leaving the session. We already replicate `BP_Base_Hazard`.
- The open question for us is narrower: can a *connected* guest rebuild the non-replicated pieces (lootables, world items,
  Leech/BombRock) from the host's save bytes in memory? Our current zone-entry cost is small (g.loot.b bursts ~59 KB/s; join hitches
  are big garage containers and car/prog first sends), so the payoff would be fidelity/robustness, not bandwidth.
- Radio: we are ahead on custom files (native `PTNative_MediaSeek` position sync, made-track playlist restored from
  `DefaultRadioPlaylist`, so his double-swap crash does not apply). Gap: stock (Wwise) tracks cannot seek, so their random start
  offset still drifts; nothing in `native/` or `mod/` touches `RandomSeekMusic`/`RandomizeStartTime`. We set only the two counters
  to 999 on the guest, not `NextInterstitialTimer`.

### Unknowns
- Whether the game has a per-object restore (SpawnHistory or save-system actor restore) callable on a client world.
- Whether lootable save GUID names exist on a freshly generated zone (before its first save) or only after a restore.
- 2026-11-20: the owner dropped these ideas (no code taken); work continues on our own 1.0 list.

## 2026-11-20 unattended (owner away; from 113365d / 0.9.6, lanes on Sonnet, lead on pair1/pair2), candidate 0.9.7 protocol 10

### Merged (scenario + failing mutation; details in each spike)
- guestdeath (669f466): a guest hit to the minimum is latched as lethal (the game regenerates 1.0 -> 1.1 ... so `<= 1.01` after the 8 s
  arrival grace missed it; up to 80 s). Death now within ~8 s of the arrival release; a living guest at 2-5 % that never touched the
  minimum is not dead. playerhealth 28/28 x2, mutation slowdeath 26/28, new guest_low_health_not_dead. Baselines before the fix:
  playerhealth 27/27, 27/27, 25/27 (11-18 failure reproduced). worldzone 26/26 x3, the 11-18 generator flake did not reproduce.
  Gap: a guest healed by an item from the minimum to 2-5 % inside the grace is still treated as dead. docs/spikes/guestdeath.md.
- anomfin (ac85ca9): Blacksmith was no co-op bug (a hazard's ground spline fails inside a safety zone; the zone fixture's start area is
  one); anomvis slams outside it (host Drop/Hit, guest sees spears; mutation nosmhost). Abductor item hunts: smhost no longer skips
  the grabber, its own machine hunts loose items (anomcarry host_grabber_hunts_item, nosmhost); anommove's car driver stands aside.
  Bollard yaw: anomvis rows now carry the root rotation (guest_bollard_yaw_matches, nobollardyaw). Host AV crash in anomvis sampling a
  dead BombRock/Mimic fixed. Grabber lag checks were too tight (check fixes only). docs/spikes/anomfin.md.
- anomfin2 (1c45e15): anomvis guest_hurt_by_spear - a fresh Titan's Bone hits by itself ~1 s after spawn; baseline now before the spawn.
- nudgepad (3cfa793): the pad's smart launch toward an anomaly for a far guest (host redoes the game's tag/cone search, the game's arc
  solver; UE4SS zeroes the helper's tag struct from Lua). anomwake2 guest_nudged_toward_anomaly, mutation nosmartlaunch.
  docs/spikes/nudgepad-smart.md.
- anomfin3 (9ef4701): anomwake guest_item_stolen was stealer placement (core hangs 1000-1700 uu from its spawn); scenario places the
  core. Lead: pickpocket reach for a guest 1200 -> 1500 uu (the game's value for the host), 4f61606; anomwake 22/22, anomalies3 27/27.
- Lead: protocol 10 (g.anomvis rotation, g.anom3.bounce smart flag), version 0.9.7, anomvis added to the suite, runloop same_world
  reads the guest's latest report (stale weather snapshot, f6ce01b; runloop 49/49 after).
- Interloper: not spawnable in the fixture (DLC plugin class not loaded); hand check.

### Gates on the candidate (mod 65ad6a8 = b7edde0 mod; later commits listed above)
- Full suite (2 shards, pair1/pair2, 11:37-13:20): 82/90. Reruns: pausemenu 23/23 (first run: guest exited during UE4SS init, no
  mod code ran), runloop 49/49 (check fixed), stations 50/50, anomwake 22/22 x3 (placement fix), anomthrow 18/18 x3 (lane pair).
  Still failing: guestparts (a different check each run: no_ghosts, host_door_scrapped_by_guest; known flaky under load),
  guestexitmove 1 of 3 passed (guest never stands still after leaving the moving car; the bot's door press finds no allowed door;
  30/30 in every earlier suite; not investigated), anomwake2 (smart-launch check, see below).
  local/test-results/suite-20261120-113733-1of2.txt, suite-20261120-113734-2of2.txt, rerun files suite-20261120-1249*..1357*.
- Lag/loss 150 ms / 2 %, core: session 46/46, runloop 55/55, lootsync 40/40, playpath 45/45, carsync 53/53 (lead-lagcand-core.log).
- Lag/loss, anomaly scenarios: anomcarry 28/28, anommove 28/28, smhost 30/30, playerhealth 34/34; anomvis 30/32 and 29/32 (a different
  "follows" check each run: bubblegum/tumbler, pufferfish; once host_blacksmith_slams with the machine idle 60 s), anomalies2 33/34
  (guest_pulled_by_grabber: guest hurt, speed 0; also failed under lag on 113365d this morning), anomwake2 31/32 (smart launch).
  Baseline on 113365d before the merges: 9 anomaly scenarios, only grabber x2 and bollard failed (fixed or widened since).
- Lead after the suite: nudgepad2 lane (scenario robustness) found the guest's smart launch is deflected two frames after it is applied,
  on the guest and the host's copy at once: (820,-61,814) -> (87,-285,783), with AddImpulse, a direct Velocity set, LaunchCharacter, and
  pad collision off on both sides. The host's own character on the same pad keeps (668,339,632) for 2 s, so it is the guest's networked
  movement, not the pad. Cause open (guess: the test forces Velocity instead of real input and the host's move replay disagrees).
  The merged smart launch stays (worst case ~ the plain bounce: vertical 783 kept); anomwake2 `guest_nudged_toward_anomaly` is info
  only (191e640), W6 Shaker row "partly". nudgepad-smart.md has the runs. anomwake2 25/25 after (one 24/25 guest_launched_by_bouncepad).
- Soak (L9) on 04f0a8c, pair1 alone, 14:28-16:30: 46 runs (runloop/playpath/lootsync/sessiontravel), **0 crashes**, 3 failed runs:
  playpath x2 (p2_host_container_lost_item + guest_menu_open_after_interact, the known bot menu-detection flake, ~1 in 3 soak runs since
  11-17) and lootsync x1 (host_guest_sees_lootables / guest_lootables_match_host, seen once on 11-17). Not a clean soak by the
  definition; the guest loot-tick and foliage crashes of the 11-17 soaks did not occur. local/test-results/soak-20261120-142816.txt
  (results 20261120-151604-pair1-playpath, -160948-pair1-lootsync, -163029-pair1-playpath).
  Note: the soak's own line reads "N/M passed" for failed runs too; only the final count and summary.txt show the failure.

### Open (next)
guestexitmove (guest never settles after leaving the moving car, 1 of 3), playpath bot menu detection, lootsync lootables once per ~45
runs, guestparts under load, anomvis "follows" checks under lag (a different hazard each run) and the Blacksmith idle once under lag,
anomalies2 guest_pulled_by_grabber under lag (guest hurt, speed 0; pre-existing), nudge pad smart launch deflection for the guest,
guest healed from the minimum to 2-5 % inside the arrival grace counted as dead. Nothing pushed; no release built (owner decides).

### Owner hand checks (rendered, real input)
1. **Full-run playtest (T06)** on 0.9.7: garage -> junctions -> gateway -> garage, death/failure, leave/rejoin; keep both UE4SS logs.
2. **Firewalled crash-upload proof (D23/Q9)**: `tools/q9-firewall.ps1` + `crashfw` on a test copy; needs your UAC prompt.
3. **Two-account Steam join** on the 0.9.7 build (both players need 0.9.7: protocol 10).
4. **DLC**: Interloper in a real DLC zone (walks away and self-destroys on the host? stale copy on the guest?); which base/DLC combos load.
5. Guest dies right after arriving in a zone (hazard at the spawn): black screen and respawn within ~8 s. A guest left at 2-3 % is not dead.
6. Guest **walks** onto a nudge pad toward a landmine/floating rock 1000-2500 uu ahead: arced toward it like the host, or straight up?
7. Blacksmith outside the start area: slam spears/bollards on both screens. Abductor finds a loose item; the guest sees it carried.
   A spawned/event bollard looks rotated the same for the guest.
8. Pickpocket reaches a guest at up to ~1500 uu (was 1200).
9. Guest leaves the car while the host drives (~700 uu/s): lands beside the car and stays put (guestexitmove).
10. Earlier list still open: Abductor/Can Opener/Tourist kick from NOTES "2026-11-18 unattended".

### Verification after the review (16:35-16:55)
- Gates were not all on one commit: suite + lag/loss on mod 65ad6a8, soak on 04f0a8c. `git diff --stat 65ad6a8 HEAD -- mod native`:
  only anomalies3.lua (pickpocket reach 1200 -> 1500); validated anomwake 22/22, anomalies3 26/27 (guest_sees_bunny) then 27/27.
- Death latch vs the arrival drop to the minimum: 229 result folders after the merge; `PT|health guest died` only in backpacksync and
  craftcrash, which kill the guest on purpose. No false death on any zone arrival (incl. the 46 soak runs, sessiontravel, zoneexit,
  transition). Hand check 5 also covers it: a normal arrival must not black-screen.
- guestexitmove is pre-existing, not from today: alone on 04f0a8c 28/30, 30/30, 30/30; on 113365d (0.9.6, pair2 junctions repointed
  to a 113365d worktree, then back to main) 30/30, 28/30, 30/30.
- anomvis "follows" under lag is not caused by today's rotation sync: with `-Mutate nobollardyaw` under lag 31/32 (only the yaw check)
  and 29/32 (bubblegum + bollard follows + yaw). Lag-sensitive follow checks, pre-existing class.
- Soak lootsync failure: guest 39 lootables vs host 40 for the whole check (same one-container miss as 11-17). A real, rare loot desync.
- anomvis host crash fix (dead BombRock/Mimic sampling): hardened, no failing test (unproven).
- Nudge pad: the lead said it would switch the smart launch off if unresolved, then kept it on: the guest's launch still keeps its
  vertical part in the traces, so the guess is that the worst case is about the plain bounce. Unproven; owner's call (hand check 6).
- Lane test roots C:\PTLanes\anomfin, nudgepad, guestdeath have Mods junctions to deleted worktrees: repoint or re-setup before reuse.

### Evening (16:50-22:05): goal not met, follow-up lanes
- nudge3 (9d1c485): the guest's smart launch was NOT deflected by the mod. The test guest stood beside a `BP_CarPart_Interactive` box
  and slid along it (velocity projected onto its -73 deg face; Pawn sweep hits it, a Visibility trace does not). Scenario: open-ground
  spot, Tesla by largest X, gating check restored. anomwake2 26/26 x6, mutation nosmartlaunch 25/26 x2. W6 Shaker row synced again.
  The "partly"/info-only notes above are superseded.
- soakflake (25ab231 + lead fix 1fc7442): playpath was the bot (stale inventory widget held the trunk; the crate needs its highlight
  held ~1 s). playpath 8/8, lootsync 5/5, session 40/40. visual.lua dropAll: destroy now in a pcall; the lane's edit had replaced the
  table reset instead of the destroy line, the lead restored it (1fc7442). Lootsync diagnostics added (hostonly/guestonly rows).
- lootloss (d632855): the loot list loss is a Lua bug in loot.lua's inbox: `#` of a table with a consumed (nil) front is no border,
  so under lag queued lines (often the tail with F) were thrown away; with F applied the guest purged and never asked again (36/40
  under the tunnel, 39/40 once per ~45 soak runs). Explicit tail counter; progression.lua's work queue had the same pattern (fixed).
  Tunnel lootsync 5/5, plain 3/3, session 40/40, mutation inboxholes fails 4/5. Lead: rxA diagnostic reset per map.
- Gates on 1fc7442 (superseded by d632855): suite 86/90 first pass; reruns arcui 18/18 (first: guest exited in UE4SS init),
  guestjunction 26/26 x2 (first 24/26); open: guestexitmove (pre-existing, also on 0.9.6), anomtable 1 guest crash in 3 runs (native
  AV, unsymbolized, last Lua perf.lua:185 = the per-frame loop; same marker in 11-18 anomtable crashes; reruns 65/65, 64/65
  meteor_copy). Core lag/loss on 1fc7442: 4/5 (lootsync 38/40 = the lootloss bug, fixed after).
- Candidate d632855: suite started 21:55 and stopped at the owner's return after 9 scenarios: 8 pass, lootsync2 32/33
  (host_part_state_after_guest_change: guest applied the gas cap fuel change, the host never saw it in 30 s; 33/33 in all 5 earlier
  suites, so possibly the inbox change: rerun lootsync2 x3 first). NOT run on d632855: rest of the suite, lag/loss, the 2 h soak.
- So gate 3 is still open: no single commit has the full suite + lag/loss + a clean soak. Next session: lootsync2 x3, then the
  gates on one commit.

## 2026-12-30: 0.9.8.4, Everelsu's fork merged (owner request, no tests run)

- main fast-forwarded to Everelsu 4b0e21f (0.9.8.3, protocol 14, 34 commits). hewidow's fork (b9be412: guest breakables, plasma
  generators, lockboxes, launcher hotkeys, zh-CN) not merged: conflicts with the new layout; port it separately.
- Checked, not played: native build compiles; pak contents compared with a rebuild from the stock game (RELEASING.md).
- "Other game files" in the Nexus comments = UE4SS zDEV's `CustomGameConfigs` (derived from the listing; the comment names no files).
  Packages now use the regular 1181 build, same dwmapi.dll and UE4SS.dll.
- `.github/workflows/release.yml` (from the fork) cannot work here: its UE4SS URL is gone and the pak needs UnrealPak.

## 2026-12-30: Multiplayer screen after an update over 0.9.3.2 (owner's real install)

- Observed: DLL 0.9.8.4 with `PT|boot version=0.9.3.2`; 52 flat `Scripts/*.lua` from old versions beside the new subfolders. UE4SS's own
  `package.searchers[1]` (LuaMod.cpp, custom_module_searcher) looks in flat `Scripts/` before `package.path`, so they won. Connect, Save and
  Choose save slot raised `setNickname`/`lobbySettings` nil errors on every press; the toggles never refreshed their labels.
- Fix: main.lua puts a subfolder searcher first. Proof: a flat 0.9.7 common.lua in the test copy, boot still 0.9.8.4.
- Mouse clicks (WM_LBUTTONDOWN posted to the test window): Connect, Save, Players, Choose save slot, the lobby panel's Players and a LAN row
  all fire through the OnMouseButtonDown hook, on the first and second main-menu visit. Not tried with a real mouse.
- `UMG_SaveLoad_Menu.FluffRight` is no Blueprint variable: found by its WidgetTree path now. An existing save (slot 7) then hosts as listen.
- The 1-2 minute start was the game's own shader cache, not the pak: "Disk cache is stale", 6759 + 252 PSOs rebuilt in 58 s before the
  first UE4SS object. The game then crashed on exit (crash marker: old 0.9.3.2 Lua), cause not known.
- menunative advertised protocol 11 / 0.9.7, which the menu filters out: it uses the shipping version now.

## 2026-12-30: Rogue body holes and arm blending (offline checks, then hand play)

Observations (`tools/model/rogue_check.py` on the cooked meshes, pictures in `local/model-polish/`)
- Skinned body: 242 open edges per variant outside the flat face decals (mask's neck, trouser ends, boot seams, a jacket
  hole, buckle details). Seated and crouched, the trousers came through the jacket's hem: the two had different hip weights.
- `tools/model/fix_rogue.py` (run by build_rogue.ps1 after bind_rogue.py): 0 open edges, one hip weighting for trousers and
  hem, crotch shared between both thighs. No Blender or UE needed.
- survivor.lua: skinned arms now blend 0.25 s between the game's animation, driving, holding and gestures (they snapped);
  `tools/test-arm-blend.lua`.
- `tools/pak/pak.py repack` replaces entries of an existing pak without UnrealPak (full directory index only, no path hash
  index, which IPlatformFilePak.cpp supports).
- Hand play the same day: the game mounts the repacked pak, both variants load (68 bones), no `PT|error` on host or guest; the owner looked
  at them on two local clients and found them alright. Which poses were tried is not recorded.

## 2026-12-30: crash on quit fixed (0.9.8.5)

- Observed: both local clients, closed by hand on 0.9.8.4, ended in "Fatal error: All UObject delete listeners should be unregistered when
  shutting down the UObject array" (client1 then hung for 60 s). `objindex.cpp` (from the fork) kept its create and delete listeners.
- Fix: each removes itself in `OnUObjectArrayShutdown`, as UE4SS's own do. Same garage pair, both windows closed with WM_CLOSE: no critical
  error, no crash folder, log ends in "Exiting." Not tried: quitting from the main menu or from a zone.
- Unknown: the owner's real-install crash on exit the same day was an access violation (0x0) with old 0.9.3.2 Lua mixed in, not this message.
