-- Help_for_Job.lua
-- MonetLoader 3.8.x / Neom Loader / MoonLoader
-- Help for Job (HfJ) - автоловля заказов такси + учёт заработка по работам
-- c1.8 (HfJ Automotive Dashboard)

script_name('HfJ')
script_version('c1.8')

local imgui    = require 'mimgui'
local new      = imgui.new
local encoding = require 'encoding'
encoding.default = 'CP1251'
local u8 = encoding.UTF8
local sampev = require 'samp.events'

local VERSION = 'c1.8'
local LOCAL_VERSION = VERSION

-- ============================================================
--  АВТООПРЕДЕЛЕНИЕ КОДИРОВКИ ФАЙЛА
-- ============================================================
local CANARY = 'Такси'
local FILE_IS_UTF8 = (#CANARY > 5)

local function utf8ToCp1251(s)
    if not s or s == '' then return s end
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local b1 = s:byte(i)
        if (b1 == 0xD0 or b1 == 0xD1) and i < n then
            local b2 = s:byte(i + 1)
            if b1 == 0xD0 and b2 >= 0x90 and b2 <= 0xBF then
                out[#out + 1] = string.char(0xC0 + (b2 - 0x90)); i = i + 2
            elseif b1 == 0xD0 and b2 == 0x81 then
                out[#out + 1] = string.char(0xA8); i = i + 2
            elseif b1 == 0xD1 and b2 >= 0x80 and b2 <= 0x8F then
                out[#out + 1] = string.char(0xF0 + (b2 - 0x80)); i = i + 2
            elseif b1 == 0xD1 and b2 == 0x91 then
                out[#out + 1] = string.char(0xB8); i = i + 2
            else
                out[#out + 1] = string.char(b1); i = i + 1
            end
        elseif b1 == 0xE2 and i + 2 <= n then
            local b2, b3 = s:byte(i + 1), s:byte(i + 2)
            if b2 == 0x80 and b3 == 0x94 then
                out[#out + 1] = '-'; i = i + 3
            elseif b2 == 0x80 and b3 == 0x93 then
                out[#out + 1] = '-'; i = i + 3
            elseif b2 == 0x80 and b3 == 0xA2 then
                out[#out + 1] = '|'; i = i + 3
            else
                out[#out + 1] = string.char(b1); i = i + 1
            end
        else
            out[#out + 1] = string.char(b1); i = i + 1
        end
    end
    return table.concat(out)
end

local function L(s)
    if FILE_IS_UTF8 then return utf8ToCp1251(s) end
    return s
end

-- ============================================================
--  КОНСТАНТЫ
-- ============================================================
local CATCH = {
    MAX_TAPS_NORMAL  = 1,    -- 1-2 точных тапа (0 + резерв 1 при отсутствии ответа)
    MAX_TAPS_TURBO   = 1,    -- 1-2 точных тапа без спама 15 диалогами подряд
    REACT_DELAY_MIN  = 30,   -- быстрая живая реакция перед 1-м тапом (мс)
    REACT_DELAY_MAX  = 60,
    TAP_STEP_MIN     = 220,  -- пауза до резервного 2-го тапа в обычном режиме (мс)
    TAP_STEP_MAX     = 320,
    TAP_STEP_TURBO   = 180,  -- пауза до резервного 2-го тапа в Турбо (мс)
    ACCEPT_DELAY_MIN = 0,    -- подтверждаем «Принять» сразу: задержка даёт перехват заказа
    ACCEPT_DELAY_MAX = 0,
    TAP_COOLDOWN     = 250,
    PENDING_TIMEOUT  = 15.0,
}

local function humanDelayMs(minMs, maxMs)
    local mid = math.floor((minMs + maxMs) / 2)
    local r1 = math.random(minMs, mid)
    local r2 = math.random(mid, maxMs)
    local jitter = math.random(-5, 5)
    return math.max(minMs, math.min(maxMs, math.floor((r1 + r2) / 2) + jitter))
end

local ORDER_PATTERNS = {
    L'поступил новый заказ',
    L'новый заказ',
    L'новый вызов',
    L'вам поступил заказ',
    L'поступил вызов',
    L'клиент ищет такси',
    L'вызывается такси',
    L'ищется такси',
}

-- ============================================================
--  ЛОКАЛЬНЫЕ ГЛОБАЛЬНЫЕ
-- ============================================================
local cfgDirty     = false
local lastAutoSave = 0
local FONT_SUB     = nil
local FONT_BIG     = nil
local FONT_HERO    = nil
local window           = new.bool(false)
local updateModal      = new.bool(false)

local winPosInit = false

local windowAlpha      = 0
local updateModalAlpha = 0
local tabFade         = 1
local tabSlide        = 0
local activeTab       = 1
local lastSelectedTab = 1
local navAnim         = { 1, 0, 0, 0 }
local tileHover       = {}
local catchBtnAnim    = 0
local statDispOrders  = 0
local statDispMoney   = 0
local statDispTotal   = 0
local statInit        = false
local resetConfirmZp  = 0
local resetConfirmAll = 0

-- ============================================================
--  НОРМАЛИЗАЦИЯ СТРОК
-- ============================================================
local UPPER_CLASS  = '[' .. string.char(0xC0) .. '-' .. string.char(0xDE) .. ']'
local CP_YO_UPPER  = string.char(0xA8)
local CP_YO_LOWER  = string.char(0xB8)

local function normalize(s)
    if not s or s == '' then return '' end
    s = s:lower()
    s = s:gsub(UPPER_CLASS, function(c)
        return string.char(c:byte() + 0x20)
    end)
    s = s:gsub(CP_YO_UPPER, CP_YO_LOWER)
    s = s:gsub('^%s+', ''):gsub('%s+$', '')
    return s
end

-- ============================================================
--  ПУТИ И ЛОГ (С ОБРАБОТЧИКОМ ОШИБОК И ВРЕМЕНЕМ)
-- ============================================================
local WORK_DIR    = getWorkingDirectory()
local CONFIG_DIR  = WORK_DIR .. '/config'
local LOG_DIR     = WORK_DIR .. '/logs'
local CONFIG_FILE = CONFIG_DIR .. '/hfj.cfg'
local LEGACY_CONFIG_FILE = CONFIG_DIR .. '/taxord.cfg'
local LOG_FILE    = LOG_DIR .. '/hfj.log'

if not doesDirectoryExist(CONFIG_DIR) then pcall(createDirectory, CONFIG_DIR) end
if not doesDirectoryExist(LOG_DIR)    then pcall(createDirectory, LOG_DIR)    end

local LOG_BUF = {}
local LOG_LAST_FLUSH = 0

local function flushLogBuffer(force)
    if #LOG_BUF == 0 then return end
    local now = os.clock()
    if not force and #LOG_BUF < 20 and (now - LOG_LAST_FLUSH) < 2.0 then return end
    local f = io.open(LOG_FILE, 'a')
    if f then
        f:write(table.concat(LOG_BUF))
        f:close()
    end
    LOG_BUF = {}
    LOG_LAST_FLUSH = now
end

local function logRaw(tag, msg)
    local tagStr = tostring(tag or 'INFO')
    -- Пропускаем пустые строки чата, чтобы не нагружать память и диск
    if tagStr == 'CHAT' and (msg == nil or tostring(msg):match('^%s*$')) then return end

    local ms = 0
    if type(getTickCount) == 'function' then
        ms = getTickCount() % 1000
    else
        ms = math.floor((os.clock() % 1) * 1000)
    end
    local timeStr = os.date('%H:%M:%S.') .. string.format('%03d', ms)
    local line
    if msg == nil then
        line = string.format('%s | %s', timeStr, tagStr)
    else
        line = string.format('%s | %-5s | %s', timeStr, tagStr, tostring(msg))
    end

    -- В консоль/neomloader пишем только важные действия и ошибки (без флуда чата/диалогов)
    if tagStr == 'ACT' or tagStr == 'ERROR' then
        print('[HfJ] ' .. line)
    end

    LOG_BUF[#LOG_BUF + 1] = u8(line) .. '\n'
    if tagStr == 'ERROR' or #LOG_BUF >= 20 then
        flushLogBuffer(true)
    end
end

-- Очистка файла лога при первом запуске и дописывание при реконнекте
local function logInit(reason)
    flushLogBuffer(true)
    local isInitial = (reason == nil)
    local mode = isInitial and 'w' or 'a'
    local f = io.open(LOG_FILE, mode)
    if f then
        if not isInitial then f:write('\n') end
        f:write('============================================================\n')
        f:write('=== Help for Job ' .. VERSION .. ' | ' .. os.date('%d.%m.%Y %H:%M:%S') .. ' ===\n')
        f:write(u8(L'=== Сессия: ' .. tostring(reason or L'Запуск скрипта')) .. '\n')
        f:write('============================================================\n')
        f:close()
    end
end

local function logChat(t) logRaw('CHAT',  t) end
local function logAct(t)  logRaw('ACT',   t) end
local function logDlg(t)  logRaw('DLG',   t) end
local function logErr(t)  logRaw('ERROR', t) end

-- ============================================================
--  КОНФИГ И СТАТИСТИКА
-- ============================================================
local CFG = {
    catchEnabled        = true,
    closestCatchEnabled = false, -- ловля ближайшего заказа по P220
    minOrderDistance    = 0,     -- м, 0 = без нижней границы
    maxOrderDistance    = 0,     -- м, 0 = без верхней границы (фильтр выключен по умолчанию)
    turboCatch          = false, -- Турбо-ловля (0 мс)
    useLogTracker       = true,  -- Учёт через neomloader.log (Packet 220 HUD balance)
    roadMinigameBypass  = true,  -- обход мини-игры ремонтника дорог
    autoFill            = true,  -- автозаправка по P220
    fuelMinPercent      = 85,
    fuelPreferredId     = -1,
    ordersDone          = 0,
    moneyEarned         = 0,
}

local ZP = {
    taxi = 0, roadworker = 0, trucker = 0, collector = 0,
    deliverer = 0, mechanic = 0, bus = 0, garbage = 0,
}

-- ============================================================
--  c1.8: ЕДИНЫЙ КОНТЕЙНЕР НОВЫХ СОСТОЯНИЙ
--  (всё новое здесь, без десятков новых top-level local)
-- ============================================================
local X18 = {
    NEAR = {
        orders = {}, lastPacketAt = 0, pickAt = 0, picking = false,
        lastTapAt = 0, pendingOrder = nil, failedIds = {},
        mobileOrders = {}, mobileLastAt = 0, lastPickedId = nil,
        filterWaitUntil = 0,
        savedMin = 0, savedMax = 3000,
        minBuf = new.int(0), maxBuf = new.int(0),
    },
    CRATES = { trucker = 0, collector = 0, roadworker = 0 },
    LAST_PAY = {},
    VEH = {
        gasInterfaceId = 48, gen = 0, autoFillRunning = false,
        gasState = { fuelId = nil, maxGas = nil, currentGas = nil },
        fuelCooldownSec = 2.0, lastFuelActionAt = 0, lastKnownIfaceId = 48,
        lastBypass25At = 0, lastBypass81At = 0,
    },
    UI = {
        firstOrderNotice = true, distanceOpen = false, distAlpha = 0,
        secretClicks = 0, secretAt = 0, baronessUntil = 0,
    },
    P220 = { viaEvent = false },
    f = {},
}

local function markDirty() cfgDirty = true end

local function saveCfg()
    local f = io.open(CONFIG_FILE, 'w')
    if not f then return false end
    f:write('catchEnabled='        .. tostring(CFG.catchEnabled)        .. '\n')
    f:write('closestCatchEnabled=' .. tostring(CFG.closestCatchEnabled) .. '\n')
    f:write('minOrderDistance='    .. tostring(math.max(0, math.min(50000, math.floor(tonumber(CFG.minOrderDistance) or 0)))) .. '\n')
    f:write('maxOrderDistance='    .. tostring(math.max(0, math.min(50000, math.floor(tonumber(CFG.maxOrderDistance) or 3000)))) .. '\n')
    f:write('turboCatch='          .. tostring(CFG.turboCatch)          .. '\n')
    f:write('useLogTracker='       .. tostring(CFG.useLogTracker)       .. '\n')
    f:write('roadMinigameBypass='  .. tostring(CFG.roadMinigameBypass)  .. '\n')
    f:write('autoFill='            .. tostring(CFG.autoFill)            .. '\n')
    f:write('fuelMinPercent='      .. tostring(math.max(1, math.min(99, math.floor(tonumber(CFG.fuelMinPercent) or 85)))) .. '\n')
    f:write('fuelPreferredId='     .. tostring(math.floor(tonumber(CFG.fuelPreferredId) or -1)) .. '\n')
    f:write('ordersDone='          .. tostring(CFG.ordersDone)          .. '\n')
    f:write('moneyEarned='         .. tostring(CFG.moneyEarned)         .. '\n')
    f:write('zpTaxi='        .. tostring(math.floor(ZP.taxi))       .. '\n')
    f:write('zpRoadworker='  .. tostring(math.floor(ZP.roadworker)) .. '\n')
    f:write('zpTrucker='     .. tostring(math.floor(ZP.trucker))    .. '\n')
    f:write('zpCollector='   .. tostring(math.floor(ZP.collector))  .. '\n')
    f:write('zpDeliverer='   .. tostring(math.floor(ZP.deliverer))  .. '\n')
    f:write('zpMechanic='    .. tostring(math.floor(ZP.mechanic))   .. '\n')
    f:write('zpBus='         .. tostring(math.floor(ZP.bus))        .. '\n')
    f:write('zpGarbage='     .. tostring(math.floor(ZP.garbage))    .. '\n')
    f:write('crateTrucker='  .. tostring(math.floor(X18.CRATES.trucker))    .. '\n')
    f:write('crateCollector=' .. tostring(math.floor(X18.CRATES.collector)) .. '\n')
    f:write('crateRoadworker=' .. tostring(math.floor(X18.CRATES.roadworker)) .. '\n')
    f:close()
    cfgDirty = false
    return true
end

local function loadCfg()
    local f = io.open(CONFIG_FILE, 'r')
    if not f then f = io.open(LEGACY_CONFIG_FILE, 'r') end   -- стата из TaxOrd
    if not f then return end
    for line in f:lines() do
        local k, v = line:match('^([^=]+)=(.*)$')
        if k and v then
            local n = tonumber(v)
            if k == 'catchEnabled'        then CFG.catchEnabled        = (v == 'true') end
            if k == 'closestCatchEnabled' then CFG.closestCatchEnabled = (v == 'true') end
            if k == 'minOrderDistance'    and n then CFG.minOrderDistance = math.max(0, math.min(50000, math.floor(n))) end
            if k == 'maxOrderDistance'    and n then CFG.maxOrderDistance = math.max(0, math.min(50000, math.floor(n))) end
            if k == 'turboCatch'          then CFG.turboCatch          = (v == 'true') end
            if k == 'useLogTracker'       then CFG.useLogTracker       = (v == 'true') end
            if k == 'roadMinigameBypass'  then CFG.roadMinigameBypass  = (v == 'true') end
            if k == 'autoFill'            then CFG.autoFill            = (v == 'true') end
            if k == 'fuelMinPercent'      and n then CFG.fuelMinPercent   = math.max(1, math.min(99, math.floor(n))) end
            if k == 'fuelPreferredId'     and n then CFG.fuelPreferredId  = math.floor(n) end
            if k == 'ordersDone'          and n then CFG.ordersDone  = n end
            if k == 'moneyEarned'         and n then CFG.moneyEarned = n end
            if k == 'zpTaxi'        and n then ZP.taxi         = n end
            if k == 'zpRoadworker'  and n then ZP.roadworker   = n end
            if k == 'zpTrucker'     and n then ZP.trucker      = n end
            if k == 'zpCollector'   and n then ZP.collector    = n end
            if k == 'zpDeliverer'   and n then ZP.deliverer    = n end
            if k == 'zpMechanic'    and n then ZP.mechanic     = n end
            if k == 'zpBus'         and n then ZP.bus          = n end
            if k == 'zpGarbage'     and n then ZP.garbage      = n end
            if k == 'crateTrucker'   and n then X18.CRATES.trucker    = n end
            if k == 'crateCollector' and n then X18.CRATES.collector  = n end
            if k == 'crateRoadworker' and n then X18.CRATES.roadworker = n end
        end
    end
    if CFG.maxOrderDistance > 0 and CFG.minOrderDistance > CFG.maxOrderDistance then
        CFG.minOrderDistance = 0
    end
    -- Фильтр не отдельный тумблер: он включается самим диапазоном и только при активной автоловле
    CFG.closestCatchEnabled = CFG.catchEnabled
        and ((math.max(0, math.floor(tonumber(CFG.minOrderDistance) or 0)) > 0)
          or (math.max(0, math.floor(tonumber(CFG.maxOrderDistance) or 0)) > 0))
    X18.NEAR.minBuf[0] = CFG.minOrderDistance
    X18.NEAR.maxBuf[0] = CFG.maxOrderDistance
    f:close()
end

local function zpFormatMoney(n)
    n = math.floor(tonumber(n) or 0)
    local s = tostring(n)
    local sign = ''
    if s:sub(1, 1) == '-' then
        sign = '-'
        s = s:sub(2)
    end
    local out = s:reverse():gsub('(%d%d%d)', '%1.'):reverse()
    if out:sub(1, 1) == '.' then out = out:sub(2) end
    return sign .. out
end

local function zpExtractMoney(text)
    if not text or text == '' then return nil end
    local raw = text:match('%$(%d[%d%.,]*)') or text:match('(%d[%d%.,]*)%$')
    if raw then
        local n = tonumber((raw:gsub('[%.,]', '')))
        if n and n > 0 then return n end
    end
    return nil
end

local function zpDetectJob(textN)
    if textN:find(L'инкассатор', 1, true) then return 'collector' end
    if textN:find(L'развозчик', 1, true) then return 'deliverer' end

    -- Ремонтник дорог
    if textN:find(L'ремонтник', 1, true)
       or textN:find(L'дорожного ремонта', 1, true)
       or textN:find(L'дорожных ям', 1, true) then return 'roadworker' end

    -- Мусорщик (проверяем ДО дальнобойщика, чтобы "разгруженные" не совпало с "груз")
    if textN:find(L'мусор', 1, true)
       or textN:find(L'свалка', 1, true)
       or textN:find(L'контейнер', 1, true)
       or textN:find(L'разгружен', 1, true) then return 'garbage' end

    -- Водитель автобуса
    if textN:find(L'автобус', 1, true)
       or textN:find(L'водитель автобуса', 1, true)
       or textN:find(L'рабочий день завершен', 1, true) then return 'bus' end

    -- Механик
    if textN:find(L'механик', 1, true)
       or textN:find(L'автомастерская', 1, true)
       or textN:find(L'автосервис', 1, true)
       or textN:find(L'доставили авто', 1, true)
       or textN:find(L'за ремонт', 1, true)
       or textN:find(L'выполненную работу', 1, true) then return 'mechanic' end

    -- Дальнобойщик
    if textN:find(L'дальнобой', 1, true)
       or textN:find(L'грузовик', 1, true)
       or textN:find(L'грузоперевоз', 1, true)
       or textN:find(L'груз', 1, true)
       or textN:find(L'рейс', 1, true) then return 'trucker' end

    if textN:find(L'такси', 1, true)
       or textN:find(L'клиент оплатил', 1, true) then return 'taxi' end
    return nil
end

local function zpIsPayout(textN)
    if textN:find(L'вы оплатили', 1, true)
       or textN:find(L'вы заплатили', 1, true)
       or textN:find(L'вы потратили', 1, true)
       or textN:find(L'списано', 1, true)
       or textN:find(L'снято', 1, true)
       or textN:find(L'арендовали', 1, true)
       or textN:find(L'починил ваш', 1, true)
       or textN:find(L'починила ваш', 1, true)
       or textN:find(L'[подсказка]', 1, true)
       or textN:find(L'текущая сумма в банке', 1, true)
       or textN:find(L'текущая сумма на депозите', 1, true)
       or textN:find(L'общая заработная плата', 1, true)
       or textN:find(L'чаевых', 1, true)
       or textN:find(L'премия за работу таксистом', 1, true) then
        return false
    end

    if textN:find(L'клиент оплатил', 1, true) then return true end
    if textN:find(L'зарплата за рейс', 1, true) then return true end
    if textN:find(L'получено за обслуживание', 1, true) then return true end
    if textN:find(L'за обслуживание банкомата', 1, true) then return true end
    if textN:find(L'премия за доставку', 1, true) then return true end
    if textN:find(L'вы успешно доставили авто', 1, true) then return true end
    if textN:find(L'оплата за ремонт', 1, true) then return true end
    if textN:find(L'за ремонт', 1, true) and textN:find(L'получили', 1, true) then return true end
    if textN:find(L'груз успешно доставлен', 1, true) then return true end
    if textN:find(L'завершили работу ремонтника дорог', 1, true) then return true end

    -- Для механика
    if textN:find(L'заработали', 1, true) and textN:find(L'за выполненную работу', 1, true) then return true end

    -- Для водителя автобуса
    if textN:find(L'рабочий день завершен', 1, true) then return true end
    if textN:find(L'вами заработано', 1, true) then return true end

    -- Для мусорщика
    if textN:find(L'за разгруженные контейнера', 1, true) then return true end
    if textN:find(L'выгрузил мусор', 1, true) then return true end

    return false
end

-- ============================================================
--  УВЕДОМЛЕНИЯ (БЫСТРЫЙ HUD-БАННЕР + АНТИ-СПАМ)
-- ============================================================
local NOTIFY_DURATION = 2.0
local NOTIFY_ANIM_IN  = 0.22
local NOTIFY_ANIM_OUT = 0.18

local function canShowNotify()
    local lock = _G.__notify_lock
    if not lock then return true end
    if lock.owner == 'hfj' then return true end
    if lock.expire <= os.clock() then return true end
    return false
end

local function acquireNotifyLock(dur)
    _G.__notify_lock = { owner = 'hfj',
        expire = os.clock() + (dur or NOTIFY_DURATION) + NOTIFY_ANIM_IN + NOTIFY_ANIM_OUT }
end

local sn = {
    queue     = {},
    message   = '',
    icon      = 'info',
    timer     = 0,
    dur       = NOTIFY_DURATION,
    anim      = 0,
    animStart = 0,
    animFrom  = 0,
    animTo    = 0,
    animDur   = 0,
    animEase  = 'outQuart',
    state     = 'idle',
    version   = 0,
}

local Easing = {
    outQuart = function(x) return 1 - (1 - x)^4 end,
    inBack   = function(x)
        local c1, c3 = 1.70158, 2.70158
        return c3 * x^3 - c1 * x^2
    end,
}

local function startToastAnim(from, dest, dur, ease)
    sn.animFrom  = from
    sn.animTo    = dest
    sn.animStart = os.clock()
    sn.animDur   = dur or 0.20
    sn.animEase  = ease or 'outQuart'
    sn.anim      = from
end

local function iconFromColor(color)
    if color == 0x00FF00 or color == 0x00E5A3 or color == 0x00CCB3 then return 'success' end
    if color == 0xFFFF00 or color == 0xFFAA00 or color == 0xFF9F43 then return 'warn'    end
    if color == 0xFF0000 or color == 0xFF4757 then return 'error'   end
    return 'info'
end

local function notify(text, color)
    local msg = tostring(text)
    local ico = iconFromColor(color)
    logAct('NOTIFY: ' .. msg)
    sampAddChatMessage('{00CCB3}[HfJ] {FFFFFF}' .. msg, color or -1)

    -- Если уведомление активное и нажатия идут серией — мгновенно обновляем текущий баннер без очереди
    local now = os.clock()
    if sn.state == 'showing' and (now - sn.timer) < 1.0 then
        sn.message = msg
        sn.icon    = ico
        sn.timer   = now
        sn.dur     = NOTIFY_DURATION
        sn.queue   = {}
        acquireNotifyLock(NOTIFY_DURATION)
        return
    elseif sn.state == 'hiding' then
        sn.message = msg
        sn.icon    = ico
        sn.timer   = now
        sn.dur     = NOTIFY_DURATION
        sn.state   = 'showing'
        sn.version = sn.version + 1
        sn.queue   = {}
        acquireNotifyLock(NOTIFY_DURATION)
        startToastAnim(sn.anim, 1, NOTIFY_ANIM_IN, 'outQuart')
        return
    end

    -- Ограничиваем очередь до 2 актуальных сообщений, чтобы ничего не висело подолгу
    while #sn.queue >= 2 do table.remove(sn.queue, 1) end
    table.insert(sn.queue, { text = msg, icon = ico })
end

-- ============================================================
--  UPDATER
-- ============================================================
-- Имя файла ИМЕННО В РЕПОЗИТОРИИ (локально файл может называться иначе)
local SCRIPT_FILENAME = 'Help_for_Job.lua'
local GH_USER, GH_REPO, GH_BRANCH = 'hshajqk710-glitch', 'Help-for-Job', 'main'

local UPDATE_URL_VERSION = ('https://raw.githubusercontent.com/%s/%s/%s/version.txt')
    :format(GH_USER, GH_REPO, GH_BRANCH)
local UPDATE_URL_SCRIPT = ('https://raw.githubusercontent.com/%s/%s/%s/%s')
    :format(GH_USER, GH_REPO, GH_BRANCH, SCRIPT_FILENAME)

local AUTO_CHECK_DELAY   = 6           -- сек после загрузки скрипта
local AUTO_CHECK_EVERY   = 30 * 60     -- сек между тихими проверками
local DOWNLOAD_TIMEOUT   = 25          -- сек на одну попытку загрузки
local MIN_SCRIPT_SIZE    = 20000       -- байт: защита от HTML/обрезки

local updateAvailable     = false
local updateDownloading   = false
local remoteVersion       = ''
local updaterStatus       = L'не проверялось'
local lastAutoCheck       = 0
local promptedVersion     = nil
local updProg             = { pct = 0, disp = 0, bytes = 0, total = 0, stage = '', startedAt = 0 }

local okMoon, moonlib = pcall(require, 'moonloader')
local DS_END = 6
if okMoon and moonlib and moonlib.download_status then
    DS_END = moonlib.download_status.STATUS_ENDDOWNLOADDATA
end

local okRequests, requestsLib = pcall(require, 'requests')
local okHttp,  http  = pcall(require, 'socket.http')
local okHttps, https = pcall(require, 'ssl.https')

local hasRawDownload = (downloadUrlToFile ~= nil)
local hasRequests    = (okRequests and requestsLib ~= nil)
local hasSecureHttp  = (okHttps and https ~= nil)

local canDownload = hasRawDownload or hasRequests or hasSecureHttp

local function updaterTransportsText()
    local list = {}
    if hasRawDownload then list[#list + 1] = 'downloadUrlToFile' end
    if hasRequests    then list[#list + 1] = 'requests' end
    if hasSecureHttp  then list[#list + 1] = 'ssl.https' end
    if okHttp and http then list[#list + 1] = 'socket.http' end
    if #list == 0 then return L'нет' end
    return table.concat(list, ', ')
end

local function urlNoCache(url)
    return url .. (url:find('?', 1, true) and '&' or '?') .. 'nocache=' .. tostring(os.time())
end

-- Сравнение версий формата a1.0 / a1.0.1 / c1.10 > c1.9 (и совместимость со старыми 30.1.0)
local function parseVer(s)
    local clean = tostring(s or ''):gsub('%s+', ''):gsub('^[vV]', '')
    local gen, maj, min, hot = clean:match('^([a-zA-Z]?)(%d+)%.(%d+)%.?(%d*)$')
    if not maj then return nil end
    local genNum = (gen and gen ~= '') and gen:lower():byte() or 0
    return { genNum, tonumber(maj) or 0, tonumber(min) or 0, tonumber(hot) or 0 }
end

local function verLt(a, b)
    local pa, pb = parseVer(a), parseVer(b)
    if not pa or not pb then return false end
    for i = 1, 4 do
        if pa[i] < pb[i] then return true end
        if pa[i] > pb[i] then return false end
    end
    return false
end

local function fmtVer(v)
    v = tostring(v or '')
    if v == '' then return '?' end
    if v:match('^[a-zA-Z]') then return v end
    return 'v' .. v
end

local function readFile(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local content = f:read('*a')
    f:close()
    return content
end

local function writeFile(path, content)
    local f = io.open(path, 'wb')
    if not f then return false end
    f:write(content)
    f:close()
    return true
end

local function socketRequestOnce(url, onProgress)
    local body = {}
    local received = 0
    local sink = function(chunk)
        if chunk then
            body[#body + 1] = chunk
            received = received + #chunk
            if type(onProgress) == 'function' then
                onProgress(5, received, 0)
            end
        end
        return 1
    end

    local isHttps = url:match('^https') ~= nil
    local lib = isHttps and https or http
    if not lib then
        return nil, nil, isHttps and L'нет ssl.https' or L'нет socket.http'
    end

    local opts = { url = url, sink = sink, method = 'GET' }
    local ok, res, code, headers = pcall(lib.request, opts)

    if not ok then return nil, nil, tostring(res) end
    if res ~= 1 then return nil, nil, tostring(code or res or 'request failed') end

    if code == 200 then
        return table.concat(body), 200
    end

    local location = type(headers) == 'table' and headers.location or nil
    return nil, code, nil, location
end

local function socketFetch(url, onProgress)
    local current = urlNoCache(url)
    for attempt = 1, 4 do
        local text, code, err, location = socketRequestOnce(current, onProgress)
        if text then
            if text == '' then return nil, L'пустой ответ' end
            return text
        end
        if location and (code == 301 or code == 302 or code == 303 or code == 307) then
            if location:sub(1, 1) == '/' then
                local schemeHost = current:match('^(https?://[^/]+)')
                location = schemeHost and (schemeHost .. location) or location
            end
            current = location
        else
            return nil, err or ('HTTP ' .. tostring(code))
        end
    end
    return nil, L'слишком много редиректов'
end

local function rawFetch(url, timeout, onProgress)
    local tmp = WORK_DIR .. '/hfj_upd_tmp.txt'
    os.remove(tmp)
    local finished = false
    local gotCbBytes = false
    local ok = pcall(downloadUrlToFile, urlNoCache(url), tmp, function(id, status, p1, p2)
        local n1, n2 = tonumber(p1) or 0, tonumber(p2) or 0
        if n1 > 0 then gotCbBytes = true end
        if type(onProgress) == 'function' then
            onProgress(status, n1, n2)
        end
        if status == DS_END then finished = true end
    end)
    if not ok then return nil, L'downloadUrlToFile недоступен' end
    local t0 = os.time()
    local nextPoll = os.clock() + 0.10
    while not finished and (os.time() - t0) < (timeout or DOWNLOAD_TIMEOUT) do
        wait(0)
        if type(onProgress) == 'function' and not gotCbBytes and os.clock() >= nextPoll then
            nextPoll = os.clock() + 0.10
            local f = io.open(tmp, 'rb')
            if f then
                local sz = f:seek('end') or 0
                f:close()
                if sz > 0 then onProgress(5, sz, 0) end
            end
        end
    end
    local content = finished and readFile(tmp) or nil
    os.remove(tmp)
    if not content or content == '' then return nil, L'таймаут downloadUrlToFile' end
    return content
end

local function requestsFetch(url, onProgress)
    if not hasRequests then return nil, L'нет requests' end
    if type(onProgress) == 'function' then onProgress(2, 0, 0) end
    local ok, resp = pcall(requestsLib.request, 'GET', urlNoCache(url))
    if not ok or not resp then return nil, 'requests: ' .. tostring(resp) end
    local code = tonumber(resp.status_code) or 0
    if code ~= 200 then return nil, 'requests HTTP ' .. tostring(code) end
    local body = resp.text or resp.content
    if not body or body == '' then return nil, L'requests: пустой ответ' end
    if type(onProgress) == 'function' then onProgress(DS_END, #body, #body) end
    return body
end

local function fetchText(url, timeout, onProgress)
    local errors = {}

    if hasRequests then
        local body, err = requestsFetch(url, onProgress)
        if body then return body end
        errors[#errors + 1] = 'requests: ' .. tostring(err)
        logAct('Fetch fail (requests): ' .. tostring(err))
    end
    if hasSecureHttp or (okHttp and http) then
        local body, err = socketFetch(url, onProgress)
        if body then return body end
        errors[#errors + 1] = 'socket: ' .. tostring(err)
        logAct('Fetch fail (socket): ' .. tostring(err))
    end
    if hasRawDownload then
        local body, err = rawFetch(url, timeout, onProgress)
        if body then return body end
        errors[#errors + 1] = 'raw: ' .. tostring(err)
        logAct('Fetch fail (downloadUrlToFile): ' .. tostring(err))
    end

    if #errors == 0 then return nil, L'нет транспорта' end
    return nil, table.concat(errors, ' | ')
end

local function applyVersionText(text)
    local raw = tostring(text or ''):gsub('^\239\187\191', '')
    if #raw > 200 then return 'err' end
    local cleaned = raw:gsub('%s+', '')
    local ver = cleaned:match('^v?([a-zA-Z]?%d+%.%d+%.?%d*)$')
    if not ver then return 'err' end
    remoteVersion = ver
    updateAvailable = verLt(LOCAL_VERSION, ver)
    return updateAvailable and 'new' or 'same'
end

local function scriptPath()
    local ok, info = pcall(thisScript)
    if ok and info then
        local okPath, path = pcall(function() return info.path end)
        if okPath and type(path) == 'string' and path ~= '' then return path end
    end
    return nil
end

local doCheck, doUpdate

-- Открываем фирменное стилизованное окно обновления
local function promptUpdate()
    if not updateAvailable then return end
    if promptedVersion == remoteVersion then return end
    promptedVersion = remoteVersion
    updateModal[0] = true
    updateModalAlpha = 0
    logAct('Update modal opened for ' .. fmtVer(remoteVersion))
end

doCheck = function(silent, thenDownload)
    if updateDownloading then return end
    if not canDownload then
        updaterStatus = L'нет http-транспорта'
        logAct('Updater: no transport')
        if not silent then
            notify(L'Скачивание недоступно на этой сборке', 0xFF0000)
        end
        return
    end

    updateDownloading = true
    updaterStatus = L'проверяю...'
    if not silent then notify(L'Проверяю наличие обновлений...', 0x00CCB3) end

    lua_thread.create(function()
        local ok, body, err = pcall(fetchText, UPDATE_URL_VERSION, 15)
        updateDownloading = false
        if not ok then body, err = nil, tostring(body) end

        if not body then
            updaterStatus = L'ошибка проверки'
            logErr('Update check failed: ' .. tostring(err))
            if not silent then notify(L'Не удалось проверить обновление', 0xFF0000) end
            return
        end

        local st = applyVersionText(body)
        if st == 'new' then
            updaterStatus = L'доступно ' .. fmtVer(remoteVersion)
            logAct('Update available: ' .. fmtVer(remoteVersion) .. ' (local ' .. fmtVer(LOCAL_VERSION) .. ')')
            if not silent or promptedVersion ~= remoteVersion then
                notify(L'Доступно обновление: ' .. fmtVer(remoteVersion), 0xFFAA00)
            end
            if thenDownload then doUpdate() else promptUpdate() end
        elseif st == 'same' then
            updaterStatus = L'последняя версия'
            logAct('Check ok: up to date (' .. fmtVer(LOCAL_VERSION) .. ')')
            if not silent then notify(L'У вас последняя версия: ' .. fmtVer(LOCAL_VERSION), 0x00FF00) end
        else
            updaterStatus = L'неверный ответ'
            logAct('Check failed: version.txt = ' .. tostring(body):sub(1, 120))
            if not silent then notify(L'Не удалось проверить обновление', 0xFF0000) end
        end
    end)
end

doUpdate = function()
    if updateDownloading then
        notify(L'Уже идёт проверка или загрузка', 0x00CCB3)
        return
    end
    if not canDownload then
        notify(L'Скачивание недоступно на этой сборке', 0xFF0000)
        return
    end

    local dest = scriptPath()
    if not dest then
        updaterStatus = L'путь неизвестен'
        notify(L'Не удалось определить путь к скрипту', 0xFF0000)
        return
    end

    updateDownloading = true
    updaterStatus = L'скачиваю ' .. fmtVer(remoteVersion)
    updProg.pct       = 0.05
    updProg.disp      = 0.02
    updProg.bytes     = 0
    updProg.total     = 0
    updProg.stage     = L'Подключаемся к серверу...'
    updProg.startedAt = os.clock()
    if not updateModal[0] then
        updateModal[0] = true
        updateModalAlpha = 0
    end
    notify(L'Скачиваю обновление ' .. fmtVer(remoteVersion) .. '...', 0x00CCB3)

    lua_thread.create(function()
        local function onDlProgress(status, p1, p2)
            if status == DS_END then
                updProg.pct = math.max(updProg.pct, 0.88)
                updProg.stage = L'Файл скачан, проверяем...'
            elseif p2 > 0 and p1 > 0 then
                updProg.bytes = p1
                updProg.total = p2
                updProg.pct = math.max(updProg.pct, math.min(0.88, (p1 / p2) * 0.88))
                updProg.stage = L'Загрузка файла обновления...'
            elseif p1 > 0 then
                updProg.bytes = p1
                updProg.pct = math.max(updProg.pct, math.min(0.84, (p1 / 145000) * 0.84))
                updProg.stage = L'Загрузка файла обновления...'
            else
                updProg.pct = math.max(updProg.pct, 0.14)
            end
        end

        local ok, body, err = pcall(fetchText, UPDATE_URL_SCRIPT, DOWNLOAD_TIMEOUT, onDlProgress)
        if not ok then body, err = nil, tostring(body) end

        if not body or body == '' then
            updateDownloading = false
            updProg.pct = 0; updProg.disp = 0
            updaterStatus = L'ошибка загрузки'
            updProg.stage = updaterStatus
            logErr('Update download failed: ' .. tostring(err))
            notify(L'Ошибка скачивания обновления', 0xFF0000)
            return
        end

        updProg.bytes = #body
        updProg.total = #body
        updProg.pct   = 0.91
        updProg.stage = L'Проверяем целостность файла...'
        wait(120)

        if #body < MIN_SCRIPT_SIZE then
            updateDownloading = false
            updProg.pct = 0; updProg.disp = 0
            updaterStatus = L'файл повреждён'
            updProg.stage = updaterStatus
            logAct('Download rejected: too small (' .. #body .. ' b)')
            notify(L'Скачался битый файл (' .. #body .. L' байт)', 0xFF0000)
            return
        end

        if not body:find('script_name', 1, true) then
            updateDownloading = false
            updProg.pct = 0; updProg.disp = 0
            updaterStatus = L'это не скрипт'
            updProg.stage = updaterStatus
            logAct('Download rejected: no script_name')
            notify(L'На сервере лежит не скрипт', 0xFF0000)
            return
        end

        local dlVer = body:match("script_version%s*%(%s*['\"](v?[a-zA-Z]?%d+%.%d+%.?%d*)['\"]")
        if dlVer and remoteVersion ~= '' and dlVer ~= remoteVersion then
            logAct('Warning: version.txt = ' .. remoteVersion .. ', file = ' .. dlVer)
        end

        updProg.pct   = 0.95
        updProg.stage = L'Устанавливаем обновление...'
        wait(120)

        local tmp = WORK_DIR .. '/hfj_update.lua'
        if not writeFile(tmp, body) then
            updateDownloading = false
            updProg.pct = 0; updProg.disp = 0
            updaterStatus = L'ошибка записи'
            updProg.stage = updaterStatus
            notify(L'Не удалось записать обновление', 0xFF0000)
            return
        end

        local backup = dest .. '.bak'
        local installed = false

        -- 1) штатная замена через rename (с бэкапом)
        os.remove(backup)
        if os.rename(dest, backup) then
            if os.rename(tmp, dest) then
                installed = true
            else
                os.rename(backup, dest)
                os.remove(tmp)
            end
        end

        -- 2) если rename не дал (Android/лок файла) - пробуем перезаписать напрямую
        if not installed then
            if writeFile(dest, body) then
                installed = true
            end
            os.remove(tmp)
        end

        -- 3) совсем не вышло - кладём рядом и просим заменить вручную
        if not installed then
            updateDownloading = false
            updProg.pct = 0; updProg.disp = 0
            local alt = dest:gsub('%.lua$', '') .. '_new.lua'
            if writeFile(alt, body) then
                updaterStatus = L'нужна ручная замена'
                logAct('Install failed, saved to ' .. alt)
                notify(L'Файл занят. Новый сохранён: ' .. alt, 0xFFAA00)
            else
                updaterStatus = L'нет доступа к файлу'
                logAct('Install failed: cannot write ' .. tostring(dest))
                notify(L'Нет доступа к файлу скрипта', 0xFF0000)
            end
            return
        end

        updProg.pct   = 1.0
        updProg.stage = L'Готово! Перезапускаем скрипт :D'
        updateAvailable   = false
        promptedVersion   = nil
        updaterStatus     = L'установлено ' .. fmtVer(dlVer or remoteVersion)
        logAct('Update installed: ' .. fmtVer(dlVer or remoteVersion) .. ' -> ' .. tostring(dest))
        notify(L'Обновление установлено - перезапуск...', 0x00FF00)
        wait(950)

        updateDownloading = false
        updateModal[0]    = false
        wait(200)

        local okInfo, info = pcall(thisScript)
        if okInfo and info then
            local okReload = pcall(function() info:reload() end)
            if okReload then logAct('Script reloaded') end
        end
    end)
end

local function startUpdateCheck()
    logAct('Updater: transports = ' .. updaterTransportsText()
        .. ', local ' .. fmtVer(LOCAL_VERSION))
    if not canDownload then
        updaterStatus = L'нет http-транспорта'
        logAct('Updater: no transport, auto-check skipped')
        return
    end
    lastAutoCheck = os.time()
    lua_thread.create(function()
        wait(AUTO_CHECK_DELAY * 1000)
        if isSampAvailable() then doCheck(true) end
    end)
end

-- ============================================================
--  ТАП-ПАКЕТ
-- ============================================================
local function sendTapPacketWithIndex(index)
    local bs = raknetNewBitStream()
    raknetBitStreamWriteInt8(bs, 0xDC)
    raknetBitStreamWriteInt8(bs, 0x3F)
    raknetBitStreamWriteInt8(bs, 0x2F)
    raknetBitStreamWriteInt8(bs, index)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0x10)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetSendBitStream(bs)
    raknetDeleteBitStream(bs)
end

-- ============================================================
--  УТИЛИТЫ И ОТЧЁТЫ
-- ============================================================
local function stripColors(t)
    if not t then return '' end
    return (t:gsub('{%x%x%x%x%x%x}', ''):gsub('{%x%x%x%x%x%x%x%x}', ''))
end

local ZP_JOB_LIST = {
    { key = 'taxi',       label = L'Такси',               icon = 'taxi'       },
    { key = 'roadworker', label = L'Ремонтник дорог',     icon = 'roadworker' },
    { key = 'trucker',    label = L'Дальнобойщик',        icon = 'trucker'    },
    { key = 'collector',  label = L'Инкассатор',          icon = 'collector'  },
    { key = 'deliverer',  label = L'Развозчик продуктов', icon = 'deliverer'  },
    { key = 'mechanic',   label = L'Механик',             icon = 'mechanic'   },
    { key = 'bus',        label = L'Водитель автобуса',   icon = 'bus'        },
    { key = 'garbage',    label = L'Мусорщик',            icon = 'garbage'    },
}
local ZP_LABEL = {}
for _, j in ipairs(ZP_JOB_LIST) do ZP_LABEL[j.key] = j.label end
local ZP_DIALOG_ID = 8888

local function zpTotal()
    return ZP.taxi + ZP.roadworker + ZP.trucker + ZP.collector
         + ZP.deliverer + ZP.mechanic + ZP.bus + ZP.garbage
end

local function zpReportText()
    local lines = {
        L'Автоловля заказов:',
        string.format(L'  Заказов выполнено: %d', CFG.ordersDone),
        '',
        L'Выплаты по работам:',
        L'  Такси:             $' .. zpFormatMoney(ZP.taxi),
        L'  Ремонтник дорог:   $' .. zpFormatMoney(ZP.roadworker),
        L'  Дальнобойщик:      $' .. zpFormatMoney(ZP.trucker),
        L'  Инкассатор:        $' .. zpFormatMoney(ZP.collector),
        L'  Развозчик:         $' .. zpFormatMoney(ZP.deliverer),
        L'  Механик:           $' .. zpFormatMoney(ZP.mechanic),
        L'  Водитель автобуса: $' .. zpFormatMoney(ZP.bus),
        L'  Мусорщик:          $' .. zpFormatMoney(ZP.garbage),
        '',
        L'Всего по работам: $' .. zpFormatMoney(zpTotal()),
        '',
        L'/resetstat - сброс статистики',
    }
    return table.concat(lines, '\n')
end

local function resetAllStats()
    CFG.ordersDone  = 0
    CFG.moneyEarned = 0
    ZP.taxi, ZP.roadworker, ZP.trucker, ZP.collector = 0, 0, 0, 0
    ZP.deliverer, ZP.mechanic, ZP.bus, ZP.garbage    = 0, 0, 0, 0
    statDispOrders  = 0
    statDispMoney   = 0
    statDispTotal   = 0
    markDirty()
    saveCfg()
end

-- ============================================================
--  СОСТОЯНИЕ АВТОЛОВЛИ И СМЕН (ACTIVE JOB STATE MACHINE)
-- ============================================================
local awaitingDialog          = false
local awaitingExpire          = 0
local lastTapTime             = -CATCH.TAP_COOLDOWN * 1000
local hasActiveOrder          = false
local pendingAccept           = nil
local pendingDialogReply      = nil
local tapSequenceActive       = false
local tapSeqIndex             = 0
local tapSeqNextSend          = 0
local orderConfirmedByServer  = false
local lastAcceptedDialogId    = nil
local lastAcceptedDialogStyle = nil
local lastAcceptAt            = 0
local acceptConfirmExpire     = 0

local JOB_STATE = {
    activeJob           = nil,
    jobStartedAt        = 0,
    lastJobEventAt      = 0,
    nonJobBlockUntil    = 0,
    taxiErrorBlockUntil = 0,
    lastOrderConfirmAt  = 0,
    lastOrderCancelAt   = 0,
    lastOrderErrorAt    = 0,
    orderBurstAt        = 0,
    orderBurstCount     = 0,
    burstRetryUsed      = false,
    firstCatchWarnShown = false,
    taxiHudPayPendingAt = nil,
    busShiftAccum       = 0,
    roadShiftAccum      = 0,
    lastJobHudPayAt     = {},
    lastJobChatPayAt    = {},
    pendingChatPayouts  = {},
}

local function setActiveJob(job, reason)
    if job ~= 'taxi' and (hasActiveOrder or pendingAccept or tapSequenceActive or awaitingDialog or pendingDialogReply) then
        hasActiveOrder          = false
        pendingAccept           = nil
        pendingDialogReply      = nil
        awaitingDialog          = false
        tapSequenceActive       = false
        orderConfirmedByServer  = false
        lastAcceptedDialogId    = nil
        lastAcceptedDialogStyle = nil
        lastAcceptAt            = 0
        acceptConfirmExpire     = 0
        JOB_STATE.taxiHudPayPendingAt = nil
        logAct('Order state cleared on job change -> ' .. tostring(job or 'none') .. ' (' .. tostring(reason or '') .. ')')
    end
    if JOB_STATE.activeJob ~= job then
        if job == 'bus' then JOB_STATE.busShiftAccum = 0 end
        if job == 'roadworker' then JOB_STATE.roadShiftAccum = 0 end
        JOB_STATE.activeJob = job
        JOB_STATE.jobStartedAt = os.clock()
        logAct('ActiveJob -> ' .. tostring(job or 'none') .. ' (' .. tostring(reason or '') .. ')')
    end
    JOB_STATE.lastJobEventAt = os.clock()
end

local function blockNonJob(seconds, reason)
    local untilT = os.clock() + (seconds or 2.5)
    if untilT > JOB_STATE.nonJobBlockUntil then
        JOB_STATE.nonJobBlockUntil = untilT
        logAct('NonJob guard ' .. string.format('%.1fs', seconds or 2.5) .. ': ' .. tostring(reason))
    end
end

local function creditJobPayout(job, amount, sourceTag, silentToast)
    if not job or not ZP[job] or not amount or amount <= 0 then return end
    ZP[job] = ZP[job] + amount
    if job == 'taxi' then
        CFG.moneyEarned = CFG.moneyEarned + amount
    elseif job == 'bus' then
        JOB_STATE.busShiftAccum = JOB_STATE.busShiftAccum + amount
    elseif job == 'roadworker' then
        JOB_STATE.roadShiftAccum = JOB_STATE.roadShiftAccum + amount
    end
    markDirty()
    logAct(string.format('Payout[%s] %s +%d (total %d)',
        tostring(sourceTag or 'log'), job, math.floor(amount), math.floor(ZP[job])))
    if not silentToast then
        notify(L'ЗП ' .. ZP_LABEL[job] .. ': +$' .. zpFormatMoney(amount) ..
            L' | Всего: $' .. zpFormatMoney(ZP[job]), 0x00FF00)
    end
end

-- ============================================================
--  NEOMLOADER LOG TAILER (ОБЛЕГЧЁННЫЙ PACKET 220 + DIALOGTRACKER)
-- ============================================================
local NEOM_POLL_INTERVAL = 0.45   -- бережный опрос (~2 раза/сек, без фризов на Android)
local NEOM_CHUNK_BYTES   = 49152  -- ограниченный размер чтения за кадр (48 КБ)
local MAX_SINGLE_JOB_PAY = 50000000

local NEOM = {
    path           = nil,
    found          = false,
    offset         = 0,
    partial        = '',
    lastPoll       = 0,
    lastHudBalance = nil,
    hasInitBalance = false,
    lastDelta      = 0,
    lastDeltaAt    = 0,
    packetsRead    = 0,
    nextRescanAt   = 0,
    warnedMissing  = false,
}

local function findNeomLogPath()
    local workClean = tostring(WORK_DIR or ''):gsub('/+$', '')
    local parentDir = workClean:match('^(.+)/[^/]+$')
    local candidates = {
        workClean .. '/neomloader.log',
        workClean .. '/logs/neomloader.log',
        parentDir and (parentDir .. '/neomloader.log') or nil,
        workClean .. '/monetloader.log',
        parentDir and (parentDir .. '/monetloader.log') or nil,
        '/sdcard/Android/media/com.arizona21.game.web/neomloader/neomloader.log',
        '/storage/emulated/0/Android/media/com.arizona21.game.web/neomloader/neomloader.log',
        '/sdcard/Android/media/com.arizona.game/neomloader/neomloader.log',
        '/sdcard/Android/media/com.arizona21.game/neomloader/neomloader.log',
        '/sdcard/Android/media/com.arizona21.game.web/monetloader/monetloader.log',
        '/sdcard/Android/media/com.arizona.game/monetloader/monetloader.log',
    }
    for _, p in ipairs(candidates) do
        if p then
            local f = io.open(p, 'rb')
            if f then
                f:close()
                return p
            end
        end
    end
    return nil
end

local function initNeomTailer()
    local p = findNeomLogPath()
    if not p then
        NEOM.path  = nil
        NEOM.found = false
        if not NEOM.warnedMissing then
            NEOM.warnedMissing = true
            logAct('NeomLog not found (WORK_DIR=' .. tostring(WORK_DIR) .. ')')
        end
        return false
    end
    NEOM.path  = p
    NEOM.found = true

    local f = io.open(p, 'rb')
    if not f then
        NEOM.found = false
        return false
    end
    local size = f:seek('end') or 0
    if size > 0 then
        local tailStart = math.max(0, size - 32768)
        f:seek('set', tailStart)
        local tailChunk = f:read('*a') or ''
        local lastRaw = nil
        for rawStr in tailChunk:gmatch("%[Money%] Intercepted Packet 220 HUD balance: %$%-?%d+ %(raw='(%-?%d+)'%)") do
            lastRaw = rawStr
        end
        if lastRaw then
            local b = tonumber(lastRaw)
            if b then
                NEOM.lastHudBalance = b
                NEOM.hasInitBalance = true
            end
        end
    end
    f:close()

    NEOM.offset  = size
    NEOM.partial = ''
    logAct('NeomLog connected: ' .. p .. ' (offset=' .. size
        .. ', initBal=' .. tostring(NEOM.lastHudBalance or 'wait') .. ')')
    return true
end

local function onHudBalanceIncrease(delta)
    local now = os.clock()
    NEOM.lastDelta   = delta
    NEOM.lastDeltaAt = now

    if delta > MAX_SINGLE_JOB_PAY then
        logAct(string.format('Packet220 +%d skipped (>MAX_SINGLE_JOB_PAY)', delta))
        return
    end

    if now < JOB_STATE.nonJobBlockUntil then
        logAct(string.format('Packet220 +%d blocked by NonJob guard', delta))
        return
    end

    if JOB_STATE.lastBattlePassAt > 0 and (now - JOB_STATE.lastBattlePassAt) < 7.5 then
        logAct(string.format('Packet220 +%d blocked by BattlePass guard', delta))
        return
    end

    local job = JOB_STATE.activeJob
    if not job then
        logAct(string.format('Packet220 +%d ignored (no activeJob)', delta))
        return
    end

    -- Защита от дублирования: если этот платёж только что засчитан chat-fallback
    local chatAt = JOB_STATE.lastJobChatPayAt[job] or 0
    if (now - chatAt) < 4.0 then
        logAct(string.format('Packet220 +%d skipped for %s (already counted by chat)', delta, job))
        return
    end

    -- Если в очереди есть отложенный chat-fallback для этой работы — отменяем его (Packet 220 точнее)
    for i = #JOB_STATE.pendingChatPayouts, 1, -1 do
        if JOB_STATE.pendingChatPayouts[i].job == job then
            table.remove(JOB_STATE.pendingChatPayouts, i)
        end
    end

    JOB_STATE.lastJobHudPayAt[job] = now

    if job == 'taxi' and hasActiveOrder and orderConfirmedByServer
       and (now - JOB_STATE.lastOrderConfirmAt) > 3.0 and delta >= 1000 then
        if not JOB_STATE.taxiPayFallbackAt then
            JOB_STATE.taxiPayFallbackAt = now
        end
    end

    local isFrequentTick = ((job == 'bus' or job == 'roadworker') and delta < 100000)
    creditJobPayout(job, delta, 'Packet220', isFrequentTick)
end

local function processNeomLogLine(line)
    if not line or line == '' then return end
    -- Быстрая фильтрация: отсекаем 99% строк BulletTracer/скриптов без тяжёлых regex
    local hasMoney = line:find('[Money]', 1, true) ~= nil
    local hasDlg   = not hasMoney and (line:find('[DialogTracker]', 1, true) ~= nil)
    if not hasMoney and not hasDlg then return end
    if line:find('(script)', 1, true) then return end

    if hasMoney then
        local rawStr = line:match("%[Money%] Intercepted Packet 220 HUD balance: %$%-?%d+ %(raw='(%-?%d+)'%)")
        if rawStr then
            local val = tonumber(rawStr)
            if val then
                if not NEOM.hasInitBalance then
                    NEOM.lastHudBalance = val
                    NEOM.hasInitBalance = true
                    logAct('Packet220 baseline set: $' .. zpFormatMoney(val))
                else
                    local delta = val - NEOM.lastHudBalance
                    NEOM.lastHudBalance = val
                    NEOM.packetsRead = NEOM.packetsRead + 1
                    if delta > 0 then
                        onHudBalanceIncrease(delta)
                    elseif delta < 0 then
                        logAct(string.format('Packet220 expense: %d', delta))
                    end
                end
            end
        end
        return
    end

    local dlgId = line:match("%[DialogTracker%] Incoming ShowDialog RPC: id=(%d+)")
    if dlgId then
        local idNum = tonumber(dlgId)
        if idNum == 27650 then setActiveJob('roadworker', 'DialogTracker#27650')
        elseif idNum == 26920 or idNum == 15324 then setActiveJob('taxi', 'DialogTracker#' .. idNum)
        elseif idNum == 15558 or idNum == 15507 then setActiveJob('trucker', 'DialogTracker#' .. idNum)
        elseif idNum == 282 or idNum == 283 then setActiveJob('bus', 'DialogTracker#' .. idNum)
        elseif idNum == 27384 or idNum == 27379 then setActiveJob('deliverer', 'DialogTracker#' .. idNum)
        elseif idNum == 26815 or idNum == 26237 or idNum == 661 then setActiveJob('mechanic', 'DialogTracker#' .. idNum)
        end
    end
end

local function pollNeomLog(now)
    if not CFG.useLogTracker then return end
    if (now - NEOM.lastPoll) < NEOM_POLL_INTERVAL then return end
    NEOM.lastPoll = now

    if not NEOM.found or not NEOM.path then
        if now >= NEOM.nextRescanAt then
            NEOM.nextRescanAt = now + 5.0
            initNeomTailer()
        end
        return
    end

    local f = io.open(NEOM.path, 'rb')
    if not f then
        NEOM.found = false
        NEOM.nextRescanAt = now + 5.0
        return
    end

    local size = f:seek('end') or 0
    if size < NEOM.offset then
        NEOM.offset  = 0
        NEOM.partial = ''
        NEOM.hasInitBalance = false
        logAct('NeomLog truncated/rotated, offset reset to 0')
    end

    if size == NEOM.offset then
        f:close()
        return
    end

    -- Если накопилось > 512 КБ (например, из-за спама пакетов в фоне), перескакиваем ближе к хвосту чтобы не вешать FPS
    local backlog = size - NEOM.offset
    if backlog > 524288 then
        NEOM.offset  = size - 65536
        NEOM.partial = ''
        logAct(string.format('NeomLog fast-forward (%d bytes backlog)', backlog))
    end

    f:seek('set', NEOM.offset)
    local toRead = math.min(NEOM_CHUNK_BYTES, size - NEOM.offset)
    local chunk = f:read(toRead) or ''
    NEOM.offset = NEOM.offset + #chunk
    f:close()

    if chunk == '' then return end
    local buf = NEOM.partial .. chunk
    local pos = 1
    while true do
        local nl = buf:find('\n', pos, true)
        if not nl then break end
        local line = buf:sub(pos, nl - 1):gsub('\r$', '')
        processNeomLogLine(line)
        pos = nl + 1
    end
    NEOM.partial = buf:sub(pos)
end

local function finishOrder(reason, count)
    pendingDialogReply = nil
    JOB_STATE.taxiPayFallbackAt = nil
    X18.f.resetNearCatchState('finishOrder')
    if count == false then
        if not hasActiveOrder and not pendingAccept and not awaitingDialog and not tapSequenceActive then
            if reason == 'manual' then
                notify(L'Активный заказ или поиск отсутствует', 0xFFAA00)
            end
            return
        end
        hasActiveOrder          = false
        pendingAccept           = nil
        awaitingDialog          = false
        tapSequenceActive       = false
        orderConfirmedByServer  = false
        lastAcceptedDialogId    = nil
        lastAcceptedDialogStyle = nil
        lastAcceptAt            = 0
        acceptConfirmExpire     = 0
        logAct('Order reset (not counted): ' .. tostring(reason))
        notify(L'Заказ сброшен: ' .. tostring(reason), 0xFFAA00)
    else
        if not hasActiveOrder then return end
        hasActiveOrder          = false
        pendingAccept           = nil
        awaitingDialog          = false
        tapSequenceActive       = false
        orderConfirmedByServer  = false
        lastAcceptedDialogId    = nil
        lastAcceptedDialogStyle = nil
        lastAcceptAt            = 0
        acceptConfirmExpire     = 0
        CFG.ordersDone = CFG.ordersDone + 1
        markDirty()
        logAct('Order done: ' .. tostring(reason))
        notify(L'Заказ завершён. Счёт: ' .. CFG.ordersDone, 0x00FF00)
    end
end

local function resetCatchCycle(reason)
    tapSequenceActive = false
    awaitingDialog    = false
    X18.f.resetNearCatchState(reason)
    if reason == 'cancelled/taken' or reason == 'dialog error cancel' then
        lastTapTime = (os.clock() * 1000) - CATCH.TAP_COOLDOWN
    end
    logAct('Reset cycle: ' .. tostring(reason))
end

-- ============================================================
--  СОБЫТИЯ ЧАТА (КОНТЕКСТ СМЕН + PAYDAY + FALLBACK)
-- ============================================================
local SERVER_TAG_PREFIXES = {
    'system', 'server', 'admin', 'event', 'info',
    'vote', 'bonus', 'helper', 'moder', 'log',
    'ahelp', 'report', 'pm', 'sms', 'radio',
}

local function isServerTag(prefix)
    prefix = prefix:lower()
    for _, tag in ipairs(SERVER_TAG_PREFIXES) do
        if prefix == tag then return true end
    end
    return false
end

local function isPlayerMessage(text)
    if not text or text == '' then return false end
    local clean = stripColors(text)
    if clean:find(L'говорит:', 1, true) then return true end
    if clean:find(L'шепчет:', 1, true) then return true end
    if clean:find(L'кричит:', 1, true) then return true end

    local prefix = clean:match('^%s*(%a+)_%a+:')
    if prefix and not isServerTag(prefix) then return true end

    local nick = clean:match('(%a+_%a+)%[%d+%]%s*:')
    if nick then
        local p = nick:match('^(%a+)_')
        if p and not isServerTag(p) then return true end
    end

    if clean:match('[%w_]+%[%d+%]%s*:') or clean:match('^%s*%[%d+%]%s*:') then
        return true
    end
    return false
end

local function isPayDayLine(cleanN)
    return cleanN:find(L'банковский чек', 1, true)
        or cleanN:find(L'текущая сумма в банке', 1, true)
        or cleanN:find(L'текущая сумма на депозите', 1, true)
        or cleanN:find(L'общая заработная плата', 1, true)
        or cleanN:find(L'дивидентный договор', 1, true)
        or cleanN:find(L'баланс на донат-счет', 1, true)
        or cleanN:find(L'премия за работу таксистом', 1, true)
        or cleanN:find(L'чаевых таксиста', 1, true)
end

local function updateJobContextFromChat(cleanN)
    -- Переключение активной работы по явным системным сообщениям
    if cleanN:find(L'вы начали работу таксистом', 1, true) then
        setActiveJob('taxi', 'chat-start'); return
    end
    if cleanN:find(L'вы начали работу ремонтника дорог', 1, true) then
        setActiveJob('roadworker', 'chat-start'); return
    end
    if cleanN:find(L'база дальнобойщиков', 1, true)
       or cleanN:find(L'вы получили транспорт на базе', 1, true)
       or cleanN:find(L'вы подцепили груз', 1, true) then
        setActiveJob('trucker', 'chat-start'); return
    end
    if cleanN:find(L'вы начали работу инкассатором', 1, true)
       or cleanN:find(L'назначенный для разгрузки', 1, true) then
        setActiveJob('collector', 'chat-start'); return
    end
    if cleanN:find(L'работа водителя автобуса', 1, true)
       or cleanN:find(L'водитель автобуса', 1, true) and cleanN:find(L'начал', 1, true) then
        setActiveJob('bus', 'chat-start'); return
    end
    if cleanN:find(L'[развозчик продуктов]', 1, true) then
        setActiveJob('deliverer', 'chat-msg'); return
    end
    if cleanN:find(L'наполненой мусорки', 1, true)
       or cleanN:find(L'наполненной мусорки', 1, true)
       or cleanN:find(L'установите мусорный бак', 1, true)
       or cleanN:find(L'мусоровоз', 1, true)
       or cleanN:find(L'всего мусора:', 1, true) then
        setActiveJob('garbage', 'chat-start'); return
    end
    if cleanN:find(L'прицепили автомобиль к эвакуатору', 1, true)
       or (cleanN:find(L'[диспетчер]', 1, true) and cleanN:find(L'механик', 1, true)) then
        setActiveJob('mechanic', 'chat-start'); return
    end

    -- Защита от нерабочих денежных событий (банк, трейд, рынок, рулетка, PayDay)
    if cleanN:find(L'вы сняли со счета', 1, true)
       or cleanN:find(L'сняли с банковского счета', 1, true)
       or cleanN:find(L'перевел вам', 1, true)
       or cleanN:find(L'перевод от', 1, true)
       or cleanN:find(L'вы продали', 1, true)
       or cleanN:find(L'купил у вас', 1, true)
       or cleanN:find(L'трейд успешно', 1, true)
       or cleanN:find(L'обмен завершен', 1, true)
       or cleanN:find(L'ваш приз:', 1, true)
       or cleanN:find(L'вы выиграли', 1, true)
       or cleanN:find(L'промокод', 1, true)
       or isPayDayLine(cleanN) then
        blockNonJob(isPayDayLine(cleanN) and 3.5 or 2.5, 'chat-nonjob')
    end
end

-- ============================================================
--  c1.8: НОВЫЕ МЕХАНИКИ (ВСЁ СОСТОЯНИЕ — В X18, БЕЗ НОВЫХ LOCAL)
--  ближайший заказ / автофулл / обход мини-игры ремонтника дорог / ларцы / BP-guard
-- ============================================================

-- Точный текст без цветовых тегов SAMP
X18.f.cleanSampText = function(raw)
    if not raw or raw == '' then return '' end
    local s = raw:gsub('{%x%x%x%x%x%x}', ''):gsub('{%x%x%x%x%x%x%x%x}', '')
    s = s:gsub('\t', '  ')
    return s
end

-- Дистанция в метрах из произвольной строки ("1.2 км", "350 м", "distance: 500")
X18.f.parseDistanceMeters = function(rawText)
    if not rawText or rawText == '' then return nil end
    local clean = X18.f.cleanSampText(rawText)
    local low = normalize(clean)

    local afterLabel = low:match(L'дистанц[а-я]*%s*[:%-]?%s*([^\r\n]+)')
        or low:match(L'расстоян[а-я]*%s*[:%-]?%s*([^\r\n]+)')
        or low:match('distance%s*[:%-]?%s*([^\r\n]+)')
    if afterLabel then
        local kmStr = afterLabel:match('(%d+[%.,]?%d*)%s*' .. L'км')
            or afterLabel:match('(%d+[%.,]?%d*)%s*km')
        if kmStr then
            local km = tonumber((kmStr:gsub(',', '.')))
            if km and km >= 0 then return math.floor(km * 1000 + 0.5) end
        end
        local mPart = afterLabel:match('([%d%s%.,]+)%s*' .. L'м')
            or afterLabel:match('([%d%s%.,]+)%s*m%f[%A]')
            or afterLabel:match('([%d%s]+)')
        if mPart then
            local mVal = tonumber((mPart:gsub('[^%d]', '')))
            if mVal and mVal >= 0 then return math.floor(mVal) end
        end
    end

    local kmAny = low:match('(%d+[%.,]%d+)%s*' .. L'км')
        or low:match('(%d+)%s*' .. L'км')
        or low:match('(%d+[%.,]?%d*)%s*km%f[%A]')
    if kmAny then
        local km = tonumber((kmAny:gsub(',', '.')))
        if km and km >= 0 then return math.floor(km * 1000 + 0.5) end
    end

    local noIds = low:gsub('%[%d+%]', ' ')
    local mAny = noIds:match('(%d+%s+%d+)%s*' .. L'м' .. '%f[%A]')
        or noIds:match('(%d+)%s*' .. L'м' .. '%f[%A]')
        or noIds:match('(%d+)%s*m%f[%A]')
    if mAny then
        local mVal = tonumber((mAny:gsub('%s+', '')))
        if mVal and mVal >= 0 then return math.floor(mVal) end
    end
    return nil
end

X18.f.isDistanceInRange = function(distMeters)
    if distMeters == nil then return false end
    local minD = math.max(0, math.floor(tonumber(CFG.minOrderDistance) or 0))
    local maxD = math.max(0, math.floor(tonumber(CFG.maxOrderDistance) or 0))
    if minD > 0 and distMeters < minD then return false end
    if maxD > 0 and distMeters > maxD then return false end
    return true
end

X18.f.formatRangeBadge = function()
    local minD = math.max(0, math.floor(tonumber(CFG.minOrderDistance) or 0))
    local maxD = math.max(0, math.floor(tonumber(CFG.maxOrderDistance) or 0))
    if minD == 0 and maxD == 0 then return L'Без лимита' end
    if minD > 0 and maxD > 0 then return string.format('%d - %d %s', minD, maxD, L'м') end
    if minD > 0 then return string.format(L'от %d м', minD) end
    return string.format(L'до %d м', maxD)
end

-- Один точный frontend-клик P220: Int32 id/subid, без пакетного спама
X18.f.sendFrontendClick = function(interfaceId, id, subId, payloadStr)
    local payload = tostring(payloadStr or '{}')
    local ok, bs = pcall(raknetNewBitStream)
    if not ok or not bs then return false end
    local sent = pcall(function()
        raknetBitStreamWriteInt8(bs, 220)
        raknetBitStreamWriteInt8(bs, 63)
        raknetBitStreamWriteInt8(bs, interfaceId)
        raknetBitStreamWriteInt32(bs, id)
        raknetBitStreamWriteInt32(bs, subId)
        raknetBitStreamWriteInt16(bs, #payload)
        raknetBitStreamWriteString(bs, payload)
        if type(raknetSendBitStreamEx) == 'function' then
            raknetSendBitStreamEx(bs, 1, 10, 1)
        else
            raknetSendBitStream(bs)
        end
    end)
    pcall(raknetDeleteBitStream, bs)
    return sent
end

-- Тап по заказу: индекс слота пишем Int8 — как в рабочей базовой версии
X18.f.sendNearTap = function(index)
    local idx = math.max(0, math.min(127, math.floor(tonumber(index) or 0)))
    local bs = raknetNewBitStream()
    raknetBitStreamWriteInt8(bs, 0xDC)
    raknetBitStreamWriteInt8(bs, 0x3F)
    raknetBitStreamWriteInt8(bs, 0x2F)
    raknetBitStreamWriteInt8(bs, idx)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0x10)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetSendBitStream(bs)
    raknetDeleteBitStream(bs)
end

-- Выбор заказа по настоящему ID из P220 (Int32LE). Старые тап-функции выше не трогаем.
X18.f.pickOrderById = function(orderId)
    local id = math.floor(tonumber(orderId) or 0)
    if id <= 0 then return false end
    local bs = raknetNewBitStream()
    raknetBitStreamWriteInt8(bs, 0xDC)
    raknetBitStreamWriteInt8(bs, 0x3F)
    raknetBitStreamWriteInt8(bs, 0x2F)
    -- ID заказа в формате Int32LE
    raknetBitStreamWriteInt8(bs, id % 256)
    raknetBitStreamWriteInt8(bs, math.floor(id / 256) % 256)
    raknetBitStreamWriteInt8(bs, math.floor(id / 65536) % 256)
    raknetBitStreamWriteInt8(bs, math.floor(id / 16777216) % 256)
    raknetBitStreamWriteInt8(bs, 0x10)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetBitStreamWriteInt8(bs, 0)
    raknetSendBitStream(bs)
    raknetDeleteBitStream(bs)
    return true
end

-- Запасной разбор любого P220: ищем JSON заказа с id + distance.
-- Основная ветка packetType==84 ниже остаётся без изменений.
X18.f.collectMobileOrdersFromRaw = function(raw)
    if not CFG.catchEnabled then return false end
    if type(raw) ~= 'string' or #raw < 8 then return false end
    if not raw:find('"id"', 1, true)
       and not raw:find('"order_id"', 1, true)
       and not raw:find('"orderId"', 1, true) then return false end
    if not raw:find('"distance"', 1, true) and not raw:find('"dist"', 1, true) then return false end

    local added = false
    local now = os.clock()
    local filterStrict = CFG.catchEnabled and CFG.closestCatchEnabled
    for obj in raw:gmatch('{[^{}]+}') do
        local active = obj:match('"active"%s*:%s*"?([^",}]+)"?')
        if active ~= '1' and active ~= 'true' then
            local idStr = obj:match('"id"%s*:%s*"?(%d+)"?')
                or obj:match('"order_id"%s*:%s*"?(%d+)"?')
                or obj:match('"orderId"%s*:%s*"?(%d+)"?')
            local distStr = obj:match('"distance"%s*:%s*([%-+]?%d+%.?%d*)')
                or obj:match('"dist"%s*:%s*([%-+]?%d+%.?%d*)')
            local id   = tonumber(idStr)
            local dist = tonumber(distStr)
            if id and id > 0 and dist and dist > 0 and dist <= 100000 then
                X18.NEAR.mobileOrders[id] = dist
                X18.NEAR.mobileLastAt = now
                added = true
                -- Строгий фильтр: добавляем только реальные ID с дистанцией как кандидатов.
                if filterStrict then
                    local replaced = false
                    for i, existing in ipairs(X18.NEAR.orders) do
                        if tonumber(existing.index) == id then
                            X18.NEAR.orders[i] = { index = id, dist = dist, name = existing.name or '', mobile = true }
                            replaced = true
                            break
                        end
                    end
                    if not replaced then
                        X18.NEAR.orders[#X18.NEAR.orders + 1] = { index = id, dist = dist, name = '', mobile = true }
                    end
                end
            end
        end
    end
    if added and CFG.closestCatchEnabled then
        local collectWindow = CFG.turboCatch and 0.015 or 0.055
        X18.NEAR.lastPacketAt = now
        if filterStrict then
            local waitUntil = (X18.NEAR.filterWaitUntil or 0)
            local maxCollect = waitUntil > 0 and (waitUntil - 0.10) or (now + 0.45)
            X18.NEAR.pickAt = math.min(maxCollect, math.max(tonumber(X18.NEAR.pickAt) or 0, now + collectWindow))
        else
            X18.NEAR.pickAt = now + collectWindow
        end
        X18.NEAR.picking = true
    end
    return added
end

-- Свежий ID заказа из P220: nil, если список устарел или все ID уже пробовали.
X18.f.freshMobileId = function(now)
    if not CFG.catchEnabled then return nil, nil end
    now = now or os.clock()
    if (now - X18.NEAR.mobileLastAt) > 1.0 then return nil, nil end
    local bestId, bestDist = nil, nil
    for id, dist in pairs(X18.NEAR.mobileOrders) do
        if not (X18.NEAR.failedIds[id] and (now - X18.NEAR.failedIds[id]) < 5.0) then
            if bestDist == nil or dist < bestDist then
                bestId, bestDist = id, dist
            end
        end
    end
    return bestId, bestDist
end

-- Единый мост: если есть свежий ID — шлём его, иначе старый тап как в базовой версии.
X18.f.pickOrder = function(index, mobileId, dist)
    local id = tonumber(mobileId)
    if id and id > 0 and X18.f.pickOrderById(id) then
        X18.NEAR.lastPickedId = id
        logAct(string.format('Order pick by id=%d (slot=%s, dist=%s)', id, tostring(index), tostring(dist)))
        return 'id'
    end
    X18.NEAR.lastPickedId = nil
    if type(index) == 'number' then sendTapPacketWithIndex(index) end
    logAct(string.format('Order pick fallback slot=%s dist=%s', tostring(index), tostring(dist)))
    return 'slot'
end

-- Обход мини-игры ремонтника дорог: один клик на событие, с кулдауном
X18.f.triggerRoadBypass = function(sourceTag)
    if not CFG.roadMinigameBypass then return end
    local now = os.clock()
    local is81 = (sourceTag == 'p220/84/81')
    local lastKey = is81 and 'lastBypass81At' or 'lastBypass25At'
    if (now - (X18.VEH[lastKey] or 0)) < 1.5 then return end
    X18.VEH[lastKey] = now
    local iface = is81 and 81 or 25
    local subId = is81 and 0 or -1
    X18.f.sendFrontendClick(iface, 0, subId, '{}')
    logAct('Road minigame bypass: one P220 click iface=' .. iface .. ' sub=' .. subId .. ' (' .. tostring(sourceTag) .. ')')
end

-- ---------- Автозаправка ----------
X18.f.resetAutoFillState = function()
    X18.VEH.gen = X18.VEH.gen + 1
    X18.VEH.gasState = { fuelId = nil, maxGas = nil, currentGas = nil }
end

X18.f.sendGasInteraction = function()
    if type(setGameKeyState) == 'function' then
        pcall(setGameKeyState, 18, 255)
        wait(70)
        pcall(setGameKeyState, 18, 0)
    elseif type(setVirtualKeyDown) == 'function' then
        pcall(setVirtualKeyDown, 0x48, true)
        wait(70)
        pcall(setVirtualKeyDown, 0x48, false)
    end
end

X18.f.pickAnyAvailableFuel = function(types)
    if type(types) == 'table' then
        for _, item in ipairs(types) do
            if type(item) == 'table' and tonumber(item.available) == 1 then
                local fid = tonumber(item.id)
                if fid ~= nil then return fid end
            end
        end
        for _, item in ipairs(types) do
            if type(item) == 'table' and tonumber(item.id) ~= nil then
                return tonumber(item.id)
            end
        end
    end
    local pref = tonumber(CFG.fuelPreferredId)
    if pref and pref >= 0 then return pref end
    return tonumber(X18.VEH.gasState.fuelId) or 0
end

-- Рабочая цепочка из 5 frontend-кликов (как в отдельном скрипте) + защита от повторного входа
X18.f.runAutoFill = function(generation)
    if not CFG.autoFill or generation ~= X18.VEH.gen then return end
    if X18.VEH.autoFillRunning then return end
    local now = os.clock()
    if (now - X18.VEH.lastFuelActionAt) < X18.VEH.fuelCooldownSec then return end

    local maxGas     = tonumber(X18.VEH.gasState.maxGas)
    local currentGas = tonumber(X18.VEH.gasState.currentGas)
    if not maxGas or not currentGas or maxGas <= 0 then return end

    local pct = (currentGas / maxGas) * 100
    local threshold = tonumber(CFG.fuelMinPercent) or 85
    if pct >= threshold then return end

    local amount = math.floor(maxGas - currentGas)
    if amount <= 0 then return end

    local fuelId = tonumber(X18.VEH.gasState.fuelId) or 0
    local iface  = X18.VEH.lastKnownIfaceId or X18.VEH.gasInterfaceId

    X18.VEH.autoFillRunning = true
    X18.VEH.lastFuelActionAt = now
    X18.f.sendFrontendClick(iface, 0, 0, tostring(fuelId))
    X18.f.sendFrontendClick(iface, 1, 0, tostring(amount))
    X18.f.sendFrontendClick(iface, 2, 0, string.format('%d,%d', fuelId, amount))
    X18.f.sendFrontendClick(iface, -1, 0, string.format('%d,%d', fuelId, amount))
    X18.f.sendFrontendClick(iface, -1, 1, string.format('{"fuelId":%d,"amount":%d,"pay":true}', fuelId, amount))
    X18.VEH.autoFillRunning = false

    logAct(string.format('AutoFill: 5 P220 clicks, iface=%d fuelId=%d +%d L (was %.1f%%, limit %d%%)',
        iface, fuelId, amount, pct, threshold))
    notify(string.format(L'Автозаправка: +%d л, оплачено', amount), 0x00FF00)
end

X18.f.tryScheduleAutoFill = function()
    if X18.VEH.gasState.maxGas == nil or X18.VEH.gasState.currentGas == nil then return end
    local generation = X18.VEH.gen
    if type(lua_thread) == 'table' and type(lua_thread.create) == 'function' then
        lua_thread.create(function()
            wait(150)
            X18.f.runAutoFill(generation)
        end)
    else
        X18.f.runAutoFill(generation)
    end
end

X18.f.processFuelFrontend = function(interfaceId, subId, payload)
    if not CFG.autoFill then return false end
    local pStr = tostring(payload or '')
    local pLower = string.lower(pStr)
    local isGasIface = (interfaceId == 48)
        or (interfaceId == 27)
        or (interfaceId == X18.VEH.lastKnownIfaceId and subId ~= nil and tonumber(subId) <= 4)
        or pLower:find('xoomer', 1, true)
        or pLower:find(L'заправочная станция', 1, true)
        or pLower:find(L'выберите тип топлива', 1, true)
        or pLower:find(L'выберите количество топлива', 1, true)
        or pLower:find(L'итого к оплате', 1, true)
        or pLower:find(L'аи-98', 1, true)
        or pLower:find(L'аи-95', 1, true)
        or pLower:find(L'аи-92', 1, true)
        or pLower:find(L'дизель', 1, true)

    if isGasIface then
        X18.VEH.lastKnownIfaceId = interfaceId
        local subNum = tonumber(subId)
        if subNum == 0 then
            local ok, types = pcall(decodeJson, payload)
            if ok and type(types) == 'table' then
                X18.VEH.gasState.fuelId = X18.f.pickAnyAvailableFuel(types)
            end
        elseif subNum == 2 then
            local n = tonumber(payload)
            if n and n > 0 then X18.VEH.gasState.maxGas = n end
        elseif subNum == 3 then
            local n = tonumber(payload)
            if n and n >= 0 then X18.VEH.gasState.currentGas = n end
        end
        X18.f.tryScheduleAutoFill()
        return true
    elseif interfaceId == 8 and subId == 15 then
        local ok, data = pcall(decodeJson, payload)
        if ok and type(data) == 'table' then
            local title = tostring(data.title or '')
            local lower = string.lower(title)
            if title:find(L'Бензоколон', 1, true) or lower:find(L'бензоколон', 1, true)
               or title:find(L'Заправ', 1, true) or lower:find(L'заправ', 1, true)
               or lower:find('gas', 1, true) or lower:find('fuel', 1, true)
               or lower:find('refuel', 1, true) then
                local now = os.clock()
                if (now - X18.VEH.lastFuelActionAt) >= X18.VEH.fuelCooldownSec then
                    local generation = X18.VEH.gen
                    if type(lua_thread) == 'table' and type(lua_thread.create) == 'function' then
                        lua_thread.create(function()
                            wait(100)
                            if CFG.autoFill and generation == X18.VEH.gen then X18.f.sendGasInteraction() end
                        end)
                    end
                end
                return true
            end
        end
    end
    return false
end

-- ---------- Ближайший заказ ----------
X18.f.resetNearCatchState = function(reason)
    X18.NEAR.orders        = {}
    X18.NEAR.pickAt        = 0
    X18.NEAR.picking       = false
    X18.NEAR.pendingOrder  = nil
    X18.NEAR.filterWaitUntil = 0
    -- При отмене/пропуске/выключении фильтра оставляем свежие ID: они нужны обычной ловле.
    if reason ~= 'cancelled/taken' and reason ~= 'dialog-distance' and reason ~= 'filter-off' then
        X18.NEAR.mobileOrders = {}
        X18.NEAR.mobileLastAt = 0
        X18.NEAR.lastPickedId = nil
    end
    if reason then logAct('NearCatch reset: ' .. tostring(reason)) end
end

-- Диапазон сам является выключателем фильтра: 0-0 — обычная ловля, иначе только по дистанции
X18.f.filterRangeActive = function()
    return (math.max(0, math.floor(tonumber(CFG.minOrderDistance) or 0)) > 0)
        or (math.max(0, math.floor(tonumber(CFG.maxOrderDistance) or 0)) > 0)
end

-- Фильтр всегда подчинён главной «Автоловле заказов»
X18.f.syncDistanceFilter = function()
    local shouldBeOn = CFG.catchEnabled and X18.f.filterRangeActive()
    local wasOn = CFG.closestCatchEnabled
    CFG.closestCatchEnabled = shouldBeOn
    if wasOn and not shouldBeOn then
        X18.f.resetNearCatchState('filter-off')
        tapSequenceActive  = false
        awaitingDialog     = false
        pendingAccept      = nil
        pendingDialogReply = nil
    end
end

X18.f.parseNearOrderItem = function(item, fallbackIdx)
    if type(item) ~= 'table' then return nil end
    local idx = tonumber(item.index or item.idx or item.id or item.orderId or item.slot) or fallbackIdx
    local dist = tonumber(item.distance or item.dist or item.meters or item.range or item.radius)
    if dist ~= nil then
        dist = math.floor(dist + 0.5)
    else
        for _, v in pairs(item) do
            if type(v) == 'string' then
                local parsed = X18.f.parseDistanceMeters(v)
                if parsed ~= nil then dist = parsed; break end
            end
        end
    end
    return {
        index = idx,
        dist  = dist,
        name  = tostring(item.name or item.client or item.player or item.nickname or ''),
    }
end

X18.f.collectNearOrdersFromRaw = function(ifaceNum, subNum, payloadStr)
    if not CFG.closestCatchEnabled then return end
    if type(payloadStr) ~= 'string' or payloadStr == '' then return end

    local pLow = normalize(payloadStr)
    local looksLikeTaxiList = (ifaceNum == 47 or ifaceNum == 58 or ifaceNum == 64 or ifaceNum == 72)
        or pLow:find('"distance"', 1, true) ~= nil
        or pLow:find('"dist"', 1, true) ~= nil
        or (pLow:find(L'заказ', 1, true) ~= nil and (pLow:find(L'такс', 1, true) ~= nil or pLow:find(L'клиент', 1, true) ~= nil))
        or (pLow:find('taxi', 1, true) ~= nil and pLow:find('order', 1, true) ~= nil)
    if not looksLikeTaxiList then return end

    local parsedList = {}
    local jsonStart = payloadStr:find('[%[%{]')
    if jsonStart and type(decodeJson) == 'function' then
        local ok, data = pcall(decodeJson, payloadStr:sub(jsonStart))
        if ok and type(data) == 'table' then
            local arr = data
            if type(data.orders) == 'table' then arr = data.orders
            elseif type(data.list) == 'table' then arr = data.list
            elseif type(data.items) == 'table' then arr = data.items
            elseif type(data.data) == 'table' then arr = data.data end
            if #arr > 0 then
                for i, entry in ipairs(arr) do
                    local parsed = X18.f.parseNearOrderItem(entry, i - 1)
                    if parsed and parsed.dist ~= nil then parsedList[#parsedList + 1] = parsed end
                end
            else
                local single = X18.f.parseNearOrderItem(arr, tonumber(subNum) or 0)
                if single and single.dist ~= nil then parsedList[#parsedList + 1] = single end
            end
        end
    end

    if #parsedList == 0 then
        local slot = 0
        for line in payloadStr:gmatch('[^\r\n]+') do
            local distVal = X18.f.parseDistanceMeters(line)
            if distVal ~= nil then
                local explicitIdx = normalize(line):match('^%s*#?(%d+)[%s%.:|%-]')
                parsedList[#parsedList + 1] = {
                    index = tonumber(explicitIdx) or slot,
                    dist  = distVal,
                    name  = line:sub(1, 32),
                }
                slot = slot + 1
            end
        end
    end
    if #parsedList == 0 then return end

    local now = os.clock()
    local filterStrict = CFG.catchEnabled and CFG.closestCatchEnabled
    if (now - X18.NEAR.lastPacketAt) > 0.35 then X18.NEAR.orders = {} end
    X18.NEAR.lastPacketAt = now

    for _, ord in ipairs(parsedList) do
        local replaced = false
        local ordId = tonumber(ord.index)
        if filterStrict then
            -- Строгий фильтр: используем только реальные ID из мобильного списка.
            if ord.mobile and ordId and ordId > 0 then
                ord.index = ordId
                ord.mobile = true
                for i, existing in ipairs(X18.NEAR.orders) do
                    if tonumber(existing.index) == ordId then
                        X18.NEAR.orders[i] = ord
                        replaced = true
                        break
                    end
                end
                if not replaced then X18.NEAR.orders[#X18.NEAR.orders + 1] = ord end
            end
        else
            for i, existing in ipairs(X18.NEAR.orders) do
                if existing.index == ord.index then
                    X18.NEAR.orders[i] = ord
                    replaced = true
                    break
                end
            end
            if not replaced then X18.NEAR.orders[#X18.NEAR.orders + 1] = ord end
        end
    end

    local collectWindow = CFG.turboCatch and 0.015 or 0.055
    if filterStrict then
        -- По модели Taxi_Helper: даём окну сбора добрать кандидатов, не берём преждевременно.
        local waitUntil = (X18.NEAR.filterWaitUntil or 0)
        local maxCollect = waitUntil > 0 and (waitUntil - 0.10) or (now + 0.45)
        X18.NEAR.pickAt = math.min(maxCollect, math.max(tonumber(X18.NEAR.pickAt) or 0, now + collectWindow))
    else
        X18.NEAR.pickAt = now + collectWindow
    end
    X18.NEAR.picking = true
    logAct(string.format('NearCatch collected %d orders (iface=%d, sub=%s, strict=%s)',
        #X18.NEAR.orders, ifaceNum, tostring(subNum), tostring(filterStrict)))
end

X18.f.processNearCatchSelection = function(now)
    if not CFG.closestCatchEnabled then
        if X18.NEAR.picking or X18.NEAR.pendingOrder then X18.f.resetNearCatchState('disabled') end
        return
    end

    if X18.NEAR.pendingOrder and (now - X18.NEAR.pendingOrder.selectedAt) > 4.5 then
        X18.NEAR.pendingOrder = nil
    end
    if not X18.NEAR.picking or now < X18.NEAR.pickAt then return end
    local filterWaiting = (X18.NEAR.filterWaitUntil or 0) > 0 and now < X18.NEAR.filterWaitUntil
    -- Фильтр ждёт P220-список дистанций после чат-заказа: не молчим бесконечно.
    if (X18.NEAR.filterWaitUntil or 0) > 0 and now >= X18.NEAR.filterWaitUntil
       and #X18.NEAR.orders == 0 and (now - X18.NEAR.lastPacketAt) > 1.0 then
        X18.NEAR.filterWaitUntil = 0
        X18.NEAR.picking = false
        X18.NEAR.pickAt  = 0
        X18.NEAR.pendingOrder = nil
        awaitingDialog = false
        pendingAccept = nil
        logAct('NearCatch skip: distance list not received in time')
        notify(L'Фильтр: не удалось проверить дистанцию заказа, пропускаю для безопасности', 0xFFAA00)
        return
    end
    -- Не берём заказ из устаревшего списка: дистанция должна быть свежей
    if (now - X18.NEAR.lastPacketAt) > 1.0 then
        if filterWaiting then
            X18.NEAR.pickAt = now + 0.08
            return
        end
        X18.NEAR.orders  = {}
        X18.NEAR.picking = false
        X18.NEAR.pickAt  = 0
        X18.NEAR.filterWaitUntil = 0
        return
    end
    X18.NEAR.picking = false

    if hasActiveOrder or tapSequenceActive or awaitingDialog or pendingAccept then
        X18.NEAR.orders = {}
        return
    end
    if JOB_STATE.activeJob ~= nil and JOB_STATE.activeJob ~= 'taxi' then
        X18.NEAR.orders = {}
        return
    end
    if now < JOB_STATE.taxiErrorBlockUntil then
        X18.NEAR.orders = {}
        return
    end
    if (now - X18.NEAR.lastTapAt) < 0.35 then
        if (X18.NEAR.filterWaitUntil or 0) > 0 then X18.NEAR.pickAt = now + 0.08 end
        return
    end

    if (type(getActiveInterior) == 'function') and (getActiveInterior() ~= 0) then
        X18.NEAR.orders = {}
        return
    end

    -- Подмешиваем свежие ID из запасного разбора P220 к уже существующему списку
    for id, dist in pairs(X18.NEAR.mobileOrders) do
        if (now - X18.NEAR.mobileLastAt) <= 1.0 and X18.f.isDistanceInRange(dist) then
            local found = false
            for _, ord in ipairs(X18.NEAR.orders) do
                if ord.index == id then
                    ord.mobile = true
                    found = true
                    break
                end
            end
            if not found then
                X18.NEAR.orders[#X18.NEAR.orders + 1] = {
                    index = id, dist = dist, name = '', mobile = true,
                }
            end
        end
    end

    local filterStrict = CFG.catchEnabled and CFG.closestCatchEnabled
    local minDist = math.max(0, math.floor(tonumber(CFG.minOrderDistance) or 0))
    local maxDist = math.max(0, math.floor(tonumber(CFG.maxOrderDistance) or 0))
    local best = nil
    for _, ord in ipairs(X18.NEAR.orders) do
        local ordId = tonumber(ord and ord.index)
        local ordDist = tonumber(ord and ord.dist)
        local isMobileId = ord and ord.mobile and ordId and ordId > 0
        if ordDist ~= nil and ordId ~= nil and X18.f.isDistanceInRange(ordDist) then
            -- Строгий фильтр по модели Taxi_Helper: берём только реальные ID из P220, без слотов.
            if (not filterStrict) or isMobileId then
                if not (X18.NEAR.failedIds[ordId] and (now - X18.NEAR.failedIds[ordId]) < 5.0) then
                    if not best or ordDist < best.dist then
                        best = { index = ordId, dist = ordDist, name = ord.name, mobile = isMobileId }
                    end
                end
            end
        end
    end
    local totalFound = #X18.NEAR.orders
    X18.NEAR.orders = {}

    if not best then
        logAct(string.format('NearCatch skip: no orders in %d-%dm (checked %d, strict=%s)', minDist, maxDist, totalFound, tostring(filterStrict)))
        notify(string.format(L'Фильтр: новый заказ не подходит по дистанции (нужно %d-%d м), пропускаю', minDist, maxDist), 0xFFAA00)
        return
    end

    X18.NEAR.lastTapAt = now
    X18.NEAR.pendingOrder = {
        index = best.index, dist = best.dist, name = best.name,
        selectedAt = now, viaChat = false,
    }
    -- hasActiveOrder не выставляем: диалог подтвердит приём сам
    awaitingDialog          = true
    awaitingExpire          = now + 6.5
    pendingAccept           = now
    orderConfirmedByServer  = false

    if filterStrict then
        -- Строгий фильтр: только реальный ID заказа. Никакого fallback по слоту.
        if not (best.mobile and X18.f.pickOrderById(best.index)) then
            X18.NEAR.lastPickedId = nil
            X18.NEAR.pendingOrder = nil
            awaitingDialog = false
            pendingAccept = nil
            logAct(string.format('NearCatch strict skip: cannot pick by id (index=%s dist=%s)', tostring(best.index), tostring(best.dist)))
            notify(L'Фильтр: не удалось надёжно выбрать заказ по дистанции, пропускаю для безопасности', 0xFFAA00)
            return
        end
        X18.NEAR.lastPickedId = best.index
        logAct(string.format('NearCatch strict pick id=%d dist=%dm (range=%d-%dm)', best.index, best.dist, minDist, maxDist))
    else
        X18.f.pickOrder(best.index, best.mobile and best.index or nil, best.dist)
        logAct(string.format('NearCatch tap index=%d dist=%dm (range=%d-%dm)', best.index, best.dist, minDist, maxDist))
    end
    notify(string.format(L'Ближайший заказ (%d м), забираю...', best.dist), 0x00CCB3)
end

-- ---------- Ларцы и кейсы ----------
X18.CRATE_CFG = {
    META = {
        trucker    = { phrase = L'ларец дальнобойщика' },
        collector  = { phrase = L'ларец инкассатора' },
        roadworker = { phrase = L'кейс frame' },
    },
    VERBS = {
        L'получили', L'получен', L'получил', L'получено',
        L'добавлен', L'добавлено', L'выпал', L'выпало',
        L'найдено', L'нашли', L'нашел', L'нашёл',
        L'выдан', L'выдано', L'зачислен', L'зачислено',
    },
}

X18.f.isCrateAcquire = function(textN)
    if not textN or textN == '' then return false end
    for _, v in ipairs(X18.CRATE_CFG.VERBS) do
        if textN:find(v, 1, true) then return true end
    end
    return false
end

X18.f.crateQty = function(textN)
    local q = textN:match('%((%d+)%s*' .. L'шт')
    if q then return tonumber(q) end
    q = textN:match('x%s*(%d+)') or textN:match(L'х' .. '%s*(%d+)')
    if q then return tonumber(q) end
    return 1
end

X18.f.processCrateDrop = function(textN, textRaw)
    if not X18.f.isCrateAcquire(textN) then return end
    for key, meta in pairs(X18.CRATE_CFG.META) do
        if textN:find(meta.phrase, 1, true) then
            if JOB_STATE.activeJob == key then
                local qty = X18.f.crateQty(textN)
                X18.CRATES[key] = X18.CRATES[key] + qty
                markDirty()
                logAct(string.format('Crate[%s] +%d (total %d) | %s',
                    key, qty, X18.CRATES[key], tostring(textRaw)))
                notify(L'Получен ларцевый предмет (+' .. qty .. L') | Всего: ' .. X18.CRATES[key], 0x00FF00)
            end
            return
        end
    end
end

-- ---------- BattlePass guard ----------
X18.f.isBattlePassText = function(textN)
    if not textN or textN == '' then return false end
    return textN:find('battle pass', 1, true) ~= nil
        or textN:find('battlepass', 1, true) ~= nil
        or textN:find(L'батл пас', 1, true) ~= nil
        or textN:find(L'батлпас', 1, true) ~= nil
        or textN:find(L'боевой пропуск', 1, true) ~= nil
        or textN:find(L'боевого пропуска', 1, true) ~= nil
        or textN:find(L'уровень пропуска', 1, true) ~= nil
        or textN:find(L'награда пропуска', 1, true) ~= nil
        or textN:find(L'награду за уровень', 1, true) ~= nil
        or textN:find(L'опыт пропуска', 1, true) ~= nil
        or (textN:find(L'пропуск', 1, true) ~= nil and (
            textN:find(L'наград', 1, true) ~= nil
            or textN:find(L'уров', 1, true) ~= nil
            or textN:find(L'задан', 1, true) ~= nil))
        or (textN:find(L'бп', 1, true) ~= nil and (
            textN:find(L'наград', 1, true) ~= nil
            or textN:find(L'уров', 1, true) ~= nil
            or textN:find(L'опыт', 1, true) ~= nil))
end

X18.f.blockBattlePass = function(reason)
    JOB_STATE.lastBattlePassAt = os.clock()
    blockNonJob(7.5, reason or 'battle-pass')
    if #JOB_STATE.pendingChatPayouts > 0 then
        JOB_STATE.pendingChatPayouts = {}
        logAct('Pending chat payouts cleared due to Battle Pass')
    end
end

-- ---------- Улучшенный Packet 220: event-хук, P84 / P62 ----------
X18.f.onReceivePacket = function(id, bs, ...)
    if id ~= 220 then return end
    if not CFG.roadMinigameBypass and not CFG.autoFill and not CFG.closestCatchEnabled and not CFG.catchEnabled then return end

    local savedOffset = nil
    if type(raknetBitStreamGetReadOffset) == 'function' then
        local okOff, off = pcall(raknetBitStreamGetReadOffset, bs)
        if okOff then savedOffset = off end
    end

    pcall(function()
        if type(raknetBitStreamIgnoreBits) ~= 'function' then return end
        raknetBitStreamIgnoreBits(bs, 8)

        local packetType = raknetBitStreamReadInt8(bs)
        if packetType == 84 then
            local interfaceid = raknetBitStreamReadInt8(bs)
            local subid       = raknetBitStreamReadInt8(bs)
            local len         = raknetBitStreamReadInt16(bs)
            local encoded     = raknetBitStreamReadInt8(bs)
            local payloadStr  = ''
            if len > 0 then
                if type(raknetBitStreamDecodeString) == 'function' and encoded ~= 0 then
                    payloadStr = raknetBitStreamDecodeString(bs, len + encoded) or ''
                else
                    payloadStr = raknetBitStreamReadString(bs, len) or ''
                end
            end
            local ifaceNum = tonumber(interfaceid)
            local subNum   = tonumber(subid)

            if CFG.roadMinigameBypass and ifaceNum then
                if ifaceNum == 25 then
                    X18.f.triggerRoadBypass('p220/84/25')
                elseif ifaceNum == 81 then
                    X18.f.triggerRoadBypass('p220/84/81')
                end
            end
            if CFG.autoFill and ifaceNum then
                X18.f.processFuelFrontend(ifaceNum, subNum, payloadStr)
            end
            if CFG.closestCatchEnabled and ifaceNum then
                X18.f.collectNearOrdersFromRaw(ifaceNum, subNum, payloadStr)
            end
        elseif packetType == 62 then
            local interfaceid = raknetBitStreamReadInt8(bs)
            local shown       = raknetBitStreamReadBool(bs)
            local ifaceNum    = tonumber(interfaceid)
            if CFG.roadMinigameBypass and ifaceNum == 25 then
                X18.f.triggerRoadBypass('p220/62/25')
            end
            if (ifaceNum == 48 or ifaceNum == 27 or ifaceNum == X18.VEH.lastKnownIfaceId) and not shown then
                X18.f.resetAutoFillState()
            end
        end
    end)

    -- Дополнительный источник ID заказов: читаем весь P220 как строку.
    -- Основную обработку выше и авто-заправку не трогаем, offset восстанавливаем.
    if CFG.catchEnabled and savedOffset ~= nil
       and type(raknetBitStreamSetReadOffset) == 'function'
       and type(raknetBitStreamReadString) == 'function' then
        pcall(function()
            raknetBitStreamSetReadOffset(bs, savedOffset)
            local usedFn = raknetBitStreamGetNumberOfBytesUsed
            local used = (type(usedFn) == 'function') and tonumber(usedFn(bs)) or 0
            if used > 8 and used < 32768 then
                local raw = raknetBitStreamReadString(bs, used)
                if X18.f.collectMobileOrdersFromRaw(raw) then
                    logAct('Mobile order ids collected from P220 raw')
                end
            end
        end)
    end

    if savedOffset ~= nil and type(raknetBitStreamSetReadOffset) == 'function' then
        pcall(raknetBitStreamSetReadOffset, bs, savedOffset)
    end
end

if not X18.P220.viaEvent then
    X18.P220.viaEvent = pcall(addEventHandler, 'onReceivePacket', X18.f.onReceivePacket)
end

function sampev.onServerMessage(color, text)
    local isPlayer = isPlayerMessage(text)
    local cleanRaw = stripColors(text)
    if not isPlayer then logChat(cleanRaw) end

    local cleanN = normalize(cleanRaw)

    -- c1.8: ларцы/кейсы считаем только по серверным сообщениям
    if not isPlayer then X18.f.processCrateDrop(cleanN, cleanRaw) end

    -- При перезаходе / спавне добавляем новую секцию в лог
    if not isPlayer and (cleanN:find(L'добро пожаловать на arizona', 1, true)
       or cleanN:find(L'вы выбрали местом спавна', 1, true)) then
        logInit(L'Реконнект / Вход в игру')
        setActiveJob(nil, 'reconnect')
    end

    if not isPlayer then
        updateJobContextFromChat(cleanN)
    end

    -- c1.8: награды BattlePass не являются заработком на работах
    if not isPlayer and X18.f.isBattlePassText(cleanN) then
        X18.f.blockBattlePass('chat-battlepass')
        return
    end

    local neomActive = CFG.useLogTracker and NEOM.found and NEOM.hasInitBalance
    local now = os.clock()

    -- Сводки конца смены автобусника / ремонтника (включая $0)
    if not isPlayer and cleanN:find(L'рабочий день завершен', 1, true) then
        local amount = zpExtractMoney(cleanRaw)
        local hudAt = JOB_STATE.lastJobHudPayAt['bus'] or 0
        local recentlyCountedByLog = neomActive and ((now - hudAt) < 8.0)
        if neomActive and JOB_STATE.busShiftAccum > 0 then
            notify(L'Смена автобуса завершена: +$' .. zpFormatMoney(JOB_STATE.busShiftAccum)
                .. L' | Всего: $' .. zpFormatMoney(ZP.bus), 0x00FF00)
        elseif amount and amount > 0 and not recentlyCountedByLog then
            creditJobPayout('bus', amount, 'chat-fallback', false)
            JOB_STATE.lastJobChatPayAt['bus'] = now
        end
        JOB_STATE.busShiftAccum = 0
        setActiveJob(nil, 'bus-shift-end')
    elseif not isPlayer and cleanN:find(L'завершили работу ремонтника дорог', 1, true) then
        local amount = zpExtractMoney(cleanRaw)
        local hudAt = JOB_STATE.lastJobHudPayAt['roadworker'] or 0
        local recentlyCountedByLog = neomActive and ((now - hudAt) < 8.0)
        if neomActive and JOB_STATE.roadShiftAccum > 0 then
            notify(L'Смена ремонтника дорог: +$' .. zpFormatMoney(JOB_STATE.roadShiftAccum)
                .. L' | Всего: $' .. zpFormatMoney(ZP.roadworker), 0x00FF00)
        elseif amount and amount > 0 and not recentlyCountedByLog then
            creditJobPayout('roadworker', amount, 'chat-fallback', false)
            JOB_STATE.lastJobChatPayAt['roadworker'] = now
        end
        JOB_STATE.roadShiftAccum = 0
        setActiveJob(nil, 'roadworker-shift-end')
    elseif not isPlayer and not isPayDayLine(cleanN) and not X18.f.isBattlePassText(cleanN) and zpIsPayout(cleanN) then
        -- Разовые выплаты всех работ (без PayDay и чаевых; без дублирования Packet 220)
        local amount = zpExtractMoney(cleanRaw)
        local job    = zpDetectJob(cleanN) or JOB_STATE.activeJob
        if amount and job then
            local hudAt = JOB_STATE.lastJobHudPayAt[job] or 0
            local recentlyCountedByLog = neomActive and ((now - hudAt) < 8.0)
            if recentlyCountedByLog then
                logAct(string.format('Chat payout skipped (already counted via Packet220): %s +%d', job, amount))
            elseif neomActive then
                -- Packet 220 часто приходит в neomloader.log на 0.4с позже чата; ждём до 1.8с перед fallback
                JOB_STATE.pendingChatPayouts[#JOB_STATE.pendingChatPayouts + 1] = {
                    job = job,
                    amount = amount,
                    fireAt = now + 1.8,
                }
            else
                creditJobPayout(job, amount, 'chat-fallback', false)
                JOB_STATE.lastJobChatPayAt[job] = now
            end
        end
    end

    -- Завершение смены / увольнение
    if not isPlayer and (cleanN:find(L'работа водителя мусорщика завершена', 1, true)
        or cleanN:find(L'вы закончили работу', 1, true)
        or cleanN:find(L'вы завершили работу', 1, true)
        or cleanN:find(L'рабочий день окончен', 1, true)
        or cleanN:find(L'рабочий день завершен', 1, true)
        or cleanN:find(L'смена завершена', 1, true)
        or cleanN:find(L'вы уволились', 1, true)) then
        setActiveJob(nil, 'chat-work-end')
    end

    -- Мгновенная остановка автоловли при ошибках такси (виртуальный мир, вне авто, не на смене и т.д.)
    if not isPlayer and (cleanN:find(L'находясь в виртуальном мире', 1, true)
        or cleanN:find(L'не можете работать в такси', 1, true)
        or cleanN:find(L'вы не работаете таксистом', 1, true)
        or cleanN:find(L'должны находиться в такси', 1, true)) then
        JOB_STATE.taxiErrorBlockUntil = os.clock() + 5.0
        if cleanN:find(L'вы не работаете таксистом', 1, true) then
            setActiveJob(nil, 'not-taxi-driver')
        end
        if tapSequenceActive or awaitingDialog or pendingAccept or pendingDialogReply
           or X18.NEAR.picking or X18.NEAR.pendingOrder then
            pendingAccept           = nil
            pendingDialogReply      = nil
            awaitingDialog          = false
            tapSequenceActive       = false
            orderConfirmedByServer  = false
            acceptConfirmExpire     = 0
            X18.f.resetNearCatchState('taxi-server-error')
            logAct('Taxi catch aborted by server error: ' .. cleanRaw)
            notify(L'Ловля остановлена: недоступно в текущей зоне', 0xFFAA00)
        end
        return
    end

    if not isPlayer and (cleanN:find(L'у вас уже принят заказ', 1, true)
        or cleanN:find(L'у вас уже есть активный заказ', 1, true)
        or cleanN:find(L'уже выполняете заказ', 1, true)) then
        if tapSequenceActive or awaitingDialog or pendingAccept or X18.NEAR.picking or X18.NEAR.pendingOrder then
            tapSequenceActive = false
            awaitingDialog    = false
            pendingAccept     = nil
            X18.f.resetNearCatchState('already-has-order')
            if JOB_STATE.activeJob == 'taxi' then
                hasActiveOrder         = true
                orderConfirmedByServer = true
            end
            logAct('Taxi catch stopped: order already active')
        end
        return
    end

    -- Если заказ такси отменили или забрали до того, как мы доехали
    local isChatOrderCancel = (cleanN:find(L'клиент', 1, true) ~= nil and cleanN:find(L'отменил', 1, true) ~= nil and cleanN:find(L'заказ', 1, true) ~= nil)
        or cleanN:find(L'отменил заказ', 1, true) ~= nil
        or cleanN:find(L'заказ уже принят', 1, true) ~= nil
        or cleanN:find(L'заказ недоступен', 1, true) ~= nil
        or cleanN:find(L'заказ не найден', 1, true) ~= nil
        or cleanN:find(L'заказ отмен', 1, true) ~= nil
        or cleanN:find(L'заказ больше не', 1, true) ~= nil
    if not isPlayer and isChatOrderCancel then
        if pendingAccept or hasActiveOrder or awaitingDialog or tapSequenceActive or pendingDialogReply
           or X18.NEAR.picking or X18.NEAR.pendingOrder then
            local wasConfirmed = orderConfirmedByServer
            local nearPick = X18.NEAR.pendingOrder
            if nearPick and nearPick.index ~= nil then
                X18.NEAR.failedIds[nearPick.index] = now
            end
            if X18.NEAR.lastPickedId then
                X18.NEAR.failedIds[X18.NEAR.lastPickedId] = now
                X18.NEAR.lastPickedId = nil
            end
            hasActiveOrder          = false
            pendingAccept           = nil
            pendingDialogReply      = nil
            orderConfirmedByServer  = false
            lastAcceptedDialogId    = nil
            lastAcceptedDialogStyle = nil
            lastAcceptAt            = 0
            acceptConfirmExpire     = 0
            JOB_STATE.taxiPayFallbackAt = nil
            X18.f.resetNearCatchState('cancelled/taken')

            local anyCatchEnabled = CFG.catchEnabled
            local canBurstRetry = anyCatchEnabled and (not wasConfirmed)
                and (not JOB_STATE.burstRetryUsed)
                and (JOB_STATE.orderBurstCount > 1)
                and ((now - JOB_STATE.orderBurstAt) <= 2.5)
                and (now >= JOB_STATE.taxiErrorBlockUntil)

            if canBurstRetry then
                JOB_STATE.burstRetryUsed   = true
                JOB_STATE.lastOrderErrorAt = now
                lastTapTime             = now * 1000
                awaitingDialog          = true
                awaitingExpire          = now + 5.0
                tapSequenceActive       = true
                pendingAccept           = now
                if not CFG.catchEnabled then
                    tapSequenceActive = false
                    awaitingDialog    = false
                    pendingAccept     = nil
                    logAct('NearCatch retry: waiting for next P220 order list')
                elseif CFG.turboCatch then
                    local mid, mdist = X18.f.freshMobileId(now)
                    X18.f.pickOrder(0, mid, mdist)
                    tapSeqIndex    = 1
                    tapSeqNextSend = now + (CATCH.TAP_STEP_TURBO / 1000)
                    logAct('Burst retry (TURBO 0ms) on next order in batch')
                else
                    local reactMs = humanDelayMs(CATCH.REACT_DELAY_MIN, CATCH.REACT_DELAY_MAX)
                    tapSeqIndex    = 0
                    tapSeqNextSend = now + (reactMs / 1000)
                    logAct(string.format('Burst retry (#2 of %d, react=%dms)', JOB_STATE.orderBurstCount, reactMs))
                end
                if type(sampSetCurrentDialogId) == 'function' then sampSetCurrentDialogId(-1) end
                return
            end

            logAct('Order cancelled or taken by another player')
            JOB_STATE.lastOrderCancelAt = now
            if not wasConfirmed then JOB_STATE.lastOrderErrorAt = now end
            resetCatchCycle('cancelled/taken')
            notify(L'Заказ уже занят другим игроком или отменён сервером, жду следующий', 0xFFAA00)
            if type(sampSetCurrentDialogId) == 'function' then sampSetCurrentDialogId(-1) end
            return
        end
    end

    -- Подтверждение заказа ТАКСИ (изолировано от вызовов механика!)
    local isTaxiContext = (JOB_STATE.activeJob == 'taxi' or JOB_STATE.activeJob == nil
        or pendingAccept ~= nil or tapSequenceActive or awaitingDialog
        or X18.NEAR.picking or X18.NEAR.pendingOrder ~= nil)
    if not isPlayer and isTaxiContext and (
          cleanN:find(L'бонус таксиста', 1, true)
       or cleanN:find(L'отправился к клиенту', 1, true)
       or cleanN:find(L'вы приняли заказ', 1, true)
       or (cleanN:find(L'вы приняли вызов', 1, true) and JOB_STATE.activeJob ~= 'mechanic')) then
        setActiveJob('taxi', 'order-confirmed')
        hasActiveOrder                = true
        orderConfirmedByServer        = true
        JOB_STATE.lastOrderConfirmAt  = os.clock()
        JOB_STATE.taxiPayFallbackAt = nil
        pendingAccept                 = nil
        awaitingDialog                = false
        tapSequenceActive             = false
        acceptConfirmExpire           = 0
        X18.f.resetNearCatchState('order-confirmed')
        logAct('Order confirmed by server message')
        notify(L'Заказ принят! Метка на карте', 0x00FF00)
        return
    end

    if hasActiveOrder and not isPlayer and not isPayDayLine(cleanN) then
        if cleanN:find(L'вы доставили клиента', 1, true)
           or cleanN:find(L'вы доставили клиента по имени', 1, true)
           or (cleanN:find(L'[такси]', 1, true) and cleanN:find(L'клиент оплатил', 1, true)) then
            finishOrder(L'доставлен'); return
        end
        if cleanN:find(L'спасибо', 1, true) and cleanN:find(L'подкинул', 1, true) then
            finishOrder(L'спасибо'); return
        end
        if cleanN:find(L'клиент вышел', 1, true)
           or cleanN:find(L'вышел из такси', 1, true)
           or cleanN:find(L'поездка завершена', 1, true) then
            finishOrder(L'клиент вышел'); return
        end
        if cleanN:find(L'вы прервали заказ', 1, true)
           or cleanN:find(L'вы закончили работу', 1, true) then
            finishOrder(L'прерван/закончен', false); return
        end
    end

    local anyCatchEnabled = CFG.catchEnabled
    local filterActive = CFG.catchEnabled and CFG.closestCatchEnabled
    local isExplicitTaxiMsg = cleanN:find(L'[такси]', 1, true) ~= nil
    local isOrderChatLine = false
    if anyCatchEnabled and not isPlayer and not hasActiveOrder
       and (isExplicitTaxiMsg or JOB_STATE.activeJob == 'taxi') then
        for _, pat in ipairs(ORDER_PATTERNS) do
            if cleanN:find(pat, 1, true) then isOrderChatLine = true; break end
        end
        if isOrderChatLine then
            if (now - JOB_STATE.orderBurstAt) <= 1.2 then
                JOB_STATE.orderBurstCount = JOB_STATE.orderBurstCount + 1
            else
                JOB_STATE.orderBurstCount = 1
                JOB_STATE.orderBurstAt    = now
                JOB_STATE.burstRetryUsed  = false
            end
        end
    end

    if anyCatchEnabled
       and not isPlayer
       and not hasActiveOrder
       and not tapSequenceActive
       and not awaitingDialog
       and not pendingAccept
       and os.clock() >= JOB_STATE.taxiErrorBlockUntil
       and (isExplicitTaxiMsg or JOB_STATE.activeJob == nil or JOB_STATE.activeJob == 'taxi') then
        local matched = isOrderChatLine
        if not matched and (isExplicitTaxiMsg or JOB_STATE.activeJob == 'taxi') then
            for _, pat in ipairs(ORDER_PATTERNS) do
                if cleanN:find(pat, 1, true) then matched = true; break end
            end
        end
        if matched then
            local inInterior = (type(getActiveInterior) == 'function') and (getActiveInterior() ~= 0)
            if inInterior then
                logAct('New order skipped: player in interior')
                return
            end
            if (os.clock() * 1000) < lastTapTime + CATCH.TAP_COOLDOWN then return end
            lastTapTime             = os.clock() * 1000
            awaitingDialog          = true
            awaitingExpire          = os.clock() + 7.5
            tapSequenceActive       = true
            pendingAccept           = os.clock()
            orderConfirmedByServer  = false
            lastAcceptedDialogId    = nil
            lastAcceptedDialogStyle = nil
            lastAcceptAt            = 0
            acceptConfirmExpire     = 0
            if filterActive then
                -- Строгий фильтр по модели Taxi_Helper: чат-заказ запускает окно сбора P220.
                -- Не тапаем вслепую, берём только id+dist из нужного диапазона.
                tapSequenceActive  = false
                awaitingDialog     = false
                pendingAccept      = nil
                pendingDialogReply = nil
                X18.NEAR.pendingOrder = nil
                X18.NEAR.picking = true
                X18.NEAR.filterWaitUntil = os.clock() + 1.5
                local strictCollect = CFG.turboCatch and 0.20 or 0.45
                X18.NEAR.pickAt  = math.max(tonumber(X18.NEAR.pickAt) or 0, os.clock() + strictCollect)
                -- Свежие кандидаты из P220 используем; устаревшие отсекаются по lastPacketAt/mobileLastAt.
                logAct('NearCatch strict chat order - collecting P220 candidates')
                notify(L'Новый заказ, проверяю дистанцию...', 0x00CCB3)
            elseif CFG.turboCatch then
                local mid, mdist = X18.f.freshMobileId(os.clock())
                X18.f.pickOrder(0, mid, mdist)
                tapSeqIndex    = 1
                tapSeqNextSend = os.clock() + (CATCH.TAP_STEP_TURBO / 1000)
                logAct('New order (TURBO 0ms) - targeted tap #1')
                notify(L'Новый заказ, ловлю (Турбо 0мс)...', 0x00CCB3)
            else
                -- В обычном режиме делаем быструю живую паузу реакции перед 1-м тапом
                local reactMs = humanDelayMs(CATCH.REACT_DELAY_MIN, CATCH.REACT_DELAY_MAX)
                tapSeqIndex    = 0
                tapSeqNextSend = os.clock() + (reactMs / 1000)
                logAct(string.format('New order (human react=%dms) - waiting', reactMs))
                notify(L'Новый заказ, ловлю (' .. reactMs .. L' мс)...', 0x00CCB3)
            end
        end
    end
end

-- ============================================================
--  СОБЫТИЯ ДИАЛОГОВ
-- ============================================================
local function executeDialogAcceptNow(id, style, delayMs, isTwoStepConfirm)
    sampSendDialogResponse(id, 1, 0, '')
    if type(sampGetCurrentDialogId) == 'function' and type(sampSetCurrentDialogId) == 'function' then
        local okId, curId = pcall(sampGetCurrentDialogId)
        if okId and curId == id then sampSetCurrentDialogId(-1) end
    end
    notify(CFG.turboCatch and L'Авто-приём (Турбо)' or (L'Авто-приём (' .. delayMs .. L' мс)'), 0x00FF00)
    logAct(string.format('Auto-accept id=%s style=%s delay=%dms (%s)',
        tostring(id), tostring(style), delayMs,
        CFG.turboCatch and 'turbo-0ms' or (isTwoStepConfirm and 'human-confirm' or 'human-staggered')))
end

local function sendAcceptDialogNow(id, style, isTwoStepConfirm)
    local delayMs = CFG.turboCatch and 0 or humanDelayMs(CATCH.ACCEPT_DELAY_MIN, CATCH.ACCEPT_DELAY_MAX)
    if delayMs > 0 then
        pendingDialogReply = {
            id = id,
            style = style,
            delayMs = delayMs,
            isTwoStepConfirm = isTwoStepConfirm,
            sendAt = os.clock() + (delayMs / 1000),
        }
    else
        pendingDialogReply = nil
        executeDialogAcceptNow(id, style, 0, isTwoStepConfirm)
    end
end

function sampev.onShowDialog(id, style, title, b1, b2, text)
    logDlg(string.format('id=%s title=%q b1=%q b2=%q',
        tostring(id), tostring(title), tostring(b1), tostring(b2)))

    if tonumber(id) == ZP_DIALOG_ID then return end

    local titleN = normalize(stripColors(title or ''))
    local bodyN  = normalize(stripColors(text or ''))
    local b1N    = normalize(b1 or '')
    local anyCatchEnabled = CFG.catchEnabled

    -- c1.8: диалоги BattlePass не трогаем и деньги с них не считаем
    if X18.f.isBattlePassText(titleN) or X18.f.isBattlePassText(bodyN) then
        X18.f.blockBattlePass('dialog-battlepass:' .. tostring(id))
        return false
    end

    -- Отслеживание контекста смены и нерабочих денежных диалогов
    local idNum = tonumber(id)
    if idNum == 27650 or titleN:find(L'ремонт дорог', 1, true) then
        setActiveJob('roadworker', 'dialog-road')
    elseif idNum == 26920 or idNum == 15324 then
        setActiveJob('taxi', 'dialog-taxi#' .. tostring(idNum))
    elseif idNum == 15558 or idNum == 15507 or titleN:find(L'выбор груза', 1, true) then
        setActiveJob('trucker', 'dialog-trucker')
    elseif idNum == 282 or idNum == 283 or titleN:find(L'автобус', 1, true) then
        setActiveJob('bus', 'dialog-bus')
    elseif idNum == 27384 or idNum == 27379 or titleN:find(L'развозчик продуктов', 1, true) then
        setActiveJob('deliverer', 'dialog-deliverer')
    elseif idNum == 26815 or idNum == 26237 or idNum == 661 or titleN:find(L'механик', 1, true) then
        setActiveJob('mechanic', 'dialog-mechanic')
    end

    if titleN:find(L'банк', 1, true)
       or titleN:find(L'банкомат', 1, true)
       or titleN:find(L'перевод', 1, true)
       or titleN:find(L'лавка', 1, true)
       or titleN:find(L'продаж', 1, true)
       or titleN:find(L'рынок', 1, true)
       or titleN:find(L'аукцион', 1, true)
       or titleN:find(L'обмен', 1, true)
       or titleN:find(L'донат', 1, true)
       or titleN:find(L'трейд', 1, true) then
        blockNonJob(4.0, 'dialog:' .. tostring(id))
    end

    local isPayment = (idNum ~= 15324) and (
        bodyN:find(':cash:', 1, true)
        or bodyN:find(L'вознаграждение', 1, true)
    )
    if isPayment then
        logAct('Payment dialog - NOT touched')
        return
    end

    local isOtherJobDlgId = (
        idNum == 27650 or idNum == 15558 or idNum == 15507
        or idNum == 282 or idNum == 283 or idNum == 285
        or idNum == 27384 or idNum == 27379
        or idNum == 26815 or idNum == 26237 or idNum == 661
        or idNum == 26593 or idNum == 26594 or idNum == 26254
        or idNum == 26243 or idNum == 26244 or idNum == 26245 or idNum == 26246
        or idNum == 27903 or idNum == 27252 or idNum == 26838 or idNum == 28276
    )

    local isOtherJobDlg = isOtherJobDlgId
        or titleN:find(L'аренд', 1, true)
        or titleN:find(L'груз', 1, true)
        or titleN:find(L'дальнобой', 1, true)
        or titleN:find(L'механик', 1, true)
        or titleN:find(L'развозчик', 1, true)
        or titleN:find(L'ремонт дорог', 1, true)
        or titleN:find(L'автобус', 1, true)
        or (titleN:find(L'подтверждение заказа', 1, true) and JOB_STATE.activeJob ~= 'taxi')
        or bodyN:find(L'грузовик', 1, true)
        or bodyN:find(L'арендовать', 1, true)
        or bodyN:find(L'развозчик', 1, true)

    local hasOrderBody = bodyN:find(L'заказ', 1, true)
                      or bodyN:find(L'вызов', 1, true)
                      or bodyN:find(L'такс', 1, true)
                      or bodyN:find(L'клиент', 1, true)
                      or bodyN:find(L'пассажир', 1, true)
                      or bodyN:find(L'маршрут', 1, true)
                      or bodyN:find(L'дистанц', 1, true)
                      or bodyN:find(L'расстоян', 1, true)
                      or bodyN:find(normalize(L'имя:'), 1, true)
                      or bodyN:find(normalize(L'класс авто:'), 1, true)
                      or bodyN:find(normalize(L'пункт назначения:'), 1, true)

    local isConfirmTitle = titleN:find(L'подтверждение', 1, true)
    local isPendingCatch = (pendingAccept and (os.clock() - pendingAccept) < CATCH.PENDING_TIMEOUT)
        or X18.NEAR.pendingOrder ~= nil
    local isTwoStepConfirm = hasActiveOrder and not orderConfirmedByServer and isConfirmTitle
        and hasOrderBody
        and (os.clock() - lastAcceptAt) < 3.5
        and (id ~= lastAcceptedDialogId or lastAcceptedDialogStyle == 2 or lastAcceptedDialogStyle == 4 or lastAcceptedDialogStyle == 5)

    local allowGenericTaxiDlg = (JOB_STATE.activeJob == nil or JOB_STATE.activeJob == 'taxi')
    local isOrderDialog = (not isOtherJobDlg) and (
        idNum == 15324
        or (allowGenericTaxiDlg and isConfirmTitle and hasOrderBody)
        or (allowGenericTaxiDlg and b1N:find(L'принять', 1, true) and hasOrderBody)
    )

    -- Дополнительная проверка: если в тексте диалога есть дистанция, вне диапазона не берём
    if isOrderDialog and CFG.catchEnabled and CFG.closestCatchEnabled and isPendingCatch then
        local minDist = math.max(0, math.floor(tonumber(CFG.minOrderDistance) or 0))
        local maxDist = math.max(0, math.floor(tonumber(CFG.maxOrderDistance) or 0))
        if minDist > 0 or maxDist > 0 then
            local dlgDist = X18.f.parseDistanceMeters(text or '')
            if dlgDist ~= nil then
                logAct(string.format('NearCatch dialog distance: %dm (allowed %d-%dm)', dlgDist, minDist, maxDist))
                if not X18.f.isDistanceInRange(dlgDist) then
                    logAct(string.format('NearCatch dialog rejected: %dm outside %d-%dm', dlgDist, minDist, maxDist))
                    if X18.NEAR.pendingOrder and X18.NEAR.pendingOrder.index ~= nil then
                        X18.NEAR.failedIds[X18.NEAR.pendingOrder.index] = os.clock()
                    end
                    pendingAccept           = nil
                    hasActiveOrder          = false
                    awaitingDialog          = false
                    tapSequenceActive       = false
                    orderConfirmedByServer  = false
                    X18.f.resetNearCatchState('dialog-distance')
                    notify(string.format(L'Фильтр: заказ в %d м вне диапазона (нужно %d-%d м), пропускаю', dlgDist, minDist, maxDist), 0xFFAA00)
                    sampSendDialogResponse(id, 0, 0, '')
                    if type(sampGetCurrentDialogId) == 'function' and type(sampSetCurrentDialogId) == 'function' then
                        local okId, curId = pcall(sampGetCurrentDialogId)
                        if okId and curId == id then sampSetCurrentDialogId(-1) end
                    end
                    return false
                end
            end
        end
    end

    if isOrderDialog and anyCatchEnabled then
        -- Авто-приём не отдельный тумблер: он часть глобальной ловли заказов
        if (((isPendingCatch or idNum == 15324) and not hasActiveOrder) or isTwoStepConfirm) then
            setActiveJob('taxi', 'taxi-auto-accept')
            hasActiveOrder                = true
            pendingAccept                 = nil
            awaitingDialog                = false
            tapSequenceActive             = false
            lastAcceptedDialogId          = id
            lastAcceptedDialogStyle       = style
            lastAcceptAt                  = os.clock()
            JOB_STATE.lastOrderConfirmAt  = os.clock()
            JOB_STATE.taxiPayFallbackAt = nil
            acceptConfirmExpire           = os.clock() + 6.5
            X18.NEAR.pendingOrder         = nil

            sendAcceptDialogNow(id, style, isTwoStepConfirm)
            return false
        elseif (pendingDialogReply ~= nil or (hasActiveOrder and not orderConfirmedByServer and (os.clock() - lastAcceptAt) < 2.5)) then
            -- Повторный пакет ShowDialog#15324 от 2-го тапа в очереди: не шлём Закрыть(0), чтобы не убить текущий Принять(1)
            logAct('Duplicate order dialog suppressed (accept pending)')
            return false
        elseif (hasActiveOrder or ((os.clock() * 1000) - lastTapTime) < (CATCH.PENDING_TIMEOUT * 1000 + 3000)) then
            logAct('Late order dialog - force closing...')
            sampSendDialogResponse(id, 0, 0, '')
            if type(sampGetCurrentDialogId) == 'function' and type(sampSetCurrentDialogId) == 'function' then
                local okId, curId = pcall(sampGetCurrentDialogId)
                if okId and curId == id then sampSetCurrentDialogId(-1) end
            end
            return false
        end
    end

    if idNum == 0 and anyCatchEnabled and JOB_STATE.lastOrderCancelAt > 0
       and (os.clock() - JOB_STATE.lastOrderCancelAt) < 2.5
       and titleN:find(L'информация', 1, true) then
        JOB_STATE.lastOrderCancelAt = 0
        sampSendDialogResponse(id, 1, 0, '')
        if type(sampGetCurrentDialogId) == 'function' and type(sampSetCurrentDialogId) == 'function' then
            local okId, curId = pcall(sampGetCurrentDialogId)
            if okId and curId == id then sampSetCurrentDialogId(-1) end
        end
        logAct('Closed post-cancel info dialog')
        return false
    end

    local isOrderCancelled =
        bodyN:find(L'заказ уже принят', 1, true)
        or bodyN:find(L'заказ отмен', 1, true)
        or bodyN:find(L'отменил заказ', 1, true)
        or bodyN:find(L'заказ недоступен', 1, true)
        or bodyN:find(L'заказ не найден', 1, true)
        or (bodyN:find(L'клиент', 1, true) and bodyN:find(L'отменил', 1, true))

    local isAlreadyInOrder =
        bodyN:find(L'нельзя принять заказ', 1, true)
        or bodyN:find(L'уже выполняете', 1, true)

    if idNum == 0 and anyCatchEnabled and JOB_STATE.lastOrderErrorAt > 0
       and (os.clock() - JOB_STATE.lastOrderErrorAt) < 0.8
       and (titleN:find(L'ошибка', 1, true) or bodyN:find(L'заказ', 1, true)) then
        JOB_STATE.lastOrderErrorAt = 0
        sampSendDialogResponse(id, 1, 0, '')
        if type(sampGetCurrentDialogId) == 'function' and type(sampSetCurrentDialogId) == 'function' then
            local okId, curId = pcall(sampGetCurrentDialogId)
            if okId and curId == id then sampSetCurrentDialogId(-1) end
        end
        return false
    end

    if (isOrderCancelled or isAlreadyInOrder)
       and anyCatchEnabled
       and (pendingAccept or tapSequenceActive or awaitingDialog or hasActiveOrder or pendingDialogReply
            or X18.NEAR.pendingOrder or ((os.clock() * 1000) - lastTapTime) < 6000) then
        if isOrderCancelled then
            pendingDialogReply      = nil
            hasActiveOrder          = false
            orderConfirmedByServer  = false
            lastAcceptedDialogId    = nil
            lastAcceptedDialogStyle = nil
            -- Если перебор очереди ещё идёт по первым слотам, даём шанс следующим индексам
            if tapSequenceActive and tapSeqIndex <= 4 then
                pendingAccept  = os.clock()
                awaitingDialog = true
                logAct('Order slot already taken, scanning next queue index...')
            else
                pendingAccept = nil
                resetCatchCycle('dialog error cancel')
            end
        else
            pendingDialogReply     = nil
            hasActiveOrder         = true
            orderConfirmedByServer = true
            pendingAccept          = nil
            resetCatchCycle('already has order')
        end

        sampSendDialogResponse(id, 1, 0, '')
        if type(sampGetCurrentDialogId) == 'function' and type(sampSetCurrentDialogId) == 'function' then
            local okId, curId = pcall(sampGetCurrentDialogId)
            if okId and curId == id then sampSetCurrentDialogId(-1) end
        end
        return false
    end
end

-- ============================================================
--  UI: HFJ AUTOMOTIVE DASHBOARD (ПАЛИТРА, НЕОМОРФИЗМ, ИКОНКИ)
-- ============================================================
local UI_SCALE = 1.0
local function SC(v) return math.floor(v * UI_SCALE + 0.5) end

local THEME = {
    bg          = imgui.ImVec4(0.10, 0.11, 0.13, 1.00),   -- Глубокий графит (матовый, без стекла)
    barBg       = imgui.ImVec4(0.082, 0.090, 0.108, 1.00),-- Верхняя и нижняя панель
    card        = imgui.ImVec4(0.132, 0.145, 0.172, 1.00),-- Плотная матовая карточка
    cardDark    = imgui.ImVec4(0.088, 0.096, 0.116, 1.00),-- Вдавленный блок / трек
    tile        = imgui.ImVec4(0.150, 0.165, 0.195, 1.00),-- Интерактивная плитка
    tileHover   = imgui.ImVec4(0.178, 0.196, 0.232, 1.00),
    shadowDark  = imgui.ImVec4(0.032, 0.036, 0.046, 0.78),-- Неоморфная тень снизу-справа
    shadowLight = imgui.ImVec4(1.00, 1.00, 1.00, 0.048),  -- Мягкий верхний блик-грань
    accent      = imgui.ImVec4(0.00, 0.80, 0.70, 1.00),   -- Неоново-бирюзовый (Teal)
    accentBright= imgui.ImVec4(0.14, 0.92, 0.82, 1.00),
    accentDark  = imgui.ImVec4(0.00, 0.56, 0.50, 1.00),
    emerald     = imgui.ImVec4(0.12, 0.86, 0.54, 1.00),   -- Изумрудный статус
    text        = imgui.ImVec4(0.94, 0.96, 0.98, 1.00),
    dim         = imgui.ImVec4(0.55, 0.61, 0.69, 1.00),
    danger      = imgui.ImVec4(0.94, 0.34, 0.36, 1.00),
    warn        = imgui.ImVec4(0.98, 0.58, 0.22, 1.00),
}

local function C(v) return imgui.ColorConvertFloat4ToU32(v) end

local function CA(v, alphaMul)
    return imgui.ColorConvertFloat4ToU32(
        imgui.ImVec4(v.x, v.y, v.z, math.max(0, math.min(1, v.w * (alphaMul or 1.0)))))
end

local function LerpVec4(a, b, t)
    return imgui.ImVec4(
        a.x + (b.x - a.x) * t,
        a.y + (b.y - a.y) * t,
        a.z + (b.z - a.z) * t,
        a.w + (b.w - a.w) * t
    )
end

-- Матовая неоморфная карточка с мягкой тенью и скруглением (без прозрачности)
local function DrawNeuBox(DL, x1, y1, x2, y2, r, bgCol, a, borderCol)
    -- Внешняя мягкая тень (2 слоя для плавности)
    DL:AddRectFilled(
        imgui.ImVec2(x1 + SC(4), y1 + SC(5)),
        imgui.ImVec2(x2 + SC(4), y2 + SC(6)),
        CA(THEME.shadowDark, 0.55 * a), r)
    DL:AddRectFilled(
        imgui.ImVec2(x1 + SC(2), y1 + SC(3)),
        imgui.ImVec2(x2 + SC(2), y2 + SC(3)),
        CA(THEME.shadowDark, 0.85 * a), r)
    -- Мягкий верхний левый неоморфный отсвет
    DL:AddRectFilled(
        imgui.ImVec2(x1 - SC(1), y1 - SC(1)),
        imgui.ImVec2(x2 - SC(1), y2 - SC(1)),
        CA(THEME.shadowLight, a), r)
    -- Основная матовая поверхность
    DL:AddRectFilled(
        imgui.ImVec2(x1, y1),
        imgui.ImVec2(x2, y2),
        CA(bgCol or THEME.card, a), r)
    -- Тонкий контур
    if borderCol then
        DL:AddRect(
            imgui.ImVec2(x1, y1),
            imgui.ImVec2(x2, y2),
            CA(borderCol, a), r, 0, SC(1.2))
    else
        DL:AddRect(
            imgui.ImVec2(x1, y1),
            imgui.ImVec2(x2, y2),
            C(imgui.ImVec4(1, 1, 1, 0.04 * a)), r, 0, SC(1))
    end
end

-- Векторные иконки (100% работают на любом Android/Windows шрифте без квадратов)
local function DrawVectorIcon(DL, kind, cx, cy, sz, col)
    local u32 = C(col)
    local lw  = math.max(SC(1.8), sz * 0.13)

    if kind == 'home' then
        local w = sz * 0.52
        local h = sz * 0.44
        DL:AddLine(imgui.ImVec2(cx - w * 1.05, cy - h * 0.05), imgui.ImVec2(cx, cy - h * 0.95), u32, lw)
        DL:AddLine(imgui.ImVec2(cx, cy - h * 0.95), imgui.ImVec2(cx + w * 1.05, cy - h * 0.05), u32, lw)
        DL:AddRect(imgui.ImVec2(cx - w * 0.72, cy - h * 0.15), imgui.ImVec2(cx + w * 0.72, cy + h * 0.85), u32, SC(2), 0, lw)
        DL:AddRectFilled(imgui.ImVec2(cx - w * 0.20, cy + h * 0.25), imgui.ImVec2(cx + w * 0.20, cy + h * 0.85), u32, SC(1))

    elseif kind == 'stats' then
        local bw = math.max(SC(3), sz * 0.20)
        local gap = sz * 0.14
        local base = cy + sz * 0.45
        DL:AddRectFilled(imgui.ImVec2(cx - bw * 1.5 - gap, base - sz * 0.46),
            imgui.ImVec2(cx - bw * 0.5 - gap, base), u32, SC(2))
        DL:AddRectFilled(imgui.ImVec2(cx - bw * 0.5, base - sz * 0.92),
            imgui.ImVec2(cx + bw * 0.5, base), u32, SC(2))
        DL:AddRectFilled(imgui.ImVec2(cx + bw * 0.5 + gap, base - sz * 0.66),
            imgui.ImVec2(cx + bw * 1.5 + gap, base), u32, SC(2))

    elseif kind == 'settings' then
        local rOut = sz * 0.38
        local rIn  = sz * 0.16
        DL:AddCircle(imgui.ImVec2(cx, cy), rOut, u32, 20, lw)
        DL:AddCircle(imgui.ImVec2(cx, cy), rIn, u32, 16, lw * 0.85)
        for i = 0, 5 do
            local ang = i * (math.pi / 3)
            local x1 = cx + math.cos(ang) * (rOut - SC(1))
            local y1 = cy + math.sin(ang) * (rOut - SC(1))
            local x2 = cx + math.cos(ang) * (rOut + sz * 0.15)
            local y2 = cy + math.sin(ang) * (rOut + sz * 0.15)
            DL:AddLine(imgui.ImVec2(x1, y1), imgui.ImVec2(x2, y2), u32, lw)
        end

    elseif kind == 'power' then
        local r = sz * 0.42
        DL:PathClear()
        DL:PathArcTo(imgui.ImVec2(cx, cy + sz * 0.04), r, math.rad(-52), math.rad(232), 28)
        DL:PathStroke(u32, false, lw * 1.25)
        DL:AddLine(imgui.ImVec2(cx, cy - r * 1.08), imgui.ImVec2(cx, cy + r * 0.05), u32, lw * 1.25)

    elseif kind == 'check' then
        DL:AddLine(imgui.ImVec2(cx - sz * 0.36, cy + sz * 0.02),
            imgui.ImVec2(cx - sz * 0.06, cy + sz * 0.32), u32, lw * 1.15)
        DL:AddLine(imgui.ImVec2(cx - sz * 0.06, cy + sz * 0.32),
            imgui.ImVec2(cx + sz * 0.40, cy - sz * 0.28), u32, lw * 1.15)

    elseif kind == 'bolt' then
        DL:AddTriangleFilled(
            imgui.ImVec2(cx + sz * 0.14, cy - sz * 0.48),
            imgui.ImVec2(cx - sz * 0.34, cy + sz * 0.06),
            imgui.ImVec2(cx + sz * 0.04, cy + sz * 0.06), u32)
        DL:AddTriangleFilled(
            imgui.ImVec2(cx - sz * 0.04, cy - sz * 0.04),
            imgui.ImVec2(cx + sz * 0.34, cy - sz * 0.04),
            imgui.ImVec2(cx - sz * 0.14, cy + sz * 0.48), u32)

    elseif kind == 'reset' then
        local r = sz * 0.34
        DL:PathClear()
        DL:PathArcTo(imgui.ImVec2(cx, cy), r, math.rad(-30), math.rad(250), 22)
        DL:PathStroke(u32, false, lw)
        DL:AddTriangleFilled(
            imgui.ImVec2(cx + r * 0.95, cy - r * 0.48),
            imgui.ImVec2(cx + r * 0.45, cy - r * 0.18),
            imgui.ImVec2(cx + r * 1.12, cy + r * 0.05), u32)

    elseif kind == 'spinner' then
        local r = sz * 0.38
        local t = os.clock() * 6.0
        DL:PathClear()
        DL:PathArcTo(imgui.ImVec2(cx, cy), r, t, t + math.rad(240), 24)
        DL:PathStroke(u32, false, lw * 1.1)

    elseif kind == 'taxi' then
        DL:AddRectFilled(imgui.ImVec2(cx - sz * 0.42, cy - sz * 0.05), imgui.ImVec2(cx + sz * 0.42, cy + sz * 0.28), u32, SC(3))
        DL:AddRectFilled(imgui.ImVec2(cx - sz * 0.26, cy - sz * 0.30), imgui.ImVec2(cx + sz * 0.26, cy - sz * 0.03), u32, SC(3))
        DL:AddCircleFilled(imgui.ImVec2(cx - sz * 0.24, cy + sz * 0.30), sz * 0.11, u32)
        DL:AddCircleFilled(imgui.ImVec2(cx + sz * 0.24, cy + sz * 0.30), sz * 0.11, u32)

    elseif kind == 'roadworker' then
        -- Дорожный конус с полосами
        DL:AddTriangleFilled(
            imgui.ImVec2(cx, cy - sz * 0.42),
            imgui.ImVec2(cx - sz * 0.28, cy + sz * 0.30),
            imgui.ImVec2(cx + sz * 0.28, cy + sz * 0.30), u32)
        DL:AddRectFilled(imgui.ImVec2(cx - sz * 0.38, cy + sz * 0.28), imgui.ImVec2(cx + sz * 0.38, cy + sz * 0.40), u32, SC(2))

    elseif kind == 'trucker' then
        DL:AddRectFilled(imgui.ImVec2(cx - sz * 0.45, cy - sz * 0.26), imgui.ImVec2(cx + sz * 0.12, cy + sz * 0.24), u32, SC(2))
        DL:AddRectFilled(imgui.ImVec2(cx + sz * 0.15, cy - sz * 0.14), imgui.ImVec2(cx + sz * 0.45, cy + sz * 0.24), u32, SC(2))
        DL:AddCircleFilled(imgui.ImVec2(cx - sz * 0.26, cy + sz * 0.28), sz * 0.10, u32)
        DL:AddCircleFilled(imgui.ImVec2(cx + sz * 0.28, cy + sz * 0.28), sz * 0.10, u32)

    elseif kind == 'collector' then
        DL:AddRect(imgui.ImVec2(cx - sz * 0.38, cy - sz * 0.22), imgui.ImVec2(cx + sz * 0.38, cy + sz * 0.32), u32, SC(3), 0, lw)
        DL:AddRect(imgui.ImVec2(cx - sz * 0.16, cy - sz * 0.38), imgui.ImVec2(cx + sz * 0.16, cy - sz * 0.22), u32, SC(2), 0, lw * 0.9)
        DL:AddCircleFilled(imgui.ImVec2(cx, cy + sz * 0.05), sz * 0.09, u32)

    elseif kind == 'crate' then
        -- Ларчик: крышка + корпус + замочек
        DL:AddRect(imgui.ImVec2(cx - sz * 0.36, cy - sz * 0.10),
            imgui.ImVec2(cx + sz * 0.36, cy + sz * 0.36), u32, SC(2), 0, lw)
        DL:AddRect(imgui.ImVec2(cx - sz * 0.40, cy - sz * 0.30),
            imgui.ImVec2(cx + sz * 0.40, cy - sz * 0.06), u32, SC(2), 0, lw)
        DL:AddLine(imgui.ImVec2(cx, cy - sz * 0.30), imgui.ImVec2(cx, cy - sz * 0.06), u32, lw)
        DL:AddRectFilled(imgui.ImVec2(cx - sz * 0.08, cy + sz * 0.06),
            imgui.ImVec2(cx + sz * 0.08, cy + sz * 0.22), u32, SC(1))

    elseif kind == 'deliverer' then
        DL:AddRect(imgui.ImVec2(cx - sz * 0.34, cy - sz * 0.32), imgui.ImVec2(cx + sz * 0.34, cy + sz * 0.34), u32, SC(2), 0, lw)
        DL:AddLine(imgui.ImVec2(cx - sz * 0.34, cy - sz * 0.06), imgui.ImVec2(cx + sz * 0.34, cy - sz * 0.06), u32, lw * 0.85)
        DL:AddLine(imgui.ImVec2(cx, cy - sz * 0.32), imgui.ImVec2(cx, cy - sz * 0.06), u32, lw * 0.85)

    elseif kind == 'mechanic' then
        DL:AddLine(imgui.ImVec2(cx - sz * 0.30, cy + sz * 0.30), imgui.ImVec2(cx + sz * 0.22, cy - sz * 0.22), u32, lw * 1.2)
        DL:AddCircle(imgui.ImVec2(cx + sz * 0.26, cy - sz * 0.26), sz * 0.16, u32, 12, lw)

    elseif kind == 'bus' then
        DL:AddRect(imgui.ImVec2(cx - sz * 0.32, cy - sz * 0.36), imgui.ImVec2(cx + sz * 0.32, cy + sz * 0.28), u32, SC(3), 0, lw)
        DL:AddLine(imgui.ImVec2(cx - sz * 0.32, cy + sz * 0.04), imgui.ImVec2(cx + sz * 0.32, cy + sz * 0.04), u32, lw * 0.85)
        DL:AddCircleFilled(imgui.ImVec2(cx - sz * 0.18, cy + sz * 0.32), sz * 0.08, u32)
        DL:AddCircleFilled(imgui.ImVec2(cx + sz * 0.18, cy + sz * 0.32), sz * 0.08, u32)

    elseif kind == 'garbage' then
        DL:AddRect(imgui.ImVec2(cx - sz * 0.28, cy - sz * 0.18), imgui.ImVec2(cx + sz * 0.28, cy + sz * 0.36), u32, SC(2), 0, lw)
        DL:AddLine(imgui.ImVec2(cx - sz * 0.36, cy - sz * 0.24), imgui.ImVec2(cx + sz * 0.36, cy - sz * 0.24), u32, lw)
        DL:AddLine(imgui.ImVec2(cx - sz * 0.10, cy - sz * 0.34), imgui.ImVec2(cx + sz * 0.10, cy - sz * 0.34), u32, lw)

    elseif kind == 'warn' then
        DL:AddLine(imgui.ImVec2(cx, cy - sz * 0.34), imgui.ImVec2(cx, cy + sz * 0.10), u32, lw * 1.15)
        DL:AddCircleFilled(imgui.ImVec2(cx, cy + sz * 0.30), math.max(SC(1.6), lw * 0.72), u32, 12)

    elseif kind == 'error' then
        local d = sz * 0.28
        DL:AddLine(imgui.ImVec2(cx - d, cy - d), imgui.ImVec2(cx + d, cy + d), u32, lw * 1.15)
        DL:AddLine(imgui.ImVec2(cx - d, cy + d), imgui.ImVec2(cx + d, cy - d), u32, lw * 1.15)

    elseif kind == 'info' then
        DL:AddCircleFilled(imgui.ImVec2(cx, cy - sz * 0.28), math.max(SC(1.6), lw * 0.72), u32, 12)
        DL:AddLine(imgui.ImVec2(cx, cy - sz * 0.06), imgui.ImVec2(cx, cy + sz * 0.34), u32, lw * 1.15)
    end
end

-- ============================================================
--  ЛОГОТИП В ШАПКЕ (ФИРМЕННЫЙ ГРАДИЕНТНЫЙ ЗНАЧОК + БРЕНД)
-- ============================================================
local function DrawHeaderLogo(DL, x, y, a)
    local badgeW, badgeH = SC(44), SC(40)
    local r = SC(12)
    local shimmer = 0.5 + 0.5 * math.sin(os.clock() * 2.1)

    -- Внешнее мягкое свечение и тень под значком
    DL:AddRectFilled(
        imgui.ImVec2(x + SC(2), y + SC(3)),
        imgui.ImVec2(x + badgeW + SC(2), y + badgeH + SC(3)),
        CA(THEME.shadowDark, 0.85 * a), r)
    DL:AddRectFilled(
        imgui.ImVec2(x - SC(2), y - SC(2)),
        imgui.ImVec2(x + badgeW + SC(2), y + badgeH + SC(2)),
        C(imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z, (0.12 + 0.08 * shimmer) * a)), r + SC(2))

    -- Многослойный бирюзово-изумрудный градиент
    local botCol = LerpVec4(THEME.accentDark, imgui.ImVec4(0.05, 0.58, 0.44, 1.0), shimmer)
    local topCol = LerpVec4(THEME.accent, THEME.emerald, shimmer * 0.45)
    DL:AddRectFilled(
        imgui.ImVec2(x, y),
        imgui.ImVec2(x + badgeW, y + badgeH),
        CA(botCol, a), r)
    DL:AddRectFilled(
        imgui.ImVec2(x, y),
        imgui.ImVec2(x + badgeW, y + badgeH * 0.62),
        CA(topCol, a), r, 3)
    -- Верхний глянцевый отблик внутри рамки
    DL:AddRectFilled(
        imgui.ImVec2(x + SC(3), y + SC(2)),
        imgui.ImVec2(x + badgeW - SC(3), y + badgeH * 0.28),
        C(imgui.ImVec4(0.55, 1.00, 0.92, 0.34 * a)), r - SC(2), 3)
    -- Аккуратный внутренний светлый кант
    DL:AddRect(
        imgui.ImVec2(x, y),
        imgui.ImVec2(x + badgeW, y + badgeH),
        C(imgui.ImVec4(0.45, 1.00, 0.92, 0.48 * a)), r, 0, SC(1.2))

    -- Жирная монограмма HfJ по центру значка
    if FONT_BIG then imgui.PushFont(FONT_BIG) end
    local mark = 'HfJ'
    local ms = imgui.CalcTextSize(mark)
    DL:AddText(
        imgui.ImVec2(x + (badgeW - ms.x) / 2, y + (badgeH - ms.y) / 2),
        C(imgui.ImVec4(0.04, 0.07, 0.08, a)), mark)
    if FONT_BIG then imgui.PopFont() end

    -- Двухстрочное название бренда справа от эмблемы
    local tx = x + badgeW + SC(10)
    if FONT_SUB then imgui.PushFont(FONT_SUB) end
    local l1 = 'HELP FOR'
    local s1 = imgui.CalcTextSize(l1)
    DL:AddText(imgui.ImVec2(tx, y + SC(3)), CA(THEME.text, a), l1)
    DL:AddText(imgui.ImVec2(tx, y + SC(4) + s1.y), CA(THEME.accentBright, a), 'JOB')
    local jw = imgui.CalcTextSize('JOB').x
    DL:AddText(imgui.ImVec2(tx + jw + SC(6), y + SC(4) + s1.y),
        CA(THEME.dim, 0.75 * a), fmtVer(LOCAL_VERSION))
    if FONT_SUB then imgui.PopFont() end
end

-- ============================================================
--  ВКЛАДКА 1: ГЛАВНАЯ (ПЛАШКА АВТОЛОВЛИ + СТАТУС, ТУМБЛЕРЫ, СБРОС)
-- ============================================================
local function HomeTabFrame()
    local a     = imgui.GetStyle().Alpha
    local avail = imgui.GetContentRegionAvail()
    local w     = math.max(SC(220), avail.x)
    local DL    = imgui.GetWindowDrawList()

    -- Хелпер отрисовки понятного свитча-тумблера (ползунок слева/справа)
    local function DrawSwitchControl(id, x, y, swW, swH, state, onCol)
        local target = state and 1.0 or 0.0
        local cur = tileHover[id]
        if cur == nil then cur = target end
        cur = cur + (target - cur) * 0.25
        if math.abs(target - cur) < 0.005 then cur = target end
        tileHover[id] = cur

        local r = swH / 2
        local trackCol = LerpVec4(THEME.cardDark, onCol or THEME.accent, cur)
        DL:AddRectFilled(imgui.ImVec2(x, y + SC(1.5)), imgui.ImVec2(x + swW, y + swH + SC(1.5)),
            CA(THEME.shadowDark, 0.7 * a), r)
        DL:AddRectFilled(imgui.ImVec2(x, y), imgui.ImVec2(x + swW, y + swH), CA(trackCol, a), r)
        if cur < 0.5 then
            DL:AddRect(imgui.ImVec2(x, y), imgui.ImVec2(x + swW, y + swH),
                C(imgui.ImVec4(1, 1, 1, 0.10 * a)), r, 0, SC(1))
        end

        local knobR = r - SC(3.5)
        local knobX = x + r + cur * (swW - swH)
        local knobY = y + r
        DL:AddCircleFilled(imgui.ImVec2(knobX, knobY + SC(1.5)), knobR, CA(THEME.shadowDark, 0.65 * a), 24)
        DL:AddCircleFilled(imgui.ImVec2(knobX, knobY), knobR,
            C(imgui.ImVec4(0.96, 0.98, 0.99, a)), 24)
    end

    -- 0) Уведомление про первый заказ за сессию: один раз при заходе в меню, скрывается крестиком
    if X18.UI.firstOrderNotice then
        local noteH = SC(44)
        local p = imgui.GetCursorScreenPos()
        imgui.InvisibleButton('##hfj_first_order_note', imgui.ImVec2(w, noteH))
        local noteHov = imgui.IsItemHovered()
        if imgui.IsItemClicked() then X18.UI.firstOrderNotice = false end

        local closeSz = SC(26)
        local closeX = p.x + w - closeSz - SC(12)
        local closeY = p.y + (noteH - closeSz) / 2
        imgui.SetCursorScreenPos(imgui.ImVec2(closeX, closeY))
        imgui.InvisibleButton('##hfj_first_order_close', imgui.ImVec2(closeSz, closeSz))
        if imgui.IsItemClicked() then X18.UI.firstOrderNotice = false end
        local closeHov = imgui.IsItemHovered()

        local noteBg = LerpVec4(imgui.ImVec4(0.17, 0.13, 0.09, 1.0),
            imgui.ImVec4(0.21, 0.16, 0.10, 1.0), noteHov and 1 or 0)
        DrawNeuBox(DL, p.x, p.y, p.x + w, p.y + noteH, SC(12), noteBg, a,
            imgui.ImVec4(THEME.warn.x, THEME.warn.y, THEME.warn.z, 0.45 * a))
        DrawVectorIcon(DL, 'info', p.x + SC(20), p.y + noteH / 2, SC(16), THEME.warn)

        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        local note = u8(L'Первый заказ за сессию может отмениться с ошибкой. Дальше ловит стабильно.')
        local ns = imgui.CalcTextSize(note)
        DL:AddText(imgui.ImVec2(p.x + SC(38), p.y + (noteH - ns.y) / 2), CA(THEME.text, a), note)

        local cx, cy = closeX + closeSz / 2, closeY + closeSz / 2
        local d = SC(4)
        local xcol = closeHov and C(imgui.ImVec4(1, 1, 1, a)) or CA(THEME.dim, a)
        DL:AddLine(imgui.ImVec2(cx - d, cy - d), imgui.ImVec2(cx + d, cy + d), xcol, SC(1.6))
        DL:AddLine(imgui.ImVec2(cx - d, cy + d), imgui.ImVec2(cx + d, cy - d), xcol, SC(1.6))
        if FONT_SUB then imgui.PopFont() end

        imgui.SetCursorScreenPos(imgui.ImVec2(p.x, p.y + noteH))
        imgui.Dummy(imgui.ImVec2(0, SC(8)))
    end

    -- 1) Главная плитка: сама плитка — тумблер автоловли, шестерёнка отдельной кнопкой справа
    do
        local barH = SC(104)
        local p = imgui.GetCursorScreenPos()
        local gearSz = SC(46)
        local gap = SC(10)
        local barW = math.max(SC(120), w - gearSz - gap)

        local on = CFG.catchEnabled
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        -- Показываем выбранный диапазон всегда; при выключенной автоловле он просто не активен
        local rangeSet = X18.f.filterRangeActive()
        local filterOn = rangeSet and on
        local filterText = rangeSet
            and (on and (u8(L'Фильтр: ' .. X18.f.formatRangeBadge()))
                or  u8(L'Фильтр: ' .. X18.f.formatRangeBadge() .. L' (не активен)'))
            or  u8(L'Без фильтра, как обычно')
        local filterCol = filterOn and THEME.accent or THEME.dim

        -- Одна кнопка на всю плитку: ничего не перекрывает её зону
        imgui.InvisibleButton('##hfj_main_catch_bar', imgui.ImVec2(barW, barH))
        local clicked = imgui.IsItemClicked()
        local hovered = imgui.IsItemHovered()
        if clicked then
            CFG.catchEnabled = not CFG.catchEnabled
            -- Главный тумблер — хозяин: выключение снимает и фильтр дистанции
            X18.f.syncDistanceFilter()
            markDirty()
            saveCfg()
            notify(CFG.catchEnabled and L'Автоловля включена' or L'Автоловля выключена',
                CFG.catchEnabled and 0x00FF00 or 0xFFAA00)
        end

        local hv = tileHover['catch_bar'] or 0
        hv = hv + ((hovered and 1 or 0) - hv) * 0.24
        tileHover['catch_bar'] = hv

        local bgCol = on
            and LerpVec4(imgui.ImVec4(0.070, 0.205, 0.155, 1.0), imgui.ImVec4(0.090, 0.235, 0.180, 1.0), hv)
            or  LerpVec4(imgui.ImVec4(0.145, 0.155, 0.175, 1.0), imgui.ImVec4(0.175, 0.188, 0.210, 1.0), hv)
        local borderCol = on
            and imgui.ImVec4(THEME.emerald.x, THEME.emerald.y, THEME.emerald.z, (0.42 + hv * 0.18) * a)
            or  imgui.ImVec4(1, 1, 1, (0.08 + hv * 0.08) * a)
        DrawNeuBox(DL, p.x, p.y, p.x + barW, p.y + barH, SC(16), bgCol, a, borderCol)

        -- Иконка питания
        local iconR = SC(22)
        local icx = p.x + SC(38)
        local icy = p.y + barH / 2
        local iconBg = on and imgui.ImVec4(0.12, 0.38, 0.27, 1.0) or imgui.ImVec4(0.20, 0.22, 0.25, 1.0)
        local iconFg = on and imgui.ImVec4(0.55, 1.00, 0.76, 1.0) or THEME.dim
        DL:AddCircleFilled(imgui.ImVec2(icx, icy), iconR, CA(iconBg, a), 32)
        DrawVectorIcon(DL, 'power', icx, icy, SC(22), iconFg)

        -- Заголовок, статус и подпись фильтра — тремя короткими строками
        local tx = icx + iconR + SC(15)
        if FONT_BIG then imgui.PushFont(FONT_BIG) end
        DL:AddText(imgui.ImVec2(tx, p.y + SC(15)), CA(THEME.text, a), u8(L'Автоловля заказов'))
        if FONT_BIG then imgui.PopFont() end

        local statusText = on and u8(L'Работает') or u8(L'Выключена')
        DL:AddText(imgui.ImVec2(tx, p.y + SC(46)), CA(on and THEME.emerald or THEME.dim, a), statusText)
        DL:AddText(imgui.ImVec2(tx, p.y + SC(72)), CA(filterCol, a), filterText)

        -- Тумблер внутри плитки (просто картинка, состояние берётся из CFG)
        local swW, swH = SC(48), SC(26)
        local swX = p.x + barW - swW - SC(14)
        local swY = p.y + (barH - swH) / 2
        DrawSwitchControl('sw_catch', swX, swY, swW, swH, on, THEME.emerald)

        -- Шестерёнка ВНЕ плитки: отдельная кнопка справа, зоны нажатий не пересекаются
        local gx = p.x + barW + gap
        local gy = p.y + (barH - gearSz) / 2
        imgui.SetCursorScreenPos(imgui.ImVec2(gx, gy))
        imgui.InvisibleButton('##hfj_gear_dist', imgui.ImVec2(gearSz, gearSz))
        if imgui.IsItemClicked() then
            X18.NEAR.minBuf[0] = CFG.minOrderDistance
            X18.NEAR.maxBuf[0] = CFG.maxOrderDistance
            X18.UI.distAlpha = 0
            X18.UI.distanceOpen = true
        end
        local gearHov = imgui.IsItemHovered()

        local ghv = tileHover['gear_dist'] or 0
        ghv = ghv + ((gearHov and 1 or 0) - ghv) * 0.24
        tileHover['gear_dist'] = ghv
        local gearBg = filterOn
            and LerpVec4(imgui.ImVec4(0.10, 0.34, 0.24, 1.0), imgui.ImVec4(0.13, 0.42, 0.30, 1.0), ghv)
            or  LerpVec4(imgui.ImVec4(0.20, 0.22, 0.25, 1.0), imgui.ImVec4(0.25, 0.27, 0.30, 1.0), ghv)
        local gearCol = filterOn and imgui.ImVec4(0.60, 1.00, 0.78, 1.0) or THEME.dim
        local gcx, gcy = gx + gearSz / 2, gy + gearSz / 2
        DL:AddCircleFilled(imgui.ImVec2(gcx, gcy), gearSz / 2, CA(gearBg, a), 24)
        DL:AddCircle(imgui.ImVec2(gcx, gcy), gearSz / 2,
            C(imgui.ImVec4(gearCol.x, gearCol.y, gearCol.z, (filterOn and 0.65 or 0.20) * a)), 24, SC(1.4))
        DrawVectorIcon(DL, 'settings', gcx, gcy, SC(20), gearCol)

        if FONT_SUB then imgui.PopFont() end

        imgui.SetCursorScreenPos(imgui.ImVec2(p.x, p.y + barH))
        imgui.Dummy(imgui.ImVec2(0, SC(10)))
    end

    -- 2) Компактная плитка инструмента для ровной сетки 2×2
    local toolH = SC(72)
    local function DrawToolTile(id, iconKind, title, subtitle, state, onCol, cellW)
        local p = imgui.GetCursorScreenPos()
        imgui.InvisibleButton('##hfj_tool_' .. id, imgui.ImVec2(cellW, toolH))
        local clicked = imgui.IsItemClicked()
        local hovered = imgui.IsItemHovered()

        local hv = tileHover['tool_' .. id] or 0
        hv = hv + ((hovered and 1 or 0) - hv) * 0.24
        tileHover['tool_' .. id] = hv

        local ac = onCol or THEME.accent
        local bg = state
            and LerpVec4(THEME.card, THEME.tileHover, hv * 0.45)
            or  LerpVec4(THEME.card, THEME.tile, hv)
        local border = state
            and imgui.ImVec4(ac.x, ac.y, ac.z, 0.40)
            or  imgui.ImVec4(1, 1, 1, 0.05 + hv * 0.05)
        DrawNeuBox(DL, p.x, p.y, p.x + cellW, p.y + toolH, SC(14), bg, a, border)

        local icx = p.x + SC(26)
        local icy = p.y + toolH / 2
        local iconCol = state and ac or THEME.dim
        DL:AddCircleFilled(imgui.ImVec2(icx, icy), SC(16),
            C(imgui.ImVec4(iconCol.x, iconCol.y, iconCol.z, (state and 0.16 or 0.08) * a)), 24)
        DrawVectorIcon(DL, iconKind, icx, icy, SC(16),
            imgui.ImVec4(iconCol.x, iconCol.y, iconCol.z, a))

        local tx = icx + SC(26)
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        DL:AddText(imgui.ImVec2(tx, p.y + SC(14)), CA(THEME.text, a), title)
        DL:AddText(imgui.ImVec2(tx, p.y + SC(37)), CA(THEME.dim, a), subtitle)

        local swW, swH = SC(40), SC(22)
        local swX = p.x + cellW - swW - SC(14)
        local swY = p.y + (toolH - swH) / 2
        DrawSwitchControl('sw_tool_' .. id, swX, swY, swW, swH, state, ac)
        if FONT_SUB then imgui.PopFont() end

        return clicked
    end

    -- Фильтр дистанции теперь управляется шестерёнкой на главной плитке (отдельной строки больше нет)

    -- 3) Инструменты: авто-приём уже входит в глобальную ловлю, отдельного тумблера нет
    do
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        DL:AddText(imgui.GetCursorScreenPos(), CA(THEME.dim, a), u8(L'ИНСТРУМЕНТЫ'))
        if FONT_SUB then imgui.PopFont() end
        imgui.Dummy(imgui.ImVec2(0, SC(6)))

        local gap = SC(10)
        local cellW = (w - gap) / 2
        local p0 = imgui.GetCursorScreenPos()

        imgui.SetCursorScreenPos(imgui.ImVec2(p0.x, p0.y))
        if DrawToolTile('turbo', 'bolt', u8(L'Турбо-режим'),
                u8(L'0 мс, без задержек'), CFG.turboCatch, THEME.warn, cellW) then
            CFG.turboCatch = not CFG.turboCatch
            markDirty()
            if CFG.turboCatch then notify(L'Внимание: Турбо-ловля включена (0 мс)!', 0xFF0000) end
        end

        imgui.SetCursorScreenPos(imgui.ImVec2(p0.x + cellW + gap, p0.y))
        if DrawToolTile('road_bypass', 'roadworker', u8(L'Обход мини-игры ремонтника дорог'),
                u8(L'Автоматически проходит мини-игру'), CFG.roadMinigameBypass, THEME.emerald, cellW) then
            CFG.roadMinigameBypass = not CFG.roadMinigameBypass
            markDirty()
            saveCfg()
            notify(CFG.roadMinigameBypass
                and L'Обход мини-игры ремонтника дорог включён'
                or  L'Обход мини-игры ремонтника дорог выключен',
                CFG.roadMinigameBypass and 0x00FF00 or 0xFFAA00)
        end

        local y2 = p0.y + toolH + gap
        imgui.SetCursorScreenPos(imgui.ImVec2(p0.x, y2))
        if DrawToolTile('auto_fill', 'bolt', u8(L'Автозаправка'),
                u8(string.format(L'Оплата при баке < %d%%', CFG.fuelMinPercent or 85)),
                CFG.autoFill, THEME.accent, w) then
            CFG.autoFill = not CFG.autoFill
            if not CFG.autoFill then X18.f.resetAutoFillState() end
            markDirty()
            saveCfg()
            notify(CFG.autoFill and L'Автозаправка (AutoFill) включена' or L'Автозаправка (AutoFill) выключена',
                CFG.autoFill and 0x00FF00 or 0xFFAA00)
        end

        imgui.SetCursorScreenPos(imgui.ImVec2(p0.x, y2 + toolH))
        imgui.Dummy(imgui.ImVec2(0, SC(8)))
    end

    -- Предупреждение о Турбо-режиме (если включён)
    if CFG.turboCatch then
        local warnH = SC(38)
        local p = imgui.GetCursorScreenPos()
        DrawNeuBox(DL, p.x, p.y, p.x + w, p.y + warnH, SC(12),
            imgui.ImVec4(0.19, 0.12, 0.13, 1.0), a,
            imgui.ImVec4(THEME.danger.x, THEME.danger.y, THEME.danger.z, 0.45))
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        local wt = u8(L'Задержка 0 мс активна: мгновенный ответ повышает риск бана!')
        local wts = imgui.CalcTextSize(wt)
        DL:AddText(imgui.ImVec2(p.x + SC(16), p.y + (warnH - wts.y) / 2), CA(THEME.danger, a), wt)
        if FONT_SUB then imgui.PopFont() end
        imgui.Dummy(imgui.ImVec2(w, warnH))
        imgui.Dummy(imgui.ImVec2(0, SC(8)))
    end

    -- 3) Нижний блок: Сводка заработка и текущей смены + кнопка "Сбросить заказ"
    do
        local rowH = SC(66)
        local gap  = SC(12)
        local leftW = math.floor((w - gap) * 0.56)
        local rightW = w - gap - leftW
        local p = imgui.GetCursorScreenPos()

        -- Левая карточка: быстрая сводка
        DrawNeuBox(DL, p.x, p.y, p.x + leftW, p.y + rowH, SC(14), THEME.card, a)
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        local jobName = JOB_STATE.activeJob and ZP_LABEL[JOB_STATE.activeJob] or L'Вне смены'
        DL:AddText(imgui.ImVec2(p.x + SC(16), p.y + SC(13)), CA(THEME.dim, a), u8(L'Смена: ') .. u8(jobName))
        DL:AddText(imgui.ImVec2(p.x + SC(16), p.y + SC(37)), CA(THEME.dim, a), u8(L'Всего по работам'))

        local ordVal = u8(L'Заказов: ') .. tostring(CFG.ordersDone)
        local ovs = imgui.CalcTextSize(ordVal)
        DL:AddText(imgui.ImVec2(p.x + leftW - ovs.x - SC(16), p.y + SC(13)),
            CA(JOB_STATE.activeJob and THEME.emerald or THEME.accentBright, a), ordVal)

        local mVal = '$' .. zpFormatMoney(zpTotal())
        local mvs = imgui.CalcTextSize(mVal)
        DL:AddText(imgui.ImVec2(p.x + leftW - mvs.x - SC(16), p.y + SC(37)), CA(THEME.text, a), mVal)
        if FONT_SUB then imgui.PopFont() end

        -- Правая кнопка действия: Сбросить заказ (без тумблера!)
        local bx = p.x + leftW + gap
        imgui.SetCursorScreenPos(imgui.ImVec2(bx, p.y))
        imgui.InvisibleButton('##hfj_reset_order_btn', imgui.ImVec2(rightW, rowH))
        local clicked = imgui.IsItemClicked()
        local hovered = imgui.IsItemHovered()
        if clicked then finishOrder('manual', false) end

        local hv = tileHover['reset_btn'] or 0
        hv = hv + ((hovered and 1 or 0) - hv) * 0.24
        tileHover['reset_btn'] = hv

        local hasAnyOrder = (hasActiveOrder or pendingAccept ~= nil or awaitingDialog or tapSequenceActive
            or X18.NEAR.picking or X18.NEAR.pendingOrder ~= nil)
        local btnBg = hasAnyOrder
            and LerpVec4(imgui.ImVec4(0.24, 0.13, 0.15, 1.0), imgui.ImVec4(0.32, 0.15, 0.17, 1.0), hv)
            or  LerpVec4(THEME.tile, THEME.tileHover, hv)
        local btnBorder = hasAnyOrder
            and imgui.ImVec4(THEME.danger.x, THEME.danger.y, THEME.danger.z, 0.55)
            or  imgui.ImVec4(1, 1, 1, 0.06 + hv * 0.06)

        DrawNeuBox(DL, bx, p.y, bx + rightW, p.y + rowH, SC(14), btnBg, a, btnBorder)

        local btnTxt = u8(L'Сбросить заказ')
        local bts = imgui.CalcTextSize(btnTxt)
        local totalBtnW = SC(22) + SC(8) + bts.x
        local startX = bx + (rightW - totalBtnW) / 2
        local btnCol = hasAnyOrder and THEME.danger or THEME.text
        DrawVectorIcon(DL, 'reset', startX + SC(10), p.y + rowH / 2, SC(18),
            imgui.ImVec4(btnCol.x, btnCol.y, btnCol.z, a))
        DL:AddText(imgui.ImVec2(startX + SC(26), p.y + (rowH - bts.y) / 2), CA(btnCol, a), btnTxt)
    end

    imgui.Dummy(imgui.ImVec2(0, SC(8)))


    imgui.Dummy(imgui.ImVec2(0, SC(10)))
end

-- ============================================================
--  ВКЛАДКА 2: СТАТИСТИКА (ВСЕ РАБОТЫ БЕЗ PAYDAY/ЧАЕВЫХ)
-- ============================================================
local function StatsTabFrame()
    local a     = imgui.GetStyle().Alpha
    local avail = imgui.GetContentRegionAvail()
    local w     = math.max(SC(220), avail.x)
    local totalZp = zpTotal()

    if not statInit then
        statDispOrders = CFG.ordersDone
        statDispMoney  = ZP.taxi
        statDispTotal  = totalZp
        statInit = true
    end
    statDispOrders = statDispOrders + (CFG.ordersDone - statDispOrders) * 0.16
    statDispMoney  = statDispMoney  + (ZP.taxi - statDispMoney)         * 0.16
    statDispTotal  = statDispTotal  + (totalZp - statDispTotal)         * 0.16
    if math.abs(statDispOrders - CFG.ordersDone) < 0.01 then statDispOrders = CFG.ordersDone end
    if math.abs(statDispMoney  - ZP.taxi) < 0.5         then statDispMoney  = ZP.taxi end
    if math.abs(statDispTotal  - totalZp) < 0.5         then statDispTotal  = totalZp end

    -- 1) Крупная цифра заработанного
    do
        local cardH = SC(116)
        local p = imgui.GetCursorScreenPos()
        local DL = imgui.GetWindowDrawList()

        DrawNeuBox(DL, p.x, p.y, p.x + w, p.y + cardH, SC(16), THEME.card, a,
            imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z, 0.25))

        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        DL:AddText(imgui.ImVec2(p.x + SC(20), p.y + SC(16)), CA(THEME.dim, a), u8(L'Заработано по работам'))
        if FONT_SUB then imgui.PopFont() end

        if FONT_HERO then imgui.PushFont(FONT_HERO) elseif FONT_BIG then imgui.PushFont(FONT_BIG) end
        DL:AddText(imgui.ImVec2(p.x + SC(20), p.y + SC(42)), CA(THEME.accentBright, a),
            '$' .. zpFormatMoney(statDispTotal + 0.5))
        if FONT_HERO or FONT_BIG then imgui.PopFont() end

        local rx = p.x + w - SC(18)
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        local tOrd = u8(L'Заказов такси: ') .. tostring(math.floor(statDispOrders + 0.5))
        local ots = imgui.CalcTextSize(tOrd)
        DL:AddText(imgui.ImVec2(rx - ots.x, p.y + SC(26)), CA(THEME.text, a), tOrd)

        local modeLbl = (CFG.useLogTracker and NEOM.found)
            and (L'Учёт: NeomLog (' .. (JOB_STATE.activeJob and ZP_LABEL[JOB_STATE.activeJob] or L'ожидание') .. ')')
            or  L'Учёт: Чат (fallback)'
        local tTax = u8(modeLbl)
        local tts = imgui.CalcTextSize(tTax)
        DL:AddText(imgui.ImVec2(rx - tts.x, p.y + SC(56)),
            CA((CFG.useLogTracker and NEOM.found) and THEME.emerald or THEME.dim, a), tTax)
        if FONT_SUB then imgui.PopFont() end

        imgui.Dummy(imgui.ImVec2(w, cardH))
        imgui.Dummy(imgui.ImVec2(0, SC(12)))
    end

    -- 2) Заработок по работам — компактная сетка в два столбца
    do
        local rowH  = SC(66)
        local gapX  = SC(10)
        local gapY  = SC(8)
        local cellW = (w - gapX) / 2
        local rows  = math.ceil(#ZP_JOB_LIST / 2)
        local p0    = imgui.GetCursorScreenPos()

        for i, job in ipairs(ZP_JOB_LIST) do
            local col = (i - 1) % 2
            local row = math.floor((i - 1) / 2)
            local x = p0.x + col * (cellW + gapX)
            local y = p0.y + row * (rowH + gapY)
            local val = ZP[job.key] or 0
            local DL = imgui.GetWindowDrawList()

            DrawNeuBox(DL, x, y, x + cellW, y + rowH, SC(12), THEME.card, a,
                imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z,
                    (val > 0 and 0.32 or 0.10) * a))

            local iconCol = val > 0 and THEME.accentBright or THEME.dim
            local icx, icy = x + SC(22), y + SC(20)
            DL:AddCircleFilled(imgui.ImVec2(icx, icy), SC(12),
                C(imgui.ImVec4(iconCol.x, iconCol.y, iconCol.z, (val > 0 and 0.14 or 0.06) * a)), 20)
            DrawVectorIcon(DL, job.icon, icx, icy, SC(15),
                imgui.ImVec4(iconCol.x, iconCol.y, iconCol.z, a))

            if FONT_SUB then imgui.PushFont(FONT_SUB) end
            DL:AddText(imgui.ImVec2(x + SC(42), y + SC(12)), CA(THEME.text, a), u8(job.label))
            if FONT_SUB then imgui.PopFont() end

            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            local valTxt = '$' .. zpFormatMoney(val)
            DL:AddText(imgui.ImVec2(x + SC(42), y + SC(38)),
                CA(val > 0 and THEME.accentBright or THEME.dim, a), valTxt)
            if FONT_BIG then imgui.PopFont() end
        end

        imgui.Dummy(imgui.ImVec2(w, rows * (rowH + gapY) - gapY))
    end

    -- Ларцы вынесены в отдельную подвкладку (см. ниже)

    -- 3) Сброс статистики внизу (с защитным подтверждением)
    imgui.Dummy(imgui.ImVec2(0, SC(24)))
    do
        local now = os.clock()
        if resetConfirmZp > 0 and now > resetConfirmZp then resetConfirmZp = 0 end
        if resetConfirmAll > 0 and now > resetConfirmAll then resetConfirmAll = 0 end

        local gap = SC(12)
        local halfW = (w - gap) / 2
        local p = imgui.GetCursorScreenPos()

        imgui.SetCursorScreenPos(p)
        imgui.BeginGroup()
        imgui.PushItemWidth(halfW)
        local lblZp = resetConfirmZp > 0 and u8(L'Подтвердить сброс ЗП?') or u8(L'Сбросить только ЗП')
        local pBtn1 = imgui.GetCursorScreenPos()
        local DL = imgui.GetWindowDrawList()
        imgui.InvisibleButton('##hfj_reset_zp', imgui.ImVec2(halfW, SC(44)))
        if imgui.IsItemClicked() then
            if resetConfirmZp > 0 then
                ZP.taxi, ZP.roadworker, ZP.trucker, ZP.collector = 0, 0, 0, 0
                ZP.deliverer, ZP.mechanic, ZP.bus, ZP.garbage    = 0, 0, 0, 0
                statDispTotal = 0
                resetConfirmZp = 0
                markDirty(); saveCfg()
                notify(L'Счётчик ЗП сброшен')
            else
                resetConfirmZp = now + 4.0
            end
        end
        local hov1 = imgui.IsItemHovered()
        DrawNeuBox(DL, pBtn1.x, pBtn1.y, pBtn1.x + halfW, pBtn1.y + SC(44), SC(12),
            resetConfirmZp > 0 and imgui.ImVec4(0.26, 0.14, 0.16, 1.0) or (hov1 and THEME.tileHover or THEME.cardDark),
            a, resetConfirmZp > 0 and THEME.danger or nil)
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        local ts1 = imgui.CalcTextSize(lblZp)
        DL:AddText(imgui.ImVec2(pBtn1.x + (halfW - ts1.x) / 2, pBtn1.y + (SC(44) - ts1.y) / 2),
            CA(resetConfirmZp > 0 and THEME.danger or THEME.dim, a), lblZp)
        if FONT_SUB then imgui.PopFont() end
        imgui.PopItemWidth()
        imgui.EndGroup()

        imgui.SetCursorScreenPos(imgui.ImVec2(p.x + halfW + gap, p.y))
        local lblAll = resetConfirmAll > 0 and u8(L'Нажмите снова для сброса!') or u8(L'Сбросить всю статистику')
        local pBtn2 = imgui.GetCursorScreenPos()
        imgui.InvisibleButton('##hfj_reset_all', imgui.ImVec2(halfW, SC(44)))
        if imgui.IsItemClicked() then
            if resetConfirmAll > 0 then
                resetAllStats()
                resetConfirmAll = 0
                notify(L'Вся статистика сброшена')
            else
                resetConfirmAll = now + 4.0
            end
        end
        local hov2 = imgui.IsItemHovered()
        DrawNeuBox(DL, pBtn2.x, pBtn2.y, pBtn2.x + halfW, pBtn2.y + SC(44), SC(12),
            resetConfirmAll > 0 and imgui.ImVec4(0.28, 0.12, 0.14, 1.0) or (hov2 and THEME.tileHover or THEME.cardDark),
            a, resetConfirmAll > 0 and THEME.danger or nil)
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        local ts2 = imgui.CalcTextSize(lblAll)
        DL:AddText(imgui.ImVec2(pBtn2.x + (halfW - ts2.x) / 2, pBtn2.y + (SC(44) - ts2.y) / 2),
            CA(resetConfirmAll > 0 and THEME.danger or THEME.dim, a), lblAll)
        if FONT_SUB then imgui.PopFont() end
    end

    imgui.Dummy(imgui.ImVec2(0, SC(14)))
end

-- ============================================================
--  ВКЛАДКА 4: ЛАРЦЫ И КЕЙСЫ (ОТДЕЛЬНЫЙ ПУНКТ НИЖНЕЙ ПАНЕЛИ)
-- ============================================================
local function CratesTabFrame()
    local a     = imgui.GetStyle().Alpha
    local avail = imgui.GetContentRegionAvail()
    local w     = math.max(SC(220), avail.x)
    local DL    = imgui.GetWindowDrawList()

        -- Заголовок подвкладки
        do
            local cardH = SC(92)
            local p = imgui.GetCursorScreenPos()
            DrawNeuBox(DL, p.x, p.y, p.x + w, p.y + cardH, SC(16), THEME.card, a,
                imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z, 0.28 * a))

            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            DL:AddText(imgui.ImVec2(p.x + SC(20), p.y + SC(14)), CA(THEME.text, a), u8(L'Ларцы и кейсы'))
            if FONT_BIG then imgui.PopFont() end

            if FONT_SUB then imgui.PushFont(FONT_SUB) end
            DL:AddText(imgui.ImVec2(p.x + SC(20), p.y + SC(52)), CA(THEME.dim, a),
                u8(L'Учитываются только во время активной работы'))
            if FONT_SUB then imgui.PopFont() end

            local total = math.floor(X18.CRATES.trucker + X18.CRATES.collector + X18.CRATES.roadworker)
            local tt = u8(L'Всего: ' .. tostring(total))
            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            local tts = imgui.CalcTextSize(tt)
            DL:AddText(imgui.ImVec2(p.x + w - tts.x - SC(20), p.y + (cardH - tts.y) / 2),
                CA(THEME.accentBright, a), tt)
            if FONT_BIG then imgui.PopFont() end

            imgui.Dummy(imgui.ImVec2(w, cardH))
            imgui.Dummy(imgui.ImVec2(0, SC(12)))
        end

        -- Три отдельные карточки-счётчика
        local entries = {
            { key = 'trucker',    icon = 'trucker',   label = L'Ларец дальнобойщика', val = X18.CRATES.trucker },
            { key = 'collector',  icon = 'collector', label = L'Ларец инкассатора',   val = X18.CRATES.collector },
            { key = 'roadworker', icon = 'crate',     label = L'Кейс Frame',          val = X18.CRATES.roadworker },
        }
        for i, e in ipairs(entries) do
            local rowH = SC(64)
            local p = imgui.GetCursorScreenPos()
            local n = math.floor(e.val or 0)
            local icx, icy = p.x + SC(32), p.y + rowH / 2
            imgui.SetCursorScreenPos(imgui.ImVec2(icx - SC(18), icy - SC(18)))
            imgui.InvisibleButton('##hfj_crate_row_' .. e.key, imgui.ImVec2(SC(36), SC(36)))
            local rowHov = imgui.IsItemHovered()
            local hv = tileHover['crate_' .. e.key] or 0
            hv = hv + ((rowHov and 1 or 0) - hv) * 0.20
            tileHover['crate_' .. e.key] = hv

            local bg = LerpVec4(THEME.card, THEME.tileHover, hv * 0.45)
            DrawNeuBox(DL, p.x, p.y, p.x + w, p.y + rowH, SC(14), bg, a,
                imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z, (n > 0 and 0.35 or 0.10) * a))

            local icCol = n > 0 and THEME.accentBright or THEME.dim
            DL:AddCircleFilled(imgui.ImVec2(icx, icy), SC(18),
                C(imgui.ImVec4(icCol.x, icCol.y, icCol.z, (n > 0 and 0.16 or 0.07) * a)), 24)
            DrawVectorIcon(DL, e.icon, icx, icy, SC(18),
                imgui.ImVec4(icCol.x, icCol.y, icCol.z, a))

            if FONT_SUB then imgui.PushFont(FONT_SUB) end
            DL:AddText(imgui.ImVec2(p.x + SC(62), p.y + (rowH - imgui.CalcTextSize(u8(e.label)).y) / 2),
                CA(THEME.text, a), u8(e.label))
            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            local vt = u8('x ' .. tostring(n))
            local vts = imgui.CalcTextSize(vt)
            DL:AddText(imgui.ImVec2(p.x + w - vts.x - SC(20), p.y + (rowH - vts.y) / 2),
                CA(n > 0 and THEME.accentBright or THEME.dim, a), vt)
            if FONT_BIG then imgui.PopFont() end
            if FONT_SUB then imgui.PopFont() end

            imgui.SetCursorScreenPos(imgui.ImVec2(p.x, p.y + rowH))
            if i < #entries then imgui.Dummy(imgui.ImVec2(0, SC(8))) end
        end

        imgui.Dummy(imgui.ImVec2(0, SC(16)))
end

-- ============================================================
--  ВКЛАДКА 3: НАСТРОЙКИ (2 БЛОКА: ОБНОВЛЕНИЯ/ВЕРСИЯ + КОМАНДЫ/БЕЗОПАСНОСТЬ)
-- ============================================================
local function SettingsTabFrame()
    local a     = imgui.GetStyle().Alpha
    local avail = imgui.GetContentRegionAvail()
    local w     = math.max(SC(220), avail.x)

    -- 1) Одна цельная плашка: иконка, название, автор, версия, статус и кнопка на всю ширину
    do
        local cardH = SC(142)
        local p = imgui.GetCursorScreenPos()
        local DL = imgui.GetWindowDrawList()
        local updPulse = updateAvailable and (0.55 + 0.45 * math.sin(os.clock() * 3.5)) or 0.35

        local cardBg = updateAvailable
            and LerpVec4(THEME.card, imgui.ImVec4(0.08, 0.21, 0.19, 1.0), 0.35 + 0.25 * updPulse)
            or  THEME.card
        local borderCol = updateAvailable
            and LerpVec4(THEME.accent, THEME.emerald, updPulse)
            or  THEME.accent
        DrawNeuBox(DL, p.x, p.y, p.x + w, p.y + cardH, SC(16), cardBg, a,
            imgui.ImVec4(borderCol.x, borderCol.y, borderCol.z, updateAvailable and (0.55 + 0.35 * updPulse) or 0.35))
        DL:AddRectFilled(
            imgui.ImVec2(p.x + SC(18), p.y + SC(1)),
            imgui.ImVec2(p.x + w - SC(18), p.y + SC(4)),
            C(imgui.ImVec4(borderCol.x, borderCol.y, borderCol.z, (updateAvailable and 0.95 or 0.75) * a)), SC(2))

        -- Иконка слева, строго в верхней зоне плашки
        local icx, icy = p.x + SC(38), p.y + SC(34)
        DL:AddCircleFilled(imgui.ImVec2(icx, icy), SC(20),
            C(imgui.ImVec4(borderCol.x, borderCol.y, borderCol.z, 0.16 * a)), 24)
        DrawVectorIcon(DL, 'check', icx, icy, SC(20),
            imgui.ImVec4(borderCol.x, borderCol.y, borderCol.z, a))

        -- Название и автор — слева от иконки
        if FONT_BIG then imgui.PushFont(FONT_BIG) end
        DL:AddText(imgui.ImVec2(p.x + SC(70), p.y + SC(14)), CA(THEME.text, a), 'Help for Job (HfJ)')
        if FONT_BIG then imgui.PopFont() end

        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        DL:AddText(imgui.ImVec2(p.x + SC(70), p.y + SC(40)), CA(THEME.dim, a), u8(L'Автор: mugruk'))

        -- Бейдж версии — сверху справа, не перекрывает название
        local verBadge = updateAvailable
            and (u8(L'Доступно: ') .. u8(fmtVer(remoteVersion)))
            or  (u8(L'Версия: ') .. fmtVer(LOCAL_VERSION))
        local badgeAccent = updateAvailable and THEME.emerald or THEME.accentBright
        local vbs = imgui.CalcTextSize(verBadge)
        local vbW, vbH = vbs.x + SC(20), SC(26)
        local vbX, vbY = p.x + w - vbW - SC(18), p.y + SC(14)
        DL:AddRectFilled(imgui.ImVec2(vbX, vbY), imgui.ImVec2(vbX + vbW, vbY + vbH),
            C(imgui.ImVec4(badgeAccent.x, badgeAccent.y, badgeAccent.z, (updateAvailable and 0.24 or 0.16) * a)), SC(8))
        DL:AddRect(imgui.ImVec2(vbX, vbY), imgui.ImVec2(vbX + vbW, vbY + vbH),
            C(imgui.ImVec4(badgeAccent.x, badgeAccent.y, badgeAccent.z, (updateAvailable and 0.85 or 0.65) * a)), SC(8), 0, SC(1.2))
        DL:AddText(imgui.ImVec2(vbX + SC(10), vbY + (vbH - vbs.y) / 2), CA(badgeAccent, a), verBadge)

        -- Статус обновления отдельной строкой
        local statusTxt = updateAvailable
            and (u8(L'Установлена ') .. fmtVer(LOCAL_VERSION) .. u8(L'  |  Требуется обновление!'))
            or  (u8(L'Статус обновлений: ') .. u8(updaterStatus))
        local statusCol = updateAvailable and THEME.emerald or THEME.dim
        DL:AddText(imgui.ImVec2(p.x + SC(20), p.y + SC(70)), CA(statusCol, a), statusTxt)
        if FONT_SUB then imgui.PopFont() end

        DL:AddLine(imgui.ImVec2(p.x + SC(18), p.y + SC(90)),
            imgui.ImVec2(p.x + w - SC(18), p.y + SC(90)),
            C(imgui.ImVec4(1, 1, 1, 0.06 * a)), SC(1))

        -- Кнопка проверки / установки обновления — на всю ширину плашки
        local btnW, btnH = w - SC(36), SC(38)
        local bx = p.x + SC(18)
        local by = p.y + SC(96)
        imgui.SetCursorScreenPos(imgui.ImVec2(bx, by))
        imgui.InvisibleButton('##hfj_upd_btn', imgui.ImVec2(btnW, btnH))
        local clicked = imgui.IsItemClicked()
        local hovered = imgui.IsItemHovered()
        if clicked and not updateDownloading then
            if updateAvailable then doUpdate() else doCheck(false) end
        end

        local btnCol = updateAvailable
            and (hovered and THEME.emerald or LerpVec4(THEME.accent, THEME.emerald, 0.45))
            or  (hovered and THEME.tileHover or THEME.tile)
        local txtCol = updateAvailable and imgui.ImVec4(0.04, 0.08, 0.07, 1.0) or THEME.text
        DrawNeuBox(DL, bx, by, bx + btnW, by + btnH, SC(12), btnCol, a,
            updateAvailable and THEME.emerald or imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z, 0.28))

        local updText
        if updateDownloading then
            updText = u8(L'Проверка / загрузка...')
        elseif updateAvailable then
            updText = u8(L'Обновить сейчас до ') .. u8(fmtVer(remoteVersion))
        else
            updText = u8(L'Проверить обновления')
        end
        if FONT_BIG then imgui.PushFont(FONT_BIG) end
        local uts = imgui.CalcTextSize(updText)
        local spinOffset = updateDownloading and SC(16) or 0
        local textX = bx + (btnW - uts.x) / 2 + spinOffset
        if updateDownloading then
            DrawVectorIcon(DL, 'spinner', textX - SC(22), by + btnH / 2, SC(20),
                imgui.ImVec4(THEME.accentBright.x, THEME.accentBright.y, THEME.accentBright.z, a))
        end
        DL:AddText(imgui.ImVec2(textX, by + (btnH - uts.y) / 2), CA(txtCol, a), updText)
        if FONT_BIG then imgui.PopFont() end

        imgui.SetCursorScreenPos(imgui.ImVec2(p.x, p.y + cardH))
        imgui.Dummy(imgui.ImVec2(w, SC(14)))
    end

    -- 2) БЛОК 2: Учёт заработка по работам (NeomLog Packet 220, без PayDay и чаевых)
    do
        local cardH = SC(140)
        local p = imgui.GetCursorScreenPos()
        local DL = imgui.GetWindowDrawList()
        DrawNeuBox(DL, p.x, p.y, p.x + w, p.y + cardH, SC(16), THEME.card, a)

        if FONT_BIG then imgui.PushFont(FONT_BIG) end
        DL:AddText(imgui.ImVec2(p.x + SC(20), p.y + SC(14)), CA(THEME.accentBright, a), u8(L'Источник учёта ЗП'))
        if FONT_BIG then imgui.PopFont() end

        local logStatusTxt = not CFG.useLogTracker and u8(L'Режим: Только чат')
            or (NEOM.found
                and (u8(L'NeomLog: подключён  |  HUD: $') .. (NEOM.lastHudBalance and zpFormatMoney(NEOM.lastHudBalance) or '...'))
                or  u8(L'NeomLog: файл не найден (работает чат)'))
        local logStatusCol = (CFG.useLogTracker and NEOM.found) and THEME.emerald or THEME.dim
        DL:AddText(imgui.ImVec2(p.x + SC(20), p.y + SC(46)), CA(logStatusCol, a), logStatusTxt)

        -- Одна широкая кнопка переключения режима NeomLog
        local btnY = p.y + SC(80)
        local btnH = SC(44)
        local bx1  = p.x + SC(18)
        local bw   = w - SC(36)

        imgui.SetCursorScreenPos(imgui.ImVec2(bx1, btnY))
        imgui.InvisibleButton('##hfj_toggle_neomlog', imgui.ImVec2(bw, btnH))
        if imgui.IsItemClicked() then
            CFG.useLogTracker = not CFG.useLogTracker
            markDirty(); saveCfg()
            if CFG.useLogTracker then initNeomTailer() end
            notify(CFG.useLogTracker and L'Учёт через NeomLog включён' or L'Режим: только чат',
                CFG.useLogTracker and 0x00FF00 or 0xFFAA00)
        end
        local hovL = imgui.IsItemHovered()
        DrawNeuBox(DL, bx1, btnY, bx1 + bw, btnY + btnH, SC(12),
            hovL and THEME.tileHover or THEME.cardDark, a,
            CFG.useLogTracker and THEME.emerald or nil)
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        local l1 = CFG.useLogTracker
            and u8(L'NeomLog (Packet 220): ВКЛ  |  PayDay и чаевые отключены')
            or  u8(L'NeomLog (Packet 220): ВЫКЛ (только чат)')
        local s1 = imgui.CalcTextSize(l1)
        DL:AddText(imgui.ImVec2(bx1 + (bw - s1.x) / 2, btnY + (btnH - s1.y) / 2),
            CA(CFG.useLogTracker and THEME.emerald or THEME.dim, a), l1)
        if FONT_SUB then imgui.PopFont() end

        imgui.SetCursorScreenPos(imgui.ImVec2(p.x, p.y + cardH))
        imgui.Dummy(imgui.ImVec2(w, SC(14)))
    end

    -- 3) БЛОК 3: Инструкция по работе, команды и безопасность (увеличенный шрифт)
    do
        local cmds = {
            { '/hfj',       L'открыть / закрыть меню' },
            { '/zarabotok', L'сводка заработка в диалоге' },
            { '/resetstat', L'сброс всей статистики' },
            { '/checkupd',  L'проверить обновления' },
            { '/update',    L'скачать обновление' },
            { '/updinfo',   L'диагностика апдейтера и лога' },
            { '/takecargo', L'взять заказ (клавиша 2)' },
            { '/nearorder', L'фильтр дистанции: ВКЛ/ВЫКЛ' },
            { '/neardist',  L'дистанция: "1000 3000" или "3000"' },
            { '/autofill',  L'автозаправка: ВКЛ/ВЫКЛ или порог N%' },
        }
        local rowH   = SC(32)
        local infoH  = SC(100)
        local topPad = SC(54)
        local cardH  = topPad + infoH + SC(16) + #cmds * rowH + SC(16)
        local p = imgui.GetCursorScreenPos()
        local DL = imgui.GetWindowDrawList()
        DrawNeuBox(DL, p.x, p.y, p.x + w, p.y + cardH, SC(16), THEME.card, a)

        -- Заголовок второго блока крупным шрифтом
        local titleTxt = u8(L'Команды и безопасность')
        if FONT_BIG then imgui.PushFont(FONT_BIG) end
        local titleSz = imgui.CalcTextSize(titleTxt)
        DL:AddText(imgui.ImVec2(p.x + SC(20), p.y + SC(16)), CA(THEME.accentBright, a), titleTxt)
        if FONT_BIG then imgui.PopFont() end

        -- Пасхалка: 5 кликов по заголовку за 4 секунды
        imgui.SetCursorScreenPos(imgui.ImVec2(p.x + SC(14), p.y + SC(8)))
        imgui.InvisibleButton('##hfj_secret_title', imgui.ImVec2(titleSz.x + SC(16), titleSz.y + SC(20)))
        if imgui.IsItemClicked() then
            local nowSecret = os.clock()
            if (nowSecret - X18.UI.secretAt) > 4.0 then X18.UI.secretClicks = 0 end
            X18.UI.secretAt = nowSecret
            X18.UI.secretClicks = X18.UI.secretClicks + 1
            if X18.UI.secretClicks >= 5 then
                X18.UI.secretClicks = 0
                X18.UI.baronessUntil = nowSecret + 5.0
                logAct('Easter egg: Baroness watch activated')
            end
        end

        -- Памятка по безопасности и задержкам (основной читаемый шрифт 19px)
        local ix1, iy1, ix2, iy2 = p.x + SC(16), p.y + topPad, p.x + w - SC(16), p.y + topPad + infoH
        DL:AddRectFilled(imgui.ImVec2(ix1, iy1), imgui.ImVec2(ix2, iy2), CA(THEME.cardDark, a), SC(12))
        DL:AddRect(imgui.ImVec2(ix1, iy1), imgui.ImVec2(ix2, iy2),
            C(imgui.ImVec4(1, 1, 1, 0.05 * a)), SC(12), 0, SC(1))

        DL:AddCircleFilled(imgui.ImVec2(ix1 + SC(16), iy1 + SC(21)), SC(4), CA(THEME.emerald, a), 14)
        DL:AddText(imgui.ImVec2(ix1 + SC(28), iy1 + SC(10)), CA(THEME.text, a),
            u8(L'Телефон и оплата (:CASH:) защищены'))

        local modeLine = CFG.turboCatch
            and u8(L'Режим: Турбо (0 мс)  |  Обычный: живые задержки 30-70 мс')
            or  u8(L'Режим: Живые задержки (30-60 / 35-70 мс)  |  Турбо: 0 мс')
        DL:AddCircleFilled(imgui.ImVec2(ix1 + SC(16), iy1 + SC(50)), SC(4),
            CA(CFG.turboCatch and THEME.warn or THEME.accentBright, a), 14)
        DL:AddText(imgui.ImVec2(ix1 + SC(28), iy1 + SC(39)),
            CA(CFG.turboCatch and THEME.warn or THEME.dim, a), modeLine)

        -- Список команд крупным читаемым шрифтом (19px)
        local listTop = iy2 + SC(16)
        for idx, cm in ipairs(cmds) do
            local ry = listTop + (idx - 1) * rowH
            if idx % 2 == 1 then
                DL:AddRectFilled(
                    imgui.ImVec2(p.x + SC(14), ry - SC(3)),
                    imgui.ImVec2(p.x + w - SC(14), ry + rowH - SC(5)),
                    C(imgui.ImVec4(1, 1, 1, 0.025 * a)), SC(8))
            end
            DL:AddText(imgui.ImVec2(p.x + SC(22), ry), CA(THEME.accentBright, a), cm[1])
            DL:AddText(imgui.ImVec2(p.x + SC(148), ry), CA(THEME.text, 0.88 * a), u8(cm[2]))
        end

        imgui.Dummy(imgui.ImVec2(w, cardH))
    end

    imgui.Dummy(imgui.ImVec2(0, SC(12)))
end

-- ============================================================
--  ОКНО: HFJ AUTOMOTIVE DASHBOARD (HEADER + CONTENT + BOTTOM BAR)
-- ============================================================
local TABS = {
    { id = 1, name = u8(L'Главная'),    header = u8(L'Панель управления'), icon = 'home',     frame = HomeTabFrame     },
    { id = 2, name = u8(L'Статистика'), header = u8(L'Статистика'),        icon = 'stats',    frame = StatsTabFrame    },
    { id = 3, name = u8(L'Ларцы'),      header = u8(L'Ларцы и кейсы'),      icon = 'crate',    frame = CratesTabFrame  },
    { id = 4, name = u8(L'Настройки'),  header = u8(L'Настройки'),         icon = 'settings', frame = SettingsTabFrame },
}

local dragActive = false
local dragOffset = imgui.ImVec2(0, 0)

local function DashboardWindow(var)
    local sw, sh = getScreenResolution()
    if not sw or sw <= 0 then sw, sh = 1280, 720 end

    if not winPosInit then
        imgui.SetNextWindowPos(imgui.ImVec2(sw / 2, sh / 2), imgui.Cond.FirstUseEver, imgui.ImVec2(0.5, 0.5))
        winPosInit = true
    end

    local edge = math.max(SC(10), math.min(SC(32), sw * 0.025))
    local defW = math.min(SC(840), sw - edge * 2)
    local defH = math.min(SC(1031), sh - edge * 2)

    imgui.SetNextWindowSize(imgui.ImVec2(defW, defH), imgui.Cond.Always)
    imgui.SetNextWindowSizeConstraints(
        imgui.ImVec2(defW, defH),
        imgui.ImVec2(defW, defH))

    imgui.PushStyleVarFloat(imgui.StyleVar.Alpha, math.max(0.01, windowAlpha))

    local visible = imgui.Begin('##HfJDashboard', nil,
        imgui.WindowFlags.NoTitleBar + imgui.WindowFlags.NoBackground
        + imgui.WindowFlags.NoMove + imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoCollapse
        + imgui.WindowFlags.NoResize)

    if visible then
        local pos, wsize = imgui.GetWindowPos(), imgui.GetWindowSize()
        local DL = imgui.GetWindowDrawList()
        local R  = SC(18)
        local a  = windowAlpha
        local headerH = SC(62)
        local bottomH = SC(68)

        -- Мягкая неоморфная тень и плотный матовый графитовый фон (никакого стекла!)
        DL:AddRectFilled(
            imgui.ImVec2(pos.x + SC(5), pos.y + SC(7)),
            imgui.ImVec2(pos.x + wsize.x + SC(7), pos.y + wsize.y + SC(10)),
            CA(THEME.shadowDark, 0.80 * a), R + SC(4))
        DL:AddRectFilled(pos, imgui.ImVec2(pos.x + wsize.x, pos.y + wsize.y),
            CA(THEME.bg, a), R)
        DL:AddRect(pos, imgui.ImVec2(pos.x + wsize.x, pos.y + wsize.y),
            C(imgui.ImVec4(1, 1, 1, 0.06 * a)), R, 0, SC(1.5))

        -- Верхняя шапка (Header)
        DL:AddRectFilled(pos, imgui.ImVec2(pos.x + wsize.x, pos.y + headerH),
            CA(THEME.barBg, a), R, 3)
        DL:AddLine(
            imgui.ImVec2(pos.x + SC(16), pos.y + headerH),
            imgui.ImVec2(pos.x + wsize.x - SC(16), pos.y + headerH),
            C(imgui.ImVec4(1, 1, 1, 0.06 * a)), SC(1))

        -- Перетаскивание окна за шапку
        imgui.SetCursorPos(imgui.ImVec2(SC(164), 0))
        imgui.InvisibleButton('##hfj_window_drag',
            imgui.ImVec2(math.max(SC(40), wsize.x - SC(340)), headerH))
        if imgui.IsItemHovered() and imgui.IsMouseClicked(0) then
            local mp = imgui.GetMousePos()
            dragOffset = imgui.ImVec2(mp.x - pos.x, mp.y - pos.y)
            dragActive = true
        end
        if dragActive then
            if imgui.IsMouseDown(0) then
                local mp = imgui.GetMousePos()
                imgui.SetWindowPosVec2(imgui.ImVec2(mp.x - dragOffset.x, mp.y - dragOffset.y))
            else
                dragActive = false
            end
        end

        -- Слева: Логотип HfJ (градиентная эмблема)
        DrawHeaderLogo(DL, pos.x + SC(16), pos.y + (headerH - SC(40)) / 2, a)

        -- По центру: Название вкладки
        local curTab = TABS[activeTab] or TABS[1]
        if FONT_BIG then imgui.PushFont(FONT_BIG) end
        local hts = imgui.CalcTextSize(curTab.header)
        DL:AddText(
            imgui.ImVec2(pos.x + (wsize.x - hts.x) / 2, pos.y + (headerH - hts.y) / 2),
            CA(THEME.text, a), curTab.header)
        if FONT_BIG then imgui.PopFont() end

        -- Справа: Пульсирующий индикатор состояния сети/заказа + кнопка закрытия
        do
            local closeSz = SC(30)
            local closeX  = pos.x + wsize.x - closeSz - SC(14)
            local closeY  = pos.y + (headerH - closeSz) / 2

            imgui.SetCursorScreenPos(imgui.ImVec2(closeX, closeY))
            imgui.InvisibleButton('##CLOSEBUTTON', imgui.ImVec2(closeSz, closeSz))
            if imgui.IsItemClicked() then var[0] = false end
            local hovClose = imgui.IsItemHovered()

            local ccx, ccy = closeX + closeSz / 2, closeY + closeSz / 2
            local cbg = hovClose and THEME.danger or THEME.card
            DL:AddCircleFilled(imgui.ImVec2(ccx, ccy), closeSz / 2, CA(cbg, a), 24)
            DL:AddCircle(imgui.ImVec2(ccx, ccy), closeSz / 2,
                C(imgui.ImVec4(1, 1, 1, (hovClose and 0.35 or 0.08) * a)), 24, SC(1))
            local d = SC(5)
            local xu32 = hovClose and C(imgui.ImVec4(1, 1, 1, a)) or CA(THEME.dim, a)
            DL:AddLine(imgui.ImVec2(ccx - d, ccy - d), imgui.ImVec2(ccx + d, ccy + d), xu32, SC(1.8))
            DL:AddLine(imgui.ImVec2(ccx - d, ccy + d), imgui.ImVec2(ccx + d, ccy - d), xu32, SC(1.8))

            -- Индикатор статуса (синхронизирован по цветам с кнопкой автоловли заказов)
            local wave = 0.5 + 0.5 * math.sin(os.clock() * 2.3)
            local isActive = CFG.catchEnabled or hasActiveOrder
            local pulse = isActive and (0.45 + 0.55 * math.sin(os.clock() * 3.6)) or 0.75
            local dotCol = isActive
                and LerpVec4(THEME.emerald, THEME.accentBright, wave * 0.4)
                or  THEME.dim
            local chipBg = isActive
                and LerpVec4(imgui.ImVec4(0.07, 0.24, 0.17, 1.0), imgui.ImVec4(0.09, 0.30, 0.21, 1.0), wave)
                or  THEME.card
            local stTxt = hasActiveOrder and u8(L'В заказе')
                or (CFG.catchEnabled and u8(L'Активна') or u8(L'Выкл'))

            if FONT_SUB then imgui.PushFont(FONT_SUB) end
            local sts = imgui.CalcTextSize(stTxt)
            local pillW = sts.x + SC(32)
            local pillH = SC(28)
            local px = closeX - pillW - SC(10)
            local py = pos.y + (headerH - pillH) / 2


            DL:AddRectFilled(imgui.ImVec2(px, py), imgui.ImVec2(px + pillW, py + pillH),
                CA(chipBg, a), pillH / 2)
            DL:AddRect(imgui.ImVec2(px, py), imgui.ImVec2(px + pillW, py + pillH),
                C(imgui.ImVec4(dotCol.x, dotCol.y, dotCol.z, (isActive and 0.65 or 0.28) * a)), pillH / 2, 0, SC(1.2))
            if isActive then
                DL:AddCircleFilled(imgui.ImVec2(px + SC(13), py + pillH / 2), SC(7),
                    C(imgui.ImVec4(dotCol.x, dotCol.y, dotCol.z, 0.24 * pulse * a)), 16)
            end
            DL:AddCircleFilled(imgui.ImVec2(px + SC(13), py + pillH / 2), SC(4),
                C(imgui.ImVec4(dotCol.x, dotCol.y, dotCol.z, pulse * a)), 16)
            DL:AddText(imgui.ImVec2(px + SC(24), py + (pillH - sts.y) / 2),
                CA(isActive and THEME.text or THEME.dim, a), stTxt)
            if FONT_SUB then imgui.PopFont() end
        end

        -- Центральный экран (Контент)
        local padX = SC(14)
        local padY = SC(12)
        local contentW = math.max(SC(120), wsize.x - padX * 2)
        local contentH = math.max(SC(120), wsize.y - headerH - bottomH - padY * 2)

        imgui.SetCursorPos(imgui.ImVec2(padX, headerH + padY))
        imgui.PushStyleVarFloat(imgui.StyleVar.Alpha, math.max(0.01, windowAlpha * tabFade))
        imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, imgui.ImVec2(SC(4), SC(4)))
        imgui.PushStyleColor(imgui.Col.ChildBg, imgui.ImVec4(0, 0, 0, 0))
        -- На главной прокрутка не нужна: убираем ползунок и реакцию на колесо мыши
        local contentFlags = 0
        if activeTab == 1 then
            contentFlags = imgui.WindowFlags.NoScrollbar + (imgui.WindowFlags.NoScrollWithMouse or 0)
        end
        if imgui.BeginChild('##hfj_dash_content', imgui.ImVec2(contentW, contentH), false, contentFlags) then
            if tabSlide > 0 then imgui.SetCursorPosX(imgui.GetCursorPosX() + tabSlide) end
            curTab.frame()
        end
        imgui.EndChild()
        imgui.PopStyleColor()
        imgui.PopStyleVar(2)

        -- Нижняя панель (Bottom Navigation)
        imgui.SetCursorPos(imgui.ImVec2(0, wsize.y - bottomH))
        local bp = imgui.GetCursorScreenPos()

        DL:AddRectFilled(bp, imgui.ImVec2(bp.x + wsize.x, bp.y + bottomH),
            CA(THEME.barBg, a), R, 12)
        DL:AddLine(
            imgui.ImVec2(bp.x + SC(16), bp.y),
            imgui.ImVec2(bp.x + wsize.x - SC(16), bp.y),
            C(imgui.ImVec4(1, 1, 1, 0.06 * a)), SC(1))

        local navCount = #TABS
        local itemW = (wsize.x - SC(32)) / navCount
        for idx, tab in ipairs(TABS) do
            local isSel = (activeTab == idx)
            local target = isSel and 1.0 or 0.0
            navAnim[idx] = (navAnim[idx] or 0) + (target - (navAnim[idx] or 0)) * 0.24
            local na = navAnim[idx]

            local ix = bp.x + SC(16) + (idx - 1) * itemW
            local iy = bp.y + SC(6)
            local ih = bottomH - SC(12)

            imgui.SetCursorScreenPos(imgui.ImVec2(ix, iy))
            imgui.InvisibleButton('##hfj_nav_' .. idx, imgui.ImVec2(itemW, ih))
            if imgui.IsItemClicked() then activeTab = idx end
            local hov = imgui.IsItemHovered()

            if na > 0.02 or hov then
                local pillCol = LerpVec4(
                    imgui.ImVec4(THEME.card.x, THEME.card.y, THEME.card.z, hov and 0.65 or 0),
                    imgui.ImVec4(0.11, 0.21, 0.21, 1.0), na)
                DL:AddRectFilled(
                    imgui.ImVec2(ix + SC(8), iy + SC(2)),
                    imgui.ImVec2(ix + itemW - SC(8), iy + ih - SC(2)),
                    CA(pillCol, a), SC(14))
                if na > 0.05 then
                    DL:AddRectFilled(
                        imgui.ImVec2(ix + itemW * 0.30, iy + ih - SC(3)),
                        imgui.ImVec2(ix + itemW * 0.70, iy + ih),
                        CA(THEME.accent, na * a), SC(2))
                end
            end

            local col = LerpVec4(THEME.dim, THEME.accentBright, na)
            local iconScale = 1.0 + 0.16 * na
            local icx = ix + itemW / 2
            local icy = iy + SC(19) - SC(1.5) * na
            DrawVectorIcon(DL, tab.icon, icx, icy, SC(20) * iconScale,
                imgui.ImVec4(col.x, col.y, col.z, a))

            -- Точка-бейдж на вкладке «Настройки», если доступно обновление
            if tab.icon == 'settings' and updateAvailable then
                local bpulse = 0.55 + 0.45 * math.sin(os.clock() * 4.5)
                local dx, dy = icx + SC(14), icy - SC(9)
                DL:AddCircleFilled(imgui.ImVec2(dx, dy), SC(6.5),
                    C(imgui.ImVec4(THEME.emerald.x, THEME.emerald.y, THEME.emerald.z, 0.25 * bpulse * a)), 14)
                DL:AddCircleFilled(imgui.ImVec2(dx, dy), SC(4),
                    CA(THEME.emerald, a), 14)
            end

            if FONT_SUB then imgui.PushFont(FONT_SUB) end
            local nts = imgui.CalcTextSize(tab.name)
            DL:AddText(imgui.ImVec2(ix + (itemW - nts.x) / 2, iy + ih - nts.y - SC(5)),
                CA(col, a), tab.name)
            if FONT_SUB then imgui.PopFont() end
        end

        -- Индикатор ресайза в правом нижнем углу
        do
            local rc = C(imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z, 0.45 * a))
            for i = 1, 2 do
                DL:AddLine(
                    imgui.ImVec2(pos.x + wsize.x - SC(5), pos.y + wsize.y - SC(5) - i * SC(5)),
                    imgui.ImVec2(pos.x + wsize.x - SC(5) - i * SC(5), pos.y + wsize.y - SC(5)),
                    rc, SC(1.5))
            end
        end
    end
    imgui.End()
    imgui.PopStyleVar()
end

-- ============================================================
--  ШРИФТЫ И СТИЛЬ
-- ============================================================
imgui.OnInitialize(function()
    local imio = imgui.GetIO()
    pcall(function() imio.Fonts:Clear() end)
    local cyr_ranges = imio.Fonts:GetGlyphRangesCyrillic()

    -- Масштаб интерфейса под разрешение экрана телефона
    local sw, sh = 1280, 720
    pcall(function()
        local w, h = getScreenResolution()
        if w and w > 0 then sw = w end
        if h and h > 0 then sh = h end
    end)
    UI_SCALE = math.max(1.0, math.min(2.0, math.min(sw / 1280, sh / 720)))

    local regular_paths = {
        'C:/Windows/Fonts/segoeui.ttf',
        'C:/Windows/Fonts/arial.ttf',
        'C:/Windows/Fonts/tahoma.ttf',
        '/system/fonts/Roboto-Regular.ttf',
        '/system/fonts/RobotoCondensed-Regular.ttf',
        '/system/fonts/NotoSans-Regular.ttf',
        '/system/fonts/DroidSans.ttf',
    }
    local bold_paths = {
        'C:/Windows/Fonts/segoeuib.ttf',
        'C:/Windows/Fonts/arialbd.ttf',
        'C:/Windows/Fonts/tahomabd.ttf',
        '/system/fonts/Roboto-Bold.ttf',
        '/system/fonts/DroidSans-Bold.ttf',
        '/system/fonts/NotoSans-Bold.ttf',
        '/system/fonts/Roboto-Black.ttf',
    }

    local function loadFont(paths, size)
        for _, path in ipairs(paths) do
            local fh = io.open(path, 'r')
            if fh then
                fh:close()
                local ok, font = pcall(function()
                    return imio.Fonts:AddFontFromFileTTF(path, size, nil, cyr_ranges)
                end)
                if ok and font then return font end
            end
        end
        return nil
    end

    local def = loadFont(regular_paths, SC(19))
    if not def then
        local ok, font = pcall(function() return imio.Fonts:AddFontDefault() end)
        if ok and font then def = font end
    end
    if def then imio.FontDefault = def end

    FONT_SUB  = loadFont(regular_paths, SC(15)) or def
    FONT_BIG  = loadFont(bold_paths, SC(22)) or def
    FONT_HERO = loadFont(bold_paths, SC(36)) or FONT_BIG

    local style = imgui.GetStyle()
    style.WindowPadding     = imgui.ImVec2(0, 0)
    style.WindowRounding    = SC(16)
    style.ChildRounding     = SC(16)
    style.FrameRounding     = SC(14)
    style.PopupRounding     = SC(14)
    style.ScrollbarRounding = SC(14)
    style.GrabRounding      = SC(12)
    style.GrabMinSize       = SC(34)
    style.ItemSpacing       = imgui.ImVec2(SC(10), SC(10))
    style.ItemInnerSpacing  = imgui.ImVec2(SC(8), SC(8))
    style.FramePadding      = imgui.ImVec2(SC(10), SC(8))
    style.ScrollbarSize     = SC(24)
    style.WindowBorderSize  = 0

    local col = style.Colors
    col[imgui.Col.WindowBg]         = THEME.bg
    col[imgui.Col.Border]           = imgui.ImVec4(0, 0, 0, 0)
    col[imgui.Col.Text]             = THEME.text
    col[imgui.Col.TextDisabled]     = THEME.dim
    col[imgui.Col.FrameBg]          = THEME.cardDark
    col[imgui.Col.FrameBgHovered]   = THEME.tile
    col[imgui.Col.FrameBgActive]    = THEME.tileHover
    col[imgui.Col.Button]           = THEME.tile
    col[imgui.Col.ButtonHovered]    = THEME.tileHover
    col[imgui.Col.ButtonActive]     = THEME.accentDark
    col[imgui.Col.Header]           = THEME.tile
    col[imgui.Col.HeaderHovered]    = THEME.tileHover
    col[imgui.Col.HeaderActive]     = THEME.accentDark
    col[imgui.Col.SliderGrab]       = THEME.accent
    col[imgui.Col.SliderGrabActive] = THEME.accentBright
    col[imgui.Col.CheckMark]        = THEME.accent
    col[imgui.Col.ScrollbarBg]      = imgui.ImVec4(0.075, 0.084, 0.102, 1.0)
    col[imgui.Col.ScrollbarGrab]    = imgui.ImVec4(0.28, 0.34, 0.42, 1.0)
    col[imgui.Col.ScrollbarGrabHovered] = THEME.accentDark
    col[imgui.Col.ScrollbarGrabActive]  = THEME.accent
end)

-- ============================================================
--  РЕНДЕР ОКНА
-- ============================================================
imgui.OnFrame(
    function() return (window[0] or windowAlpha > 0.005) and isSampAvailable() and not isPauseMenuActive() end,
    function(this)
        this.ShowCursor = (window[0] or windowAlpha > 0.35)
        local target = window[0] and 1.0 or 0.0
        windowAlpha = windowAlpha + (target - windowAlpha) * 0.30
        if math.abs(target - windowAlpha) < 0.01 then windowAlpha = target end

        if windowAlpha <= 0.005 and not window[0] then
            windowAlpha = 0
            return
        end

        if activeTab ~= lastSelectedTab then
            tabFade = 0; tabSlide = SC(40); lastSelectedTab = activeTab
        end
        if tabFade < 1 then tabFade = math.min(1, tabFade + 0.09) end
        if tabSlide > 0 then
            tabSlide = tabSlide - SC(5)
            if tabSlide < 0 then tabSlide = 0 end
        end

        DashboardWindow(window)
    end
)

-- ============================================================
--  ОКНО ДИСТАНЦИИ БЛИЖАЙШЕГО ЗАКАЗА (ШЕСТЕРЁНКА НА ГЛАВНОЙ)
-- ============================================================
imgui.OnFrame(
    function() return (X18.UI.distanceOpen or X18.UI.distAlpha > 0.005) and isSampAvailable() and not isPauseMenuActive() end,
    function(this)
        this.ShowCursor = true
        -- Плавное появление/скрытие окна (как в рабочем тестовом варианте)
        local target = X18.UI.distanceOpen and 1.0 or 0.0
        X18.UI.distAlpha = X18.UI.distAlpha + (target - X18.UI.distAlpha) * 0.28
        if math.abs(target - X18.UI.distAlpha) < 0.01 then X18.UI.distAlpha = target end
        if X18.UI.distAlpha <= 0.005 and not X18.UI.distanceOpen then
            X18.UI.distAlpha = 0
            return
        end

        local sw, sh = getScreenResolution()
        if not sw or sw <= 0 then sw, sh = 1280, 720 end
        local mw = math.min(SC(430), sw - SC(28))
        local mh = SC(352)
        local a = X18.UI.distAlpha

        imgui.SetNextWindowPos(imgui.ImVec2(sw / 2, sh / 2), imgui.Cond.Always, imgui.ImVec2(0.5, 0.5))
        imgui.SetNextWindowSize(imgui.ImVec2(mw, mh), imgui.Cond.Always)
        imgui.PushStyleVarFloat(imgui.StyleVar.Alpha, math.max(0.01, a))
        -- Явно убираем дефолтный фон окна, иначе он может проступить белым
        imgui.PushStyleColor(imgui.Col.WindowBg, imgui.ImVec4(0, 0, 0, 0))

        imgui.Begin('##HfJDistanceModal', nil,
            imgui.WindowFlags.NoTitleBar + imgui.WindowFlags.NoBackground
            + imgui.WindowFlags.NoMove + imgui.WindowFlags.NoResize
            + imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoCollapse)

        -- Контент рисуется всегда: от результата Begin не зависит
        local pos = imgui.GetWindowPos()
            local DL  = imgui.GetWindowDrawList()
            local R   = SC(18)

            DL:AddRectFilled(
                imgui.ImVec2(pos.x + SC(5), pos.y + SC(7)),
                imgui.ImVec2(pos.x + mw + SC(7), pos.y + mh + SC(10)),
                CA(THEME.shadowDark, 0.85 * a), R + SC(4))
            DL:AddRectFilled(pos, imgui.ImVec2(pos.x + mw, pos.y + mh), CA(THEME.bg, a), R)
            DL:AddRect(pos, imgui.ImVec2(pos.x + mw, pos.y + mh),
                C(imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z, 0.55 * a)), R, 0, SC(1.5))
            DL:AddRectFilled(
                imgui.ImVec2(pos.x + SC(20), pos.y + SC(1)),
                imgui.ImVec2(pos.x + mw - SC(20), pos.y + SC(4)), CA(THEME.emerald, a), SC(2))

            local x0 = pos.x + SC(24)
            local top = pos.y + SC(22)
            local innerW = mw - SC(48)

            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            DL:AddText(imgui.ImVec2(x0, top), CA(THEME.text, a), u8(L'Дистанция заказа'))
            if FONT_BIG then imgui.PopFont() end

            if FONT_SUB then imgui.PushFont(FONT_SUB) end

            -- «← Назад» закрывает окно без применения
            local backW, backH = SC(84), SC(30)
            local backX = pos.x + mw - backW - SC(20)
            local backY = top + SC(2)
            imgui.SetCursorScreenPos(imgui.ImVec2(backX, backY))
            imgui.InvisibleButton('##hfj_dist_back', imgui.ImVec2(backW, backH))
            if imgui.IsItemClicked() then X18.UI.distanceOpen = false end
            local backHov = imgui.IsItemHovered()
            local backBg = backHov and imgui.ImVec4(0.22, 0.24, 0.27, 1.0) or imgui.ImVec4(0.16, 0.18, 0.21, 1.0)
            DrawNeuBox(DL, backX, backY, backX + backW, backY + backH, SC(9), backBg, a,
                imgui.ImVec4(1, 1, 1, (backHov and 0.22 or 0.08) * a))
            local backTxt = u8(L'← Назад')
            local bks = imgui.CalcTextSize(backTxt)
            DL:AddText(imgui.ImVec2(backX + (backW - bks.x) / 2, backY + (backH - bks.y) / 2),
                CA(THEME.text, a), backTxt)

            -- Тумблера здесь нет: выбранный диапазон САМ включает фильтр.
            -- «Любое расстояние» (0-0) — ловля как обычно, остальное — только по дистанции.
            local presetY = top + SC(48)
            local presets = {
                { u8(L'≤500 м'),           0, 500, 1.0 },
                { u8(L'≤1.5 км'),          0, 1500, 1.0 },
                { u8(L'≤3 км'),            0, 3000, 1.0 },
                { u8(L'Любое расстояние'), 0, 0, 2.0 },
            }
            local presetGap = SC(8)
            local weightSum = 0
            for _, pr in ipairs(presets) do weightSum = weightSum + pr[4] end
            local presetUnit = (innerW - presetGap * (#presets - 1)) / weightSum
            local presetX = x0
            for i, pr in ipairs(presets) do
                local bw = presetUnit * pr[4]
                imgui.SetCursorScreenPos(imgui.ImVec2(presetX, presetY))
                imgui.InvisibleButton('##hfj_dist_preset_' .. i, imgui.ImVec2(bw, SC(32)))
                local pHov = imgui.IsItemHovered()
                if imgui.IsItemClicked() then
                    X18.NEAR.minBuf[0], X18.NEAR.maxBuf[0] = pr[2], pr[3]
                end
                local active = X18.NEAR.minBuf[0] == pr[2] and X18.NEAR.maxBuf[0] == pr[3]
                local pBg = active and imgui.ImVec4(0.10, 0.32, 0.23, 1.0)
                    or (pHov and imgui.ImVec4(0.22, 0.24, 0.27, 1.0) or imgui.ImVec4(0.16, 0.18, 0.21, 1.0))
                DrawNeuBox(DL, presetX, presetY, presetX + bw, presetY + SC(32), SC(9), pBg, a,
                    imgui.ImVec4(active and THEME.emerald.x or 1,
                        active and THEME.emerald.y or 1,
                        active and THEME.emerald.z or 1, (active and 0.65 or 0.08) * a))
                local ps = imgui.CalcTextSize(pr[1])
                DL:AddText(imgui.ImVec2(presetX + (bw - ps.x) / 2, presetY + (SC(32) - ps.y) / 2),
                    CA(active and THEME.text or THEME.dim, a), pr[1])
                presetX = presetX + bw + presetGap
            end

            -- Точные значения «От» и «До» с кнопками −/+
            local fieldY = presetY + SC(48)
            local function DrawDistField(label, buf, fx, fw)
                DL:AddText(imgui.ImVec2(fx, fieldY + SC(6)), CA(THEME.text, a), u8(label))
                local boxX = fx + SC(56)
                local boxW = fw - SC(56)
                DrawNeuBox(DL, boxX, fieldY, boxX + boxW, fieldY + SC(36), SC(9),
                    imgui.ImVec4(0.13, 0.15, 0.18, 1.0), a, imgui.ImVec4(1, 1, 1, 0.10 * a))
                local val = u8(tostring(math.floor(buf[0] or 0)) .. L' м')
                local vs = imgui.CalcTextSize(val)
                DL:AddText(imgui.ImVec2(boxX + (boxW - vs.x) / 2, fieldY + (SC(36) - vs.y) / 2),
                    CA(THEME.text, a), val)
                local btnSz = SC(30)
                local minusX = boxX + SC(4)
                local plusX = boxX + boxW - btnSz - SC(4)
                local btnY = fieldY + (SC(36) - btnSz) / 2
                imgui.SetCursorScreenPos(imgui.ImVec2(minusX, btnY))
                imgui.InvisibleButton('##hfj_dist_minus_' .. label, imgui.ImVec2(btnSz, btnSz))
                if imgui.IsItemClicked() then buf[0] = math.max(0, math.floor(buf[0] or 0) - 100) end
                imgui.SetCursorScreenPos(imgui.ImVec2(plusX, btnY))
                imgui.InvisibleButton('##hfj_dist_plus_' .. label, imgui.ImVec2(btnSz, btnSz))
                if imgui.IsItemClicked() then buf[0] = math.min(50000, math.floor(buf[0] or 0) + 100) end
                local minusTxt, plusTxt = '-', '+'
                local ms, psz = imgui.CalcTextSize(minusTxt), imgui.CalcTextSize(plusTxt)
                DL:AddText(imgui.ImVec2(minusX + (btnSz - ms.x) / 2, btnY + (btnSz - ms.y) / 2),
                    CA(THEME.dim, a), minusTxt)
                DL:AddText(imgui.ImVec2(plusX + (btnSz - psz.x) / 2, btnY + (btnSz - psz.y) / 2),
                    CA(THEME.dim, a), plusTxt)
            end
            local halfW = (innerW - SC(12)) / 2
            DrawDistField('От', X18.NEAR.minBuf, x0, halfW)
            DrawDistField('До', X18.NEAR.maxBuf, x0 + halfW + SC(12), halfW)

            -- Предпросмотр выбранного диапазона
            local previewY = fieldY + SC(48)
            local previewH = SC(38)
            DrawNeuBox(DL, x0, previewY, x0 + innerW, previewY + previewH, SC(10),
                imgui.ImVec4(0.12, 0.16, 0.15, 1.0), a,
                imgui.ImVec4(THEME.emerald.x, THEME.emerald.y, THEME.emerald.z, 0.32 * a))
            local minD = math.floor(X18.NEAR.minBuf[0] or 0)
            local maxD = math.floor(X18.NEAR.maxBuf[0] or 0)
            local pv
            if minD == 0 and maxD == 0 then
                pv = u8(L'Выбрано: без лимита дистанции')
            elseif minD > 0 and maxD > 0 then
                pv = u8(string.format(L'Выбрано: %d - %d м', minD, maxD))
            elseif minD > 0 then
                pv = u8(string.format(L'Выбрано: от %d м', minD))
            else
                pv = u8(string.format(L'Выбрано: до %d м', maxD))
            end
            local pvs = imgui.CalcTextSize(pv)
            DL:AddText(imgui.ImVec2(x0 + (innerW - pvs.x) / 2, previewY + (previewH - pvs.y) / 2),
                CA(THEME.emerald, a), pv)

            -- Понятное состояние: либо фильтр по диапазону, либо обычная ловля
            local rangeOn = X18.f.filterRangeActive()
            local hint = rangeOn
                and u8(L'Фильтр ВКЛ — берём только в этом диапазоне')
                or  u8(L'Без диапазона — берём как обычно')
            local hs = imgui.CalcTextSize(hint)
            DL:AddText(imgui.ImVec2(x0 + math.max(0, (innerW - hs.x) / 2), previewY + previewH + SC(6)),
                CA(rangeOn and THEME.emerald or THEME.dim, a), hint)
            local hint2 = u8(L'Работает только с включённой «Автоловлей заказов»')
            local h2s = imgui.CalcTextSize(hint2)
            DL:AddText(imgui.ImVec2(x0 + math.max(0, (innerW - h2s.x) / 2), previewY + previewH + SC(22)),
                CA(THEME.dim, a), hint2)

            -- «Применить» сохраняет настройку и закрывает окно
            local applyW, applyH = SC(120), SC(36)
            local applyX = pos.x + mw - applyW - SC(20)
            local applyY = pos.y + mh - applyH - SC(18)
            imgui.SetCursorScreenPos(imgui.ImVec2(applyX, applyY))
            imgui.InvisibleButton('##hfj_dist_apply', imgui.ImVec2(applyW, applyH))
            if imgui.IsItemClicked() then
                CFG.minOrderDistance = math.max(0, math.min(50000, math.floor(X18.NEAR.minBuf[0] or 0)))
                CFG.maxOrderDistance = math.max(0, math.min(50000, math.floor(X18.NEAR.maxBuf[0] or 0)))
                if CFG.minOrderDistance > CFG.maxOrderDistance and CFG.maxOrderDistance > 0 then
                    CFG.minOrderDistance = CFG.maxOrderDistance
                end
                if CFG.minOrderDistance > 0 or CFG.maxOrderDistance > 0 then
                    X18.NEAR.savedMin = CFG.minOrderDistance
                    X18.NEAR.savedMax = CFG.maxOrderDistance
                end
                X18.NEAR.minBuf[0] = CFG.minOrderDistance
                X18.NEAR.maxBuf[0] = CFG.maxOrderDistance
                X18.f.syncDistanceFilter()
                markDirty()
                saveCfg()
                X18.UI.distanceOpen = false
                if not CFG.catchEnabled then
                    notify(L'Дистанция сохранена — включите Автоловлю, чтобы фильтр работал', 0xFFAA00)
                elseif CFG.closestCatchEnabled then
                    notify(L'Фильтр дистанции ВКЛ: ' .. X18.f.formatRangeBadge(), 0x00FF00)
                else
                    notify(L'Фильтр выключен — берём заказы как обычно', 0xFFAA00)
                end
            end
            local applyHov = imgui.IsItemHovered()
            local applyBg = applyHov and imgui.ImVec4(0.13, 0.44, 0.31, 1.0) or imgui.ImVec4(0.09, 0.34, 0.24, 1.0)
            DrawNeuBox(DL, applyX, applyY, applyX + applyW, applyY + applyH, SC(10), applyBg, a,
                imgui.ImVec4(THEME.emerald.x, THEME.emerald.y, THEME.emerald.z, 0.70 * a))
            local at = u8(L'Применить')
            local ats = imgui.CalcTextSize(at)
            DL:AddText(imgui.ImVec2(applyX + (applyW - ats.x) / 2, applyY + (applyH - ats.y) / 2),
                CA(THEME.text, a), at)
            if FONT_SUB then imgui.PopFont() end

        imgui.End()
        imgui.PopStyleColor()
        imgui.PopStyleVar()
    end
)

-- ============================================================
--  ОКНО АВТООБНОВЛЕНИЯ (СТИЛЬ HFJ AUTOMOTIVE DASHBOARD)
-- ============================================================
imgui.OnFrame(
    function() return (updateModal[0] or updateModalAlpha > 0.005) and isSampAvailable() and not isPauseMenuActive() end,
    function(this)
        this.ShowCursor = (updateModal[0] or updateModalAlpha > 0.35)
        local target = updateModal[0] and 1.0 or 0.0
        updateModalAlpha = updateModalAlpha + (target - updateModalAlpha) * 0.28
        if math.abs(target - updateModalAlpha) < 0.01 then updateModalAlpha = target end

        if updateModalAlpha <= 0.005 and not updateModal[0] then
            updateModalAlpha = 0
            return
        end

        local sw, sh = getScreenResolution()
        if not sw or sw <= 0 then sw, sh = 1280, 720 end

        local mw = math.min(SC(460), sw - SC(32))
        local mh = SC(292)
        local a  = updateModalAlpha

        imgui.SetNextWindowPos(imgui.ImVec2(sw / 2, sh / 2), imgui.Cond.Always, imgui.ImVec2(0.5, 0.5))
        imgui.SetNextWindowSize(imgui.ImVec2(mw, mh), imgui.Cond.Always)
        imgui.PushStyleVarFloat(imgui.StyleVar.Alpha, math.max(0.01, a))

        local visible = imgui.Begin('##HfJUpdateModal', nil,
            imgui.WindowFlags.NoTitleBar + imgui.WindowFlags.NoBackground
            + imgui.WindowFlags.NoMove + imgui.WindowFlags.NoResize
            + imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoCollapse)

        if visible then
            local pos = imgui.GetWindowPos()
            local DL  = imgui.GetWindowDrawList()
            local R   = SC(18)

            -- Матовый графитовый фон с мягкой тенью и бирюзовой рамкой
            DL:AddRectFilled(
                imgui.ImVec2(pos.x + SC(5), pos.y + SC(7)),
                imgui.ImVec2(pos.x + mw + SC(7), pos.y + mh + SC(10)),
                CA(THEME.shadowDark, 0.85 * a), R + SC(4))
            DL:AddRectFilled(pos, imgui.ImVec2(pos.x + mw, pos.y + mh), CA(THEME.bg, a), R)
            DL:AddRect(pos, imgui.ImVec2(pos.x + mw, pos.y + mh),
                C(imgui.ImVec4(THEME.accent.x, THEME.accent.y, THEME.accent.z, 0.55 * a)), R, 0, SC(1.5))

            -- Верхняя акцентная полоска
            DL:AddRectFilled(
                imgui.ImVec2(pos.x + SC(20), pos.y + SC(1)),
                imgui.ImVec2(pos.x + mw - SC(20), pos.y + SC(4)),
                CA(THEME.emerald, a), SC(2))

            -- Шапка окна обновления: эмблема HfJ + заголовок
            local bx, by = pos.x + SC(20), pos.y + SC(18)
            DL:AddRectFilled(imgui.ImVec2(bx, by), imgui.ImVec2(bx + SC(42), by + SC(36)),
                CA(THEME.accentDark, a), SC(10))
            DL:AddRectFilled(imgui.ImVec2(bx, by), imgui.ImVec2(bx + SC(42), by + SC(22)),
                CA(THEME.emerald, 0.85 * a), SC(10), 3)
            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            local ms = imgui.CalcTextSize('HfJ')
            DL:AddText(imgui.ImVec2(bx + (SC(42) - ms.x) / 2, by + (SC(36) - ms.y) / 2),
                C(imgui.ImVec4(0.04, 0.08, 0.07, a)), 'HfJ')
            local modalTitle = updateDownloading
                and u8(L'Обновление скрипта')
                or  u8(L'Доступно обновление')
            DL:AddText(imgui.ImVec2(bx + SC(54), by + SC(6)), CA(THEME.text, a), modalTitle)
            if FONT_BIG then imgui.PopFont() end

            -- Внутренняя карточка: либо предложение обновиться, либо живой прогресс загрузки 0-100%
            local cx1, cy1 = pos.x + SC(20), pos.y + SC(68)
            local cx2, cy2 = pos.x + mw - SC(20), pos.y + SC(210)
            DrawNeuBox(DL, cx1, cy1, cx2, cy2, SC(14), THEME.card, a)

            -- Верхняя строка карточки: сравнение версий
            local verCur = u8(L'Установлена: ') .. fmtVer(LOCAL_VERSION)
            local verNew = u8(L'Новая: ') .. u8(fmtVer(remoteVersion))
            DL:AddText(imgui.ImVec2(cx1 + SC(16), cy1 + SC(15)), CA(THEME.dim, a), verCur)
            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            local vns = imgui.CalcTextSize(verNew)
            DL:AddText(imgui.ImVec2(cx2 - vns.x - SC(16), cy1 + SC(13)), CA(THEME.emerald, a), verNew)
            if FONT_BIG then imgui.PopFont() end

            DL:AddLine(
                imgui.ImVec2(cx1 + SC(16), cy1 + SC(46)),
                imgui.ImVec2(cx2 - SC(16), cy1 + SC(46)),
                C(imgui.ImVec4(1, 1, 1, 0.06 * a)), SC(1))

            if updateDownloading then
                -- Плавная анимация процента к реальному значению
                updProg.disp = updProg.disp + (updProg.pct - updProg.disp) * 0.22
                if math.abs(updProg.pct - updProg.disp) < 0.004 then updProg.disp = updProg.pct end
                local pctVal = math.max(0, math.min(100, math.floor(updProg.disp * 100 + 0.5)))

                -- Весёлые, безопасные для Android шрифтов фразы со смайликами по этапам
                local funCaption
                local tick = math.floor((os.clock() - updProg.startedAt) / 1.0)
                if pctVal >= 100 then
                    funCaption = L'Готово! Перезапускаем скрипт :D'
                elseif pctVal >= 88 then
                    local pool = {
                        L'Ставим свежую обнову ;)',
                        L'Переписываем скрипт... =)',
                        L'Почти на финише! ^_^',
                        L'Финальная полировка! :D',
                    }
                    funCaption = pool[(tick % #pool) + 1]
                elseif pctVal >= 48 then
                    local pool = {
                        L'Меняем версию на новую :D',
                        L'Прокачиваем тачку HfJ! ;)',
                        L'Подкручиваем гайки... =)',
                        L'Тюнингуем автоловлю ^_^',
                    }
                    funCaption = pool[(tick % #pool) + 1]
                elseif pctVal >= 16 then
                    local pool = {
                        L'Качаем новый код... ^_^',
                        L'Забираем свежую версию ;)',
                        L'Заливаем новые фишки :D',
                        L'Чистим старые файлы...',
                    }
                    funCaption = pool[(tick % #pool) + 1]
                else
                    local pool = {
                        L'Стучимся на сервер... ;)',
                        L'Ищем свежий релиз... ^_^',
                        L'Разогреваем движок... =)',
                    }
                    funCaption = pool[(tick % #pool) + 1]
                end

                -- Спиннер + фраза слева, крупный процент справа
                DrawVectorIcon(DL, 'spinner', cx1 + SC(26), cy1 + SC(69), SC(18),
                    imgui.ImVec4(THEME.emerald.x, THEME.emerald.y, THEME.emerald.z, a))
                DL:AddText(imgui.ImVec2(cx1 + SC(44), cy1 + SC(59)), CA(THEME.text, a), u8(funCaption))

                local pctTxt = tostring(pctVal) .. '%'
                if FONT_BIG then imgui.PushFont(FONT_BIG) end
                local pts = imgui.CalcTextSize(pctTxt)
                DL:AddText(imgui.ImVec2(cx2 - pts.x - SC(16), cy1 + SC(56)), CA(THEME.emerald, a), pctTxt)
                if FONT_BIG then imgui.PopFont() end

                -- Прогресс-бар от 0 до 100%
                local barX1 = cx1 + SC(16)
                local barX2 = cx2 - SC(16)
                local barY1 = cy1 + SC(90)
                local barY2 = cy1 + SC(104)
                local barR  = SC(7)
                local trackW = barX2 - barX1
                local fillW  = trackW * math.max(0.03, math.min(1, updProg.disp))

                DL:AddRectFilled(imgui.ImVec2(barX1, barY1), imgui.ImVec2(barX2, barY2),
                    CA(THEME.cardDark, a), barR)
                DL:AddRect(imgui.ImVec2(barX1, barY1), imgui.ImVec2(barX2, barY2),
                    C(imgui.ImVec4(1, 1, 1, 0.08 * a)), barR, 0, SC(1))

                local wave = 0.5 + 0.5 * math.sin(os.clock() * 4.5)
                local fillCol = LerpVec4(THEME.accent, THEME.emerald, 0.45 + 0.45 * wave)
                DL:AddRectFilled(imgui.ImVec2(barX1, barY1), imgui.ImVec2(barX1 + fillW, barY2),
                    CA(fillCol, a), barR)
                -- Бегущий светлый блик внутри заполненной полоски
                if fillW > SC(28) and pctVal < 100 then
                    local shineW = math.min(SC(38), fillW * 0.4)
                    local shineX = barX1 + (fillW - shineW) * ((os.clock() * 1.1) % 1.0)
                    DL:AddRectFilled(
                        imgui.ImVec2(shineX, barY1 + SC(2)),
                        imgui.ImVec2(shineX + shineW, barY2 - SC(2)),
                        C(imgui.ImVec4(0.85, 1.0, 0.95, 0.35 * a)), SC(5))
                end

                -- Подпись под прогресс-баром: реальные КБ + бодрый хинт
                if FONT_SUB then imgui.PushFont(FONT_SUB) end
                local kbTxt
                if updProg.total > 0 then
                    kbTxt = string.format('%.1f / %.1f %s', updProg.bytes / 1024, updProg.total / 1024, u8(L'КБ'))
                elseif updProg.bytes > 0 then
                    kbTxt = string.format('%.1f %s', updProg.bytes / 1024, u8(L'КБ загружено'))
                else
                    kbTxt = u8(updProg.stage)
                end
                DL:AddText(imgui.ImVec2(barX1, cy1 + SC(114)), CA(THEME.dim, a), kbTxt)

                local subPool = {
                    L'Не сворачивайте игру ^_^',
                    L'Статистика сохранится ;)',
                    L'Автоловля уже на старте :D',
                    L'Скоро полетим по заказам =)',
                    L'Ничего не пропадёт :P',
                    L'Настраиваем всё за вас ;)',
                }
                local rightHint = u8(subPool[(tick % #subPool) + 1])
                local rhs = imgui.CalcTextSize(rightHint)
                DL:AddText(imgui.ImVec2(barX2 - rhs.x, cy1 + SC(114)), CA(THEME.accentBright, 0.85 * a), rightHint)
                if FONT_SUB then imgui.PopFont() end
            else
                DL:AddText(imgui.ImVec2(cx1 + SC(16), cy1 + SC(62)), CA(THEME.text, a),
                    u8(L'Вышла новая версия Help for Job.'))
                DL:AddText(imgui.ImVec2(cx1 + SC(16), cy1 + SC(90)), CA(THEME.dim, a),
                    u8(L'Советуем обновить скрипт прямо сейчас!'))
            end

            -- Нижние кнопки: Обновить (главная) и Отложить (вторичная)
            local gap = SC(12)
            local btnW = (mw - SC(40) - gap) / 2
            local btnH = SC(48)
            local btnY = pos.y + mh - btnH - SC(18)

            -- Кнопка 1: Обновить
            imgui.SetCursorScreenPos(imgui.ImVec2(pos.x + SC(20), btnY))
            imgui.InvisibleButton('##hfj_modal_upd_now', imgui.ImVec2(btnW, btnH))
            local clkUpd = imgui.IsItemClicked()
            local hovUpd = imgui.IsItemHovered()
            if clkUpd and not updateDownloading then
                doUpdate()
            end
            local updBg = updateDownloading
                and THEME.tile
                or  (hovUpd and THEME.emerald or LerpVec4(THEME.accent, THEME.emerald, 0.45))
            DrawNeuBox(DL, pos.x + SC(20), btnY, pos.x + SC(20) + btnW, btnY + btnH, SC(12),
                updBg, a, THEME.emerald)
            local updLbl = updateDownloading
                and (tostring(math.max(0, math.min(100, math.floor(updProg.disp * 100 + 0.5)))) .. '%')
                or  u8(L'Обновить')
            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            local uls = imgui.CalcTextSize(updLbl)
            DL:AddText(
                imgui.ImVec2(pos.x + SC(20) + (btnW - uls.x) / 2, btnY + (btnH - uls.y) / 2),
                CA(updateDownloading and THEME.emerald or imgui.ImVec4(0.04, 0.08, 0.07, 1.0), a),
                updLbl)
            if FONT_BIG then imgui.PopFont() end

            -- Кнопка 2: Отложить
            local bx2 = pos.x + SC(20) + btnW + gap
            imgui.SetCursorScreenPos(imgui.ImVec2(bx2, btnY))
            imgui.InvisibleButton('##hfj_modal_upd_later', imgui.ImVec2(btnW, btnH))
            local clkLater = imgui.IsItemClicked()
            local hovLater = imgui.IsItemHovered()
            if clkLater then
                updateModal[0] = false
                if not updateDownloading then
                    notify(L'Обновление отложено. Доступно в Настройках', 0xFFAA00)
                end
            end
            DrawNeuBox(DL, bx2, btnY, bx2 + btnW, btnY + btnH, SC(12),
                hovLater and THEME.tileHover or THEME.tile, a,
                imgui.ImVec4(1, 1, 1, 0.08))
            local laterLbl = updateDownloading and u8(L'Свернуть') or u8(L'Отложить')
            if FONT_BIG then imgui.PushFont(FONT_BIG) end
            local lls = imgui.CalcTextSize(laterLbl)
            DL:AddText(
                imgui.ImVec2(bx2 + (btnW - lls.x) / 2, btnY + (btnH - lls.y) / 2),
                CA(THEME.text, a), laterLbl)
            if FONT_BIG then imgui.PopFont() end
        end
        imgui.End()
        imgui.PopStyleVar()
    end
)

-- ============================================================
--  ТОСТЫ (КОМПАКТНЫЙ AUTOMOTIVE HUD-БАННЕР ВНИЗУ ЭКРАНА)
-- ============================================================
imgui.OnFrame(
    function() return (sn.state ~= 'idle' or #sn.queue > 0) and not isPauseMenuActive() end,
    function(self)
        self.HideCursor = true

        if sn.state == 'idle' and #sn.queue > 0 and canShowNotify() then
            local item = table.remove(sn.queue, 1)
            sn.message = item.text
            sn.icon    = item.icon
            sn.timer   = os.clock()
            sn.dur     = (#sn.queue > 0) and 1.2 or NOTIFY_DURATION
            sn.state   = 'showing'
            sn.version = sn.version + 1
            acquireNotifyLock(sn.dur)
            startToastAnim(0, 1, NOTIFY_ANIM_IN, 'outQuart')
        elseif sn.state == 'showing' then
            local effDur = (#sn.queue > 0) and math.min(sn.dur, 1.1) or sn.dur
            if (os.clock() - sn.timer) >= effDur then
                sn.state = 'hiding'
                sn.timer = os.clock()
                startToastAnim(sn.anim, 0, NOTIFY_ANIM_OUT, 'inBack')
            end
        end

        if sn.state == 'idle' then return end

        -- Плавная анимация тоста без создания лишних lua_thread корутин
        if sn.animDur > 0 then
            local elapsed = os.clock() - sn.animStart
            if elapsed >= sn.animDur then
                sn.anim = sn.animTo
                sn.animDur = 0
                if sn.state == 'hiding' and sn.anim <= 0.02 then
                    sn.state = 'idle'
                end
            else
                local ef = Easing[sn.animEase] or function(x) return x end
                local progress = math.max(0, math.min(1, elapsed / sn.animDur))
                sn.anim = sn.animFrom + (sn.animTo - sn.animFrom) * ef(progress)
            end
        elseif sn.state == 'hiding' and sn.anim <= 0.02 then
            sn.state = 'idle'
        end

        if sn.state == 'idle' then return end

        local sw, sh = getScreenResolution()
        if not sw or sw <= 0 then return end

        local text = u8(sn.message)
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        local ts   = imgui.CalcTextSize(text)
        if FONT_SUB then imgui.PopFont() end

        local leftPad  = SC(50)
        local rightPad = SC(18)
        local w_px = math.min(sw - SC(36), math.max(SC(190), ts.x + leftPad + rightPad))
        local h_px = math.max(SC(44), ts.y + SC(22))

        local w_pos = imgui.ImVec2(sw / 2, sh - sn.anim * (h_px + SC(18)) - SC(6))

        imgui.SetNextWindowPos(w_pos, imgui.Cond.Always, imgui.ImVec2(0.5, 0.0))
        imgui.SetNextWindowSize(imgui.ImVec2(w_px, h_px), imgui.Cond.Always)

        local ta = math.max(0, math.min(1, sn.anim))
        imgui.PushStyleVarFloat(imgui.StyleVar.Alpha, math.max(0.01, ta))
        imgui.PushStyleVarFloat(imgui.StyleVar.WindowBorderSize, 0)
        imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, imgui.ImVec2(0, 0))
        imgui.PushStyleColor(imgui.Col.WindowBg, imgui.ImVec4(0, 0, 0, 0))

        imgui.Begin('##HfJToast', nil, imgui.WindowFlags.NoMove + imgui.WindowFlags.NoDecoration + imgui.WindowFlags.NoInputs)

        local p  = imgui.GetCursorScreenPos()
        local DL = imgui.GetWindowDrawList()
        local r  = SC(14)
        local A  = imgui.ImVec2(p.x, p.y)
        local B  = imgui.ImVec2(p.x + w_px, p.y + h_px)

        local accentCol = THEME.accent
        local vecKind   = 'info'
        if sn.icon == 'success' then
            accentCol = THEME.emerald; vecKind = 'check'
        elseif sn.icon == 'warn' then
            accentCol = THEME.warn;    vecKind = 'warn'
        elseif sn.icon == 'error' then
            accentCol = THEME.danger;  vecKind = 'error'
        end

        -- Компактная матовая графитовая капсула с мягкой тенью и цветным контуром
        DL:AddRectFilled(imgui.ImVec2(A.x + SC(2), A.y + SC(3)), imgui.ImVec2(B.x + SC(2), B.y + SC(5)),
            CA(THEME.shadowDark, 0.80 * ta), r)
        DL:AddRectFilled(A, B, CA(THEME.cardDark, 0.98 * ta), r)
        DL:AddRect(A, B, C(imgui.ImVec4(accentCol.x, accentCol.y, accentCol.z, 0.45 * ta)), r, 0, SC(1.2))

        -- Компактная векторная иконка слева без плюсиков
        do
            local icx = A.x + SC(25)
            local icy = A.y + h_px / 2
            local ir  = SC(13)
            local g   = 0.5 + 0.5 * math.sin(os.clock() * 6.0)

            DL:AddCircleFilled(imgui.ImVec2(icx, icy), ir + SC(3) * g,
                C(imgui.ImVec4(accentCol.x, accentCol.y, accentCol.z, 0.16 * ta)), 22)
            DL:AddCircleFilled(imgui.ImVec2(icx, icy), ir,
                C(imgui.ImVec4(accentCol.x, accentCol.y, accentCol.z, 0.22 * ta)), 22)
            DL:AddCircle(imgui.ImVec2(icx, icy), ir,
                C(imgui.ImVec4(accentCol.x, accentCol.y, accentCol.z, 0.70 * ta)), 22, SC(1.1))
            DrawVectorIcon(DL, vecKind, icx, icy, SC(14),
                imgui.ImVec4(accentCol.x, accentCol.y, accentCol.z, ta))
        end

        -- Текст сообщения
        if FONT_SUB then imgui.PushFont(FONT_SUB) end
        DL:AddText(imgui.ImVec2(A.x + leftPad, A.y + (h_px - ts.y) / 2 - SC(0.5)),
            CA(THEME.text, ta), text)
        if FONT_SUB then imgui.PopFont() end

        -- Тонкий плавный индикатор таймера вдоль нижнего края
        if sn.state == 'showing' then
            local effDur = (#sn.queue > 0) and math.min(sn.dur, 1.1) or sn.dur
            local ratio = math.max(0, 1 - math.min(1, (os.clock() - sn.timer) / math.max(0.1, effDur)))
            local barMaxW = (B.x - A.x - SC(28))
            local barW = barMaxW * ratio
            if barW > SC(2) then
                DL:AddRectFilled(
                    imgui.ImVec2(A.x + SC(14), B.y - SC(3)),
                    imgui.ImVec2(A.x + SC(14) + barW, B.y - SC(1.2)),
                    C(imgui.ImVec4(accentCol.x, accentCol.y, accentCol.z, 0.78 * ta)), SC(1))
            end
        end

        imgui.End()
        imgui.PopStyleColor()
        imgui.PopStyleVar(3)
    end
)

-- ============================================================
--  ФОН ПАСХАЛКИ: картинка встроена в скрипт (base64 JPEG)
-- ============================================================
local HFJ_BARONESS_BG_B64 = [[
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r/xZguocEUdUcbNhloqpmkPPFZAQ11myc9DSUV3wpcHBMrELAFOSLC6oCACAGEOOKSUtAJHGlXugHDUmAFFFLNCMA7gPBtJnuttohoFLOEbYfzoxSwC08oL+KULIh+ZNOEMUJNAUACHFHNMCCzW5IHJEhhv1lJEBvEFJOTfURXFHF44tvvsmojNDKKIfRaJdbzo+JXr5QbJC+v34PSZFNHKhIzPAGMFMLPFXOBEontFDuOKKXTFhKZfdIFNcJGaz/hlikrFEFdIYee+MB7gk2hp9MKLA/sv1MIDFUztH5R0q44KEKHFJhDviADiFIBEMETUeQBMBAAGBAAOGHqtgggJIBAfRPeUj7kl962u/CMIKCx/6jMBJ23/xix8FFbAtv7jqlHJwux8KIAIKENZLfEPPKDMBRKLASy6hlqsL9TDcE1cs96h/npjz3DFFGsnlx4PPxloq592w75nGPT2lrPbqo6/pMakDKIJOJCIAXMLKKC03yP8ALZbJoGFAHz5jK/cuqpYppciTCBN6o7sJxcOd6ooNJ6odKDvnqZPd1z5thaVsB3gDDRDixCx3CDSc4dpSvqaXOy4Ub25pY5apbKKL74/BHhhK7opPM8rboI7JK5LoIBOs8dJGVXQUS78McuO9ff8AYsgDXDfjzC3/AORnWvgIRvFqvsljrnttjjgkv7ESEDvknjopp1ojvohoo3Oaa0nnxRbRdGYK0+nurs64r/uOWghmtw7irhOE3kmPmGrqj6pitugjiivmo4MJcz36ssvukrvsqmgor3mre6GHSUQTanWK2/slji9826BICpipsk0hnjPO63to2JEtn0virjrqrrksk826z50+ovpslngnwoovrmh/YQbVUUSl+DZOw4ilqrsQGCJHM9oggvktr7aH20kkjjLqgokhlpqimqnqjltnis2ntgqti2simnvsntvlhARGcDH2e7ZH5+ikjrnpXN3dy6gggjvvtp9Rw5lqvhmvLnmtm/Rhmsgvujphoozo0/rh27y50uwqpvrrrhjavqP+X19cm8ouqo1k2488/lqighnrr8yaeQp4mtroItmtq3eonjmmsgqgv0rM8yqrPsuf+tpstjnjvv8AqHtr58pscb87JobaILopJtOeo7bLprqPF1WnAkPIKpYQII/y6Jr774q5pINZTxFBSkxBvdL6oIZaL56P4KkrQKGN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
]]
local HFJ_BARONESS_BG_TEX = nil
local HFJ_BARONESS_BG_DRAW = true
local function hfjBaronessBgTexture()
    if HFJ_BARONESS_BG_TEX ~= nil then return HFJ_BARONESS_BG_TEX or nil end
    HFJ_BARONESS_BG_TEX = false

    local chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
    local map = {}
    for i = 1, #chars do map[chars:sub(i, i)] = i - 1 end
    local s = HFJ_BARONESS_BG_B64:gsub('%s+', '')
    local out, acc, bits = {}, 0, 0
    for i = 1, #s do
        local v = map[s:sub(i, i)]
        if not v then break end
        acc = acc * 64 + v
        bits = bits + 6
        if bits >= 8 then
            bits = bits - 8
            out[#out + 1] = string.char(math.floor(acc / (2 ^ bits)) % 256)
            acc = acc % (2 ^ bits)
        end
    end

    local path = WORK_DIR .. '/hfj_baroness_bg.jpg'
    local f = io.open(path, 'wb')
    if not f then
        logAct('Baroness bg: cannot write ' .. tostring(path))
        return nil
    end
    local data = table.concat(out)
    local wrote = f:write(data)
    f:close()
    if not wrote then
        pcall(os.remove, path)
        logAct('Baroness bg: write failed')
        return nil
    end

    local ok, tex = pcall(imgui.CreateTextureFromFile, path)
    HFJ_BARONESS_BG_TEX = ok and tex or nil
    pcall(os.remove, path)
    logAct('Baroness bg: ' .. tostring(#data) .. ' bytes, texture=' .. tostring(HFJ_BARONESS_BG_TEX ~= nil))
    return HFJ_BARONESS_BG_TEX
end

-- ============================================================
--  ПАСХАЛКА: «Будь бдителен, Баронесса следит»
-- ============================================================
imgui.OnFrame(
    function()
        return isSampAvailable() and not isPauseMenuActive()
            and X18.UI.baronessUntil > os.clock()
    end,
    function(this)
        this.ShowCursor = false
        local remain = X18.UI.baronessUntil - os.clock()
        local elapsed = 5.0 - remain
        local fade = math.max(0, math.min(1, elapsed / 0.45, remain / 0.8))
        if fade <= 0.001 then return end

        local sw, sh = getScreenResolution()
        if not sw or sw <= 0 then sw, sh = 1280, 720 end

        imgui.SetNextWindowPos(imgui.ImVec2(0, 0), imgui.Cond.Always)
        imgui.SetNextWindowSize(imgui.ImVec2(sw, sh), imgui.Cond.Always)
        imgui.PushStyleVarFloat(imgui.StyleVar.Alpha, 1.0)
        imgui.PushStyleVarFloat(imgui.StyleVar.WindowBorderSize, 0)
        imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, imgui.ImVec2(0, 0))
        imgui.PushStyleColor(imgui.Col.WindowBg, imgui.ImVec4(0, 0, 0, 0))

        imgui.Begin('##HfJBaronessOverlay', nil,
            imgui.WindowFlags.NoTitleBar + imgui.WindowFlags.NoBackground
            + imgui.WindowFlags.NoMove + imgui.WindowFlags.NoResize
            + imgui.WindowFlags.NoScrollbar + imgui.WindowFlags.NoCollapse
            + imgui.WindowFlags.NoInputs)

        local DL = imgui.GetWindowDrawList()

        -- Встроенная фотка на весь экран, под будущим текстом
        local bgTex = hfjBaronessBgTexture()
        if bgTex and HFJ_BARONESS_BG_DRAW then
            imgui.SetCursorScreenPos(imgui.ImVec2(0, 0))
            imgui.PushStyleVarFloat(imgui.StyleVar.Alpha, fade)
            local pok, perr = pcall(imgui.Image, bgTex, imgui.ImVec2(sw, sh))
            imgui.PopStyleVar()
            if not pok then
                HFJ_BARONESS_BG_DRAW = false
                logAct('Baroness bg draw failed: ' .. tostring(perr))
            end
        end

        -- Лёгкое затемнение: фотка должна быть видна, текст читается за счёт тени
        DL:AddRectFilled(imgui.ImVec2(0, 0), imgui.ImVec2(sw, sh),
            C(imgui.ImVec4(0.01, 0.02, 0.03, 0.42 * fade)))

        local l1 = u8(L'Будь бдителен,')
        local l2 = u8(L'Баронесса следит')
        local useFont = FONT_HERO or FONT_BIG
        if useFont then imgui.PushFont(useFont) end
        local s1 = imgui.CalcTextSize(l1)
        local s2 = imgui.CalcTextSize(l2)
        local gap = SC(12)
        local totalH = s1.y + gap + s2.y
        local y1 = (sh - totalH) / 2
        local y2 = y1 + s1.y + gap
        local x1 = (sw - s1.x) / 2
        local x2 = (sw - s2.x) / 2

        -- Мягкое свечение за текстом
        local glowW = math.max(s1.x, s2.x) + SC(80)
        local glowH = totalH + SC(48)
        DL:AddRectFilled(imgui.ImVec2((sw - glowW) / 2, y1 - SC(24)),
            imgui.ImVec2((sw + glowW) / 2, y1 - SC(24) + glowH),
            C(imgui.ImVec4(0.05, 0.16, 0.13, 0.28 * fade)), SC(20))

        DL:AddText(imgui.ImVec2(x1 + SC(3), y1 + SC(3)), C(imgui.ImVec4(0, 0, 0, 0.9 * fade)), l1)
        DL:AddText(imgui.ImVec2(x2 + SC(3), y2 + SC(3)), C(imgui.ImVec4(0, 0, 0, 0.9 * fade)), l2)
        DL:AddText(imgui.ImVec2(x1, y1), C(imgui.ImVec4(0.88, 1.0, 0.94, fade)), l1)
        DL:AddText(imgui.ImVec2(x2, y2), CA(THEME.emerald, fade), l2)

        DL:AddRectFilled(imgui.ImVec2(x2, y2 + s2.y + SC(14)),
            imgui.ImVec2(x2 + s2.x, y2 + s2.y + SC(14) + SC(2)), CA(THEME.emerald, 0.8 * fade), SC(1))

        if useFont then imgui.PopFont() end

        imgui.End()
        imgui.PopStyleColor()
        imgui.PopStyleVar(3)
    end
)

-- ============================================================
--  MAIN & ХЕЛПЕРЫ ЦИКЛА (РАЗГРУЗКА UPVALUES ДЛЯ LUAJIT)
-- ============================================================
local function registerChatCommands()
    local function toggleMenu()
        if window[0] then
            window[0] = false
        else
            window[0] = true; windowAlpha = 0
            tabFade = 1; tabSlide = 0; lastSelectedTab = activeTab
        end
        logAct('Menu: ' .. tostring(window[0]))
    end

    sampRegisterChatCommand('hfj', toggleMenu)

    sampRegisterChatCommand('zarabotok', function()
        sampShowDialog(ZP_DIALOG_ID, L'Заработок на работах', zpReportText(), L'ОК', L'Закрыть', 0)
    end)

    sampRegisterChatCommand('resetstat', function()
        resetAllStats()
        notify(L'Статистика сброшена', 0xFFAA00)
    end)

    sampRegisterChatCommand('nearorder', function()
        -- Фильтр = диапазон. Команда просто ставит/возвращает сохранённый диапазон.
        if X18.f.filterRangeActive() then
            X18.NEAR.savedMin = CFG.minOrderDistance
            X18.NEAR.savedMax = CFG.maxOrderDistance
            CFG.minOrderDistance, CFG.maxOrderDistance = 0, 0
        else
            CFG.minOrderDistance = X18.NEAR.savedMin or 0
            CFG.maxOrderDistance = X18.NEAR.savedMax or 3000
            if CFG.minOrderDistance == 0 and CFG.maxOrderDistance == 0 then CFG.maxOrderDistance = 3000 end
        end
        X18.NEAR.minBuf[0] = CFG.minOrderDistance
        X18.NEAR.maxBuf[0] = CFG.maxOrderDistance
        X18.f.syncDistanceFilter()
        markDirty()
        saveCfg()
        notify(CFG.closestCatchEnabled
            and (L'Фильтр дистанции ВКЛ: ' .. X18.f.formatRangeBadge())
            or  L'Фильтр выключен — берём как обычно',
            CFG.closestCatchEnabled and 0x00FF00 or 0xFFAA00)
    end)

    sampRegisterChatCommand('neardist', function(arg)
        local line = tostring(arg or '')
        local a1, a2 = line:match('^(%d+)%s+(%d+)$')
        if a1 and a2 then
            local minV = math.min(50000, math.floor(tonumber(a1)))
            local maxV = math.min(50000, math.floor(tonumber(a2)))
            if maxV > 0 and minV > maxV then minV = maxV end
            CFG.minOrderDistance, CFG.maxOrderDistance = minV, maxV
        else
            local d = tonumber(line)
            if not d or d < 0 then
                notify(L'Использование: /neardist 1000 3000 или /neardist 3000', 0xFFAA00)
                return
            end
            CFG.minOrderDistance = 0
            CFG.maxOrderDistance = math.min(50000, math.floor(d))
        end
        X18.NEAR.minBuf[0] = CFG.minOrderDistance
        X18.NEAR.maxBuf[0] = CFG.maxOrderDistance
        if X18.f.filterRangeActive() then
            X18.NEAR.savedMin = CFG.minOrderDistance
            X18.NEAR.savedMax = CFG.maxOrderDistance
        end
        X18.f.syncDistanceFilter()
        markDirty()
        saveCfg()
        notify(CFG.closestCatchEnabled
            and (L'Фильтр дистанции ВКЛ: ' .. X18.f.formatRangeBadge())
            or  L'Диапазон сброшен — берём как обычно',
            CFG.closestCatchEnabled and 0x00FF00 or 0xFFAA00)
    end)

    sampRegisterChatCommand('autofill', function(arg)
        local pct = tonumber(arg)
        if pct and pct >= 1 and pct <= 99 then
            CFG.fuelMinPercent = math.floor(pct)
            markDirty()
            saveCfg()
            notify(string.format(L'Порог автозаправки: %d%%', CFG.fuelMinPercent), 0x00CCB3)
        else
            CFG.autoFill = not CFG.autoFill
            if not CFG.autoFill then X18.f.resetAutoFillState() end
            markDirty()
            saveCfg()
            notify(CFG.autoFill and L'Автозаправка: ВКЛ' or L'Автозаправка: ВЫКЛ',
                CFG.autoFill and 0x00FF00 or 0xFFAA00)
        end
    end)

    sampRegisterChatCommand('takecargo', function()
        lua_thread.create(function()
            if type(setVirtualKeyDown) == 'function' then
                pcall(setVirtualKeyDown, 0x32, true)
                wait(100)
                pcall(setVirtualKeyDown, 0x32, false)
            elseif type(setGameKeyState) == 'function' then
                pcall(setGameKeyState, 0x32, 255)
                wait(100)
                pcall(setGameKeyState, 0x32, 0)
            end
            notify(L'Нажата клавиша 2 (взаимодействие)', 0x00CCB3)
        end)
    end)

    sampRegisterChatCommand('checkupd', function()
        if not window[0] then promptedVersion = nil end
        doCheck(false)
    end)
    sampRegisterChatCommand('update', function() doUpdate() end)
    sampRegisterChatCommand('updinfo', function()
        notify(L'Версия: ' .. fmtVer(LOCAL_VERSION) ..
            L' | Сервер: ' .. fmtVer(remoteVersion), 0x00CCB3)
        notify(L'Транспорты: ' .. updaterTransportsText(), 0x00CCB3)
        notify(L'NeomLog: ' .. (NEOM.found and (L'OK, пакетов: ' .. NEOM.packetsRead) or L'не найден')
            .. L' | Смена: ' .. (JOB_STATE.activeJob or 'none'), 0x00CCB3)
    end)
end

local function tickBackgroundTasks(now)
    pcall(pollNeomLog, now)
    flushLogBuffer(false)

    -- Отложенный chat-fallback (если Packet 220 не поступил в neomloader.log за 1.8с)
    if #JOB_STATE.pendingChatPayouts > 0 then
        for i = #JOB_STATE.pendingChatPayouts, 1, -1 do
            local item = JOB_STATE.pendingChatPayouts[i]
            if now >= item.fireAt then
                table.remove(JOB_STATE.pendingChatPayouts, i)
                local hudAt = JOB_STATE.lastJobHudPayAt[item.job] or 0
                local blockedByBp = (JOB_STATE.lastBattlePassAt > 0
                    and (now - JOB_STATE.lastBattlePassAt) < 7.5)
                if (now - hudAt) >= 8.0 and not blockedByBp and now >= JOB_STATE.nonJobBlockUntil then
                    creditJobPayout(item.job, item.amount, 'chat-fallback', false)
                    JOB_STATE.lastJobChatPayAt[item.job] = now
                end
            end
        end
    end

    -- Резервное авто-завершение заказа такси по Packet 220 (если чат не прислал строку доставки)
    if JOB_STATE.taxiPayFallbackAt and (now - JOB_STATE.taxiPayFallbackAt) >= 2.0 then
        JOB_STATE.taxiPayFallbackAt = nil
        if hasActiveOrder and JOB_STATE.activeJob == 'taxi' then
            finishOrder(L'Packet220 оплата')
        end
    end

    -- Тихая проверка обновлений раз в 30 минут
    if canDownload and not updateDownloading
       and (os.time() - lastAutoCheck) >= AUTO_CHECK_EVERY then
        lastAutoCheck = os.time()
        doCheck(true)
    end

    if cfgDirty and (now - lastAutoSave) > 1.5 then
        lastAutoSave = now; saveCfg()
    end
end

local function tickAutoCatch(now)
    -- c1.8: выбор ближайшего заказа из данных P220 (один тап, без тредов)
    X18.f.processNearCatchSelection(now)

    -- Отложенный человеческий ответ на диалог подтверждения заказа (без лишней корутины)
    if pendingDialogReply and now >= pendingDialogReply.sendAt then
        local rep = pendingDialogReply
        pendingDialogReply = nil
        local anyCatchEnabled = CFG.catchEnabled
        if hasActiveOrder and anyCatchEnabled
           and JOB_STATE.activeJob == 'taxi'
           and now >= JOB_STATE.taxiErrorBlockUntil then
            executeDialogAcceptNow(rep.id, rep.style, rep.delayMs, rep.isTwoStepConfirm)
        else
            logAct('Auto-accept aborted (cancelled/changed during delay)')
        end
    end

    if pendingAccept and (now - pendingAccept) > CATCH.PENDING_TIMEOUT then
        logAct('Accept timeout: pendingAccept expired')
        pendingAccept = nil
        hasActiveOrder = false
        acceptConfirmExpire = 0
        resetCatchCycle('accept timeout')
    end

    -- Тайм-аут неподтверждённого авто-приёма (если сервер не прислал подтверждение или отказ)
    if hasActiveOrder and not orderConfirmedByServer and acceptConfirmExpire > 0 and now > acceptConfirmExpire then
        logAct('Order confirm timeout: resetting hasActiveOrder')
        hasActiveOrder          = false
        pendingAccept           = nil
        acceptConfirmExpire     = 0
        lastAcceptedDialogId    = nil
        lastAcceptedDialogStyle = nil
        resetCatchCycle('confirm timeout')
    end

    if awaitingDialog and now > awaitingExpire then
        awaitingDialog = false
        tapSequenceActive = false
        if not hasActiveOrder and pendingAccept then
            pendingAccept = nil
            resetCatchCycle('awaiting timeout')
        end
    end

    if tapSequenceActive and now >= tapSeqNextSend then
        local maxTaps = CFG.turboCatch and CATCH.MAX_TAPS_TURBO or CATCH.MAX_TAPS_NORMAL
        if tapSeqIndex <= maxTaps then
            local mid, mdist = X18.f.freshMobileId(now)
            X18.f.pickOrder(tapSeqIndex, mid, mdist)
            tapSeqIndex = tapSeqIndex + 1

            if tapSeqIndex > maxTaps then
                tapSequenceActive = false
            else
                local currentStepMs = CFG.turboCatch and CATCH.TAP_STEP_TURBO or humanDelayMs(CATCH.TAP_STEP_MIN, CATCH.TAP_STEP_MAX)
                tapSeqNextSend = now + currentStepMs / 1000
            end
        else
            tapSequenceActive = false
        end
    end
end

function main()
    while not isSampAvailable() do wait(200) end

    math.randomseed(os.time())

    logInit()
    logAct('Packet220 event hook: ' .. (X18.P220.viaEvent and 'installed' or 'unavailable'))
    loadCfg()
    logAct('Script loaded. ' .. fmtVer(VERSION) .. ' (utf8_file=' .. tostring(FILE_IS_UTF8) .. ')')

    registerChatCommands()

    pcall(initNeomTailer)
    notify(L'Help for Job ' .. fmtVer(VERSION) .. L' загружен, /hfj - меню', 0x00FF00)
    startUpdateCheck()

    lastAutoSave = os.clock()

    while true do
        wait(0)
        local now = os.clock()
        tickBackgroundTasks(now)
        tickAutoCatch(now)
    end
end
