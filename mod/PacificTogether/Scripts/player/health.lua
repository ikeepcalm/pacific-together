-- P4/D6 player health. Each process runs the single-player game: the player's health is BP_ResourceManager_C.PlayerHealth,
-- one per process (docs/spikes/M4-player.md), so the guest's damage, radiation and healing already run in its own sim and
-- on its own HUD. This file shares the numbers (the name tag shows the other player's health) and handles the guest's death:
-- the game's KillPlayer would return the guest's process to the garage, so the guest never reaches 0 (Minimum 1); at 1 it
-- "dies" here instead: black screen, the host moves its character next to the car, health restored (D6). Host death keeps the
-- game's own behaviour. Inert outside a session (Q7).
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local log = common.log

-- test mutation (docs/TESTING.md): the feature off, like PT_STATUS this is read only by test runs
local OFF = os.getenv("PT_MUTATE") == "nohealth"
local SLOW = os.getenv("PT_MUTATE") == "slowdeath" -- the old threshold (1.01): a guest regenerating from the minimum is not detected

local M = { DEAD_MS = 3000, FALLBACK_MS = 8000, STALE = 8, DOWN_S = 60, REVIVE_S = 5.0, REVIVE_REACH = 350 }
local NO_DOWN = os.getenv("PT_MUTATE") == "nodown" or os.getenv("PT_SCENARIO") ~= nil -- keep legacy test scenarios on direct death
local ov = require("overlay")
local lang = require("lang")
local T = lang.t

local function valid(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end

local manager
local function health()
    if not valid(manager) then manager = FindFirstOf("BP_ResourceManager_C") end
    local h = valid(manager) and manager.PlayerHealth
    return valid(h) and h or nil
end

-- the other players' last reports: PlayerState.PlayerId -> { pct, t, down, left }
local others, lastSent, lastAt, clamped = {}, "", 0, false

function M.pct(cur, max) return cur <= 1.01 and 0 or math.floor(cur / max * 100 + 0.5) end
function M.needsHeal(id)
    local o = others[id]
    return o ~= nil and o.injured == true and not o.down and os.time() - o.hpAt <= M.STALE
end

function M.isDown(id)
    local o = others[id]
    return o ~= nil and o.down == true and os.time() - o.t <= M.STALE
end

-- "70%" or "DOWN 42s" for the name tag of the player with that PlayerId, nil when we have no fresh report
function M.label(id)
    local other = others[id]
    if not (other and os.time() - other.t <= M.STALE) then return nil end
    if other.down then return string.format("DOWN %ds", math.max(0, math.ceil(other.left or 0))) end
    return other.pct .. "%"
end

local function localPC()
    local pc = UEHelpers.GetPlayerController()
    return valid(pc) and pc or nil
end

if OFF then return M end

-- guest: dead until the host has moved us (or the fallback timer ran out) -------------------------------------------

local dying = false
local downed = false
local downUntil, downReportAt, giveUpHeld = 0, 0, 0
local loadedAt = 0 -- os.clock() of the last map load
local seenAlive = false -- health above 1 seen in this level: a fresh level starts at the minimum until the game fills it, that is no death
local lethal = false -- the minimum was reached while alive and health has not been healed since
local prevCur = nil -- previous tick's Current: detects a deliberate heal jump (>= 1.5) inside the arrival grace
local carriedHp, fromPrologue, prologueHpDone = nil, false, false

function M.localDown() return downed end

local function broadcastDown(on, left)
    net.send("g.health.down", on and string.format("1|%.0f", math.max(0, left or 0)) or "0|0")
end

local function standUp(share, by)
    if not downed then return end
    downed, downUntil, giveUpHeld, lethal = false, 0, 0, false
    local h, pc = health(), localPC()
    if h then
        local target = math.max(h.Maximum * (share or 0.25), 10)
        if h.Current < target then h:Adjust(manager, target - h.Current) end
    end
    if pc then
        pcall(function() pc:SetIgnoreMoveInput(false); pc:SetIgnoreLookInput(false) end)
        local cam = pc.PlayerCameraManager
        if valid(cam) then pcall(function() cam:StartCameraFade(0.45, 0, 0.6, { R = 0.25, G = 0, B = 0, A = 1 }, false, false) end) end
    end
    broadcastDown(false, 0)
    ov.hint(nil)
    if by then ov.post(T("health.revived_by", ov.nameOf(by)), "good", "down") end
    log("PT|health revived from down (share=%.2f)", share or 0.25)
end

local function enterDown(why)
    if downed or dying then return end
    downed, downUntil, downReportAt, giveUpHeld = true, os.clock() + M.DOWN_S, 0, 0
    local pc = localPC()
    if pc then
        pcall(function() pc:SetIgnoreMoveInput(true) end)
        local cam = pc.PlayerCameraManager
        if valid(cam) then pcall(function() cam:StartCameraFade(0, 0.45, 0.6, { R = 0.25, G = 0, B = 0, A = 1 }, false, true) end) end
    end
    broadcastDown(true, M.DOWN_S)
    ov.post(T("health.downed", M.DOWN_S, common.keybindLabel("giveup")), "warn", "down")
    log("PT|health entered downed state (%s)", tostring(why))
end

local function revive()
    if not dying then return end
    dying = false
    local h, pc = health(), localPC()
    if h then h:Adjust(manager, h.Maximum - h.Current) end
    if pc then
        pc:SetIgnoreMoveInput(false)
        pc:SetIgnoreLookInput(false)
        local cam = pc.PlayerCameraManager
        if valid(cam) then cam:StartCameraFade(1, 0, 1, { R = 0, G = 0, B = 0, A = 1 }, false, false) end
    end
    log("PT|health guest revived")
end

local function die(h, pre, why)
    if downed then
        downed, downUntil, giveUpHeld = false, 0, 0
        broadcastDown(false, 0)
        ov.hint(nil)
    end
    dying = true
    log("PT|health guest died (%s)", why)
    local okb, bp = pcall(require, "backpack") -- D6: the backpack drops as a bag at this spot
    if okb then pcall(bp.died, pre) end
    local pc = localPC()
    if pc then
        pc:SetIgnoreMoveInput(true)
        pc:SetIgnoreLookInput(true)
        local cam = pc.PlayerCameraManager
        if valid(cam) then cam:StartCameraFade(0, 1, 1, { R = 0, G = 0, B = 0, A = 1 }, false, true) end
    end
    common.defer(M.DEAD_MS, function()
        if not dying then return end
        net.toHost("g.health.respawn", "")
        common.defer(M.FALLBACK_MS, function() pcall(revive) end)
    end)
end

local function hostBleedOut(teamWipe)
    downed, downUntil, giveUpHeld, lethal = false, 0, 0, false
    broadcastDown(false, 0)
    ov.hint(nil)
    local h, pc = health(), localPC()
    if teamWipe then
        log("PT|health team wipe: triggering host KillPlayer")
        if h then h.Minimum, clamped = 0, false; h:Adjust(manager, -h.Current) end
        if pc then pcall(function() pc:SetIgnoreMoveInput(false); pc:SetIgnoreLookInput(false) end) end
        local cm = FindFirstOf("BP_MainCharacterManager_C")
        if valid(cm) then pcall(function() cm:KillPlayer() end) end
        return
    end
    -- At least one partner survived: revive host beside the car with 30% HP so the run continues
    if pc then
        pcall(function() pc:SetIgnoreMoveInput(false); pc:SetIgnoreLookInput(false) end)
        local cam = pc.PlayerCameraManager
        if valid(cam) then pcall(function() cam:StartCameraFade(0.45, 0, 0.8, { R = 0, G = 0, B = 0, A = 1 }, false, false) end) end
        local me = pc.Pawn
        local car = FindFirstOf("BP_PlayerCarNew_C")
        if valid(me) and valid(car) and not valid(me:GetAttachParentActor()) then
            local l, r = car:K2_GetActorLocation(), car:GetActorRightVector()
            me:K2_TeleportTo({ X = l.X + r.X * 350, Y = l.Y + r.Y * 350, Z = l.Z + 120 }, me:K2_GetActorRotation())
        end
    end
    if h then h:Adjust(manager, math.max(0, h.Maximum * 0.30 - h.Current)) end
    ov.post(T("health.bled_out"), "warn", "down")
    log("PT|health host bled out -> recovered by car")
end

net.on("g.health.revive", function() revive() end)
net.target("g.health.revived", function(_, data, by)
    standUp(tonumber(data) or 0.2, by)
end)
net.share("g.health.down", function(_, data, from)
    local on, left = data:match("^([01])|(%d+)$")
    if not on then return end
    local o = others[from] or { pct = 0, t = os.time() }
    local wasDown = o.down == true
    o.down, o.left, o.t = on == "1", tonumber(left) or 0, os.time()
    others[from] = o
    if o.down and not wasDown then
        ov.post(T("health.peer_down", ov.nameOf(from), common.keybindLabel("revive")), "warn", "down." .. tostring(from))
        log("PT|health peer %s is DOWN", tostring(from))
    elseif not o.down and wasDown then
        log("PT|health peer %s is back up", tostring(from))
    end
end)

-- the game's own death on the guest (BP_MainCharacterManager:KillPlayer: a door that crushes, CheckForGameOver, ...) would
-- run the guest's local item penalty, leave PlayerAlive false and wait for a return to the garage. It is our death instead:
-- the backpack of the last tick (before the penalty) goes to the host's crate, the game's death state is undone.
local function undoGameDeath(cm, duringOurs)
    pcall(function() StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):K2_ClearTimer(cm, "OnPlayerDeathReturnTimer") end)
    pcall(function() cm:SetPlayerAlive(true) end)
    if duringOurs then return end -- HUD, car state, collision and movement belong to our own fade and respawn
    local ch = cm.CharacterActor
    if valid(ch) then
        pcall(function() ch.ALS_MovementMode = 1; ch.CharacterMovement:SetMovementMode(1, 0); ch.CapsuleComponent:SetCollisionEnabled(3) end)
    end
    local car = FindFirstOf("BP_CarManager_C")
    if valid(car) then pcall(function() car["Set PlayerCarState"](car, 0); car:SetIsInvunerable(false) end) end
    pcall(function()
        local w = FindObject("BFL_Widget_Utils_C", "Default__BFL_Widget_Utils_C")
        w["Set Player HUD Hidden"](w, false, cm)
    end)
end
local killHooked = os.getenv("PT_MUTATE") == "nokillfix" -- the class loads after the main menu: hooked from the tick
local function hookKill()
    killHooked = pcall(RegisterHook, "/Game/Systems/Managers/BP_MainCharacterManager.BP_MainCharacterManager_C:KillPlayer", function(self)
        if not safety.guest() then return end
        if dying then undoGameDeath(self:get(), true); return end -- a game death after our own: undo it, no second flow
        local okb, bp = pcall(require, "backpack")
        local pre = okb and bp.pre and bp.pre() or nil
        undoGameDeath(self:get())
        local h = health()
        if h then h:Adjust(manager, h.Maximum - h.Current) end
        die(h, pre, "game kill")
    end)
    if killHooked then log("PT|health kill hook registered") end
end

-- host: the guest's respawn point is the car, else us ---------------------------------------------------------------

local function anchor()
    local car = FindFirstOf("BP_PlayerCarNew_C")
    if valid(car) then return car end
    local pc = localPC()
    if pc and valid(pc.Pawn) then return pc.Pawn end
    local cm = FindFirstOf("BP_MainCharacterManager_C")
    return valid(cm) and cm.CharacterActor or nil
end

net.on("g.health.respawn", function(pc)
    local g, a = pc.Pawn, anchor()
    if not (valid(g) and valid(a)) then log("PT|error health respawn: no guest pawn or anchor"); return end
    -- a move on a seated (attached) guest left it attached at the car's centre: the driver's seat (friend session 2026-11-08)
    if valid(g:GetAttachParentActor()) then
        log("PT|health respawn guest stays seated")
        net.toGuest(pc, "g.health.revive", "")
        return
    end
    local l, r = a:K2_GetActorLocation(), a:GetActorRightVector()
    local placed = false
    for _, d in ipairs({ 350, -350, 600, -600 }) do
        -- the engine's own teleport refuses a spot with no room; the server's move is what the guest's client accepts
        if g:K2_TeleportTo({ X = l.X + r.X * d, Y = l.Y + r.Y * d, Z = l.Z + 120 }, g:K2_GetActorRotation()) then placed = true; break end
    end
    if not placed then g:K2_SetActorLocation({ X = l.X, Y = l.Y, Z = l.Z + 300 }, false, {}, true) end
    log("PT|health respawn guest next to %s placed=%s", a:GetClass():GetFName():ToString(), tostring(placed))
    net.toGuest(pc, "g.health.revive", "")
end)

net.share("g.health.hp", function(_, data, from)
    local c, m = data:match("^([%d.]+),([%d.]+)$")
    c, m = tonumber(c), tonumber(m)
    if c and m and m > 0 then
        local o = others[from] or {}
        o.cur, o.max = c, m
        o.pct, o.t = M.pct(c, m), os.time()
        o.injured, o.hpAt = c > 1.01 and c < m, o.t
        others[from] = o
    end
end)

local function anyPartnerAlive()
    local nowT, found = os.time(), false
    for _, o in pairs(others) do
        if nowT - o.t <= M.STALE then
            found = true
            if not o.down then return true end
        end
    end
    return not found -- if no stale-free report yet, assume alive unless all known partners are down
end

local function consumeMedkit()
    local im = FindFirstOf("BP_InventoryManager_C")
    if not valid(im) then return false end
    for _, box in ipairs({ im.Inventory_PlayerHand, im.Inventory_Player }) do
        if valid(box) then
            local items = {}
            pcall(function() box:GetAllItems(items) end)
            for _, w in ipairs(items) do
                local inst = w and w.get and w:get() or w
                local ok, name = pcall(function() return inst.Archetype:GetFName():ToString() end)
                if ok and name and (name:find("MedPack", 1, true) or name:find("FirstAid", 1, true)) then
                    if pcall(function() box:RemoveItem(inst) end) then return true end
                end
            end
        end
    end
    return false
end

-- Fast 50 ms loop for Downed countdown, give-up hold, and holding revive key to revive a downed partner
local REVIVE_KEY_NAME = common.keybindLabel("revive")
local GIVEUP_KEY_NAME = common.keybindLabel("giveup")
local KEY_REVIVE_LIST, KEY_GIVEUP_LIST = {}, {}
for _, k in ipairs(common.keybinds("revive")) do KEY_REVIVE_LIST[#KEY_REVIVE_LIST + 1] = { KeyName = FName(k) } end
for _, k in ipairs(common.keybinds("giveup")) do KEY_GIVEUP_LIST[#KEY_GIVEUP_LIST + 1] = { KeyName = FName(k) } end
local function anyKeyDown(pc, list)
    for _, key in ipairs(list) do
        local down = false
        pcall(function() down = pc:IsInputKeyDown(key) == true end)
        if down then return true end
    end
    return false
end
local revTargetId, revHold, revTickAt = nil, 0, os.clock()
LoopInGameThreadWithDelay(50, function()
    local now = os.clock()
    local dt = math.min(now - revTickAt, 0.25)
    revTickAt = now
    if not safety.active() or NO_DOWN then
        if revTargetId then revTargetId, revHold = nil, 0; ov.hint(nil) end
        return
    end
    local pc = localPC()
    if not pc then return end
    if downed then
        local left = downUntil - now
        local rDown = anyKeyDown(pc, KEY_GIVEUP_LIST)
        if rDown then
            giveUpHeld = giveUpHeld + dt
            ov.hint(T("health.giving_up", math.min(100, math.floor(giveUpHeld / 2.0 * 100)), math.max(0, math.ceil(left))))
        else
            giveUpHeld = 0
            ov.hint(T("health.down_hint", math.max(0, math.ceil(left)), GIVEUP_KEY_NAME))
        end
        if now - downReportAt >= 1.0 then
            downReportAt = now
            broadcastDown(true, left)
        end
        local allDown = next(others) ~= nil and not anyPartnerAlive()
        if allDown or left <= 0 or giveUpHeld >= 2.0 then
            if safety.guest() then
                die(health(), nil, allDown and "team wipe" or (giveUpHeld >= 2.0 and "gave up" or "bled out"))
            else
                hostBleedOut(allDown)
            end
        end
        return
    end
    -- Living player: look for a downed teammate within REVIVE_REACH
    local me = pc.Pawn
    if not valid(me) then return end
    local myPos = me:K2_GetActorLocation()
    local bestChar, bestId, bestD2 = nil, nil, M.REVIVE_REACH * M.REVIVE_REACH
    for _, c in ipairs(FindAllOf("PDP_MainCharacter_C") or {}) do
        if valid(c) and c:GetAddress() ~= me:GetAddress() then
            local id = net.idOf(c)
            if id >= 0 and M.isDown(id) then
                local p = c:K2_GetActorLocation()
                local d2 = (p.X - myPos.X) ^ 2 + (p.Y - myPos.Y) ^ 2 + (p.Z - myPos.Z) ^ 2
                if d2 < bestD2 then bestChar, bestId, bestD2 = c, id, d2 end
            end
        end
    end
    if not bestChar then
        if revTargetId then revTargetId, revHold = nil, 0; ov.hint(nil) end
        return
    end
    local eDown = anyKeyDown(pc, KEY_REVIVE_LIST)
    if eDown then
        if revTargetId ~= bestId then revTargetId, revHold = bestId, 0 end
        revHold = revHold + dt
        local pct = math.min(100, math.floor(revHold / M.REVIVE_S * 100))
        ov.hint(T("health.reviving", ov.nameOf(bestChar), pct))
        if revHold >= M.REVIVE_S then
            local usedKit = consumeMedkit()
            local share = usedKit and 0.60 or 0.20
            net.sendTo(bestId, "g.health.revived", string.format("%.2f", share))
            if others[bestId] then others[bestId].down = false end
            ov.post(T("health.revived_peer", ov.nameOf(bestChar), math.floor(share * 100), usedKit and T("health.used_medkit") or ""), "good", "down")
            log("PT|health revived peer %s share=%.2f medkit=%s", tostring(bestId), share, tostring(usedKit))
            revTargetId, revHold = nil, 0
            ov.hint(nil)
        end
    else
        revTargetId, revHold = bestId, 0
        ov.hint(T("health.revive_hint", REVIVE_KEY_NAME, ov.nameOf(bestChar)))
    end
end)

-- every 500 ms ---------------------------------------------------------------------------------------------------------

local function tick()
    if not killHooked and valid(FindFirstOf("BP_MainCharacterManager_C")) then hookKill() end
    local h = health()
    if not safety.active() then
        if downed then standUp(1.0) end
        if next(others) or dying then others, dying, lastSent = {}, false, "" end
        if clamped and h then h.Minimum, clamped = 0, false end -- left the session: single player dies as the game does
        return
    end
    if not h then return end
    local cur, max = h.Current, h.Maximum
    if safety.guest() and cur > 1.01 and max > 0 and os.clock() - loadedAt > 1.0 then
        if carriedHp then
            local target = math.max(1.5, math.min(max, carriedHp.cur))
            carriedHp = nil
            if target < cur - 1.0 then
                h:Adjust(manager, target - cur)
                log("PT|health restored guest HP %.1f -> %.1f across map load", cur, target)
                cur = h.Current
            end
        end
        if fromPrologue and not prologueHpDone then
            local w = UEHelpers.GetWorld()
            local wn = valid(w) and w:GetFName():ToString() or ""
            if wn == "RB_Garage" then
                if cur < max * 0.95 or os.clock() - loadedAt > 15 then
                    prologueHpDone, fromPrologue = true, false
                else
                    local nowT = os.time()
                    for _, o in pairs(others) do
                        if o.cur and o.max and o.max > 0 and nowT - o.t <= M.STALE and o.cur > 5 and o.cur < o.max * 0.90 then
                            local target = math.max(1.5, math.min(max, o.cur))
                            h:Adjust(manager, target - cur)
                            log("PT|health aligned prologue garage HP %.1f -> %.1f (host)", cur, target)
                            cur = h.Current
                            prologueHpDone, fromPrologue = true, false
                            break
                        end
                    end
                end
            end
        end
    end
    local multiDown = not NO_DOWN and (safety.guest() or #net.guests() > 0)
    if safety.guest() or multiDown then
        -- the game's death needs Current <= 0: stay above it (a runtime value on the resource, not a saved setting)
        if h.Minimum ~= 1 then h.Minimum, clamped = 1, true end
        local tr = package.loaded["transition"]
        if tr and tr.state().phase then loadedAt, seenAlive, lethal, prevCur = os.clock(), false, false, nil end
        if cur > 1.01 then seenAlive = true end
        if seenAlive and cur <= 1.01 then lethal = true
        elseif cur > 5 or (lethal and prevCur and cur - prevCur >= 1.5) then lethal = false end
        prevCur = cur
        if not dying and not downed and os.clock() - loadedAt > 8 and (SLOW and cur <= 1.01 and seenAlive or (not SLOW and lethal and cur <= 5)) then
            if multiDown and anyPartnerAlive() then
                enterDown("health at minimum")
            elseif safety.guest() then
                die(h, nil, "health at minimum")
            else
                hostBleedOut(true)
            end
        end
    elseif clamped then
        h.Minimum, clamped = 0, false
    end
    -- on change, else every 2 s so a late joiner and a missed message catch up
    local msg = string.format("%.1f,%.1f", cur, max)
    if msg ~= lastSent or os.time() - lastAt >= 2 then
        lastSent, lastAt = msg, os.time()
        net.send("g.health.hp", msg)
    end
end

-- a map change frees the objects we hold
RegisterLoadMapPreHook(function()
    local w = UEHelpers.GetWorld()
    local wn = valid(w) and w:GetFName():ToString() or ""
    if wn == "RB_MainMenu" or not safety.guest() then
        carriedHp, fromPrologue, prologueHpDone = nil, false, false
    else
        local h = health()
        if valid(h) and seenAlive and h.Current > 1.01 and h.Maximum > 0 then
            carriedHp = { cur = h.Current, max = h.Maximum }
        end
        if wn:find("OlympicOpening", 1, true) or wn:find("EmptyToGarage", 1, true) then
            fromPrologue, prologueHpDone = true, false
        end
    end
    if downed then
        downed, downUntil, giveUpHeld = false, 0, 0
        local pc = localPC()
        if pc then pcall(function() pc:SetIgnoreMoveInput(false); pc:SetIgnoreLookInput(false) end) end
    end
    manager, seenAlive, prevCur, revTargetId, revHold = nil, false, nil, nil, 0
end)
RegisterLoadMapPostHook(function()
    local w = UEHelpers.GetWorld()
    local wn = valid(w) and w:GetFName():ToString() or ""
    if wn == "RB_MainMenu" then carriedHp, fromPrologue, prologueHpDone = nil, false, false end
    loadedAt, lethal, prevCur = os.clock(), false, nil
end)

LoopInGameThreadWithDelay(500, function()
    local ok, err = pcall(tick)
    if not ok then log("PT|error health %s", tostring(err)) end
end)

return M
