-- Lightweight localization loader for Pacific Together UI.
-- All locale tables live under Scripts/i18n/<locale>.lua, one file per language (en.lua is the base/fallback).
-- To add a new language: create Scripts/i18n/<code>.lua returning a table of overrides and append an entry to LOCALES below.
-- Detection priority: PT_LANG env var -> config.ini ([General] language=...) -> game culture via KismetInternationalizationLibrary.
local common = require("common")
local M = {}

local LOCALES = {
    { code = "en", file = "en.lua",    label = "English",  short = "EN",   prefixes = { "en" } },
    { code = "ru", file = "ru.lua",    label = "Русский",  short = "RU",   prefixes = { "ru" } },
    { code = "zh", file = "zh-CN.lua", label = "简体中文", short = "中文", prefixes = { "zh" } },
}

local EMPTY = {}
local SRC = (debug.getinfo(1, "S").source or "")
local SCRIPTS_DIR = SRC:match("^@?(.*[/\\]Scripts[/\\])") or ((common.modDir or "") ~= "" and (common.modDir .. "Scripts/") or "")
local I18N_DIR = SCRIPTS_DIR .. "i18n/"

local BY_CODE, INDEX_BY_CODE = {}, {}
for i, meta in ipairs(LOCALES) do
    BY_CODE[meta.code] = meta
    INDEX_BY_CODE[meta.code] = i
end

local loaded = {} -- code -> table | false (failed load)
local current = nil

local function parseCode(s)
    if type(s) ~= "string" then return nil end
    local lo = s:match("^%s*(.-)%s*$"):lower()
    if lo == "" then return nil end
    if BY_CODE[lo] then return lo end
    for _, meta in ipairs(LOCALES) do
        for _, prefix in ipairs(meta.prefixes) do
            if lo:sub(1, #prefix) == prefix then return meta.code end
        end
    end
    return nil
end

local function loadLocale(code)
    local cached = loaded[code]
    if cached ~= nil then return cached or EMPTY end
    local meta = BY_CODE[code]
    if not (meta and meta.file) then
        loaded[code] = false
        return EMPTY
    end
    local path = I18N_DIR .. meta.file
    local chunk, err = loadfile(path)
    local ok, data
    if chunk then
        ok, data = pcall(chunk)
    end
    if ok and type(data) == "table" then
        loaded[code] = data
        return data
    end
    loaded[code] = false
    if common and common.log then
        common.log("PT|lang failed to load %s: %s", path, tostring(err or data))
    end
    return EMPTY
end

local function detect()
    local env = parseCode(os.getenv("PT_LANG"))
    if env then return env end
    local cfgLang = parseCode(common.configLanguage and common.configLanguage())
    if cfgLang then return cfgLang end
    local ok, culture = pcall(function()
        local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
        if lib and lib:IsValid() then
            local c = lib:GetCurrentCulture()
            return type(c) == "string" and c or (c and c:ToString())
        end
    end)
    if ok then
        local cultLang = parseCode(culture)
        if cultLang then return cultLang end
    end
    return "en"
end

local function curAndNext(code)
    local idx = INDEX_BY_CODE[code] or 1
    local nxtIdx = (idx % #LOCALES) + 1
    return LOCALES[idx], LOCALES[nxtIdx]
end

function M.locales()
    local out = {}
    for i, meta in ipairs(LOCALES) do
        out[i] = { code = meta.code, label = meta.label, short = meta.short, file = meta.file }
    end
    return out
end

function M.get()
    if not current then current = detect() end
    return current
end

function M.set(code)
    local parsed = parseCode(code)
    if parsed then current = parsed end
    return current or M.get()
end

function M.toggle()
    local _, nxt = curAndNext(M.get())
    current = nxt.code
    return current
end

function M.t(key, ...)
    local code = M.get()
    local tbl = loadLocale(code)
    local fallback = (code == "en") and EMPTY or loadLocale("en")
    local s = tbl[key] or fallback[key] or key
    if select("#", ...) > 0 then
        local ok, formatted = pcall(string.format, s, ...)
        if ok then return formatted end
    elseif key == "rescue.lang" then
        local curMeta, nxtMeta = curAndNext(code)
        local ok, formatted = pcall(string.format, s, curMeta.label, nxtMeta.short)
        if ok then return formatted end
    elseif key == "menu.lang" then
        local curMeta, nxtMeta = curAndNext(code)
        local ok, formatted = pcall(string.format, s, curMeta.short, nxtMeta.short)
        if ok then return formatted end
    elseif key == "rescue.msg_lang_switched" then
        local curMeta = curAndNext(code)
        local ok, formatted = pcall(string.format, s, curMeta.label)
        if ok then return formatted end
    end
    return s
end

return M
