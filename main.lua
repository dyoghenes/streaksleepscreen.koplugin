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
local RenderImage = require("ui/renderimage")
local logger = require("logger")
local _ = require("gettext")

local Screen = Device.screen
local SCREEN_TYPE = "streaksleepscreen"
local SETTING = "screensaver_type"
local SETTINGS_PREFIX = "streaksleepscreen_"
local DEFAULT_DAY_RADIUS = 12
local DEFAULT_CARD_RADIUS = 24
local DEFAULT_DAY_GAP = 8
local DEFAULT_DAY_FONT_SIZE = 24
local DEFAULT_STREAK_FONT_SIZE = 24
local DEFAULT_CARD_BORDER = 2
local DEFAULT_CARD_POSITION = "bottom"
local DEFAULT_CARD_TYPE = "overlay"
local DEFAULT_BACKGROUND_COLOR = "black"
local DEFAULT_WEEKEND_GREY = 25
local DEFAULT_CURRENT_DAY_GREY = 75
local DEFAULT_STREAK_ICON = "fire"
local WEEKDAY_LABELS = {
    _("Su"), _("Mo"), _("Tu"), _("We"), _("Th"), _("Fr"), _("Sa"),
}

local function readSetting(name, default)
    local value = G_reader_settings:readSetting(SETTINGS_PREFIX .. name)
    if type(value) ~= "number" and type(value) ~= "string" then return default end
    return value
end

local function readNumberSetting(name, default, minimum, maximum)
    local value = readSetting(name, default)
    if type(value) ~= "number" then return default end
    return math.max(minimum, math.min(maximum, math.floor(value)))
end

local function localMidnight(offset)
    local now = os.date("*t")
    return os.time{
        year = now.year, month = now.month, day = now.day + offset,
        hour = 0, min = 0, sec = 0,
    }
end

-- Match Reading Insights' current-streak start and consecutive-day rules.
local function isConsecutiveDay(previous_day, current_day)
    local year, month, day = previous_day:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not year then return false end
    local previous_time = os.time{
        year = tonumber(year), month = tonumber(month), day = tonumber(day),
    }
    return current_day == os.date("%Y-%m-%d", previous_time - 86400)
end

local function currentDayStreak(reading_days)
    local today = os.date("%Y-%m-%d")
    local yesterday = os.date("%Y-%m-%d", os.time() - 86400)
    if reading_days[1] ~= today and reading_days[1] ~= yesterday then return 0 end

    local streak = 1
    for i = 2, #reading_days do
        if not isConsecutiveDay(reading_days[i - 1], reading_days[i]) then break end
        streak = streak + 1
    end
    return streak
end

-- Use calendar-day arithmetic for the seven displayed flags to handle DST.
local function readWeek(ui)
    local flags = {}
    local dates = {}
    local weekdays = {}
    local weekday_indices = {}
    local reading_days = {}
    for i = 1, 7 do
        local timestamp = localMidnight(i - 7)
        local day = os.date("%Y-%m-%d", timestamp)
        dates[i] = day
        flags[i] = false
        weekday_indices[i] = tonumber(os.date("%w", timestamp)) + 1
        weekdays[i] = WEEKDAY_LABELS[weekday_indices[i]]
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
            stmt = conn:prepare(
                "SELECT DISTINCT date(start_time, 'unixepoch', 'localtime') AS day " ..
                "FROM page_stat ORDER BY day DESC")
            if not stmt then error("could not prepare reading-days query") end
            for row in stmt:rows() do
                local day = row[1]
                if day then
                    reading_days[#reading_days + 1] = day
                    for i = 1, 7 do
                        if day == dates[i] then flags[i] = true; break end
                    end
                end
            end
        end)
        if stmt then pcall(function() stmt:close() end) end
        pcall(function() conn:close() end)
        if not query_ok then error(query_err) end
    end)
    if not ok then logger.warn("StreakSleepScreen: reading history query failed:", tostring(err)) end

    return flags, currentDayStreak(reading_days), weekdays, weekday_indices, dates[7]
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

local StreakScreen = Widget:extend{
    cover = nil, flags = nil, weekdays = nil, streak = 0, width = 0, height = 0,
}

function StreakScreen:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

local StreakContent = Widget:extend{}

function StreakContent:getSize()
    return Geom:new{ w = self.panel_width, h = self.panel_height }
end

local function streakCaption(streak, is_today_read, icon)
    local text = tostring(streak) .. (streak == 1 and " day streak" or " days streak")
    if not is_today_read then return text end
    local icon_text = icon == "checkmark" and "✓" or "🔥"
    return icon_text .. " " .. text
end

function StreakContent:paintTo(target, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.panel_width, h = self.panel_height }
    local meter_x = x + math.floor((self.panel_width - self.meter_width) / 2)
    local label_y = y + self.padding_y

    for i = 1, 7 do
        local day_x = meter_x + (i - 1) * (self.day_size + self.day_gap)
        local label_size = self.weekday_labels[i]:getSize()
        local day_fill = self.card_color
        local day_color = self.foreground_color
        local grey_percentage
        if i == 7 then
            grey_percentage = self.current_day_grey
        elseif self.weekday_indices[i] == 1 or self.weekday_indices[i] == 7 then
            grey_percentage = self.weekend_grey
        end
        if grey_percentage then
            day_fill = Blitbuffer.gray(grey_percentage / 100)
            if grey_percentage >= 50 then
                day_color = Blitbuffer.COLOR_WHITE
            end
        end

        target:paintRect(day_x, label_y, self.day_size, self.label_height, self.card_color)
        self.weekday_labels[i].fgcolor = self.foreground_color
        self.weekday_labels[i]:paintTo(target,
            day_x + math.floor((self.day_size - label_size.w) / 2),
            label_y + math.floor((self.label_height - label_size.h) / 2))
        local day_y = label_y + self.label_height + self.label_gap
        target:paintRoundedRect(day_x, day_y, self.day_size, self.day_size, day_fill, self.day_radius)
        target:paintBorder(day_x, day_y, self.day_size, self.day_size,
            math.max(1, math.floor(self.day_size * 0.04)), day_color, self.day_radius)
        local symbol = TextWidget:new{
            text = self.flags[i] and "✓" or "–",
            face = self.day_face,
            bold = true,
            fgcolor = day_color,
        }
        local symbol_size = symbol:getSize()
        symbol:paintTo(target,
            day_x + math.floor((self.day_size - symbol_size.w) / 2),
            day_y + math.floor((self.day_size - symbol_size.h) / 2))
        symbol:free()
    end

    local caption_y = y + self.padding_y + self.meter_height + self.caption_gap
    local caption_x = x + self.padding_x
    local caption_width = self.panel_width - 2 * self.padding_x
    target:paintRect(caption_x, caption_y, caption_width, self.caption_height, self.card_color)
    local caption = TextWidget:new{
        text = streakCaption(self.streak, self.flags[7], self.streak_icon),
        face = self.streak_face,
        bold = true,
        fgcolor = self.foreground_color,
    }
    local caption_size = caption:getSize()
    caption:paintTo(target,
        x + math.floor((self.panel_width - caption_size.w) / 2), caption_y)
    caption:free()
    local meter_left = math.floor((self.panel_width - self.meter_width) / 2)
    local refresh_left = math.min(meter_left, self.padding_x)
    local refresh_right = math.max(meter_left + self.meter_width, self.panel_width - self.padding_x)
    self.refresh_dimen = Geom:new{
        x = x + refresh_left,
        y = label_y,
        w = refresh_right - refresh_left,
        h = self.meter_height + self.caption_gap + self.caption_height,
    }
end

function StreakContent:onCloseWidget()
    for _, label in ipairs(self.weekday_labels or {}) do
        label:free()
    end
end

function StreakScreen:updateStreakData(flags, streak, weekdays, weekday_indices, today_date)
    self.today_date = today_date
    self.content_widget.flags = flags
    self.content_widget.streak = streak
    self.content_widget.weekdays = weekdays
    self.content_widget.weekday_indices = weekday_indices
    for i = 1, 7 do
        self.content_widget.weekday_labels[i]:setText(weekdays[i])
    end
end

function StreakScreen:refreshStreakContent()
    local content = self.content_widget
    if not content or not content.dimen then return end
    UIManager:widgetRepaint(content, content.dimen.x, content.dimen.y)
    UIManager:setDirty(nil, "ui", content.refresh_dimen)
end

function StreakScreen:paintTo(target, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    local is_dark = Screen.night_mode
    local background_color = readSetting("background_color", DEFAULT_BACKGROUND_COLOR)
    if background_color ~= "white" then background_color = DEFAULT_BACKGROUND_COLOR end
    local background_value = background_color == "white" and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
    local card_type = readSetting("card_type", DEFAULT_CARD_TYPE)
    if card_type ~= "inline" then card_type = DEFAULT_CARD_TYPE end
    local card_color = card_type == "inline" and background_value
        or (is_dark and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE)
    local foreground_color = card_color == Blitbuffer.COLOR_BLACK
        and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK
    target:paintRect(x, y, self.width, self.height,
        background_value)

    local streak_icon = readSetting("streak_icon", DEFAULT_STREAK_ICON)
    if streak_icon ~= "checkmark" then streak_icon = DEFAULT_STREAK_ICON end
    local streak_text = streakCaption(self.streak, self.flags[7], streak_icon)
    local day_font_size = readNumberSetting("day_font_size", DEFAULT_DAY_FONT_SIZE, 8, 48)
    local streak_font_size = readNumberSetting("streak_font_size", DEFAULT_STREAK_FONT_SIZE, 8, 48)
    local face = Font:getFace("infofont", day_font_size)
    local weekday_face = Font:getFace("smallinfofont", day_font_size)
    local streak_face = Font:getFace("infofont", streak_font_size)
    local caption = TextWidget:new{ text = streak_text, face = streak_face, bold = true, fgcolor = foreground_color }
    local caption_size = caption:getSize()
    local pad = math.max(12, math.floor(self.width * 0.025))
    local card_padding_x = readNumberSetting("card_padding_x", pad, 0, 200)
    local card_padding_y = readNumberSetting("card_padding_y", pad, 0, 200)
    local day_gap = readNumberSetting("day_gap", DEFAULT_DAY_GAP, 0, 50)
    local day_radius_setting = readNumberSetting("day_radius", DEFAULT_DAY_RADIUS, 0, 100)
    local card_radius_setting = readNumberSetting("card_radius", DEFAULT_CARD_RADIUS, 0, 100)
    local card_border = readNumberSetting("card_border", DEFAULT_CARD_BORDER, 0, 10)
    local card_position = readSetting("card_position", DEFAULT_CARD_POSITION)
    if card_position ~= "top" then card_position = "bottom" end
    local weekday_labels = {}
    local weekday_indices = {}
    local weekday_label_height = 0
    for i = 1, 7 do
        weekday_labels[i] = TextWidget:new{
            text = self.weekdays[i],
            face = weekday_face,
            bold = true,
            fgcolor = foreground_color,
        }
        local label_size = weekday_labels[i]:getSize()
        weekday_label_height = math.max(weekday_label_height, label_size.h)
        weekday_indices[i] = self.weekday_indices[i]
    end
    local day_sample = TextWidget:new{ text = "✓", face = face, bold = true }
    local symbol_height = day_sample:getSize().h
    day_sample:free()
    local max_day_size = math.floor((self.width - 2 * pad - 6 * day_gap) / 7)
    local day_size = math.max(1, math.min(math.max(24, symbol_height + 8), max_day_size))
    local meter_width = 7 * day_size + 6 * day_gap
    local weekday_label_gap = math.max(2, math.floor(day_size * 0.08))
    local meter_height = weekday_label_height + weekday_label_gap + day_size
    local gap = math.max(4, math.floor(meter_height * 0.2))
    local panel_h = meter_height + caption_size.h + gap + card_padding_y * 2
    local panel_margin = math.max(12, pad)
    local panel_y
    if card_position == "top" then
        panel_y = y + panel_margin
    else
        panel_y = y + self.height - panel_h - panel_margin
    end
    local panel_w = card_type == "inline" and self.width
        or math.min(self.width - 2 * pad, math.max(meter_width, caption_size.w) + 2 * card_padding_x)
    local panel_x = x + math.floor((self.width - panel_w) / 2)
    local cover_x, cover_y, cover_width, cover_height = x, y, self.width, self.height
    if card_type == "inline" then
        cover_y = y + panel_margin
        cover_height = self.height - 2 * panel_margin - panel_h
        if card_position == "top" then
            panel_y = cover_y
            cover_y = panel_y + panel_h
        else
            panel_y = y + self.height - panel_h - panel_margin
        end
        cover_height = math.max(1, cover_height)
    end
    if self.cover then
        local cw, ch = self.cover:getWidth(), self.cover:getHeight()
        if cw > 0 and ch > 0 then
            local scale = math.min(cover_width / cw, cover_height / ch)
            local dw = math.max(1, math.floor(cw * scale))
            local dh = math.max(1, math.floor(ch * scale))
            local dx = math.floor((cover_width - dw) / 2)
            local dy = math.floor((cover_height - dh) / 2)
            local scaled_cover = RenderImage:scaleBlitBuffer(self.cover, dw, dh)
            target:blitFrom(scaled_cover, cover_x + dx, cover_y + dy, 0, 0, dw, dh)
            if is_dark then target:invertRect(cover_x + dx, cover_y + dy, dw, dh) end
            scaled_cover:free()
        end
    end
    local card_radius = card_type == "inline" and 0
        or math.min(card_radius_setting, math.floor(math.min(panel_w, panel_h) / 2))
    target:paintRoundedRect(panel_x, panel_y, panel_w, panel_h, card_color, card_radius)
    if card_type ~= "inline" and card_border > 0 then
        target:paintBorder(panel_x, panel_y, panel_w, panel_h,
            card_border, foreground_color, card_radius)
    end
    self.content_widget = StreakContent:new{
        flags = self.flags,
        weekdays = self.weekdays,
        weekday_indices = weekday_indices,
        streak = self.streak,
        streak_icon = streak_icon,
        panel_width = panel_w,
        panel_height = panel_h,
        meter_width = meter_width,
        meter_height = meter_height,
        day_size = day_size,
        day_gap = day_gap,
        day_radius = math.min(day_radius_setting, math.floor(day_size / 2)),
        label_height = weekday_label_height,
        label_gap = weekday_label_gap,
        padding_x = card_padding_x,
        padding_y = card_padding_y,
        caption_gap = gap,
        caption_height = caption_size.h,
        card_color = card_color,
        foreground_color = foreground_color,
        day_face = face,
        streak_face = streak_face,
        weekday_labels = weekday_labels,
        weekend_grey = readNumberSetting("weekend_grey", DEFAULT_WEEKEND_GREY, 0, 100),
        current_day_grey = readNumberSetting("current_day_grey", DEFAULT_CURRENT_DAY_GREY, 0, 100),
    }
    self.content_widget:paintTo(target, panel_x, panel_y)
    caption:free()
end

function StreakScreen:onCloseWidget()
    if self.content_widget then
        self.content_widget:onCloseWidget()
        self.content_widget = nil
    end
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

local function createStreakSettingsMenuItems()
    return {
        {
            text = _("Day streak corner radius"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Day streak corner radius"),
                    value = readNumberSetting("day_radius", DEFAULT_DAY_RADIUS, 0, 100),
                    value_min = 0,
                    value_max = 100,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "px",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "day_radius", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Card corner radius"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Card corner radius"),
                    value = readNumberSetting("card_radius", DEFAULT_CARD_RADIUS, 0, 100),
                    value_min = 0,
                    value_max = 100,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "px",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "card_radius", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Distance between day streaks"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Distance between day streaks"),
                    value = readNumberSetting("day_gap", DEFAULT_DAY_GAP, 0, 50),
                    value_min = 0,
                    value_max = 50,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "px",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "day_gap", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Day font size"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Day font size"),
                    value = readNumberSetting("day_font_size", DEFAULT_DAY_FONT_SIZE, 8, 48),
                    value_min = 8,
                    value_max = 48,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "pt",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "day_font_size", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Streak font size"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Streak font size"),
                    value = readNumberSetting("streak_font_size", DEFAULT_STREAK_FONT_SIZE, 8, 48),
                    value_min = 8,
                    value_max = 48,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "pt",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "streak_font_size", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Card border width"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Card border width"),
                    value = readNumberSetting("card_border", DEFAULT_CARD_BORDER, 0, 10),
                    value_min = 0,
                    value_max = 10,
                    value_step = 1,
                    value_hold_step = 2,
                    unit = "px",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "card_border", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Card position"),
            sub_item_table = {
                {
                    text = _("Top"),
                    checked_func = function()
                        return readSetting("card_position", DEFAULT_CARD_POSITION) == "top"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "card_position", "top")
                    end,
                },
                {
                    text = _("Bottom"),
                    checked_func = function()
                        return readSetting("card_position", DEFAULT_CARD_POSITION) == "bottom"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "card_position", "bottom")
                    end,
                },
            },
        },
        {
            text = _("Card type"),
            sub_item_table = {
                {
                    text = _("Overlay"),
                    checked_func = function()
                        return readSetting("card_type", DEFAULT_CARD_TYPE) == "overlay"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "card_type", "overlay")
                    end,
                },
                {
                    text = _("Inline"),
                    checked_func = function()
                        return readSetting("card_type", DEFAULT_CARD_TYPE) == "inline"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "card_type", "inline")
                    end,
                },
            },
        },
        {
            text = _("Background color"),
            sub_item_table = {
                {
                    text = _("Black"),
                    checked_func = function()
                        return readSetting("background_color", DEFAULT_BACKGROUND_COLOR) == "black"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "background_color", "black")
                    end,
                },
                {
                    text = _("White"),
                    checked_func = function()
                        return readSetting("background_color", DEFAULT_BACKGROUND_COLOR) == "white"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "background_color", "white")
                    end,
                },
            },
        },
        {
            text = _("Card left/right margin"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                local default_margin = math.max(12, math.floor(Screen:getWidth() * 0.025))
                UIManager:show(SpinWidget:new{
                    title_text = _("Card left/right margin"),
                    value = readNumberSetting("card_padding_x", default_margin, 0, 200),
                    value_min = 0,
                    value_max = 200,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "px",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "card_padding_x", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Card top/bottom margin"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                local default_margin = math.max(12, math.floor(Screen:getWidth() * 0.025))
                UIManager:show(SpinWidget:new{
                    title_text = _("Card top/bottom margin"),
                    value = readNumberSetting("card_padding_y", default_margin, 0, 200),
                    value_min = 0,
                    value_max = 200,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "px",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "card_padding_y", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Weekend color"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Weekend gray percentage"),
                    info_text = _("Gray level for Saturday and Sunday day boxes."),
                    value = readNumberSetting("weekend_grey", DEFAULT_WEEKEND_GREY, 0, 100),
                    value_min = 0,
                    value_max = 100,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "%",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "weekend_grey", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Current day color"),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Current day gray percentage"),
                    info_text = _("Gray level for today's day box."),
                    value = readNumberSetting("current_day_grey", DEFAULT_CURRENT_DAY_GREY, 0, 100),
                    value_min = 0,
                    value_max = 100,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "%",
                    callback = function(spin)
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "current_day_grey", spin.value)
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                })
            end,
        },
        {
            text = _("Streak icon"),
            sub_item_table = {
                {
                    text = _("Fire"),
                    checked_func = function()
                        return readSetting("streak_icon", DEFAULT_STREAK_ICON) == "fire"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "streak_icon", "fire")
                    end,
                },
                {
                    text = _("Checkmark"),
                    checked_func = function()
                        return readSetting("streak_icon", DEFAULT_STREAK_ICON) == "checkmark"
                    end,
                    callback = function()
                        G_reader_settings:saveSetting(SETTINGS_PREFIX .. "streak_icon", "checkmark")
                    end,
                },
            },
        },
    }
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
        local inserted = false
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
                if insert_at then
                    table.insert(items, insert_at, entry)
                    inserted = true
                    break
                end
            end
        end
        if not inserted then table.insert(result, entry) end
        local settings_entry = {
            text = _("Streak sleep screen settings"),
            sub_item_table = createStreakSettingsMenuItems(),
        }
        local settings_insert_at
        for i, item in ipairs(result) do
            if type(item) == "table" and item.text == _("Wallpaper") then
                settings_insert_at = i + 1
                break
            end
        end
        table.insert(result, settings_insert_at or (#result + 1), settings_entry)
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
        sorting_hint = "more_tools",
        checked_func = function() return G_reader_settings:readSetting(SETTING) == SCREEN_TYPE end,
        callback = function() self:onToggleStreakSleepScreen() end,
    }
    menu_items.streak_sleep_screen_settings = {
        text = _("Streak sleep screen settings"),
        sorting_hint = "more_tools",
        sub_item_table = createStreakSettingsMenuItems(),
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

local function secondsUntilDailyContentRefresh()
    local now = os.time()
    local date = os.date("*t", now)
    local target = os.time{
        year = date.year, month = date.month, day = date.day,
        hour = 0, min = 1, sec = 0,
    }
    if target <= now then
        target = os.time{
            year = date.year, month = date.month, day = date.day + 1,
            hour = 0, min = 1, sec = 0,
        }
    end
    return math.max(1, os.difftime(target, now))
end

function StreakSleepScreen:_refreshStreakContent()
    local screen = self._screen
    if not screen or screen.today_date == os.date("%Y-%m-%d") then return end
    local flags, streak, weekdays, weekday_indices, today_date = readWeek(self.ui)
    screen:updateStreakData(flags, streak, weekdays, weekday_indices, today_date)
    screen:refreshStreakContent()
end

function StreakSleepScreen:_scheduleDailyContentRefresh()
    if not self._screen then return end
    if self._daily_refresh_action then
        UIManager:unschedule(self._daily_refresh_action)
    else
        self._daily_refresh_action = function()
            if not self._screen then return end
            self:_refreshStreakContent()
            self:_scheduleDailyContentRefresh()
        end
    end
    UIManager:scheduleIn(secondsUntilDailyContentRefresh(), self._daily_refresh_action)
end

function StreakSleepScreen:onSuspend()
    if G_reader_settings:readSetting(SETTING) ~= SCREEN_TYPE or self._screen then return end
    if Device:hasEinkScreen() then
        Screen:clear()
        Screen:refreshFull(0, 0, Screen:getWidth(), Screen:getHeight())
    end
    local flags, streak, weekdays, weekday_indices, today_date = readWeek(self.ui)
    local cover = loadCover(self.ui)
    self._screen = StreakScreen:new{
        flags = flags, streak = streak, weekdays = weekdays,
        weekday_indices = weekday_indices, today_date = today_date, cover = cover,
        width = Screen:getWidth(), height = Screen:getHeight(),
    }
    UIManager:show(self._screen, "full")
    raiseCoreWidgets()
    UIManager:forceRePaint()
    self:_scheduleDailyContentRefresh()
    local Screensaver = require("ui/screensaver")
    Screensaver._streaksleepscreen_close = function() self:_closeScreen() end
end

function StreakSleepScreen:_closeScreen()
    local screen = self._screen
    self._screen = nil
    if self._daily_refresh_action then
        UIManager:unschedule(self._daily_refresh_action)
        self._daily_refresh_action = nil
    end
    local Screensaver = require("ui/screensaver")
    Screensaver._streaksleepscreen_close = nil
    if screen then pcall(function() UIManager:close(screen) end) end
end

function StreakSleepScreen:onResume()
    local Screensaver = require("ui/screensaver")
    if self._screen and not (Screensaver.screensaver_widget or Screensaver.screensaver_lock_widget
            or Screensaver.delayed_close) then
        self:_closeScreen()
    elseif self._screen then
        self:_refreshStreakContent()
        self:_scheduleDailyContentRefresh()
    end
end

return StreakSleepScreen
