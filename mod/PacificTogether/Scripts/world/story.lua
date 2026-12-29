-- The guest experiences the host's story (G3, G4). The host owns the story; the guest's quest manager only shows it.
--   quest state   twice a second the host sends its active objectives (objective asset, active mission asset, completed-task mask);
--                 the guest starts/stops the same ones through its own quest manager so its HUD and journal show them. Only this
--                 module may start things on the guest ("applying"): the game's own StartMission/StartObjective/AdvanceObjective
--                 calls on a guest stay nulled, so the guest cannot start or branch a story of its own.
--   dialogue      the host's dialogue manager sequence (radio transmissions, voice lines) is played on the guest the same way
--                 (subtitles and audio are the game's own, played locally).
--   cutscenes     the host's playing level sequence is played on the guest (if the guest has it).
-- Everything is inert outside a session (Q7).
local common = require("common")
local net = require("net")
local safety = require("safety")
local log = common.log
local ov = require("overlay")

local M = { enabled = os.getenv("PT_MUTATE") ~= "nostory" } -- the test mutation switches the mirror off (the guest stays a bystander)
local PROG = os.getenv("PT_MUTATE") ~= "nostoryprog" -- nostoryprog: no journal history, no guest-done tasks (the pt2-story additions)

local function live(o) return o and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function try(what, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then log("PT|error story %s %s", what, tostring(err)) end
    return ok
end
local function path(o) return (o:GetFullName():gsub("^%S+ ", "")) end
local function load(p)
    local o = StaticFindObject(p)
    if o and o:IsValid() then return o end
    pcall(LoadAsset, p)
    o = StaticFindObject(p)
    if o and o:IsValid() then return o end
end
local function quests() local q = FindFirstOf("BP_QuestManager_C") return live(q) and q or nil end
local function dialogue() local d = FindFirstOf("BP_DialogueManager_C") return live(d) and d or nil end

local hostDone = { o = {}, m = {} } -- what the host finished (paths without the asset-name suffix)
local hostMask = {}                  -- objective path -> the host's completed-task mask
local UI_TASKS
local GUEST_TASKS -- set below (the host handler needs it too)
local applying = false -- true only while this module starts something on the guest
local lastSay = nil

-- G3: the guest's own game starts nothing. A pre-hook cannot cancel a call, so the mission is nulled (unguarded, StartMission on a guest crashes).
for _, fn in ipairs({ "StartMission", "StartObjective", "AdvanceObjective" }) do
    local ok, err = pcall(RegisterHook, "/Script/PenDriverPro.BaseMissionManager:" .. fn, function(self, a)
        if not applying and safety.guest() then pcall(function() a:set(nil) end) end
    end)
    if not ok then log("PT|error story hook %s %s", fn, tostring(err)) end
end

-- Block guest-local tutorial/guide VOs ("here is instability", "this is the zone", random radio VOs) so the guest
-- ONLY plays dialogues mirrored from the host, and synchronize dialogue/radio VO skips BOTH ways (Host <-> Guest)!
local dlgHooked, lastSkipSent, muteStopUntil, guestPlayingPath, lastGuestPlayAt = false, -99, 0, nil, -99
local function onDialogueStopped()
    if applying or not (M.enabled and safety.active()) then return end
    local now = os.clock()
    if safety.guest() then
        -- Ignore StopCurrentSequence called by line 0 of a blocked local PlaySequenceSet, or right when we started playing!
        if now < muteStopUntil or now - lastGuestPlayAt < 0.5 then return end
        if not guestPlayingPath then return end
        if now - lastSkipSent > 0.5 then
            lastSkipSent = now
            guestPlayingPath = nil
            net.toHost("g.story.skip", "")
            log("PT|story guest sent dialogue/radio VO skip")
        end
    elseif #net.guests() > 0 then
        if lastSay ~= nil then
            lastSay = nil
            net.toGuests("g.story.say", "STOP")
        end
    end
end
local function hookDialogue()
    if dlgHooked or not dialogue() then return end
    local any = false
    -- Hook C++ BaseDialogueManager entry points FIRST (nulling the parameter in C++ pre-hooks stops EVERY local VO,
    -- including UMG_RouteDisplay_Main Oppy guide lines and random radio interstitials!).
    for _, fn in ipairs({ "PlaySequence", "DispatchEvent" }) do
        if pcall(RegisterHook, "/Script/PenDriverPro.BaseDialogueManager:" .. fn, function(self, a)
            if not applying and M.enabled and safety.active() and safety.guest() then
                pcall(function() a:set(nil) end)
            end
        end) then any = true end
    end
    for _, fn in ipairs({ "PlaySequenceSet", "QueueDialogueSequenceToPlay", "QueueSequenceSet" }) do
        local isSet = (fn == "PlaySequenceSet")
        if pcall(RegisterHook, "/Game/Systems/Managers/BP_DialogueManager.BP_DialogueManager_C:" .. fn, function(self, a)
            if not applying and M.enabled and safety.active() and safety.guest() then
                if isSet then muteStopUntil = os.clock() + 0.25 end
                pcall(function() a:set(nil) end)
            end
        end) then any = true end
    end
    -- Hook explicit Cancel Playing Sequence Set on both sides; StopCurrentSequence on host only (on guest, natural
    -- dialogue end & PlaySequenceSet line 0 both invoke StopCurrentSequence and would falsely cut off host VOs!)
    pcall(RegisterHook, "/Game/Systems/Managers/BP_DialogueManager.BP_DialogueManager_C:Cancel Playing Sequence Set", onDialogueStopped)
    pcall(RegisterHook, "/Script/PenDriverPro.BaseDialogueManager:StopCurrentSequence", function()
        if not safety.guest() then onDialogueStopped() end
    end)
    if any then dlgHooked = true; log("PT|story dialogue hooks registered") end
end

-- ---------------------------------------------------------------- host

local function activeOn(q, objPath)
    local a = q.ActiveObjectives
    for i = 1, a:GetArrayNum() do
        local s = a[i]
        if live(s.Objective) and path(s.Objective) == objPath then return s end
    end
end


local lastQuest, lastSent = nil, 0

local function objVisible(q, obj)
    local vis = true
    pcall(function()
        local outSt, outHas = {}, {}
        q:GetObjectiveVisuals(obj, outSt, outHas)
        if outHas.HasVisuals and outSt.Status then
            local v = outSt.Status.Visible_1_4C5460AB4BA2600B4F529AA9763F91E7
            if type(v) == "boolean" then vis = v end
        end
    end)
    return vis
end

local function questState()
    local q = quests()
    if not q then return nil end
    local L = {}
    local a = q.ActiveObjectives
    for i = 1, a:GetArrayNum() do
        local s = a[i]
        local ms = s.ActiveMissionState
        if live(s.Objective) and live(ms) and live(ms.Data) then
            local ts, mask = ms.TaskStates, {}
            for j = 1, ts:GetArrayNum() do mask[j] = ts[j].bCompleted and "1" or "0" end
            local vis = objVisible(q, s.Objective) and "1" or "0"
            L[#L + 1] = string.format("o\t%s\t%s\t%s\t%s", path(s.Objective), path(ms.Data), table.concat(mask), vis)
        end
    end
    table.sort(L)
    return table.concat(L, "\n")
end


-- journal history: the objectives and missions the host has finished (the journal's "completed" list reads these arrays).
-- Paths drop the ".Name" suffix (the asset name repeats it) so a long game still fits the message cap; chunked, add-only on the guest.
local function doneRows()
    local q = quests()
    if not q then return {} end
    local R = {}
    for i = 1, q.CompletedObjectives:GetArrayNum() do
        local o = q.CompletedObjectives[i]
        if live(o) then R[#R + 1] = "o" .. path(o):gsub("%.[^./]+$", "") end
    end
    for i = 1, q.CompletedMissions:GetArrayNum() do
        local o = q.CompletedMissions[i]
        if live(o) then R[#R + 1] = "m" .. path(o):gsub("%.[^./]+$", "") end
    end
    table.sort(R)
    return R
end
-- Small chunks, one per tick: a long list sent in one frame overflows the reliable channel and drops the guest (seen in the zone fixture).
-- Full snapshots carry @gen:idx/total so a guest joining a fresh/empty save prunes stale journal entries from a previous save.
local sentDone, queue, lastCycle, doneGen = {}, {}, 0, 0
local CHUNK = 3000
local function chunks(R, out, tagGen)
    local parts = {}
    local i = 1
    repeat
        local buf, len = {}, 0
        while i <= #R and (len == 0 or len + #R[i] + 1 <= CHUNK) do buf[#buf + 1] = R[i]; len = len + #R[i] + 1; i = i + 1 end
        parts[#parts + 1] = table.concat(buf, "\n")
    until i > #R
    if tagGen then
        doneGen = doneGen + 1
        local tot = #parts
        for idx = 1, tot do
            out[#out + 1] = string.format("@%d:%d/%d\n%s", doneGen, idx, tot, parts[idx])
        end
    else
        for idx = 1, #parts do
            if parts[idx] ~= "" then out[#out + 1] = parts[idx] end
        end
    end
end
-- the finished list is read every 3 s and all of it sent again every 60 s: every 500 ms / 10 s it walked a long save's few hundred
-- finished objectives each time (0.8 s a minute on a host, rendered profile 2026-10-24)
local rows, rowsAt, fullDonePending = {}, -10, true
local function doneTick()
    if os.clock() - rowsAt > 3 then rows, rowsAt = doneRows(), os.clock() end
    local R = rows
    if fullDonePending then
        fullDonePending = false
        queue = {}
        sentDone = {}
        for _, r in ipairs(R) do sentDone[r] = true end
        chunks(R, queue, true)
        lastCycle = os.clock()
        if #queue > 0 then net.toGuests("g.story.done", table.remove(queue, 1)) end
        return
    end
    local fresh = {}
    for _, r in ipairs(R) do if not sentDone[r] then fresh[#fresh + 1] = r; sentDone[r] = true end end
    local first = {}
    chunks(fresh, first, false)
    -- one chunk per tick, also for the first burst (all of the history is fresh then): the rest waits at the front of the queue
    local sent = #first > 0
    if sent then net.toGuests("g.story.done", table.remove(first, 1)) end
    for i, c in ipairs(first) do table.insert(queue, i, c) end
    if #queue == 0 and os.clock() - lastCycle > 60 then lastCycle = os.clock(); chunks(R, queue, true) end
    if not sent and #queue > 0 then net.toGuests("g.story.done", table.remove(queue, 1)) end
end

-- a task only the guest can do (it holds the item, stands at the place): the guest says so, the host completes it for the story
GUEST_TASKS = { BPMT_HasItem_PlayerInventory_C = true, BPMT_HasItem_HandSlot_C = true, BPMT_InRangeOfTag_C = true }
-- UI-only and guest-performed tutorial steps (the host never sees them or the guest doesn't tick bCompleted):
-- route planner, mechanic view, entering the car, scanning a log entry, crafting, installing a car part.
UI_TASKS = {
    BPMT_RoutePlannerOpen_C = true, BPMT_MechanicModeChanged_C = true, BPMT_MechanicModeSlotsViewed_C = true,
    BPMT_PlayerInCar_C = true, BPMT_HasLogEntryBeenScanned_C = true, BPMT_CraftedItem_C = true, BPMT_CarPartInstalled_C = true,
}
if os.getenv("PT_MUTATE") ~= "nostorytask" then
    for k in pairs(UI_TASKS) do GUEST_TASKS[k] = true end
end
net.on("g.story.task", function(_, data)
    if not (PROG and M.enabled) or safety.guest() then return end
    try("task", function()
        local obj, mis, idx = data:match("^([^	]+)	([^	]+)	(%d+)$")
        local q = quests()
        if not (q and obj) then return end
        local s = activeOn(q, obj)
        local ms = s and s.ActiveMissionState
        idx = tonumber(idx)
        if not (live(ms) and live(ms.Data) and path(ms.Data) == mis) then return end
        if idx < 1 or idx > math.min(ms.Tasks:GetArrayNum(), ms.TaskStates:GetArrayNum()) then return end
        local t = ms.Tasks[idx]
        if live(t) and GUEST_TASKS[t:GetClass():GetFName():ToString()] and not ms.TaskStates[idx].bCompleted then
            ms:ForceCompleteTask(t)
            log("PT|story host completes task %d of %s for the guest", idx, mis)
        end
    end)
end)

net.on("g.story.skip", function()
    if not M.enabled or safety.guest() or not safety.active() then return end
    try("skip", function()
        local d = dialogue()
        if not d then return end
        applying = true
        if live(d.CurrentlyPlayingSequence) then pcall(d.StopCurrentSequence, d) end
        pcall(d["Cancel Playing Sequence Set"], d)
        pcall(d.ClearDialogueSequenceQueue, d)
        applying = false
        lastSay = nil
        if #net.guests() > 0 then net.toGuests("g.story.say", "STOP") end
        log("PT|story host skipped dialogue/radio VO for guest")
    end)
end)
local function hostTick()
    local s = questState()
    if PROG then
        -- Publish newly completed journal entries before removing their active objectives.
        if s ~= nil and s ~= lastQuest then rowsAt = -math.huge end
        try("done", doneTick)
    end
    if s ~= nil and (s ~= lastQuest or os.clock() - lastSent > 3) then -- again every 3 s for a late guest
        lastQuest, lastSent = s, os.clock()
        net.toGuests("g.story.quest", s)
    end
end

local function dialogueTick()
    local d = dialogue()
    local seq = d and d.CurrentlyPlayingSequence
    if not live(seq) then
        if lastSay ~= nil then
            lastSay = nil
            net.toGuests("g.story.say", "STOP")
        end
        return
    end
    -- Compare by string asset path! In UE4SS Lua, two UObject wrappers for the same object are NOT equal with ==.
    local sp = path(seq)
    if sp == lastSay then return end
    lastSay = sp
    net.toGuests("g.story.say", string.format("%s\t%d", sp, seq.Priority))
end

local lastSeq = {}
local function seqSeconds(pl)
    local ok, sec = pcall(function()
        local ct = pl:GetCurrentTime()
        if ct and ct.Time and ct.Time.FrameNumber and ct.Rate and ct.Rate.Numerator and ct.Rate.Numerator > 0 then
            local denom = (ct.Rate.Denominator and ct.Rate.Denominator > 0) and ct.Rate.Denominator or 1
            return (ct.Time.FrameNumber.Value + (ct.Time.SubFrame or 0)) * denom / ct.Rate.Numerator
        end
    end)
    return (ok and type(sec) == "number" and sec >= 0 and sec < 3600) and sec or 0
end
local function cutsceneTick()
    for _, a in ipairs(FindAllOf("LevelSequenceActor") or {}) do
        if live(a) and not a:GetFullName():find("/Engine/Transient", 1, true) then
            local pl = a:GetSequencePlayer()
            local playing = live(pl) and pl:IsPlaying()
            local seq = playing and a:GetSequence()
            local n = a:GetFName():ToString()
            if playing and live(seq) and not lastSeq[n] then
                local sp = path(seq)
                net.toGuests("g.story.cut", string.format("PLAY\t%s\t%s\t%.2f", n, sp, seqSeconds(pl)))
                lastSeq[n] = sp
            elseif not playing and lastSeq[n] then
                net.toGuests("g.story.cut", string.format("STOP\t%s\t%s", n, lastSeq[n]))
                lastSeq[n] = nil
            end
        end
    end
end

-- story props the host's story spawns (narrative resources): replicated like world.lua's hazards; the guest drops its own copies
local PROPS = { "BP_Resource_Narrative_Q01_RadioBitsGrabbable_C" }
local function propsTick()
    for _, class in ipairs(PROPS) do
        for _, o in ipairs(FindAllOf(class) or {}) do
            if live(o) and o.RemoteRole == 0 and o:HasAuthority() then
                o:SetReplicates(true)
                o.bAlwaysRelevant = true
                o:ForceNetUpdate()
            end
        end
    end
end
-- the guest's own copies are cleaned by world.lua (only those the host does not have): a level-placed copy the guest keeps is what the host's channel binds to

-- ---------------------------------------------------------------- guest

local hudRefreshedFor = {}
local function refreshQuestHud(q, obj, wantVis)
    if not (live(q) and live(obj)) then return end
    pcall(function() q:UpdateObjectiveVisualList(obj) end)
    if wantVis ~= nil then
        pcall(function()
            local curVis = objVisible(q, obj)
            if curVis ~= wantVis then q:ToggleObjectiveVisible(obj, {}) end
        end)
    end
    for _, w in ipairs(FindAllOf("UMG_Missions_Main_C") or {}) do
        if live(w) and w:IsInViewport() then
            pcall(function()
                if live(w.UMG_Mission_List_Right) then
                    w.UMG_Mission_List_Right:UpdateExpansionStateByRelevancy(obj, true)
                end
            end)
            pcall(function() w:ExpandInitialState() end)
        end
    end
end

local function applyQuest(data)
    local q = quests()
    if not q then return end
    local want = {}
    hostMask = {}
    for line in data:gmatch("[^\n]+") do
        local _, obj, mis, mask, visStr = line:match("^(o)\t([^\t]+)\t([^\t]+)\t([01]*)\t?([01]?)$")
        if obj then
            local wantVis = (visStr ~= "0")
            want[obj] = true
            hostMask[obj] = { mission = mis, tasks = mask, vis = wantVis }
            local st = activeOn(q, obj)
            local o, m = load(obj), load(mis)
            if o and m then
                -- "applying" covers only our own two starts: what the guest's story script does in answer (it starts the next
                -- objective by itself) stays nulled, the host's rows start it
                local changed = false
                local ok, err = pcall(function()
                    if not st then
                        applying = true
                        q:StartObjective(o, true, false)
                        applying = false
                        st = activeOn(q, obj)
                        changed = true
                        log("PT|story guest start objective %s mission %s", obj, mis)
                        ov.post("New objective", "good", "story")
                    end
                    local cur = st and st.ActiveMissionState
                    if st and not (live(cur) and live(cur.Data) and path(cur.Data) == mis) then
                        applying = true
                        st:StartNextMission(m)
                        applying = false
                        changed = true
                        log("PT|story guest mission -> %s", mis)
                        ov.post("Mission updated", "good", "story")
                    end
                    local ms = st and st.ActiveMissionState
                    if ms and live(ms) then -- the tasks the host completed (tasks run in parallel: a mask, not an index)
                        local ts = ms.TaskStates
                        for i = 1, math.min(#mask, ts:GetArrayNum()) do
                            if mask:sub(i, i) == "1" and not ts[i].bCompleted then pcall(ms.ForceCompleteTask, ms, ms.Tasks[i]) end
                        end
                    end
                    local hudKey = obj .. "|" .. mis .. "|" .. (wantVis and "1" or "0")
                    local hudW = FindFirstOf("UMG_Missions_Main_C")
                    local hasHud = live(hudW) and hudW:IsInViewport()
                    if changed or (hasHud and hudRefreshedFor[obj] ~= hudKey) then
                        refreshQuestHud(q, o, wantVis)
                        if hasHud then hudRefreshedFor[obj] = hudKey end
                    end
                end)
                applying = false
                if not ok then log("PT|error story apply %s %s", obj, tostring(err)) end
            end
        end
    end
    -- objectives the host no longer has active
    local drop = {}
    local a = q.ActiveObjectives
    for i = 1, a:GetArrayNum() do
        local s = a[i]
        if live(s.Objective) and not want[path(s.Objective)] then drop[#drop + 1] = s.Objective end
    end
    for _, o in ipairs(drop) do
        local op = path(o)
        hudRefreshedFor[op] = nil
        pcall(q.StopObjective, q, o, hostDone.o[(op:gsub("%.[^./]+$", ""))] == true)
        log("PT|story guest stop objective %s", op)
    end
end

local nextTaskReport = {} -- Retry at most once every two seconds until the host reflects completion.

-- tasks the guest completed on its own (it holds the item, stands at the place) that the host's mask does not have yet
local function reportTasks()
    local q = quests()
    if not q then return end
    local pending = {}
    local now = os.clock()
    local a = q.ActiveObjectives
    for i = 1, a:GetArrayNum() do
        local s = a[i]
        local ms = s.ActiveMissionState
        if live(s.Objective) and live(ms) and live(ms.Data) then
            local op, mp = path(s.Objective), path(ms.Data)
            local state = hostMask[op]
            local mask = state and state.mission == mp and state.tasks or ""
            for j = 1, ms.TaskStates:GetArrayNum() do
                local t = ms.Tasks[j]
                local cn = live(t) and t:GetClass():GetFName():ToString()
                -- a UI-only / guest tutorial task is not always ticked to bCompleted (the game polls only the active task): ask its own check
                local key = op .. "|" .. mp .. "|" .. j
                local retryAt = nextTaskReport[key]
                local done = retryAt ~= nil or ms.TaskStates[j].bCompleted
                if not done and mask:sub(j, j) == "0" and cn and UI_TASKS[cn] and GUEST_TASKS[cn] then
                    done = select(2, pcall(function() return t:K2_CheckCompletion() == true end)) == true
                    if not done and cn == "BPMT_PlayerInCar_C" then
                        local okc, inCar = pcall(function()
                            local pc = require("UEHelpers").GetPlayerController()
                            local p = live(pc) and pc.Pawn
                            local par = live(p) and p:GetAttachParentActor()
                            return live(par) and par:GetClass():GetFName():ToString() == "BP_PlayerCarNew_C"
                        end)
                        if okc and inCar then done = true end
                    end
                end
                if done and mask:sub(j, j) == "0" and cn and GUEST_TASKS[cn] then
                    -- those two read the shared trunk: not the guest's doing. == true: a class without them returns a truthy TrivialObject
                    local ok, car = pcall(function() return t.CheckCar == true or t.CheckZETI == true end)
                    if not (ok and car) then
                        pending[key] = retryAt or now
                        if now >= pending[key] then
                            pending[key] = now + 2
                            if net.toHost("g.story.task", string.format("%s\t%s\t%d", op, mp, j)) then
                                log("PT|story guest reports task %d of %s", j, mp)
                            end
                        end
                    end
                end
            end
        end
    end
    nextTaskReport = pending
end

-- the journal's history: add what the host finished, and prune stale history when joining a fresh/earlier save.
local pendingDone, queued, doneBatch = {}, {}, nil
local function pruneStaleJournal(wantO, wantM)
    local q = quests()
    if not q then return end
    local hasExtra = false
    for i = 1, q.CompletedObjectives:GetArrayNum() do
        local o = q.CompletedObjectives[i]
        if live(o) and not wantO[(path(o):gsub("%.[^./]+$", ""))] then hasExtra = true; break end
    end
    if not hasExtra then
        for i = 1, q.CompletedMissions:GetArrayNum() do
            local o = q.CompletedMissions[i]
            if live(o) and not wantM[(path(o):gsub("%.[^./]+$", ""))] then hasExtra = true; break end
        end
    end
    if hasExtra then
        pcall(function() q.CompletedObjectives:Empty() end)
        pcall(function() q.CompletedMissions:Empty() end)
        pendingDone, queued = {}, {}
        for p in pairs(wantO) do local ln = "o" .. p; queued[ln] = true; pendingDone[#pendingDone + 1] = ln end
        for p in pairs(wantM) do local ln = "m" .. p; queued[ln] = true; pendingDone[#pendingDone + 1] = ln end
        log("PT|story guest reset stale journal history -> %d entries", #pendingDone)
    end
end
net.on("g.story.done", function(_, data)
    if not (PROG and M.enabled) or not safety.guest() then return end
    local gen, idx, tot, body = data:match("^@(%d+):(%d+)/(%d+)\n?(.*)$")
    if gen then
        gen, idx, tot = tonumber(gen), tonumber(idx), tonumber(tot)
        if not doneBatch or doneBatch.gen ~= gen then
            doneBatch = { gen = gen, tot = tot, seen = {}, got = 0, o = {}, m = {} }
        end
        if not doneBatch.seen[idx] then
            doneBatch.seen[idx] = true
            doneBatch.got = doneBatch.got + 1
            for line in (body or ""):gmatch("[^\n]+") do
                local k, p = line:sub(1, 1), line:sub(2)
                if doneBatch[k] and p:match("^/[%w_]+/[%w_/]+$") then
                    doneBatch[k][p] = true
                end
            end
        end
        if doneBatch.got < doneBatch.tot then return end
        hostDone = { o = doneBatch.o, m = doneBatch.m }
        doneBatch = nil
        pruneStaleJournal(hostDone.o, hostDone.m)
        for p in pairs(hostDone.o) do local ln = "o" .. p; if not queued[ln] then queued[ln] = true; pendingDone[#pendingDone + 1] = ln end end
        for p in pairs(hostDone.m) do local ln = "m" .. p; if not queued[ln] then queued[ln] = true; pendingDone[#pendingDone + 1] = ln end end
        return
    end
    for line in data:gmatch("[^\n]+") do
        local k, p = line:sub(1, 1), line:sub(2)
        if hostDone[k] and p:match("^/[%w_]+/[%w_/]+$") then
            hostDone[k][p] = true
            if not queued[line] then queued[line] = true; pendingDone[#pendingDone + 1] = line end
        end
    end
end)
local function doneStep()
    if #pendingDone == 0 then return end
    local q = quests()
    if not q then return end
    local have = { o = {}, m = {} }
    for i = 1, q.CompletedObjectives:GetArrayNum() do local o = q.CompletedObjectives[i]; if live(o) then have.o[(path(o):gsub("%.[^./]+$", ""))] = true end end
    for i = 1, q.CompletedMissions:GetArrayNum() do local o = q.CompletedMissions[i]; if live(o) then have.m[(path(o):gsub("%.[^./]+$", ""))] = true end end
    local n = 0
    while #pendingDone > 0 and n < 2 do
        local line = table.remove(pendingDone, 1)
        queued[line] = nil
        local k, p = line:sub(1, 1), line:sub(2)
        if not have[k][p] then
            local t1 = os.clock()
            local o = load(p .. "." .. p:match("[^/]+$"))
            if os.clock() - t1 > 0.05 then log("PT|slow story load %.0f ms %s", (os.clock() - t1) * 1000, p) end
            if o then
                local arr = k == "o" and q.CompletedObjectives or q.CompletedMissions
                arr[arr:GetArrayNum() + 1] = o
                n = n + 1
                log("PT|story guest journal history +1 (%d waiting)", #pendingDone)
            end
        end
    end
end
local storyPeers, pendingScenes, lastSayAt = {}, {}, {}
RegisterLoadMapPreHook(function()
    storyPeers, lastQuest = {}, nil
    rows, rowsAt, sentDone, queue, lastCycle, fullDonePending = {}, -math.huge, {}, {}, os.clock(), true
    hostMask, hostDone, nextTaskReport = {}, { o = {}, m = {} }, {}
    pendingDone, queued, doneBatch = {}, {}, nil
    lastSay, lastSayAt, lastSeq, pendingScenes = nil, {}, {}, {}
    guestPlayingPath, lastGuestPlayAt, muteStopUntil, hudRefreshedFor = nil, -99, 0, {}
end)

local function syncPeers()
    local peers, joined = {}, false
    for _, pc in ipairs(net.guests()) do
        local key = common.identity(pc)
        if key then
            peers[key] = true
            if not storyPeers[key] then joined = true end
        end
    end
    storyPeers = peers
    if joined then
        lastQuest = nil
        queue = {}
        lastCycle = os.clock()
        rowsAt, sentDone, fullDonePending = -math.huge, {}, true
        -- The normal bounded sender will stream this history alongside the active quest state.
    end
    return next(peers) ~= nil
end
LoopInGameThreadWithDelay(250, function()
    if PROG and M.enabled and safety.active() and safety.guest() then try("done", doneStep) end
end)

net.on("g.story.quest", function(_, data)
    if not M.enabled or not safety.guest() then return end
    try("quest", applyQuest, data)
end)

net.on("g.story.say", function(_, data)
    if not M.enabled or not safety.guest() then return end
    try("say", function()
        local d = dialogue()
        if not d then return end
        if data == "STOP" then
            guestPlayingPath = nil
            applying = true
            if live(d.CurrentlyPlayingSequence) then
                pcall(d.StopCurrentSequence, d)
                log("PT|story guest dialogue stopped/skipped with host")
            end
            pcall(d["Cancel Playing Sequence Set"], d)
            pcall(d.ClearDialogueSequenceQueue, d)
            applying = false
            return
        end
        local p, pr = data:match("^([^\t]+)\t(%d+)$")
        local seq = p and load(p)
        if not seq then return end
        -- Compare by string asset path (UObject == UObject is false across UE4SS wrappers!)
        local cur = d.CurrentlyPlayingSequence
        if live(cur) and path(cur) == p then return end
        if lastSayAt[p] and os.clock() - lastSayAt[p] < 6 then return end
        lastSayAt[p] = os.clock()
        guestPlayingPath = p
        lastGuestPlayAt = os.clock()
        applying = true
        if live(cur) then pcall(d.StopCurrentSequence, d) end
        pcall(d.ClearDialogueSequenceQueue, d)
        d:PlaySequence(seq, tonumber(pr), nil)
        applying = false
        log("PT|story guest dialogue %s", p)
    end)
end)

-- A streamed actor can arrive after the host starts a scene, or have a
-- different generated name. Only play a matching asset on this map.
local function scenePlayer(name, assetPath)
    local candidate, matches
    matches = 0
    for _, actor in ipairs(FindAllOf("LevelSequenceActor") or {}) do
        if live(actor) and not actor:GetFullName():find("/Engine/Transient", 1, true) then
            local sequence = actor:GetSequence()
            local player = actor:GetSequencePlayer()
            if live(sequence) and live(player) and path(sequence) == assetPath then
                if actor:GetFName():ToString() == name then return player end
                candidate, matches = player, matches + 1
            end
        end
    end
    if matches == 1 then return candidate end
end

local function playPendingScenes()
    local now = os.clock()
    for key, scene in pairs(pendingScenes) do
        if now >= scene.expires then
            pendingScenes[key] = nil
        else
            local player = scenePlayer(scene.name, scene.asset)
            if player then
                if scene.op == "STOP" then
                    if player:IsPlaying() then pcall(player.Stop, player) end
                    log("PT|story guest cutscene STOP %s", scene.name)
                else
                    if not player:IsPlaying() then player:Play() end
                    local sec = (scene.sec or 0) + math.max(0, now - (scene.at or now))
                    if sec > 0.5 then
                        pcall(function() player:SetPlaybackPosition({ Time = sec, UpdateMethod = 0 }) end)
                    end
                    log("PT|story guest cutscene PLAY %s %.2fs", scene.name, sec)
                end
                pendingScenes[key] = nil
            end
        end
    end
end

net.on("g.story.cut", function(_, data)
    if not M.enabled or not safety.guest() then return end
    local op, name, assetPath, secStr = data:match("^(%u+)\t([^\t]+)\t([^\t]+)\t?(.*)$")
    if not op then
        op = "PLAY"
        name, assetPath = data:match("^([^\t]+)\t([^\t]+)$")
    end
    if not name or not assetPath then return end
    local key = name .. "\t" .. assetPath
    pendingScenes[key] = { op = op, name = name, asset = assetPath, sec = tonumber(secStr) or 0, at = os.clock(), expires = os.clock() + 8 }
    try("cut", playPendingScenes)
end)

LoopInGameThreadWithDelay(500, function()
    if not M.enabled or not safety.active() then return end
    try("dlghook", hookDialogue)
    if safety.guest() then
        if next(pendingScenes) then try("cut", playPendingScenes) end
        if PROG then try("report", reportTasks) end
        return
    end
    local ok, hasGuests = pcall(syncPeers)
    if not ok or not hasGuests then return end
    try("host", hostTick)
    try("cut", cutsceneTick)
    try("props", propsTick)
end)
LoopInGameThreadWithDelay(200, function()
    if not M.enabled or not safety.active() then return end
    try("dlghook", hookDialogue)
    if safety.guest() then
        -- Watchdog: silence any rogue local guide/tutorial VO that slipped past BP hooks (e.g. Oppy Route Planner guide!)
        pcall(function()
            local d = dialogue()
            local cur = d and d.CurrentlyPlayingSequence
            if live(cur) then
                local cp = path(cur)
                if cp ~= guestPlayingPath then
                    applying = true
                    muteStopUntil = os.clock() + 0.3
                    pcall(d.StopCurrentSequence, d)
                    pcall(d.ClearDialogueSequenceQueue, d)
                    applying = false
                end
            end
        end)
        return
    end
    try("say", dialogueTick)
end)

-- rescue.lua: send all of it again (host), report the guest's done tasks again (guest)
function M.resend() lastQuest, sentDone, queue, rowsAt, fullDonePending = nil, {}, {}, -math.huge, true end
function M.rereport() nextTaskReport = {} end

return M
