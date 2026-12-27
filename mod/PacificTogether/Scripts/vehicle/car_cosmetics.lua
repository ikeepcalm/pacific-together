-- Car interior cosmetics (bobblehead, hanging ornament, ignition key) and antenna.
-- With CarSync v3 Dual-Physics Co-Simulation, all cosmetics stay simulating real PhysX naturally
-- on both Host and Client — ZERO kinematic pinning (which previously froze the simulating Chassis)
-- and ZERO 50 ms pose-streaming CPU overhead. Only interactive bobblehead taps are synced.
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

    -- Bind cosmetic constraints to Chassis on the client and keep them physical.
    LoopInGameThreadWithDelay(1000, function()
        local mode = common.netMode()
        if mode ~= "client" and mode ~= "listen" then return end
        ensureBobbleHook()
        local car = theCar(mode=="listen")
        if not car or not valid(car.Chassis) then return end
        cabin(car)
        if mode ~= "client" then return end
        for _, entry in ipairs({
            { "BP_CarPart_Cosmetic_Bobble_Base_C", "PhysicsConstraint", "BobbleTop" },
            { "BP_CarPart_Hanging_Base_C", "PhysicsConstraint_Tree", "HangingMesh" },
            { "BP_CarPart_Cosmetic_Antenna_Base_C", "PhysicsConstraint_Antenae", "AntenaeDummyActor", "Chassis" },
        }) do
            for _, part in ipairs(FindAllOf(entry[1]) or {}) do
                if valid(part) and same(part:GetAttachParentActor(), car) then
                    local key = common.identity(part)
                    if key and cosmeticBindings[key] ~= common.identity(car) then
                        local constraint, body = part[entry[2]], part[entry[3]]
                        if valid(constraint) and valid(body) then
                            pcall(function()
                                constraint:SetConstrainedComponents(body, entry[4] and FName(entry[4]) or NONE, car.Chassis, NONE)
                                if not body:IsSimulatingPhysics(NONE) then body:SetSimulatePhysics(true) end
                            end)
                            cosmeticBindings[key] = common.identity(car)
                        end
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
