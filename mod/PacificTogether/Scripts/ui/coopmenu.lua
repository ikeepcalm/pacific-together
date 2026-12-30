-- Multiplayer entry inside the main menu using 100% native Pacific Drive widgets:
--   * Main Menu entry: real UMG_MainMenuButton_C
--   * Action bars & toggles: real UMG_MainMenu_Booklet_Button_C (white on dark ink bars, navy ink on paper)
--   * Rounded double frames: real UMG_MenuSettingBorder_C
--   * Background/logos/stars/bars: native LoadMenu textures with exact aspect ratios
local UEHelpers = require("UEHelpers")
local common = require("common")
local session = require("session")
local lang = require("lang")
local T = lang.t
local log = common.log

local M = {}
local scenario = os.getenv("PT_SCENARIO")
if os.getenv("PT_MUTATE") == "nocoopmenu" or (scenario and scenario ~= "menunative" and scenario ~= "repl") then return M end

local MENU_MAP = "RB_MainMenu"
local Z = 10050
local ASSETS = "/Game/PacificTogether/Multiplayer/"
local MENU_FONT = "/Game/UI/Fonts/Font_Montserrat.Font_Montserrat"

local NATIVE_MENU_BTN    = "/Game/UI/MainMenu/UMG_MainMenuButton.UMG_MainMenuButton_C"
local NATIVE_BOOKLET_BTN = "/Game/UI/MainMenu/UMG_MainMenu_Booklet_Button.UMG_MainMenu_Booklet_Button_C"
local NATIVE_BORDER_CLS  = "/Game/UI/System/Settings/SettingWidgets/UMG_MenuSettingBorder.UMG_MenuSettingBorder_C"

local TEX_PAPER   = "/Game/UI/Images/LoadMenu/4k_Loadscreen_BG.4k_Loadscreen_BG"
local TEX_EXPLORE = "/Game/UI/Images/LoadMenu/Explore_Loadscreen.Explore_Loadscreen"
local TEX_LOGO    = "/Game/UI/Images/LoadMenu/PD_Logo_Loadscreen.PD_Logo_Loadscreen"
local TEX_STAR    = "/Game/UI/Images/LoadMenu/Star.Star"
local TEX_BAR     = "/Game/UI/Images/LoadMenu/Loadscreen_Thin_bar.Loadscreen_Thin_bar"

local INK_RGBA   = { R = 0.001, G = 0.026, B = 0.043, A = 1.0 }
local CLEAR_RGBA = { R = 0.0,   G = 0.0,   B = 0.0,   A = 0.0 }
local INK_COLOR  = { SpecifiedColor = INK_RGBA, ColorUseRule = 0 }

local LMB_KEY = { KeyName = FName("LeftMouseButton") }
local ESC_KEY = { KeyName = FName("Escape") }
local wasLmbDown, wasEscDown = false, false

local function valid(o) return o ~= nil and type(o) ~= "boolean" and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function mapName()
    local w = UEHelpers.GetWorld()
    return valid(w) and UEHelpers.GetGameplayStatics():GetCurrentLevelName(w, true):ToString() or "none"
end
local function inMainMenu() return mapName() == MENU_MAP end

local ui = nil
local isOpen = false
local shuttingDown = false
local statusUntil = 0
local lobbyName = ""
local shortcuts = {
    ["menu.connect"]="F1", ["menu.save_nick"]="F2", ["menu.players"]="F3",
    ["menu.lan_toggle"]="F4", ["menu.steam_toggle"]="F5", ["menu.host_save"]="F6",
    ["menu.close"]="Esc",
}
local nativeCbs = {}
local bookletBtns = {}
local saveBtns = {}
local menuEntry, menuRoot, menuScanAt = nil, nil, -math.huge
local savePanel, saveFluff, saveScanAt, saveOriginalChild = nil, nil, -math.huge, nil
local settings = { limit = 2, lan = true, steam = true }
local found, scanAt, searchStarted, advertOn = {}, -math.huge, 0, false
local lanSession = string.format("%08x%08x", math.random(0, 0x7fffffff), math.random(0, 0x7fffffff))

local function loadTexture(path)
    local tex = StaticFindObject(path)
    if not valid(tex) then pcall(function() tex = LoadAsset(path) end) end
    return valid(tex) and tex or nil
end

local function setImageTexture(img, path, matchSize)
    if not valid(img) then return end
    local tex = loadTexture(path)
    if tex then pcall(function() img:SetBrushFromTexture(tex, matchSize == true) end) end
end

local function loadClassByPath(path)
    local class = StaticFindObject(path)
    if not valid(class) then
        local system = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
        local reference = system:Conv_SoftClassPathToSoftClassRef(system:MakeSoftClassPath(path))
        class = system:LoadClassAsset_Blocking(reference)
    end
    return valid(class) and class or nil
end

local function createWidgetByPath(path, pc)
    local class = loadClassByPath(path)
    if not class then return end
    return StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, class, pc)
end

local function createWidget(name, pc)
    return createWidgetByPath(ASSETS .. name .. "." .. name .. "_C", pc)
end

local function menuFont(style, weight)
    local font = StaticFindObject(MENU_FONT)
    if not valid(font) then font = LoadAsset(MENU_FONT) end
    if valid(font) then
        style.FontObject = font
        style.TypefaceFontName = FName(weight)
    end
    return style
end

local function setMenuFont(label, weight)
    if not valid(label) then return end
    pcall(function() label:SetFont(menuFont(label.Font, weight)) end)
end

local nativeHooksDone = { menu = false, booklet = false }
local function fireNativeObj(obj)
    if not valid(obj) then return end
    local entry = nativeCbs[obj:GetAddress()]
    if not entry then return end
    local nowT = os.clock()
    if nowT - entry.lastAt < 0.15 then return end
    entry.lastAt = nowT
    -- Always run button actions outside the Slate/UMG ProcessEvent hook stack (Open Save Load Game Menu triggers FlushAsyncLoading).
    common.defer(1, function()
        local ok, err = pcall(entry.cb)
        if not ok then log("PT|error coopmenu native btn: %s", tostring(err)) end
    end)
end

local function fireNative(self)
    fireNativeObj(self and self:get())
end

local function ensureNativeHooks()
    if not nativeHooksDone.menu then
        local a = pcall(RegisterHook, "/Game/UI/PDP_PauseMenuItem.PDP_PauseMenuItem_C:K2_OnPressed", fireNative)
        local b = pcall(RegisterHook, "/Game/UI/MainMenu/UMG_MainMenuButton.UMG_MainMenuButton_C:K2_OnPressed", fireNative)
        nativeHooksDone.menu = a or b
    end
    if not nativeHooksDone.booklet then
        local a = pcall(RegisterHook, "/Game/UI/UMG_GamepadButton_Base.UMG_GamepadButton_Base_C:OnMouseButtonDown", fireNative)
        local b = pcall(RegisterHook, "/Game/UI/UMG_GamepadButton_Base.UMG_GamepadButton_Base_C:K2_OnPressed", fireNative)
        local c = pcall(RegisterHook, "/Game/UI/UMG_GamepadButton_Base.UMG_GamepadButton_Base_C:OnButtonPressed", fireNative)
        nativeHooksDone.booklet = a or b or c
    end
end

local function setMainMenuBtnText(btn, text)
    if not valid(btn) then return end
    local ft = FText(text or "")
    pcall(function() btn.Text = ft end)
    pcall(function() if valid(btn.ButtonText) then btn.ButtonText:SetText(ft) end end)
end

local function setBookletText(btn, text, darkInk)
    if not valid(btn) then return end
    local ft = FText(text or "")
    pcall(function()
        if btn["Set Text"] then btn["Set Text"](btn, ft)
        elseif valid(btn.ButtonText) then btn.ButtonText:SetText(ft) end
    end)
    if darkInk then
        pcall(function()
            if valid(btn.ButtonText) then btn.ButtonText:SetColorAndOpacity(INK_COLOR) end
            btn:SetColorAndOpacity(INK_RGBA)
        end)
    end
end

-- Add a real native UMG_MainMenu_Booklet_Button_C into a dark ink bar (white text) or open paper slot (navy ink text).
local function addNativeBookletButton(list, pc, container, key, cb, darkInk)
    if not valid(container) then return nil end
    local btn = createWidgetByPath(NATIVE_BOOKLET_BTN, pc)
    if not valid(btn) then return nil end

    local shortcut = shortcuts[key]
    local function label(text)
        if shortcut then text = "[" .. shortcut .. "]  " .. text end
        setBookletText(btn, text, darkInk)
    end
    if key and not darkInk then label(T(key)) end
    nativeCbs[btn:GetAddress()] = { cb = cb, lastAt = 0 }

    pcall(function()
        local pcls = container:GetClass():GetFName():ToString()
        if pcls == "HorizontalBox" then
            local slot = container:AddChildToHorizontalBox(btn)
            if valid(slot) then
                slot:SetHorizontalAlignment(0) -- HAlign_Fill: entire dark ink bar is clickable!
                slot:SetVerticalAlignment(2)   -- VAlign_Center
                slot:SetSize({ SizeRule = 1, Value = 1.0 })
                slot:SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
            end
        elseif pcls == "VerticalBox" then
            local slot = container:AddChildToVerticalBox(btn)
            if valid(slot) then
                slot:SetPadding({ Left = 0, Top = 4, Right = 0, Bottom = 8 })
                slot:SetHorizontalAlignment(0) -- HAlign_Fill: full row width is clickable!
            end
        end
    end)

    -- These actions have dedicated keyboard shortcuts, not NavigateUI_Select.
    if shortcut then
        local bind = btn.UMG_BindName
        if valid(bind) then bind:SetVisibility(1) end
    end
    -- Re-apply ink tint once Construct finishes so light-paper toggles stay crisp dark navy.
    if darkInk then
        common.defer(50, function()
            if valid(btn) then
                pcall(function()
                    if valid(btn.ButtonText) then btn.ButtonText:SetColorAndOpacity(INK_COLOR) end
                    btn:SetColorAndOpacity(INK_RGBA)
                end)
            end
        end)
    end

    local rec = {
        widget = btn, key = key, darkInk = darkInk,
        setText = label,
        hotkey = shortcut and shortcut ~= "Esc" and {KeyName=FName(shortcut)} or nil,
    }
    list[#list + 1] = rec
    return rec
end

-- Inject the real native rounded double brochure frame (UMG_MenuSettingBorder_C) behind the host overlay's content.
local function attachNativeBorder(hostOverlay, pc)
    if not valid(hostOverlay) then return end
    local border = createWidgetByPath(NATIVE_BORDER_CLS, pc)
    if not valid(border) then return end
    pcall(function()
        border["Background Color"] = CLEAR_RGBA
        border["Frame Color"] = INK_COLOR
        if border["Change Frame Color"] then border["Change Frame Color"](border, INK_COLOR) end
        if border["Update Frame Color"] then border["Update Frame Color"](border) end
    end)
    pcall(function()
        local existing = nil
        if hostOverlay:GetChildrenCount() > 0 then existing = hostOverlay:GetChildAt(0) end
        local pad = { Left = 28, Top = 22, Right = 28, Bottom = 22 }
        if valid(existing) and existing.Slot then
            local p = existing.Slot.Padding
            pad = { Left = p.Left, Top = p.Top, Right = p.Right, Bottom = p.Bottom }
            hostOverlay:ClearChildren()
        end
        local bSlot = hostOverlay:AddChildToOverlay(border)
        if valid(bSlot) then
            bSlot:SetHorizontalAlignment(0)
            bSlot:SetVerticalAlignment(0)
        end
        if valid(existing) then
            local cSlot = hostOverlay:AddChildToOverlay(existing)
            if valid(cSlot) then
                cSlot:SetHorizontalAlignment(0)
                cSlot:SetVerticalAlignment(0)
                cSlot:SetPadding(pad)
            end
        end
    end)
end

-- Insert a REAL native UMG_MainMenuButton_C directly into UMG_MainMenu_C's VerticalBox right after Play.
local function attachMainEntry(menu, pc)
    if not valid(menu) or not valid(menu.Start) then return end
    if valid(menuEntry) and menuRoot == menu:GetAddress() then return end
    local list = menu.Start:GetParent()
    if not valid(list) or list:GetClass():GetFName():ToString() ~= "VerticalBox" then return end

    local entry = createWidgetByPath(NATIVE_MENU_BTN, pc)
    if not valid(entry) then return end
    setMainMenuBtnText(entry, T("menu.multiplayer"))
    nativeCbs[entry:GetAddress()] = { cb = function() M.setOpen(true) end, lastAt = 0 }

    local children, insertAt = {}, nil
    for i = 0, list:GetChildrenCount() - 1 do
        local child = list:GetChildAt(i)
        if valid(child) and child:GetAddress() ~= entry:GetAddress() then
            local slot = child.Slot
            local pad, size = slot.Padding, slot.Size
            children[#children+1] = {
                child = child, padding = {Left=pad.Left, Top=pad.Top, Right=pad.Right, Bottom=pad.Bottom},
                size = {SizeRule=size.SizeRule, Value=size.Value}, h = slot.HorizontalAlignment, v = slot.VerticalAlignment,
            }
            if child:GetAddress() == menu.Start:GetAddress() then insertAt = #children end
        end
    end
    if not insertAt then return end

    list:ClearChildren()
    for i, original in ipairs(children) do
        local slot = list:AddChildToVerticalBox(original.child)
        slot:SetPadding(original.padding)
        slot:SetSize(original.size)
        slot:SetHorizontalAlignment(original.h)
        slot:SetVerticalAlignment(original.v)
        if i == insertAt then
            local added = list:AddChildToVerticalBox(entry)
            added:SetPadding(original.padding)
            added:SetSize(original.size)
            added:SetHorizontalAlignment(original.h)
            added:SetVerticalAlignment(original.v)
        end
    end
    menuRoot, menuEntry = menu:GetAddress(), entry
    setMainMenuBtnText(entry, T("menu.multiplayer"))
    common.defer(50, function() setMainMenuBtnText(menuEntry, T("menu.multiplayer")) end)
    log("PT|coopmenu native UMG_MainMenuButton inserted after Play")
end

local function setStatus(msg)
    statusUntil = msg and os.clock() + 4 or 0
    if ui and valid(ui.feedback) then
        ui.lanStatus:SetVisibility(msg and 1 or 0)
        ui.feedback:SetText(FText(msg or ""))
    end
end

local function syncLobbySettings()
    if session.lobbySettings().armed then
        session.prepareLobby(settings.limit, settings.lan, settings.steam)
    end
end

local function refreshLabels()
    if valid(menuEntry) then
        setMainMenuBtnText(menuEntry, T("menu.multiplayer"))
    end
    if ui then
        pcall(function()
            if valid(ui.title) then ui.title:SetText(FText(T("menu.title"))) end
            if valid(ui.hostTitle) then ui.hostTitle:SetText(FText(T("menu.host_title"))) end
            for _, row in ipairs(ui.lanRows) do
                if not row.address then row.frame.PTLanRowTxt:SetText(FText(T("menu.empty_slot"))) end
            end
            if valid(ui.footerBrand) then ui.footerBrand:SetText(FText(T("menu.footer_slogan"))) end
            if valid(ui.lanHeader) then ui.lanHeader:SetText(FText(T("menu.lan_title"))) end
            if valid(ui.nickLbl) then ui.nickLbl:SetText(FText(T("menu.nick_label"))) end
            if valid(ui.ipLbl) then ui.ipLbl:SetText(FText(T("menu.ip_label"))) end
            ui.widget.PTLobbyName:SetHintText(FText(T("menu.lobby_name")))
            if valid(ui.nickBox) then ui.nickBox:SetHintText(FText(T("menu.nick_hint"))) end
            if valid(ui.ipBox) then ui.ipBox:SetHintText(FText(T("menu.ip_hint"))) end
            for _, b in ipairs(bookletBtns) do
                if b.refresh then b.refresh()
                elseif b.key then b.setText(T(b.key)) end
            end
        end)
    end
    if valid(savePanel) then
        pcall(function()
            if valid(savePanel.PTSaveCoopTitle) then savePanel.PTSaveCoopTitle:SetText(FText(T("menu.save_coop_title"))) end
            if valid(savePanel.PTSaveCoopHint) then savePanel.PTSaveCoopHint:SetText(FText(T("menu.save_coop_hint"))) end
            local nick = session.getNickname()
            if not nick or nick == "" then nick = T("menu.host_default") end
            if valid(savePanel.PTSaveNickInfo) then savePanel.PTSaveNickInfo:SetText(FText(T("menu.save_nick_info", nick))) end
            for _, b in ipairs(saveBtns) do
                if b.refresh then b.refresh() end
            end
        end)
    end
end

local function applyInputMode(open)
    local pc = UEHelpers.GetPlayerController()
    if not valid(pc) then return end
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    if open then
        pcall(function()
            pc.bShowMouseCursor = true
            wbl:SetInputMode_GameAndUIEx(pc, nil, 0, false)
        end)
    elseif not inMainMenu() then
        pcall(function()
            pc.bShowMouseCursor = false
            wbl:SetInputMode_GameOnly(pc)
        end)
    end
end

function M.setOpen(open)
    isOpen = not not open
    if ui and valid(ui.panel) then
        pcall(function() ui.widget:SetVisibility(isOpen and 0 or 1) end)
    end
    local menu = FindFirstOf("UMG_MainMenu_C")
    if valid(menu) then menu:SetRenderOpacity(isOpen and 0 or 1) end
    if valid(menuEntry) then menuEntry:SetIsEnabled(not isOpen) end
    if not isOpen and PTNative_LanSearch then PTNative_LanSearch(false); scanAt = -math.huge end
    if isOpen and ui then
        searchStarted = os.clock()
        pcall(function()
            ui.widget.PTLobbyName:SetText(FText(lobbyName))
            ui.nickBox:SetText(FText(session.getNickname() or ""))
            ui.ipBox:SetText(FText(session.getJoinAddress() or ""))
        end)
        refreshLabels()
    end
    applyInputMode(isOpen)
end

function M.toggle() M.setOpen(not isOpen) end

local function detachSavePanel()
    pcall(function()
        for _, b in ipairs(saveBtns) do
            if valid(b.widget) then nativeCbs[b.widget:GetAddress()] = nil end
        end
        if valid(savePanel) then savePanel:RemoveFromParent() end
        if valid(saveOriginalChild) then saveOriginalChild:SetVisibility(0) end
    end)
    savePanel, saveFluff, saveOriginalChild, saveBtns = nil, nil, nil, {}
end

local function syncSaveCoopPanel(pc)
    local armed = session.lobbySettings().armed
    if not armed then
        if valid(savePanel) then detachSavePanel() end
        return
    end
    local saveMenu = FindFirstOf("UMG_SaveLoad_Menu_C")
    if not valid(saveMenu) or not saveMenu:IsInViewport() then
        if valid(savePanel) then detachSavePanel() end
        return
    end
    -- in the widget tree but not a variable of the menu, so saveMenu.FluffRight is always invalid
    local fluff = StaticFindObject(saveMenu:GetFullName():match("%s(.+)$") .. ".WidgetTree.FluffRight")
    if not valid(fluff) then return end
    if valid(savePanel) and valid(saveFluff) and saveFluff:GetAddress() == fluff:GetAddress() then return end

    detachSavePanel()
    local panel = createWidget("WBP_SaveCoopPanel", pc)
    if not valid(panel) then return end

    attachNativeBorder(panel.PTSaveFrameHost, pc)
    setImageTexture(panel.PTSaveBar, TEX_BAR, false)
    setMenuFont(panel.PTSaveCoopTitle, "ExtraBold")
    setMenuFont(panel.PTSaveNickInfo, "Bold")
    setMenuFont(panel.PTSaveCoopHint, "Regular")

    local function state(on) return T(on and "menu.enabled" or "menu.disabled") end
    local function saveOpt(key, read, advance)
        local item
        item = addNativeBookletButton(saveBtns, pc, panel.PTSaveOptsSlot, key, function()
            advance()
            syncLobbySettings()
            refreshLabels()
        end, true)
        if item then
            item.refresh = function() item.setText(T(key, read())) end
            item.refresh()
        end
    end
    saveOpt("menu.players", function() return settings.limit end, function() settings.limit = 2 + (settings.limit - 1) % 3 end)
    saveOpt("menu.lan_toggle", function() return state(settings.lan) end, function() settings.lan = not settings.lan end)
    saveOpt("menu.steam_toggle", function() return state(settings.steam) end, function() settings.steam = not settings.steam end)

    pcall(function()
        if fluff:GetChildrenCount() > 0 then
            local orig = fluff:GetChildAt(0)
            if valid(orig) then
                saveOriginalChild = orig
                orig:SetVisibility(1)
            end
        end
        local slot = fluff:AddChildToOverlay(panel)
        if valid(slot) then
            slot:SetHorizontalAlignment(0)
            slot:SetVerticalAlignment(0)
        end
    end)
    savePanel, saveFluff = panel, fluff
    refreshLabels()
    log("PT|coopmenu injected native booklet WBP_SaveCoopPanel into UMG_SaveLoad_Menu.FluffRight")
end

local missingPakLogged = false
local function build(pc)
    local w = createWidget("WBP_Multiplayer", pc)
    if not valid(w) then
        if not missingPakLogged then
            log("PT|coopmenu missing multiplayer widgets in PacificTogether.pak")
            missingPakLogged = true
        end
        return
    end
    bookletBtns = {}

    -- matchSize=true for logos & stars inside UScaleBox(ScaleToFit) -> 100% original aspect ratio, zero stretching!
    setImageTexture(w.PTBgPaper, TEX_PAPER, false)
    setImageTexture(w.PTLogoExplore, TEX_EXPLORE, true)
    setImageTexture(w.PTLogoPD, TEX_LOGO, true)
    setImageTexture(w.PTStarL, TEX_STAR, true)
    setImageTexture(w.PTStarR, TEX_STAR, true)
    setImageTexture(w.PTIpBar, TEX_BAR, false)
    setImageTexture(w.PTNickBar, TEX_BAR, false)
    setImageTexture(w.PTHostBar, TEX_BAR, false)
    attachNativeBorder(w.PTLeftFrameHost, pc)
    setImageTexture(w.PTFluff, "/Game/UI/Images/LoadMenu/Load-Fluff.Load-Fluff", false)
    setMenuFont(w.PTCaption, "ExtraBold")

    setMenuFont(w.PTTitle, "Bold")
    for _, label in ipairs({w.PTHostTitle, w.PTLanHeader, w.PTNickLbl, w.PTIpLbl, w.PTFooterBrand}) do
        setMenuFont(label, "ExtraBold")
    end
    for _, label in ipairs({w.PTLanStatus, w.PTFeedback}) do
        setMenuFont(label, "Regular")
    end

    local nickBox, ipBox = w.PTNickInput, w.PTIpInput
    for _, box in ipairs({nickBox, ipBox, w.PTLobbyName}) do
        if valid(box) then
            local style = box.WidgetStyle
            local font = menuFont(style.Font, "Bold")
            font.Size = 19
            style.Font = font
            box.WidgetStyle = style
        end
    end

    local function joinAddress(address)
        session.setNickname(nickBox:GetText():ToString())
        local connected, result = session.connectDirect(address)
        if connected then
            setStatus(T("menu.msg_connecting", result))
            M.setOpen(false)
        else
            setStatus(T("menu.msg_bad_ip"))
        end
    end

    local function openSavePicker()
        local menu = FindFirstOf("UMG_MainMenu_C")
        if not valid(menu) then return end
        session.setNickname(nickBox:GetText():ToString())
        local name = w.PTLobbyName:GetText():ToString():gsub("[%c|]", " "):match("^%s*(.-)%s*$")
        -- Keep the LAN datagram under the native 144-byte limit, including UTF-8.
        if not utf8.len(name) or #name > 80 then setStatus(T("menu.name_long")); return end
        lobbyName = name
        if not session.prepareLobby(settings.limit, settings.lan, settings.steam) then setStatus(T("menu.host_failed")); return end
        local saves = FindFirstOf("BP_SaveGameManager_C")
        local ok = valid(saves) and pcall(function() saves["Open Save Load Game Menu"](saves, true) end)
        if not ok then session.cancelHosting(); setStatus(T("menu.host_failed")); return end
        M.setOpen(false)
        menu:SetRenderOpacity(0)
    end

    -- Dark ink bars: native white UMG_MainMenu_Booklet_Button_C (exact look of UMG_SaveLoad_Menu bottom bar!)
    local connectCb = function() joinAddress(ipBox:GetText():ToString()) end
    addNativeBookletButton(bookletBtns, pc, w.PTConnectBar, "menu.connect", connectCb, false)
    addNativeBookletButton(bookletBtns, pc, w.PTSaveNickBar, "menu.save_nick", function()
        local saved = session.setNickname(nickBox:GetText():ToString())
        setStatus(T(saved ~= "" and "menu.msg_nick_saved" or "menu.msg_nick_cleared", saved))
        refreshLabels()
    end, false)
    local hostBtn = addNativeBookletButton(bookletBtns, pc, w.PTHostLaunchBar, "menu.host_save", openSavePicker, false)
    addNativeBookletButton(bookletBtns, pc, w.PTBottomBar, "menu.close", function() M.setOpen(false) end, false)

    -- Light-paper toggles in host section: dark navy ink text so they are crisp and readable on paper!
    local function option(key, read, advance)
        local item
        item = addNativeBookletButton(bookletBtns, pc, w.PTHostOptsSlot, key, function()
            advance()
            syncLobbySettings()
            refreshLabels()
        end, true)
        if item then
            item.refresh = function() item.setText(T(key, read())) end
            item.refresh()
        end
    end
    local function state(on) return T(on and "menu.enabled" or "menu.disabled") end
    option("menu.players", function() return settings.limit end, function() settings.limit = 2 + (settings.limit - 1) % 3 end)
    option("menu.lan_toggle", function() return state(settings.lan) end, function() settings.lan = not settings.lan end)
    option("menu.steam_toggle", function() return state(settings.steam) end, function() settings.steam = not settings.steam end)

    -- LAN game rows: dark navy ink on light paper!
    local rows = {}
    for i = 1, 12 do
        local btn = createWidgetByPath(NATIVE_BOOKLET_BTN, pc)
        if not valid(btn) then break end
        local frame = createWidget("WBP_LobbyRow", pc)
        if not valid(frame) then break end
        local row = { frame = frame, widget = btn }
        setImageTexture(frame.PTCircle, "/Game/UI/Images/Crafting/Load_Circle_Fill.Load_Circle_Fill", false)
        setMenuFont(frame.PTDots, "Bold")
        frame.PTDots:SetText(FText(string.rep(".", 140)))
        setMenuFont(frame.PTNumber, "Bold")
        setMenuFont(frame.PTLanRowTxt, "ExtraBold")
        frame.PTNumber:SetText(FText(string.format("%02d", i)))
        frame.PTLanRowTxt:SetText(FText(T("menu.empty_slot")))
        btn:SetRenderOpacity(0)
        frame.PTJoinSlot:AddChildToVerticalBox(btn):SetSize({ SizeRule = 1, Value = 1.0 })
        nativeCbs[btn:GetAddress()] = {
            cb = function() if row.address then joinAddress(row.address) end end,
            lastAt = 0,
        }
        btn:SetVisibility(1)
        frame:SetVisibility(i <= 10 and 3 or 1)
        w.PTLanList:AddChild(frame)
        rows[i] = row
    end

    w:SetVisibility(1)
    w:AddToViewport(Z)
    return {
        widget=w, panel=w.PTCoopFrame, title=w.PTTitle,
        lanRows=rows, lanStatus=w.PTLanStatus, focus=hostBtn and hostBtn.widget or nil,
        host=openSavePicker, connect=connectCb,
        nickLbl=w.PTNickLbl, nickBox=nickBox, ipLbl=w.PTIpLbl, ipBox=ipBox,
        hostTitle=w.PTHostTitle, footerBrand=w.PTFooterBrand, lanHeader=w.PTLanHeader, feedback=w.PTFeedback,
    }
end

local function cleanupMenu(forExit)
    if forExit then shuttingDown = true end
    isOpen = false
    detachSavePanel()
    pcall(function()
        if valid(menuEntry) then menuEntry:RemoveFromParent() end
    end)
    pcall(function()
        if ui and valid(ui.widget) then ui.widget:RemoveFromParent() end
    end)
    ui, nativeCbs, bookletBtns, menuRoot, menuEntry, menuScanAt, saveScanAt = nil, {}, {}, nil, nil, -math.huge, -math.huge
    missingPakLogged = false
    if PTNative_LanSearch then PTNative_LanSearch(false) end
    if forExit and PTNative_LanAdvertise then PTNative_LanAdvertise("") end
    found, scanAt = {}, -math.huge
end

RegisterLoadMapPreHook(function()
    cleanupMenu(false)
end)

pcall(RegisterHook, "/Script/Engine.GameInstance:ReceiveShutdown", function()
    cleanupMenu(true)
end)

local settingsBackHooked = false
local function hookSaveBack()
    if settingsBackHooked then return end
    local saves=FindFirstOf("BP_SaveGameManager_C")
    if not valid(saves) then return end
    local path=saves:GetClass():GetFullName():gsub("^%S+ ","") .. ":OnDialogClosed"
    settingsBackHooked=pcall(RegisterHook,path,function(_,wasLoad,slot)
        if not inMainMenu() or not session.lobbySettings().armed or not wasLoad:get() or slot:get()>=0 then return end
        detachSavePanel()
        session.cancelHosting()
        local menu=FindFirstOf("UMG_MainMenu_C")
        if valid(menu) then menu:SetRenderOpacity(1) end
        M.setOpen(true)
    end)
end

local function searchLan()
    if not (PTNative_LanSearch and PTNative_LanPoll) then
        ui.lanStatus:SetText(FText(T("menu.lan_unavailable")))
        return
    end
    local now=os.clock()
    if now-scanAt>2 then
        ui.scanOk=PTNative_LanSearch(true, os.getenv("PT_MUTATE") ~= "laninterface")
        scanAt=now
    end
    for i=1,12 do
        local ip,data=PTNative_LanPoll()
        if not ip then break end
        local id,port,proto,version,n,limit,name=data:match("^(%x+)|(%d+)|(%d+)|([%w%.%-]+)|(%d+)|(%d+)|([^%c|]+)$")
        if tonumber(proto)==common.PROTOCOL_VERSION and version==common.MOD_VERSION and tonumber(port)>0
            and tonumber(port)<=65535 and #id==16 and utf8.len(name) then
            local address=ip..":"..port
            local previous=found[id]
            if not previous or now-previous.at>4 or ip=="127.0.0.1" or not previous.address:match("^127%.") then
                found[id]={address=address,label=string.format("%s   %s/%s   %s",name,n,limit,address),at=now}
            end
        end
    end
    local games={}
    for id,item in pairs(found) do
        if now-item.at>6 then found[id]=nil else games[#games+1]=item end
    end
    table.sort(games,function(a,b) return a.address<b.address end)
    local status = "menu.lan_searching"
    if #games > 0 then status = "menu.lan_found"
    elseif ui.scanOk == false then status = "menu.lan_scan_failed"
    elseif now - searchStarted >= 5 then status = "menu.lan_empty" end
    ui.lanStatus:SetText(FText(T(status,#games)))
    for i,row in ipairs(ui.lanRows) do
        local game=games[i]
        row.address=game and game.address
        row.frame:SetVisibility(game and 0 or (i <= 10 and 3 or 1))
        row.widget:SetVisibility(game and 0 or 1)
        local label = game and game.label or T("menu.empty_slot")
        row.frame.PTLanRowTxt:SetText(FText(label))
        if game then setBookletText(row.widget, label, true) end
    end
end

LoopInGameThreadWithDelay(250,function()
    if shuttingDown or not PTNative_LanAdvertise then return end
    local lobby=session.lobbySettings()
    local on=common.netMode()=="listen" and lobby.lan and not session.isClosed()
    if on then
        local status=session.status()
        local name=lobbyName ~= "" and lobbyName or session.getNickname()
        if not name or name=="" then name=T("menu.host_default") end
        name=name:gsub("[%c|]"," ")
        local listening=PTNative_LanAdvertise(string.format("%s|%d|%d|%s|%d|%d|%s",
            lanSession,session.listenPort(),common.PROTOCOL_VERSION,common.MOD_VERSION,1+#(status.guests or {}),lobby.armed and lobby.limit or 4,name))
        if not listening and not advertOn then log("PT|coopmenu LAN advertisement failed to bind UDP 37779") end
    elseif advertOn then PTNative_LanAdvertise("") end
    advertOn=on
end)

if os.getenv("PT_SCENARIO") == "menunative" then
    RegisterConsoleCommandHandler("pt_menu_test_open",function()
        if ui then M.setOpen(true) end
        return true
    end)
    RegisterConsoleCommandHandler("pt_menu_test_host",function()
        if ui and isOpen then ui.host() end
        return true
    end)
    RegisterConsoleCommandHandler("pt_menu_test_join",function()
        if ui and isOpen then
            for _, row in ipairs(ui.lanRows) do
                if row.address then
                    local e = nativeCbs[row.widget:GetAddress()]
                    if e then e.cb() end
                    break
                end
            end
        end
        return true
    end)
    RegisterConsoleCommandHandler("pt_menu_test_ip",function()
        if ui and isOpen then
            ui.ipBox:SetText(FText(os.getenv("PT_HOST")))
            ui.connect()
        end
        return true
    end)
end

local refreshAt = 0
LoopInGameThreadWithDelay(33, function()
    if shuttingDown then return end
    local ok, err = pcall(function()
        if not inMainMenu() then return end
        local pc = UEHelpers.GetPlayerController()
        if not valid(pc) then return end
        ensureNativeHooks()
        if not (ui and valid(ui.widget) and ui.widget:IsInViewport()) then
            if missingPakLogged then return end
            ui = build(pc)
        end
        if not ui then return end
        local nowT = os.clock()
        if not valid(menuEntry) and nowT - menuScanAt >= 0.5 then
            menuScanAt = nowT
            attachMainEntry(FindFirstOf("UMG_MainMenu_C"), pc)
        end
        if not settingsBackHooked then hookSaveBack() end
        if nowT - saveScanAt >= 0.25 then
            saveScanAt = nowT
            syncSaveCoopPanel(pc)
        end
        -- Escape closes Multiplayer screen cleanly.
        local escDown = pc:IsInputKeyDown(ESC_KEY) == true
        if escDown and not wasEscDown and isOpen then
            M.setOpen(false)
        end
        wasEscDown = escDown

        if isOpen then
            for _, row in ipairs(ui.lanRows) do
                local hot = row.address ~= nil and row.widget:IsHovered()
                if hot ~= row.hot then
                    row.hot = hot
                    row.frame.PTHighlight:SetVisibility(hot and 3 or 2)
                    row.frame.PTLanRowTxt:SetColorAndOpacity(hot and {
                        SpecifiedColor = { R=.85, G=.85, B=.81, A=1 }, ColorUseRule=0
                    } or INK_COLOR)
                end
            end
        end
        local activeButtons = isOpen and bookletBtns or (valid(savePanel) and saveBtns)
        if activeButtons then
            for _, b in ipairs(activeButtons) do
                if b.hotkey and valid(b.widget) then
                    local down = pc:IsInputKeyDown(b.hotkey) == true
                    if down and not b.down then fireNativeObj(b.widget) end
                    b.down = down
                end
            end
        end
        -- Reliable LMB click detection strictly on hovered widgets (never steals clicks from Play!).
        local lmbDown = pc:IsInputKeyDown(LMB_KEY) == true
        if lmbDown and not wasLmbDown then
            if not isOpen and valid(menuEntry) and menuEntry:IsHovered() then
                fireNativeObj(menuEntry)
            elseif isOpen then
                for _, b in ipairs(bookletBtns) do
                    if valid(b.widget) and b.widget:IsHovered() then fireNativeObj(b.widget); break end
                end
                for _, row in ipairs(ui.lanRows or {}) do
                    if row.address and valid(row.widget) and row.widget:IsHovered() then fireNativeObj(row.widget); break end
                end
            elseif valid(savePanel) then
                for _, b in ipairs(saveBtns) do
                    if valid(b.widget) and b.widget:IsHovered() then fireNativeObj(b.widget); break end
                end
            end
        end
        wasLmbDown = lmbDown
        if isOpen and nowT - refreshAt >= 1.0 then
            if statusUntil > 0 and nowT >= statusUntil then setStatus(nil) end
            refreshAt = nowT
            searchLan()
        end
    end)
    if not ok then log("PT|error coopmenu %s", tostring(err)) end
end)

return M
