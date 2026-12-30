-- Vitals Desk: a desk clock for KOReader that follows the Vitals app.
local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Data = require("vd_data")
local Screen = require("vd_screen")
local Sync = require("vd_sync")

local DEFAULTS = {
    rotation = 1, level = 0, h24 = false, seconds = true, countdown = false, follow = true,
    clock_style = "block", timer_style = "bar", alerts = true, alert_dark = true, task_alerts = true, clean = 15, wipe = 30, autostart = false,
    messages_on = true, message_change = "hour", swipe = {},
    messages = {
        { text = "One chapter at a time. You only have to do the next one.", on = true },
        { text = "You have done harder days than this.", on = true },
        { text = "Finish the video, then take the break.", on = true },
        { text = "Every QBank question is one less surprise.", on = true },
    },
    layouts = {
        { name = "Study desk", panels = { { kind = "clock", x = 0, y = 0, w = 6, h = 4 }, { kind = "timer", x = 0, y = 4, w = 6, h = 6 },
            { kind = "message", x = 0, y = 10, w = 6, h = 2 }, { kind = "calendar", x = 6, y = 0, w = 6, h = 12 } } },
        { name = "Clock and plan", panels = { { kind = "clock", x = 0, y = 0, w = 5, h = 4 }, { kind = "exam", x = 0, y = 4, w = 5, h = 3 },
            { kind = "goals", x = 0, y = 7, w = 5, h = 3 }, { kind = "message", x = 0, y = 10, w = 5, h = 2 },
            { kind = "tasks", x = 5, y = 0, w = 7, h = 6 }, { kind = "subjects", x = 5, y = 6, w = 7, h = 6 } } },
    },
}

local Store = {}
function Store:load()
    if self.s then return self end
    local dir = DataStorage:getSettingsDir()
    self.file = LuaSettings:open(dir .. "/vitalsdesk.lua")
    self.cache_path = dir .. "/vitalsdesk-cache.json"
    self.s = self.file:readSetting("settings") or {}
    for k, v in pairs(DEFAULTS) do if self.s[k] == nil then self.s[k] = v end end
    return self
end
-- An address and key put on the Kindle over USB: read once, then the file goes.
function Store:import(path)
    local f = io.open(path, "r")
    if not f then return end
    local text = f:read("*a"):gsub("^\239\187\191", "")
    f:close()
    local lines = {}
    for l in text:gmatch("[^\r\n]+") do
        l = l:gsub("^%s+", ""):gsub("%s+$", "")
        if l ~= "" then lines[#lines + 1] = l end
    end
    local to = Sync.address(lines[1])
    if to and lines[2] and #lines[2] >= 16 then
        self.s.address, self.s.key = to.text, lines[2]
        self:save()
        os.remove(path)
        os.remove(self.cache_path)
    end
end
function Store:save()
    self.file:saveSetting("settings", self.s)
    self.file:flush()
end
function Store:cache()
    local f = io.open(self.cache_path, "r")
    if not f then return {} end
    local text = f:read("*a")
    f:close()
    local ok, c = pcall(function() return Data.clean(require("json").decode(text)) end)
    return ok and type(c) == "table" and { feed = c.feed, active = c.active, items = c.items, names = c.names, seq = c.seq, own = c.own, skew = c.skew } or {}
end
function Store:save_cache(v)
    local ok, text = pcall(function()
        return require("json").encode({ feed = v.feed, active = v.active, items = v.items, names = v.names, seq = v.seq, own = v.own, skew = v.skew })
    end)
    if not ok then return end
    local f = io.open(self.cache_path .. ".new", "w")
    if not f then return end
    f:write(text)
    f:close()
    os.rename(self.cache_path .. ".new", self.cache_path)
end

local shown, started

local VitalsDesk = WidgetContainer:extend{ name = "vitalsdesk", is_doc_only = false }

function VitalsDesk:init()
    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    if not started then
        started = true
        local s = Store:load().s
        if s.autostart or s.reopen then
            if s.reopen then s.reopen = nil; Store:save() end
            UIManager:scheduleIn(1, function() self:onShowVitalsDesk() end)
        end
    end
end

function VitalsDesk:onDispatcherRegisterActions()
    Dispatcher:registerAction("vitals_desk", { category = "none", event = "ShowVitalsDesk", title = "Vitals Desk", general = true })
end

function VitalsDesk:addToMainMenu(items)
    items.vitals_desk = { text = "Vitals Desk", sorting_hint = "tools", callback = function() self:onShowVitalsDesk() end }
end

function VitalsDesk:onShowVitalsDesk()
    for _, w in ipairs(UIManager._window_stack or {}) do if w.widget == shown then return true end end
    Store:load():import(DataStorage:getSettingsDir() .. "/vitalsdesk.txt")
    shown = Screen:new{ store = Store }
    UIManager:show(shown)
    return true
end

return VitalsDesk
