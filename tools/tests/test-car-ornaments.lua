-- Run from repo root. Exercise the actual repair loop without UE.
local mode, tick, receive, packet = "listen"
local parts, car = {}, {Chassis={
    GetPhysicsLinearVelocityAtPoint=function() return 55 end,
    GetPhysicsAngularVelocityInDegrees=function() return 10 end,
}}
function RegisterHook() end
function RegisterLoadMapPreHook() end
function LoopInGameThreadWithDelay(_,fn) tick=fn end
function FindAllOf(cls) return parts[cls] end
local function vec(x,y,z) return {X=x,Y=y,Z=z} end
local k = {
    InverseTransformLocation=function(_,p,v) return vec(v.X-p,v.Y,v.Z) end,
    TransformLocation=function(_,p,v) return vec(v.X+p,v.Y,v.Z) end,
    InverseTransformRotation=function(_,p,r) return r end,
    TransformRotation=function(_,p,r) return r end,
}
local function setup(cls,j,b)
    local joint = {calls=0,pivot=100}
    function joint:K2_GetComponentToWorld() return self.pivot end
    function joint:IsBroken() return self.broken end
    function joint:SetConstrainedComponents(body,_,target)
        assert(body.active and target==car.Chassis)
        self.calls,self.broken=self.calls+1,false
    end
    local body={pos=vec(102,0,-6),active=true}
    function body:K2_GetComponentLocation() return self.pos end
    function body:K2_GetComponentRotation() return {Pitch=1,Yaw=2,Roll=3} end
    function body:IsSimulatingPhysics() return self.active end
    function body:SetSimulatePhysics(v) self.active=v end
    function body:K2_SetWorldLocationAndRotation(pos,r) assert(r.Yaw==2); self.pos=pos end
    function body:SetPhysicsLinearVelocity(v) assert(v==55) end
    function body:SetPhysicsAngularVelocityInDegrees(v) assert(v==10) end
    function body:WakeRigidBody() self.awake=true end
    parts[cls]={{[j]=joint,[b]=body,GetAttachParentActor=function() return car end,
        GetClass=function() return {GetFName=function() return {ToString=function() return cls end} end} end}}
    return joint,body
end
dofile("mod/PacificTogether/Scripts/vehicle/car_cosmetics.lua")({
    common={identity=function(v) return v end, netMode=function() return mode end, log=error},
    net={on=function(name,fn) if name=="g.car.anchor" then receive=fn end end,
        worldToken=function() return "test" end, guests=function() return {1} end,
        toGuests=function(_,data) packet=data end},
    valid=function(v) return v~=nil end, same=rawequal,vec=vec,
    kml=function() return k end, theCar=function() return car end,
})
local function check(...)
    parts={}
    local j,b=setup(...)
    mode="listen"; tick()
    mode="client"; j.pivot=300; b.active=false
    receive(nil,packet:gsub("test","old"))
    tick(); assert(j.calls==0)
    receive(nil,packet); tick()
    assert(j.calls==1 and b.awake and b.pos.X==302 and b.pos.Z==-6)
    b.pos.Z=-9; tick(); assert(j.calls==1 and b.pos.Z==-9)
    j.broken=true; tick(); assert(j.calls==2 and b.pos.Z==-6)
    b.pos.Z=-100; tick(); assert(j.calls==3 and b.pos.Z==-6)
end
check("BP_CarPart_Cosmetic_Bobble_Base_C","PhysicsConstraint","BobbleTop")
check("BP_CarPart_Hanging_Base_C","PhysicsConstraint_Tree","HangingMesh")
print("Ornament recovery checks passed")
