-- Car interior cosmetics (bobblehead, hanging ornament, ignition key) and antenna.
-- With CarSync v3 Dual-Physics Co-Simulation, all cosmetics stay simulating real PhysX naturally
-- on both Host and Client — ZERO kinematic pinning (which previously froze the simulating Chassis)
-- and ZERO 50 ms pose-streaming CPU overhead. The host periodically sends recovery frames for displaced bodies.
return function(ctx)
    local common, net = ctx.common, ctx.net
    local valid, same, vec, theCar, NONE = ctx.valid, ctx.same, ctx.vec, ctx.theCar, ctx.NONE

    local cosmeticBindings = {}
    local bobbleHooked, bobbleSentAt = false, 0

    local function findBobble(car)
        if not valid(car) then return nil end
        for _, part in ipairs(FindAllOf("BP_CarPart_Cosmetic_Bobble_Base_C") or {}) do
            if valid(part) and same(part:GetAttachParentActor(), car) then return part end
        end
    end

    local function ensureBobbleHook()
        if bobbleHooked then return end
        local ok = pcall(RegisterHook,
            "/Game/Gameplay/Inventory/Items/Car/Cosmetic/Bobble_Head/BP_CarPart_Cosmetic_Bobble_Base.BP_CarPart_Cosmetic_Bobble_Base_C:BndEvt__Highlight_K2Node_ComponentBoundEvent_0_OnHighlightInteract__DelegateSignature",
            function(self)
                pcall(function()
                    local mode = common.netMode()
                    if mode ~= "client" and mode ~= "listen" then return end
                    local part = self:get()
                    local car = theCar(mode == "listen")
                    if not (valid(part) and valid(car) and same(part:GetAttachParentActor(), car)) then return end
                    local t = os.clock()
                    if t - bobbleSentAt < 0.08 then return end
                    bobbleSentAt = t
                    if mode == "client" then
                        local a = math.random() * math.pi * 2
                        local z = (math.random() - 0.5) * 0.4
                        local s = math.sqrt(math.max(0, 1 - z * z))
                        local mag = 65.0
                        net.toHost("g.car.bobble", string.format("%.2f|%.2f|%.2f", math.cos(a) * s * mag, math.sin(a) * s * mag, z * mag))
                    elseif #net.guests() > 0 then
                        net.toGuests("g.car.bobble", "sfx")
                    end
                end)
            end)
        if ok then bobbleHooked = true end
    end

    net.on("g.car.bobble", function(pc, data)
        local mode = common.netMode()
        if mode == "listen" then
            local car = theCar(true)
            local pawn = valid(pc) and pc.Pawn
            if not (valid(car) and valid(pawn)) then return end
            local cp, pp = car:K2_GetActorLocation(), pawn:K2_GetActorLocation()
            local dx, dy, dz = cp.X - pp.X, cp.Y - pp.Y, cp.Z - pp.Z
            if not same(pawn:GetAttachParentActor(), car) and (dx * dx + dy * dy + dz * dz) > 550 * 550 then return end
            local part = findBobble(car)
            if not part then return end
            local ix, iy, iz = (data or ""):match("^([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)$")
            ix, iy, iz = tonumber(ix) or 45, tonumber(iy) or 45, tonumber(iz) or 0
            local clamp = function(v) return math.max(-80, math.min(80, v)) end
            pcall(function()
                if valid(part.BobbleTop) then
                    part.BobbleTop:AddImpulse(vec(clamp(ix), clamp(iy), clamp(iz)), NONE, false)
                end
                part:PlayHighSFX()
            end)
            for _, g in ipairs(net.guests()) do
                if g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.car.bobble", "sfx") end
            end
        elseif mode == "client" then
            local car = theCar(false)
            local part = findBobble(car)
            if part then
                pcall(function()
                    if valid(part.BobbleTop) then part.BobbleTop:AddImpulse(vec(45, 45, 0), NONE, false) end
                    part:PlayHighSFX()
                end)
            end
        end
    end)

    RegisterLoadMapPreHook(function() cosmeticBindings = {} end)

    -- The story upgrade has its own slot, still in front of the passenger.
    -- Match the cooked ARC slot displacement only on the installed mesh.
    local function cabin(car)
        for _,part in ipairs(FindAllOf("BP_CarPart_Cosmetic_Antenna_Base_C") or {}) do
            if valid(part) and same(part:GetAttachParentActor(),car) then
                local body=part.AntenaeDummyActor
                if valid(body) and valid(body.StaticMesh) and body.StaticMesh:GetFName():ToString()=="Cube" and body:IsVisible() then
                    body:SetVisibility(false,false)
                end
            end
        end
        for _,part in ipairs(FindAllOf("BP_Attach_GoldenGobbler_C") or {}) do
            if valid(part) and same(part:GetAttachParentActor(),car) then
                local mesh=part.MainMesh
                if valid(mesh) and valid(mesh.StaticMesh) and valid(mesh.AttachParent) then
                    local k=ctx.kml()
                    local t=k:MakeRelativeTransform(mesh:K2_GetComponentToWorld(),car:GetTransform())
                    local center=k:TransformLocation(t,mesh.StaticMesh:GetBounds().Origin)
                    if center.X>35 and center.X<60 and center.Y>40 and center.Y<60 then
                        local v=t.Translation
                        local w=k:TransformLocation(car:GetTransform(),vec(v.X-80,v.Y-40.25,v.Z+46))
                        mesh:K2_SetWorldLocation(w,false,{},true)
                    end
                end
            end
        end
    end

    -- SetConstrainedComponents captures the *current* body frame. Binding a
    -- fallen head or pinning a hanging mesh's origin to the pivot gives it a
    -- permanent wrong rest pose. Recover using the host's pivot-relative frame.
    local anchors = {}
    RegisterLoadMapPreHook(function() anchors = {} end)
    net.on("g.car.anchor", function(_,data)
        if common.netMode() ~= "client" then return end
        local token,id,values = data:match("^([^|]+)|([^|]+)|(.+)$")
        if not token or token ~= net.worldToken() or #id > 128 then return end
        local v = {}
        for n in values:gmatch("[^,]+") do
            local x = tonumber(n)
            if not x or math.abs(x)>360 then return end
            v[#v+1]=x
        end
        if #v == 6 then anchors[id] = v end
    end)
    local function syncBody(part,car,entry,host)
        local joint,body = part[entry[2]],part[entry[3]]
        if not (valid(joint) and valid(body)) then return end
        local key = common.identity(part)
        if not key then return end
        -- The antenna is a skeletal body constrained by bone, not an ornament pivot.
        if entry[4] then
            if host or cosmeticBindings[key] == common.identity(car) then return end
            joint:SetConstrainedComponents(body,FName(entry[4]),car.Chassis,NONE)
            if not body:IsSimulatingPhysics(NONE) then body:SetSimulatePhysics(true) end
            cosmeticBindings[key] = common.identity(car)
            return
        end
        local id = part:GetClass():GetFName():ToString()
        local k = ctx.kml()
        local pivot = joint:K2_GetComponentToWorld()
        local offset = k:InverseTransformLocation(pivot, body:K2_GetComponentLocation())
        local distance = offset.X^2 + offset.Y^2 + offset.Z^2
        if host then
            if distance < 25^2 and os.clock() >= (cosmeticBindings[key] or 0) then
                local rot = k:InverseTransformRotation(pivot,body:K2_GetComponentRotation())
                net.toGuests("g.car.anchor",string.format("%s|%s|%.2f,%.2f,%.2f,%.2f,%.2f,%.2f",
                    net.worldToken(),id,offset.X,offset.Y,offset.Z,rot.Pitch,rot.Yaw,rot.Roll))
                cosmeticBindings[key]=os.clock()+3
            end
            return
        end
        local carId = common.identity(car)
        local repair = joint:IsBroken() or not body:IsSimulatingPhysics(NONE) or distance > 25^2
        if not repair and cosmeticBindings[key] == carId then return end
        local v = anchors[id]
        if repair and not v then return end
        if repair then
            local pos = k:TransformLocation(pivot,vec(v[1],v[2],v[3]))
            local rot = k:TransformRotation(pivot,{Pitch=v[4],Yaw=v[5],Roll=v[6]})
            body:K2_SetWorldLocationAndRotation(pos,rot,false,{},true)
        end
        if not body:IsSimulatingPhysics(NONE) then body:SetSimulatePhysics(true) end
        if not body:IsSimulatingPhysics(NONE) then return end
        joint:SetConstrainedComponents(body,NONE,car.Chassis,NONE)
        if repair then
            body:SetPhysicsLinearVelocity(car.Chassis:GetPhysicsLinearVelocityAtPoint(body:K2_GetComponentLocation(),NONE),false,NONE)
            body:SetPhysicsAngularVelocityInDegrees(car.Chassis:GetPhysicsAngularVelocityInDegrees(NONE),false,NONE)
        end
        body:WakeRigidBody(NONE)
        cosmeticBindings[key] = carId
    end

    -- Bind cosmetic constraints to Chassis on the client (snapping fallen hanging mirror ornaments back to the mirror first!)
    local cabinScanAt = 0
    LoopInGameThreadWithDelay(250, function()
        local mode = common.netMode()
        if mode ~= "client" and mode ~= "listen" then return end
        ensureBobbleHook()
        local car = theCar(mode=="listen")
        if not car or not valid(car.Chassis) then return end
        local nowT = os.clock()
        if nowT - cabinScanAt >= 1.0 then
            cabinScanAt = nowT
            cabin(car)
        end
        if mode == "listen" and #net.guests() == 0 then return end
        for _, entry in ipairs({
            { "BP_CarPart_Cosmetic_Bobble_Base_C", "PhysicsConstraint", "BobbleTop" },
            { "BP_CarPart_Hanging_Base_C", "PhysicsConstraint_Tree", "HangingMesh" },
            { "BP_CarPart_Cosmetic_Antenna_Base_C", "PhysicsConstraint_Antenae", "AntenaeDummyActor", "Chassis" },
        }) do
            for _, part in ipairs(FindAllOf(entry[1]) or {}) do
                if valid(part) and same(part:GetAttachParentActor(), car) then
                    local ok,err = pcall(syncBody,part,car,entry,mode=="listen")
                    if not ok and not cosmeticBindings.warned then
                        cosmeticBindings.warned=true
                        common.log("PT|cosmetic binding failed %s",tostring(err))
                    end
                end
            end
        end
    end)

    return {
        render = function() end,
        carryBefore = function() return {} end,
        carryAfter = function() end,
        restorePhysics = function() end,
    }
end
