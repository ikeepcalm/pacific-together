-- Comprehensive 14-scenario unit & protocol simulation tests for StorageSync v2.1 (inventory/storage.lua)
-- and fast zone-gate slab geometry (core/transition.lua).
-- Tests the REAL production Lua modules under Host + GuestA + GuestB with personal backpacks, RTT queues,
-- physical 2x2 tile-grid overflow simulation, live open-menu updates, pipelined ACK cleanup, and zone L: crates!

local function makeLayout(tbl)
    local rows = {}
    for k, v in pairs(tbl) do rows[#rows + 1] = k .. "=" .. v end
    table.sort(rows)
    return "@" .. table.concat(rows, ",")
end

local function parseTile(str)
    local out = {}
    if str:sub(1, 1) == "@" and #str > 1 then
        for row in str:sub(2):gmatch("[^,]+") do
            local k, v = row:match("^([^=]+)=(.*)$")
            if k then out[k] = v end
        end
    end
    return out
end

-- Build an isolated mock UE4SS runtime + personal Inventory_Player backpack + load REAL storage.lua
local function spawnPeer(role, addr, wireQueue, peerList)
    local handlers, loops, hooks = {}, {}, {}
    local containers, worldComps, lootApplied = {}, {}, {}
    local baselineReady = true
    local backpack = {} -- list of mock item instances { spec = "/Game/...:d50", path = "/Game/..." }
    local toasts = {}

    local function bpCount(specOrPath)
        local n = 0
        for _, it in ipairs(backpack) do
            if it.spec == specOrPath or it.path == specOrPath then n = n + 1 end
        end
        return n
    end
    local function bpAdd(spec)
        local p = spec:match("^[^:]+")
        local inst = {
            spec = spec, path = p,
            IsValid = function() return true end,
            HasAnyInternalFlags = function() return false end,
            Archetype = { IsValid = function() return true end, HasAnyInternalFlags = function() return false end, _path = p },
        }
        backpack[#backpack + 1] = inst
        return inst
    end

    local fakeBackpack = {
        IsValid = function() return true end,
        HasAnyInternalFlags = function() return false end,
        GetAllItems = function(_, out)
            for _, it in ipairs(backpack) do out[#out + 1] = { get = function() return it end } end
        end,
        RemoveItem = function(_, inst)
            for i, it in ipairs(backpack) do
                if it == inst then table.remove(backpack, i); return true end
            end
            return false
        end,
        AddItem = function(_, inst)
            backpack[#backpack + 1] = inst
            return true
        end,
    }
    local fakeInvMgr = {
        IsValid = function() return true end,
        HasAnyInternalFlags = function() return false end,
        Inventory_Player = fakeBackpack,
    }
    local fakeInvLib = {
        IsValid = function() return true end,
        HasAnyInternalFlags = function() return false end,
        CreateItemInstance = function(_, _, arch)
            return {
                spec = arch._path, path = arch._path,
                IsValid = function() return true end,
                HasAnyInternalFlags = function() return false end,
                Archetype = arch,
            }
        end,
    }
    local fakePC = {
        IsValid = function() return true end,
        HasAnyInternalFlags = function() return false end,
        GetAddress = function() return addr end,
    }

    local function makeContainerObj(rec)
        return {
            IsValid = function() return true end,
            HasAnyInternalFlags = function() return false end,
            GetAddress = function() return rec.addr end,
            _rec = rec,
        }
    end

    local mocks = {}
    mocks.UEHelpers = { GetWorld = function() return {} end, GetPlayerController = function() return fakePC end }
    mocks.common = {
        netMode = function() return role end,
        log = function() end,
        defer = function(_, fn) fn() end,
        lease = function(o) return o end,
        resolve = function(o) return o end,
    }
    mocks.safety = {
        active = function() return true end,
        guest = function() return role == "client" end,
    }
    mocks.overlay = {
        post = function(msg, lvl, tag) toasts[#toasts + 1] = { msg = msg, lvl = lvl, tag = tag } end,
    }
    mocks.net = {
        on = function(ch, fn) handlers[ch] = fn end,
        guests = function() return peerList end,
        lifecycle = function() return "active" end,
        toHost = function(ch, data)
            wireQueue[#wireQueue + 1] = { to = "host", fromPC = fakePC, ch = ch, data = data }
        end,
        toGuest = function(pc, ch, data)
            wireQueue[#wireQueue + 1] = { to = pc:GetAddress(), fromPC = fakePC, ch = ch, data = data }
        end,
        toGuests = function(ch, data)
            for _, g in ipairs(peerList) do
                wireQueue[#wireQueue + 1] = { to = g:GetAddress(), fromPC = fakePC, ch = ch, data = data }
            end
        end,
    }
    mocks.ids = {
        alive = function(o) return o ~= nil and o.IsValid and o:IsValid() end,
        settled = function(o) return o ~= nil end,
        path = function(a) return a._path end,
        spec = function(inst) return inst.spec end,
        createInstance = function(p, s)
            return { IsValid = function() return true end, HasAnyInternalFlags = function() return false end, spec = s, path = p }
        end,
        setProps = function(inst, s) inst.spec = s end,
        archetype = function(p) return { IsValid = function() return true end, HasAnyInternalFlags = function() return false end, _path = p } end,
        system = function() return nil end,
        layout = function(c) return makeLayout(c._rec.slots) end,
        applyLayoutState = function(c, lay)
            local cur, nxt = c._rec.slots, parseTile(lay)
            local function shape(m)
                local r = {}
                for k, v in pairs(m) do r[#r + 1] = k .. "=" .. (v:gsub(":[dfbh][%d%.%+%-eE]+", "")) end
                table.sort(r)
                return table.concat(r, ",")
            end
            if shape(cur) ~= shape(nxt) then return false end
            c._rec.slots = nxt
            return true
        end,
        applyLayout = function(c, lay)
            c._rec.applyCalls = c._rec.applyCalls + 1
            local nxt = parseTile(lay)
            -- Optional physical grid simulator (e.g. simulate full container rejecting an overflowing slot)
            if c._rec.physFilter then nxt = c._rec.physFilter(nxt) end
            c._rec.slots = nxt
        end,
        numItems = function(c)
            local n = 0; for _ in pairs(c._rec.slots) do n = n + 1 end; return n
        end,
    }
    mocks.loot = {
        trackedContainerAddrs = function()
            local t = {}
            for _, rec in pairs(containers) do if rec.lootKind then t[rec.addr] = true end end
            return t
        end,
        iterAllContainers = function()
            local t = {}
            for cid, rec in pairs(containers) do
                if rec.lootKind then
                    t[cid] = { get = function() return rec.obj end, kind = rec.lootKind, lay = rec.initLay }
                end
            end
            return t
        end,
        isMenuBox = function(c) return c._rec.menuOpen == true end,
        openMenuAddr = function()
            for _, rec in pairs(containers) do if rec.menuOpen then return rec.addr end end
            return nil
        end,
        isBaselineReady = function() return baselineReady end,
        syncFromStorage = function(id, lay, n) lootApplied[id] = { lay = lay, n = n } end,
    }

    local env = setmetatable({
        package = { loaded = { loot = mocks.loot } },
        require = function(name) return assert(mocks[name], "missing mock " .. name) end,
        EInternalObjectFlags = { PendingKill = 1 },
        StaticFindObject = function(p)
            if p == "/Script/PenDriverInventory.Default__InventoryBlueprintLibrary" then return fakeInvLib end
            return { IsValid = function() return true end, _path = p }
        end,
        FindFirstOf = function(cls)
            if cls == "BP_InventoryManager_C" then return fakeInvMgr end
            return nil
        end,
        RegisterHook = function(p, fn) hooks[p] = fn end,
        RegisterLoadMapPreHook = function() end,
        LoopInGameThreadWithDelay = function(ms, fn) loops[ms] = fn end,
        FindAllOf = function(cls)
            if cls == "BP_InventoryContainerComponent_C" then return worldComps end
            return {}
        end,
    }, { __index = _G })

    local chunk = assert(loadfile("mod/PacificTogether/Scripts/inventory/storage.lua", "t", env))
    local mod = chunk()

    return {
        role = role, addr = addr, pc = fakePC, mod = mod,
        handlers = handlers, loops = loops, hooks = hooks,
        containers = containers, worldComps = worldComps, lootApplied = lootApplied,
        backpack = backpack, bpCount = bpCount, bpAdd = bpAdd, toasts = toasts,
        setBaselineReady = function(v) baselineReady = v end,
        addContainer = function(cid, caddr, initialSlots, lootKind)
            local lk = (lootKind == true) and "I" or (lootKind or nil)
            local rec = { addr = caddr, slots = {}, menuOpen = false, applyCalls = 0, lootKind = lk, initLay = makeLayout(initialSlots or {}) }
            for k, v in pairs(initialSlots or {}) do rec.slots[k] = v end
            rec.obj = makeContainerObj(rec)
            containers[cid] = rec
            return rec
        end,
        tick50 = function() loops[50]() end,
        tick2000 = function() loops[2000]() end,
        deliver = function(pkt)
            local h = handlers[pkt.ch]
            if h then h(pkt.fromPC, pkt.data) end
        end,
    }
end

local function drainWire(wire, byAddr)
    local n = 0
    while #wire > 0 do
        local pkt = table.remove(wire, 1)
        n = n + 1
        local dst = byAddr[pkt.to]
        if dst then dst.deliver(pkt) end
    end
    return n
end

-- TEST 1: Concurrent hostLocalOps + guest g.stor.req on different slots
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local base = { ["0.0.0"] = "/Game/Items/Scrap*5" }
    local hRec = host.addContainer("I:Inventory_Garage", 1001, base, "I")
    local aRec = gA.addContainer("I:Inventory_Garage", 1001, base, "I")
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("I:Inventory_Garage"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50()
    drainWire(wire, byAddr)

    hRec.slots["1.0.0"] = "/Game/Items/Wrench*1"
    aRec.slots["2.0.0"] = "/Game/Items/Plastic*3"
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50()
    drainWire(wire, byAddr)
    host.tick50(); gA.tick50(); drainWire(wire, byAddr)

    assert(hRec.slots["1.0.0"] == "/Game/Items/Wrench*1" and hRec.slots["2.0.0"] == "/Game/Items/Plastic*3")
    assert(aRec.slots["1.0.0"] == "/Game/Items/Wrench*1" and aRec.slots["2.0.0"] == "/Game/Items/Plastic*3")
    print("PASS test 1: concurrent hostLocalOps + guest g.stor.req both preserved")
end

-- TEST 2: RTT self-echo immunity via g.stor.ack + excludePC
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    local gB = spawnPeer("client", "guestB", wire, {})
    peers[1], peers[2] = gA.pc, gB.pc
    local byAddr = { host = host, guestA = gA, guestB = gB }
    local hRec = host.addContainer("I:Inventory_Trunk", 2001, {}, "I")
    local aRec = gA.addContainer("I:Inventory_Trunk", 2001, {}, "I")
    local bRec = gB.addContainer("I:Inventory_Trunk", 2001, {}, "I")
    host.tick2000(); gA.tick2000(); gB.tick2000()
    host.mod._test.markDirty("I:Inventory_Trunk"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50()
    gB.mod._test.markDirty("I:Inventory_Trunk"); gB.tick50()

    aRec.slots["0.0.0"] = "/Game/Items/Battery*1"
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50()
    local req1 = table.remove(wire, 1)
    host.deliver(req1)

    local sawOpA, sawAckA, sawOpB = false, false, false
    for _, pkt in ipairs(wire) do
        if pkt.to == "guestA" and pkt.ch == "g.stor.op" then sawOpA = true end
        if pkt.to == "guestA" and pkt.ch == "g.stor.ack" then sawAckA = true end
        if pkt.to == "guestB" and pkt.ch == "g.stor.op" then sawOpB = true end
    end
    assert(not sawOpA and sawAckA and sawOpB)

    aRec.slots["0.0.0"] = nil; aRec.slots["3.0.0"] = "/Game/Items/Battery*1"
    drainWire(wire, byAddr)
    assert(aRec.slots["0.0.0"] == nil and aRec.slots["3.0.0"] == "/Game/Items/Battery*1")
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50(); drainWire(wire, byAddr)
    assert(hRec.slots["3.0.0"] == "/Game/Items/Battery*1" and bRec.slots["3.0.0"] == "/Game/Items/Battery*1")
    print("PASS test 2: RTT self-echo prevented via g.stor.ack + excludePC")
end

-- TEST 3: Same-slot conflict race resolved by Host via g.stor.fix
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local init = { ["1.1.0"] = "/Game/Items/Medkit*1" }
    local hRec = host.addContainer("I:Inventory_Trunk", 3001, init, "I")
    local aRec = gA.addContainer("I:Inventory_Trunk", 3001, init, "I")
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("I:Inventory_Trunk"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50()

    hRec.slots["1.1.0"] = "/Game/Items/Flare*1"
    aRec.slots["1.1.0"] = "/Game/Items/Scrap*9"
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50(); drainWire(wire, byAddr)
    assert(hRec.slots["1.1.0"] == "/Game/Items/Flare*1" and aRec.slots["1.1.0"] == "/Game/Items/Flare*1")
    print("PASS test 3: same-slot race resolved by host via g.stor.fix")
end

-- TEST 4: Chunked 150-slot request by same Guest (no self-conflict)
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local hRec = host.addContainer("I:Inventory_Garage", 4001, {}, "I")
    local aRec = gA.addContainer("I:Inventory_Garage", 4001, {}, "I")
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("I:Inventory_Garage"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50()
    for i = 0, 149 do
        aRec.slots[string.format("%d.%d.0", i % 15, math.floor(i / 15))] = "/Game/Gameplay/Inventory/Items/Resources/IA_Resource_ScrapMetal_VeryLongPathName*10"
    end
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50()
    assert(#wire >= 2)
    drainWire(wire, byAddr)
    local cnt = 0; for _ in pairs(hRec.slots) do cnt = cnt + 1 end
    assert(cnt == 150)
    print("PASS test 4: chunked 150-slot request merged cleanly without self-conflict")
end

-- TEST 5: LIVE open-menu update! Both Host & Guest have the same container open -> Host removes 0.0.0 ->
-- Guest sees 0.0.0 vanish IMMEDIATELY LIVE without closing the menu!
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local init = { ["0.0.0"] = "/Game/Items/Tire*1", ["1.0.0"] = "/Game/Items/Door*1" }
    local hRec = host.addContainer("I:Inventory_Garage", 5001, init, "I")
    local aRec = gA.addContainer("I:Inventory_Garage", 5001, init, "I")
    host.tick2000(); gA.tick2000()

    hRec.menuOpen = true
    aRec.menuOpen = true
    hRec.slots["0.0.0"] = nil
    host.mod._test.markDirty("I:Inventory_Garage"); host.tick50(); drainWire(wire, byAddr)
    assert(aRec.slots["0.0.0"] == nil and aRec.slots["1.0.0"] == "/Game/Items/Door*1", "guest MUST see Host's removal LIVE while menu is open!")
    print("PASS test 5: live open-menu update reflects immediately on both screens")
end

-- TEST 6: Car-attached exclusion and U:->I: eviction
do
    local wire = {}
    local host = spawnPeer("listen", "host", wire, {})
    local carActor = { IsValid = function() return true end, HasAnyInternalFlags = function() return false end,
        GetClass = function() return { GetFName = function() return { ToString = function() return "BP_PlayerCarNew_C" end } end } end }
    local rackOwner = { IsValid = function() return true end, HasAnyInternalFlags = function() return false end,
        GetFullName = function() return "BP_SideStorage_C /Game/Maps/Zone" end,
        GetClass = function() return { GetFName = function() return { ToString = function() return "BP_SideStorage_C" end } end } end,
        GetAttachParentActor = function() return carActor end, K2_GetActorLocation = function() return { X = 100, Y = 200, Z = 50 } end }
    local staticOwner = { IsValid = function() return true end, HasAnyInternalFlags = function() return false end,
        GetFullName = function() return "BP_DLC_Cabinet_C /Game/Maps/Garage" end,
        GetClass = function() return { GetFName = function() return { ToString = function() return "BP_DLC_Cabinet_C" end } end } end,
        GetAttachParentActor = function() return nil end, K2_GetActorLocation = function() return { X = 400, Y = -100, Z = 0 } end }
    local function makeComp(owner, caddr)
        local c = { IsValid = function() return true end, HasAnyInternalFlags = function() return false end, GetAddress = function() return caddr end }
        return { IsValid = function() return true end, HasAnyInternalFlags = function() return false end,
            GetFullName = function() return "BP_InventoryContainerComponent_C" end, GetOwner = function() return owner end,
            GetContainers = function(_, out) out.AllContainers = { ForEach = function(_, fn) fn(1, { get = function() return c end }) end } end }
    end
    host.worldComps[1] = makeComp(rackOwner, 7001)
    host.worldComps[2] = makeComp(staticOwner, 7002)
    host.mod._test.discover()
    local ents = host.mod._test.entries()
    local foundCar, foundStatic = false, false
    for cid in pairs(ents) do
        if cid:find("SideStorage", 1, true) then foundCar = true end
        if cid:find("BP_DLC_Cabinet", 1, true) then foundStatic = true end
    end
    assert(not foundCar and foundStatic)
    host.addContainer("I:Stations.DLC", 7002, {}, "I")
    host.mod._test.discover()
    local stillU = false
    for cid in pairs(host.mod._test.entries()) do if cid:sub(1, 2) == "U:" then stillU = true end end
    assert(not stillU and host.mod._test.entries()["I:Stations.DLC"] ~= nil)
    print("PASS test 6: car-attached exclusion and U:->I: eviction verified")
end

-- TEST 7: transition.lua segHitsAABB fast gate-crossing geometry
do
    local src = assert(io.open("mod/PacificTogether/Scripts/core/transition.lua", "rb")):read("*a")
    local code = assert(src:match("(local function segHitsAABB%(.-)\n%-%- Exact trigger"))
    local segHitsAABB = assert(load(code .. "\nreturn segHitsAABB", "segHitsAABB", "t"))()
    assert(segHitsAABB(-600, 0, 0, 600, 0, 0, 200, 300, 250) == true)
    assert(segHitsAABB(-520, 0, 0, -500, 0, 0, 200, 300, 250) == false)
    assert(segHitsAABB(-600, 450, 0, 600, 450, 0, 200, 300, 250) == false)
    assert(segHitsAABB(-400, -200, 50, 400, 200, 50, 200, 300, 250) == true)
    print("PASS test 7: transition.lua segHitsAABB fast gate-crossing geometry verified")
end

-- TEST 8: ANTI-DUPE simultaneous take into backpacks (whole item + partial stack!)
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local init = { ["0.0.0"] = "/Game/Items/Medkit:d100*1", ["1.0.0"] = "/Game/Items/Scrap*10" }
    local hRec = host.addContainer("L:42", 8001, init, "L")
    local aRec = gA.addContainer("L:42", 8001, init, "L")
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("L:42"); host.tick50()
    gA.mod._test.markDirty("L:42"); gA.tick50()

    -- Host takes Medkit + 6 Scrap into Host's backpack; simultaneously GuestA takes Medkit + 6 Scrap into GuestA's backpack!
    hRec.slots["0.0.0"] = nil
    hRec.slots["1.0.0"] = "/Game/Items/Scrap*4"
    aRec.slots["0.0.0"] = nil
    aRec.slots["1.0.0"] = "/Game/Items/Scrap*4"
    gA.bpAdd("/Game/Items/Medkit:d100")
    for _ = 1, 6 do gA.bpAdd("/Game/Items/Scrap") end
    assert(gA.bpCount("/Game/Items/Medkit:d100") == 1 and gA.bpCount("/Game/Items/Scrap") == 6)

    gA.mod._test.markDirty("L:42"); gA.tick50(); drainWire(wire, byAddr)

    -- Container matches Host, AND duplicated Medkit + 6 Scrap were removed from GuestA's backpack!
    assert(aRec.slots["0.0.0"] == nil and aRec.slots["1.0.0"] == "/Game/Items/Scrap*4")
    assert(gA.bpCount("/Game/Items/Medkit:d100") == 0, "anti-dupe MUST remove duplicated Medkit from guest backpack!")
    assert(gA.bpCount("/Game/Items/Scrap") == 0, "anti-dupe MUST remove duplicated 6 Scrap from guest backpack!")
    print("PASS test 8: anti-dupe simultaneous take (whole + partial stack) removed from guest backpack (0 dupes)")
end

-- TEST 9: ANTI-LOSS simultaneous put into same slot -> Guest's rejected item returned to Inventory_Player
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local hRec = host.addContainer("I:Inventory_Garage", 9001, {}, "I")
    local aRec = gA.addContainer("I:Inventory_Garage", 9001, {}, "I")
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("I:Inventory_Garage"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50()

    -- Host puts Flare in 1.1.0 while GuestA puts Wrench (with durability :d42) from backpack into 1.1.0!
    hRec.slots["1.1.0"] = "/Game/Items/Flare*1"
    aRec.slots["1.1.0"] = "/Game/Items/Wrench:d42*1"
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50(); drainWire(wire, byAddr)

    assert(aRec.slots["1.1.0"] == "/Game/Items/Flare*1", "container has host's Flare")
    assert(gA.bpCount("/Game/Items/Wrench:d42") == 1, "anti-loss MUST return Wrench:d42 to guest backpack!")
    print("PASS test 9: anti-loss rejected put returned item with exact props to guest backpack")
end

-- TEST 10: Atomic intra-container drag out of stolen slot -> NO clone in dest slot & NO bogus backpack removal!
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local init = { ["0.0.0"] = "/Game/Items/Wrench*1" }
    local hRec = host.addContainer("I:Inventory_Garage", 10001, init, "I")
    local aRec = gA.addContainer("I:Inventory_Garage", 10001, init, "I")
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("I:Inventory_Garage"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50()

    -- GuestA already owns a DIFFERENT Wrench in backpack; Host takes 0.0.0 while GuestA drags 0.0.0 -> 3.3.0!
    gA.bpAdd("/Game/Items/Wrench")
    hRec.slots["0.0.0"] = nil
    aRec.slots["0.0.0"] = nil
    aRec.slots["3.3.0"] = "/Game/Items/Wrench*1"
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50(); drainWire(wire, byAddr)

    assert(hRec.slots["0.0.0"] == nil and hRec.slots["3.3.0"] == nil, "host MUST reject paired dest 3.3.0 (no clone!)")
    assert(aRec.slots["0.0.0"] == nil and aRec.slots["3.3.0"] == nil, "guest reverted both 0.0.0 and 3.3.0")
    assert(gA.bpCount("/Game/Items/Wrench") == 1, "guest's own backpack Wrench MUST remain untouched (net balance 0)!")
    print("PASS test 10: atomic intra-container drag conflict prevents cloning & preserves personal backpack")
end

-- TEST 11: Physical 2x2 grid overlap / full-container overflow -> Host sends g.stor.ret back to Guest backpack!
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local hRec = host.addContainer("I:Inventory_Trunk", 11001, {}, "I")
    local aRec = gA.addContainer("I:Inventory_Trunk", 11001, {}, "I")
    -- Simulate physical 2x2 collision: if 0.0.0 is occupied, 1.1.0 physically fails to emplace!
    hRec.physFilter = function(m)
        if m["0.0.0"] and m["1.1.0"] then m["1.1.0"] = nil end
        return m
    end
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("I:Inventory_Trunk"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50()

    -- Host places 2x2 Tire at 0.0.0; GuestA concurrently places 2x2 Door at 1.1.0 (different key, overlapping geometry!)
    hRec.slots["0.0.0"] = "/Game/Items/Tire*1"
    aRec.slots["1.1.0"] = "/Game/Items/Door:h85*1"
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50(); drainWire(wire, byAddr)

    assert(hRec.slots["0.0.0"] == "/Game/Items/Tire*1" and hRec.slots["1.1.0"] == nil, "host grid keeps Tire only")
    assert(aRec.slots["0.0.0"] == "/Game/Items/Tire*1" and aRec.slots["1.1.0"] == nil, "guest grid synced to host physical layout")
    assert(gA.bpCount("/Game/Items/Door:h85") == 1, "unplaced 2x2 Door MUST be returned EXACTLY ONCE (got " .. gA.bpCount("/Game/Items/Door:h85") .. ")")
    print("PASS test 11: physical 2x2 overflow returned EXACTLY 1 Door via g.stor.ret (no double-return!)")
end

-- TEST 12: Physical 2x2 tile SHIFT (1.1.0 -> 2.2.0) -> Guest grid snaps to 2.2.0 with ZERO extra items in backpack!
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local hRec = host.addContainer("I:Inventory_Trunk", 11501, {}, "I")
    local aRec = gA.addContainer("I:Inventory_Trunk", 11501, {}, "I")
    hRec.physFilter = function(m)
        if m["0.0.0"] and m["1.1.0"] then m["2.2.0"] = m["1.1.0"]; m["1.1.0"] = nil end
        return m
    end
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("I:Inventory_Trunk"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50()

    hRec.slots["0.0.0"] = "/Game/Items/Tire*1"
    aRec.slots["1.1.0"] = "/Game/Items/Door:h85*1"
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50(); drainWire(wire, byAddr)

    assert(hRec.slots["2.2.0"] == "/Game/Items/Door:h85*1" and aRec.slots["2.2.0"] == "/Game/Items/Door:h85*1", "both grids show shifted Door at 2.2.0")
    assert(aRec.slots["1.1.0"] == nil, "old 1.1.0 cleared on guest")
    assert(gA.bpCount("/Game/Items/Door:h85") == 0, "shifted 2x2 Door MUST NOT dupe into backpack!")
    print("PASS test 12: physical 2x2 tile shift snapped via g.stor.grid with 0 dupes")
end

-- TEST 13: FIRST-EVER Guest take from Side Storage while BOTH menus open (regression test for unseeded Guest e.map!)
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local init = { ["0.1.1"] = "/Game/Items/Hammer*1", ["1.0.0"] = "/Game/Items/Putty*2" }
    local hRec = host.addContainer("I:Car.Attachments.RightRearWindowBack", 12001, init, "I")
    local aRec = gA.addContainer("I:Car.Attachments.RightRearWindowBack", 12001, init, "I")
    -- ONLY discoverAll runs (no prior tick50 seeding!) — mimics real game join!
    host.tick2000(); gA.tick2000()

    -- Both open Side Storage; Guest immediately takes Hammer & moves Putty!
    hRec.menuOpen = true; aRec.menuOpen = true
    aRec.slots["0.1.1"] = nil
    aRec.slots["1.0.0"] = nil
    aRec.slots["0.1.0"] = "/Game/Items/Putty*2"
    gA.mod._test.markDirty("I:Car.Attachments.RightRearWindowBack"); gA.tick50()
    assert(#wire >= 1 and wire[1].ch == "g.stor.req", "FIRST guest edit MUST immediately send g.stor.req (not be swallowed by nil e.map!)")
    drainWire(wire, byAddr)

    assert(hRec.slots["0.1.1"] == nil and hRec.slots["1.0.0"] == nil and hRec.slots["0.1.0"] == "/Game/Items/Putty*2",
        "Host MUST see Hammer vanish & Putty move LIVE while both menus are open!")
    print("PASS test 13: first-ever guest edit syncs LIVE to open host container (unseeded e.map fixed!)")
end

-- TEST 14: Pipelined g.stor.req #1 + #2 during RTT -> g.stor.ack(#1) MUST NOT wipe inFlight for #2!
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local init = { ["0.0.0"] = "/Game/Items/Scrap*1", ["1.0.0"] = "/Game/Items/Medkit:d90*1" }
    local hRec = host.addContainer("I:Inventory_Trunk", 13001, init, "I")
    local aRec = gA.addContainer("I:Inventory_Trunk", 13001, init, "I")
    host.tick2000(); gA.tick2000()

    -- Guest sends req1 (take Scrap from 0.0.0)
    aRec.slots["0.0.0"] = nil
    gA.bpAdd("/Game/Items/Scrap")
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50()
    local req1 = table.remove(wire, 1)

    -- BEFORE req1's ACK returns, Host takes Medkit from 1.0.0 AND Guest pipelines req2 (also takes Medkit from 1.0.0)!
    hRec.slots["1.0.0"] = nil
    aRec.slots["1.0.0"] = nil
    gA.bpAdd("/Game/Items/Medkit:d90")
    gA.mod._test.markDirty("I:Inventory_Trunk"); gA.tick50()
    local req2 = table.remove(wire, 1)

    -- Host processes req1 -> sends g.stor.op(host's 1.0.0 removal) + g.stor.ack(seq=1) -> deliver to Guest BEFORE req2!
    host.deliver(req1)
    drainWire(wire, byAddr)

    -- Verify req1's inFlight cleared, while req2's inFlight[1.0.0] is STILL preserved!
    local gEnt = gA.mod._test.entries()["I:Inventory_Trunk"]
    assert(gEnt.inFlight["0.0.0"] == nil, "ack(seq=1) MUST clear req1 slot 0.0.0")
    assert(gEnt.inFlight["1.0.0"] ~= nil, "ack(seq=1) MUST NOT wipe pipelined req2 slot 1.0.0!")

    -- Now Host processes req2 -> conflicts on 1.0.0 -> sends g.stor.fix -> Guest removes duplicated Medkit from backpack!
    host.deliver(req2)
    drainWire(wire, byAddr)
    assert(gA.bpCount("/Game/Items/Scrap") == 1, "accepted Scrap from req1 stays in guest backpack")
    assert(gA.bpCount("/Game/Items/Medkit:d90") == 0, "conflicted Medkit from pipelined req2 MUST be removed (0 dupes!)")
    print("PASS test 14: pipelined g.stor.ack clears only seq <= ackSeq, preserving later inFlight anti-dupe!")
end

-- TEST 15: DLC plugin mount paths (e.g. /PDFeature_Fig/...) accepted on Guest put; /Engine/ & traversal rejected
do
    local wire, peers = {}, {}
    local host = spawnPeer("listen", "host", wire, peers)
    local gA = spawnPeer("client", "guestA", wire, {})
    peers[1] = gA.pc
    local byAddr = { host = host, guestA = gA }
    local hRec = host.addContainer("I:Inventory_Garage", 14001, {}, "I")
    local aRec = gA.addContainer("I:Inventory_Garage", 14001, {}, "I")
    host.tick2000(); gA.tick2000()
    host.mod._test.markDirty("I:Inventory_Garage"); host.tick50()
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50()

    local dlcSpec = "/PDFeature_Fig/Gameplay/Inventory/Items/Cosmetics/IA_Fig_Charm*1"
    aRec.slots["0.0.0"] = dlcSpec
    gA.mod._test.markDirty("I:Inventory_Garage"); gA.tick50(); drainWire(wire, byAddr)
    assert(hRec.slots["0.0.0"] == dlcSpec, "Host MUST accept DLC item placed by Guest!")
    assert(aRec.slots["0.0.0"] == dlcSpec, "Guest container MUST retain placed DLC item!")

    -- Security guard: /Engine/Transient and .. traversal must still be rejected by parseOps
    local bad1 = host.mod._test.parseOps("+0.0.0=/Engine/Transient/Fake*1", "@")
    local bad2 = host.mod._test.parseOps("+0.0.0=/Game/../Bad*1", "@")
    assert(#bad1 == 0 and #bad2 == 0, "parseOps must reject /Engine/ and .. paths")
    print("PASS test 15: DLC plugin paths (/PDFeature_Fig/...) accepted on Guest put; /Engine/ & traversal blocked!")
end

print("ALL 15/15 STORAGE V2.1 CONSERVATION-OF-MASS + GATE + DLC TESTS PASSED!")
