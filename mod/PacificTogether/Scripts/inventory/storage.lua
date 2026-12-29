-- StorageSync v2.1 (inventory/storage.lua) — Universal Conservation-of-Mass Co-op Storage Sync:
--   Covers ABSOLUTELY ALL shared containers in Pacific Drive:
--     * I: containers from loot.lua (Garage storage, Trunks, Car racks/boxes, Parts Lockers, Matter Regenerator)
--     * L: containers from loot.lua (ALL zone lootables: crates, trunks, lockers, dumpsters, suitcases)
--     * U: universal auto-discovered containers (ANY static world actor with BP_InventoryContainerComponent / DLC cabinets)
--     (Excludes strictly personal containers: player backpack/hands/equipment & PartShredder owned by stations.lua.)
--
--   Anti-Dupe & Anti-Loss Guarantees for Simultaneous Live Editing by 2-4 Players:
--     1. Monotonic per-container revision (`rev`) + per-slot author tracking (`slotRev[k] = { rev, by }`):
--        * Sequential / chunked ops by the same player never self-conflict.
--        * Concurrent edits to DIFFERENT slots merge cleanly on Host (with unsent hostLocalOps broadcast first!).
--     2. Atomic move protection on Host: if a guest's request deletes/shrinks a conflicted slot (e.g. moving an item
--        Host already took) AND adds that same archetype to another slot in the same request, the paired add is also
--        rejected so no clone is created.
--     3. Backpack reconciliation on Guest (`g.stor.fix` + `inFlight` balance):
--        * Both players grabbed the SAME item (or partial stack) into their backpacks within RTT -> Host rejects via
--          g.stor.fix, Guest removes the exact excess count from Inventory_Player (ZERO dupes!).
--        * Guest placed an item from backpack into a slot Host just claimed -> Host rejects via g.stor.fix, Guest
--          returns that exact item (with durability/HP/fuel props!) back into Inventory_Player (ZERO lost items!).
--        * Conflicted intra-container drag -> net backpack balance is 0, container reverts cleanly.
--     4. Post-apply physical 2x2 / 3x2 tile-grid verification on Host:
--        * After applying merged layout to UItemContainer, Host reads back the REAL physical ItemTileLayout!
--        * If multi-cell overlap shifted a tile -> Host broadcasts the true physical layout via g.stor.fix/op.
--        * If container overflowed and could not fit a guest's item -> Host sends g.stor.ret so Guest receives the
--          unplaced item back into Inventory_Player (or drops at feet if backpack is full).
--     5. No self-echo during RTT: accepted guest requests broadcast g.stor.op ONLY to OTHER guests and send a
--        lightweight g.stor.ack (rev|seq|cid) to the requester, clearing only acknowledged inFlight entries (seq <= ackSeq).
--     6. Live simultaneous open-menu editing: tile/named updates apply immediately via per-item RemoveItem + EmplaceSlot
--        (with bAllowOverlap = false in ids.lua) so both players see changes in real time within 50-100 ms.
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local ids = require("ids")
local ov = require("overlay")
local log = common.log

local M = { enabled = os.getenv("PT_MUTATE") ~= "nostoragev2" }
if not M.enabled then return M end

local alive = ids.alive
local function isTransient(o) return o:GetFullName():find("/Engine/Transient", 1, true) ~= nil end
local function q20(n) return math.floor((n + 10) / 20) * 20 end

-- Slot map & item-count helpers (supports both Tile "@x.y.r=entry,..." and Named "!slot=entry,..." layouts)
local function parseLayout(str)
    if type(str) ~= "string" or #str < 1 then return nil, nil end
    local mode = str:sub(1, 1)
    if mode ~= "@" and mode ~= "!" then return nil, nil end
    local map = {}
    if #str > 1 then
        for row in str:sub(2):gmatch("[^,]+") do
            local k, v = row:match("^([^=]+)=(.*)$")
            if k then map[k] = v end
        end
    end
    return mode, map
end

local function copyMap(m)
    local out = {}
    if m then for k, v in pairs(m) do out[k] = v end end
    return out
end

local function buildLayout(mode, map)
    local rows = {}
    for k, v in pairs(map) do
        if v and v ~= "" then rows[#rows + 1] = k .. "=" .. v end
    end
    table.sort(rows)
    return mode .. table.concat(rows, ",")
end

local function diffSlots(oldMap, newMap)
    local ops = {}
    for k, v in pairs(newMap) do
        if oldMap[k] ~= v then ops[#ops + 1] = "+" .. k .. "=" .. v end
    end
    for k in pairs(oldMap) do
        if newMap[k] == nil then ops[#ops + 1] = "-" .. k end
    end
    table.sort(ops)
    return ops
end

-- Parse a slot entry ("spec*n+spec*n") into { [spec] = count }
local function entrySpecs(entry)
    local counts = {}
    if type(entry) ~= "string" or entry == "" then return counts end
    for stack in entry:gmatch("[^+]+") do
        local spec, n = stack:match("^([^*]+)%*(%d+)$")
        if spec and n then counts[spec] = (counts[spec] or 0) + tonumber(n) end
    end
    return counts
end

-- Count total items per spec across an entire slot map
local function mapSpecs(map)
    local totals = {}
    for _, entry in pairs(map or {}) do
        for spec, n in pairs(entrySpecs(entry)) do
            totals[spec] = (totals[spec] or 0) + n
        end
    end
    return totals
end

local function validSlotKey(mode, k)
    if type(k) ~= "string" or #k == 0 or #k > 96 then return false end
    if mode == "@" then return k:match("^%d+%.%d+%.[01]$") ~= nil end
    if mode == "!" then return k:match("^[%w_.]+$") ~= nil end
    return false
end

local function validSlotEntry(v)
    if type(v) ~= "string" or #v == 0 or #v > 4096 then return false end
    for stack in v:gmatch("[^+]+") do
        local spec, n = stack:match("^([^*]+)%*(%d+)$")
        -- Accept both base /Game/... assets and DLC plugin mounts (e.g. /PDFeature_Fig/...); reject /Engine/ & traversal
        if not spec or spec:find("..", 1, true) or spec:find("/Engine/", 1, true) or not spec:match("^/[%w_-]+/[%w_/%.-]+") then return false end
        local cnt = tonumber(n)
        if not cnt or cnt < 1 or cnt > 512 then return false end
    end
    return true
end

local function parseOps(deltaStr, mode)
    local ops = {}
    if not deltaStr or deltaStr == "" then return ops end
    for token in deltaStr:gmatch("[^;]+") do
        local sign = token:sub(1, 1)
        if sign == "+" then
            local k, v = token:sub(2):match("^([^=]+)=(.*)$")
            if k and (not mode or (validSlotKey(mode, k) and validSlotEntry(v))) then
                ops[#ops + 1] = { sign = "+", k = k, v = v }
            end
        elseif sign == "-" then
            local k = token:sub(2)
            if k ~= "" and (not mode or validSlotKey(mode, k)) then
                ops[#ops + 1] = { sign = "-", k = k }
            end
        end
    end
    return ops
end

-- Personal player backpack reconciliation (anti-dupe removal on rejected take / anti-loss return on rejected put or overflow)
local function playerBackpack()
    local im = FindFirstOf("BP_InventoryManager_C")
    if alive(im) and alive(im.Inventory_Player) then return im.Inventory_Player end
    return nil
end

local function removeSpecFromBackpack(spec, count)
    if count <= 0 then return 0 end
    local bp = playerBackpack()
    if not alive(bp) then return 0 end
    local wantPath = spec:match("^[^:]+")
    local removed = 0
    pcall(function()
        local items = {}
        bp:GetAllItems(items)
        -- Pass 1: exact spec match (same durability/HP/fuel/tint); Pass 2: same archetype fallback
        for pass = 1, 2 do
            for _, w in ipairs(items) do
                if removed >= count then break end
                local inst = w:get()
                if alive(inst) and alive(inst.Archetype) then
                    local okS, s = pcall(ids.spec, inst)
                    local p = ids.path(inst.Archetype)
                    if (pass == 1 and okS and s == spec) or (pass == 2 and p == wantPath) then
                        if bp:RemoveItem(inst) then removed = removed + 1 end
                    end
                end
            end
        end
    end)
    return removed
end

local function returnSpecToBackpack(spec, count)
    if count <= 0 then return 0 end
    local bp = playerBackpack()
    local archPath = spec:match("^[^:]+")
    if not archPath then return 0 end
    local world = UEHelpers.GetWorld()
    local returned = 0
    for _ = 1, math.min(count, 256) do
        pcall(function()
            local inst = ids.createInstance(archPath, spec, world)
            if alive(inst) then
                local ok = alive(bp) and bp:AddItem(inst, true)
                if ok then
                    returned = returned + 1
                else
                    -- Backpack full: drop at player's feet so the item is NEVER lost!
                    local pc = UEHelpers.GetPlayerController()
                    local pawn = alive(pc) and pc.Pawn
                    if alive(pawn) and ids.system() then
                        local l = pawn:K2_GetActorLocation()
                        local xf = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = l.X, Y = l.Y, Z = l.Z + 40 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
                        ids.system():SpawnItemInstanceActor(world, xf, inst, 0)
                        returned = returned + 1
                    end
                end
            end
        end)
    end
    return returned
end

-- Registry of StorageSync v2 containers:
--   cid -> { id, get, lootKind ("I"|"L"|nil), rev, reqSeq, mode, map, layout, addr, synced, busy,
--            inFlight = { [slotKey] = { prev = entry|nil, want = entry|nil, seq = number, at = clock } },
--            slotRev = { [k] = { rev, by } } }
local entries = {}
local byAddr = {}
local dirtyCids = {}
local applying = false
local chunkBuf = {}
local hooked = {}
local mapLoadedAt = os.clock()
local nextDiscoverAt = 0
local lastMenuScanAt = 0

local SKIP_OWNER = {
    PDP_MainCharacter_C = true,
    BP_InventoryManager_C = true,
    BP_Garage_PartShredder_C = true,
    BP_Lootable_Base_C = true,
    BP_PlayerCarNew_C = true,
}

local function universalKey(owner, idx)
    local cls = owner:GetClass():GetFName():ToString():gsub("_C$", "")
    local ok, l = pcall(function() return owner:K2_GetActorLocation() end)
    if not (ok and l) then return nil end
    return string.format("U:%s@%d,%d,%d#%d", cls, q20(l.X), q20(l.Y), q20(l.Z), idx)
end

local function registerEntry(cid, getter, lootKind)
    local e = entries[cid]
    if e then
        e.get = getter
        if lootKind then e.lootKind = lootKind end
        return e
    end
    -- loot.lua's I:/L: containers receive baseline from loot.lua; universal U: containers wait for g.stor.snap on Guest
    local synced = (common.netMode() == "listen") or (lootKind ~= nil)
    e = { id = cid, get = getter, lootKind = lootKind, rev = 0, reqSeq = 0, mode = nil, map = nil, layout = nil,
          synced = synced, busy = false, inFlight = {}, slotRev = {} }
    entries[cid] = e
    return e
end

local function syncEntryFromLive(e)
    local c = e.get()
    if not (alive(c) and ids.settled(c)) then return nil end
    local addr = c:GetAddress()
    if e.addr and e.addr ~= addr and byAddr[e.addr] == e.id then byAddr[e.addr] = nil end
    e.addr = addr
    byAddr[addr] = e.id
    local ok, lay = pcall(ids.layout, c, true)
    if not (ok and lay) then return nil end
    local mode, map = parseLayout(lay)
    if not mode then return nil end
    return c, lay, mode, map
end

-- Coordination API called by loot.lua so baseline/sliced fills NEVER echo back as local edits!
function M.owns(cid)
    local e = entries[cid]
    return e ~= nil and e.lootKind ~= nil and e.map ~= nil
end

function M.setApplying(flag)
    applying = flag and true or false
end

function M.setContainerBusy(cid, busy)
    local e = entries[cid]
    if e then e.busy = busy and true or false end
end

function M.onLootApplied(cid, body, getter, lootKind)
    if type(body) ~= "string" then return end
    local e = entries[cid]
    if not e and getter then e = registerEntry(cid, getter, lootKind or "I") end
    if not e then return end
    local mode, map = parseLayout(body)
    if not mode then return end
    e.mode, e.map, e.layout = mode, map, buildLayout(mode, map)
    e.synced = true
    e.busy = false
    dirtyCids[cid] = nil
end

local function isCarAttachedOrManaged(owner, ocls)
    if SKIP_OWNER[ocls] then return true end
    if ocls:find("Lootable", 1, true) or ocls:find("PartStorage", 1, true) or ocls:find("CarPart", 1, true)
        or ocls:find("Trunk", 1, true) or ocls:find("Rack", 1, true) then return true end
    local okP, parent = pcall(function() return owner:GetAttachParentActor() end)
    if okP and alive(parent) then
        local pcls = parent:GetClass():GetFName():ToString()
        if pcls == "BP_PlayerCarNew_C" or pcls:find("Lootable", 1, true) then return true end
    end
    return false
end

local function evictStaleUniversal(addr, keepCid)
    local prev = byAddr[addr]
    if prev and prev ~= keepCid and prev:sub(1, 2) == "U:" then
        entries[prev] = nil
        dirtyCids[prev] = nil
        byAddr[addr] = nil
    end
end

-- Discover ALL loot.lua containers (BOTH I: and L:!) AND any universal static U: containers in the world
local function discoverAll()
    local loot = package.loaded.loot
    local lootAddrs = (loot and loot.trackedContainerAddrs) and loot.trackedContainerAddrs() or {}

    -- 1. Attach to ALL loot.lua I: and L: containers AND seed e.map immediately from loot.lua's cached layout!
    local iterFn = loot and (loot.iterAllContainers or loot.iterNamedContainers)
    if iterFn then
        for cid, info in pairs(iterFn()) do
            local getter = type(info) == "table" and info.get or info
            local lkind = type(info) == "table" and info.kind or "I"
            local initLay = type(info) == "table" and info.lay or nil
            local e = registerEntry(cid, getter, lkind)
            if not e.map and type(initLay) == "string" then
                local pm, pmap = parseLayout(initLay)
                if pm then e.mode, e.map, e.layout = pm, pmap, buildLayout(pm, pmap) end
            end
            if not e.addr then
                local c = getter()
                if alive(c) then
                    local addr = c:GetAddress()
                    evictStaleUniversal(addr, cid)
                    e.addr = addr
                    byAddr[addr] = cid
                    lootAddrs[addr] = true
                end
            else
                byAddr[e.addr] = cid
                lootAddrs[e.addr] = true
            end
        end
    end

    -- Wait for loot baseline on Guest so loot.lua claims all I:/L: containers before universal U: discovery runs
    if common.netMode() == "client" and loot and loot.isBaselineReady and not loot.isBaselineReady() then return end

    -- 2. Universal discovery: ANY static world actor with BP_InventoryContainerComponent not owned by loot.lua or car
    for _, comp in ipairs(FindAllOf("BP_InventoryContainerComponent_C") or {}) do
        if alive(comp) and not isTransient(comp) then
            local okO, owner = pcall(function() return comp:GetOwner() end)
            if okO and alive(owner) and not isTransient(owner) then
                local ocls = owner:GetClass():GetFName():ToString()
                if not isCarAttachedOrManaged(owner, ocls) then
                    local out = {}
                    pcall(function() comp:GetContainers(out) end)
                    local list = out.AllContainers
                    if list then
                        local idx = 0
                        pcall(function()
                            list:ForEach(function(_, w)
                                idx = idx + 1
                                local c = w:get()
                                if alive(c) then
                                    local addr = c:GetAddress()
                                    if not lootAddrs[addr] then
                                        local cid = universalKey(owner, idx)
                                        if cid then
                                            local ownerLease = common.lease(owner)
                                            local compLease = common.lease(comp)
                                            local myIdx = idx
                                            local e = registerEntry(cid, function()
                                                if not (common.resolve(ownerLease) and common.resolve(compLease)) then return nil end
                                                local o2, found = {}, nil
                                                pcall(function() comp:GetContainers(o2) end)
                                                if o2.AllContainers then
                                                    local k = 0
                                                    pcall(function()
                                                        o2.AllContainers:ForEach(function(_, w2)
                                                            k = k + 1
                                                            if k == myIdx then found = w2:get() end
                                                        end)
                                                    end)
                                                end
                                                return alive(found) and found or nil
                                            end, nil)
                                            e.ownerLease = ownerLease
                                            e.addr = addr
                                            byAddr[addr] = cid
                                        end
                                    end
                                end
                            end)
                        end)
                    end
                end
            end
        end
    end

    -- 3. Garage Cosmetic Wall Mounts (BP_Garage_Cosmetic_FramedMount_C: posters, neon signs, banners, guitars, trophies)
    for _, mount in ipairs(FindAllOf("BP_Garage_Cosmetic_FramedMount_C") or {}) do
        if alive(mount) and not isTransient(mount) then
            local okC, c = pcall(function()
                local ext = mount.BP_ExternalContainerComp
                return alive(ext) and ext.Container or nil
            end)
            if okC and alive(c) then
                local addr = c:GetAddress()
                if not lootAddrs[addr] then
                    local cid = universalKey(mount, 1)
                    if cid then
                        local ownerLease = common.lease(mount)
                        local e = registerEntry(cid, function()
                            local cur = common.resolve(ownerLease)
                            if not alive(cur) then return nil end
                            local ok2, c2 = pcall(function()
                                local ext = cur.BP_ExternalContainerComp
                                return alive(ext) and ext.Container or nil
                            end)
                            return (ok2 and alive(c2)) and c2 or nil
                        end, nil)
                        e.ownerLease = ownerLease
                        e.addr = addr
                        byAddr[addr] = cid
                    end
                end
            end
        end
    end

    -- 4. Remnant Ghost / Tombstone (BP_Lootable_Tombstone_C): EquipmentContainer is a NamedItemContainer (!slot=spec*n,...)
    for _, tomb in ipairs(FindAllOf("BP_Lootable_Tombstone_C") or {}) do
        if alive(tomb) and not isTransient(tomb) then
            local okL, l = pcall(function() return tomb:K2_GetActorLocation() end)
            if okL and l then
                local cid = string.format("T:@%d,%d,%d", q20(l.X), q20(l.Y), q20(l.Z))
                local ownerLease = common.lease(tomb)
                local function getTombContainer()
                    local cur = common.resolve(ownerLease)
                    if not alive(cur) then return nil end
                    local okE, ec = pcall(function() return cur.EquipmentContainer end)
                    if okE and alive(ec) then return ec end
                    -- Guest without a local save may spawn Tombstone with nil EquipmentContainer: initialize an empty NamedItemContainer!
                    if common.netMode() == "client" then
                        pcall(function()
                            local im = FindFirstOf("BP_InventoryManager_C")
                            local carEq = alive(im) and im.Inventory_CarEquip or nil
                            if alive(carEq) then
                                local out = {}
                                cur:CopyEquipmentContainer(carEq, out)
                                local cp = out.Copy
                                if alive(cp) then
                                    cp.Slots:ForEach(function(_, w)
                                        local sl = w:get()
                                        if alive(sl) then pcall(sl.RemoveAllItems, sl, {}) end
                                    end)
                                    cur:SetTombstoneContainer(cp)
                                end
                            end
                        end)
                        okE, ec = pcall(function() return cur.EquipmentContainer end)
                        if okE and alive(ec) then return ec end
                    end
                    return nil
                end
                local e = registerEntry(cid, getTombContainer, nil)
                e.ownerLease = ownerLease
                local ec = getTombContainer()
                if alive(ec) then
                    local addr = ec:GetAddress()
                    e.addr = addr
                    byAddr[addr] = cid
                end
            end
        end
    end
end

local function sendToPeers(targetPC, ch, msg, excludePC)
    if targetPC then
        net.toGuest(targetPC, ch, msg)
    elseif excludePC then
        local exAddr = excludePC:GetAddress()
        for _, g in ipairs(net.guests()) do
            if alive(g) and g:GetAddress() ~= exAddr then net.toGuest(g, ch, msg) end
        end
    else
        net.toGuests(ch, msg)
    end
end

local function sendSnap(pc, e, excludePC)
    if not e.layout then return end
    local payload = string.format("%d|%s|%s", e.rev, e.id, e.layout)
    if #payload <= 7500 then
        sendToPeers(pc, "g.stor.snap", payload, excludePC)
        return
    end
    local parts, cur, sz = {}, {}, 0
    for row in e.layout:sub(2):gmatch("[^,]+") do
        if sz > 5000 then parts[#parts + 1] = table.concat(cur, ","); cur, sz = {}, 0 end
        cur[#cur + 1] = row; sz = sz + #row + 1
    end
    parts[#parts + 1] = table.concat(cur, ",")
    local mode = e.layout:sub(1, 1)
    for i, chunk in ipairs(parts) do
        local msg = string.format("%d|%s|%s|%d|%d|%s", e.rev, e.id, mode, i, #parts, chunk)
        sendToPeers(pc, "g.stor.chunk", msg, excludePC)
    end
end

local function sendOps(targetPC, e, ops, channel, excludePC)
    if #ops == 0 then return end
    local ch = channel or "g.stor.op"
    local delta = table.concat(ops, ";")
    local msg = string.format("%d|%s|%s|%s", e.rev, e.id, e.mode or "@", delta)
    if #msg > 7500 then
        sendSnap(targetPC, e, excludePC)
        return
    end
    sendToPeers(targetPC, ch, msg, excludePC)
end

-- Apply layout LIVE to UItemContainer (even while BOTH players have the container open!).
-- For @ (tile) and ! (named) layouts, ids.applyLayout removes ONLY changed slots per-item via RemoveItem()
-- (firing clean UE4 UI notifications without Empty()), so live updates appear immediately on both screens!
local function applyMerged(e, c, mode, map, rev)
    local lay = buildLayout(mode, map)
    applying = true
    pcall(ids.applyLayout, c, lay)
    applying = false

    -- Read back REAL physical layout from UItemContainer (catches 2x2/3x2 tile shifts or full-container overflow!)
    local okR, actualLay = pcall(ids.layout, c, true)
    local actualMode, actualMap = mode, copyMap(map)
    if okR and actualLay then
        local pm, pmap = parseLayout(actualLay)
        if pm then actualMode, actualMap, lay = pm, pmap, actualLay end
    end

    e.mode, e.map, e.layout, e.rev = actualMode, actualMap, lay, rev
    e.synced = true
    dirtyCids[e.id] = nil
    if e.lootKind then
        local loot = package.loaded.loot
        if loot and loot.syncFromStorage then
            local okN, n = pcall(ids.numItems, c)
            pcall(loot.syncFromStorage, e.id, lay, okN and n or nil)
        end
    end
    if e.id == "I:PartsLocker.Incubator.1" then
        local sfx = package.loaded.stations_fx
        if sfx and sfx.onIncubatorContainerChanged then pcall(sfx.onIncubatorContainerChanged) end
    elseif e.id == "I:Inventory_Tubes_In" or e.id == "I:Inventory_Tubes_Out" or e.id == "I:Inventory_GarageTransfer" then
        local sfx = package.loaded.stations_fx
        if sfx and sfx.onTubeContainerChanged then pcall(sfx.onTubeContainerChanged, e.id) end
    elseif e.id:find("U:BP_Garage_Cosmetic_FramedMount@", 1, true) == 1 and e.ownerLease then
        local owner = common.resolve(e.ownerLease)
        local sfx = package.loaded.stations_fx
        if alive(owner) and sfx and sfx.refreshCosmeticMount then pcall(sfx.refreshCosmeticMount, owner) end
    end
    return true, lay, actualMap
end

-- Guest receives full snapshot (for universal U: containers or conflict recovery)
local function acceptSnap(rev, cid, lay)
    if not safety.guest() then return end
    local e = entries[cid]
    if not e then discoverAll(); e = entries[cid] end
    if not e or rev < e.rev then return end
    local c = e.get()
    if not (alive(c) and ids.settled(c)) then return end
    local mode, map = parseLayout(lay)
    if not mode then return end
    e.inFlight = {}
    applyMerged(e, c, mode, map, rev)
end

net.on("g.stor.snap", function(_, data)
    local rStr, cid, lay = data:match("^(%d+)|([^|]+)|(.*)$")
    if rStr and cid and lay then acceptSnap(tonumber(rStr), cid, lay) end
end)

net.on("g.stor.chunk", function(_, data)
    local rStr, cid, mode, iStr, nStr, body = data:match("^(%d+)|([^|]+)|([@!])|(%d+)|(%d+)|(.*)$")
    if not rStr then return end
    local rev, i, n = tonumber(rStr), tonumber(iStr), tonumber(nStr)
    local b = chunkBuf[cid]
    if not b or b.rev ~= rev then b = { rev = rev, mode = mode, n = n, parts = {}, got = 0 }; chunkBuf[cid] = b end
    if not b.parts[i] then b.parts[i] = body; b.got = b.got + 1 end
    if b.got >= b.n then
        chunkBuf[cid] = nil
        acceptSnap(rev, cid, b.mode .. table.concat(b.parts, ","))
    end
end)

-- Reconcile Guest's personal Inventory_Player when Host rejects one or more slots via g.stor.fix!
-- Computes net conservation-of-mass balance across ALL rejected slots in this conflict packet:
--   * net < 0 -> Guest took items from conflicted slot(s) into backpack -> remove excess from Inventory_Player (0 dupes!)
--   * net > 0 -> Guest placed items from backpack into conflicted slot(s) -> return them to Inventory_Player (0 lost items!)
--   * net == 0 -> intra-container drag rejected on both source & dest -> no backpack change needed!
local function reconcileBackpackOnFix(e, fixOps)
    if not next(e.inFlight) then return end
    local netBySpec = {} -- spec -> positive = guest PUT from backpack (return it), negative = guest TOOK to backpack (remove it)
    local matchedAny = false
    for _, op in ipairs(fixOps) do
        local rec = e.inFlight[op.k]
        if rec then
            matchedAny = true
            e.inFlight[op.k] = nil
            local prevC = entrySpecs(rec.prev)
            local wantC = entrySpecs(rec.want)
            local seen = {}
            for spec, cnt in pairs(wantC) do
                seen[spec] = true
                local d = cnt - (prevC[spec] or 0)
                if d ~= 0 then netBySpec[spec] = (netBySpec[spec] or 0) + d end
            end
            for spec, cnt in pairs(prevC) do
                if not seen[spec] then
                    netBySpec[spec] = (netBySpec[spec] or 0) - cnt
                end
            end
        end
    end
    if not matchedAny then return end
    local removedAny, returnedAny = 0, 0
    for spec, delta in pairs(netBySpec) do
        if delta < 0 then
            removedAny = removedAny + removeSpecFromBackpack(spec, -delta)
        elseif delta > 0 then
            returnedAny = returnedAny + returnSpecToBackpack(spec, delta)
        end
    end
    if removedAny > 0 then
        log("PT|storagev2 anti-dupe: removed %d conflicted item(s) from guest backpack", removedAny)
        if ov and ov.post then pcall(ov.post, "Partner took that item first", "warn", "stor.dupe") end
    end
    if returnedAny > 0 then
        log("PT|storagev2 anti-loss: returned %d conflicted item(s) to guest backpack", returnedAny)
        if ov and ov.post then pcall(ov.post, "Slot occupied by partner — item returned", "info", "stor.ret") end
    end
end

-- Guest applies compact slot-delta op (normal g.stor.op or conflict-override g.stor.fix)
local function handleGuestDelta(data, isFix)
    if not safety.guest() then return end
    local rStr, cid, mode, delta = data:match("^(%d+)|([^|]+)|([@!])|(.*)$")
    if not rStr then return end
    local rev = tonumber(rStr)
    local e = entries[cid]
    if not e then discoverAll(); e = entries[cid] end
    if not e then return end
    if isFix then
        if rev < e.rev then return end
    else
        if rev <= e.rev then return end
    end
    local c, curLay, curMode, curMap = syncEntryFromLive(e)
    if not c then return end
    if curMode ~= mode then
        net.toHost("g.stor.ask", cid)
        return
    end
    local ops = parseOps(delta, mode)
    if isFix then reconcileBackpackOnFix(e, ops) end
    local targetMap = copyMap(curMap)
    for _, op in ipairs(ops) do
        if op.sign == "+" then targetMap[op.k] = op.v else targetMap[op.k] = nil end
    end
    applyMerged(e, c, mode, targetMap, rev)
end

net.on("g.stor.op", function(_, data) handleGuestDelta(data, false) end)
net.on("g.stor.fix", function(_, data) handleGuestDelta(data, true) end)

-- Physical grid resync from Host (e.g. 2x2 tile shifted or overflowed): updates container layout & clears inFlight
-- WITHOUT running backpack conflict-reconciliation (overflow returns arrive separately & accurately via g.stor.ret!).
net.on("g.stor.grid", function(_, data)
    if not safety.guest() then return end
    local rStr, cid, mode, delta = data:match("^(%d+)|([^|]+)|([@!])|(.*)$")
    if not rStr then return end
    local rev = tonumber(rStr)
    local e = entries[cid]
    if not e then discoverAll(); e = entries[cid] end
    if not e or rev < e.rev then return end
    local c, curLay, curMode, curMap = syncEntryFromLive(e)
    if not c or curMode ~= mode then return end
    local ops = parseOps(delta, mode)
    for _, op in ipairs(ops) do e.inFlight[op.k] = nil end
    local targetMap = copyMap(curMap)
    for _, op in ipairs(ops) do
        if op.sign == "+" then targetMap[op.k] = op.v else targetMap[op.k] = nil end
    end
    applyMerged(e, c, mode, targetMap, rev)
end)

-- Lightweight revision ACK for the requesting guest: clears ONLY acknowledged inFlight records (seq <= ackSeq)
-- so pipelined follow-up edits made during RTT keep their anti-dupe/anti-loss tracking intact!
net.on("g.stor.ack", function(_, data)
    if not safety.guest() then return end
    local rStr, seqStr, cid = data:match("^(%d+)|(%d+)|([^|]+)$")
    local rev, ackSeq = tonumber(rStr), tonumber(seqStr)
    local e = cid and entries[cid]
    if not (e and rev) then return end
    if rev > e.rev then
        e.rev = rev
        e.synced = true
    end
    if ackSeq then
        for k, rec in pairs(e.inFlight) do
            if (rec.seq or 0) <= ackSeq then e.inFlight[k] = nil end
        end
    end
end)

-- Guest receives overflow return items from Host (e.g. 2x2 item didn't fit after concurrent Host placement)
net.on("g.stor.ret", function(_, data)
    if not safety.guest() or type(data) ~= "string" then return end
    local total = 0
    for token in data:gmatch("[^;]+") do
        local spec, n = token:match("^([^*]+)%*(%d+)$")
        if spec and n and not spec:find("..", 1, true) and not spec:find("/Engine/", 1, true) and spec:match("^/[%w_-]+/[%w_/%.-]+") then
            total = total + returnSpecToBackpack(spec, tonumber(n))
        end
    end
    if total > 0 then
        log("PT|storagev2 overflow return: gave %d item(s) back to guest backpack", total)
        if ov and ov.post then pcall(ov.post, "Container full — item returned to backpack", "warn", "stor.full") end
    end
end)

-- Guest requests full snapshot of a container if out of sync or unsynced
net.on("g.stor.ask", function(pc, cid)
    if not safety.active() or common.netMode() ~= "listen" then return end
    local e = entries[cid]
    if not e then discoverAll(); e = entries[cid] end
    if not e then return end
    local c, lay, mode, map = syncEntryFromLive(e)
    if c then
        e.layout, e.mode, e.map = lay, mode, map
        sendSnap(pc, e)
    end
end)

-- Host receives concurrent-safe, mass-conserving slot-delta request from Guest!
net.on("g.stor.req", function(pc, data)
    if not safety.active() or common.netMode() ~= "listen" then return end
    if type(data) ~= "string" or #data > 12000 then return end
    local baseStr, seqStr, cid, mode, delta = data:match("^(%d+)|(%d+)|([^|]+)|([@!])|(.*)$")
    if not baseStr then return end
    local baseRev, reqSeq = tonumber(baseStr), tonumber(seqStr) or 0
    local senderKey = pc and pc:GetAddress() or "guest"
    local e = entries[cid]
    if not e then discoverAll(); e = entries[cid] end
    if not e or e.busy then return end
    local c, curLay, curMode, curMap = syncEntryFromLive(e)
    if not c or curMode ~= mode then return end

    -- Step 1: Capture AND broadcast any unsent local Host edits BEFORE merging reqOps (never lose hostLocalOps!)
    if e.map then
        local hostLocalOps = diffSlots(e.map, curMap)
        if #hostLocalOps > 0 then
            e.rev = e.rev + 1
            for _, op in ipairs(parseOps(table.concat(hostLocalOps, ";"), curMode)) do
                e.slotRev[op.k] = { rev = e.rev, by = "host" }
            end
            e.map, e.layout = copyMap(curMap), curLay
            sendOps(nil, e, hostLocalOps, "g.stor.op")
        end
    else
        e.map, e.layout, e.mode = copyMap(curMap), curLay, curMode
    end

    -- Step 2: Per-slot conflict detection + atomic intra-container move guard!
    -- If Guest tried to move/split an item out of a conflicted source slot, reject the paired destination add too
    -- so moving an item Host already took can NEVER clone it into the destination slot!
    local reqOps = parseOps(delta, curMode)
    local conflictedSet = {}
    local taintedRemovedSpecs = {} -- spec -> count of conflicted source removals in this request
    for i, op in ipairs(reqOps) do
        local s = e.slotRev[op.k]
        if s and s.rev > baseRev and s.by ~= senderKey then
            conflictedSet[i] = true
            -- Check if this conflicted op was trying to take/remove items (using what was previously in curMap or op)
            if op.sign == "-" then
                -- Mark archetype from current host slot OR generic taint so paired adds don't clone
                taintedRemovedSpecs["*"] = true
                for spec in pairs(entrySpecs(curMap[op.k])) do taintedRemovedSpecs[spec] = true end
            else
                local curC, wantC = entrySpecs(curMap[op.k]), entrySpecs(op.v)
                for spec, cnt in pairs(curC) do
                    if (wantC[spec] or 0) < cnt then taintedRemovedSpecs[spec] = true end
                end
            end
        end
    end
    -- Second pass: if a conflicted removal happened in the same request, also reject paired adds of that spec (atomic move!)
    if next(taintedRemovedSpecs) then
        for i, op in ipairs(reqOps) do
            if not conflictedSet[i] and op.sign == "+" then
                local curC, wantC = entrySpecs(curMap[op.k]), entrySpecs(op.v)
                for spec, cnt in pairs(wantC) do
                    if cnt > (curC[spec] or 0) and (taintedRemovedSpecs[spec] or taintedRemovedSpecs["*"]) then
                        conflictedSet[i] = true
                        break
                    end
                end
            end
        end
    end

    local beforeSpecs = mapSpecs(curMap)
    local appliedOps, rejectOps = {}, {}
    local wantedMap = copyMap(curMap)
    for i, op in ipairs(reqOps) do
        if conflictedSet[i] then
            local curV = curMap[op.k]
            rejectOps[#rejectOps + 1] = curV and ("+" .. op.k .. "=" .. curV) or ("-" .. op.k)
        else
            if op.sign == "+" then wantedMap[op.k] = op.v else wantedMap[op.k] = nil end
            appliedOps[#appliedOps + 1] = (op.sign == "+") and ("+" .. op.k .. "=" .. op.v) or ("-" .. op.k)
        end
    end

    if #appliedOps > 0 then
        e.rev = e.rev + 1
        for _, op in ipairs(parseOps(table.concat(appliedOps, ";"), curMode)) do
            e.slotRev[op.k] = { rev = e.rev, by = senderKey }
        end
        local appliedNow, actualLay, actualMap = applyMerged(e, c, curMode, wantedMap, e.rev)

        -- Step 3: Post-apply physical 2x2 / 3x2 tile-grid verification!
        -- If UE4 shifted a tile or dropped an item because container was physically full, reconcile immediately!
        local physDiff = (appliedNow and actualMap) and diffSlots(wantedMap, actualMap) or {}
        if #physDiff > 0 then
            -- Check if any newly added item from Guest physically failed to fit (overflow!)
            local wantedTotals = mapSpecs(wantedMap)
            local actualTotals = mapSpecs(actualMap)
            local overflowRet = {}
            for spec, wCnt in pairs(wantedTotals) do
                local addedByGuest = wCnt - (beforeSpecs[spec] or 0)
                local missing = wCnt - (actualTotals[spec] or 0)
                if addedByGuest > 0 and missing > 0 then
                    overflowRet[#overflowRet + 1] = spec .. "*" .. math.min(addedByGuest, missing)
                end
            end
            -- Broadcast true physical layout diff: g.stor.grid to requester (layout-only, no double-return!)
            -- and g.stor.op to all other guests; return truly unplaced items via g.stor.ret!
            e.rev = e.rev + 1
            sendOps(pc, e, physDiff, "g.stor.grid")
            sendOps(nil, e, diffSlots(curMap, actualMap), "g.stor.op", pc)
            if #overflowRet > 0 and pc then
                net.toGuest(pc, "g.stor.ret", table.concat(overflowRet, ";"))
            end
        else
            sendOps(nil, e, appliedOps, "g.stor.op", pc)
            if pc and #rejectOps == 0 then
                net.toGuest(pc, "g.stor.ack", string.format("%d|%d|%s", e.rev, reqSeq, e.id))
            end
        end
    end

    if #rejectOps > 0 then
        e.rev = e.rev + 1
        log("PT|storagev2 conflict/grid fix on %s (%d slots via g.stor.fix)", cid, #rejectOps)
        sendOps(pc, e, rejectOps, "g.stor.fix")
    end
end)

-- Native event hooks: mark touched container dirty immediately for 50 ms delta flush!
local function markAddrDirty(c)
    if applying or not alive(c) then return end
    local cid = byAddr[c:GetAddress()]
    if not cid then
        pcall(discoverAll)
        cid = byAddr[c:GetAddress()]
    end
    if cid and M.owns(cid) then
        dirtyCids[cid] = true
    else
        if cid then dirtyCids[cid] = true end
        local loot = package.loaded.loot
        if loot and loot.markContainerDirty then pcall(loot.markContainerDirty, c) end
    end
end

local function ensureHooks()
    for _, path in ipairs({
        "/Script/PenDriverInventory.ItemContainer:AddItem",
        "/Script/PenDriverInventory.ItemContainer:RemoveItem",
        "/Script/PenDriverInventory.NamedItemContainer:AddItem",
        "/Script/PenDriverInventory.NamedItemContainer:RemoveItem",
    }) do
        if not hooked[path] and StaticFindObject(path):IsValid() then
            hooked[path] = true
            pcall(RegisterHook, path, function(self)
                if safety.active() and not applying then markAddrDirty(self:get()) end
            end)
        end
    end
    -- Catch direct slot mutations (e.g. long-hold E on wall mounts via BFL_InventorySlotUtils:Pickup Item from Instance)
    for _, path in ipairs({
        "/Script/PenDriverInventory.ItemSlot:AddItem",
        "/Script/PenDriverInventory.ItemSlot:RemoveItem",
        "/Script/PenDriverInventory.ItemSlot:RemoveAllItems",
    }) do
        if not hooked[path] and StaticFindObject(path):IsValid() then
            hooked[path] = true
            pcall(RegisterHook, path, function(self)
                if not (safety.active() and not applying) then return end
                pcall(function()
                    local s = self:get()
                    if alive(s) then
                        local c = s:GetContainer()
                        if alive(c) then markAddrDirty(c) end
                    end
                end)
            end)
        end
    end
    -- Garage cosmetic wall mounts (BP_Garage_Cosmetic_FramedMount): hold-E dismount & quick mount sync immediately!
    for _, fn in ipairs({ "OnItemDismounted", "OnItemMounted" }) do
        local mpath = "/Game/Gameplay/Inventory/Items/Garage/Cosmetic/BP_Garage_Cosmetic_FramedMount.BP_Garage_Cosmetic_FramedMount_C:" .. fn
        if not hooked[mpath] and StaticFindObject(mpath):IsValid() then
            hooked[mpath] = true
            pcall(RegisterHook, mpath, function(self)
                if not (safety.active() and not applying) then return end
                local m = self:get()
                local lease = alive(m) and common.lease(m) or nil
                if not lease then return end
                common.defer(20, function()
                    if not (safety.active() and not applying) then return end
                    local cur = common.resolve(lease)
                    if not alive(cur) then return end
                    pcall(function()
                        local ext = cur.BP_ExternalContainerComp
                        local c = alive(ext) and ext.Container or nil
                        if alive(c) then markAddrDirty(c) end
                    end)
                end)
            end)
        end
    end
    local closePath = "/Game/Systems/Managers/BP_InventoryManager.BP_InventoryManager_C:RequestPlayerMenuClose"
    if not hooked[closePath] and StaticFindObject(closePath):IsValid() then
        hooked[closePath] = true
        pcall(RegisterHook, closePath, function()
            if not safety.active() then return end
            common.defer(30, function()
                if not safety.active() then return end
                for cid in pairs(entries) do dirtyCids[cid] = true end
            end)
        end)
    end
end

-- Fast 50 ms event-driven delta pump (zero idle work when no containers are dirty and no menu is open!)
LoopInGameThreadWithDelay(50, function()
    if not safety.active() or applying then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then dirtyCids = {}; return end
    if mode == "listen" and #net.guests() == 0 then dirtyCids = {}; return end
    local loot = package.loaded.loot
    if mode == "client" and (net.lifecycle() ~= "active" or (loot and loot.isBaselineReady and not loot.isBaselineReady())) then return end

    -- Catch intra-container tile moves/rotations/takes while a container menu is open (every 100 ms, 1 container = ~0.2 ms!)
    local now = os.clock()
    if now - lastMenuScanAt >= 0.10 then
        lastMenuScanAt = now
        local openAddr = loot and loot.openMenuAddr and loot.openMenuAddr() or nil
        if openAddr then
            local cid = byAddr[openAddr]
            if not cid then discoverAll(); cid = byAddr[openAddr] end
            if cid then
                local e = entries[cid]
                if e and not e.synced and mode == "client" then
                    net.toHost("g.stor.ask", cid)
                else
                    dirtyCids[cid] = true
                end
            end
        end
    end

    if not next(dirtyCids) then return end
    local batch = dirtyCids
    dirtyCids = {}
    for cid in pairs(batch) do
        local e = entries[cid]
        if e and not e.busy then
            if mode == "client" and not e.synced then
                net.toHost("g.stor.ask", cid)
            else
                local c, lay, lmode, map = syncEntryFromLive(e)
                if c then
                    if not e.map then
                        e.mode, e.map, e.layout = lmode, copyMap(map), lay
                    elseif lay ~= e.layout then
                        local ops = diffSlots(e.map, map)
                        if #ops > 0 then
                            if mode == "listen" then
                                e.rev = e.rev + 1
                                for _, op in ipairs(parseOps(table.concat(ops, ";"), lmode)) do
                                    e.slotRev[op.k] = { rev = e.rev, by = "host" }
                                end
                                e.mode, e.map, e.layout = lmode, copyMap(map), lay
                                if e.lootKind and loot and loot.syncFromStorage then
                                    local okN, n = pcall(ids.numItems, c)
                                    pcall(loot.syncFromStorage, e.id, lay, okN and n or nil)
                                end
                                sendOps(nil, e, ops, "g.stor.op")
                            else
                                -- Record per-slot inFlight expectations tagged with per-batch reqSeq for safe ACK cleanup!
                                local baseRev = e.rev
                                local oldMap = e.map
                                e.mode, e.map, e.layout = lmode, copyMap(map), lay
                                if e.lootKind and loot and loot.syncFromStorage then
                                    local okN, n = pcall(ids.numItems, c)
                                    pcall(loot.syncFromStorage, e.id, lay, okN and n or nil)
                                end
                                local curBatch, curSz = {}, 0
                                local function flushReqBatch()
                                    if #curBatch == 0 then return end
                                    e.reqSeq = (e.reqSeq or 0) + 1
                                    local seq = e.reqSeq
                                    local deltaStr = table.concat(curBatch, ";")
                                    for _, op in ipairs(parseOps(deltaStr, lmode)) do
                                        local prev = oldMap[op.k]
                                        local want = (op.sign == "+") and op.v or nil
                                        local existing = e.inFlight[op.k]
                                        e.inFlight[op.k] = { prev = existing and existing.prev or prev, want = want, seq = seq, at = now }
                                    end
                                    net.toHost("g.stor.req", string.format("%d|%d|%s|%s|%s", baseRev, seq, e.id, lmode, deltaStr))
                                    curBatch, curSz = {}, 0
                                end
                                for _, opStr in ipairs(ops) do
                                    if curSz > 0 and curSz + #opStr > 6000 then flushReqBatch() end
                                    curBatch[#curBatch + 1] = opStr
                                    curSz = curSz + #opStr + 1
                                end
                                flushReqBatch()
                            end
                        end
                    end
                end
            end
        end
    end
end)

-- Lightweight background discovery (spread over ticks, < 2 ms per run!) & late-join sync for U: containers
local syncedUniversalTo = {}
LoopInGameThreadWithDelay(2000, function()
    if not safety.active() then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    pcall(ensureHooks)
    local now = os.clock()
    if now >= nextDiscoverAt then
        nextDiscoverAt = now + ((now - mapLoadedAt < 10) and 2.5 or 8.0)
        pcall(discoverAll)
    end
    if mode == "listen" then
        local guests = net.guests()
        if #guests == 0 then syncedUniversalTo = {}; return end
        -- Seed at most 4 uninitialized containers per 2 s tick so the loop NEVER causes a 50+ ms hitch!
        local seeded = 0
        for cid, e in pairs(entries) do
            if not e.map and not e.busy then
                local c, lay, lmode, map = syncEntryFromLive(e)
                if c then e.mode, e.map, e.layout = lmode, copyMap(map), lay end
                seeded = seeded + 1
                if seeded >= 4 then break end
            end
        end
        for _, g in ipairs(guests) do
            local ga = g:GetAddress()
            if not syncedUniversalTo[ga] and net.lifecycle(g) == "active" then
                syncedUniversalTo[ga] = true
                for cid, e in pairs(entries) do
                    if not e.lootKind and e.layout then sendSnap(g, e) end
                end
            end
        end
    end
end)

RegisterLoadMapPreHook(function()
    entries, byAddr, dirtyCids, chunkBuf, syncedUniversalTo = {}, {}, {}, {}, {}
    mapLoadedAt, nextDiscoverAt = os.clock(), 0
end)

-- Test harness hooks (zero runtime overhead in normal play)
M._test = {
    entries = function() return entries end,
    register = registerEntry,
    discover = discoverAll,
    markDirty = function(cid) dirtyCids[cid] = true end,
    reset = function() entries, byAddr, dirtyCids, chunkBuf, syncedUniversalTo = {}, {}, {}, {}, {} end,
    parseLayout = parseLayout,
    diffSlots = diffSlots,
    parseOps = parseOps,
}

return M
