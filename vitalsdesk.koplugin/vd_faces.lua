-- Clock and timer styles. Each draws itself inside a rectangle of any shape.
local D = require("vd_draw")
local Data = require("vd_data")
local INK, PAPER, MID, LINE, SOFT, TINT = D.INK, D.PAPER, D.MID, D.LINE, D.SOFT, D.TINT
local floor, sin, cos, pi, min, max = math.floor, math.sin, math.cos, math.pi, math.min, math.max

local M = {}

-- ------------------------------------------------------------------ clocks
-- t: h, m (24-hour), date (os.date table), h24

local function hour(t) return t.h24 and ("%02d"):format(t.h) or tostring((t.h + 11) % 12 + 1) end
local function two(t) return ("%02d"):format(t.h24 and t.h or (t.h + 11) % 12 + 1), ("%02d"):format(t.m) end
local function short(t) return hour(t) .. ":" .. ("%02d"):format(t.m) end
local function wide(t) return #short(t) < 5 and "0:00" or "00:00" end
local function tall(r) return r.h > r.w * 1.05 end
local C = {}

function C.block(bb, r, t)
    local p = D.pen(bb, 1, r.x, r.y)
    if tall(r) then
        local a, b = two(t)
        local s = D.fit("num", "00", r.w * 0.96, r.h * 0.46, -0.02)
        p:text(r.w / 2, r.h * 0.25, a, { font = "num", size = s, align = "center", track = -0.02 })
        p:text(r.w / 2, r.h * 0.75, b, { font = "num", size = s, align = "center", track = -0.02 })
    else
        p:fit(0, r.h * 0.04, r.w, r.h * 0.92, short(t), { sample = wide(t) })
    end
end

function C.flip(bb, r, t)
    local up = tall(r)
    local p = D.fitted(bb, r, up and 320 or 512, up and 460 or 260)
    for i, s in ipairs({ two(t) }) do
        local x, y = up and 0 or (i - 1) * 264, up and (i - 1) * 238 or 6
        local w, h = up and 320 or 248, up and 222 or 248
        p:rrect(x, y, w, h, 18, INK)
        p:fit(x + 16, y + 26, w - 32, h - 52, s, { color = PAPER, sample = "00" })
        p:rect(x, y + h / 2 - 2, w, 5, PAPER)
    end
end

local function hand(p, a, back, len, w)
    p:line(160 - sin(a) * back, 160 + cos(a) * back, 160 + sin(a) * len, 160 - cos(a) * len, w)
end
local function angles(t) return (t.h % 12 + t.m / 60) * pi / 6, t.m * pi / 30 end

function C.dial(bb, r, t)
    local p = D.fitted(bb, r, 320, 320)
    for i = 0, 59 do
        local a, l = i * pi / 30, i % 5 == 0 and 124 or 142
        p:line(160 + sin(a) * 154, 160 - cos(a) * 154, 160 + sin(a) * l, 160 - cos(a) * l, i % 5 == 0 and 7 or 2)
    end
    local h, m = angles(t)
    hand(p, h, 22, 86, 13); hand(p, m, 22, 128, 8)
    p:disc(160, 160, 11)
end

local HOURS = { "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve" }
function C.words(bb, r, t)
    local m, h = floor((t.m + 2) / 5) * 5, t.h
    local to = m > 30
    if to then h = h + 1 end
    local n = to and 60 - m or m
    if m == 60 then n = 0 end
    local on = { ["It is"] = true, Half = n == 30, Ten = n == 10, Quarter = n == 15, Twenty = n == 20 or n == 25, Five = n == 5 or n == 25,
                 past = n > 0 and not to, to = n > 0 and to, ["o'clock"] = n == 0 }
    local now, after = HOURS[(h + 11) % 12 + 1], HOURS[h % 12 + 1]
    local up = tall(r)
    local lines = up and { { "It is", "Half" }, { "Ten", "Quarter" }, { "Twenty" }, { "Five", "past", "to" }, { "@now" }, { "o'clock" } }
        or { { "It is", "Half", "Ten" }, { "Quarter", "Twenty" }, { "Five", "past", "to" }, { "@now", "@after" }, { "o'clock" } }
    local p = D.fitted(bb, r, up and 372 or 440, #lines * 72)
    for i, l in ipairs(lines) do
        local x = 0
        for _, w in ipairs(l) do
            local lit = w == "@now" or on[w]
            local s = (w == "@now" and now or w == "@after" and after or w):upper()
            x = x + p:text(x, (i - 0.5) * 72, s, { font = "num", size = 74, color = lit and INK or D.LINE, }) + 18
        end
    end
end

function C.classic(bb, r, t)
    D.pen(bb, 1, r.x, r.y):fit(r.w * 0.03, r.h * 0.12, r.w * 0.94, r.h * 0.76, short(t), { font = "serif", track = -0.03, sample = wide(t) })
end

function C.night(bb, r, t)   -- drawn on black by the window
    D.pen(bb, 1, r.x, r.y):fit(r.w * 0.03, r.h * 0.14, r.w * 0.94, r.h * 0.72, short(t), { font = "mono", track = -0.05, sample = wide(t) })
end

function C.daybar(bb, r, t)
    local p = D.fitted(bb, r, 480, tall(r) and 420 or 340)
    local y = tall(r) and 40 or 0
    p:fit(0, y, 480, 200, short(t), { sample = wide(t) })
    local gone = t.h + t.m / 60
    for i = 0, 23 do
        local x, yy = (i % 12) * 40.4, y + 232 + floor(i / 12) * 34
        p:rect(x, yy, 35, 26); p:rect(x + 2, yy + 2, 31, 22, PAPER)
        local f = min(1, max(0, gone - i))
        if f > 0 then p:rect(x, yy, 35 * f, 26) end
    end
    local left = 1440 - t.h * 60 - t.m
    p:text(240, y + 322, ("%dh %02dm left today"):format(floor(left / 60), left % 60), { size = 25, align = "center" })
end

function C.hand(bb, r, t)
    D.pen(bb, 1, r.x, r.y):fit(r.w * 0.05, r.h * 0.1, r.w * 0.9, r.h * 0.8, short(t), { font = "hand", sample = wide(t), track = 0 })
end

function C.split(bb, r, t)
    local a, b = two(t)
    local p, up = D.pen(bb, 1, r.x, r.y), tall(r)
    local w, h = up and r.w or floor(r.w / 2), up and floor(r.h / 2) or r.h
    p:rect(0, 0, w, h)
    p:fit(w * 0.09, h * 0.12, w * 0.82, h * 0.76, a, { color = PAPER, sample = "00" })
    p:fit((up and 0 or w) + w * 0.09, (up and h or 0) + h * 0.12, w * 0.82, h * 0.76, b, { sample = "00" })
end

function C.outline(bb, r, t)
    local w = max(2, r.w / 110)
    D.pen(bb, 1, r.x, r.y):fit(r.w * 0.04, r.h * 0.08, r.w * 0.92, r.h * 0.84, short(t), { outline = w, track = 0.04, sample = wide(t) })
end

local DOTS = {
    ["0"] = "01110100011001110101110011000101110", ["1"] = "00100011000010000100001000010001110", ["2"] = "01110100010000100010001000100011111",
    ["3"] = "11111000100010000010000011000101110", ["4"] = "00010001100101010010111110001000010", ["5"] = "11111100001111000001000011000101110",
    ["6"] = "00110010001000011110100011000101110", ["7"] = "11111000010001000100010000100001000", ["8"] = "01110100011000101110100011000101110",
    ["9"] = "01110100011000101111000010001001100",
}
function C.dots(bb, r, t)
    local s = short(t)
    local cols = 0
    for ch in s:gmatch(".") do cols = cols + (ch == ":" and 1 or 5) + 1 end
    local p = D.fitted(bb, r, (cols - 1) * 10, 74)
    local x = 5
    for ch in s:gmatch(".") do
        if ch == ":" then
            p:disc(x, 27, 4.2); p:disc(x, 47, 4.2); x = x + 20
        else
            for i = 0, 34 do
                local on = DOTS[ch]:sub(i + 1, i + 1) == "1"
                p:disc(x + (i % 5) * 10, 7 + floor(i / 5) * 10, on and 4.4 or 1.2, on and INK or LINE)
            end
            x = x + 60
        end
    end
end

local SEG = { ["0"] = "abcdef", ["1"] = "bc", ["2"] = "abged", ["3"] = "abgcd", ["4"] = "fgbc", ["5"] = "afgcd", ["6"] = "afgedc", ["7"] = "abc", ["8"] = "abcdefg", ["9"] = "abcdfg" }
local SEG_AT = { a = { 14, 0, 72, 14 }, d = { 14, 166, 72, 14 }, g = { 14, 83, 72, 14 }, f = { 0, 12, 14, 70 }, b = { 86, 12, 14, 70 }, e = { 0, 98, 14, 70 }, c = { 86, 98, 14, 70 } }
local function seg_width(s)
    local w = -22
    for ch in s:gmatch(".") do w = w + (ch == ":" and 46 or 122) end
    return w
end
local function segments(bb, r, s, sample, shown)
    local p = D.fitted(bb, r, seg_width(sample or s), 180)
    local x = (seg_width(sample or s) - seg_width(s)) / 2
    local out, n = {}, 0
    if shown and #shown ~= #s then shown = nil end
    for ch in s:gmatch(".") do
        n = n + 1
        local same = shown and shown:sub(n, n) == ch
        if not same then
            local a = p:area(x - 4, -4, ch == ":" and 32 or 108, 188)
            bb:paintRect(a.x, a.y, a.w, a.h, PAPER)
            out[#out + 1] = a
        end
        if same then x = x + (ch == ":" and 46 or 122)
        elseif ch == ":" then
            p:rect(x + 4, 50, 17, 17); p:rect(x + 4, 112, 17, 17); x = x + 46
        else
            for k, v in pairs(SEG_AT) do
                local on = ch == "+" and k == "g" or (SEG[ch] or ""):find(k, 1, true)
                p:rrect(x + v[1], v[2], v[3], v[4], 5, on and INK or TINT)
            end
            if ch == "+" then p:rect(x + 43, 54, 14, 72) end
            x = x + 122
        end
    end
    return out
end
function C.digital(bb, r, t)
    segments(bb, { x = r.x + r.w * 0.05, y = r.y + r.h * 0.1, w = r.w * 0.9, h = r.h * 0.8 }, short(t), wide(t))
end

function C.ruler(bb, r, t)
    local p = D.pen(bb, 1, r.x, r.y)
    local u = min(r.w / 512, r.h / 300)
    local top, now, ppm = (r.h - 270 * u) / 2, t.h * 60 + t.m, 2.9 * u
    p:text(r.w / 2, top + 24 * u, Data.clock_ap(now, t.h24), { font = "bold", size = 46 * u, align = "center" })
    local span = floor(r.w / 2 / ppm)
    for m = math.ceil((now - span) / 5) * 5, now + span, 5 do
        local x, big = r.w / 2 + (m - now) * ppm, m % 60 == 0
        p:rect(x - (big and 3.5 or 1.5) * u, top + 98 * u, (big and 7 or 3) * u, (big and 90 or m % 15 == 0 and 55 or 30) * u)
        if big and x > 28 * u and x < r.w - 28 * u then
            local h = floor(m / 60) % 24
            p:text(x, top + 226 * u, t.h24 and h or (h + 11) % 12 + 1, { font = "num", size = 66 * u, align = "center" })
        end
    end
    p:poly({ { r.w / 2 - 19 * u, top + 54 * u, r.w / 2 + 19 * u, top + 54 * u, r.w / 2, top + 90 * u } })
    p:rect(r.w / 2 - 6 * u, top + 74 * u, 12 * u, 126 * u, PAPER)
    p:rect(r.w / 2 - 2.5 * u, top + 70 * u, 5 * u, 130 * u)
end

function C.rings(bb, r, t)
    local p = D.fitted(bb, r, 344, 344)
    p:ring(172, 172, 154, 28, 1, SOFT); p:ring(172, 172, 154, 28, t.m / 60)
    p:ring(172, 172, 116, 26, 1, SOFT); p:ring(172, 172, 116, 26, (t.h % 12 + t.m / 60) / 12)
    p:fit(88, 130, 168, 84, short(t), { sample = wide(t) })
end

local ROMAN = { "XII", "I", "II", "III", "IIII", "V", "VI", "VII", "VIII", "IX", "X", "XI" }
function C.roman(bb, r, t)
    local p = D.fitted(bb, r, 320, 320)
    p:ring(160, 160, 155, 5, 1)
    for i, s in ipairs(ROMAN) do
        local a = (i - 1) * pi / 6
        p:text(160 + sin(a) * 118, 160 - cos(a) * 122, s, { font = "serif", size = 32, align = "center" })
    end
    local h, m = angles(t)
    hand(p, h, 0, 64, 9); hand(p, m, 0, 100, 5)
    p:disc(160, 160, 8)
end

function M.month(p, x, y, w, h, date, big)
    local first = (date.wday - 1 - (date.day - 1)) % 7            -- weekday of the 1st, Sunday = 0
    local lead = (first + 6) % 7                                   -- weeks start on Monday
    local days = ({ 31, (date.year % 4 == 0 and (date.year % 100 ~= 0 or date.year % 400 == 0)) and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 })[date.month]
    local rows = math.ceil((lead + days) / 7) + 1
    local cw, ch = w / 7, h / rows
    local fs = min(ch * 0.66, cw * 0.5)
    for i, n in ipairs({ "M", "T", "W", "T", "F", "S", "S" }) do p:text(x + (i - 0.5) * cw, y + ch / 2, n, { size = fs * 0.9, align = "center", color = MID }) end
    for d = 1, days do
        local c, l = (lead + d - 1) % 7, floor((lead + d - 1) / 7) + 1
        local cx, cy = x + (c + 0.5) * cw, y + (l + 0.5) * ch
        if d == date.day then p:rrect(cx - cw * 0.42, cy - ch * 0.46, cw * 0.84, ch * 0.92, 6, INK) end
        p:text(cx, cy, d, { font = big and "bold" or "semi", size = fs, align = "center", color = d == date.day and PAPER or INK })
    end
end
function C.month(bb, r, t)
    if tall(r) then
        local p = D.fitted(bb, r, 420, 480)
        p:fit(0, 0, 420, 170, short(t), { sample = wide(t) })
        M.month(p, 0, 200, 420, 280, t.date)
    else
        local p = D.fitted(bb, r, 700, 340)
        p:fit(0, 60, 330, 150, short(t), { sample = wide(t) })
        p:text(165, 262, Data.MONTHS[t.date.month], { font = "bold", size = 34, align = "center" })
        M.month(p, 370, 0, 330, 340, t.date)
    end
end

M.CLOCKS = {
    { "block", "Block" }, { "flip", "Flip" }, { "dial", "Dial" }, { "words", "Words" }, { "classic", "Classic" }, { "night", "Night", dark = true },
    { "daybar", "Day bar" }, { "hand", "Handwritten" }, { "split", "Split" }, { "outline", "Outline" }, { "dots", "Dots" }, { "digital", "Digital" },
    { "ruler", "Ruler" }, { "rings", "Rings" }, { "roman", "Roman" }, { "month", "Month" },
}

-- ------------------------------------------------------------------ timers
-- c: r (reading: digits, label, right, fraction), t (the timer), down
-- Each returns { paint(digits, shown) }: draws the digits, or with `shown` only
-- those that changed since, and returns the rectangles it drew.

local function digits_in(bb, box, sample, o)
    o = o or {}
    local p = D.pen(bb, 1, box.x, box.y)
    local size = D.fit("num", sample, box.w, box.h * 0.92, -0.02, true)
    return { paint = function(s, shown) return p:digits(box.w / 2, box.h / 2, s, size, o, shown) end }
end
-- Upright: hours and minutes above the seconds.
local function stacked(bb, box, sample)
    local p = D.pen(bb, 1, box.x, box.y)
    local size = D.fit("num", (sample:gsub(":%d+$", "")), box.w, box.h * 0.44, -0.02, true)
    return { paint = function(s, shown)
        local a, b = s:match("^(.*):(%d+)$")
        local a0, b0 = (shown or ""):match("^(.*):(%d+)$")
        local out = p:digits(box.w / 2, box.h * 0.25, a, size, nil, a0)
        for _, r in ipairs(p:digits(box.w / 2, box.h * 0.77, b, size, nil, b0)) do out[#out + 1] = r end
        return out
    end }
end
local function sample(c) return (c.r.digits:gsub("%d", "0")) end
local function name(c) return c.t.title end

local T = {}

-- The full window: title, Timer/Countdown switch, digits and the bar.
function T.bar(bb, r, c)
    local p = D.pen(bb, 1, r.x, r.y)
    local s = max(20, min(44, r.w / 17, r.h / 9))
    local small = max(17, min(24, s * 0.72))
    local sw = small * 9.6
    local show_switch = r.w > 330
    -- A long title gets smaller, then takes a second line.
    local room = show_switch and r.w - sw - 16 or r.w
    local ts = max(s * 0.72, min(s, floor(s * room / D.width("bold", s, name(c)))))
    local two = D.width("bold", ts, name(c)) > room and r.h > 400
    if two then p:wrap(0, 0, room, name(c), { font = "bold", size = ts, lines = 2 })
    else p:text(0, s * 0.45, name(c), { font = "bold", size = ts, max = room }) end
    local extra = two and ts * 1.2 or 0
    if c.t.sub ~= "" then p:text(0, s * 1.5 + extra, c.t.sub, { font = "med", size = max(17, s * 0.7), color = MID, max = r.w }) end
    if show_switch then
        local h = small * 1.75
        local x = r.w - sw
        p:rrect(x, 0, sw, h, 8, PAPER, INK, 2)
        local w1 = sw * 0.41
        if c.down then p:rrect(x + w1, 0, sw - w1, h, 8, INK); p:rect(x + w1, 0, 10, h) else p:rrect(x, 0, w1, h, 8, INK); p:rect(x + w1 - 10, 0, 10, h) end
        p:text(x + w1 / 2, h / 2, "Timer", { size = small * 0.88, align = "center", color = c.down and INK or PAPER })
        p:text(x + w1 + (sw - w1) / 2, h / 2, "Countdown", { size = small * 0.88, align = "center", color = c.down and PAPER or INK })
        c.switch = { x = r.x + x - 20, y = r.y - 20, w = sw + 40, h = h + 40 }
    end
    local bh = max(12, r.h / 22)
    local by = r.h - small * 1.5 - bh - 6
    local n, on = 30, floor(30 * c.r.fraction + 0.5)
    for i = 0, n - 1 do p:rect(i * r.w / n, by, r.w / n - 4, bh, i < on and INK or SOFT) end
    local rw = p:text(r.w, r.h - small * 0.5, c.r.right, { size = small, align = "right", max = r.w })
    if r.w - rw > small * 5 then p:text(0, r.h - small * 0.5, c.r.label, { size = small, max = r.w - rw - 8 }) end
    local top = s * 2.1 + extra
    local box = { x = floor(r.x), y = floor(r.y + top), w = floor(r.w), h = floor(by - top - r.h * 0.05) }
    local d = (box.h > box.w * 0.9 and stacked or digits_in)(bb, box, sample(c))
    d.paint(c.r.digits)
    return d
end

local BEAT = { 0, 0, 14, 0, 20, -10, 26, 0, 34, 0, 38, 9, 44, -88, 51, 34, 56, 0, 68, 0, 76, -17, 86, 0, 112, 0 }
function T.heartbeat(bb, r, c)
    local p = D.fitted(bb, r, 512, 379)
    local all, done = {}, {}
    local cut = 28 + 456 * c.t.fraction
    for b = 0, 3 do
        for i = 1, #BEAT, 2 do all[#all + 1] = 28 + b * 114 + BEAT[i]; all[#all + 1] = 130 + BEAT[i + 1] end
    end
    local hx, hy = 28, 130
    done = { 28, 130 }
    for i = 1, #all - 2, 2 do
        local x1, y1, x2, y2 = all[i], all[i + 1], all[i + 2], all[i + 3]
        if x2 <= cut then done[#done + 1] = x2; done[#done + 1] = y2; hx, hy = x2, y2
        elseif x1 < cut then
            hx, hy = cut, y1 + (y2 - y1) * (cut - x1) / (x2 - x1)
            done[#done + 1] = hx; done[#done + 1] = hy
        end
    end
    p:path(all, 2, LINE)
    if #done > 2 then p:path(done, 7) end
    p:disc(hx, hy, 11)
    p:text(484, 318, name(c), { size = 23, align = "right", max = 200 })
    p:text(484, 346, c.r.right, { size = 23, align = "right", max = 200 })
    local d = digits_in(bb, p:area(28, 252, 246, 104), sample(c))
    d.paint(c.r.digits)
    return d
end

function T.ring(bb, r, c)
    local p = D.fitted(bb, r, 344, 344)
    p:ring(172, 172, 154, 30, 1, SOFT)
    p:ring(172, 172, 154, 30, c.r.fraction)
    p:text(172, 100, name(c), { size = 20, align = "center", max = 180 })
    p:text(172, 240, c.r.right, { size = 21, align = "center", max = 190 })
    local d = digits_in(bb, p:area(56, 124, 232, 92), sample(c))
    d.paint(c.r.digits)
    return d
end

function T.flip(bb, r, c)
    local parts = {}
    for s in c.r.digits:gmatch("[^:]+") do parts[#parts + 1] = s end
    local n = #parts
    local up = r.h > r.w * 1.05 and n == 2
    local W, H = up and 300 or n * 220 - 16, up and 470 or 250
    local p = D.fitted(bb, r, W, H)
    local function card(i, s)
        local x, y, w, h = up and 0 or (i - 1) * 220, up and (i - 1) * 208 or 0, up and 300 or 204, 192
        p:rrect(x, y, w, h, 14, INK)
        p:fit(x + 12, y + 24, w - 24, h - 48, s, { color = PAPER, cells = true, sample = #s < 3 and "00" or s })
        p:rect(x, y + h / 2 - 2, w, 4, PAPER)
    end
    for i, s in ipairs(parts) do card(i, s) end
    p:text(W / 2, H - 22, up and name(c) or name(c) .. ", " .. c.r.right:gsub("^%u", string.lower), { size = 23, align = "center", max = W })
    return { paint = function(s, shown)
        local i, old, out = 0, {}, {}
        for q in (shown or c.r.digits):gmatch("[^:]+") do old[#old + 1] = q end
        for q in s:gmatch("[^:]+") do
            i = i + 1
            if q ~= old[i] then
                local a = p:area(up and 0 or (i - 1) * 220, up and (i - 1) * 208 or 0, up and 300 or 204, 192)
                bb:paintRect(a.x, a.y, a.w, a.h, PAPER)
                card(i, q)
                out[#out + 1] = a
            end
        end
        return out
    end }
end

function T.squares(bb, r, c)
    local p = D.fitted(bb, r, 512, 379)
    local mins = max(1, math.ceil(c.t.planned / 60))
    local per = math.ceil(mins / 120)               -- minutes in one square
    local n = math.ceil(mins / per)
    local cols = n <= 30 and 10 or n <= 60 and 12 or 15
    local rows = math.ceil(n / cols)
    local on = floor(n * c.r.fraction + 0.5)
    local cw, ch = 462 / cols, min(212 / rows, 462 / cols)
    for i = 0, n - 1 do
        local full = c.down and i >= n - on or not c.down and i < on
        p:rrect(28 + (i % cols) * cw, 146 + floor(i / cols) * ch, cw - 6, ch - 6, 3, full and INK or SOFT)
    end
    p:text(484, 86, name(c), { size = 22, align = "right", max = 196 })
    p:text(484, 114, per == 1 and "1 square = 1 minute" or "1 square = " .. per .. " minutes", { font = "med", size = 20, align = "right" })
    local d = digits_in(bb, p:area(28, 22, 246, 100), sample(c))
    d.paint(c.r.digits)
    return d
end

function T.tank(bb, r, c)
    local level = floor(r.h * (1 - c.r.fraction) + 0.5)
    local k = min(r.w / 512, r.h / 379)
    local cy = r.y + r.h / 2 + 20 * k
    local p = D.pen(bb, 1, r.x, r.y)
    p:text(r.w / 2, cy - r.y - 128 * k, name(c), { size = 26 * k, align = "center", max = r.w * 0.9 })
    p:text(r.w / 2, cy - r.y + 128 * k, c.r.right, { size = 24 * k, align = "center" })
    if level < r.h then p:invert(0, level, r.w, r.h - level) end
    local w, h = floor(min(r.w * 0.92, 440 * k)), floor(180 * k)
    local box = { x = floor(r.x + (r.w - w) / 2), y = floor(cy - h / 2), w = w, h = h }
    local d = digits_in(bb, box, sample(c))
    local plain = d.paint
    d.paint = function(s, shown)
        local out = plain(s, shown)
        for _, q in ipairs(out) do
            local from = max(q.y, r.y + level)
            if from < q.y + q.h then bb:invertRect(q.x, from, q.w, q.y + q.h - from) end
        end
        return out
    end
    d.paint(c.r.digits)
    return d
end

function T.dial(bb, r, c)
    local up = r.h > r.w
    local p = D.fitted(bb, r, up and 360 or 520, up and 480 or 360)
    local whole = c.t.planned <= 3600 and 3600 or c.t.planned
    local f = c.down and max(0, c.t.left) / whole or min(1, c.t.elapsed / whole)
    for i = 0, 59 do
        local a, l = i * pi / 30, i % 5 == 0 and 168 or 156
        p:line(180 + sin(a) * 146, 180 - cos(a) * 146, 180 + sin(a) * l, 180 - cos(a) * l, i % 5 == 0 and 6 or 2)
    end
    p:pie(180, 180, 132, f)
    p:disc(180, 180, 13); p:disc(180, 180, 8, PAPER)
    local mins = c.down and (c.t.over and floor(-c.t.left / 60) or math.ceil(c.t.left / 60)) or floor(c.t.elapsed / 60)
    local x = up and 180 or 440
    p:text(x, up and 404 or 158, mins, { font = "num", size = 112, align = "center" })
    p:text(x, up and 460 or 220, c.down and (c.t.over and "min over" or "min left") or "min done", { size = 24, align = "center" })
    if not up then p:text(440, 254, c.r.right, { font = "med", size = 19, align = "center", max = 150 }) end
end

function T.hourglass(bb, r, c)
    local up = r.h > r.w
    local p = D.fitted(bb, r, up and 260 or 500, up and 470 or 330)
    local ox = up and 35 or 0
    local q = D.pen(bb, p.k, p.ox + ox * p.k, p.oy + 8 * p.k)
    local gone = c.t.fraction
    -- half width of the glass at height y (0 at the top, 298 at the bottom)
    local function half(y)
        local d = math.abs(y - 155) / 143
        return 11 + 60 * (1 - (1 - min(1, d * 1.15)) ^ 2) ^ 0.9
    end
    local function glass(y0, y1, inset)
        local a, b = {}, {}
        for i = 0, 40 do
            local y = y0 + (y1 - y0) * i / 40
            local w = max(0, half(y) - inset)
            a[#a + 1] = 95 - w; a[#a + 1] = y
            table.insert(b, 1, y); table.insert(b, 1, 95 + w)
        end
        for _, v in ipairs(b) do a[#a + 1] = v end
        return a
    end
    q:poly({ glass(12, 298, -4) }); q:poly({ glass(12, 298, 4) }, PAPER)
    q:rect(6, 6, 178, 12); q:rect(6, 292, 178, 12)
    if gone < 1 then
        q:poly({ glass(150 - 112 * math.sqrt(1 - gone), 152, 11) })
        if not c.t.stopped then q:rect(93.5, 150, 3, 130) end
    end
    if gone > 0 then q:poly({ glass(286 - 108 * math.sqrt(gone), 286, 11) }) end
    local box = up and p:area(0, 330, 260, 96) or p:area(222, 92, 274, 112)
    p:text(up and 130 or 359, up and 446 or 232, name(c), { size = 23, align = "center", max = up and 260 or 270 })
    if not up then p:text(359, 262, c.r.right, { font = "med", size = 21, align = "center", max = 270 }) end
    local d = digits_in(bb, box, sample(c))
    d.paint(c.r.digits)
    return d
end

function T.digital(bb, r, c)   -- drawn on black by the window
    local p = D.fitted(bb, r, 512, 340)
    p:text(256, 44, name(c), { size = 27, align = "center", max = 470 })
    p:text(256, 302, c.r.right, { size = 25, align = "center", max = 470 })
    local box = p:area(16, 82, 480, 180)
    segments(bb, box, c.r.digits)
    return { paint = function(s, shown) return segments(bb, box, s, nil, shown) end }
end

M.TIMERS = {
    { "bar", "Bar" }, { "heartbeat", "Heartbeat" }, { "ring", "Ring" }, { "flip", "Flip" }, { "squares", "Squares" }, { "tank", "Tank" },
    { "dial", "Dial" }, { "hourglass", "Hourglass" }, { "digital", "Digital, dark", dark = true },
}

local function find(list, id)
    for _, s in ipairs(list) do if s[1] == id then return s end end
    return list[1]
end

function M.clock(bb, r, id, t)
    local s = find(M.CLOCKS, id)
    C[s[1]](bb, r, t)
    return s.dark
end

-- As above; dark styles are inverted here, digits included.
function M.timer(bb, r, id, c)
    local s = find(M.TIMERS, id)
    local d = T[s[1]](bb, r, c)
    return d, s.dark
end
function M.is_dark_timer(id) return find(M.TIMERS, id).dark end
function M.is_dark_clock(id) return find(M.CLOCKS, id).dark end

return M
