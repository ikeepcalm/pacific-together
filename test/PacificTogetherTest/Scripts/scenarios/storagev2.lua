-- Two-peer co-op integration scenario for StorageSync v2 (slot-delta concurrent merge, open-menu safety,
-- universal station container discovery) and zone-gate crossing safeguard hooks.
return function(T)
    local UEHelpers = require("UEHelpers")
    local L = require("scenarios.sessionlib")(T)
    local function storage() return package.loaded.storage end
    local function loot() return package.loaded.loot end
    local function garageContainer()
        local im = FindFirstOf("BP_InventoryManager_C")
        return im and im:IsValid() and im.Inventory_Garage or nil
    end

    local steps = {}
    local function add(s) steps[#steps + 1] = s end

    add(T.onMap("RB_MainMenu", 90))
    if T.ROLE == "host" then
        add({ wait = 5 })
        for _, s in ipairs(T.loadFixture("garage")) do add(s) end
        add(L.waitGuestConnected())
        add(L.waitGuestActive())
        add({ check = "host_storagev2_owns_garage", timeout = 20, cond = function()
            local st = storage()
            return st and st.enabled and st.owns("I:Inventory_Garage")
        end })
        -- Host drops a test item in slot 0.0.0 of Inventory_Garage and waits for Guest's concurrent slot 2.0.0 item
        add({ run = function()
            local c = garageContainer()
            local ids = require("ids")
            local lib = StaticFindObject("/Script/PenDriverInventory.Default__InventoryBlueprintLibrary")
            local arch = ids.archetype("/Game/Gameplay/Inventory/Items/Resources/IA_Resource_ScrapMetal")
            if c and lib:IsValid() and arch then
                local inst = lib:CreateItemInstance(UEHelpers.GetWorld(), arch, 0)
                if inst and inst:IsValid() then c.Layout:EmplaceSlot(c, inst, { X = 0, Y = 0 }, false, false) end
            end
        end })
        add({ check = "host_receives_guest_delta", timeout = 25, cond = function()
            local c = garageContainer()
            local ids = require("ids")
            if not c then return false end
            local lay = ids.layout(c) or ""
            return lay:find("0%.0%.0=", 1) ~= nil and lay:find("2%.0%.0=", 1) ~= nil
        end })
    else
        add(L.waitConnected("RB_Garage"))
        add(L.waitGuestActive())
        add({ check = "client_storagev2_owns_garage", timeout = 20, cond = function()
            local st = storage()
            return st and st.enabled and st.owns("I:Inventory_Garage")
        end })
        -- Guest adds its own item in slot 2.0.0 concurrently while verifying Host's 0.0.0 arrives intact
        add({ run = function()
            local c = garageContainer()
            local ids = require("ids")
            local lib = StaticFindObject("/Script/PenDriverInventory.Default__InventoryBlueprintLibrary")
            local arch = ids.archetype("/Game/Gameplay/Inventory/Items/Resources/IA_Resource_Plastic")
            if c and lib:IsValid() and arch then
                local inst = lib:CreateItemInstance(UEHelpers.GetWorld(), arch, 0)
                if inst and inst:IsValid() then c.Layout:EmplaceSlot(c, inst, { X = 2, Y = 0 }, false, false) end
            end
        end })
        add({ check = "client_converged_both_slots", timeout = 25, cond = function()
            local c = garageContainer()
            local ids = require("ids")
            if not c then return false end
            local lay = ids.layout(c) or ""
            return lay:find("0%.0%.0=", 1) ~= nil and lay:find("2%.0%.0=", 1) ~= nil
        end })
    end
    return steps
end
