-- Run from the repository root with Lua 5.4. Simulate independent game VMs.
local now,drain=0,0
local function noop() end
local function obj(fields)
    fields.IsValid=function() return true end
    fields.HasAnyInternalFlags=function() return false end
    return fields
end
local car=obj{GetClass=function() return {GetFName=function() return {ToString=function() return "BP_PlayerCarNew_C" end} end} end}
local function player(id)
    local pc=obj{GetAddress=function() return id end,seated=true}
    pc.Pawn=obj{GetAttachParentActor=function() if pc.seated then return car end end}
    return pc
end
local peers={player(1),player(2),player(3)}
local sessions={}
local function session(id)
    local s={tick={},msg={},active=id==0}
    sessions[id]=s
    local hp=obj{Current=50,Maximum=100,Adjust=function(self,_,add) self.Current=self.Current+add end}
    s.hp=hp
    local cm=obj{["Drain All Batteries"]=function(_,cost) drain=drain+cost end}
    local ability=obj{TUNE_TetherHealthPerSecond=10,TUNE_BatteryHealthScale=.4,
        GetClass=function() return {GetFullName=function() return "/Game/Gameplay/Abilities/AP_Tether_Basic.AP_Tether_Basic_C" end} end,
        IsActive=function() return s.active end}
    local net={target=noop,on=function(k,f) s.msg[k]=f end,guests=function() return peers end,
        toGuest=function(pc,k,data) sessions[pc:GetAddress()].msg[k](nil,data) end,
        toHost=function(k,data) sessions[0].msg[k](peers[id],data) end}
    net.toGuests=function(k,data) for _,pc in ipairs(peers) do net.toGuest(pc,k,data) end end
    local deps={net=net,overlay={},common={log=noop,onKey=noop,netMode=function() return id==0 and "listen" or "client" end},
        UEHelpers={GetPlayerController=function() return peers[id] end},safety={active=function() return true end}}
    local env=setmetatable({require=function(k) return deps[k] end,os={clock=function() return now end,getenv=noop},
        EInternalObjectFlags={},RegisterLoadMapPreHook=function(f) s.reset=f end,
        LoopInGameThreadWithDelay=function(ms,f) s.tick[ms]=f end,
        FindAllOf=function() return {ability} end,
        FindFirstOf=function(name) return name=="BP_CarManager_C" and cm or obj{PlayerHealth=hp} end,
        StaticFindObject=function() return {Conv_TuningFloatToFloat=function(_,v) return v end} end},{__index=_G})
    assert(loadfile("mod/PacificTogether/Scripts/player/heal.lua","t",env))()
    return s
end
local host,a,b,c=session(0),session(1),session(2),session(3)
peers[3].seated=false
b.hp.Current=98
now=.5
host.tick[500]()
for _,v in ipairs({a,b,c}) do v.tick[100]() end
assert(a.hp.Current==55 and b.hp.Current==100 and c.hp.Current==50)
now=1
host.active=false
host.tick[500]()
for _,v in ipairs({a,b,c}) do v.tick[100]() end
assert(a.hp.Current==55 and math.abs(drain-2.8)<.001)
host.msg["g.doc.hp"](peers[3],"50")
assert(math.abs(drain-2.8)<.001)
now=1.5
host.active,a.active=true,true
host.tick[500]()
a.tick[100]()
assert(a.hp.Current==55)
a.reset()
a.active=false
now=2
a.tick[100]()
assert(a.hp.Current==55)
print("ARC Doc checks passed")
