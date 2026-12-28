-- Verify story delivery without a game connection: late join, retry, and mission matching.
local function noop() end
local function array(items)
    items.GetArrayNum = function(self) return #self end
    return items
end
local function asset(name)
    return {
        IsValid = function() return true end,
        HasAnyInternalFlags = function() return false end,
        GetFullName = function() return "Object " .. name end,
    }
end

local now, guest = 1, false
local loops, handlers, messages, peers, assets, mapHooks = {}, {}, {}, {}, {}, {}
os.clock = function() return now end
EInternalObjectFlags = { PendingKill = 1 }
LoopInGameThreadWithDelay = function(ms, fn) loops[ms] = fn end
RegisterLoadMapPreHook = function(fn) mapHooks[#mapHooks + 1] = fn end
RegisterLoadMapPostHook = noop
RegisterHook = noop
FindAllOf = function() return {} end
StaticFindObject = function(path) return assets[path] end
package.loaded.common = { log = noop, identity = function(peer) return peer end }
package.loaded.safety = { guest = function() return guest end, active = function() return true end }
package.loaded.overlay = { post = noop }
local function send(kind, data)
    messages[#messages + 1] = { kind, data }
    return true
end
package.loaded.net = {
    on = function(kind, fn) handlers[kind] = fn end,
    guests = function() return peers end,
    toGuests = send,
    toHost = send,
}
local objPath, missionPath = "/Game/Test/O.O", "/Game/Test/M.M"
local objective, mission = asset(objPath), asset(missionPath)
local task = asset("/Game/Test/T.T")
task.GetClass = function()
    return { GetFName = function()
        return { ToString = function() return "BPMT_HasItem_HandSlot_C" end }
    end }
end
local state = { bCompleted = true }
local active = asset("/Game/Test/S.S")
active.Data, active.Tasks, active.TaskStates = mission, array({task}), array({state})
local quests = asset("/Game/Test/Q.Q")
quests.ActiveObjectives = array({{ Objective = objective, ActiveMissionState = active }})
quests.CompletedObjectives = array({asset("/Game/Test/Prior.Prior")})
quests.CompletedMissions = array({})
assets[objPath], assets[missionPath] = objective, mission
local managerReady = true
FindFirstOf = function(class) return managerReady and class == "BP_QuestManager_C" and quests or nil end
dofile("mod/PacificTogether/Scripts/world/story.lua")

local function tick()
    messages = {}
    loops[500]()
end
local function sent(kind)
    for _, packet in ipairs(messages) do if packet[1] == kind then return packet[2] end end
end

peers = {"first"}
tick()
assert(sent("g.story.quest") and sent("g.story.done"), "first guest gets story and history")
peers = {"first", "late"}
now = 2
tick()
assert(sent("g.story.quest") and sent("g.story.done"), "late guest gets story and history immediately")

managerReady = false
now = 7
tick()
assert(not sent("g.story.quest"), "missing manager must not publish an empty quest list")
managerReady = true

local completions = 0
active.ForceCompleteTask = function(_, reported)
    assert(reported == task)
    state.bCompleted = true
    completions = completions + 1
end
state.bCompleted = false
local report = objPath .. "\t" .. missionPath .. "\t"
handlers["g.story.task"](nil, report .. "2")
handlers["g.story.task"](nil, report .. "1")
handlers["g.story.task"](nil, report .. "1")
assert(completions == 1, "host ignores out-of-bounds indices and repeated completion")

now = 2
guest = true
local quest = "o\t" .. objPath .. "\t" .. missionPath .. "\t"
handlers["g.story.quest"](nil, quest .. "0")
tick()
assert(sent("g.story.task"), "guest sends completion")
state.bCompleted = false -- The local action ended before the host received it.
now = 3
tick()
assert(not sent("g.story.task"), "retry is paced")
now = 4
tick()
assert(sent("g.story.task"), "unacknowledged completion is retried")
handlers["g.story.quest"](nil, quest .. "1")
now = 6
tick()
assert(not sent("g.story.task"), "host task mask acknowledges completion")
active.Data = asset("/Game/Test/New.New")
now = 9
tick()
assert(not sent("g.story.task"), "stale task mask is not used for a different mission")
local wantedSequence = asset("/Game/Test/Scene.Scene")
local wrongSequence = asset("/Game/Test/Other.Other")
local playCount = 0
local function sceneActor(name, sequence, play)
    local actor, player = asset("/Game/Test/Map.Map:PersistentLevel." .. name), asset("/Game/Test/Player.Player")
    actor.GetFName = function() return { ToString = function() return name end } end
    actor.GetSequence = function() return sequence end
    actor.GetSequencePlayer = function() return player end
    player.IsPlaying = function() return false end
    player.Play = play
    return actor
end
local sameName = sceneActor("Opening", wrongSequence, function() error("wrong cutscene") end)
local streamed = sceneActor("Opening_2", wantedSequence, function() playCount = playCount + 1 end)
local actors = {sameName}
FindAllOf = function() return actors end
handlers["g.story.cut"](nil, "Opening\t/Game/Test/Scene.Scene")
assert(playCount == 0, "matching the name alone does not play a scene")
actors[2] = streamed
tick()
assert(playCount == 1, "streamed actor plays with a different name and the right sequence")
actors[2] = nil
handlers["g.story.cut"](nil, "Opening\t/Game/Test/Scene.Scene")
for _, callback in ipairs(mapHooks) do callback() end
actors[2] = streamed
tick()
assert(playCount == 1, "scene retries are discarded on map change")
print("Story synchronization checks passed")

local map, epoch = "Intro", "world-a"
local script = asset("/Game/Test/Intro.Intro:PersistentLevel.Intro")
script.CanSkip = false
local skipped = 0
script.InpActEvt_Interact_K2Node_InputActionEvent_0 = function(self)
    skipped = skipped + 1
    self.CanSkip = false
end
FindAllOf = function() return {script} end
RegisterConsoleCommandHandler = noop
FName = function(key) return key end
package.loaded.common.onKey = noop
package.loaded.UEHelpers = {
    GetWorld = function()
        local w = asset("/Game/Test/" .. map)
        w.GetFName = function() return { ToString = function() return map end } end
        return w
    end,
}
package.loaded.net.worldToken = function() return epoch end
package.loaded.net.share = package.loaded.net.on
dofile("mod/PacificTogether/Scripts/world/cutscene.lua")
handlers["g.cut.skip"](nil, epoch .. "|" .. map)
assert(skipped == 0, "skip waits until the intro is ready")
script.CanSkip = true
loops[200]()
assert(skipped == 1, "skip applies on the next ready tick")
handlers["g.cut.skip"](nil, epoch .. "|" .. map)
map, epoch = "Garage", "world-b"
script.CanSkip = true
loops[200]()
assert(skipped == 1, "an old intro skip cannot affect the next map")
print("Prologue skip checks passed")

local function actor(cls, id)
    local a = asset(cls)
    a.GetAddress = function() return id end
    a.GetClass = function() return { GetFName = function()
        return { ToString = function() return cls end }
    end } end
    return a
end
local car = actor("BP_PlayerCar_Intro_C", 10)
local function controller(id)
    local pc = actor("Controller", id)
    local p = actor("PDP_MainCharacter_C", id + 20)
    p.GetAttachParentActor = function() return car end
    p.RootComponent = { RelativeLocation = { X=51, Y=-45.8 } }
    p.K2_SetActorRelativeLocation = function(_, v) p.RootComponent.RelativeLocation = v end
    pc.Pawn = p
    pc.GetViewTarget = function() return car end
    return pc
end
local driver, front, right, left = controller(1), controller(2), controller(3), controller(4)
local seats = {}
package.loaded.net.toGuest = function(pc, kind, data)
    assert(kind == "g.cut.seat")
    seats[pc] = data
end
package.loaded.UEHelpers.GetPlayerController = function() return driver end
guest, peers = false, {front, right, left}
loops[100]()
assert(not next(seats), "no forced seating outside the opening")
map = "Narrative_Forest_OlympicOpening_Sentry_01"
loops[100]()
assert(seats[front] == "1" and seats[right] == "2" and seats[left] == "3")
assert(driver.Pawn.RootComponent.RelativeLocation.Y < 0 and front.Pawn.RootComponent.RelativeLocation.Y > 0)
local replacement = controller(5)
peers = {left, replacement, right}
loops[100]()
assert(seats[replacement] == "1" and seats[left] == "3" and seats[right] == "2")
guest = true
package.loaded.UEHelpers.GetPlayerController = function() return left end
car.TempSocket_Seat = asset("seat")
car.TempSocket_Seat.RelativeLocation = {X=26.63,Y=-45.8,Z=-15.6}
car.TempSocket_Seat.K2_SetRelativeLocation = function(self, v) self.RelativeLocation = v end
handlers["g.cut.seat"](nil, seats[left])
loops[100]()
local anchor = car.TempSocket_Seat.RelativeLocation
assert(anchor.X < 0 and anchor.Y < 0 and left.Pawn.RootComponent.RelativeLocation.X < 0)
print("Prologue seat checks passed")
