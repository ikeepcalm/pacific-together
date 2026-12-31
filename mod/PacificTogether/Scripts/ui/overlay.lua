-- In-game overlay (M6): bottom right (the top right holds the quest list), a version label plus a session status line, and under it a short feed of what the mod
-- syncs ("<name> entered the car", "2 items taken from the trunk x3"). A UMG widget built from Lua (UserWidget ->
-- CanvasPanel -> VerticalBox -> TextBlocks), never hit-testable. The label shows from the main menu on, also in single
-- player; the feed only takes messages during a session. overlay.post(text, kind, key): kind picks the colour
-- ("info" default, "warn", "good"); lines with the same key that are still visible merge into one with a count.
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local log = common.log

local M = {}
if os.getenv("PT_MUTATE") == "nooverlay" then
    function M.post() end
    function M.other() return "Player" end
    function M.nameOf() return "Player" end
    function M.progress() end
    function M.settled() return false end
    function M.hostPaused() end
    function M.transition() end
    function M.panel() end
    function M.hint() end
    function M.introVote() end
    return M
end

local LINES, LIFE, SETTLE = 5, 6, 6 -- visible lines, seconds a line lives, seconds into a session before loot-style chatter is allowed
local Z = 10000
-- linear RGB. The game's HUD draws everything in one cream (sRGB 241,245,209: health box, key boxes, prompts; sampled 2026-11-14),
-- so the mod does too: no teal or green accents, amber only for warnings, the status a little dimmer than the label.
local CREAM = { R = 0.883, G = 0.915, B = 0.646 }
local COLOR = {
    label = CREAM, status = { R = 0.66, G = 0.69, B = 0.49 }, card = CREAM, info = CREAM, good = CREAM,
    warn = { R = 0.87, G = 0.40, B = 0.08 }, dark = { R = 0.016, G = 0.017, B = 0.014 },
}
M.CREAM = CREAM
local PROG_W = 170 -- the song transfer bar's width
local LABEL_S = 10 -- s the version label shows after a map load (always in the main menu and with the F9 card open)

local function valid(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end

-- a hot reload leaves the old widget in the viewport: take it out
for _, b in ipairs(FindAllOf("VerticalBox") or {}) do
    if b:IsValid() and b:GetFName():ToString() == "PTOverlayBox" then
        pcall(function() b:GetOuter():GetOuter():RemoveFromParent() end)
    end
end

local ui = nil -- { widget, label, status, lines = { TextBlock... }, cache = {} }
local feed = {} -- { text, kind, key, n, t0 }
local sessionSince, names, seen = nil, {}, {} -- session age; remote player names now / ever (host side)
local wasConnected, hostName, greeted = false, nil, false

-- the game's own HUD fonts (owner request 2026-10-31: the mod's text looked foreign; MediaBridgeRadio's cards use them)
local FONTS = { title = "/Game/UI/Fonts/Font_Headset_Title.Font_Headset_Title", body = "/Game/UI/Fonts/Font_Headset_Default.Font_Headset_Default",
    small = "/Game/UI/Fonts/Font_Headset_Details.Font_Headset_Details" }
local fontObjs = {}
local function fontOf(which)
    local p = FONTS[which or "body"]
    local o = fontObjs[p]
    if valid(o) then return o end
    o = StaticFindObject(p)
    if not valid(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
    fontObjs[p] = valid(o) and o or nil
    return fontObjs[p]
end
M.fontOf = fontOf

local function text(tree, name, size, kind, which, spacing, justify)
    local t = StaticConstructObject(StaticFindObject("/Script/UMG.TextBlock"), tree, FName(name))
    t:SetJustification(justify or 2) -- right
    t:SetShadowOffset({ X = 1, Y = 1 }) -- the HUD's text has a faint shadow at most
    t:SetShadowColorAndOpacity({ R = 0, G = 0, B = 0, A = 0.55 })
    local f = t.Font
    f.Size = size
    local fo = fontOf(which)
    if fo then f.FontObject = fo end
    if spacing then f.LetterSpacing = spacing end
    t:SetFont(f)
    t:SetColorAndOpacity({ SpecifiedColor = { R = COLOR[kind].R, G = COLOR[kind].G, B = COLOR[kind].B, A = 1 }, ColorUseRule = 0 })
    return t
end

local function build()
    local pc = UEHelpers.GetPlayerController()
    if not valid(pc) then return end
    local w = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, StaticFindObject("/Script/UMG.UserWidget"), pc)
    if not valid(w) or not valid(w.WidgetTree) then return end
    local tree = w.WidgetTree
    local canvas = StaticConstructObject(StaticFindObject("/Script/UMG.CanvasPanel"), tree, FName("PTOverlayRoot"))
    local box = StaticConstructObject(StaticFindObject("/Script/UMG.VerticalBox"), tree, FName("PTOverlayBox"))
    tree.RootWidget = canvas
    local slot = canvas:AddChildToCanvas(box)
    -- bottom right, above the game's own key hints there (the top right holds the quest list)
    slot:SetAnchors({ Minimum = { X = 1, Y = 1 }, Maximum = { X = 1, Y = 1 } })
    slot:SetAlignment({ X = 1, Y = 1 })
    slot:SetPosition({ X = -18, Y = -240 }) -- playtest: -90 still overlapped the HUD there
    slot:SetAutoSize(true)
    local n = { widget = w, cache = {}, lines = {} }
    local function add(t) box:AddChildToVerticalBox(t):SetHorizontalAlignment(3) end -- right
    n.label = text(tree, "PTVersion", 18, "label"); add(n.label)
    n.status = text(tree, "PTStatus", 16, "status"); add(n.status)
    n.arc = text(tree, "PTArc", 16, "status"); n.arc:SetVisibility(1); add(n.arc) -- "ARC 3.0 / 7.0": the device sits behind the seats in co-op (D12)
    -- rescue.lua's menu: a card on the left like the game's own (cream frame, dark panel, spaced caps kicker, big title)
    local B = StaticFindObject("/Script/UMG.Border")
    local SB = StaticFindObject("/Script/UMG.SizeBox")
    local frame = StaticConstructObject(B, tree, FName("PTCardFrame"))
    local inner = StaticConstructObject(B, tree, FName("PTCardInner"))
    frame:SetBrushColor({ R = COLOR.card.R, G = COLOR.card.G, B = COLOR.card.B, A = 0.8 })
    frame:SetPadding({ Left = 2, Top = 2, Right = 2, Bottom = 2 })
    inner:SetBrushColor({ R = 0.012, G = 0.012, B = 0.01, A = 0.88 })
    inner:SetPadding({ Left = 26, Top = 18, Right = 30, Bottom = 22 })
    local col = StaticConstructObject(StaticFindObject("/Script/UMG.VerticalBox"), tree, FName("PTCardBox"))
    frame:SetContent(inner); inner:SetContent(col)
    n.kicker = text(tree, "PTCardKicker", 13, "card", "small", 600, 0); col:AddChildToVerticalBox(n.kicker)
    n.kicker:SetText(FText("PACIFIC TOGETHER " .. common.MOD_VERSION))
    n.title = text(tree, "PTCardTitle", 44, "card", "title", 60, 0)
    col:AddChildToVerticalBox(n.title):SetPadding({ Left = 0, Top = 6, Right = 0, Bottom = 8 })
    n.panel = text(tree, "PTPanel", 18, "card", "body", nil, 0); col:AddChildToVerticalBox(n.panel)
    local cs = canvas:AddChildToCanvas(frame)
    cs:SetAnchors({ Minimum = { X = 0, Y = 0.3 }, Maximum = { X = 0, Y = 0.3 } })
    cs:SetAlignment({ X = 0, Y = 0 })
    cs:SetPosition({ X = 42, Y = 0 })
    cs:SetAutoSize(true)
    frame:SetVisibility(1)
    n.card = frame
    -- heal.lua's key hint under the crosshair, as the HUD's own prompts: the key in a cream outline box, then the action
    local row = StaticConstructObject(StaticFindObject("/Script/UMG.HorizontalBox"), tree, FName("PTHintRow"))
    local keyFrame = StaticConstructObject(B, tree, FName("PTHintKeyFrame"))
    local keyInner = StaticConstructObject(B, tree, FName("PTHintKeyInner"))
    keyFrame:SetBrushColor({ R = CREAM.R, G = CREAM.G, B = CREAM.B, A = 1 })
    keyFrame:SetPadding({ Left = 1, Top = 1, Right = 1, Bottom = 1 }) -- the HUD's key boxes: a thin outline, dark inside
    keyInner:SetBrushColor({ R = 0.004, G = 0.012, B = 0.016, A = 0.9 })
    keyInner:SetPadding({ Left = 5, Top = 1, Right = 5, Bottom = 1 })
    n.hintKey = text(tree, "PTHintKey", 18, "label", "body", nil, 1)
    keyFrame:SetContent(keyInner); keyInner:SetContent(n.hintKey)
    row:AddChildToHorizontalBox(keyFrame):SetVerticalAlignment(2) -- centre
    n.hint = text(tree, "PTHint", 18, "label", "body", nil, 0)
    row:AddChildToHorizontalBox(n.hint):SetPadding({ Left = 10, Top = 0, Right = 0, Bottom = 0 })
    local hs = canvas:AddChildToCanvas(row)
    hs:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    hs:SetAlignment({ X = 0.5, Y = 0 })
    hs:SetPosition({ X = 0, Y = 90 })
    hs:SetAutoSize(true)
    row:SetVisibility(1)
    n.hintRow, n.hintKeyBox = row, keyFrame
    n.vote = text(tree, "PTIntroVote", 18, "label", "body", nil, 0)
    local vs = canvas:AddChildToCanvas(n.vote)
    vs:SetAnchors({ Minimum = { X=1,Y=1 }, Maximum = { X=1,Y=1 } })
    vs:SetAlignment({X=1,Y=1})
    vs:SetPosition({X=-40,Y=-40})
    vs:SetAutoSize(true)
    n.vote:SetVisibility(1)
    -- radiomusic.lua's song transfer: a line and a thin bar like the HUD's health bar (cream outline, cream fill), above the feed
    n.progText = text(tree, "PTProgText", 14, "status", "small"); add(n.progText)
    local pFrame = StaticConstructObject(B, tree, FName("PTProgFrame"))
    local pInner = StaticConstructObject(B, tree, FName("PTProgInner"))
    local pTrack = StaticConstructObject(SB, tree, FName("PTProgTrack"))
    local pFill = StaticConstructObject(SB, tree, FName("PTProgFill"))
    local pBar = StaticConstructObject(B, tree, FName("PTProgBar"))
    pFrame:SetBrushColor({ R = CREAM.R, G = CREAM.G, B = CREAM.B, A = 0.6 })
    pFrame:SetPadding({ Left = 1, Top = 1, Right = 1, Bottom = 1 })
    pInner:SetBrushColor({ R = 0.004, G = 0.012, B = 0.016, A = 0.85 })
    pInner:SetPadding({ Left = 2, Top = 2, Right = 2, Bottom = 2 })
    pTrack:SetWidthOverride(PROG_W); pTrack:SetHeightOverride(8) -- 5 read as one cream line in a small window (2026-11-14)
    pFill:SetWidthOverride(0); pFill:SetHeightOverride(8)
    pBar:SetBrushColor({ R = CREAM.R, G = CREAM.G, B = CREAM.B, A = 1 })
    pFrame:SetContent(pInner); pInner:SetContent(pTrack); pTrack:SetContent(pFill); pFill:SetContent(pBar)
    pcall(function() pFill.Slot:SetHorizontalAlignment(1) end) -- left (0 is Fill: the bar showed full at any progress)
    box:AddChildToVerticalBox(pFrame):SetHorizontalAlignment(3)
    n.progText:SetVisibility(1); pFrame:SetVisibility(1)
    n.progFrame, n.progFill = pFrame, pFill
    for i = 1, LINES do
        n.lines[i] = text(tree, "PTFeed" .. i, 16, "info")
        n.lines[i]:SetVisibility(1)
        add(n.lines[i])
    end
    n.banner = text(tree, "PTBanner", 30, "warn"); n.banner:SetVisibility(1); add(n.banner) -- last child: "Paused by host"
    n.label:SetText(FText("Pacific Together " .. common.MOD_VERSION))
    n.builtAt = os.clock()
    local wd = UEHelpers.GetWorld() -- the widget lives as long as its world: the menu check holds for it
    n.menu = valid(wd) and UEHelpers.GetGameplayStatics():GetCurrentLevelName(wd, true):ToString() == "RB_MainMenu"
    -- nothing of it takes input or hit tests: the whole tree is HitTestInvisible
    box:SetVisibility(3); canvas:SetVisibility(3); w:SetVisibility(3)
    w:AddToViewport(Z)
    return n
end

local pausedAt, transitionOn = nil, false -- when the host last said it is paused (see M.hostPaused); a map transition hides the banner
local function set(t, key, value) -- only touch the widget when something changed
    if ui.cache[key] ~= value then ui.cache[key] = value; t:SetText(FText(value)) end
end

-- "%d" in the text is the running count of a coalesced burst, "{s}" its plural; without "%d" a repeat shows as "x3"
local function label(l)
    local t = l.fmt:gsub("{s}", l.n == 1 and "" or "s")
    local c, hit = t:gsub("%%d", tostring(l.n))
    if hit > 0 then return c end
    return l.n > 1 and (t .. "  x" .. l.n) or t
end

-- rescue.lua's menu, a few lines above the feed; nil hides it
local panelText
function M.panel(t) panelText = t end

local progText, progFrac
-- radiomusic.lua: "Receiving song: Name" and 0..1 while a custom song is on its way; nil hides it
function M.progress(t, frac) progText, progFrac = t, frac end

local hintText, introVote
function M.introVote(t) introVote=t end
function M.hint(t) hintText = t end -- a short key hint under the crosshair, "[H] Patch up Rex"; nil hides it

local function loc(key, fallback)
    local ok, lang = pcall(require, "lang")
    if ok and lang and lang.t then return lang.t(key) end
    return fallback
end

local function render()
    local now = os.clock()
    local vv = introVote and 3 or 1
    if ui.cache.vv ~= vv then ui.cache.vv = vv; ui.vote:SetVisibility(vv) end
    if introVote then set(ui.vote,"vote",introVote) end
    local hv = hintText and 3 or 1
    if ui.cache.hv ~= hv then ui.cache.hv = hv; ui.hintRow:SetVisibility(hv) end
    if hintText then
        local key, rest = hintText:match("^%[(.-)%]%s*(.*)$")
        set(ui.hintKey, "hintKey", key or "")
        local kv = key and 3 or 1
        if ui.cache.hkv ~= kv then ui.cache.hkv = kv; ui.hintKeyBox:SetVisibility(kv) end
        set(ui.hint, "hint", rest or hintText)
    end
    local gv = progText and 3 or 1
    if ui.cache.gv ~= gv then ui.cache.gv = gv; ui.progText:SetVisibility(gv); ui.progFrame:SetVisibility(gv) end
    if progText then
        local f = math.max(0, math.min(1, progFrac or 0))
        set(ui.progText, "prog", string.format("%s  %d%%", progText, math.floor(f * 100)))
        local w = math.floor(f * PROG_W + 0.5)
        if ui.cache.pw ~= w then ui.cache.pw = w; ui.progFill:SetWidthOverride(w) end
    end
    -- the version: in the main menu, shortly after a load and with the F9 card; the game's HUD has no standing labels
    local lv = (panelText or now - ui.builtAt < LABEL_S or ui.menu) and 3 or 1
    if ui.cache.lv ~= lv then ui.cache.lv = lv; ui.label:SetVisibility(lv) end
    local pnv = panelText and 3 or 1
    if ui.cache.pnv ~= pnv then ui.cache.pnv = pnv; ui.card:SetVisibility(pnv) end
    if panelText then
        -- first line the title (caps, the game's card style), the rest the body
        local head, body = panelText:match("^([^\n]*)\n?(.*)$")
        set(ui.title, "title", head:upper())
        set(ui.panel, "panel", body)
    end
    local pv = (pausedAt and now - pausedAt < 3 and not transitionOn) and 3 or 1
    if ui.cache.pv ~= pv then
        ui.cache.pv = pv
        ui.banner:SetVisibility(pv)
    end
    if pv == 3 then set(ui.banner, "banner", loc("overlay.paused", "Paused by host")) end
    for i = #feed, 1, -1 do if now - feed[i].t0 > LIFE then table.remove(feed, i) end end
    for i, t in ipairs(ui.lines) do
        local l = feed[math.max(1, #feed - LINES + 1) + i - 1] -- newest at the bottom, the last LINES shown
        local vis = l and 3 or 1
        if ui.cache["v" .. i] ~= vis then ui.cache["v" .. i] = vis; t:SetVisibility(vis) end
        if l then
            set(t, "t" .. i, label(l))
            if ui.cache["k" .. i] ~= l.kind then
                ui.cache["k" .. i] = l.kind
                local c = COLOR[l.kind] or COLOR.info
                t:SetColorAndOpacity({ SpecifiedColor = { R = c.R, G = c.G, B = c.B, A = 1 }, ColorUseRule = 0 })
            end
            -- no fade: the per-tick SetRenderOpacity crashed the host right after a guest joined (playtest 2026-10-21,
            -- AV in PenDriverPro+0x3160a56 reading 0x178, the same crash as the hands-on bot's)
        end
    end
end

-- feed ------------------------------------------------------------------------------------------------------------

local function push(fmt, kind, key, n)
    local now = os.clock()
    for _, l in ipairs(feed) do
        if now - l.t0 <= LIFE and ((key and l.key == key) or (not key and l.fmt == fmt and now - l.t0 < 3)) then
            if key then l.n = l.n + (n or 1); l.fmt = fmt end
            l.t0 = now
            return
        end
    end
    feed[#feed + 1] = { fmt = fmt, kind = kind or "info", key = key, n = n or 1, t0 = now }
    if #feed > LINES * 2 then table.remove(feed, 1) end
end

-- messages only during a session: post("Rex took %d item{s} from the trunk", "info", "loot.trunk", 2)
-- Quiet feed (owner request 2026-10-30): the game never narrates, so the feed keeps only what a player cannot see and needs
-- (the partner's loading, their own backpack and items, a resync); the rest (entered the car, picked up, repaired, anomaly hits,
-- objectives the game's own HUD shows) goes to the log. Session lines (joined, left, connection) are pushed directly and stay.
-- Mutation loudfeed: everything shows.
local KEEP = { "to load", "did not load", "death crate", "Backpack", "were lost", "resynced", "Controls reset", "Host is ", "patched",
    "heal", "full health", "Performance check" }
local KEEP_KEYS = { heal = true, perfcheck = true }
local LOUD = os.getenv("PT_MUTATE") == "loudfeed"
function M.post(fmt, kind, key, n)
    if not safety.active() then return end
    if not LOUD then
        local keep = key ~= nil and KEEP_KEYS[key] == true
        if not keep then
            for _, k in ipairs(KEEP) do if fmt:find(k, 1, true) then keep = true break end end
        end
        if not keep then log("PT|feed (quiet) %s", os.getenv("PT_MUTATE") == "nofeedfmt" and fmt or label({ fmt = fmt, n = n or 1 })); return end
    end
    push(fmt, kind, key, n)
end

-- the host's world is paused (Esc menu): pause.lua tells us every second; the label lapses 3 s after the last word
function M.hostPaused(on) pausedAt = on and os.clock() or nil end
-- transition.lua: the guest is on the host's loading screen or faded out (the host's world is paused while it spawns: no banner)
function M.transition(on) transitionOn = on end

-- the other player's name as this side knows it
function M.other()
    if hostName then return hostName end
    local a = next(names)
    if a and next(names, a) then return "A player" end -- several guests: ov.nameOf(pc) names the one meant
    return a or "Player"
end

-- false until a few seconds into a session: the first full state sync is not news
function M.settled() return sessionSince ~= nil and os.clock() - sessionSince > SETTLE end

function M.state() -- for tests: what the widget should hold
    return { label = "Pacific Together " .. common.MOD_VERSION, status = ui and ui.cache.status or "", lines = #feed, hint = hintText }
end

-- status ----------------------------------------------------------------------------------------------------------

local function playerStates(w)
    local out = {}
    local gs = w.GameState
    if valid(gs) then
        local a = gs.PlayerArray
        for i = 1, #a do if valid(a[i]) then out[#out + 1] = a[i] end end
    end
    return out
end

local function realName(ps)
    local n = common.displayPlayerName(ps)
    return not n:find("PT|", 1, true) and n ~= "" and n or nil
end

-- one player's name (3-4 players): x = a controller, a character or a PlayerState.PlayerId; M.other() when unknown
function M.nameOf(x)
    local ps
    if type(x) == "number" then
        local w = UEHelpers.GetWorld()
        for _, p in ipairs(valid(w) and playerStates(w) or {}) do if p.PlayerId == x then ps = p end end
    elseif valid(x) then ps = x.PlayerState end
    return valid(ps) and realName(ps) or M.other()
end

-- ARC energy, in run maps during a session: the guest's values are the host's (guestact.lua g.act.arc)
local function arcText()
    local screen = common.first("BP_Carpart_Internal_GobblerScreen_C")
    if not screen then return "" end
    local c, m = {}, {}
    screen:GetAnchorCharge(c, m)
    return string.format("ARC %.1f / %.1f", c.CurrentCharge, m.MaxCharge)
end
local function arc(show)
    local ok, str = pcall(arcText)
    str = (show and ok) and str or ""
    set(ui.arc, "arc", str)
    local v = str == "" and 1 or 3
    if ui.cache.av ~= v then ui.cache.av = v; ui.arc:SetVisibility(v) end
end
local function status()
    local mode = common.netMode()
    local w = UEHelpers.GetWorld()
    local s = package.loaded["session"]
    local join = s and s.join
    local connected, str = false, ""
    if mode == "listen" and valid(w) then
        local cur, kept, ping = {}, {}, 0
        for _, ps in ipairs(playerStates(w)) do
            local pc = ps:GetOwner()
            if valid(pc) and not pc:IsLocalController() then
                local n = realName(ps)
                if n then
                    cur[n] = true; ping = math.max(ping, ps.Ping * 4)
                    -- announced once its character exists: the PlayerState shows up while the guest still loads the map, and the line expired unseen
                    if names[n] or valid(pc.Pawn) then kept[n] = true end
                end
            end
        end
        local count = 0
        for n in pairs(cur) do count = count + 1 end
        for n in pairs(kept) do
            if not names[n] then
                push(n .. (seen[n] and " rejoined" or " joined"), "good")
                seen[n] = true
            end
        end
        for n in pairs(names) do if not cur[n] then push(n .. " left", "warn") end end
        names = kept
        if count > 0 then connected, str = true, string.format("Host \194\183 %d guest%s \194\183 %d ms", count, count == 1 and "" or "s", ping) end
    elseif mode == "client" or (join and s and s.wanted()) then
        local mine = valid(w) and UEHelpers.GetPlayerController()
        local host
        if mode == "client" and valid(w) and valid(mine) and valid(mine.PlayerState) then
            for _, ps in ipairs(playerStates(w)) do
                if ps:GetFullName() ~= mine.PlayerState:GetFullName() and realName(ps) then host = ps end
            end
            if host then
                hostName = realName(host)
                connected, str = true, string.format("Guest \194\183 %s \194\183 %d ms", hostName, mine.PlayerState.Ping * 4)
            end
        end
        if not connected then str = "Joining " .. tostring(join or "the host") .. "\226\128\166" end
        -- once this side has a character: during the map load the line expired unseen
        if connected and not greeted and valid(mine) and valid(mine.Pawn) then push("Connected to " .. hostName, "good"); greeted = true end
        if not connected then greeted = false end
        if not connected and wasConnected then push("Connection lost, rejoining", "warn") end
    end
    if connected then sessionSince = sessionSince or os.clock() else sessionSince, hostName = nil, nil end
    wasConnected = connected
    set(ui.status, "status", str)
    local v = str == "" and 1 or 3
    if ui.cache.sv ~= v then ui.cache.sv = v; ui.status:SetVisibility(v) end
    arc(connected and valid(w) and not UEHelpers.GetGameplayStatics():GetCurrentLevelName(w, true):ToString():find("Garage", 1, true))
end

-- High-Z interactive Cancel / Return-to-Menu overlay (Z=25000, above LoadingScreen Z=20000) shown ONLY while
-- the guest is connecting, reconnecting, or waiting for host — guarantees the player can never get stuck on loading!
local cancelUI = nil
local cancelCursorOn = false
local function destroyCancelUI()
    if cancelUI then
        pcall(function() if valid(cancelUI.w) then cancelUI.w:RemoveFromParent() end end)
        cancelUI = nil
    end
    if cancelCursorOn then
        cancelCursorOn = false
        pcall(function()
            local pc = UEHelpers.GetPlayerController()
            if valid(pc) and not ui.menu then
                pc.bShowMouseCursor = false
                StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):SetInputMode_GameOnly(pc)
            end
        end)
    end
end
local function updateCancelUI()
    local s = package.loaded["session"]
    local tr = package.loaded["transition"]
    local cs = s and s.connectState and s.connectState() or nil
    local ts = tr and tr.state and tr.state() or nil
    local waiting = (cs and cs.active) or (ts and ts.phase == "load")
    if not waiting then
        if cancelUI then destroyCancelUI() end
        return
    end
    local pc = UEHelpers.GetPlayerController()
    if not valid(pc) then return end
    -- ESC key immediately cancels connecting / returns to main menu
    local escPressed = false
    pcall(function() escPressed = pc:WasInputKeyJustPressed({ KeyName = FName("Escape") }) == true end)
    if escPressed then
        destroyCancelUI()
        if s and s.cancelConnect then s.cancelConnect(loc("overlay.cancelled", "Connection cancelled")) end
        return
    end
    if not cancelUI or not valid(cancelUI.w) or not cancelUI.w:IsInViewport() then
        local w = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, StaticFindObject("/Script/UMG.UserWidget"), pc)
        if not valid(w) or not valid(w.WidgetTree) then return end
        local tree = w.WidgetTree
        local canvas = StaticConstructObject(StaticFindObject("/Script/UMG.CanvasPanel"), tree, FName("PTCancelRoot"))
        tree.RootWidget = canvas
        local B = StaticFindObject("/Script/UMG.Border")
        local frame = StaticConstructObject(B, tree, FName("PTCancelFrame"))
        local inner = StaticConstructObject(B, tree, FName("PTCancelInner"))
        frame:SetBrushColor({ R = CREAM.R, G = CREAM.G, B = CREAM.B, A = 0.85 })
        frame:SetPadding({ Left = 1, Top = 1, Right = 1, Bottom = 1 })
        inner:SetBrushColor({ R = 0.012, G = 0.014, B = 0.012, A = 0.90 })
        inner:SetPadding({ Left = 20, Top = 10, Right = 20, Bottom = 10 })
        local row = StaticConstructObject(StaticFindObject("/Script/UMG.HorizontalBox"), tree, FName("PTCancelRow"))
        local info = text(tree, "PTCancelInfo", 15, "info", "body", 60, 0)
        row:AddChildToHorizontalBox(info):SetVerticalAlignment(2)
        local btn = StaticConstructObject(StaticFindObject("/Script/UMG.Button"), tree, FName("PTCancelBtn"))
        local btnTxt = text(tree, "PTCancelBtnTxt", 14, "warn", "small", 200, 1)
        btnTxt:SetText(FText(loc("overlay.cancel_btn", "[ESC]  CANCEL")))
        btn:SetContent(btnTxt)
        btn:SetBackgroundColor({ R = 0.14, G = 0.06, B = 0.02, A = 0.95 })
        local bSlot = row:AddChildToHorizontalBox(btn)
        bSlot:SetVerticalAlignment(2); bSlot:SetPadding({ Left = 18, Top = 0, Right = 0, Bottom = 0 })
        frame:SetContent(inner); inner:SetContent(row)
        local slot = canvas:AddChildToCanvas(frame)
        slot:SetAnchors({ Minimum = { X = 0.5, Y = 1 }, Maximum = { X = 0.5, Y = 1 } })
        slot:SetAlignment({ X = 0.5, Y = 1 })
        slot:SetPosition({ X = 0, Y = -48 })
        slot:SetAutoSize(true)
        w:AddToViewport(25000)
        cancelUI = { w = w, info = info, btn = btn, lastStr = "" }
        if not cancelCursorOn then
            cancelCursorOn = true
            pcall(function() pc.bShowMouseCursor = true end)
        end
    end
    -- Check clickable button press
    local clicked = false
    pcall(function() clicked = valid(cancelUI.btn) and cancelUI.btn:IsPressed() == true end)
    if clicked then
        destroyCancelUI()
        if s and s.cancelConnect then s.cancelConnect(loc("overlay.cancelled", "Connection cancelled")) end
        return
    end
    local msg
    if cs and cs.active then
        local verb = cs.retrying and loc("overlay.reconnecting", "Reconnecting to host") or loc("overlay.connecting", "Connecting to host")
        msg = string.format("%s...  %d / %d %s", verb, math.floor(cs.elapsed), math.floor(cs.max), loc("overlay.sec", "s"))
    else
        msg = loc("overlay.waiting_host", "Waiting for host to load...")
    end
    if cancelUI.lastStr ~= msg then
        cancelUI.lastStr = msg
        cancelUI.info:SetText(FText(msg))
    end
end

-- A map change frees the widget with its world, and a call on the dead handle crashed the game (AV in a guest's zone load):
-- let go of it before the load and build a fresh one once the new world is up.
local tick, loading = 0, nil
RegisterLoadMapPreHook(function()
    pcall(function() if ui then ui.widget:RemoveFromParent() end end)
    destroyCancelUI()
    ui, loading = nil, os.clock()
end)
RegisterLoadMapPostHook(function() loading = nil end)

local function update()
    if loading and os.clock() - loading < 30 then return end
    if ui == nil or not valid(ui.widget) or not ui.widget:IsInViewport() then
        ui = build()
        log("PT|overlay built=%s", tostring(ui ~= nil))
        if not ui then return end
        tick = 0
    end
    tick = tick + 1
    if tick % 5 == 1 then status() end
    pcall(updateCancelUI)
    render()
end

LoopInGameThreadWithDelay(100, function()
    local ok, err = pcall(update)
    if not ok then log("PT|error overlay %s", tostring(err)) end
end)

return M
