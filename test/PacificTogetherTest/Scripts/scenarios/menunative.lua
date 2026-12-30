return function(T)
    local menu
    -- the menu lists only games of its own version
    local common=dofile("ue4ss/Mods/PacificTogether/Scripts/core/common.lua")
    local entry = {
        check="multiplayer_below_play",timeout=30,cond=function()
            menu=T.first("UMG_MainMenu_C")
            if not (menu and menu.Start:IsValid()) then return false end
            local parent=menu.Start:GetParent()
            local at=parent:GetChildIndex(menu.Start)
            local next=parent:GetChildAt(at+1)
            return next:IsValid() and next:GetClass():GetFName():ToString()=="UMG_MainMenuButton_C"
                and next.ButtonText:GetText():ToString() ~= ""
        end
    }
    local function screenVisible()
        local screen=T.first("WBP_Multiplayer_C")
        return screen and screen:IsVisible() and screen:IsInViewport()
    end
    local mode=os.getenv("PT_MUTATE")
    if mode == "pair" or mode == "ip" or mode == "laninterface" then
        if T.ROLE == "client" then
            local addr=os.getenv("PT_HOST")
            return {
                T.onMap("RB_MainMenu",90),entry,
                {run=function() T.console("pt_menu_test_open") end},
                {check="find_host_in_lan_menu",timeout=100,cond=function()
                    local found, visible=false,0
                    for _, x in ipairs(FindAllOf("WBP_LobbyRow_C") or {}) do
                        if x:IsValid() and x:IsVisible() and x.PTJoinSlot:GetChildAt(0):IsVisible() then
                            visible=visible+1
                            local label=x.PTLanRowTxt:GetText():ToString()
                            if mode == "laninterface" then
                                local target=label:match("(%d+%.%d+%.%d+%.%d+:%d+)$")
                                found=target and not target:match("^127%.")
                            elseif label:find(addr,1,true) then found=true end
                        end
                    end
                    return found and visible==1
                end},
                {run=function() T.console("Shot showui") end},
                {run=function() T.console(mode=="ip" and "pt_menu_test_ip" or "pt_menu_test_join") end},
                {check=mode=="ip" and "joined_via_ip_menu" or "joined_via_lan_menu",timeout=70,cond=function()
                    return T.netMode()=="client" and T.map()=="RB_Garage"
                end},
            }
        end
        local L=require("scenarios.sessionlib")(T)
        return {
            T.onMap("RB_MainMenu",90),entry,
            {run=function() T.console("Shot showui") end},
            {run=function() T.console("pt_menu_test_open") end},
            {check="multiplayer_screen_visible",timeout=10,cond=screenVisible},
            {run=function() T.console("Shot showui") end},
            {run=function() T.console("pt_menu_test_host") end},
            {check="native_save_picker",timeout=10,cond=function()
                local picker=T.first("UMG_SaveLoad_Menu_C")
                return picker~=nil and picker:IsInViewport()
            end},
            {run=function() T.saveMgr():UserLoadGame(1,1,0) end},
            {check="loaded_save_as_host",timeout=100,cond=function() return T.netMode()=="listen" end},
            {check="guest_possessed",timeout=90,cond=function() return L.guestChar()~=nil end},
        }
    end
    return {
        T.onMap("RB_MainMenu",90),entry,
        {run=function() T.console("Shot showui"); T.console("pt_menu_test_open") end},
        {check="multiplayer_screen_visible",timeout=10,cond=screenVisible},
        {wait=1},
        {run=function() T.console("Shot showui") end},
        {check="lan_row_in_booklet",timeout=10,cond=function()
            PTNative_LanAdvertise(string.format("0123456789abcdef|16771|%s|%s|1|3|Test garage",common.PROTOCOL_VERSION,common.MOD_VERSION))
            for _, row in ipairs(FindAllOf("WBP_LobbyRow_C") or {}) do
                if row:IsValid() and row:IsVisible() and row.PTJoinSlot:GetChildAt(0):IsVisible()
                    and row.PTLanRowTxt:GetText():ToString():find("Test garage",1,true) then
                    return row.PTNumber:GetText():ToString()=="01"
                end
            end
        end},
        {run=function() T.console("Shot showui"); PTNative_LanAdvertise("") end},
        {run=function() T.first("WBP_Multiplayer_C").PTLobbyName:SetText(FText("Olympic | Garage")) end},
        {wait=1},
        {run=function() T.console("pt_menu_test_host") end},
        {check="native_save_picker",timeout=10,cond=function()
            local picker=T.first("UMG_SaveLoad_Menu_C")
            return picker~=nil and picker:IsInViewport()
        end},
        {run=function()
            local picker=T.first("UMG_SaveLoad_Menu_C")
            picker:RemoveFromParent()
            T.saveMgr():OnDialogClosed(true,-1)
        end},
        {check="cancel_save_returns_to_multiplayer",timeout=10,cond=screenVisible},
        {check="lobby_name_survives_picker",timeout=5,cond=function()
            return T.first("WBP_Multiplayer_C").PTLobbyName:GetText():ToString()=="Olympic   Garage"
        end},
        {run=function()
            assert(PTNative_LanAdvertise("16771|11|0.9.7|1|3|Test garage"))
            assert(PTNative_LanSearch())
        end},
        {check="lan_discovery_source_and_payload",timeout=5,cond=function()
            PTNative_LanAdvertise("16771|11|0.9.7|1|3|Test garage")
            local addr,info=PTNative_LanPoll()
            return addr~=nil and info=="16771|11|0.9.7|1|3|Test garage"
        end},
        {run=function() PTNative_LanSearch(false); PTNative_LanAdvertise("") end},
    }
end
