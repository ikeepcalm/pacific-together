-- Guest lid packets must not bypass the host lock or affect another map.
local function noop() end
local callbacks={}
local function present(x) return x~=nil end
StaticFindObject=function(x) return x end
LoopInGameThreadWithDelay=noop
RegisterHook=noop
RegisterLoadMapPreHook=noop
RegisterLoadMapPostHook=noop
for _,name in ipairs({"UEHelpers","overlay","itemmotion"}) do package.loaded[name]={} end
package.loaded.replica={new=noop}
package.loaded.common={log=noop,netMode=function()return "listen" end,resolve=present}
package.loaded.ids={alive=present}
package.loaded.net={on=function(k,f)callbacks[k]=f end,worldToken=function()return "garage" end,peerSupports=present}
local loot=dofile("mod/PacificTogether/Scripts/inventory/loot.lua")
local open=assert(callbacks["g.loot.lid"])
local ents
for i=1,20 do
    local name,t=debug.getupvalue(open,i)
    if name=="ents" then ents=t;break end
end
local hits,strength=0,3
local lid={IsA=function()return true end,OpenTrunkTimeline={PlayFromStart=function()hits=hits+1 end},
    BP_LockedComponent={GetLockStrength=function(_,out)out.Strength=strength end},
    SetHighlightOpened=noop,UpdateTrunkState=noop}
ents.P3={kind="P",actor=lid,lease="ok",wreckAt=100}
open({},"garage|P3")
assert(hits==0)
strength=0
open({},"old|P3")
open({},"garage|P4")
assert(hits==0)
open({},"garage|P3")
open({},"garage|P3")
assert(hits==1 and lid.AnimStateOpened and not ents.P3.wreckAt)
print("Trunk checks passed")
