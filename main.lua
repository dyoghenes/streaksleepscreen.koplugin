-- Streak Sleep Screen: seven-day reading meter for KOReader.
-- Install this folder as streaksleepscreen.koplugin.

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Blitbuffer = require("ffi/blitbuffer")
local Widget = require("ui/widget/widget")
local TextWidget = require("ui/widget/textwidget")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local logger = require("logger")
local _ = require("gettext")

local Screen = Device.screen
local SCREEN_TYPE = "streaksleepscreen"
local SETTING = "screensaver_type"

local function localMidnight(offset)
    local now = os.date("*t")
    return os.time{
        year = now.year, month = now.month, day = now.day + offset,
        hour = 0, min = 0, sec = 0,
    }
end

-- Recent activity is deliberately queried only for the seven calendar days
-- shown. Days are returned oldest first; no fixed 86400-second stepping, so
-- local DST transitions do not shift the displayed dates.
local function readWeek(ui)
    local flags = {}
    local dates = {}
    for i = 1, 7 do
        local day = os.date("%Y-%m-%d", localMidnight(i - 7))
        dates[i] = day
        flags[i] = false
    end

    local stats = ui and ui.statistics
    if stats and stats.insertDB then pcall(stats.insertDB, stats) end

    local ok, err = pcall(function()
        local DataStorage = require("datastorage")
        local SQ3 = require("lua-ljsqlite3/init")
        local path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
        local conn = SQ3.open(path)
        if not conn then return end
        local stmt
        local query_ok, query_err = pcall(function()
            stmt = conn:prepare(string.format(
                "SELECT DISTINCT date(start_time, 'unixepoch', 'localtime') " ..
                "FROM page_stat WHERE start_time >= %d",
                math.floor(localMidnight(-6))))
            if not stmt then error("could not prepare recent-reading query") end
            for row in stmt:rows() do
                local day = row[1]
                for i = 1, 7 do
                    if day == dates[i] then flags[i] = true; break end
                end
            end
        end)
        if stmt then pcall(function() stmt:close() end) end
        pcall(function() conn:close() end)
        if not query_ok then error(query_err) end
    end)
    if not ok then logger.warn("StreakSleepScreen: reading history query failed:", tostring(err)) end

    -- The running streak can continue from yesterday if today has not been
    -- read yet. Otherwise it starts with today and stops at the first missed day.
    local i = flags[7] and 7 or 6
    local streak = 0
    while i >= 1 and flags[i] do
        streak = streak + 1
        i = i - 1
    end
    return flags, streak
end

local function currentBookFile(ui)
    local file = ui and ui.document and ui.document.file
    if file then return file end
    return G_reader_settings and G_reader_settings:readSetting("lastfile") or nil
end

local function loadCover(ui)
    local bb
    local ok, err = pcall(function()
        if ui and ui.document and ui.bookinfo and ui.bookinfo.getCoverImage then
            bb = ui.bookinfo:getCoverImage(ui.document)
        end
        if not bb then
            local file = currentBookFile(ui)
            if file then
                local bookinfo = require("apps/filemanager/filemanagerbookinfo")
                bb = bookinfo:getCoverImage(nil, file)
            end
        end
    end)
    if not ok then logger.warn("StreakSleepScreen: cover load failed:", tostring(err)) end
    return bb
end

local StreakScreen = Widget:extend{ cover = nil, flags = nil, streak = 0, width = 0, height = 0 }

function StreakScreen:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function StreakScreen:paintTo(target, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    target:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_WHITE)

    if self.cover then
        local cw, ch = self.cover:getWidth(), self.cover:getHeight()
        if cw > 0 and ch > 0 then
            local scale = math.min(self.width / cw, self.height / ch)
            local dw = math.max(1, math.floor(cw * scale))
            local dh = math.max(1, math.floor(ch * scale))
            local dx, dy = math.floor((self.width - dw) / 2), math.floor((self.height - dh) / 2)
            pcall(function() target:blitFrom(self.cover, x + dx, y + dy, 0, 0, dw, dh) end)
        end
    end

    local symbols = {}
    for i = 1, 7 do symbols[i] = self.flags[i] and "✓" or "–" end
    local line = table.concat(symbols, "  ")
    local streak_text = tostring(self.streak) .. (self.streak == 1 and " day streak" or " day streak")
    local face = Font:getFace("infofont")
    local meter = TextWidget:new{ text = line, face = face, bold = true, fgcolor = Blitbuffer.COLOR_WHITE }
    local caption = TextWidget:new{ text = streak_text, face = face, bold = true, fgcolor = Blitbuffer.COLOR_WHITE }
    local meter_size, caption_size = meter:getSize(), caption:getSize()
    local pad = math.max(12, math.floor(self.width * 0.025))
    local gap = math.max(4, math.floor(meter_size.h * 0.2))
    local panel_h = meter_size.h + caption_size.h + gap + pad * 2
    local panel_y = y + self.height - panel_h - math.max(12, pad)
    local panel_w = math.min(self.width - 2 * pad, math.max(meter_size.w, caption_size.w) + 2 * pad)
    local panel_x = x + math.floor((self.width - panel_w) / 2)
    target:paintRect(panel_x, panel_y, panel_w, panel_h, Blitbuffer.COLOR_BLACK)
    meter:paintTo(target, x + math.floor((self.width - meter_size.w) / 2), panel_y + pad)
    caption:paintTo(target, x + math.floor((self.width - caption_size.w) / 2), panel_y + pad + meter_size.h + gap)
    meter:free()
    caption:free()
end

function StreakScreen:onCloseWidget()
    if self.cover then
        pcall(function() self.cover:free() end)
        self.cover = nil
    end
end

local function raiseCoreWidgets()
    local Screensaver = require("ui/screensaver")
    local stack = UIManager._window_stack
    if type(stack) ~= "table" then return end
    local message, lock = Screensaver.screensaver_widget, Screensaver.screensaver_lock_widget
    if message then
        message.covers_fullscreen = false
        pcall(function() if message[1] then message[1].background = nil end end)
    end
    for _, widget in ipairs({ message or false, lock or false }) do
        if widget then
            for i = #stack, 1, -1 do
                if stack[i].widget == widget then
                    table.insert(stack, table.remove(stack, i))
                    break
                end
            end
        end
    end
end

local function patchScreensaver()
    local Screensaver = require("ui/screensaver")
    if Screensaver._streaksleepscreen_patched then return end
    Screensaver._streaksleepscreen_patched = true

    local originalSetup = Screensaver.setup
    Screensaver.setup = function(self, event, event_message)
        if event ~= nil or G_reader_settings:readSetting(SETTING) ~= SCREEN_TYPE then
            return originalSetup(self, event, event_message)
        end
        -- Let KOReader perform its normal setup and lock-gesture handling,
        -- but suppress the ordinary sleep-screen message behind our cover.
        local old_type = G_reader_settings:readSetting(SETTING)
        local old_message = G_reader_settings:readSetting("screensaver_show_message")
        G_reader_settings:saveSetting(SETTING, "disable")
        G_reader_settings:makeFalse("screensaver_show_message")
        local ok, err = pcall(originalSetup, self, event, event_message)
        G_reader_settings:saveSetting(SETTING, old_type)
        if old_message then G_reader_settings:saveSetting("screensaver_show_message", old_message)
        else G_reader_settings:delSetting("screensaver_show_message") end
        if not ok then error(err) end
    end

    local originalCleanup = Screensaver.cleanup
    Screensaver.cleanup = function(self, ...)
        local result = originalCleanup(self, ...)
        local close = Screensaver._streaksleepscreen_close
        Screensaver._streaksleepscreen_close = nil
        if close then pcall(close) end
        return result
    end
end

local function patchScreensaverMenu()
    if _G._streaksleepscreen_menu_patched then return end
    _G._streaksleepscreen_menu_patched = true
    local originalDofile = dofile
    _G.dofile = function(path, ...)
        local result = originalDofile(path, ...)
        if type(path) ~= "string" or not path:match("ui/elements/screensaver_menu%.lua$")
                or type(result) ~= "table" then return result end
        local entry = {
            text = _("Streak sleep screen"),
            keep_menu_open = true,
            radio = true,
            checked_func = function() return G_reader_settings:readSetting(SETTING) == SCREEN_TYPE end,
            callback = function() G_reader_settings:saveSetting(SETTING, SCREEN_TYPE) end,
        }
        for _, parent in ipairs(result) do
            local items = type(parent) == "table" and parent.sub_item_table
            if type(items) == "table" then
                local insert_at
                for i, item in ipairs(items) do
                    if type(item) == "table" and item.radio and item.separator then
                        insert_at = i
                        break
                    end
                end
                if insert_at then table.insert(items, insert_at, entry); return result end
            end
        end
        table.insert(result, entry)
        return result
    end
end

local StreakSleepScreen = WidgetContainer:extend{ name = "streaksleepscreen", is_doc_only = false }

function StreakSleepScreen:init()
    patchScreensaver()
    patchScreensaverMenu()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
    self:onDispatcherRegisterActions()
end

function StreakSleepScreen:onDispatcherRegisterActions()
    Dispatcher:registerAction("streak_sleep_screen_toggle", {
        category = "none", event = "ToggleStreakSleepScreen",
        title = _("Use streak sleep screen"), general = true,
    })
end

function StreakSleepScreen:addToMainMenu(menu_items)
    menu_items.streak_sleep_screen = {
        text = _("Streak sleep screen"),
        checked_func = function() return G_reader_settings:readSetting(SETTING) == SCREEN_TYPE end,
        callback = function()
            if G_reader_settings:readSetting(SETTING) == SCREEN_TYPE then
                G_reader_settings:saveSetting(SETTING, "disable")
            else
                G_reader_settings:saveSetting(SETTING, SCREEN_TYPE)
            end
        end,
    }
end

function StreakSleepScreen:onToggleStreakSleepScreen()
    if G_reader_settings:readSetting(SETTING) == SCREEN_TYPE then
        G_reader_settings:saveSetting(SETTING, "disable")
    else
        G_reader_settings:saveSetting(SETTING, SCREEN_TYPE)
    end
    return true
end

function StreakSleepScreen:onSuspend()
    if G_reader_settings:readSetting(SETTING) ~= SCREEN_TYPE or self._screen then return end
    if Device:hasEinkScreen() then
        Screen:clear()
        Screen:refreshFull(0, 0, Screen:getWidth(), Screen:getHeight())
    end
    local flags, streak = readWeek(self.ui)
    local cover = loadCover(self.ui)
    self._screen = StreakScreen:new{
        flags = flags, streak = streak, cover = cover,
        width = Screen:getWidth(), height = Screen:getHeight(),
    }
    UIManager:show(self._screen, "full")
    raiseCoreWidgets()
    UIManager:forceRePaint()
    local Screensaver = require("ui/screensaver")
    Screensaver._streaksleepscreen_close = function() self:_closeScreen() end
end

function StreakSleepScreen:_closeScreen()
    local screen = self._screen
    self._screen = nil
    local Screensaver = require("ui/screensaver")
    Screensaver._streaksleepscreen_close = nil
    if screen then pcall(function() UIManager:close(screen) end) end
end

function StreakSleepScreen:onResume()
    local Screensaver = require("ui/screensaver")
    if self._screen and not (Screensaver.screensaver_widget or Screensaver.screensaver_lock_widget
            or Screensaver.delayed_close) then
        self:_closeScreen()
    end
end

return StreakSleepScreen
