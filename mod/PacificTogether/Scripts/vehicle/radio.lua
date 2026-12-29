-- PT6 radio: the in-car radio and the garage stereo work for the guest like for the host; both hear the same music.
-- The host is authoritative (same pattern as guestact.lua: intents up, state down).
--   g.radio.i     guest -> host  intent: gs/cr/vol=<value> (what the guest's own radio part or stereo just did), skip=<dir>@gs|cr
--                 (the radio component's ChangeChannel), miss=<track key> (the guest cannot play that custom file), resync=1
--   g.radio.s     host -> guests state: gs, cr, vol, trk=<track key>, r=1 (restart: both start the track now). Sent on every change,
--                 when a guest arrives, after a map load and as a 5 s heartbeat (a rejected intent is corrected by it)
--   g.radio.have  guest -> host: the custom music files the guest has (lower-case file names, "|" separated)
-- Track key: "B:<object name>" for the game's own tracks, "L:<lower-case file name>" for the player's custom files (MusicTrack with an
-- ExternalUrl). Track keys retain filenames; negotiated file offers additionally verify the song's SHA-256.
-- Updated peers transfer the current custom file to a verified cache. With older peers a missing file is skipped until both have it.
-- With older peers the host skips an unavailable custom song; the guest follows the host's selection.
-- Playing a chosen track: the game's SkipTrack picks a random entry of RadioPlaylist (not the last, which is the current track),
-- moves it to the end and drops every copy of it. So the front entries are all set to the wanted track for one SkipTrack, then the list
-- is restored from DefaultRadioPlaylist with the wanted track last (docs/spikes/PT6-radio.md).
-- Position inside a track cannot be set from Lua (no seek in the Wwise Blueprint API): a restart (r=1) starts the same track on both
-- sides at the same moment after a join and a map load; between those both sides start tracks within a message of each other.
-- Inert outside a session.
local UEHelpers = require("UEHelpers")
local common = require("common")
local net = require("net")
local log = common.log
local music = require("radiomusic")

local M = {}
local MUT = os.getenv("PT_MUTATE")
if MUT == "noradio" or MUT == "nofeel" then
    log("PT|radio disabled (mutation %s)", MUT)
    return M
end

local first = common.first
local function valid(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function now()
    local s, p = {}, {}
    UEHelpers.GetGameplayStatics():GetAccurateRealTime(s, p)
    return s.Seconds + p.PartialSeconds
end
local function mode() return common.netMode() end
local function isHost() return mode() == "listen" and #net.guests() > 0 end
local function isGuest() return mode() == "client" end
local function split(s) local t = {} for x in (s .. "\t"):gmatch("([^\t]*)\t") do t[#t + 1] = x end return t end
local function parse(data)
    local t = {}
    for _, f in ipairs(split(data)) do
        local k, v = f:match("^(%w+)=(.*)$")
        if k then t[k] = v end
    end
    return t
end
local function pack(t)
    local r = {}
    for k, v in pairs(t) do r[#r + 1] = k .. "=" .. tostring(v) end
    table.sort(r)
    return table.concat(r, "\t")
end

-- tracks ---------------------------------------------------------------------------------------------------------------

local function keyOf(t)
    if not valid(t) then return nil end
    local url = t.ExternalUrl:ToString()
    if url ~= "" then return "L:" .. (url:match("([^/\\]+)$") or url):lower() end
    return "B:" .. t:GetFName():ToString()
end
local function isCustom(k) return k ~= nil and k:sub(1, 2) == "L:" end

local function musicManager() return first("BP_MusicManager_C") end
-- the track that plays (the last entry of the playlist while the audio engine runs; headless has no current track)
local function curKey(mm)
    local ok, k = pcall(function()
        local c = mm:CurrentRadioTrack()
        return valid(c) and keyOf(c) or nil
    end)
    return ok and k or nil
end
local function findTrack(mm, key)
    local found
    pcall(function()
        mm.RadioPlaylist:ForEach(function(_, e) local o = e:get(); if not found and keyOf(o) == key then found = o end end)
        if not found then
            for _, o in ipairs(FindAllOf("MusicTrack") or {}) do if keyOf(o) == key then found = o; break end end
        end
    end)
    return found
end
-- The game makes a custom file's MusicTrack only when it is about to play it (the guest's list grew one by one, playtest 2026-10-31,
-- and the host skipped every custom track as "lacking"), and in custom-music mode its SkipTrack picks from its own library, not
-- from the playlist (a track object made in Lua was never started, in either radio mode; live test 2026-11-01). So for a custom
-- file the guest lets its game play any custom file of its own as a carrier, points that track at the host's file and opens the file
-- in the game's media player (ExternalMediaPlayer, what the radio plays custom files through): see guestFollow.
local dirOf -- the music folder as the game writes it in ExternalUrl ("file://C:/.../Custom/Radio/")
local function musicDir()
    if dirOf then return dirOf end
    for _, o in ipairs(FindAllOf("MusicTrack") or {}) do
        -- the game's own library tracks only: a lent built-in carries the fallback folder below
        local ok, url = pcall(function()
            return valid(o) and o:GetOuter():GetClass():GetFName():ToString() == "DirectoryMusicLibrarySource" and o.ExternalUrl:ToString() or ""
        end)
        local d = ok and url:match("^(.*[/\\])[^/\\]+$")
        if d then dirOf = d; return d end
    end
    -- none loaded yet: the game's own custom radio folder of an installed game
    local la = os.getenv("LOCALAPPDATA")
    return la and ("file://" .. la:gsub("\\", "/") .. "/PenDriverPro/Custom/Radio/") or nil
end
-- No custom track of the game's own to carry the host's file (right after joining the game has made none, and a skip lands on a
-- built-in most of the time; live test 2026-11-01): one of the game's built-in tracks is lent instead. Pointed at a file, it plays
-- that file through the media player and not its Wwise music (live test 2026-11-01, owner heard only the file). It gets its own
-- music back as soon as the game moves on from it (guestFollow).
local carrier, carrierText
local hostTitle, hostArtist
local function toCustom(mm, url, key)
    local cur = mm:CurrentRadioTrack()
    local pl = mm.DefaultRadioPlaylist
    local t = pl[1]
    if valid(cur) and t:GetAddress() == cur:GetAddress() then t = pl[2] end
    carrier = t
    carrierText = {title=t.Title:ToString(),artist=t.Artist:ToString()}
    t.Title=FText(hostTitle or key:sub(3));t.Artist=FText(hostArtist or "")
    t.ExternalUrl = url
    mm.RadioPlaylist = mm.DefaultRadioPlaylist
    local p = mm.RadioPlaylist
    for i = 1, p:GetArrayNum() - 1 do p[i] = t end
    mm:SkipTrack(1)
    log("PT|radio guest on a built-in track: %s lent to the host's file", t:GetFName():ToString())
end
-- the player's url of a file with accents does not read back byte for byte (live test 2026-11-01: "Coração" reopened every
-- 0.7 s, restarting the song): compared without case and without the non-ASCII bytes
local function sameUrl(a, b)
    local function norm(x) return (x:lower():gsub("[\128-\255]", "")) end
    return norm(a) == norm(b)
end
local function haveList() -- custom files this copy knows (library scan results and anything in the playlists)
    local set = {}
    for _, o in ipairs(FindAllOf("MusicTrack") or {}) do
        local k = valid(o) and keyOf(o)
        if k and isCustom(k) then set[k] = true end
    end
    return set
end

-- play a chosen track now: see the header. `done` waits for the game to start it, then restores the list.
local playing -- { key, at, mm, tries }
-- In the game's custom-music mode SkipTrack draws from the player's own library as well as from the playlist (playtest 2026-11-15: the
-- guest hopped through 4-12 of its own songs before the wanted track came up; live test 2026-11-16: the share of wrong draws is
-- library/(library+playlist)). It cannot be steered, so a wrong draw is retried at once with the radio muted: the wanted track comes up
-- after a second or two without the other songs being heard.
local savedVol
local function hasLibrary(mm)
    local ok, n = pcall(function() return mm:GetNumLocalFilesScanned() end)
    return ok and (tonumber(n) or 0) > 0
end
local function quiet(mm, on)
    pcall(function()
        if on and not savedVol then savedVol = mm.MusicVolume; mm:SetRadioVolume(0)
        elseif not on and savedVol then mm:SetRadioVolume(savedVol); savedVol = nil end
    end)
end
local function playTrack(mm, key, tries)
    local t = findTrack(mm, key)
    if not t then return false end
    if not tries and MUT ~= "noquietretry" and hasLibrary(mm) then quiet(mm, true) end
    local pl = mm.RadioPlaylist
    local n = pl:GetArrayNum()
    if n < 3 then mm.RadioPlaylist = mm.DefaultRadioPlaylist; pl = mm.RadioPlaylist; n = pl:GetArrayNum() end
    for i = 1, n - 1 do pl[i] = t end
    mm:SkipTrack(1)
    playing = { key = key, at = now(), mm = mm, t = t, tries = tries or 1 }
    log("PT|radio play %s", key)
    return true
end
local failed = {} -- guest: custom key -> when the game did not start it (made track): not tried again until the host moves on
local function finishPlay()
    local p = playing
    if not p then return end
    local mm = p.mm
    if not valid(mm) then playing = nil; quiet(musicManager(), false); return end
    local k = curKey(mm)
    -- the game picks it a moment after SkipTrack (0.2-0.4 s)
    if k ~= p.key and now() - p.at < (MUT == "noquietretry" and 4 or 1) then return end
    if k ~= p.key and p.tries < 20 and MUT ~= "noquietretry" and hasLibrary(mm) and not isCustom(p.key) then
        playing = nil
        if not playTrack(mm, p.key, p.tries + 1) then quiet(mm, false) end
        return
    end
    playing = nil
    quiet(mm, false)
    pcall(function()
        mm.RadioPlaylist = mm.DefaultRadioPlaylist
        local pl, n = mm.RadioPlaylist, mm.RadioPlaylist:GetArrayNum()
        local at = n
        for i = 1, n do if keyOf(pl[i]) == p.key then at = i; break end end
        pl[at] = pl[n]
        pl[n] = p.t -- the current track is last
    end)
    log("PT|radio played %s now=%s after %d", p.key, tostring(k), p.tries)
    -- a made track the game would not start: its SkipTrack picked another file and the 5 s resync tried again, so the guest's
    -- song changed every 5 s (live test 2026-11-01). Tell the host it cannot play here; the host skips it.
    if k ~= p.key and isCustom(p.key) and mode() == "client" then
        failed[p.key] = now()
        net.toHost("g.radio.i", pack({ miss = p.key }))
        log("PT|radio could not start %s, told the host", p.key)
    end
end

-- radios (gs garage stereo, cr car radio, vol volume) -------------------------------------------------------------------

local function introCar() return first("BP_PlayerCar_Intro_C") end
local function radioState()
    local mm, cm = musicManager(), first("BP_CarManager_C")
    if not mm or not cm then return end
    local okI, isInt = pcall(function() return mm:IsPlayingInterstitial() == true end)
    local intro = introCar()
    local icr = nil
    if valid(intro) then
        local okR, rs = pcall(function() return intro.radioState == true end)
        if okR then icr = rs and 1 or 0 end
    end
    return {
        gs = mm.GarageStereoOn and 1 or 0,
        cr = cm.CarState_RadioOnOff and 1 or 0,
        icr = icr,
        vol = math.floor(mm.MusicVolume * 100 + 0.5),
        int = (okI and isInt) and 1 or 0,
    }, mm, cm
end
local function applyRadio(k, v, mm, cm)
    if k == "gs" then
        mm:SetGarageStereoOn(v == 1)
        local st = first("BP_Garage_Stereo_01_C")
        if st then
            pcall(function() if v == 1 then st:TurnStereoVisualsOn(true) else st:TurnStereoVisualsOff(true) end end)
            pcall(function() st:UpdateIcon() end)
        end
    elseif k == "cr" then
        cm:SetCarRadioOnOffState(v == 1, true)
    elseif k == "icr" then
        local intro = introCar()
        if valid(intro) then
            pcall(function()
                intro.radioState = (v == 1)
                intro:ElectronicUpdate_Radio()
            end)
        end
        pcall(function() cm:SetCarRadioOnOffState(v == 1, true) end)
    elseif k == "vol" then
        mm:SetRadioVolume(v / 100)
    end
end
local function applyPairs(t, mm, cm)
    local s = radioState()
    for _, k in ipairs({ "gs", "cr", "icr", "vol" }) do
        local v = tonumber(t[k])
        if v and s[k] ~= v then
            local ok, err = pcall(applyRadio, k, v, mm, cm)
            if not ok then log("PT|error radio %s %s", k, tostring(err)) end
            log("PT|radio %s=%d applied", k, v)
        end
    end
end

local last = {}        -- gs/cr/vol as last sent or received
local lastTrk          -- host: the track last sent
local hostKey          -- guest: the host's latest track
local hostFreq, lastFreq = 98.7, nil
local hostInterstitial, prevInterstitial = false, false
local missed = {}      -- guest: keys already reported missing
local guestMapGraceUntil = 0 -- guest: suppress stale map-init diff intents right after map travel!

local function oddFreq(f)
    local n = math.floor((tonumber(f) or 98.7) * 10 + 0.5)
    if n % 2 == 0 then n = n + 1 end
    if n < 881 then n = 881 elseif n > 1079 then n = 1079 end
    return n / 10
end
local function stepFreq(cur, dir)
    local delta = (2.0 + math.random() * 2.0) * (dir < 0 and -1 or 1)
    local nextF = (cur or 98.7) + delta
    if nextF > 107.9 then nextF = 88.1 + delta * 0.5
    elseif nextF < 88.1 then nextF = 107.9 - delta * 0.5 end
    return oddFreq(nextF)
end
local freqWidgets, freqScanAt = {}, 0
RegisterLoadMapPreHook(function() freqWidgets, freqScanAt = {}, 0 end)
local function trackWidget(w)
    if valid(w) then freqWidgets[w:GetAddress()] = w end
end
local function isRadioInterstitialNow()
    if hostInterstitial then return true end
    local ok, amb = pcall(function()
        local d = first("BP_DialogueManager_C")
        local seq = valid(d) and d.CurrentlyPlayingSequence
        if valid(seq) then
            local fn = seq:GetFullName()
            if fn:find("/VO/Ambient/", 1, true) then return true end
        end
        return false
    end)
    return ok and amb == true
end

local function applyFreqWidgets(snap)
    local tNow = now()
    if tNow - freqScanAt > 1.0 then
        freqScanAt = tNow
        for _, w in ipairs(FindAllOf("UMG_HighlightRadioWidget_C") or {}) do trackWidget(w) end
    end
    local showQ = isGuest() and isRadioInterstitialNow()
    for addr, w in pairs(freqWidgets) do
        if not valid(w) then
            freqWidgets[addr] = nil
        else
            pcall(function()
                if hostFreq then
                    local tc = tonumber(w.targetChannel)
                    if not tc or math.abs(tc - hostFreq) > 0.05 then
                        w.targetChannel = hostFreq
                    end
                    if snap then
                        w.currentChannel = hostFreq
                    end
                end
                if isGuest() and valid(w.CurrentTrackText) then
                    if showQ then
                        w.CurrentTrackText:SetText(FText("???"))
                    elseif prevInterstitial and not showQ then
                        pcall(function() w:OnChannelExternallyChanged() end)
                    end
                end
            end)
        end
    end
    prevInterstitial = showQ
end
local function reportMiss(key)
    if now() - (missed[key] or -math.huge) < 50 then return end -- the host forgets a miss after 60 s
    missed[key] = now()
    net.toHost("g.radio.i", pack({ miss = key }))
    log("PT|radio cannot play %s here, told the host", key)
end

-- Guest: every half second, bring the radio to the host's track and fix only what differs (live tests 2026-11-01: reacting to
-- messages lost the host's song whenever the guest's game moved on or reopened its own file by itself).
local hostPos, hostPosAt, hostPosKey, seekAt = nil, 0, nil, 0
-- The song position (custom files only: the media player has Seek, the Wwise tracks have none). The guest opens the file when it has
-- it, mostly after the host started, so it jumps to the host's position (+ the time the message took) when it is off by 0.8 s.
local function mediaMs(mm)
    if not PTNative_MediaTime then return nil end
    local ok, ms = pcall(function() local mp = mm.ExternalMediaPlayer; return valid(mp) and mp:IsPlaying() and PTNative_MediaTime(mp:GetAddress()) end)
    return ok and ms and ms >= 0 and ms or nil
end
local function syncPosition(mm, want)
    if MUT == "noseek" or not PTNative_MediaSeek or hostPosKey ~= want or now() - hostPosAt > 12 or now() - seekAt < 2.5 then return end
    local mp = mm.ExternalMediaPlayer
    if not valid(mp) or not mp:IsPlaying() then return end
    local rttMs = 0
    pcall(function()
        local ov = package.loaded.overlay
        if ov and ov.rtt then rttMs = tonumber(ov.rtt()) or 0 end
    end)
    local mine = PTNative_MediaTime(mp:GetAddress())
    local expect = math.max(0, hostPos + (now() - hostPosAt) * 1000 + rttMs * 0.5)
    -- Adaptive high-ping threshold: tight (650 ms) on LAN, jitter-tolerant under 200-500 ms RTT so playback never stutters
    local thresh = math.max(650, math.min(1800, 500 + rttMs * 1.25))
    if mine >= 0 and math.abs(mine - expect) > thresh then
        seekAt = now()
        PTNative_MediaSeek(mp:GetAddress(), math.floor(expect))
        log("PT|radio seek %s %d -> %d ms (rtt=%d)", want, mine, math.floor(expect), math.floor(rttMs))
    end
end
local followAt, actAt, holdUntil, openAt, openKey, restartNext = 0, 0, 0, 0, nil, false
local mutedManager
local function holdSongFinished(mm, enabled)
    if mutedManager and (not enabled or not valid(mm) or mutedManager:GetAddress() ~= mm:GetAddress()) then
        if valid(mutedManager) and PTNative_Unmute then PTNative_Unmute(mutedManager:GetAddress()) end
        mutedManager = nil
    end
    if enabled and not mutedManager and valid(mm) and PTNative_Mute then
        if PTNative_Mute(mm:GetAddress(), "OnSongFinished") then mutedManager = mm end
    end
end
local function stopBuiltin(mm)
    -- Stop fires OnSongFinished and replaces the carrier; Pause keeps the host's file selected.
    local tp = mm.MusicTrackPlayer
    if tp and valid(tp.AudioEvent) and valid(tp.PlaybackSource) then tp.AudioEvent:ExecuteAction(1, tp.PlaybackSource:GetOwner(), 0, 300, 4) end
end
local function guestFollow(mm)
    local want = hostKey
    -- the guest's game never moves on by itself: in custom-music mode its own next song is one of its library files (the host's next
    -- track arrives within a moment and is played then)
    holdSongFinished(mm, want ~= nil and MUT ~= "nohold")
    if not want or playing or now() < holdUntil or now() - followAt < 0.5 then return end
    followAt = now()
    if carrier and now() - actAt > 3 then
        local cur = mm:CurrentRadioTrack()
        if not (valid(cur) and cur:GetAddress() == carrier:GetAddress()) then
            pcall(function() carrier.ExternalUrl = "" end)
            if carrierText then carrier.Title=FText(carrierText.title);carrier.Artist=FText(carrierText.artist) end
            carrier = nil
            carrierText = nil
        end
    end
    if not isCustom(want) then
        if curKey(mm) ~= want and now() - actAt > 3 then
            actAt = now()
            if not playTrack(mm, want) then reportMiss(want) end
        end
        restartNext = false
        return
    end
    if now() - (failed[want] or -math.huge) < 50 then return end -- cannot play it here: the host skips it
    local d = musicDir()
    local name = want:sub(3) -- "L:<file>": lower case, Windows does not mind
    local shared = music.enabled and net.hostSupports("music-files")
    local url
    if shared then url = music.url(want, d and (d .. name))
    elseif d then url = d .. name end
    if not url then
        if shared then
            -- Keep the previous song from playing over the host's new selection while its file arrives.
            local mp = mm.ExternalMediaPlayer
            if valid(mp) then mp:Pause() end
            stopBuiltin(mm)
        end
        return
    end
    -- Lua's io.open takes the ANSI code page: a name with accents never opens, so those are left to the IsPlaying check below
    if not shared and not name:find("[\128-\255]") then
        local f = io.open((d:gsub("^file:/*", "")) .. name, "rb")
        if not f then failed[want] = now(); reportMiss(want); return end
        f:close()
    end
    local cur = mm:CurrentRadioTrack()
    if not valid(cur) or cur.ExternalUrl:ToString() == "" then
        -- a built-in track plays through Wwise and the media player stays silent under it: first onto a custom carrier
        if now() - actAt > 8 then actAt = now(); toCustom(mm, url, want) end -- each lend skips a track: every 2 s hopped through songs (2026-11-15)
        return
    end
    -- a lent built-in still starts its own Wwise music next to the file (live test 2026-11-01, "1964" under the host's song):
    -- stopped, also after the game starts it again (radio off and on)
    if carrier and cur:GetAddress() == carrier:GetAddress() then
        stopBuiltin(mm)
    end
    -- the carrier is the host's file from now on, so whatever the game reopens later (radio off and on, garage and car) is right too
    -- shortcut: the guest's library entry for the carrier file points at the host's file until the game makes it again
    if not sameUrl(cur.ExternalUrl:ToString(), url) then cur.ExternalUrl = url end
    local title=hostTitle or want:sub(3)
    local metaChanged = false
    if cur.Title:ToString()~=title then cur.Title=FText(title); metaChanged = true end
    if cur.Artist:ToString()~=(hostArtist or "") then cur.Artist=FText(hostArtist or ""); metaChanged = true end
    if metaChanged then
        for _, w in pairs(freqWidgets) do
            if valid(w) then pcall(function() w:OnChannelExternallyChanged() end) end
        end
    end
    local mp = mm.ExternalMediaPlayer
    if restartNext or not sameUrl(mp:GetUrl():ToString(), url) then
        mp:OpenUrl(url)
        openAt, openKey, restartNext = now(), want, false
        log("PT|radio opened %s", want)
        seekAt = 0
    elseif openKey == want and now() - openAt > 4 and now() - openAt < 15 and not mp:IsPlaying() then
        failed[want], openKey = now(), nil -- the file did not start (an accented name the game cannot open)
        reportMiss(want)
    end
    syncPosition(mm, want)
end
local guestHave = {}   -- host: guest controller name -> set of custom keys
local denied = {}      -- host: custom keys a guest said it cannot play
local skipAt, skipN = 0, 0
local lastGuests, hbAt, resyncAt = 0, 0, nil
local haveSent, haveAt = "", 0
if music.enabled then
    music.ready = function() resyncAt = now() + 0.5 end
    music.offered = function(key) failed[key], missed[key] = nil, nil end
    music.failed = function(key) failed[key] = now(); reportMiss(key) end
end

-- a custom track the guest lacks: the host skips it (rate limited) until a shared one plays
local function lacking(k)
    if not isCustom(k) then return false end
    -- only a file the guest said it cannot play, for a minute (it may have been still loading), and never one it has: its
    -- have-list holds just the tracks its game has loaded so far (see makeTrack)
    if not denied[k] or now() - denied[k] > 60 then return false end
    for _, pc in ipairs(net.guests()) do
        local set = guestHave[pc:GetFullName()]
        if set and set[k] then return false end
    end
    return true
end

-- Native Wwise AK::SoundEngine query & seek for built-in radio tracks (wwise.cpp).
-- Keep the latest host Wwise position so newly started tracks seek into millisecond unison immediately (~350 ms threshold + half-RTT).
local hostWpos, hostWev, hostWposAt, hostWposKey, wseekAt = nil, nil, 0, nil, 0
local akCache, akOwnerAddr = nil, nil
RegisterLoadMapPreHook(function() akCache, akOwnerAddr, hostWpos, hostWev, hostWposKey = nil, nil, nil, nil, nil end)
local function wwiseInfo(mm)
    if not (PTNative_WwiseAvailable and PTNative_WwiseAvailable()) or not valid(mm) then return nil end
    local mmAddr = mm:GetAddress()
    local ak = (akOwnerAddr == mmAddr and valid(akCache)) and akCache or nil
    if ak then
        local list = PTNative_AkPlaying(ak:GetAddress())
        if not list or list == "" then ak = nil end
    end
    if not ak then
        pcall(function()
            for _, c in ipairs(FindAllOf("AkComponent") or {}) do
                if valid(c) and valid(c:GetOwner()) and c:GetOwner():GetAddress() == mmAddr then
                    local list = PTNative_AkPlaying(c:GetAddress())
                    if list and list ~= "" then ak, akCache, akOwnerAddr = c, c, mmAddr; break end
                end
            end
        end)
    end
    if not ak then return nil end
    local addr = ak:GetAddress()
    local list = PTNative_AkPlaying(addr)
    for pid, ev in list:gmatch("(%d+) (%d+)") do
        local p, e = tonumber(pid), tonumber(ev)
        local ms = p and PTNative_AkPos(p)
        if ms and ms >= 0 then return ms, e, addr, p end
    end
    return nil
end
local function syncWwisePosition(mm, want)
    if MUT == "noseek" or not PTNative_AkSeek or not hostWpos or not hostWev or hostWposKey ~= want then return end
    if isCustom(want) or curKey(mm) ~= want or now() - hostWposAt > 12 or now() - wseekAt < 2.0 then return end
    local localMs, localEv, addr, pid = wwiseInfo(mm)
    if not (localMs and addr and localEv == hostWev) then return end
    local rttMs = 0
    pcall(function()
        local ov = package.loaded.overlay
        if ov and ov.rtt then rttMs = tonumber(ov.rtt()) or 0 end
    end)
    local targetMs = math.floor(hostWpos + (now() - hostWposAt) * 1000 + rttMs * 0.5)
    if targetMs >= 0 and math.abs(localMs - targetMs) > 350 then
        wseekAt = now()
        local r = PTNative_AkSeek(hostWev, addr, targetMs, pid or 0)
        if r == 1 then log("PT|radio wwise seek %s %d -> %d ms (drift=%d)", want, localMs, targetMs, localMs - targetMs) end
    end
end

local function sendState(s, mm, restartKey, all)
    local t = {}
    for k, v in pairs(s) do if all or last[k] ~= v then t[k] = v end end
    for k, v in pairs(s) do last[k] = v end
    local k = restartKey or curKey(mm)
    if k and not lacking(k) then
        t.trk = k; lastTrk = k
        local track=mm:CurrentRadioTrack()
        if isCustom(k) then
            t.pos = mediaMs(mm)
        else
            local wms, wev = wwiseInfo(mm)
            if wms and wev then t.wpos = wms; t.wev = wev end
        end
        if valid(track) then
            t.title=track.Title:ToString():gsub("%c"," "):sub(1,1024)
            t.artist=track.Artist:ToString():gsub("%c"," "):sub(1,1024)
        end
    end -- a custom file the guest lacks is never announced
    if restartKey then t.r = 1 end
    if hostFreq then
        local fs = string.format("%.1f", hostFreq)
        if all or lastFreq ~= fs then t.freq = fs; lastFreq = fs end
    end
    if next(t) then
        net.toGuests("g.radio.s", pack(t))
        log("PT|radio sent %s", pack(t):gsub("\t", ";"))
    end
end

-- guest -> host intents -------------------------------------------------------------------------------------------------

net.on("g.radio.i", function(pc, data)
    if mode() ~= "listen" then return end
    local t = parse(data)
    local s, mm, cm = radioState()
    if not s then return end
    applyPairs(t, mm, cm)
    if t.skip then
        local d, which = t.skip:match("^(%-?%d+)@(%a+)$")
        d = tonumber(d)
        if d and (d == 1 or d == -1) then
            local rc
            if which == "gs" then local st = first("BP_Garage_Stereo_01_C"); rc = st and st.BP_RadioComponent
            elseif which ~= "intro" then
                -- the radio part on the car (a loose copy without a parent exists too and does nothing)
                for _, c in ipairs(FindAllOf("BP_CarPart_Internal_Radio_C") or {}) do
                    if valid(c) and valid(c:GetAttachParentActor()) then rc = c.BP_RadioComponent; break end
                end
            end
            if not valid(rc) then rc = first("BP_RadioComponent_C") end
            if valid(rc) then
                pcall(function() rc:ChangeChannel(d) end)
            else
                hostFreq = stepFreq(hostFreq, d)
                pcall(function() mm:SkipTrack(d) end)
            end
            log("PT|radio skip %d@%s applied", d, which)
        end
    end
    if t.miss then denied[t.miss] = now(); log("PT|radio guest lacks %s", t.miss) end
    if t.resync then resyncAt = now() + 0.5 end
end)
net.on("g.radio.have", function(pc, data)
    if mode() ~= "listen" then return end
    local set = {}
    for n in data:gmatch("[^|]+") do set[n] = true end
    guestHave[pc:GetFullName()] = set
    log("PT|radio guest has %d custom file(s)", select(2, data:gsub("|", "|")) + (data == "" and 0 or 1))
end)

-- host -> guest state -----------------------------------------------------------------------------------------------------

net.on("g.radio.s", function(_, data)
    if mode() ~= "client" then return end
    local t = parse(data)
    local s, mm, cm = radioState()
    if not s then return end
    applyPairs(t, mm, cm)
    local s2 = radioState()
    if s2 then
        for _, k in ipairs({ "gs", "cr", "icr", "vol" }) do
            if t[k] or last[k] == nil then last[k] = s2[k] end
        end
    end
    if guestMapGraceUntil > now() + 0.4 then guestMapGraceUntil = now() + 0.4 end
    if t.int ~= nil then
        hostInterstitial = (t.int == "1")
        applyFreqWidgets(false)
    end
    if t.freq then
        local f = tonumber(t.freq)
        if f and f >= 88.0 and f <= 108.0 then
            hostFreq = oddFreq(f)
            applyFreqWidgets(false)
        end
    end
    if t.trk then
        hostTitle=(t.title and t.title~="") and t.title or nil
        hostArtist=t.artist
        if music.enabled then music.discard(t.trk) end
        if t.trk ~= hostKey or t.r == "1" then followAt, holdUntil = 0, 0 end -- a new track: at once, not after a guest skip's wait
        hostKey = t.trk
        if t.pos then
            hostPos, hostPosAt, hostPosKey = tonumber(t.pos), now(), t.trk
            -- how far the guest is from the host as the message arrives (the test reads these)
            local ok, mine = pcall(function()
                local mp = mm.ExternalMediaPlayer
                return openKey == t.trk and PTNative_MediaTime and valid(mp) and mp:IsPlaying() and PTNative_MediaTime(mp:GetAddress())
            end)
            if ok and mine and mine >= 0 then log("PT|radio pos %s drift=%d", t.trk, math.floor(mine - hostPos)) end
        end
        if t.wpos and t.wev and not isCustom(t.trk) then
            hostWpos, hostWev, hostWposAt, hostWposKey = tonumber(t.wpos), tonumber(t.wev), now(), t.trk
            if curKey(mm) == t.trk then syncWwisePosition(mm, t.trk) end
        end
        if t.r == "1" then
            -- restart: both sides start the track now
            if isCustom(t.trk) then restartNext = MUT == "radioreopen" elseif not playing then actAt = now(); playTrack(mm, t.trk); wseekAt = 0 end
        end
        guestFollow(mm)
        if not isCustom(t.trk) then
            common.defer(350, function()
                local m2 = musicManager()
                if m2 and hostKey == t.trk then pcall(syncWwisePosition, m2, t.trk) end
            end)
        end
    end
end)

local hooked, freqHooked, introSkipHooked = false, false, false
local skipFromCompAt = 0
local function hookSkip()
    if not hooked then
        local ok, err = pcall(RegisterHook, "/Game/Gameplay/Inventory/GenericItemProperties/Components/BP_RadioComponent.BP_RadioComponent_C:ChangeChannel", function(self, dir)
            local okc, e = pcall(function()
                local d = dir:get()
                skipFromCompAt = now()
                if isHost() then
                    hostFreq = stepFreq(hostFreq, d)
                    applyFreqWidgets(false)
                    return
                end
                if not isGuest() or playing then return end
                local owner = self:get():GetOwner()
                local which = valid(owner) and owner:GetClass():GetFName():ToString():find("Stereo") and "gs" or "cr"
                net.toHost("g.radio.i", pack({ skip = d .. "@" .. which }))
                holdUntil = now() + 2 -- the host's next track is on its way: no pulling back to the old one meanwhile
                log("PT|radio skip %d@%s sent", d, which)
            end)
            if not okc then log("PT|error radio skip hook %s", tostring(e)) end
        end)
        if ok then hooked = true else log("PT|error radio hook ChangeChannel %s", tostring(err)) end
    end
    -- Prologue car (BP_PlayerCar_Intro_C) has no BP_CarPart_Internal_Radio_C; catch direct BaseMusicManager:SkipTrack!
    if not introSkipHooked and StaticFindObject("/Script/PenDriverPro.BaseMusicManager:SkipTrack"):IsValid() then
        introSkipHooked = pcall(RegisterHook, "/Script/PenDriverPro.BaseMusicManager:SkipTrack", function(_, dirP)
            pcall(function()
                if now() - skipFromCompAt < 0.25 or playing then return end
                if not valid(introCar()) then return end
                local d = (dirP and tonumber(dirP:get()) or 1) < 0 and -1 or 1
                if isHost() then
                    hostFreq = stepFreq(hostFreq, d)
                    applyFreqWidgets(false)
                elseif isGuest() then
                    net.toHost("g.radio.i", pack({ skip = d .. "@intro" }))
                    holdUntil = now() + 2
                    log("PT|radio prologue skip %d sent", d)
                end
            end)
        end)
    end
    if not freqHooked then
        local WIDGET = "/Game/UI/Inventory/ItemWidgets/HighlightWidget/UMG_HighlightRadioWidget.UMG_HighlightRadioWidget_C:"
        local ok1 = pcall(RegisterHook, WIDGET .. "Construct", function(self)
            local w = self:get()
            trackWidget(w)
            common.defer(0, function()
                if not valid(w) then return end
                pcall(function()
                    if hostFreq then
                        w.targetChannel = hostFreq
                        w.currentChannel = hostFreq
                    end
                    if isGuest() and isRadioInterstitialNow() and valid(w.CurrentTrackText) then
                        w.CurrentTrackText:SetText(FText("???"))
                    end
                end)
            end)
        end)
        local ok2 = pcall(RegisterHook, WIDGET .. "ChangeChannel", function(self)
            local w = self:get()
            trackWidget(w)
            -- Both host and guest lock widget.targetChannel to authoritative hostFreq (host updates hostFreq in BP_RadioComponent:ChangeChannel)
            common.defer(50, function()
                if not valid(w) then return end
                pcall(function()
                    if hostFreq then w.targetChannel = hostFreq end
                    if isGuest() and isRadioInterstitialNow() and valid(w.CurrentTrackText) then
                        w.CurrentTrackText:SetText(FText("???"))
                    end
                end)
            end)
        end)
        pcall(RegisterHook, WIDGET .. "OnChannelFinishedChange", function(self)
            local w = self:get()
            trackWidget(w)
            common.defer(0, function()
                if isGuest() and isRadioInterstitialNow() and valid(w) and valid(w.CurrentTrackText) then
                    pcall(function() w.CurrentTrackText:SetText(FText("???")) end)
                end
            end)
        end)
        pcall(RegisterHook, WIDGET .. "OnChannelExternallyChanged", function(self)
            local w = self:get()
            trackWidget(w)
            common.defer(0, function()
                if isGuest() and isRadioInterstitialNow() and valid(w) and valid(w.CurrentTrackText) then
                    pcall(function() w.CurrentTrackText:SetText(FText("???")) end)
                end
            end)
        end)
        -- UMG_HighlightRadioWidget:Tick jumps to offset 15 every frame and overwrites CurrentTrackText from
        -- BP_MusicManager:IsPlayingInterstitial(). Override both IsPlayingInterstitial (C++ return) and Tick post-hook
        -- so "???" never flickers back to the song title for even a single frame!
        pcall(RegisterHook, "/Script/PenDriverPro.BaseMusicManager:IsPlayingInterstitial",
            function() end,
            function(_, ret)
                if isGuest() and isRadioInterstitialNow() then return true end
            end)
        pcall(RegisterHook, WIDGET .. "Tick", function(self)
            if not (isGuest() and isRadioInterstitialNow()) then return end
            local w = self:get()
            if valid(w) and valid(w.CurrentTrackText) then
                pcall(function() w.CurrentTrackText:SetText(FText("???")) end)
            end
        end)
        if ok1 and ok2 then freqHooked = true end
    end
end

RegisterLoadMapPostHook(function()
    last = {}
    if mode() == "client" then
        guestMapGraceUntil = now() + 3.5
        resyncAt = now() + 1.5
    else
        hbAt = -1
        resyncAt = now() + 2.0
    end
end)
RegisterLoadMapPreHook(function()
    -- Restore volume if muted mid-SkipTrack and clear per-map state so returning to Garage never sends stale gs=0/cr=0/vol=80!
    quiet(musicManager(), false)
    holdSongFinished(nil, false)
    last, lastTrk, hostKey, playing = {}, nil, nil, nil
    hostInterstitial, prevInterstitial = false, false
    carrier, carrierText, savedVol = nil, nil, nil
    actAt, followAt, holdUntil, openKey, restartNext = 0, 0, 0, nil, false
end)

-- The car radio's muffle: the game sets this global RTPC only when the radio part switches on, from the player's distance to
-- the car (0 = in the car). The guest's copy took it while away from the car and kept the outside sound in its seat (playtest
-- 2026-11-01: "as if behind a wall"). The guest sets it itself, the way the game would for where it is.
local EXT = "/Game/WwiseAudio/Game_Parameters/Radio/radio_car_distance_exterior.radio_car_distance_exterior"
local extAt, extSent = 0, nil
local function guestExterior()
    if now() - extAt < 1 then return end
    extAt = now()
    local pc = UEHelpers.GetPlayerController()
    local pawn = valid(pc) and pc.Pawn
    if not valid(pawn) then return end
    local car
    for _, c in ipairs(FindAllOf("BP_CarPart_Internal_Radio_C") or {}) do
        if valid(c) and valid(c:GetAttachParentActor()) then car = c:GetAttachParentActor(); break end
    end
    if not car then car = introCar() end
    if not car then return end
    local v = 0
    local seat = pawn:GetAttachParentActor()
    if not (valid(seat) and seat:GetAddress() == car:GetAddress()) then
        local a, b = car:K2_GetActorLocation(), pawn:K2_GetActorLocation()
        v = math.min(1, math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) / 10000)
    end
    if extSent and math.abs(extSent - v) < 0.01 then return end
    local rtpc = StaticFindObject(EXT)
    if not valid(rtpc) then pcall(LoadAsset, EXT); rtpc = StaticFindObject(EXT) end
    if not valid(rtpc) then return end
    StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics"):SetRTPCValue(rtpc, v, 0, nil, FName("None"))
    if extSent == nil or (v == 0) ~= (extSent == 0) then log("PT|radio guest exterior %.2f", v) end
    extSent = v
end
RegisterLoadMapPostHook(function() extSent = nil end)

local function tick()
    hookSkip()
    finishPlay()
    local s, mm, cm = radioState()
    if not s then return end
    if isGuest() then
        -- no radio dialogues of the guest's own: the host's are not shared, and the guest's game went on with its own music after
        -- one (live test 2026-11-01)
        pcall(function() mm.NextNaturalInterstitialCounter, mm.NextManualInterstitialCounter = 999, 999 end)
        pcall(function() mm.NextInterstitialTimer = 9999 end)
        local okf, ef = pcall(guestFollow, mm)
        if not okf then log("PT|error radio follow %s", tostring(ef)) end
        local oke, ee = pcall(guestExterior)
        if not oke then log("PT|error radio exterior %s", tostring(ee)) end
        pcall(applyFreqWidgets, false)
        local d = {}
        local inGrace = now() < guestMapGraceUntil
        for _, k in ipairs({ "gs", "cr", "icr", "vol" }) do
            local v = s[k]
            if v ~= nil then
                if last[k] == nil or inGrace then last[k] = v elseif last[k] ~= v then d[k] = v; last[k] = v end
            end
        end
        if next(d) and not playing and not inGrace then
            net.toHost("g.radio.i", pack(d))
            log("PT|radio intent %s", pack(d):gsub("\t", ";"))
        end
        local names, n = {}, 0
        for k in pairs(haveList()) do names[#names + 1] = k end
        table.sort(names)
        local have = table.concat(names, "|")
        if have ~= haveSent or now() - haveAt > 30 then
            haveSent, haveAt = have, now()
            net.toHost("g.radio.have", have)
        end
        if resyncAt and now() > resyncAt then
            resyncAt = nil
            net.toHost("g.radio.i", pack({ resync = 1 }))
        end
        return
    end
    if not isHost() then lastGuests, lastTrk = 0, nil; last = {}; return end
    pcall(applyFreqWidgets, false)
    local n = #net.guests()
    local arrived = n > lastGuests
    lastGuests = n
    local k = curKey(mm)
    if music.enabled then
        local track = mm:CurrentRadioTrack()
        music.host(isCustom(k) and k or nil, valid(track) and track.ExternalUrl:ToString() or nil)
    end
    -- a custom track a guest cannot play
    if lacking(k) and not playing and now() - skipAt > 1.5 and skipN < 12 then
        skipAt, skipN = now(), skipN + 1
        pcall(function() mm:SkipTrack(1) end)
        log("PT|radio host skips %s (the guest lacks it)", k)
        return
    end
    if not lacking(k) then skipN = 0 end
    if playing then return end
    local audible = s.gs == 1 or s.cr == 1
    if arrived or (resyncAt and now() > resyncAt) then
        resyncAt = nil
        -- restart the track on both sides now (the guest's own copy joined mid-track); not before the guest has told what it has
        local restarted = audible and k and not lacking(k)
        if restarted and isCustom(k) then
            -- never reopen the host's own file: that ended the song (next track, resync again: a track every 2-3 s after a join, playtest
            -- 2026-11-15) and restarted it ~1 s in. The guest opens the file by itself when it has it (guestFollow); no seek exists.
            restarted = MUT == "radioreopen" and pcall(function() local mp = mm.ExternalMediaPlayer; mp:OpenUrl(mp:GetUrl():ToString()) end)
        elseif restarted then restarted = playTrack(mm, k) end
        sendState(s, mm, restarted and k or nil, true)
        hbAt = now()
        return
    end
    local changed = false
    for kk, v in pairs(s) do if last[kk] ~= v then changed = true end end
    local freqChanged = hostFreq and (string.format("%.1f", hostFreq) ~= lastFreq)
    local hbPeriod = (k and isCustom(k)) and 3 or 5
    if changed or freqChanged or (k and k ~= lastTrk and not lacking(k)) then sendState(s, mm); hbAt = now()
    elseif now() - hbAt > hbPeriod then sendState(s, mm, false, true); hbAt = now() end
end

LoopInGameThreadWithDelay(200, function()
    local m = mode()
    if m == "standalone" or m == "none" then holdSongFinished(nil, false); last, lastTrk, hostKey, lastGuests, playing = {}, nil, nil, 0, nil; return end
    local ok, err = pcall(tick)
    if not ok then log("PT|error radio tick %s", tostring(err)) end
end)
return M
