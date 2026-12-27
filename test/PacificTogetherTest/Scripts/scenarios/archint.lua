-- Native ARC interaction while a guest carries a stable anchor.
return function(T)
    local L = require("scenarios.sessionlib")(T)
    local ANCHOR = "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/IA_Resource_Anchor_Stable_L.IA_Resource_Anchor_Stable_L"
    local got = {}
    local function g(kind)
        while true do
            local k, d = PTNative_MsgPoll("t.")
            if not k then break end
            got[k] = d
        end
        return got[kind]
    end

    if T.ROLE=="host" then
        local steps=T.loadFixture("garage")
        steps[#steps+1]={check="guest_ready",timeout=240,cond=function() return L.guestChar()~=nil end}
        steps[#steps+1]={check="anchor_ack",timeout=100,cond=function() return g("t.ok")~=nil end}
        return steps
    end
    return {
        T.onMap("RB_MainMenu",90),
        {check="guest_garage",timeout=340,cond=function() return T.netMode()=="client" and T.map()=="RB_Garage" and T.cls(T.myPawn())==T.CHAR end},
        {wait=15},
        { run = function()
            T.first("BP_Carpart_Internal_Gobbler_C").Highlight:SetActive(false,false)
            local m = T.first("BP_InventoryManager_C")
            if not StaticFindObject(ANCHOR):IsValid() then LoadAsset(ANCHOR) end
            m.Inventory_PlayerHand:GetSlot(0):RemoveAllItems({})
            m:GiveItemToPlayer(StaticFindObject(ANCHOR))
            for i = 0, m.Inventory_Player:GetNumSlots() - 1 do
                local s = m.Inventory_Player:GetSlot(i)
                if s:GetNumItems() > 0 and s:GetCurrentArchetype():GetFName():ToString() == "IA_Resource_Anchor_Stable_L" then
                    s:TransferStackIntoContainer(m.Inventory_PlayerHand, {}); break
                end
            end
        end },
        {wait=3},
        {check="guest_anchor_prompt",timeout=8,cond=function()
            local arc=T.first("BP_Carpart_Internal_Gobbler_C")
            if not arc then return false end
            local hand={}
            T.myPawn():GetActiveHandItem(false,hand)
            local h=hand["Hand Item"]
            local active=arc.Highlight:IsActive()
            local allow=arc:K2_ShouldHighlight(arc.Highlight)
            T.log("PT|info ARC hand=%s highlight=%s allowed=%s gobbling=%s",T.cls(h),tostring(active),tostring(allow),tostring(arc.Gobbling))
            return h and h:IsValid() and active and allow
        end},
        {run=function() PTNative_MsgToHost(T.localPC():GetAddress(),"t.ok","1") end},
        {wait=2}
    }
end
