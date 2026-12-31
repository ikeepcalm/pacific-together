local UEHelpers = require("UEHelpers")

local M = {
    MOD_VERSION = "0.9.8.5",
    PROTOCOL_VERSION = 14, -- 14: prologue, story and progression snapshots, live garage upgrades, anomaly events; 13: loose item motion, wreck trunk lids, anchor claims and remote aim; 12: StorageSync v2.1 (g.stor.*), unified PT_Coop_P.pak (Rogue 68-bone skin, doors, menus), T2 shredder throw sync (g.st.shredthrow/rate), timeline hand pose/spin/shot; 11: native seat requests, acknowledgements and dashboard states; 10: g.anomvis root rotation (pitch,yaw,roll before the parts), g.anom3.bounce smart flag; 9: g.car.placed (guest exit spot), route/routeend (guest route map), radio pos; 8: 3-4 players (net.share: "<PlayerId>|" on per-player state, targeted heal, g.car.full); 7: map icons (g.map.icons), currencies (g.st.cur), map north; 6: loot drop adoption ("K"), keypad and anchor-take messages; 5: msg.cpp chunks are confirmed ("PT1A|"); a 4 peer never confirms and a 5 sender would stall
}

local MOD_DIR = debug.getinfo(1, "S").source:match("^@(.*[\\/])Scripts[\\/]") or ""
M.modDir = MOD_DIR
local function stripBom(s) return s and s:gsub("^\239\187\191", "") or nil end
M.stripBom = stripBom

-- Mod settings the installer writes to config.ini next to the Scripts folder (missing file or bad line: defaults).
local KEY_BINDS = {
    rescue = "F9",
    unstick = "F8,End",
    ping = "ThumbMouseButton,ThumbMouseButton2",
    heal = "H",
    revive = "E",
    giveup = "R",
    gesture_wave = "J",
    gesture_come = "K",
    gesture_point = "L",
}
local MAX_BINDS = 2
local function parseKeys(raw)
    if type(raw) ~= "string" then return nil end
    local out, seen = {}, {}
    for tok in raw:gmatch("[^,]+") do
        local k = tok:match("^%s*([%w_]+)%s*$")
        if k and not seen[k] then
            seen[k] = true
            out[#out + 1] = k
            if #out >= MAX_BINDS then break end
        end
    end
    return #out > 0 and out or nil
end
local keyBinds, configLang = {}, nil
do
    local f = io.open(MOD_DIR .. "config.ini", "r")
    if f then
        local first, section = true, ""
        for line in f:lines() do
            if first then line, first = stripBom(line), false end
            local trimmed = line:match("^%s*(.-)%s*$")
            if trimmed ~= "" and not trimmed:match("^[#;]") then
                local sec = trimmed:match("^%[([^%]]+)%]$")
                if sec then
                    section = sec:match("^%s*(.-)%s*$"):lower()
                else
                    local k, v = trimmed:match("^([%w_]+)%s*=%s*(.-)%s*$")
                    if k and v and v ~= "" then
                        k = k:lower()
                        if (section == "" or section == "general") and k == "language" then
                            configLang = v
                        elseif (section == "" or section == "keybinds") and KEY_BINDS[k] then
                            local parsed = parseKeys(v)
                            if parsed then keyBinds[k] = parsed end
                        end
                    end
                end
            end
        end
        f:close()
    end
end
function M.configLanguage() return configLang end
function M.keybinds(name)
    local list = keyBinds[name] or parseKeys(KEY_BINDS[name]) or {}
    local copy = {}
    for i = 1, #list do copy[i] = list[i] end
    return copy
end
function M.keybind(name) return M.keybinds(name)[1] end
function M.keybindLabel(name) return table.concat(M.keybinds(name), " / ") end
function M.onKeybind(name, fn)
    for _, k in ipairs(M.keybinds(name)) do
        M.onKey(k, fn)
    end
end

-- Each run also keeps its own copy of our lines (run-01.log .. run-10.log in the mod folder, runs.txt = the last one used): UE4SS.log
-- starts empty at every launch, and a guest who restarted during the friend session 2026-11-01 sent only its last life. The launcher's
-- "Copy logs" takes them all.
local runLog
do
    local f = io.open(MOD_DIR .. "runs.txt", "r")
    local n = f and tonumber(f:read("*l")) or 0
    if f then f:close() end
    n = n % 10 + 1
    f = io.open(MOD_DIR .. "runs.txt", "w")
    if f then f:write(n); f:close() end
    runLog = io.open(string.format("%srun-%02d.log", MOD_DIR, n), "w")
    -- flushed per line: Windows' C runtime has no line buffering, and a crash or a killed game lost the whole buffer (empty files)
    if runLog then runLog:write(os.date("PT run started %Y-%m-%d %H:%M:%S\n")); runLog:flush() end
end
function M.log(fmt, ...)
    local s = string.format(fmt, ...)
    print("[PacificTogether] " .. s .. "\n")
    if runLog then runLog:write(os.date("[%H:%M:%S] "), s, "\n"); runLog:flush() end
end

-- the crash marker names the last Lua loop or net message started: a Lua read of a freed object leaves only UE4SS frames in the
-- dump (guest crash on the garage return, friend session 2026-11-08)
M.crashBase = ""
function M.crumb(where)
    if PTNative_SetCrashInfo then PTNative_SetCrashInfo(M.crashBase .. "\r\nLast Lua started: " .. where) end
end

function M.replicateActor(o)
    if not o:HasAuthority() then return false end
    if o.bReplicates and o.RemoteRole ~= 0 and o.bReplicateMovement and o.bAlwaysRelevant and o.NetUpdateFrequency == 10 then return false end
    o:SetReplicates(true)
    o:SetReplicateMovement(true)
    o.bAlwaysRelevant = true -- default distance culling hides anomalies from a guest across the map
    o.NetUpdateFrequency = 10
    o:ForceNetUpdate()
    return true
end

-- UEHelpers.GetPlayerController/GetWorld run FindAllOf("PlayerController") per call (0.26 ms in a zone, measured 2026-10-22),
-- and every module calls them per item and per tick: keep the local controller and its world while they stay valid.
-- A new map makes new ones, so the old ones fail IsValid and are looked up again.
local worldGeneration = 0
function M.identity(o)
    if not (o and o:IsValid()) or o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) then return nil end
    if PTNative_ObjectIdentity then return PTNative_ObjectIdentity(o:GetAddress()) end
    return o:GetFullName()
end
function M.lease(o)
    local key = M.identity(o)
    return key and { object = o, key = key, world = worldGeneration } or nil
end
function M.resolve(lease)
    if not lease or lease.world ~= worldGeneration then return nil end
    if PTNative_ObjectMatches then
        if PTNative_ObjectMatches(lease.key) then return lease.object end
    elseif M.identity(lease.object) == lease.key then return lease.object end
end
local cachedPC, cachedWorld = nil, nil
local pcLease, worldLease
local function live(pc) return pc and pc:IsValid() and not pc:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
-- the stock helper returns the first player controller, on a host possibly a guest's: the local one is looked for here
function UEHelpers.GetPlayerController()
    if M.resolve(pcLease) then return cachedPC end
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if live(pc) and pc:IsLocalController() then cachedPC, cachedWorld, pcLease, worldLease = pc, nil, M.lease(pc), nil; return pc end
    end
    return CreateInvalidObject() -- no local controller yet (travel): not a guest's
end
local rawWorld = UEHelpers.GetWorld
function UEHelpers.GetWorld()
    if M.resolve(pcLease) and M.resolve(worldLease) then return cachedWorld end
    local w = rawWorld()
    if M.resolve(pcLease) and live(w) then cachedWorld, worldLease = w, M.lease(w) end
    return w or CreateInvalidObject()
end

-- A StaticFindObject or RegisterHook path that is not loaded makes UE4SS scan every object (25-45 ms in a zone, 2026-10-22),
-- and modules retry hooks and asset lookups in loops until a class loads: look paths up in the engine's hash tables
-- (PTNative_Find, main.dll; registered after this script starts, so checked per call) and fail fast on a miss.
local rawFind, rawHook = StaticFindObject, RegisterHook
function StaticFindObject(path, ...)
    if PTNative_Find and type(path) == "string" and select("#", ...) == 0 then return PTNative_Find(path) or CreateInvalidObject() end
    return rawFind(path, ...)
end
function RegisterHook(path, ...)
    if PTNative_Find and type(path) == "string" and not PTNative_Find(path) then error("RegisterHook: " .. path .. " is not loaded") end
    return rawHook(path, ...)
end

-- object lookups per class, for main.lua's PT|perf report (which loops cost what)
M.lookups = {}
local function counted(name, raw)
    return function(class, ...)
        local t = os.clock()
        local r = raw(class, ...)
        local byClass = M.lookups[name] or {}
        M.lookups[name] = byClass
        local c = byClass[class] or { total = 0, n = 0 }
        byClass[class] = c
        c.total, c.n = c.total + os.clock() - t, c.n + 1
        return r
    end
end
FindAllOf, FindFirstOf = counted("FindAllOf", FindAllOf), counted("FindFirstOf", FindFirstOf)

-- Singletons (managers, the game instance) were looked up hundreds of times a minute each (PT|perf lookup, 2026-10-22): the
-- one found is kept while it is live, and every map load drops them all (the old world's go with it).
local SINGLE = { DrivingGameInstance = true, BP_ResourceManager_C = true, BP_InventoryManager_C = true, BP_MainCharacterManager_C = true,
    BP_CarManager_C = true, BP_StatusEffectManager_C = true, BP_ProgressionManager_C = true, BP_QuestManager_C = true,
    BP_DialogueManager_C = true, MessageSystem = true, InventorySystem = true, BP_SaveGameManager_C = true, BP_MusicManager_C = true,
    BP_ToDManager_C = true, BP_StormManager_C = true, BP_AmbienceManager_C = true, BP_Garage_LuckyJunkHeap_C = true,
    BP_FeedbackManager_C = true, BP_HighlightManager_C = true, SpatialTickController = true,
    BP_Carpart_Internal_GobblerScreen_C = true, UMG_GobblerScreen_C = true, BP_FoliageManager_C = true } -- carfeel.lua: ~500 lookups a minute on a rendered host (PT|perf 2026-11-12)
local singles, singleMiss = {}, {}
local rawFirst = FindFirstOf
function FindFirstOf(class)
    if not SINGLE[class] then return rawFirst(class) end
    local o = M.resolve(singles[class])
    if o then return o end
    local t = os.clock()
    if singleMiss[class] and t - singleMiss[class] < 0.25 then return CreateInvalidObject() end
    o = rawFirst(class)
    if live(o) then
        singles[class], singleMiss[class] = M.lease(o), nil
    else
        singleMiss[class] = t
    end
    return o
end

-- Short-TTL FindAllOf cache for hot polled classes (PT|perf showed 3,000+ ms/min spent scanning GUObjectArray for
-- zero-instance hazards/boons in the garage, MusicTrack, PlayerController, characters, car, screens, and singletons).
-- Cleared on every map load; live() filters out any PendingKill objects on every cache hit.
local ALL_TTL = {
    MusicTrack = 30.0,
    BP_GarageInstallation_Spawner_C = 2.0,
    BP_Garage_InventingBench_C = 2.0,
    BP_Garage_LuckyJunkHeap_C = 2.0,
    BP_GarageTransferTube_C = 2.0,
    BP_Carpart_Internal_GobblerScreen_C = 1.0,
    BP_CarPart_Cosmetic_Bobble_Base_C = 1.0,
    BP_CarPart_Cosmetic_Antenna_Base_C = 1.0,
    BP_Boon_Healer_C = 1.0,
    BP_Boon_Charging_C = 1.0,
    BP_Boon_Frame_Shelter_Health_C = 1.0,
    BP_ZoneStorm_Base_C = 1.0,
    BP_Resource_Narrative_Q01_RadioBitsGrabbable_C = 1.0,
    BP_LevelTransition_ExitPortal_C = 0.5,
    BP_PlayerCarNew_C = 0.25,
    PlayerController = 0.15,
    PDP_MainCharacter_C = 0.15,
    BaseCharacter = 0.15,
    BP_Hazard_Leech_C = 0.25,
    BP_Hazard_Tesla_C = 0.25,
    BP_Hazard_PartStealer_C = 0.25,
    BP_Base_Hazard_C = 0.25,
    BP_Crash_Complex_Foliage_Base_C = 0.25,
    AC_PlayerHealthReceiverHelper_C = 0.25,
    SMStateMachineComponent = 0.5,
    BP_CarPart_Hanging_Base_C = 1.0,
    LevelSequenceActor = 0.5,
    UMG_RouteShape_Leg_C = 1.0,
    BP_WorldItem_C = 0.25,
    BP_Hazard_PhysicsGrabber_C = 0.5,
    BP_WaypointActor_C = 0.5,
    BP_Boon_LootCreature_C = 0.5,
    BP_AbilityProviderComponent_C = 1.0,
    BP_WorldStation_FriendlyDumpster_C = 1.0,
    UMG_GobblerScreen_C = 1.0,
    BP_LevelTransition_EnterExit_C = 1.0,
    BP_CarTeleportDestination_C = 0.25,
    BP_CarTeleportOrigin_C = 0.25,
}
local allCache, indexed = {}, {}
local rawAll = FindAllOf
function FindAllOf(class, ...)
    local ttl = select("#", ...) == 0 and (ALL_TTL[class] or (SINGLE[class] and 0.5))
    if not ttl then return rawAll(class, ...) end
    -- Prefer the native O(1) FUObjectArray create/delete listener index (objindex.cpp) when available:
    -- zero full GUObjectArray scans and zero TTL staleness!
    if PTNative_IndexGet and PTNative_IndexTrack and os.getenv("PT_MUTATE") ~= "noobjindex" then
        if not indexed[class] then
            if PTNative_IndexTrack(class) then indexed[class] = true end
        end
        if indexed[class] then
            return PTNative_IndexGet(class)
        end
    end
    local t = os.clock()
    local e = allCache[class]
    if e and t - e.at < ttl then
        local list = e.list
        if #list == 0 then return nil end
        local out = {}
        for i = 1, #list do
            local o = list[i]
            if live(o) then out[#out + 1] = o end
        end
        return #out > 0 and out or nil
    end
    local r = rawAll(class)
    allCache[class] = { at = t, list = r or {} }
    return r
end
-- the cached singleton or nil: module-local first() helpers looped FindAllOf (26 CarManager lookups a second on the host)
-- Keys are polled on the game thread (PlayerController:IsInputKeyDown, edge-detected every 30 ms). A RegisterKeyBind callback runs Lua on
-- UE4SS's own thread while the game thread runs Lua in the same state: even a one-line flag setter corrupted it (guest crashes in
-- luaL_traceback / luaH_next, hand play 2026-10-24). M.onKey("X", fn): fn on the game thread when X goes down (UE key names).
local keys, keyDown = {}, {}
function M.onKey(name, fn) keys[#keys + 1] = { name, fn } end
LoopInGameThreadWithDelay(30, function()
    if #keys == 0 then return end
    local pc = UEHelpers.GetPlayerController()
    if not (pc and pc:IsValid()) then return end
    -- read each key once, edge per key: a second handler of the same key never saw the edge (car.lua's E after cutscene.lua's,
    -- hand test 2026-11-01: the seated guest's E did nothing)
    local now = {}
    for _, k in ipairs(keys) do
        if now[k[1]] == nil then
            local ok, down = pcall(function() return pc:IsInputKeyDown({ KeyName = FName(k[1]) }) end)
            now[k[1]] = ok and down == true
        end
    end
    for _, k in ipairs(keys) do
        if now[k[1]] and not keyDown[k[1]] then
            local okf, e = pcall(k[2])
            if not okf then M.log("PT|error key %s %s", k[1], tostring(e)) end
        end
    end
    for name, down in pairs(now) do keyDown[name] = down end
end)

function M.first(class)
    local o = FindFirstOf(class)
    if live(o) then return o end
    -- the first one can be a dead or old-world object while a live one exists (after a map change or a stream)
    for _, x in ipairs(FindAllOf(class) or {}) do if live(x) then return x end end
end
-- the cached controller and world too: a freed object's address can come back as another object, which IsValid cannot tell
local function forget()
    singles, singleMiss, allCache, cachedPC, cachedWorld, pcLease, worldLease = {}, {}, {}, nil, nil, nil, nil
    if PTNative_IndexReset then pcall(PTNative_IndexReset) end
end
RegisterLoadMapPreHook(forget)
RegisterLoadMapPostHook(forget)

RegisterLoadMapPreHook(function() worldGeneration = worldGeneration + 1 end)
-- A still-valid handle may belong to the world we just left; do not even enter its callback.
function M.defer(ms, fn)
    local generation = worldGeneration
    return ExecuteInGameThreadWithDelay(ms, function()
        if generation == worldGeneration or os.getenv("PT_MUTATE") == "nostaleactions" then fn() end
    end)
end

-- Exit portals are spawned at runtime (BFL_RuntimeSpawnHelpers.DynamicSpawnActor), so their object names differ between the
-- host's and the guest's game (playtest 2026-11-03: gateway never shown on the guest). They are named by where they stand.
function M.portalKey(p)
    local l = p:K2_GetActorLocation()
    return string.format("%.0f,%.0f,%.0f", l.X, l.Y, l.Z)
end
function M.findPortal(key)
    local x, y, z = key:match("^(%-?[%d%.]+),(%-?[%d%.]+),(%-?[%d%.]+)$")
    if not x then return nil end
    local best, bestD, bestRep = nil, 500 * 500, false -- within 5 m; prefer host-replicated (Role == 1)
    for _, p in ipairs(FindAllOf("BP_LevelTransition_ExitPortal_C") or {}) do
        if live(p) then
            local l = p:K2_GetActorLocation()
            local d = (l.X - x) ^ 2 + (l.Y - y) ^ 2 + (l.Z - z) ^ 2
            local rep = p.Role == 1
            if d < 500 * 500 and ((rep and not bestRep) or (rep == bestRep and d < bestD)) then
                best, bestD, bestRep = p, d, rep
            end
        end
    end
    return best
end

-- not cached: a 50 ms cache (perf2, 2026-11-17) broke a guest who played solo and then joined (safety: connection timeout,
-- 30/30 again with the cache off); three engine calls per ask are cheap enough
function M.netMode()
    local ksl, wco = UEHelpers.GetKismetSystemLibrary(), UEHelpers.GetWorldContextObject()
    if not wco or not wco:IsValid() then return "none" end
    if ksl:IsStandalone(wco) then return "standalone" end
    return ksl:IsServer(wco) and "listen" or "client"
end

-- The vanilla PlayerState can briefly contain the connection handshake.
-- UI callers should never display that transport string.
function M.displayPlayerName(state)
    local name = state and state:IsValid() and state:GetPlayerName():ToString() or ""
    if not name:find("^PT|hello ") then return name end
    local persona = name:match(" name=([^ ]+)")
    if persona then return persona:gsub("%%(%x%x)", function(byte) return string.char(tonumber(byte,16)) end) end
    return "Guest"
end

return M
