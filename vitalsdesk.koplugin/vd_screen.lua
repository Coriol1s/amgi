-- The clock on screen: windows, swipes, the menu, alerts, and keeping it all up to date.
local BB = require("ffi/blitbuffer")
local D = require("vd_draw")
local Data = require("vd_data")
local Device = require("device")
local Faces = require("vd_faces")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local PluginShare = require("pluginshare")
local Sync = require("vd_sync")
local UIManager = require("ui/uimanager")
local W = require("vd_windows")
local logger = require("logger")
local INK, PAPER, MID, SOFT, TINT = D.INK, D.PAPER, D.MID, D.SOFT, D.TINT
local floor, min, max, abs = math.floor, math.min, math.max, math.abs
local Screen = Device.screen

-- The screen's own ghost-free mode where it has one, without KOReader's habit of
-- turning every sixth one into a flash. Never "fast" for digits: it leaves their edges behind.
local SOFT_MODE = Screen.refreshNoMergePartial and "[partial]" or "ui"
local GRACE = 90            -- an alert this late is left out
local ALERT_SECS = 180      -- an alert closes itself
local DAY_BACK = 120        -- another day in the calendar goes back to today
local IDLE_MENU = 60        -- the menu closes itself

local S = InputContainer:extend{ name = "vitalsdesk_screen", covers_fullscreen = true, modal = false }

-- ------------------------------------------------------------------ start and stop

function S:init()
    self.s = self.store.s
    self.v = Data.new(self.store:cache())
    self.old_rotation = Screen:getRotationMode()
    self.page = "clock"
    self.sheets = {}
    self.told = {}
    self.touched_digits = {}
    self.last_flash = os.time()
    Screen:setRotationMode(self.s.rotation)
    self:size()
    self:awake(true)
    if self.s.light then   -- version 1.0.0 kept the Kindle's own steps
        self.s.level = min(10, math.ceil(self.s.light * 10 / (Device:getPowerDevice().fl_max or 24)))
        self.s.light = nil
    end
    self:light(self.s.level)
    self:connect()
    self.tick = function() self:onTick() end
    -- Tasks that began before the clock was opened are no news.
    self.checked = self.v:now()
end

function S:size()
    self.W, self.H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.W, h = self.H }
end

function S:onShow()
    UIManager:setDirty(self, "full")
    self:follow(nil)
    self:schedule()
end

function S:awake(on)
    PluginShare.pause_auto_suspend = on
    PluginShare.keepalive = on
    if Device:isKindle() then os.execute("lipc-set-prop com.lab126.powerd preventScreenSaver " .. (on and 1 or 0)) end
end

-- Brightness from 0 (off) to 10 (the Kindle's brightest).
function S:light(level)
    if not Device:hasFrontlight() then return end
    local power = Device:getPowerDevice()
    local n = level > 0 and max(1, floor(level * (power.fl_max or 24) / 10 + 0.5)) or 0
    self.old_light = self.old_light or { on = power:isFrontlightOn(), n = power:frontlightIntensity() }
    power:setIntensity(n)
end

function S:connect()
    if self.sync then self.sync:stop(); self.sync = nil end
    self.error, self.online = nil, false
    if not self.s.address or not self.s.key then return end
    pcall(function()
        local Net = require("ui/network/manager")
        if not Net:isWifiOn() then Net:turnOnWifi() end
    end)
    self.sync = Sync.start(self.s.address, self.s.key, self.v.seq)
end

function S:status(short)
    if not self.s.address or not self.s.key then return short and "Vitals isn't connected yet." or "Vitals isn't connected yet. Tap for the menu, then Settings, then Connect to Vitals." end
    if self.online then return "Connected to Vitals." end
    if self.error then
        local e = self.error
        local plain = e:find("key was not accepted", 1, true) and "The relay didn't accept the sync key. Check it in Settings."
            or (e:find("not found", 1, true) or e:find("nreachable", 1, true) or e:find("resolution", 1, true)) and "No internet, or the relay address is wrong."
            or e:find("certificate", 1, true) and "The secure connection failed. Check this Kindle's date and time."
            or "Can't reach the relay (" .. e:gsub("^.-:%d+: ", "") .. ")."
        return plain .. " It keeps trying."
    end
    return "Connecting to Vitals…"
end

function S:onCloseWidget()
    UIManager:unschedule(self.tick)
    if self.flash_step then UIManager:unschedule(self.flash_step) end
    if self.sync then self.sync:stop(); self.sync = nil end
    if self.job then self.job:stop(); self.job = nil end
    self.store:save_cache(self.v)
    self.store:save()
    self:awake(false)
    if self.old_light then
        local power = Device:getPowerDevice()
        if self.old_light.on then power:setIntensity(self.old_light.n) else power:turnOffFrontlight() end
    end
    Screen:setRotationMode(self.old_rotation)
    UIManager:setDirty("all", "full")
end

function S:onSuspend() UIManager:unschedule(self.tick) end
function S:onResume()
    self:awake(true)
    self:light(self.s.level)
    UIManager:setDirty(self, "full")
    self:schedule()
end
-- KOReader asks open windows to close when it quits.
function S:onClose() UIManager:close(self); return true end

-- ------------------------------------------------------------------ keeping time

function S:schedule()
    UIManager:unschedule(self.tick)
    local _, frac = math.modf(require("socket").gettime())
    UIManager:scheduleIn(1.02 - frac, self.tick)
end

function S:on_top()
    local stack = UIManager._window_stack
    return stack and #stack > 0 and stack[#stack].widget == self
end

function S:onTick()
    local ok, why = xpcall(function() self:update() end, debug.traceback)
    if not ok then logger.warn("vitalsdesk:", why) end
    self:schedule()
end

function S:update()
    local changed = false
    if self.sync then
        for _, m in ipairs(self.sync:poll()) do
            if m.error then
                changed = changed or self.online or self.error ~= m.error
                self.error, self.online = m.error, false
            else
                local before = self.v:timer()
                self.v:take(m)
                changed = true
                self.error, self.online = nil, true
                self:follow(before)
                self.unsaved = true
            end
        end
        if not self.sync:alive() then self:connect() end
    end
    local now = self.v:now()
    self:check_alerts(now)
    local own = self.v:timer(now)
    if self.playing and not own then self:follow({ id = self.playing }) end
    self.playing = own and own.id
    if self.day and now - (self.day_at or now) > DAY_BACK then self.day = nil; changed = true end
    if #self.sheets > 0 and self.sheets[#self.sheets].brief and os.time() - self.touched > IDLE_MENU then self.sheets = {}; changed = true end
    if not self:on_top() then self.stale = self.stale or changed; return end
    local minute = floor(now / 60)
    if changed or self.stale or minute ~= self.minute then
        if minute ~= self.minute and #self.sheets > 0 and not changed and not self.sheets[1].brief then return end
        self.stale = false
        local clean = self.s.clean > 0 and os.time() - self.last_flash >= self.s.clean * 60
        self:redraw(clean and "full" or "ui")
        if self.unsaved and os.time() - (self.saved or 0) > 900 then
            self.saved, self.unsaved = os.time(), false
            self.store:save_cache(self.v)
        end
    elseif #self.sheets == 0 and not self.alert and self.s.seconds then
        for _, t in ipairs(self.ticks or {}) do
            local s = t.digits(now)
            if #s ~= #t.last then return self:redraw("ui") end
            if s ~= t.last then
                for _, r in ipairs(t.paint(s, t.last)) do
                    self.touched_digits[r.x .. "/" .. r.y] = r
                    UIManager:setDirty(nil, SOFT_MODE, Geom:new(r))
                end
                t.last = s
            end
        end
        -- What still builds up goes with a short blink of the digits that changed.
        if os.time() - (self.wiped or 0) >= self.s.wipe then
            self.wiped = os.time()
            for _, r in pairs(self.touched_digits) do UIManager:setDirty(nil, "full", Geom:new(r)) end
            self.touched_digits = {}
        end
    end
end

function S:redraw(mode)
    if mode == "full" then self.last_flash = os.time(); self.touched_digits = {}; self.wiped = os.time() end
    UIManager:setDirty(self, (mode == nil or mode == "ui") and SOFT_MODE or mode)
end

-- Shows the timer when one starts, and goes back when it is over.
function S:follow(before)
    local t = self.v:timer()
    local running = t and not t.stopped
    if not self.s.follow then return end
    if running and (not before or before.id ~= t.id or before.stopped) then
        if self.page ~= "timer" then self.back_to = self.page; self.page = "timer" end
        self.sheets = {}
        self.stale = true
    elseif not t and before and self.back_to then
        if self.page == "timer" then self.page = self.back_to end
        self.back_to, self.stale = nil, true
    end
end

-- ------------------------------------------------------------------ alerts

function S:check_alerts(now)
    local from = self.checked
    self.checked = now
    if self.alert and os.time() - self.alert.at > ALERT_SECS then self.alert = nil; self.stale = true end
    if now < from or now - from > GRACE then from = now - 1 end   -- the clock was set, or slept
    local h24 = self.s.h24
    local t = self.v:timer(now)
    if t and not t.paused and t.over ~= nil then
        local ended = t.ends
        if t.source == "break" and now >= ended and not self.told[t.id] then
            self.told[t.id] = true
            if now - ended < GRACE then
                local n = self.v:next_task(now - 60)
                self:raise("Break\nover", t.title, "Back to it", n and ("Next: %s, %s"):format(n.title, Data.clock_ap(n.start, h24)))
            end
        elseif t.source ~= "break" and now >= ended and not self.told[t.id .. t.planned] then
            self.told[t.id .. t.planned] = true
            if now - ended < GRACE then
                local n = self.v:next_task(now)
                self:raise("Time's\nup", t.title, t.source == "vitals" and Data.long(t.planned) .. " studied" or "", n and ("Next: %s, %s"):format(n.title, Data.clock_ap(n.start, h24)))
                if t.source == "own" then self.v.own = nil end
            end
        end
    end
    if self.s.task_alerts and not self.alert then
        local day = self.v:day(now)
        for _, task in ipairs(self.v:tasks(day, now)) do
            if task.start and not task.done and not task.run then
                local at = self.v:midnight(day) + task.start * 60
                if at > from and at <= now then
                    self:raise(task.brk and "Break\ntime" or "Time to\nstart", task.title, ("%s to %s"):format(Data.clock(task.start, h24), Data.clock_ap(task.stop, h24)), task.subject)
                    break
                end
            end
        end
    end
end

function S:raise(big, title, sub, foot)
    if not self.s.alerts then return end
    self.alert = { big = big, title = title, sub = sub, foot = foot, at = os.time(), dark = self.s.alert_dark }
    self.sheets = {}
    self:redraw("full")
    -- Three blinks: the whole screen turns black and white.
    local n = 0
    if self.flash_step then UIManager:unschedule(self.flash_step) end
    self.flash_step = function()
        n = n + 1
        if not self.alert or n > 6 then return end
        self.alert.dark = not self.alert.dark
        if self:on_top() then UIManager:setDirty(self, n == 6 and "full" or "fast") end
        UIManager:scheduleIn(0.7, self.flash_step)
    end
    UIManager:scheduleIn(0.9, self.flash_step)
end

function S:paint_alert(bb)
    local a, w, h = self.alert, self.W, self.H
    local p, k = D.pen(bb), min(w, h) / 758
    local wide = w > h
    local x, cw = 56 * k, w - 112 * k
    p:text(x, 70 * k, Data.clock_ap(self.v:minutes(self.v:now()), self.s.h24), { size = 36 * k })
    local one, two = a.big:match("^(.*)\n(.*)$")
    local size, y
    if wide then
        size = min(270 * k, D.fit("num", one .. " " .. two, cw, 200 * k, -0.01))
        y = 250 * k
        p:text(x - 4 * k, y, one .. " " .. two, { font = "num", size = size, track = -0.01 })
        y = y + 190 * k
    else
        size = min(236 * k, D.fit("num", #one > #two and one or two, cw, 180 * k, -0.01))
        y = 290 * k
        p:text(x - 4 * k, y, one, { font = "num", size = size, track = -0.01 })
        p:text(x - 4 * k, y + size * 0.84, two, { font = "num", size = size, track = -0.01 })
        y = y + size * 0.84 + 200 * k
    end
    y = y + p:wrap(x, y - 24 * k, cw, a.title, { font = "bold", size = 42 * k, lines = 2 })
    if a.sub and a.sub ~= "" then p:text(x, y + 6 * k, a.sub, { font = "med", size = 32 * k, max = cw }) end
    p:rect(x, h - 142 * k, cw, 3)
    if a.foot then p:text(x, h - 104 * k, a.foot, { font = "med", size = 30 * k, max = cw }) end
    p:text(x, h - 60 * k, "Tap anywhere to close", { font = "med", size = 30 * k })
    if a.dark then p:invert(0, 0, w, h) end
end

-- ------------------------------------------------------------------ painting

function S:context()
    return { v = self.v, s = self.s, now = self.v:now(), hits = {}, day = self.day, status = function() return self:status() end }
end

function S:pages()
    local on = self.s.swipe
    local out = {}
    for _, id in ipairs({ "clock", "timer", "plan", "calendar" }) do if on[id] ~= false then out[#out + 1] = id end end
    for i in ipairs(self.s.layouts) do if on.layouts ~= false then out[#out + 1] = i end end
    if #out == 0 then out[1] = "clock" end
    return out
end

function S:paint_page(bb, cx)
    local w, h = self.W, self.H
    local layout = type(self.page) == "number" and self.s.layouts[self.page]
    if layout then return W.layout_full(bb, w, h, cx, layout) end
    if self.page == "timer" then return { W.timer_full(bb, w, h, cx) } end
    if self.page == "plan" then W.plan_full(bb, w, h, cx)
    elseif self.page == "calendar" then
        if self.v.feed then W.calendar_full(bb, w, h, cx) else W.plan_full(bb, w, h, cx) end
    else W.clock_full(bb, w, h, cx) end
end

function S:paintTo(bb)
    self.minute = floor(self.v:now() / 60)
    bb:paintRect(0, 0, self.W, self.H, PAPER)
    self.hits, self.ticks = {}, nil
    if self.alert then return self:paint_alert(bb) end
    local top = self.sheets[#self.sheets]
    if not top or top.brief then
        local cx = self:context()
        local ok, r = xpcall(function() return self:paint_page(bb, cx) end, debug.traceback)
        if ok then self.ticks = r else logger.warn("vitalsdesk:", r) end
        if not self.online and self.s.address and self.error then
            local k = min(self.W, self.H) / 758
            local p = D.pen(bb)
            p:rect(self.W - 82 * k, 0, 82 * k, 26 * k, PAPER)
            p:text(self.W - 10 * k, 13 * k, "Offline", { size = 17 * k, align = "right", color = MID })
        end
        if not top then self.hits = cx.hits end
    end
    if top then top.paint(self, bb) end
end

-- ------------------------------------------------------------------ touch

local function inside(r, pos) return pos.x >= r.x and pos.x < r.x + r.w and pos.y >= r.y and pos.y < r.y + r.h end

function S:onGesture(ev)
    self.touched = os.time()
    if self.alert then
        if ev.ges == "tap" or ev.ges == "swipe" then self.alert = nil; self:redraw("full") end
        return true
    end
    local top = self.sheets[#self.sheets]
    if top and top.gesture and top.gesture(self, ev) then return true end
    if ev.ges == "tap" then
        for i = #(self.hits or {}), 1, -1 do
            local h = self.hits[i]
            if inside(h.r, ev.pos) then self:act(h.what); return true end
        end
        if top then
            if top.brief then self:pop() end
        else self:open("menu") end
    elseif ev.ges == "swipe" and not top then
        local dir = ev.direction
        if dir == "west" or dir == "east" then
            local list, at = self:pages(), nil
            for i, id in ipairs(list) do if id == self.page then at = i end end
            at = at and (at - 1 + (dir == "west" and 1 or -1)) % #list + 1 or 1
            self:go(list[at])
        elseif (dir == "north" or dir == "south") and self:shows_calendar() then
            self:show_day((self.day or self.v:day(self.v:now())) + (dir == "north" and 1 or -1))
        end
    elseif ev.ges == "swipe" and top.brief then self:pop() end
    return true
end

function S:shows_calendar()
    if self.page == "calendar" then return true end
    local l = type(self.page) == "number" and self.s.layouts[self.page]
    for _, p in ipairs(l and l.panels or {}) do if p.kind == "calendar" then return true end end
    return false
end
function S:show_day(day)
    self.day = day ~= self.v:day(self.v:now()) and day or nil
    self.day_at = self.v:now()
    self:redraw("ui")
end

function S:go(page)
    self.page, self.back_to, self.day = page, nil, nil
    self.sheets = {}
    self:redraw("full")
end

function S:act(what)
    if type(what) == "function" then return what() end
    if what == "switch" then self.s.countdown = not self.s.countdown; self:changed()
    elseif what == "message" then
        if self.s.message_change == "tap" then self.s.message_index = (self.s.message_index or 0) + 1; self:changed() else self:open("menu") end
    elseif type(what) == "table" and what.day then self:show_day(what.day) end
end
function S:changed(mode) self.store:save(); self:redraw(mode or "ui") end

function S:turn()
    self.s.rotation = (self.s.rotation + 1) % 4
    Screen:setRotationMode(self.s.rotation)
    self:size()
    self:changed("full")
end

-- ------------------------------------------------------------------ sheets (menu, settings, ...)

local Sheets = require("vd_sheets")
function S:connect_steps() Sheets.connect_steps(self) end
function S:check_updates() Sheets.check_updates(self) end
function S:go_back() Sheets.go_back(self) end
function S:open(name, ...)
    self.touched = os.time()
    self.sheets[#self.sheets + 1] = Sheets[name](self, ...)
    self:redraw(self.sheets[#self.sheets].brief and "ui" or "full")
end
function S:pop()
    self.sheets[#self.sheets] = nil
    self:redraw("full")
end

function S:button(p, x, y, w, h, label, on, what, size)
    local fs = size or min(25, h * 0.42)
    p:rrect(x, y, w, h, 8, on and INK or PAPER, INK, 2)
    local full = D.width("semi", fs, label)
    if full > w - 12 then fs = max(13, fs * (w - 12) / full) end
    p:text(x + w / 2, y + h / 2, label, { size = fs, align = "center", color = on and PAPER or INK, max = w - 8 })
    if what then self.hits[#self.hits + 1] = { r = p:area(x, y, w, h), what = what } end
end

-- Rows of buttons: { label, { text, on, action }, ... }
function S:rows(p, x, y, w, rows, rh, gap, side)
    for _, row in ipairs(rows) do
        local bx, by, bw = x, y, w
        if row[1] ~= "" then
            if side > 0 then p:text(x, y + rh / 2, row[1], { font = "bold", size = 23, max = side - 12 })
            else p:text(x, y + 13, row[1], { font = "bold", size = 22 }); by = y + 32 end
        end
        if side > 0 then bx, bw = x + side, w - side end
        local n = #row - 1
        for i = 1, n do
            local b, cw = row[i + 1], (bw + 10) / n - 10
            self:button(p, bx + (i - 1) * (cw + 10), by, cw, rh, b[1], b[2], b[3])
        end
        y = by + rh + gap
    end
    return y
end

return S
