-- Alternate static mesh variants (IP_AltMeshes, e.g. IA_Tool_Food canned goods: SM_Meat_01, SM_SardineCan_01,
-- SM_SoupCan_01, SM_TunaCan_01). IPCON_AltMeshes rolls a random variant per ItemInstance on creation, so a dropped
-- food can showed different models on host and guest. Carry the chosen UStaticMesh path in item specs (":m<path>"),
-- apply it to BP_WorldItem_C (and re-assert after SyncLoadMesh), remember it per ItemInstance across pickup/drop,
-- and mirror it onto BP_Tool_Hold_Food_C when held in hand.
local common = require("common")
local M = {}

local meshCache = {} -- asset path -> UStaticMesh
local chosen = {}    -- ItemInstance address -> { lease, mesh }
local altArch = {}   -- archetype full name -> bool (has IP_AltMeshes)
local SMC = nil

RegisterLoadMapPreHook(function() meshCache, chosen = {}, {} end)

local function valid(o) return common.identity(o) ~= nil end

local function hasAltMeshes(it)
    if not valid(it) then return false end
    local ok, arch = pcall(function() return it.Archetype end)
    if not (ok and valid(arch)) then return false end
    local k = arch:GetFullName()
    local cached = altArch[k]
    if cached ~= nil then return cached end
    local found = false
    pcall(function()
        arch.Properties:ForEach(function(_, e)
            local s = e:get()
            if valid(s) and s:GetFName():ToString() == "IP_AltMeshes" then found = true end
        end)
    end)
    altArch[k] = found
    return found
end

local function loadMesh(p)
    if type(p) ~= "string" or #p > 512 or p:find("..", 1, true) or p:find("/Engine/", 1, true) or not p:match("^/[%w_-]+/[%w_/%.-]+$") then return nil end
    local cached = meshCache[p]
    if valid(cached) then return cached end
    local o = StaticFindObject(p)
    if not valid(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
    if valid(o) then meshCache[p] = o; return o end
    return nil
end

local function meshComp(actor)
    if not valid(actor) then return nil end
    for _, field in ipairs({ "StaticMesh", "SM_MainMesh" }) do
        local ok, c = pcall(function() return actor[field] end)
        if ok and valid(c) then return c end
    end
    SMC = SMC or StaticFindObject("/Script/Engine.StaticMeshComponent")
    if valid(SMC) then
        local ok, comps = pcall(function() return actor:K2_GetComponentsByClass(SMC) end)
        if ok and comps then
            for _, w in ipairs(comps) do
                local c = w.get and w:get() or w
                if valid(c) and valid(c.StaticMesh) then return c end
            end
        end
    end
    return nil
end

local function readActorMesh(actor)
    local c = meshComp(actor)
    if not c then return nil end
    local ok, sm = pcall(function() return c.StaticMesh end)
    if not (ok and valid(sm)) then return nil end
    local p = sm:GetFullName():gsub("^%S+ ", "")
    -- Skip engine placeholders and IA_Tool_Food's uninitialized CDO placeholder before SyncLoadMesh finishes
    if p:find("..", 1, true) or p:find("/Engine/", 1, true) or not p:match("^/[%w_-]+/[%w_/%.-]+$") or p:find("SM_Tool_MedPack_01_World", 1, true) then return nil end
    return p
end

local function remembered(it)
    if not valid(it) then return nil end
    local addr = it:GetAddress()
    local e = chosen[addr]
    if not e then return nil end
    if common.resolve(e.lease) then return e.mesh end
    chosen[addr] = nil
    return nil
end

local function remember(it, meshPath)
    if not (valid(it) and meshPath) then return end
    chosen[it:GetAddress()] = { lease = common.lease(it), mesh = meshPath }
end

local function setOnActor(actor, meshPath)
    local mesh = loadMesh(meshPath)
    if not (mesh and valid(actor)) then return false end
    local c = meshComp(actor)
    if not c then return false end
    local applied = pcall(function()
        if not valid(c.StaticMesh) or c.StaticMesh:GetAddress() ~= mesh:GetAddress() then
            c:SetStaticMesh(mesh)
        end
    end)
    local actorLease = common.lease(actor)
    -- Re-assert shortly after spawn in case BP_WorldItem:SyncLoadMesh finishes a frame later and overwrites our mesh
    for _, ms in ipairs({ 50, 250 }) do
        common.defer(ms, function()
            local a = common.resolve(actorLease)
            if not a then return end
            local m = loadMesh(meshPath)
            local comp = m and meshComp(a)
            if comp then
                pcall(function()
                    if not valid(comp.StaticMesh) or comp.StaticMesh:GetAddress() ~= m:GetAddress() then
                        comp:SetStaticMesh(m)
                    end
                end)
            end
        end)
    end
    return applied
end

-- Record the actor's current static mesh for its ItemInstance (used before ids.spec when GetActorManifestation may lag).
function M.rememberActor(actor)
    if not valid(actor) then return nil end
    local ok, it = pcall(function() return actor.Instance end)
    if not (ok and hasAltMeshes(it)) then return nil end
    local cur = remembered(it)
    if cur then return cur end
    local p = readActorMesh(actor)
    if p then remember(it, p) end
    return p
end

-- If this actor's ItemInstance already has a synced variant (e.g. guest picked up a host-dropped can and dropped it again),
-- re-apply that synced mesh onto the newly spawned world actor.
function M.enforce(actor)
    if not valid(actor) then return end
    local ok, it = pcall(function() return actor.Instance end)
    if not (ok and valid(it)) then return end
    local want = remembered(it)
    if want then setOnActor(actor, want) end
end

function M.spec(it)
    if os.getenv("PT_MUTATE") == "noitemmesh" or not valid(it) then return "" end
    local p = remembered(it)
    if not p then
        local ok, actor = pcall(function() return it:GetActorManifestation() end)
        if ok and valid(actor) then
            p = readActorMesh(actor)
            if p then remember(it, p) end
        end
    end
    return p and (":m" .. p) or ""
end

function M.set(it, s)
    if os.getenv("PT_MUTATE") == "noitemmesh" or type(s) ~= "string" then return end
    local p = s:match(":m([^:]+)")
    if not p then return end
    remember(it, p)
    if valid(it) then
        local ok, actor = pcall(function() return it:GetActorManifestation() end)
        if ok and valid(actor) then setOnActor(actor, p) end
    end
end

function M.applyActor(actor, s, it)
    if os.getenv("PT_MUTATE") == "noitemmesh" or type(s) ~= "string" then return end
    local p = s:match(":m([^:]+)")
    if not p then return end
    if valid(it) then remember(it, p) end
    if valid(actor) then setOnActor(actor, p) end
end

-- Keep the synced can model when equipping a picked-up food item in hand (BP_Tool_Hold_Food_C).
do
    local handHooked = false
    local function tryHookHand()
        if handHooked then return end
        for _, fn in ipairs({
            "/Game/Gameplay/Inventory/Items/Tools/FoodDrink/BP_Tool_Hold_Food.BP_Tool_Hold_Food_C:setStaticMesh",
            "/Game/Gameplay/Inventory/Items/Tools/FoodDrink/BP_Tool_Hold_Food.BP_Tool_Hold_Food_C:ReceiveBeginPlay",
        }) do
            if pcall(RegisterHook, fn, function(self)
                pcall(function()
                    local h = self:get()
                    if not valid(h) then return end
                    local want = remembered(h.Instance)
                    if want then setOnActor(h, want) end
                end)
            end) then
                handHooked = true
            end
        end
    end
    LoopInGameThreadWithDelay(2000, function()
        if not handHooked and next(chosen) then tryHookHand() end
    end)
end

return M
