-- What Vitals sent, and what to make of it: times, today's tasks, the running timer.
-- No KOReader code here, so it can be tested on its own.
local M = {}
M.__index = M

local KINDS = { video = "Video", qbank = "QBank", notes = "Notes", flashcards = "Flashcards" }
local DAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }
local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" }
M.DAYS, M.MONTHS = DAYS, MONTHS

-- JSON's null comes as a special value: leave it out.
function M.clean(v)
    local t = type(v)
    if t == "table" then
        local out = {}
        for k, x in pairs(v) do out[k] = M.clean(x) end
        return out
    end
    if t == "string" or t == "number" or t == "boolean" then return v end
end

local function civil(y, m, d)   -- days since 1970-01-01
    if m <= 2 then y = y - 1 end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
    return era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
end

function M.iso(s)
    if type(s) ~= "string" then return nil end
    local y, mo, d, h, mi, sec = s:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    return y and civil(tonumber(y), tonumber(mo), tonumber(d)) * 86400 + h * 3600 + mi * 60 + sec or nil
end

local function system_offset()
    local t = os.time()
    local u = os.date("!*t", t)
    u.isdst = os.date("*t", t).isdst
    return t - os.time(u)
end

function M.new(o)
    o = o or {}
    o.items = o.items or {}      -- tasks, sessions and progress by id
    o.names = o.names or {}      -- subject tag id -> name
    o.seq = o.seq or 0
    o.skew = o.skew or 0         -- how far this Kindle's clock is behind the relay's
    return setmetatable(o, M)
end

function M:now() return os.time() + self.skew end
function M:offset()
    local m = self.feed and self.feed.utcOffsetMinutes
    return m and m * 60 or system_offset()
end
function M:date(t) return os.date("!*t", math.floor(t + self:offset())) end
function M:day(t) return math.floor((t + self:offset()) / 86400) end      -- number of the local day
function M:midnight(day) return day * 86400 - self:offset() end
function M:minutes(t) return math.floor((t + self:offset()) % 86400 / 60) end

-- ------------------------------------------------------------- from the relay

-- One item as the plugin keeps it: only what it shows.
function M.slim(id, v)
    local kind = id:match("^(%a+)")
    if kind == "task" then
        return { title = v.title, day = M.iso(v.day), start = v.reminderMinutes, long = v.durationMinutes, brk = v.isBreak or nil,
                 done = v.completedAt and true or nil, chapter = v.chapterID, module = v.qbankModuleID, kind = v.kind,
                 tag = v.subjectTagID, priority = v.priority }
    elseif kind == "session" then
        if v.isDeleted then return nil end
        return { from = M.iso(v.startedAt), to = M.iso(v.endedAt) }
    elseif kind == "chapter" then
        return { video = v.video and true or nil, qbank = v.qbank and true or nil, notes = v.notes and true or nil, flashcards = v.flashcards and true or nil }
    elseif kind == "qbank" then
        return { done = v.completedAt and true or nil }
    end
end

-- m = { seq, now, reset, timer, feed, items }; timer and feed are false once gone.
function M:take(m)
    if m.reset then self.items = {} end
    for id, v in pairs(m.items or {}) do self.items[id] = v or nil end
    if m.timer ~= nil then self.active = m.timer or nil end
    if m.feed ~= nil then self.feed = m.feed or nil; self.done_map = nil end
    self.seq = m.seq or self.seq
    if m.now then
        local off = m.now - os.time()
        self.skew = math.abs(off) > 2 and off or 0
    end
    for _, t in ipairs(self:snapshot().tasks or {}) do
        local item = self.items["task/" .. t.id]
        if item and item.tag and t.subjectName then self.names[item.tag] = t.subjectName end
    end
end

function M:snapshot() return self.feed and self.feed.plan or {} end

-- ------------------------------------------------------------- the timer

local function build(o, now)
    local raw = o.accumulated + (o.from and math.max(0, now - o.from) or 0)
    local cap = o.source == "vitals" and o.planned * 2 or math.huge
    local t = { id = o.id, title = o.title, sub = o.sub, source = o.source, planned = o.planned, task = o.task,
                elapsed = math.min(cap, raw), capped = raw >= cap, paused = o.from == nil }
    t.stopped = t.paused or t.capped
    t.left = t.planned - t.elapsed
    t.over = t.left < 0
    t.fraction = math.min(1, t.elapsed / t.planned)
    t.ends = now + t.left
    return t
end

function M.title(s) return (tostring(s or ""):gsub("%s*—%s*", ", ")) end

-- Vitals' own timer first, then one started here, then a running break.
function M:timer(now)
    now = now or self:now()
    local a = self.active
    if a and a.plannedSeconds then
        local kind = KINDS[a.kind]
        local title = M.title(a.title)
        local sub = a.subjectName or ""
        if kind then
            title = title:gsub(", " .. kind .. "$", "")
            sub = sub == "" and kind or sub .. ", " .. kind
        end
        return build({ id = a.id, title = title, sub = sub, source = "vitals", planned = a.plannedSeconds, task = a.taskID,
                       accumulated = a.accumulated or 0, from = M.iso(a.segmentStart) }, now)
    end
    if self.own then
        local o = self.own
        return build({ id = o.id, title = o.title, sub = "Started on this Kindle", source = "own", planned = o.planned, accumulated = o.accumulated, from = o.from }, now)
    end
    local ends = self.feed and M.iso(self.feed.breakEndsAt)
    if ends and ends + 60 > now then
        local long
        for _, t in pairs(self.items) do
            if t.brk and t.title == self.feed.breakTitle and t.long then long = math.max(5, t.long) * 60 end
        end
        long = math.max(long or 0, 300)
        if ends - now > long then long = ends - now end
        return build({ id = "break/" .. ends, title = M.title(self.feed.breakTitle or "Break"), sub = "Break", source = "break",
                       planned = long, accumulated = 0, from = ends - long }, now)
    end
end

function M:start_own(minutes)
    local now = self:now()
    self.own = { id = "own/" .. now, title = minutes .. " minute timer", planned = minutes * 60, accumulated = 0, from = now }
end
function M:pause_own()
    local o, now = self.own, self:now()
    if not o then return end
    if o.from then o.accumulated, o.from = o.accumulated + now - o.from, nil else o.from = now end
end

-- ------------------------------------------------------------- tasks

function M:item_done(t)
    if t.module then
        for id, v in pairs(self.items) do
            if v.done and id:match("^qbank/%d+/(.*)$") == t.module then return true end
        end
        return false
    end
    if t.chapter and t.kind then
        for id, v in pairs(self.items) do
            if v[t.kind] and id:match("^chapter/%d+/(.*)$") == t.chapter then return true end
        end
        return false
    end
    return t.done or false
end

-- Tasks of a day (a number from :day), timed ones first, in order of time.
function M:tasks(day, now)
    now = now or self:now()
    local today = self:day(now)
    local out, seen = {}, {}
    local running = self:timer(now)
    local function add(t)
        t.run = not t.done and running and running.source == "vitals" and running.task == t.id or false
        out[#out + 1] = t
    end
    for _, t in ipairs(self:snapshot().tasks or {}) do
        local at = M.iso(t.day)
        local d = at and self:day(at)
        local item = self.items["task/" .. t.id] or {}
        seen[t.id] = true
        if d == day or (d and day == today and d < today and not t.done and not item.brk) then
            local late = d < day
            add({ id = t.id, title = M.title(t.title), start = not late and t.startMinutes or nil, stop = not late and t.endMinutes or nil,
                  subject = t.subjectName, done = t.done, brk = item.brk, late = late, priority = t.priority or 4 })
        end
    end
    for id, t in pairs(self.items) do
        local key = id:match("^task/(.*)$")
        if key and not seen[key] and t.day and self:day(t.day) == day then
            add({ id = key, title = M.title(t.title), start = t.start, stop = t.start and t.start + math.max(5, t.long or 30),
                  subject = self.names[t.tag or ""], done = self:item_done(t), brk = t.brk, priority = t.priority or 4 })
        end
    end
    table.sort(out, function(a, b)
        local x, y = a.start or 9999, b.start or 9999
        if x ~= y then return x < y end
        if a.priority ~= b.priority then return a.priority < b.priority end
        return a.id < b.id
    end)
    return out
end

-- Done and total, breaks left out.
function M.count(tasks)
    local done, total = 0, 0
    for _, t in ipairs(tasks) do
        if not t.brk then total = total + 1; if t.done then done = done + 1 end end
    end
    return done, total
end

function M:next_task(now)
    local at = self:minutes(now)
    for _, t in ipairs(self:tasks(self:day(now), now)) do
        if t.start and t.start > at and not t.done then return t end
    end
end

-- Studied stretches of a day, as { from, to } in minutes.
function M:studied(day, now)
    local out, base = {}, self:midnight(day)
    local function add(from, to)
        from, to = math.max(0, (from - base) / 60), math.min(1440, (to - base) / 60)
        if to > from then out[#out + 1] = { from, to } end
    end
    for id, s in pairs(self.items) do
        if id:sub(1, 8) == "session/" and s.from and s.to then add(s.from, s.to) end
    end
    local a = self.active
    if a and M.iso(a.startedAt) then add(M.iso(a.startedAt), M.iso(a.segmentStart) and now or M.iso(a.pausedAt) or now) end
    return out
end

function M:days_left(now)
    local exam = M.iso(self:snapshot().examDate)
    return exam and math.max(0, self:day(exam) - self:day(now)) or nil
end

function M.subject_share(s)
    local v = (s.chapters or 0) > 0 and (s.videosDone or 0) / s.chapters or 0
    local total = s.qbankTotal or s.chapters or 0
    local q = total > 0 and (s.qbanksDone or 0) / total or 0
    if (s.chapters or 0) > 0 and total > 0 then return (v + q) / 2 end
    return (s.chapters or 0) > 0 and v or q
end

M.PACE = { noTarget = "No target date", done = "Syllabus done", onTrack = "On track", slightlyBehind = "Slightly behind", behind = "Behind" }

-- Today's counts start again at midnight, as in Vitals.
function M:goals(now)
    local p = self:snapshot()
    local at = M.iso(p.snapshotDate)
    local same = at and self:day(at) == self:day(now)
    return { { "Videos", same and p.videosToday or 0, p.videoGoal or 0 }, { "QBanks", same and p.qbanksToday or 0, p.qbankGoal or 0 } }
end

-- ------------------------------------------------------------- wording

function M.clock(minutes, h24)
    local h, m = math.floor(minutes / 60) % 24, minutes % 60
    if h24 then return ("%02d:%02d"):format(h, m) end
    return ("%d:%02d"):format((h + 11) % 12 + 1, m)
end
function M.clock_ap(minutes, h24)
    return M.clock(minutes, h24) .. (h24 and "" or math.floor(minutes / 60) % 24 < 12 and " AM" or " PM")
end
function M.long(sec)   -- "1h 30m"
    local m = math.floor(sec / 60 + 0.5)
    if m < 60 then return m .. "m" end
    return m % 60 == 0 and math.floor(m / 60) .. "h" or ("%dh %02dm"):format(math.floor(m / 60), m % 60)
end
function M.digits(sec, seconds)
    sec = math.max(0, math.floor(sec))
    local h, m = math.floor(sec / 3600), math.floor(sec / 60) % 60
    if seconds == false then return ("%d:%02d"):format(h, m) end
    if h > 0 then return ("%d:%02d:%02d"):format(h, m, sec % 60) end
    return ("%02d:%02d"):format(m, sec % 60)
end

-- What a timer shows: digits, the line under them, the line at the right.
function M:reading(t, down, seconds, h24)
    local r = {}
    if down and t.over then
        r.digits = "+" .. M.digits(-t.left, seconds)
        r.label = "over " .. M.long(t.planned)
    elseif down then
        r.digits = M.digits(seconds == false and math.ceil(t.left / 60) * 60 or math.ceil(t.left), seconds)
        r.label = "left of " .. M.long(t.planned)
    else
        r.digits = M.digits(t.elapsed, seconds)
        r.label = "of " .. M.long(t.planned) .. " planned"
    end
    if t.capped then r.right = "Stopped at 2× planned"
    elseif t.paused then r.right = "Paused"
    elseif t.over then r.right = "Ended " .. M.clock_ap(self:minutes(t.ends), h24)
    else r.right = "Ends " .. M.clock_ap(self:minutes(t.ends), h24) end
    r.fraction = down and 1 - t.fraction or t.fraction
    return r
end

return M
