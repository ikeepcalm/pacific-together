-- Item containers as plain data: "path:d12:f7.5*count,..." strings (archetype + durability/fuel/battery/health per item)
-- that both players can compare, send and apply.
-- Paint/decal state follows the instance; upgrades and chart data remain outside this format.
local UEHelpers = require("UEHelpers")

local M = {}

function M.alive(o) return o and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
-- also not still being async-loaded (a streamed sublevel's actor whose class is not linked yet) or unreachable: the host crashed in
-- the loot scan reading a struct off such a resource actor 10 s after a zone load (soak 20261117-115440, AV in push_structproperty).
-- Only the host's world scan uses it (a guest-wide version left the guest one world item short in guestparts 2 of 4 runs).
local SETTLING = EInternalObjectFlags.PendingKill | EInternalObjectFlags.AsyncLoading | EInternalObjectFlags.Unreachable
function M.settled(o) return o and o:IsValid() and not o:HasAnyInternalFlags(SETTLING) end

-- "ItemArchetype /Game/x/IA_A.IA_A" -> "/Game/x/IA_A"
local function path(a) return (a:GetFullName():match("^%S+ (.+)$"):gsub("%.[^%./]+$", "")) end

local archs = {} -- path -> archetype object
local function archetype(p)
    local a = archs[p]
    if a and a:IsValid() then return a end
    local full = p .. "." .. p:match("[^/]+$")
    a = StaticFindObject(full)
    if not a:IsValid() then pcall(LoadAsset, full); a = StaticFindObject(full) end
    if a:IsValid() then archs[p] = a end
    return a:IsValid() and a or nil
end

local function system()
    local s = FindFirstOf("InventorySystem")
    if s and s:IsValid() then return s end
    return StaticFindObject("/Script/PenDriverInventory.Default__InventorySystem")
end

-- per-item state that travels: durability (int), fuel, battery, health (floats). The game's setter takes an int32,
-- so a float goes in as its bits.
local PROPS = { -- key, property asset, member name, reader, float?
    { "d", "IP_Durability", "Durability", function(b, it, w) local o = { {}, {}, {}, {}, {} }; b:GetDurability(it, w, o[1], o[2], o[3], o[4], o[5]); return o[3].Durability end },
    { "f", "IP_Fuelable", "Fuel", function(b, it, w) local o = { {}, {}, {}, {}, {}, {} }; b:GetFuelableInfo(it, w, o[1], o[2], o[3], o[4], o[5], o[6]); return o[1].Fuel end, true },
    { "b", "IP_Battery", "Battery", function(b, it, w) local o = { {}, {}, {}, {}, {} }; b:GetBattery(it, w, o[1], o[2], o[3], o[4], o[5]); return o[3].BATTERY end, true },
    { "h", "IP_Health", "Health", function(b, it, w) local o = { {}, {}, {}, {}, {}, {}, {}, {}, {}, {} }; b:GetHealth(it, w, o[1], o[2], o[3], o[4], o[5], o[6], o[7], o[8], o[9], o[10]); return o[3].Health end, true },
}
-- tests only (a mutation without item state); players never set PT_MUTATE
if os.getenv("PT_MUTATE") == "nolootsync2" then PROPS = {} end
local propAssets = {} -- archetype path -> { property name -> IP_ struct asset }
local function assets(a, p)
    local t = propAssets[p]
    if not t then
        t = {}
        a.Properties:ForEach(function(_, e) local s = e:get(); t[s:GetFName():ToString()] = s end)
        propAssets[p] = t
    end
    return t
end
-- FindObject walks the objects (0.18 ms) and spec() needs it per item: keep it
local bflObj
local function bfl()
    if not (bflObj and bflObj:IsValid()) then bflObj = FindObject("BFL_ItemPropertyUtilityFns_C", "Default__BFL_ItemPropertyUtilityFns_C") end
    return bflObj
end
local function lib() return StaticFindObject("/Script/PenDriverInventory.Default__InventoryBlueprintLibrary") end

-- Upgrade Kits (IP_ItemUpgrade / IP_CarEquipmentUpgradeSlot) & Printed Blueprints (IP_Blueprint):
-- Track UpgradeNode / RecipeNode per ItemInstance so Upgrade Kits picked up/dropped/stored by Guest NEVER lose their node!
local upgradeNodeByInst, recipeNodeByInst = {}, {}
local lastBpScanAt, upgradeHooksDone = -99, false
local toolManCdo
RegisterLoadMapPreHook(function()
    upgradeNodeByInst, recipeNodeByInst, lastBpScanAt, toolManCdo = {}, {}, -99, nil
end)

local function ensureNodeHooks()
    if upgradeHooksDone then return end
    local b = bfl()
    if not (b and b:IsValid()) then return end
    local BFL_PATH = "/Game/Gameplay/Inventory/BFL_ItemPropertyUtilityFns.BFL_ItemPropertyUtilityFns_C"
    local ok1 = pcall(RegisterHook, BFL_PATH .. ":CreateUpgradeItem",
        function() end,
        function(_, nodeP, _, _, outP)
            pcall(function()
                local n = nodeP and nodeP:get()
                local it = outP and outP:get()
                if M.alive(n) and M.alive(it) then
                    upgradeNodeByInst[it:GetAddress()] = n:GetFullName():match("^%S+ (.+)$")
                end
            end)
        end)
    local ok2 = pcall(RegisterHook, BFL_PATH .. ":CreateBlueprintItem",
        function() end,
        function(_, nodeP, _, _, outP)
            pcall(function()
                local n = nodeP and nodeP:get()
                local it = outP and outP:get()
                if M.alive(n) and M.alive(it) then
                    recipeNodeByInst[it:GetAddress()] = n:GetFullName():match("^%S+ (.+)$")
                end
            end)
        end)
    if ok1 or ok2 then upgradeHooksDone = true end
end

local function scanPurchasedNodesForItems()
    local now = os.clock()
    if now - lastBpScanAt < 2.0 then return end
    lastBpScanAt = now
    local im = FindFirstOf("BP_InventoryManager_C")
    local g = M.alive(im) and im.UnlockState
    if not M.alive(g) then return end
    local bench = FindFirstOf("BP_Garage_InventingBench_C")
    local b = bfl()
    local w = UEHelpers.GetWorld()
    pcall(function()
        g.PurchasedNodes:ForEach(function(np)
            local n = np:get()
            if not M.alive(n) then return end
            local full = n:GetFullName():match("^%S+ (.+)$")
            if not full then return end
            if M.alive(bench) then
                local out = {}
                if pcall(bench.FindItemsWithNode, bench, n, out) and out.Items then
                    for i = 1, #out.Items do
                        local it = out.Items[i]
                        if it and it.get then it = it:get() end
                        if M.alive(it) then
                            if full:find("UPN_", 1, true) then
                                upgradeNodeByInst[it:GetAddress()] = full
                            else
                                recipeNodeByInst[it:GetAddress()] = full
                            end
                        end
                    end
                end
            end
            if M.alive(b) and M.alive(w) and not full:find("UPN_", 1, true) then
                local out = {}
                if pcall(function() b["Find Blueprint Item"](b, n, w, out) end) then
                    local it = out["Found Instance"]
                    if M.alive(it) then recipeNodeByInst[it:GetAddress()] = full end
                end
            end
        end)
    end)
end

local function readUpgradeNode(it)
    ensureNodeHooks()
    if not M.alive(it) then return nil end
    local addr = it:GetAddress()
    local cached = upgradeNodeByInst[addr]
    if cached then return cached end
    -- Fast 0.01 ms read via BP_BaseGarageUpgrade_ToolManifestation_C:GetUpgrade (pure 4-line BP getter)
    local found
    pcall(function()
        if not (toolManCdo and toolManCdo:IsValid()) then
            toolManCdo = StaticFindObject("/Game/Gameplay/CarGarage/Upgrades/BP_BaseGarageUpgrade_ToolManifestation.Default__BP_BaseGarageUpgrade_ToolManifestation_C")
            if not (toolManCdo and toolManCdo:IsValid()) then
                pcall(LoadAsset, "/Game/Gameplay/CarGarage/Upgrades/BP_BaseGarageUpgrade_ToolManifestation.BP_BaseGarageUpgrade_ToolManifestation_C")
                toolManCdo = StaticFindObject("/Game/Gameplay/CarGarage/Upgrades/BP_BaseGarageUpgrade_ToolManifestation.Default__BP_BaseGarageUpgrade_ToolManifestation_C")
            end
        end
        if toolManCdo and toolManCdo:IsValid() then
            local prev = toolManCdo.Instance
            toolManCdo.Instance = it
            local outA, outN = {}, {}
            toolManCdo:GetUpgrade(outA, outN)
            toolManCdo.Instance = prev
            local n = outN.UpgradeNode
            if M.alive(n) then found = n:GetFullName():match("^%S+ (.+)$") end
        end
    end)
    if found then
        upgradeNodeByInst[addr] = found
        return found
    end
    scanPurchasedNodesForItems()
    return upgradeNodeByInst[addr]
end

local function readRecipeNode(it)
    ensureNodeHooks()
    if not M.alive(it) then return nil end
    local addr = it:GetAddress()
    if recipeNodeByInst[addr] then return recipeNodeByInst[addr] end
    scanPurchasedNodesForItems()
    return recipeNodeByInst[addr]
end

-- "path:d12:f7.5" for one item
local function spec(it, p)
    local t, w, b = assets(it.Archetype, p), UEHelpers.GetWorld(), bfl()
    local s = p
    for _, pr in ipairs(PROPS) do
        if t[pr[2]] then
            local ok, v = pcall(pr[4], b, it, w)
            if ok and type(v) == "number" then s = s .. ":" .. pr[1] .. string.format(pr[5] and "%.5g" or "%d", v) end
        end
    end
    if t.IP_Tintable then s=s..require("itemtint").spec(it) end
    if t.IP_ToggleableLight then s=s..require("itemlight").spec(it) end
    if t.IP_AltMeshes then s=s..require("itemmesh").spec(it) end
    if t.IP_ItemUpgrade or t.IP_CarEquipmentUpgradeSlot then
        local u = readUpgradeNode(it)
        if u and u:find("^/Game/") then s = s .. ":u" .. (u:gsub(":", "~")) end
    end
    if t.IP_Blueprint then
        local r = readRecipeNode(it)
        if r and r:find("^/Game/") then s = s .. ":r" .. (r:gsub(":", "~")) end
    end
    return s
end

local function setProps(it, p, s)
    local t = assets(it.Archetype, p)
    for _, pr in ipairs(PROPS) do
        local v = tonumber(s:match(":" .. pr[1] .. "(-?[%d%.e+-]+)"))
        if v and t[pr[2]] then
            lib():SetItemProperty(t[pr[2]], it, FName(pr[3]), pr[5] and (string.unpack("<i4", string.pack("<f", v))) or math.floor(v))
        end
    end
    if t.IP_Tintable then require("itemtint").set(it,s) end
    if t.IP_ToggleableLight then require("itemlight").set(it,s) end
    if t.IP_AltMeshes then require("itemmesh").set(it,s) end
end

local function poolKey(k)
    local p = k:match("^[^:]+")
    local tag = k:match(":u[^:]+") or k:match(":r[^:]+") or ""
    return p .. tag
end

-- Create an ItemInstance from archetype path + full spec (properly preserving UpgradeNode / RecipeNode!)
function M.createInstance(p, s, world)
    ensureNodeHooks()
    world = world or UEHelpers.GetWorld()
    local uEnc = s and s:match(":u([^:]+)")
    if uEnc and uEnc:find("^/Game/") then
        local uPath = uEnc:gsub("~", ":")
        local node = M.asset(uPath)
        local b = bfl()
        if M.alive(node) and M.alive(b) and M.alive(world) then
            local out = {}
            local ok = pcall(function() b:CreateUpgradeItem(node, 2, world, out) end)
            local inst = ok and out["Upgrade Item"]
            if M.alive(inst) then
                upgradeNodeByInst[inst:GetAddress()] = uPath
                setProps(inst, p, s)
                return inst
            end
        end
    end
    local rEnc = s and s:match(":r([^:]+)")
    if rEnc and rEnc:find("^/Game/") then
        local rPath = rEnc:gsub("~", ":")
        local node = M.asset(rPath)
        local b = bfl()
        if M.alive(node) and M.alive(b) and M.alive(world) then
            local out = {}
            local ok = pcall(function() b:CreateBlueprintItem(node, 2, world, out) end)
            local inst = ok and out["Blueprint Item"]
            if M.alive(inst) then
                recipeNodeByInst[inst:GetAddress()] = rPath
                setProps(inst, p, s)
                return inst
            end
        end
    end
    local a = archetype(p)
    if not (a and M.alive(world)) then return nil end
    local inst = lib():CreateItemInstance(world, a, 0)
    if M.alive(inst) and s then setProps(inst, p, s) end
    return M.alive(inst) and inst or nil
end

-- spec string -> list of item instances
-- A big container is filled over several frames (the host's 4165-item Expansion storage held a guest's frame 2.3 s on joining,
-- 2026-10-28): apply and applyLayout take an optional `steps` list; given one, the item operations go into it as functions that the
-- caller runs a few ms a frame (loot.lua). A coroutine cannot do it: UE4SS refuses game calls from a coroutine's Lua state ("has no
-- instance inside lua_instances").
local function step(steps, fn) if steps then steps[#steps + 1] = fn else fn() end end

function M.count(container)
    local items, have = {}, {}
    container:GetAllItems(items)
    for _, it in ipairs(items) do
        local inst = it:get()
        local a = inst.Archetype
        local p = path(a)
        archs[p] = a
        local k = spec(inst, p)
        have[k] = have[k] or {}
        table.insert(have[k], inst)
    end
    return have
end

function M.encode(have)
    local keys = {}
    for k in pairs(have) do keys[#keys + 1] = k end
    table.sort(keys)
    for i, k in ipairs(keys) do keys[i] = k .. "*" .. #have[k] end
    return table.concat(keys, ",")
end

-- spec string -> count
function M.decode(s)
    local want = {}
    for k, n in s:gmatch("([^,*]+)%*(%d+)") do want[k] = tonumber(n) end
    return want
end

-- make the container hold exactly `want` (spec -> count): an item that differs only in state is changed in place
function M.apply(container, want, steps)
    local have = M.count(container)
    local extra, missing = {}, {}
    for k, list in pairs(have) do
        for i = (want[k] or 0) + 1, #list do extra[#extra + 1] = { k = k, inst = list[i] } end
    end
    for k, n in pairs(want) do
        for _ = 1, n - (have[k] and #have[k] or 0) do missing[#missing + 1] = k end
    end
    local create = {}
    for _, k in ipairs(missing) do
        local p, pk = k:match("^[^:]+"), poolKey(k)
        local reuse
        for i, e in ipairs(extra) do if poolKey(e.k) == pk then reuse = i; break end end
        if reuse then
            setProps(extra[reuse].inst, p, k)
            table.remove(extra, reuse)
        else
            create[#create + 1] = k
        end
    end
    -- remove before adding: a full container has no room for the new ones
    for _, e in ipairs(extra) do step(steps, function() container:RemoveItem(e.inst) end) end
    for _, k in ipairs(create) do
        step(steps, function()
            local p = k:match("^[^:]+")
            local inst = M.createInstance(p, k, UEHelpers.GetWorld())
            if inst then container:AddItem(inst, true) end
        end)
    end
end

-- Where the items lie. A container with a tile layout (garage storage, lockers, trunks: ItemTileLayout, e.g. CL_Garage_V1 8x11)
-- is a grid: each stack is an ItemTileSlot at a cell (Location X,Y) and maybe turned (bRotated); slots come and go with their items,
-- so their order says nothing. "@x.y.r=spec*n+spec*n,..." per stack. The bag above (spec*count) let each side put items wherever
-- they fitted: the host's and the guest's storage looked different (owner's screenshot, 2026-10-28), and a move inside a container
-- did not count as a change at all. Containers without a tile layout keep the bag.
local function tiles(container) return container.Layout:IsValid() and container.Layout:IsA(StaticFindObject("/Script/PenDriverInventory.ItemTileLayout")) end
local function slotKey(s)
    local items, have = {}, {}
    s:GetItems(items)
    for _, it in ipairs(items) do
        local inst = it:get()
        local p = path(inst.Archetype)
        archs[p] = inst.Archetype
        local k = spec(inst, p)
        have[k] = (have[k] or 0) + 1
    end
    local keys = {}
    for k, n in pairs(have) do keys[#keys + 1] = k .. "*" .. n end
    table.sort(keys)
    return table.concat(keys, "+"), items
end
local function named(c)return c:IsA(StaticFindObject('/Script/PenDriverInventory.NamedItemContainer'))end
function M.numItems(c)
    if not named(c)then return c:GetNumItems()end
    local items={};c:GetAllItems(items);return #items
end
local function namedLayout(c)
    local rows={}
    c.Slots:ForEach(function(k,v)rows[#rows+1]=k:get():ToString()..'='..slotKey(v:get())end)
    table.sort(rows);return '!'..table.concat(rows,',')
end
local function applyNamed(c,body)
    local want={}
    for name,entry in body:sub(2):gmatch('([%w_.]+)=([^,]*)')do want[name]=entry end
    c.Slots:ForEach(function(k,v)
        local name,slot=k:get():ToString(),v:get()
        local entry=want[name];if entry==nil or entry==slotKey(slot)then return end
        local items={};slot:GetItems(items)
        for _,w in ipairs(items)do c:RemoveItem(w:get())end
        for spec,n in entry:gmatch('([^*+]+)%*(%d+)')do
            local p=spec:match('^[^:]+')
            for _=1,math.min(tonumber(n),256)do
                local inst=M.createInstance(p,spec,UEHelpers.GetWorld())
                if inst then c:AddItem(FName(name),inst,false) end
            end
        end
    end)
end
-- strict (the state scan, not an apply): nil when the container or one of its slots is still async-loading, unreachable or pending
-- kill. Guest crash 2x in soak 2 (20261117-154638, -155909): AV 0x40 in auto_construct_object right after GetItems of a slot,
-- 7 s after a zone arrival / during travel, i.e. while slots were being torn down or streamed in; cause not proven.
function M.layout(container, strict)
    if strict and not M.settled(container) then return nil end
    if named(container)then return namedLayout(container)end
    if not tiles(container) then return M.encode(M.count(container)) end
    local r = {}
    for i = 0, container:GetNumSlots() - 1 do
        local s = container:GetSlot(i)
        if strict and s:IsValid() and not M.settled(s) then return nil end
        if s:IsValid() and s:GetNumItems() > 0 then
            local l = s.Location
            r[#r + 1] = string.format("%d.%d.%d=%s", l.X, l.Y, s.bRotated and 1 or 0, (slotKey(s)))
        end
    end
    table.sort(r)
    return "@" .. table.concat(r, ",")
end

-- Health changes preserve slot/item objects, including the ones an open inventory is displaying.
function M.applyLayoutState(container, body)
    if named(container)or not tiles(container)or body:sub(1,1)~='@'then return false end
    local function shape(s)return(s:gsub(':[dfbh][%d%.%+%-eE]+',''))end
    if shape(M.layout(container))~=shape(body)then return false end
    local slots,jobs={},{}
    for i=0,container:GetNumSlots()-1 do
        local slot=container:GetSlot(i)
        if slot:IsValid()and slot:GetNumItems()>0 then
            local l=slot.Location;local list={};slot:GetItems(list)
            local pool={};for _,w in ipairs(list)do pool[#pool+1]=w:get()end
            slots[string.format('%d.%d.%d',l.X,l.Y,slot.bRotated and 1 or 0)]=pool
        end
    end
    for cell,entry in body:sub(2):gmatch('(%d+%.%d+%.[01])=([^,]+)')do
        local pool=slots[cell];if not pool then return false end
        for spec,n in entry:gmatch('([^+*]+)%*(%d+)')do
            local p=spec:match('^[^:]+')
            for _=1,tonumber(n)do
                local found
                for i,it in ipairs(pool)do if path(it.Archetype)==p then found=i;break end end
                if not found then return false end
                jobs[#jobs+1]={it=table.remove(pool,found),path=p,spec=spec}
            end
        end
    end
    for _,job in ipairs(jobs)do setProps(job.it,job.path,job.spec)end
    return true
end

-- make the container hold the other side's stacks at the same cells. When anything differs it is laid out again: the items are taken
-- out and put back with the layout's own EmplaceSlot (instances of the same archetype are used again, their state set; new ones are
-- created). A stack that does not fit its cell goes anywhere, as before.
function M.applyLayout(container, body, steps)
    if named(container)then if body:sub(1,1)=="!" then applyNamed(container,body)end;return end
    if not tiles(container) then return M.apply(container, M.decode(body:sub(2)), steps) end
    if M.layout(container) == body or M.applyLayoutState(container,body) then return end
    local pool, keep, wanted = {}, {}, {}
    for row in body:sub(2):gmatch('[^,]+')do wanted[row]=true end
    step(steps, function()
        local remove={}
        for i=0,container:GetNumSlots()-1 do
            local slot=container:GetSlot(i)
            if slot:IsValid()and slot:GetNumItems()>0 then
                local l=slot.Location
                local cell=string.format('%d.%d.%d',l.X,l.Y,slot.bRotated and 1 or 0)
                local key,items=slotKey(slot)
                if wanted[cell..'='..key]then keep[cell]=true
                else for _,w in ipairs(items)do remove[#remove+1]=w:get()end end
            end
        end
        -- Per-item removal delivers the inventory's slot notifications; unchanged slots stay alive.
        for _,inst in ipairs(remove)do
            local pk=poolKey(spec(inst,path(inst.Archetype)));pool[pk]=pool[pk]or{};pool[pk][#pool[pk]+1]=inst
            container:RemoveItem(inst)
        end
    end)
    for x, y, r, entry in body:sub(2):gmatch("(%d+)%.(%d+)%.(%d)=([^,]+)") do
        local stack = {} -- the slot this stack's first item made; the rest go on top
        for k, c in entry:gmatch("([^+*]+)%*(%d+)") do
            local p, pk = k:match("^[^:]+"), poolKey(k)
            for _ = 1, tonumber(c) do
                step(steps, function()
                    -- the steps run over many frames: the container or its layout can be gone or replaced meanwhile (the host's
                    -- storage expansion install; guest crash in EmplaceSlot on CL_Garage_V1, 2026-11-01)
                    if not (container:IsValid() and container.Layout:IsValid()) then return end
                    if keep[x.."."..y.."."..r] then return end
                    local L = container.Layout
                    local inst = pool[pk] and table.remove(pool[pk])
                    if inst then
                        setProps(inst, p, k)
                    else
                        inst = M.createInstance(p, k, UEHelpers.GetWorld())
                    end
                    if not inst then return end
                    local placed = false
                    if stack.slot and stack.slot:IsValid() then placed = stack.slot:AddItem(inst) end
                    if not placed then
                        -- Prefer strict non-overlapping placement (bAllowOverlap=false) so concurrent edits never cause 404-52A unslotted red items!
                        local ok, sl = pcall(function() return L:EmplaceSlot(container, inst, { X = tonumber(x), Y = tonumber(y) }, r == "1", false) end)
                        if ok and sl and sl:IsValid() then stack.slot, placed = sl, true end
                    end
                    if not placed then container:AddItem(inst, true) end
                end)
            end
        end
    end
end

function M.path2(o) return o:GetFullName():match("^%S+ (.+)$") end
M.path, M.archetype, M.system, M.bfl = path, archetype, system, bfl
function M.spec(it) return spec(it, path(it.Archetype)) end -- "path:d12:f7.5" of one item instance
function M.setProps(it, s) setProps(it, s:match("^[^:]+"), s) end
function M.asset(p) -- any asset by full path, loaded on demand
    local o = StaticFindObject(p)
    if not o:IsValid() then pcall(LoadAsset, p); o = StaticFindObject(p) end
    return o:IsValid() and o or nil
end
return M
