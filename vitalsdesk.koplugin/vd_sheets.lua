-- Everything that opens on top of the clock: menu, styles, messages, settings, arranging.
local D = require("vd_draw")
local Data = require("vd_data")
local Faces = require("vd_faces")
local UIManager = require("ui/uimanager")
local Update = require("vd_update")
local W = require("vd_windows")
local INK, PAPER, MID, LINE, SOFT, TINT = D.INK, D.PAPER, D.MID, D.LINE, D.SOFT, D.TINT
local floor, min, max, abs = math.floor, math.min, math.max, math.abs

local M = {}

-- KOReader's own text box and keyboard.
local function ask(title, hint, text, save, input_type)
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = title, input = text or "", input_hint = hint, input_type = input_type, allow_newline = false,
        buttons = { {
            { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end },
            { text = "Save", is_enter_default = true, callback = function()
                local value = dialog:getInputText()
                UIManager:close(dialog)
                save(value)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end
local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function say(text) UIManager:show(require("ui/widget/infomessage"):new{ text = text }) end

-- ------------------------------------------------------------------ menu

function M.menu(S)
    local s, v = S.s, S.v
    local function set_light(d)
        s.level = max(0, min(10, s.level + d))
        S:light(s.level)
        S:changed()
    end
    return { brief = true, paint = function(_, bb)
        local wide = S.W > S.H
        local windows = { "Window" }
        for _, x in ipairs({ { "clock", "Clock" }, { "timer", "Timer" }, { "plan", "Plan" }, { "calendar", "Calendar" } }) do
            windows[#windows + 1] = { x[2], S.page == x[1], function() S:go(x[1]) end }
        end
        local layouts = { "My screens" }
        for i, l in ipairs(s.layouts) do layouts[#layouts + 1] = { l.name, S.page == i, function() S:go(i) end } end
        layouts[#layouts + 1] = { "Arrange", false, function() S:open("arrange") end }
        local own = { "Kindle timer" }
        if v.own then
            own[2] = { v.own.from and "Pause" or "Resume", true, function() v:pause_own(); S.sheets = {}; S:redraw("ui") end }
            own[3] = { "Stop", false, function() v.own = nil; S.sheets = {}; S:follow({ id = "own" }); S:redraw("ui") end }
        else
            local function start(m) v:start_own(m); S.sheets = {}; S.page_before = S.page; S:follow(nil); S.playing = v.own.id; if s.follow then S:redraw("full") else S:go("timer") end end
            for _, m in ipairs({ 5, 10, 25, 45 }) do own[#own + 1] = { m .. " min", false, function() start(m) end } end
            own[#own + 1] = { "Other", false, function()
                ask("How many minutes?", "for example 15", "", function(t)
                    local m = tonumber(t)
                    if m and m >= 1 and m <= 720 then start(floor(m)) else say("Enter a number of minutes from 1 to 720.") end
                end, "number")
            end }
        end
        local rows = {
            windows, layouts, own,
            { "Show time as", { "Timer", not s.countdown, function() s.countdown = false; S:changed() end }, { "Countdown", s.countdown, function() s.countdown = true; S:changed() end },
                { "Clock style", false, function() S:open("styles", "clock") end }, { "Timer style", false, function() S:open("styles", "timer") end } },
            { "Screen", { "Turn screen", false, function() S:turn() end }, { "Light −", false, function() set_light(-1) end },
                { s.level == 0 and "Light off" or "Light " .. s.level .. " of 10", false }, { "Light +", false, function() set_light(1) end } },
            { "", { "Messages", false, function() S:open("messages") end }, { "Settings", false, function() S:open("settings") end },
                { "Close clock", false, function() UIManager:close(S) end } },
        }
        if s.level > 2 then table.insert(rows[5], 5, { "Off", false, function() set_light(-99) end }) end
        local k = min(S.W, S.H) / 758
        local w, h = S.W / k, S.H / k
        local rh, gap, side = 56, 12, wide and 176 or 0
        local height = wide and #rows * (rh + gap) + 40 or #rows * (rh + gap) + 5 * 32 + 44
        local p = D.pen(bb, k)
        p:rect(0, h - height, w, height, PAPER)
        p:rect(0, h - height, w, 4)
        S.hits[1] = { r = p:area(0, h - height, w, height), what = function() end }
        S:rows(p, 36, h - height + 26, w - 72, rows, rh, gap, side)
    end }
end

-- ------------------------------------------------------------------ styles

function M.styles(S, kind)
    local list = kind == "clock" and Faces.CLOCKS or Faces.TIMERS
    local key = kind .. "_style"
    local page = 1
    for i, x in ipairs(list) do if x[1] == S.s[key] then page = math.ceil(i / 12) end end
    return { paint = function(_, bb)
        local p = D.pen(bb)
        local cols, rows = 4, 3
        local pages = math.ceil(#list / 12)
        p:text(30, 40, kind == "clock" and "Clock style" or "Timer style", { font = "bold", size = 34 })
        S:button(p, S.W - 170, 14, 140, 52, "Done", true, function() S:pop() end)
        if pages > 1 then S:button(p, S.W - 380, 14, 196, 52, "More styles", false, function() page = page % pages + 1; S:redraw("full") end) end
        local gw, gh = (S.W - 60 + 16) / cols, (S.H - 100) / rows
        local cx = S:context()
        local d = S.v:date(cx.now)
        local t = { h = d.hour, m = d.min, date = d, h24 = S.s.h24 }
        local timer = S.v:timer(cx.now) or { title = "Thyroid disorders", sub = "Medicine", planned = 5400, elapsed = 3855, left = 1545, over = false, fraction = 3855 / 5400, ends = cx.now + 1545 }
        for i = 1, 12 do
            local x = list[(page - 1) * 12 + i]
            if not x then break end
            local bx, by = floor(30 + ((i - 1) % cols) * gw), floor(86 + floor((i - 1) / cols) * gh)
            local w, h = floor(gw - 16), floor(gh - 56)
            local on = S.s[key] == x[1]
            p:rect(bx - (on and 5 or 2), by - (on and 5 or 2), w + (on and 10 or 4), h + (on and 10 or 4))
            p:rect(bx, by, w, h, PAPER)
            local r = { x = bx + 12, y = by + 12, w = w - 24, h = h - 24 }
            if x[1] == "split" or x[1] == "tank" then r = { x = bx, y = by, w = w, h = h } end
            if kind == "clock" then Faces.clock(bb, r, x[1], t)
            else Faces.timer(bb, r, x[1], { r = S.v:reading(timer, S.s.countdown, true, S.s.h24), t = timer, down = S.s.countdown }) end
            if x.dark then bb:invertRect(bx, by, w, h) end
            p:text(bx, by + h + 24, x[2], { font = "bold", size = 23 })
            S.hits[#S.hits + 1] = { r = { x = bx, y = by, w = w, h = gh }, what = function() S.s[key] = x[1]; S:changed() end }
        end
    end }
end

-- ------------------------------------------------------------------ messages

function M.messages(S)
    local s, page = S.s, 1
    return { paint = function(_, bb)
        local k = min(S.W, S.H) / 758
        local w, h = S.W / k, S.H / k
        local p = D.pen(bb, k)
        p:text(44, 56, "Messages", { font = "bold", size = 38 })
        S:button(p, w - 214, 26, 85, 56, "On", s.messages_on, function() s.messages_on = true; S:changed() end)
        S:button(p, w - 129, 26, 85, 56, "Off", not s.messages_on, function() s.messages_on = false; S:changed() end)
        p:text(w - 230, 54, w > 900 and "Show messages" or "Show", { size = 26, align = "right" })
        local bottom = h - 208
        local per = max(1, floor((bottom - 108) / 68))
        local pages = max(1, math.ceil(#s.messages / per))
        page = min(page, pages)
        if #s.messages == 0 then p:text(44, 160, "No messages yet. Add your first one below.", { font = "med", size = 26, color = MID }) end
        for i = 1, per do
            local at = (page - 1) * per + i
            local m = s.messages[at]
            if not m then break end
            local y = 108 + (i - 1) * 68
            p:mark(m.on and "done" or "todo", 62, y + 32, 34)
            p:text(94, y + 32, m.text, { font = "med", size = 26, max = w - 44 - 94 - 220, color = m.on and INK or MID })
            S.hits[#S.hits + 1] = { r = p:area(30, y, w - 270, 66), what = function() m.on = not m.on; S:changed() end }
            S:button(p, w - 44 - 206, y + 8, 88, 48, "Edit", false, function()
                ask("Edit message", "", m.text, function(t) t = trim(t); if t ~= "" then m.text = t end; S:changed("full") end)
            end, 22)
            S:button(p, w - 44 - 108, y + 8, 108, 48, "Delete", false, function()
                UIManager:show(require("ui/widget/confirmbox"):new{ text = "Delete this message?\n\n" .. m.text, ok_text = "Delete",
                    ok_callback = function() table.remove(s.messages, at); S:changed("full") end })
            end, 22)
            p:rect(44, y + 65, w - 88, 2, SOFT)
        end
        p:text(44, h - 186, "Change message", { font = "bold", size = 23 })
        local change = { "" }
        for _, c in ipairs({ { "hour", "Every hour" }, { "day", "Every day" }, { "tap", "When tapped" }, { "keep", "Keep one" } }) do
            change[#change + 1] = { c[2], s.message_change == c[1], function() s.message_change = c[1]; if c[1] == "keep" then s.message_index = 0 end; S:changed() end }
        end
        S:rows(p, 44, h - 164, w - 88, { change }, 56, 12, 0)
        local last = { "", { "Add message", true, function()
            ask("New message", "Type your message", "", function(t) t = trim(t); if t ~= "" then s.messages[#s.messages + 1] = { text = t, on = true }; page = 99 end; S:changed("full") end)
        end } }
        if pages > 1 then last[#last + 1] = { ("Page %d of %d"):format(page, pages), false, function() page = page % pages + 1; S:redraw("ui") end } end
        last[#last + 1] = { "Done", false, function() S:pop() end }
        S:rows(p, 44, h - 86, w - 88, { last }, 60, 0, 0)
    end }
end

-- ------------------------------------------------------------------ settings

function M.settings(S)
    local s = S.s
    local function pick(key, ...)
        local row = {}
        for _, o in ipairs({ ... }) do row[#row + 1] = { o[1], s[key] == o[2], function() s[key] = o[2]; S:changed() end } end
        return unpack(row)
    end
    local function swipe(key, name)
        return { name, s.swipe[key] ~= false, function() s.swipe[key] = s.swipe[key] == false; S:changed() end }
    end
    return { paint = function(_, bb)
        local k = min(S.W, S.H) / 758
        local w, h = S.W / k, S.H / k
        local wide = S.W > S.H
        local p = D.pen(bb, k)
        p:text(36, 42, "Settings", { font = "bold", size = 34 })
        S:button(p, w - 176, 16, 140, 52, "Done", true, function() S:pop() end)
        local updates = { "Version " .. (Update.version() or "?"), { "Check for updates", false, function() S:check_updates() end } }
        local old = Update.previous()
        if old then updates[3] = { "Go back to " .. old, false, function() S:go_back() end } end
        local rows = {
            { "Hours", pick("h24", { "12-hour", false }, { "24-hour", true }) },
            { "Timer updates", pick("seconds", { "Every second", true }, { "Every minute", false }) },
            { "Open the timer", pick("follow", { "When one starts", true }, { "Only by hand", false }) },
            { "Alerts", pick("alerts", { "On", true }, { "Off", false }) },
            { "Alert look", pick("alert_dark", { "White on black", true }, { "Black on white", false }) },
            { "Task starting", pick("task_alerts", { "Alert me", true }, { "Don't", false }) },
            { "Clean digits", pick("wipe", { "Every 10 s", 10 }, { "Every 30 s", 30 }, { "Every minute", 60 }) },
            { "Clean screen", pick("clean", { "5 min", 5 }, { "15 min", 15 }, { "30 min", 30 }, { "Hourly", 60 }) },
            { "Swipe through", swipe("clock", "Clock"), swipe("timer", "Timer"), swipe("plan", "Plan"), swipe("calendar", "Calendar"), swipe("layouts", "Mine") },
            updates,
            { "With KOReader", pick("autostart", { "Open the clock too", true }, { "Don't", false }) },
        }
        local rh = wide and 44 or 54
        local y = S:rows(p, 36, 84, w - 72, rows, rh, wide and 7 or 11, 200)
        p:rect(36, y + 4, w - 72, 2)
        local used = p:wrap(36, y + 16, w - 72 - (wide and 290 or 0), S:status(true), { size = 23, lines = 3 })
        if wide then S:button(p, w - 306, y + 16, 270, 52, "Connect to Vitals", not s.key, function() S:connect_steps() end)
        else S:button(p, 36, y + 32 + used, w - 72, 58, "Connect to Vitals", not s.key, function() S:connect_steps() end) end
    end }
end

function M.connect_steps(S)
    local Sync = require("vd_sync")
    ask("Relay address (1 of 2)", "vitals-relay.yourname.workers.dev", S.s.address, function(address)
        local to, why = Sync.address(address)
        if not to then return say(why or "Enter the relay's address. It ends in workers.dev.") end
        ask("Sync key (2 of 2)", "The same key as in Vitals", "", function(key)
            key = trim(key)
            if #key < 16 then return say("That key is too short. It is the SYNC_KEY you typed into Vitals, at least 16 characters.") end
            S.s.address, S.s.key = to.text, key
            S.v.seq = 0
            S.store:save()
            S:connect()
            S:redraw("ui")
        end)
    end)
end

-- ------------------------------------------------------------------ updates

local function confirm(text, ok_text, ok) UIManager:show(require("ui/widget/confirmbox"):new{ text = text, ok_text = ok_text, ok_callback = ok }) end

-- Shows `text` until the job's answer comes: on(message) returns true once it is done.
local function follow(S, job, text, on)
    if S.job then S.job:stop() end
    S.job = job
    if not job then return say("The update can't start now. Restart KOReader and try again.") end
    local InfoMessage = require("ui/widget/infomessage")
    local box = InfoMessage:new{ text = text, dismissable = false }
    UIManager:show(box)
    local started, look = os.time(), nil
    local function finish(m)
        UIManager:close(box)
        if S.job == job then S.job = nil end
        job:stop()
        if m.error then say("The update didn't work: " .. m.error .. ".\n\nNothing was changed.") end
    end
    look = function()
        if S.job ~= job then return UIManager:close(box) end
        for _, m in ipairs(job:poll()) do
            if m.error then return finish(m) end
            if on(m) then finish(m); return on(m, true) end
            started = os.time()
        end
        if os.time() - started > 300 then return finish({ error = "it took too long" }) end
        UIManager:scheduleIn(0.5, look)
    end
    UIManager:scheduleIn(0.5, look)
end

local function restart(S, text)
    S.s.reopen = true
    S.store:save()
    confirm(text .. "\n\nRestart KOReader now? The clock opens again by itself.", "Restart", function()
        UIManager:close(S)
        UIManager:nextTick(function() UIManager:restartKOReader() end)
    end)
end

function M.check_updates(S)
    follow(S, Update.check(), "Checking for updates…", function(m, done)
        if not done then return m.version ~= nil end
        local mine = Update.version() or "0"
        if not Update.newer(m.version, mine) then return say("You have the newest version, " .. mine .. ".") end
        confirm("Version " .. m.version .. " is ready.\n\n" .. m.notes, "Update", function()
            follow(S, Update.fetch(m.version), "Downloading the update…", function(p, ready)
                if not ready then return p.ready end
                local ok, why = Update.install()
                if not ok then return say("The update couldn't be put in place: " .. tostring(why)) end
                restart(S, "Version " .. m.version .. " is installed.")
            end)
        end)
    end)
end

function M.go_back(S)
    local old = Update.previous()
    if not old then return end
    confirm("Go back to version " .. old .. "?", "Go back", function()
        local ok, why = Update.go_back()
        if not ok then return say("That didn't work: " .. tostring(why)) end
        restart(S, "Version " .. old .. " is back.")
    end)
end

-- ------------------------------------------------------------------ arranging

local G = W.GRID
local function copy(l)
    local o = { name = l.name, panels = {} }
    for i, p in ipairs(l.panels) do o.panels[i] = { kind = p.kind, x = p.x, y = p.y, w = p.w, h = p.h } end
    return o
end
local function overlap(a, b) return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h end
local function free(panels, p, but)
    if p.x < 0 or p.y < 0 or p.x + p.w > G or p.y + p.h > G then return false end
    for i, q in ipairs(panels) do if i ~= but and overlap(p, q) then return false end end
    return true
end
local function largest_gap(panels)
    local best
    for x = 0, G - 2 do for y = 0, G - 2 do
        if free(panels, { x = x, y = y, w = 2, h = 2 }) then
            for w = 2, G - x do for h = 2, G - y do
                if (not best or w * h > best.w * best.h) and free(panels, { x = x, y = y, w = w, h = h }) then best = { x = x, y = y, w = w, h = h } end
            end end
        end
    end end
    return best
end
M.largest_gap = largest_gap

function M.arrange(S)
    local s = S.s
    local index = type(S.page) == "number" and S.page or nil
    local layout = index and copy(s.layouts[index]) or { name = "My screen " .. (#s.layouts + 1), panels = {} }
    local chosen, note, adding, from = nil, nil, false, nil
    local BAR = 150
    local sheet = {}
    local function rect(p) return W.panel_rect(S.W, S.H - BAR, p) end
    local function draw() S:redraw("ui") end
    local function finish(new)
        if #layout.panels == 0 then note = "Add a window first"; return draw() end
        if new or not index then s.layouts[#s.layouts + 1] = layout; index = #s.layouts
        else s.layouts[index] = layout end
        S.store:save()
        S:go(index)
    end

    function sheet.paint(_, bb)
        local p = D.pen(bb)
        local w, h = S.W, S.H - BAR
        for i = 0, G do
            p:rect(min(w - 1, floor(i * w / G)), 0, 1, h, SOFT)
            p:rect(0, min(h - 1, floor(i * h / G)), w, 1, SOFT)
        end
        for i, q in ipairs(layout.panels) do
            local r, on = rect(q), i == chosen
            p:rrect(r.x + 4, r.y + 4, r.w - 8, r.h - 8, 8, on and INK or TINT, INK, 3)
            p:text(r.x + r.w / 2, r.y + r.h / 2, W.panel_name(q.kind), { font = "bold", size = 28, align = "center", max = r.w - 24, color = on and PAPER or INK })
            if on then
                for _, c in ipairs({ { r.x + 6, r.y + 6 }, { r.x + r.w - 6, r.y + 6 }, { r.x + 6, r.y + r.h - 6 }, { r.x + r.w - 6, r.y + r.h - 6 } }) do
                    local cx, cy = max(14, min(w - 14, c[1])), max(14, min(h - 14, c[2]))
                    p:disc(cx, cy, 14); p:disc(cx, cy, 9, PAPER)
                end
            end
        end
        local y = h + 8
        p:rect(0, h, w, BAR, PAPER); p:rect(0, h, w, 3)
        if adding then
            local n = #W.PANELS
            local a, b = { "" }, { "" }
            for i, x in ipairs(W.PANELS) do
                local row = i <= math.ceil(n / 2) and a or b
                row[#row + 1] = { x[2], false, function()
                    adding = false
                    local gap = largest_gap(layout.panels)
                    if not gap then note = "No room. Make another window smaller first."
                    else
                        if #layout.panels == 0 then gap = { x = 0, y = 0, w = 6, h = 6 } end
                        gap.kind = x[1]
                        layout.panels[#layout.panels + 1] = gap
                        chosen, note = #layout.panels, nil
                    end
                    draw()
                end }
            end
            S:rows(p, 16, y + 6, w - 32, { a, b }, 58, 10, 0)
            return
        end
        p:text(16, y + 16, note or (#layout.panels == 0 and "Tap Add window to begin" or "Tap a window, drag it to move, drag a corner to resize"), { size = 21, max = w * 0.68 })
        p:text(w - 16, y + 16, layout.name, { font = "bold", size = 21, align = "right", max = w * 0.28 })
        local one = { "", { "Add window", false, function() adding = true; note = nil; draw() end },
            { "Remove", false, function() if chosen then table.remove(layout.panels, chosen); chosen = nil else note = "Tap a window first" end; draw() end },
            { "Rename", false, function() ask("Name of this screen", "", layout.name, function(t) t = trim(t); if t ~= "" then layout.name = t end; draw() end) end },
            { "Turn", false, function() S:turn() end } }
        local two = { "", { "Save", true, function() finish(false) end } }
        if index then
            two[#two + 1] = { "Save as new", false, function() layout.name = layout.name .. " copy"; finish(true) end }
            two[#two + 1] = { "Delete screen", false, function()
                UIManager:show(require("ui/widget/confirmbox"):new{ text = "Delete the screen “" .. layout.name .. "”?", ok_text = "Delete", ok_callback = function()
                    table.remove(s.layouts, index); S.store:save(); S:go("clock")
                end })
            end }
        end
        two[#two + 1] = { "Cancel", false, function() S.sheets = {}; S:redraw("full") end }
        S:rows(p, 16, y + 34, w - 32, { one, two }, 48, 6, 0)
    end

    -- Moves or resizes the chosen window from where the finger went down to where it left.
    local function drop(a, b)
        local cw, ch = S.W / G, (S.H - BAR) / G
        local corner
        if chosen then
            local r = rect(layout.panels[chosen])
            for _, c in ipairs({ { r.x, r.y, -1, -1 }, { r.x + r.w, r.y, 1, -1 }, { r.x, r.y + r.h, -1, 1 }, { r.x + r.w, r.y + r.h, 1, 1 } }) do
                if abs(a.x - c[1]) < 44 and abs(a.y - c[2]) < 44 then corner = c end
            end
        end
        if not corner then
            for i, q in ipairs(layout.panels) do
                local r = rect(q)
                if a.x >= r.x and a.x < r.x + r.w and a.y >= r.y and a.y < r.y + r.h then chosen = i end
            end
        end
        if not chosen then return end
        local q = layout.panels[chosen]
        local dx, dy = floor((b.x - a.x) / cw + 0.5), floor((b.y - a.y) / ch + 0.5)
        local n = { kind = q.kind, x = q.x, y = q.y, w = q.w, h = q.h }
        if corner then
            if corner[3] < 0 then dx = max(-q.x, min(dx, q.w - 2)); n.x, n.w = q.x + dx, q.w - dx else n.w = max(2, min(G - q.x, q.w + dx)) end
            if corner[4] < 0 then dy = max(-q.y, min(dy, q.h - 1)); n.y, n.h = q.y + dy, q.h - dy else n.h = max(1, min(G - q.y, q.h + dy)) end
        else
            n.x, n.y = max(0, min(G - q.w, q.x + dx)), max(0, min(G - q.h, q.y + dy))
        end
        if free(layout.panels, n, chosen) then layout.panels[chosen], note = n, nil
        else note = "Another window is in the way" end
        draw()
    end

    function sheet.gesture(_, ev)
        if ev.pos.y >= S.H - BAR and ev.ges == "tap" then return false end
        if ev.ges == "pan" or ev.ges == "hold_pan" then
            from = from or ev.start_pos and { x = ev.start_pos.x, y = ev.start_pos.y } or { x = ev.pos.x - (ev.relative and ev.relative.x or 0), y = ev.pos.y - (ev.relative and ev.relative.y or 0) }
        elseif ev.ges == "pan_release" or ev.ges == "hold_release" then
            if from then drop(from, ev.pos) end
            from = nil
        elseif ev.ges == "swipe" then
            from = nil
            if ev.end_pos then drop(ev.pos, ev.end_pos) end
        elseif ev.ges == "tap" or ev.ges == "hold" then
            chosen, note, adding = nil, nil, false
            for i, q in ipairs(layout.panels) do
                local r = rect(q)
                if ev.pos.x >= r.x and ev.pos.x < r.x + r.w and ev.pos.y >= r.y and ev.pos.y < r.y + r.h then chosen = i end
            end
            draw()
        end
        return true
    end
    return sheet
end

return M
