-- Lightweight RU/EN localization for Pacific Together UI (overlay & F9 rescue menu).
-- Auto-detects game culture via KismetInternationalizationLibrary (starts with "ru" -> Russian),
-- can be overridden via PT_LANG=ru|en or toggled at runtime from the F9 menu.
local M = {}

local STRINGS = {
    en = {
        ["rescue.title"] = "Rescue",
        ["rescue.tasks_title"] = "Story tasks",
        ["rescue.session_title"] = "Session",
        ["rescue.tp"] = "[1]  Teleport to partner",
        ["rescue.resync"] = "[2]  Resync with host",
        ["rescue.unstick"] = "[3]  Reset controls",
        ["rescue.tasks"] = "[4]  Story tasks: fix a stuck objective",
        ["rescue.perf"] = "[5]  Performance mode: %s",
        ["rescue.perf_check"] = "[6]  Performance check (10 s)",
        ["rescue.guest_drive"] = "[7]  Guest drives own car: %s",
        ["rescue.weather"] = "[8]  Co-op weather (dark, storms): %s",
        ["rescue.session_guest"] = "[9]  Session status",
        ["rescue.session_host"] = "[9]  Session: status / kick / close",
        ["rescue.lang"] = "[0]  Language: English (switch to RU)",
        ["rescue.close"] = "[F9]  Close",
        ["rescue.on"] = "on",
        ["rescue.off"] = "off",
        ["rescue.role_host"] = "Host",
        ["rescue.role_guest"] = "Guest",
        ["rescue.open"] = "Open",
        ["rescue.closed"] = "Closed",
        ["rescue.role_line"] = "Role: %s  |  %s",
        ["rescue.transport"] = "Transport: %s",
        ["rescue.ping"] = "Ping: %.0f ms (jitter %.0f ms)",
        ["rescue.no_guests"] = "No guests connected",
        ["rescue.kick"] = "[%d]  Kick %s%s",
        ["rescue.reopen"] = "[8]  Reopen session for new joins",
        ["rescue.close_sess"] = "[8]  Close session to new joins",
        ["rescue.kick_confirm"] = "Press %d again to kick that guest",
        ["rescue.kick_hint"] = "Press a guest number twice to kick.  0 back",
        ["rescue.back"] = "[0]  Back",
        ["rescue.no_tasks"] = "No open story tasks (waiting for the host...)",
        ["rescue.task_confirm"] = "Press %d again to complete it for both",
        ["rescue.task_hint"] = "A number twice completes that task.  0 back",
        ["rescue.msg_no_partner"] = "Partner not found",
        ["rescue.msg_leave_car"] = "Leave the car first (or 3 to reset controls)",
        ["rescue.msg_tping"] = "Teleporting to partner",
        ["rescue.msg_tped"] = "Teleported to partner",
        ["rescue.msg_resync"] = "Resync requested",
        ["rescue.msg_no_char"] = "No character",
        ["rescue.msg_unstick"] = "Controls reset",
        ["rescue.msg_lang_switched"] = "Language: English",
        ["menu.badge"] = "CO-OP  [F7]",
        ["menu.main_hint"] = "CO-OP: Play = host for friends  |  Direct IP / Nick (%s): [F7]",
        ["menu.title"] = "CO-OP EXPEDITION  -  OLYMPIC EXCLUSION ZONE",
        ["menu.multiplayer"]="MULTIPLAYER",
        ["menu.players"]="Players: %d",
        ["menu.host_title"]="HOST A LOBBY",
        ["menu.lobby_name"]="Lobby name (defaults to nickname)",
        ["menu.name_long"]="Please shorten the lobby name.",
        ["menu.empty_slot"]="EMPTY",
        ["menu.footer_slogan"]="DRIVE SAFE IN THE ZONE. STAY TOGETHER.",
        ["menu.save_coop_title"]="CO-OP LOBBY",
        ["menu.save_coop_hint"]="These are your solo saves. Pick one to host it. Co-op progress is written to that save.",
        ["menu.save_nick_info"]="Callsign: %s",
        ["menu.enabled"]="on",
        ["menu.disabled"]="off",
        ["menu.lan_toggle"]="LAN: %s",
        ["menu.steam_toggle"]="Steam: %s",
        ["menu.host_save"]="HOST A SOLO SAVE",
        ["menu.host_failed"]="Could not open the save picker.",
        ["menu.lan_title"]="LOCAL GAMES",
        ["menu.lan_unavailable"]="LAN discovery requires the updated native mod.",
        ["menu.lan_found"]="Games found: %d",
        ["menu.lan_scan_failed"]="LAN search unavailable. Enter the host IP to join.",
        ["menu.lan_empty"]="No local games found. Still looking…",
        ["menu.lan_searching"]="Looking for local games…",
        ["menu.host_default"]="Host",
        ["menu.role_solo"] = "Solo / Ready to host or join",
        ["menu.nick_label"] = "NICKNAME",
        ["menu.nick_hint"] = "Enter nickname...",
        ["menu.save_nick"] = "Save",
        ["menu.ip_label"] = "DIRECT IP CONNECTION",
        ["menu.ip_hint"] = "e.g. 127.0.0.1:7777",
        ["menu.connect"] = "Connect by IP",
        ["menu.disconnect"] = "Disconnect / Solo",
        ["menu.tools_label"] = "SESSION TOOLS",
        ["menu.tp"] = "Teleport",
        ["menu.resync"] = "Resync",
        ["menu.unstick"] = "Unstick",
        ["menu.close_sess"] = "Close Session",
        ["menu.reopen_sess"] = "Reopen Session",
        ["menu.kick_first"] = "Kick %s",
        ["menu.lang"] = "Lang: EN -> RU",
        ["menu.close"] = "Back",
        ["menu.msg_nick_saved"] = "Nickname saved: %s",
        ["menu.msg_nick_cleared"] = "Nickname cleared (using Steam/default)",
        ["menu.msg_connecting"] = "Connecting to %s...",
        ["menu.msg_bad_ip"] = "Enter a valid IP address",
        ["menu.msg_disconnected"] = "Disconnected (join.txt cleared)",
    },
    ru = {
        ["rescue.title"] = "Спасение и меню коопа",
        ["rescue.tasks_title"] = "Сюжетные задания",
        ["rescue.session_title"] = "Сессия",
        ["rescue.tp"] = "[1]  Телепорт к напарнику",
        ["rescue.resync"] = "[2]  Ресинхронизация с хостом",
        ["rescue.unstick"] = "[3]  Сбросить залипшее управление",
        ["rescue.tasks"] = "[4]  Сюжетные задачи: починить застрявшую цель",
        ["rescue.perf"] = "[5]  Режим производительности: %s",
        ["rescue.perf_check"] = "[6]  Замер производительности (10 с)",
        ["rescue.guest_drive"] = "[7]  Гость сам ведёт машину: %s",
        ["rescue.weather"] = "[8]  Общая погода (тьма, бури): %s",
        ["rescue.session_guest"] = "[9]  Статус сессии",
        ["rescue.session_host"] = "[9]  Сессия: статус / кик / закрыть",
        ["rescue.lang"] = "[0]  Язык: Русский (переключить на EN)",
        ["rescue.close"] = "[F9]  Закрыть",
        ["rescue.on"] = "вкл",
        ["rescue.off"] = "выкл",
        ["rescue.role_host"] = "Хост",
        ["rescue.role_guest"] = "Гость",
        ["rescue.open"] = "Открыта",
        ["rescue.closed"] = "Закрыта",
        ["rescue.role_line"] = "Роль: %s  |  %s",
        ["rescue.transport"] = "Транспорт: %s",
        ["rescue.ping"] = "Пинг: %.0f мс (джиттер %.0f мс)",
        ["rescue.no_guests"] = "Гостей нет",
        ["rescue.kick"] = "[%d]  Кикнуть %s%s",
        ["rescue.reopen"] = "[8]  Открыть вход в сессию",
        ["rescue.close_sess"] = "[8]  Закрыть вход новым игрокам",
        ["rescue.kick_confirm"] = "Нажмите %d ещё раз для кика",
        ["rescue.kick_hint"] = "Нажмите номер гостя дважды для кика.  0 назад",
        ["rescue.back"] = "[0]  Назад",
        ["rescue.no_tasks"] = "Нет активных сюжетных задач (ждём хоста...)",
        ["rescue.task_confirm"] = "Нажмите %d ещё раз, чтобы завершить для обоих",
        ["rescue.task_hint"] = "Номер дважды — завершить задачу.  0 назад",
        ["rescue.msg_no_partner"] = "Напарник не найден",
        ["rescue.msg_leave_car"] = "Сначала выйдите из машины (или 3 — сброс)",
        ["rescue.msg_tping"] = "Телепорт к напарнику...",
        ["rescue.msg_tped"] = "Телепортировано к напарнику",
        ["rescue.msg_resync"] = "Запрошена ресинхронизация",
        ["rescue.msg_no_char"] = "Персонаж не найден",
        ["rescue.msg_unstick"] = "Управление сброшено",
        ["rescue.msg_lang_switched"] = "Язык: Русский",
        ["menu.badge"] = "КООП  [F7]",
        ["menu.main_hint"] = "КООП: Играть = хост для друзей  |  Вход по IP / Ник (%s): [F7]",
        ["menu.title"] = "СОВМЕСТНОЕ ПУТЕШЕСТВИЕ  -  ОЛИМПИЙСКАЯ ЗОНА ОТЧУЖДЕНИЯ",
        ["menu.multiplayer"]="МУЛЬТИПЛЕЕР",
        ["menu.players"]="Игроков: %d",
        ["menu.host_title"]="СОЗДАТЬ ЛОББИ",
        ["menu.lobby_name"]="Название лобби (по умолчанию — ник)",
        ["menu.name_long"]="Сократите название лобби.",
        ["menu.empty_slot"]="ПУСТО",
        ["menu.footer_slogan"]="БУДЬТЕ ОСТОРОЖНЫ В ЗОНЕ. ДЕРЖИТЕСЬ ВМЕСТЕ.",
        ["menu.save_coop_title"]="КООП-ЛОББИ",
        ["menu.save_coop_hint"]="Это ваши одиночные сохранения. Выберите одно, чтобы стать хостом. Прогресс коопа пишется в него.",
        ["menu.save_nick_info"]="Позывной: %s",
        ["menu.enabled"]="вкл.",
        ["menu.disabled"]="выкл.",
        ["menu.lan_toggle"]="Локальная сеть: %s",
        ["menu.steam_toggle"]="Steam: %s",
        ["menu.host_save"]="ХОСТ ИЗ СОХРАНЕНИЯ",
        ["menu.host_failed"]="Не удалось открыть список сохранений.",
        ["menu.lan_title"]="ЛОКАЛЬНЫЕ ИГРЫ",
        ["menu.lan_unavailable"]="Для поиска игр обновите нативную часть мода.",
        ["menu.lan_found"]="Найдено игр: %d",
        ["menu.lan_scan_failed"]="Поиск недоступен. Введите IP хоста для входа.",
        ["menu.lan_empty"]="Локальных игр пока нет. Поиск продолжается…",
        ["menu.lan_searching"]="Поиск игр в локальной сети…",
        ["menu.host_default"]="Хост",
        ["menu.role_solo"] = "Одиночная / Готов к хосту или входу",
        ["menu.nick_label"] = "НИКНЕЙМ",
        ["menu.nick_hint"] = "Введите никнейм...",
        ["menu.save_nick"] = "Сохранить",
        ["menu.ip_label"] = "ПОДКЛЮЧЕНИЕ ПО IP",
        ["menu.ip_hint"] = "например 127.0.0.1:7777",
        ["menu.connect"] = "Подключиться",
        ["menu.disconnect"] = "Отключиться",
        ["menu.tools_label"] = "ИНСТРУМЕНТЫ СЕССИИ",
        ["menu.tp"] = "Телепорт",
        ["menu.resync"] = "Ресинхр.",
        ["menu.unstick"] = "Сброс камеры",
        ["menu.close_sess"] = "Закрыть вход",
        ["menu.reopen_sess"] = "Открыть вход",
        ["menu.kick_first"] = "Кикнуть %s",
        ["menu.lang"] = "Язык: RU -> EN",
        ["menu.close"] = "Назад",
        ["menu.msg_nick_saved"] = "Никнейм сохранён: %s",
        ["menu.msg_nick_cleared"] = "Никнейм сброшен (Steam / по умолчанию)",
        ["menu.msg_connecting"] = "Подключение к %s...",
        ["menu.msg_bad_ip"] = "Введите корректный IP-адрес",
        ["menu.msg_disconnected"] = "Отключено (join.txt очищен)",
    },
}

local current = nil

local function detect()
    local env = os.getenv("PT_LANG")
    if env then
        local lo = env:lower()
        if lo:sub(1, 2) == "ru" then return "ru" end
        if lo:sub(1, 2) == "en" then return "en" end
    end
    local ok, culture = pcall(function()
        local lib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
        if lib and lib:IsValid() then
            local c = lib:GetCurrentCulture()
            return type(c) == "string" and c or (c and c:ToString())
        end
    end)
    if ok and type(culture) == "string" and culture:lower():sub(1, 2) == "ru" then
        return "ru"
    end
    return "en"
end

function M.get()
    if not current then current = detect() end
    return current
end

function M.set(code)
    if STRINGS[code] then current = code end
    return current
end

function M.toggle()
    current = (M.get() == "ru") and "en" or "ru"
    return current
end

function M.t(key, ...)
    local tbl = STRINGS[M.get()] or STRINGS.en
    local s = tbl[key] or STRINGS.en[key] or key
    if select("#", ...) > 0 then
        local ok, formatted = pcall(string.format, s, ...)
        if ok then return formatted end
    end
    return s
end

return M
