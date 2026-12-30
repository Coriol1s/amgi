-- The windows: clock, timer, plan, calendar, and the smaller parts for a layout.
-- cx: v (data), s (settings), now, hits (what can be tapped), day (calendar)
local D = require("vd_draw")
local Data = require("vd_data")
local Faces = require("vd_faces")
local INK, PAPER, MID, LINE, SOFT, TINT = D.INK, D.PAPER, D.MID, D.LINE, D.SOFT, D.TINT
local floor, min, max = math.floor, math.min, math.max

local M = {}

local function hit(cx, r, what) cx.hits[#cx.hits + 1] = { r = r, what = what } end
local function h24(cx) return cx.s.h24 end
local function clock_time(cx)
    local d = cx.v:date(cx.now)
    return { h = d.hour, m = d.min, date = d, h24 = h24(cx) }
end
local function long_date(d) return ("%s %d %s"):format(Data.DAYS[d.wday], d.day, Data.MONTHS[d.month]) end
local function short_date(d) return ("%s %d %s"):format(Data.DAYS[d.wday]:sub(1, 3), d.day, Data.MONTHS[d.month]) end
local function exam_line(cx)
    local n = cx.v:days_left(cx.now)
    if not n then return nil end
    return ("%d %s to %s"):format(n, n == 1 and "day" or "days", cx.v:snapshot().examName or "the exam")
end
local function next_line(cx)
    local t = cx.v:next_task(cx.now)
    return t and ("Next: %s, %s"):format(t.title, Data.clock_ap(t.start, h24(cx)))
end

function M.message(cx)
    local s = cx.s
    if not s.messages_on then return nil end
    local on = {}
    for _, m in ipairs(s.messages) do if m.on then on[#on + 1] = m.text end end
    if #on == 0 then return nil end
    local local_time = cx.now + cx.v:offset()
    local i = s.message_change == "hour" and floor(local_time / 3600) or s.message_change == "day" and floor(local_time / 86400) or s.message_index or 0
    return on[i % #on + 1]
end

-- ------------------------------------------------------------------ clock
local function face(bb, r, cx)
    return Faces.clock(bb, r, cx.s.clock_style, clock_time(cx))
end

function M.clock_full(bb, W, H, cx)
    local p, wide = D.pen(bb), W > H
    local k = min(W / (wide and 1024 or 758), H / (wide and 758 or 1024))
    local pad, d = 44 * k, cx.v:date(cx.now)
    local exam, msg, nxt = exam_line(cx), M.message(cx), next_line(cx)
    local top, fs = 50 * k, 34 * k
    p:text(pad, top, long_date(d), { size = fs })
    if wide then
        if exam then p:text(W - pad, top, exam, { size = fs, align = "right", max = W * 0.45 }) end
    elseif exam then
        top = top + 46 * k
        p:text(pad, top, exam, { size = fs * 0.9, color = MID, max = W - 2 * pad })
    end
    local y = H - 34 * k
    if nxt then
        p:text(pad, y - 14 * k, nxt, { size = 28 * k, color = MID, max = W - 2 * pad })
        y = y - 46 * k
    end
    if msg then
        local o = { font = "med", size = 34 * k, lines = 3 }
        local h = p:wrap(0, 0, W - 2 * pad, msg, o, true)
        y = y - h
        p:wrap(pad, y, W - 2 * pad, msg, o)
        p:rect(pad, y - 18 * k, W - 2 * pad, 3 * k)
        hit(cx, { x = 0, y = y - 18 * k, w = W, h = h + 20 * k }, "message")
        y = y - 30 * k
    end
    local r = { x = pad, y = top + 44 * k, w = W - 2 * pad }
    r.h = y - 22 * k - r.y
    if cx.s.clock_style == "split" then r.x, r.w = 0, W end
    if face(bb, r, cx) then p:invert(0, 0, W, H) end
end

local function clock_panel(bb, r, cx)
    local p = D.pen(bb, 1, r.x, r.y)
    local fs = max(18, min(30, r.w / 17))
    local bare = r.h < 110 or cx.s.clock_style == "month"
    local dark = face(bb, { x = r.x, y = r.y, w = r.w, h = bare and r.h or r.h - fs * 1.7 }, cx)
    if not bare then
        local d = cx.v:date(cx.now)
        local text = D.width("semi", fs, long_date(d)) < r.w and long_date(d) or short_date(d)
        p:text(r.w / 2, r.h - fs * 0.55, text, { size = fs, align = "center", max = r.w })
    end
    if dark then p:invert(-r.pad, -r.pad, r.w + 2 * r.pad, r.h + 2 * r.pad) end
end

-- ------------------------------------------------------------------ timer
local function timer(bb, r, cx, area)
    local t = cx.v:timer(cx.now)
    local p = D.pen(bb, 1, r.x, r.y)
    if not t then
        local k = min(r.w / 480, r.h / 260, 2)
        p:text(r.w / 2, r.h / 2 - 40 * k, "No timer running", { font = "bold", size = 40 * k, align = "center", max = r.w })
        p:wrap(0, r.h / 2, r.w, "Start one in Vitals and it shows here by itself. To start one on this Kindle, tap for the menu.", { size = 22 * k, align = "center", color = MID, lines = 4 })
        return nil
    end
    local down = cx.s.countdown
    local seconds = cx.s.seconds
    local function reading(at) return cx.v:reading(cx.v:timer(at) or t, down, seconds, h24(cx)) end
    local c = { r = reading(cx.now), t = t, down = down }
    local d, dark = Faces.timer(bb, r, cx.s.timer_style, c)
    if c.switch then hit(cx, c.switch, "switch") end
    if dark then bb:invertRect(area.x, area.y, area.w, area.h) end
    if not d then return nil end
    return { last = c.r.digits, paint = function(s, shown)
        local out = d.paint(s, shown)
        if dark then for _, q in ipairs(out) do bb:invertRect(q.x, q.y, q.w, q.h) end end
        return out
    end, digits = function(at) return reading(at).digits end }
end

function M.timer_full(bb, W, H, cx)
    local k = min(W, H) / 758
    local pad = 44 * k
    local r = { x = floor(pad), y = floor(pad), w = floor(W - 2 * pad), h = floor(H - 2 * pad) }
    if cx.s.timer_style == "tank" and cx.v:timer(cx.now) then r = { x = 0, y = 0, w = W, h = H } end
    return timer(bb, r, cx, { x = 0, y = 0, w = W, h = H })
end

-- ------------------------------------------------------------------ calendar
local function lanes(tasks)   -- overlapping tasks side by side
    local group, stop = {}, -1
    local function close()
        local n = 0
        for _, t in ipairs(group) do n = max(n, t.lane) end
        for _, t in ipairs(group) do t.lanes = n end
        group = {}
    end
    for _, t in ipairs(tasks) do
        if t.start then
            local to = max(t.stop or 0, t.start + 25)
            if t.start >= stop then close() end
            local used = {}
            for _, g in ipairs(group) do if g.to > t.start then used[g.lane] = true end end
            t.lane, t.to = 1, to
            while used[t.lane] do t.lane = t.lane + 1 end
            group[#group + 1] = t
            stop = #group == 1 and to or max(stop, to)
        end
    end
    close()
end

local function day_grid(bb, r, cx, day, fs, title)
    local v, now = cx.v, cx.now
    local p = D.pen(bb, 1, r.x, r.y)
    local tasks = v:tasks(day, now)
    local today = day == v:day(now)
    local y0 = 0
    if title then
        local d = v:date(v:midnight(day) + 43200)
        local done, total = Data.count(tasks)
        local rel = today and ", today" or day == v:day(now) + 1 and ", tomorrow" or day == v:day(now) - 1 and ", yesterday" or ""
        local right = total == 0 and "No tasks" or today and ("%d of %d done"):format(done, total) or done > 0 and ("%d of %d done"):format(done, total) or total .. (total == 1 and " task" or " tasks")
        local rw = p:text(r.w, fs * 0.7, right, { size = fs, align = "right" })
        p:text(0, fs * 0.7, ("%s %d%s"):format(Data.DAYS[d.wday]:sub(1, 3), d.day, rel), { font = "bold", size = fs * 1.3, max = r.w - rw - 10 })
        y0 = fs * 1.9
    end
    local loose = {}
    for _, t in ipairs(tasks) do if not t.start then loose[#loose + 1] = t end end
    if #loose > 0 then
        local s, x = fs * 0.95, 0
        for i, t in ipairs(loose) do
            local more = i < #loose and "+" .. (#loose - i) or nil
            local w = min(D.width("semi", s, t.title) + s * 1.9, r.w)
            local room = r.w - x - (more and s * 2.4 or 0)
            if x > 0 and w > room then p:text(x, y0 + s * 0.7, "+" .. (#loose - i + 1), { font = "bold", size = s }); break end
            p:mark(t.done and "done" or t.run and "run" or "todo", x + s * 0.55, y0 + s * 0.7, s)
            p:text(x + s * 1.35, y0 + s * 0.7, t.title, { size = s, max = min(w, room) - s * 1.4, strike = t.done, color = t.done and MID or INK })
            x = x + min(w, room) + 6
        end
        y0 = y0 + s * 1.9
    end
    local first, last = 7, 22
    for _, t in ipairs(tasks) do
        if t.start then first, last = min(first, floor(t.start / 60)), max(last, math.ceil(min(1440, t.stop) / 60)) end
    end
    local at = v:minutes(now)
    if today then first, last = min(first, floor(at / 60)), max(last, math.ceil((at + 1) / 60)) end
    last = min(24, last)
    y0 = y0 + fs * 0.6
    local hh = (r.h - y0 - fs * 0.6) / (last - first)
    local g = fs * (h24(cx) and 2.7 or 3)
    local function Y(m) return y0 + (m / 60 - first) * hh end
    for h = first, last do
        local lab = h24(cx) and ("%02d:00"):format(h % 24) or h == 12 and "Noon" or ("%d %s"):format((h + 11) % 12 + 1, h % 24 < 12 and "AM" or "PM")
        if not (today and math.abs(h * 60 - at) * hh / 60 < fs * 1.05) then p:text(g - 8, Y(h * 60), lab, { font = "med", size = fs * 0.85, align = "right", color = MID }) end
        p:rect(g, Y(h * 60), r.w - g, 1, h % 3 == 0 and LINE or SOFT)
    end
    lanes(tasks)
    local x0 = g + 14
    for _, t in ipairs(tasks) do
        if t.start then
            local w = (r.w - x0) / t.lanes
            local x, y = x0 + (t.lane - 1) * w, Y(t.start) + 2
            if t.lane < t.lanes then w = w - 4 end
            local h = max(t.brk and 9 or fs * 0.9, Y(min(1440, t.stop)) - Y(t.start) - 4)
            local fg = t.run and PAPER or INK
            p:rrect(x, y, w, h, min(8, h / 2), t.run and INK or t.done and TINT or PAPER, INK, 2)
            if t.brk then p:hatch(x + 6, y + 3, w - 12, h - 6) end
            local s = min(fs, h - 3)
            local time = Data.clock(t.start, h24(cx))
            local two = h > fs * 2.5 and not t.run
            local tx, ty = x + 12, two and y + h / 2 - fs * 0.6 or y + h / 2
            if h > fs * 3.6 or t.run then ty = y + min(h / 2, fs * 1.05) end
            local tw = 0
            if not two then
                local long = t.run and w > fs * 17 and time .. " to " .. Data.clock(t.stop, h24(cx)) or time
                tw = D.width("med", s * 0.85, long) + 10
                if w - tw > fs * 5 then
                    if t.brk then p:rect(x + w - 14 - tw, y + 4, tw + 4, h - 8, PAPER) end
                    p:text(x + w - 12, ty, long, { font = "med", size = s * 0.85, align = "right", color = t.run and PAPER or MID })
                else tw = 0 end
            end
            if not t.brk then p:mark(t.done and "done" or t.run and "run" or "todo", tx + s * 0.5, ty, s, fg, t.run and INK or t.done and TINT or PAPER); tx = tx + s * 1.35
            else p:rect(tx - 4, y + 4, D.width("bold", s, t.title) + 10, h - 8, PAPER) end
            p:text(tx, ty, t.title, { font = "bold", size = s, color = fg, strike = t.done, max = x + w - tx - 10 - tw })
            if two then
                local sub = ("%s to %s"):format(time, Data.clock(t.stop, h24(cx))) .. (t.subject and ", " .. t.subject or "")
                p:text(x + 12, ty + fs * 1.15, sub, { font = "med", size = fs * 0.85, color = t.run and PAPER or MID, max = w - 24 })
            end
        end
    end
    for _, s in ipairs(v:studied(day, now)) do
        local a, b = max(Y(s[1]), y0), min(Y(s[2]), Y(last * 60))
        if b > a then p:rrect(g, a, 7, max(4, b - a), 3, INK) end
    end
    if today then
        local y = Y(at)
        p:rrect(0, y - fs * 0.72, g - 4, fs * 1.44, 6, INK)
        p:text((g - 4) / 2, y, Data.clock(at, h24(cx)), { font = "bold", size = fs * 0.92, align = "center", color = PAPER })
        p:rect(g - 4, y - 4, r.w - g + 4, 8, PAPER)
        p:rect(g - 4, y - 2, r.w - g + 4, 4)
    end
end

function M.calendar_full(bb, W, H, cx)
    local v = cx.v
    local k = min(W, H) / 758
    local day = cx.day or v:day(cx.now)
    if W > H then
        local left = floor(W * 0.55)
        day_grid(bb, { x = 24 * k, y = 18 * k, w = left - 44 * k, h = H - 26 * k }, cx, day, 21 * k, true)
        D.pen(bb):rect(left, 0, 3, H)
        day_grid(bb, { x = left + 18 * k, y = 18 * k, w = W - left - 40 * k, h = H - 26 * k }, cx, day + 1, 20 * k, true)
        return
    end
    local p, d = D.pen(bb), v:date(v:midnight(day) + 43200)
    local done, total = Data.count(v:tasks(day, cx.now))
    p:text(28 * k, 46 * k, long_date(d), { font = "bold", size = 32 * k })
    p:text(W - 28 * k, 46 * k, total == 0 and "No tasks" or ("%d of %d done"):format(done, total), { size = 24 * k, align = "right" })
    local monday = day - (d.wday + 5) % 7
    local cw = (W - 56 * k) / 7
    for i = 0, 6 do
        local x, n = 28 * k + cw * (i + 0.5), v:date(v:midnight(monday + i) + 43200).day
        local on = monday + i == day
        p:text(x, 98 * k, ("MTWTFSS"):sub(i + 1, i + 1), { size = 20 * k, align = "center", color = MID })
        if on then p:disc(x, 138 * k, 26 * k) elseif monday + i == v:day(cx.now) then p:ring(x, 138 * k, 25 * k, 2, 1) end
        p:text(x, 138 * k, n, { font = "bold", size = 28 * k, align = "center", color = on and PAPER or INK })
        hit(cx, { x = x - cw / 2, y = 80 * k, w = cw, h = 90 * k }, { day = monday + i })
    end
    day_grid(bb, { x = 28 * k, y = 178 * k, w = W - 56 * k, h = H - 190 * k }, cx, day, 22 * k)
end

-- ------------------------------------------------------------------ parts of the plan
local function heading(p, x, y, w, left, right, fs)
    local rw = right and right ~= "" and p:text(x + w, y + fs * 0.5, right, { size = fs * 0.84, align = "right" }) or 0
    p:text(x, y + fs * 0.5, left, { font = "bold", size = fs, max = w - rw - 10 })
    p:rect(x, y + fs * 1.22, w, 3)
    return fs * 1.65
end

local function task_list(p, x, y, w, h, cx, fs, gap)
    local tasks = {}
    for _, t in ipairs(cx.v:tasks(cx.v:day(cx.now), cx.now)) do if not t.brk then tasks[#tasks + 1] = t end end
    if #tasks == 0 then p:text(x, y + fs * 0.7, "Nothing planned today", { font = "med", size = fs, color = MID }); return end
    local row = fs * 1.2 + gap
    local n = max(1, floor((h + gap) / row))
    if #tasks > n and #tasks * (fs * 1.2 + 3) - 3 <= h then row = (h + 3) / #tasks; n = #tasks end
    local from = 1
    if #tasks > n then
        n = max(1, n - 1)
        for i, t in ipairs(tasks) do if not t.done then from = max(1, min(i - 1, #tasks - n + 1)); break end end
    end
    for i = 0, n - 1 do
        local t = tasks[from + i]
        if not t then break end
        local cy = y + row * i + fs * 0.6
        local time = t.start and Data.clock(t.start, h24(cx)) or t.late and "Overdue" or ""
        local color, font = t.done and MID or INK, t.run and "bold" or "med"
        p:mark(t.done and "done" or t.run and "run" or "todo", x + fs * 0.58, cy, fs * 1.16)
        local tw = time ~= "" and p:text(x + w, cy, time, { font = font, size = fs, align = "right", color = color }) or 0
        p:text(x + fs * 1.7, cy, t.title, { font = font, size = fs, color = color, strike = t.done, max = w - fs * 1.7 - tw - 12 })
    end
    if #tasks > n then p:text(x + fs * 1.7, y + row * n + fs * 0.6, ("%d more"):format(#tasks - n), { font = "med", size = fs * 0.9, color = MID }) end
end
local function tasks_part(p, x, y, w, h, cx, fs)
    local done, total = Data.count(cx.v:tasks(cx.v:day(cx.now), cx.now))
    local used = heading(p, x, y, w, "Today's plan", total > 0 and done .. "/" .. total or "", fs * 1.1)
    task_list(p, x, y + used, w, h - used, cx, fs, fs * 0.35)
end

local function goals_part(p, x, y, w, cx, fs)
    local streak = cx.v:snapshot().streak or 0
    local used = heading(p, x, y, w, "Today's goals", streak > 0 and streak .. "-day streak" or "", fs * 1.1)
    for i, g in ipairs(cx.v:goals(cx.now)) do
        local cy = y + used + (i - 0.5) * fs * 1.6
        p:text(x, cy, g[1], { size = fs })
        local cw = p:text(x + w, cy, g[2] .. "/" .. g[3], { size = fs, align = "right" })
        local bx = x + fs * 4
        local bw, n = w - fs * 4 - max(cw, fs * 1.6) - 12, max(1, g[3])
        if n > 12 then p:bar(bx, cy - fs * 0.45, bw, fs * 0.9, g[2] / n)
        else
            for j = 0, n - 1 do
                local sx, sw = bx + j * (bw + 5) / n, (bw + 5) / n - 5
                p:rect(sx, cy - fs * 0.45, sw, fs * 0.9)
                if j >= g[2] then p:rect(sx + 2, cy - fs * 0.45 + 2, sw - 4, fs * 0.9 - 4, PAPER) end
            end
        end
    end
    return used + 3.2 * fs
end

local SHORT = { ["Forensic Medicine"] = "Forensic Med.", ["Obstetrics and Gynaecology"] = "OBGYN", ["Obstetrics & Gynaecology"] = "OBGYN", ["Community Medicine"] = "PSM" }
local function subject_grid(p, x, y, w, h, cx, cols, most)
    local list = cx.v:snapshot().subjects or {}
    if #list == 0 then p:text(x, y + 14, "No subjects yet", { font = "med", size = 20, color = MID }); return end
    local rows = math.ceil(#list / cols)
    local row = min(h / rows, most * 2.1)
    local fs = min(most, row * 0.58)
    local gap = 24
    local cw = (w + gap) / cols - gap
    for i, s in ipairs(list) do
        local cxx, cy = x + ((i - 1) % cols) * (cw + gap), y + floor((i - 1) / cols) * row
        local f = Data.subject_share(s)
        local pw = p:text(cxx + cw, cy + fs * 0.55, floor(f * 100 + 0.5) .. "%", { size = fs, align = "right" })
        local name = SHORT[s.name] or s.name
        local fit = min(1, (cw - pw - 6) / D.width("semi", fs, name))
        p:text(cxx, cy + fs * 0.55, name, { size = max(fs * 0.75, floor(fs * fit)), max = cw - pw - 5 })
        p:rect(cxx, cy + fs * 1.15, cw, 7, SOFT)
        if f > 0 then p:rect(cxx, cy + fs * 1.15, cw * min(1, f), 7) end
    end
end

local function cards_part(p, x, y, w, h, cx)
    p:rrect(x, y, w, h, 8, INK)
    local n = cx.v:snapshot().cardsDue or 0
    local nw = p:text(x + w - 16, y + h / 2, n, { font = "num", size = min(44, h * 0.8), align = "right", color = PAPER })
    p:text(x + 16, y + h / 2, "Flashcards due", { size = min(23, h * 0.45), color = PAPER, max = w - nw - 40 })
end

local function pace_lines(cx)
    local pace = cx.v:snapshot().pace
    if not pace then return nil end
    local need = pace.neededPerDay and ("Need %.1f chapters a day"):format(pace.neededPerDay)
    return Data.PACE[pace.status], need, ("Last 7 days: %.1f"):format(pace.recentPerDay or 0)
end
local function syllabus(cx)
    local v, c = 0, 0
    for _, s in ipairs(cx.v:snapshot().subjects or {}) do v, c = v + (s.videosDone or 0), c + (s.chapters or 0) end
    return cx.v:snapshot().syllabusFraction or 0, v, c
end

local function waiting(bb, W, H, cx, title)
    local p = D.pen(bb)
    local k = min(W, H) / 758
    p:text(W / 2, H * 0.4, title, { font = "bold", size = 44 * k, align = "center", max = W * 0.9 })
    p:wrap(W * 0.12, H * 0.47, W * 0.76, cx.status and cx.status() or "", { size = 27 * k, align = "center", color = MID })
end

function M.plan_full(bb, W, H, cx)
    if not cx.v.feed then return waiting(bb, W, H, cx, "Waiting for your plan") end
    local snap, wide = cx.v:snapshot(), W > H
    local p = D.fitted(bb, { x = 0, y = 0, w = W, h = H }, wide and 1024 or 758, wide and 758 or 1024)
    local frac, videos, chapters = syllabus(cx)
    local status, need, recent = pace_lines(cx)
    local days = cx.v:days_left(cx.now)
    local nxt = snap.next
    if wide then
        local x = 36
        if days then
            local w = p:text(36, 78, days, { font = "num", size = 132, track = -0.02 })
            p:text(50 + w, 78, days == 1 and "day to" or "days to", { size = 23 })
            local w2 = p:text(50 + w, 106, snap.examName or "exam", { size = 23, max = 220 })
            x = max(400, 50 + w + max(w2, 80) + 36)
        end
        p:text(x, 42, ("Syllabus %d%%"):format(floor(frac * 100 + 0.5)) .. (status and ", " .. status:lower() or ""), { size = 21, max = 988 - x - 200 })
        p:text(988, 42, ("%d of %d videos"):format(videos, chapters), { size = 21, align = "right" })
        p:bar(x, 60, 988 - x, 22, frac)
        if recent then p:text(x, 103, (need and need .. ". " or "") .. recent, { font = "med", size = 20, max = 988 - x }) end
        tasks_part(p, 36, 150, 524, 280, cx, 22)
        goals_part(p, 596, 150, 392, cx, 21)
        p:text(596, 332, nxt and "Up next: " .. nxt.chapterName or "All chapters watched", { size = 22, max = 392 })
        if nxt then p:text(596, 360, nxt.subjectName .. ", " .. nxt.systemName, { font = "med", size = 19, color = MID, max = 392 }) end
        cards_part(p, 596, 382, 392, 48, cx)
        local used = heading(p, 36, 460, 952, "Syllabus by subject", "", 24)
        subject_grid(p, 36, 460 + used, 952, 738 - 460 - used, cx, 4, 18)
    else
        if days then
            local w = p:text(40, 92, days, { font = "num", size = 156, track = -0.02 })
            p:text(56 + w, 88, days == 1 and "day to" or "days to", { size = 25 })
            p:text(56 + w, 120, snap.examName or "exam", { size = 25, max = 220 })
        end
        if status then
            p:text(718, 58, status, { font = "bold", size = 27, align = "right" })
            if need then p:text(718, 92, need, { font = "med", size = 22, align = "right" }) end
            p:text(718, 122, recent, { font = "med", size = 22, align = "right" })
        end
        p:text(40, 176, ("Syllabus %d%%"):format(floor(frac * 100 + 0.5)), { size = 23 })
        p:text(718, 176, ("%d of %d videos"):format(videos, chapters), { size = 23, align = "right" })
        p:bar(40, 196, 678, 22, frac)
        tasks_part(p, 40, 256, 380, 316, cx, 22)
        goals_part(p, 452, 256, 266, cx, 21)
        local used = heading(p, 452, 386, 266, "Up next", "", 23)
        p:text(452, 386 + used + 12, nxt and nxt.chapterName or "All watched", { size = 23, max = 266 })
        if nxt then p:text(452, 386 + used + 42, nxt.subjectName .. ", " .. nxt.systemName, { font = "med", size = 19, color = MID, max = 266 }) end
        cards_part(p, 452, 508, 266, 58, cx)
        used = heading(p, 40, 610, 678, "Syllabus by subject", "", 25)
        subject_grid(p, 40, 610 + used, 678, 1000 - 610 - used, cx, 3, 20)
    end
end

-- ------------------------------------------------------------------ panels
local function on_pen(f)
    return function(bb, r, cx) return f(D.pen(bb, 1, r.x, r.y), r, cx) end
end
local P = {}
P.clock = clock_panel
P.timer = function(bb, r, cx)
    if not cx.v:timer(cx.now) and r.h < 130 then D.pen(bb, 1, r.x, r.y):text(r.w / 2, r.h / 2, "No timer running", { size = min(26, r.h * 0.5), align = "center", color = MID, max = r.w }); return end
    return timer(bb, r, cx, { x = r.x - r.pad, y = r.y - r.pad, w = r.w + 2 * r.pad, h = r.h + 2 * r.pad })
end
P.calendar = function(bb, r, cx) day_grid(bb, r, cx, cx.day or cx.v:day(cx.now), max(15, min(21, r.w / 21)), r.h > 300) end
P.tasks = on_pen(function(p, r, cx) tasks_part(p, 0, 0, r.w, r.h, cx, max(17, min(26, r.w / 20, r.h / 6))) end)
P.goals = on_pen(function(p, r, cx) goals_part(p, 0, 0, r.w, cx, max(14, min(24, r.w / 14, r.h / 5.1))) end)
P.subjects = on_pen(function(p, r, cx)
    local used = heading(p, 0, 0, r.w, ("Syllabus %d%%"):format(floor(syllabus(cx) * 100 + 0.5)), pace_lines(cx) or "", 24)
    local n = max(1, #(cx.v:snapshot().subjects or {}))
    local cols = max(1, floor(r.w / 170))
    while cols > 1 and math.ceil(n / (cols - 1)) * 34 <= r.h - used do cols = cols - 1 end
    subject_grid(p, 0, used, r.w, r.h - used, cx, cols, 20)
end)
P.exam = on_pen(function(p, r, cx)
    local n = cx.v:days_left(cx.now)
    if not n then p:text(r.w / 2, r.h / 2, "No exam date yet", { size = min(26, r.h * 0.4), align = "center", color = MID, max = r.w }); return end
    local name = (n == 1 and "day to " or "days to ") .. (cx.v:snapshot().examName or "exam")
    if r.w > r.h * 2.4 then
        local s = min(r.h * 1.1, r.w * 0.45)
        local w = p:text(0, r.h / 2, n, { font = "num", size = s })
        local fs = min(28, r.h * 0.3)
        p:text(w + 14, r.h / 2 - fs * 0.6, n == 1 and "day to" or "days to", { size = fs, max = r.w - w - 14 })
        p:text(w + 14, r.h / 2 + fs * 0.6, cx.v:snapshot().examName or "exam", { size = fs, max = r.w - w - 14 })
    else
        local fs = max(16, min(28, r.w / 11))
        local h = min(r.h - fs * 1.8, r.w * 0.62)
        local y = (r.h - h - fs * 1.8) / 2
        p:fit(0, y, r.w, h, tostring(n), { sample = "000" })
        p:text(r.w / 2, y + h + fs * 1.1, name, { size = fs, align = "center", max = r.w })
    end
end)
P.cards = on_pen(function(p, r, cx) local h = min(r.h, 90); cards_part(p, 0, (r.h - h) / 2, r.w, h, cx) end)
P.message = function(bb, r, cx)
    local msg = M.message(cx)
    if not msg then return end
    local p = D.pen(bb, 1, r.x, r.y)
    local s = 40
    while s > 16 and p:wrap(0, 0, r.w, msg, { size = s }, true) > r.h do s = s - 2 end
    local o = { size = s, lines = max(1, floor(r.h / s / 1.2)) }
    p:wrap(0, (r.h - p:wrap(0, 0, r.w, msg, o, true)) / 2, r.w, msg, o)
    hit(cx, r, "message")
end
P.next = on_pen(function(p, r, cx)
    local item = cx.v:snapshot().next
    local fs = max(16, min(28, r.w / 14, r.h / 4))
    local used = heading(p, 0, 0, r.w, "Up next", "", fs)
    p:text(0, used + fs * 0.6, item and item.chapterName or "All chapters watched", { size = fs, max = r.w })
    if item and r.h > used + fs * 2.4 then p:text(0, used + fs * 1.9, item.subjectName .. ", " .. item.systemName, { font = "med", size = fs * 0.82, color = MID, max = r.w }) end
end)

M.PANELS = { { "clock", "Clock" }, { "timer", "Timer" }, { "calendar", "Calendar" }, { "tasks", "Today's plan" }, { "goals", "Goals" }, { "subjects", "Syllabus" },
    { "exam", "Exam days" }, { "cards", "Flashcards due" }, { "next", "Up next" }, { "message", "Message" } }
function M.panel_name(kind) for _, p in ipairs(M.PANELS) do if p[1] == kind then return p[2] end end return kind end

M.GRID = 12
function M.panel_rect(W, H, p) -- outer rectangle of a panel on the 12 x 12 grid
    local x, y = floor(p.x * W / M.GRID + 0.5), floor(p.y * H / M.GRID + 0.5)
    return { x = x, y = y, w = floor((p.x + p.w) * W / M.GRID + 0.5) - x, h = floor((p.y + p.h) * H / M.GRID + 0.5) - y }
end

function M.layout_full(bb, W, H, cx, layout)
    local ticks = {}
    local pen = D.pen(bb)
    for _, p in ipairs(layout.panels) do
        if p.kind ~= "message" or cx.s.messages_on then
            local o = M.panel_rect(W, H, p)
            local pad = floor(min(20, o.w * 0.06, o.h * 0.1))
            local r = { x = o.x + pad, y = o.y + pad, w = o.w - 2 * pad, h = o.h - 2 * pad, pad = pad }
            local needs = p.kind ~= "clock" and p.kind ~= "timer" and p.kind ~= "message"
            if needs and not cx.v.feed then
                pen:text(o.x + o.w / 2, o.y + o.h / 2, "Waiting for your plan", { size = 20, align = "center", color = MID, max = r.w })
            else
                local t = P[p.kind] and P[p.kind](bb, r, cx)
                if t then ticks[#ticks + 1] = t end
            end
        end
    end
    -- Lines where two windows meet, not along the edge of the screen.
    for _, p in ipairs(layout.panels) do
        local o = M.panel_rect(W, H, p)
        if o.x + o.w < W then pen:rect(o.x + o.w - 1, o.y + 10, 3, o.h - 20) end
        if o.y + o.h < H then pen:rect(o.x + 10, o.y + o.h - 1, o.w - 20, 3) end
    end
    return ticks
end

return M
