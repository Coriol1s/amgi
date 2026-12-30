-- Drawing: text and smooth shapes on KOReader's screen buffer.
-- A pen draws in design coordinates: scaled by k and moved to (ox, oy).
local BB = require("ffi/blitbuffer")
local Freetype = require("ffi/freetype")
local RenderText = require("ui/rendertext")
local ffi = require("ffi")
local floor, ceil, abs, min, max = math.floor, math.ceil, math.abs, math.min, math.max
local sin, cos, pi = math.sin, math.cos, math.pi

local M = {}
M.INK, M.PAPER = BB.Color8(0x00), BB.Color8(0xFF)
M.MID, M.LINE, M.SOFT, M.TINT = BB.Color8(0x44), BB.Color8(0x88), BB.Color8(0xCC), BB.Color8(0xDD)

local dir = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
M.dir = dir

-- ---------------------------------------------------------------- text
local faces = {}
local function face(font, size)
    size = max(6, floor(size + 0.5))
    local key = font .. size
    local f = faces[key]
    if not f then
        f = { ftsize = Freetype.newFaceSize(dir .. "fonts/" .. font .. ".ttf", size), size = size, orig_size = size,
              hash = "vitalsdesk/" .. key, is_real_bold = true }
        faces[key] = f
    end
    return f
end

local REF = 200
local function glyphs(str) return str:gmatch("[%z\1-\127\194-\244][\128-\191]*") end
local function code(ch)
    local a, b, c, d = ch:byte(1, 4)
    if not b then return a end
    if not c then return (a - 192) * 64 + b - 128 end
    if not d then return (a - 224) * 4096 + (b - 128) * 64 + c - 128 end
    return (a - 240) * 262144 + (b - 128) * 4096 + (c - 128) * 64 + d - 128
end

-- Width of digits is made equal ("cells"), so a running timer doesn't wobble.
local cell_cache = {}
local function cell(f)
    local w = cell_cache[f.hash]
    if not w then
        w = 0
        for d = 48, 57 do w = max(w, RenderText:getGlyph(f, d).ax) end
        cell_cache[f.hash] = w
    end
    return w
end

local function width(f, str, track, cells)
    local w, n = 0, 0
    for ch in glyphs(str) do
        local digit = cells and ch:match("^%d$")
        w, n = w + (digit and cell(f) or RenderText:getGlyph(f, code(ch)).ax), n + 1
    end
    return w + max(0, n - 1) * (track or 0)
end

function M.width(font, size, str) return width(face(font, size), str) end

-- Height of a digit or capital, as a share of the font size.
local caps = {}
local function cap(font)
    if not caps[font] then caps[font] = RenderText:getGlyph(face(font, REF), 72).t / REF end
    return caps[font]
end

local function paint(bb, f, x, base, str, color, track, cells)
    local pen = x
    for ch in glyphs(str) do
        local g = RenderText:getGlyph(f, code(ch))
        local adv, dx = g.ax, 0
        if cells and ch:match("^%d$") then adv = cell(f); dx = (adv - g.ax) / 2 end
        bb:colorblitFrom(g.bb, floor(pen + dx + g.l + 0.5), base - g.t, 0, 0, g.bb:getWidth(), g.bb:getHeight(), color)
        pen = pen + adv + (track or 0)
    end
    return pen - x
end

local function shorten(f, str, most)
    if width(f, str) <= most then return str end
    local out, w, dots = {}, 0, width(f, "…")
    for ch in glyphs(str) do
        w = w + RenderText:getGlyph(f, code(ch)).ax
        if w + dots > most then break end
        out[#out + 1] = ch
    end
    return (table.concat(out):gsub("[%s,]+$", "")) .. "…"
end

-- ---------------------------------------------------------------- shapes
-- Fills contours with exact edge coverage. Each contour is a flat list
-- { x1, y1, x2, y2, ... }; { hole = true } cuts out.
local acc, acc_size = nil, 0
local function area(c)
    local s, n = 0, #c
    for i = 1, n, 2 do
        local x2, y2 = c[i + 2] or c[1], c[i + 3] or c[2]
        s = s + c[i] * y2 - x2 * c[i + 1]
    end
    return s
end

local function edge(a, w, h, x0, y0, x1, y1, sign)
    if y0 == y1 then return end
    if y0 > y1 then x0, y0, x1, y1, sign = x1, y1, x0, y0, -sign end
    local dxdy, x = (x1 - x0) / (y1 - y0), x0
    for y = floor(y0), min(h, ceil(y1)) - 1 do
        local row, dy = y * w, min(y + 1, y1) - max(y, y0)
        local xn, d = x + dxdy * dy, dy * sign
        local l, r = min(x, xn), max(x, xn)
        local li, ri = floor(l), ceil(r)
        if ri <= li + 1 then
            local m = 0.5 * (l + r) - li
            a[row + li] = a[row + li] + d - d * m
            a[row + li + 1] = a[row + li + 1] + d * m
        else
            local s, lf, rf = 1 / (r - l), l - li, r - ri + 1
            local a0, am = 0.5 * s * (1 - lf) ^ 2, 0.5 * s * rf * rf
            a[row + li] = a[row + li] + d * a0
            if ri == li + 2 then
                a[row + li + 1] = a[row + li + 1] + d * (1 - a0 - am)
            else
                local a1 = s * (1.5 - lf)
                a[row + li + 1] = a[row + li + 1] + d * (a1 - a0)
                for i = li + 2, ri - 2 do a[row + i] = a[row + i] + d * s end
                a[row + ri - 1] = a[row + ri - 1] + d * (1 - (a1 + (ri - li - 3) * s) - am)
            end
            a[row + ri] = a[row + ri] + d * am
        end
        x = xn
    end
end

function M.fill(bb, contours, color)
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
    for _, c in ipairs(contours) do
        for i = 1, #c, 2 do
            x0, x1, y0, y1 = min(x0, c[i]), max(x1, c[i]), min(y0, c[i + 1]), max(y1, c[i + 1])
        end
    end
    if x1 <= x0 or y1 <= y0 then return end
    x0, y0 = floor(x0), floor(y0)
    local w, h = ceil(x1) - x0 + 2, ceil(y1) - y0 + 1
    if w * h > 4e6 then return end
    if w * h + 2 > acc_size then acc_size = w * h + 2; acc = ffi.new("float[?]", acc_size) end
    ffi.fill(acc, (w * h + 2) * 4)
    for _, c in ipairs(contours) do
        local s = (area(c) > 0 and 1 or -1) * (c.hole and -1 or 1)
        for i = 1, #c, 2 do
            edge(acc, w, h, c[i] - x0, c[i + 1] - y0, (c[i + 2] or c[1]) - x0, (c[i + 3] or c[2]) - y0, s)
        end
    end
    local mask = BB.new(w, h, BB.TYPE_BB8)
    local px, stride = ffi.cast("uint8_t*", mask.data), tonumber(mask.stride)
    for y = 0, h - 1 do
        local sum, row, out = 0, y * w, y * stride
        for x = 0, w - 1 do
            sum = sum + acc[row + x]
            px[out + x] = min(abs(sum), 1) * 255 + 0.5
        end
    end
    bb:colorblitFrom(mask, x0, y0, 0, 0, w, h, color)
    mask:free()
end

local function arc_points(c, cx, cy, r, a0, a1)   -- angles from 12 o'clock, clockwise
    local n = max(2, ceil(abs(a1 - a0) * max(4, math.sqrt(r) * 1.6)))
    for i = 0, n do
        local a = a0 + (a1 - a0) * i / n
        c[#c + 1], c[#c + 2] = cx + sin(a) * r, cy - cos(a) * r
    end
    return c
end

local function quad(x1, y1, x2, y2, w)
    local dx, dy = x2 - x1, y2 - y1
    local l = math.sqrt(dx * dx + dy * dy)
    if l == 0 then return { x1, y1, x1, y1, x1, y1 } end
    local nx, ny = -dy / l * w / 2, dx / l * w / 2
    return { x1 + nx, y1 + ny, x2 + nx, y2 + ny, x2 - nx, y2 - ny, x1 - nx, y1 - ny }
end

-- ---------------------------------------------------------------- pen
local Pen = {}
Pen.__index = Pen

function M.pen(bb, k, ox, oy)
    return setmetatable({ bb = bb, k = k or 1, ox = ox or 0, oy = oy or 0 }, Pen)
end

-- A pen whose dw x dh design area sits in the middle of rectangle r.
function M.fitted(bb, r, dw, dh)
    local k = min(r.w / dw, r.h / dh)
    return M.pen(bb, k, r.x + (r.w - dw * k) / 2, r.y + (r.h - dh * k) / 2)
end

function Pen:X(x) return floor(self.ox + x * self.k + 0.5) end
function Pen:Y(y) return floor(self.oy + y * self.k + 0.5) end
function Pen:rect(x, y, w, h, color)
    local x0, y0, x1, y1 = self:X(x), self:Y(y), self:X(x + w), self:Y(y + h)
    self.bb:paintRect(x0, y0, max(1, x1 - x0), max(1, y1 - y0), color or M.INK)
end
function Pen:area(x, y, w, h)
    local x0, y0 = self:X(x), self:Y(y)
    return { x = x0, y = y0, w = self:X(x + w) - x0, h = self:Y(y + h) - y0 }
end

-- y is the middle of the capitals. o: font, size, align ("center", "right"),
-- color, max (shorten to this width), track, cells, strike.
function Pen:text(x, y, str, o)
    o = o or {}
    str = tostring(str)
    local font, k = o.font or "semi", self.k
    local f = face(font, (o.size or 24) * k)
    if o.max then str = shorten(f, str, o.max * k) end
    local track = (o.track or 0) * f.size
    local w = width(f, str, track, o.cells)
    local px = self.ox + x * k
    if o.align == "center" then px = px - w / 2 elseif o.align == "right" then px = px - w end
    local h = cap(font) * f.size
    local base = floor(self.oy + y * k + h / 2 + 0.5)
    if o.outline then
        local r = o.outline * k
        for i = 0, 23 do
            local a = i * pi / 12
            paint(self.bb, f, floor(px + cos(a) * r + 0.5), base + floor(sin(a) * r + 0.5), str, o.color or M.INK, track, o.cells)
        end
        paint(self.bb, f, floor(px + 0.5), base, str, M.PAPER, track, o.cells)
    else
        paint(self.bb, f, floor(px + 0.5), base, str, o.color or M.INK, track, o.cells)
    end
    if o.strike then
        self.bb:paintRect(floor(px), floor(base - h * 0.42), ceil(w), max(1, floor(f.size / 11)), o.color or M.INK)
    end
    return w / k
end

-- Size at which str is at most w wide with digits at most h high.
function M.fit(font, str, w, h, track, cells)
    local f = face(font, REF)
    return min(w / width(f, str, (track or 0) * REF, cells), h / cap(font) / REF) * REF
end

-- Digits filling the box, centred; returns the size used.
function Pen:fit(x, y, w, h, str, o)
    o = o or {}
    o.font = o.font or "num"
    o.track = o.track or -0.02
    o.size = M.fit(o.font, o.sample or str, w, h, o.track, o.cells)
    o.align = "center"
    self:text(x + w / 2, y + h / 2, str, o)
    return o.size
end

-- Digits centred on (cx, cy) in equal cells. With `old`, the text shown there now,
-- only the characters that differ are drawn again. Returns the rectangles drawn.
function Pen:digits(cx, cy, str, size, o, old)
    o = o or {}
    local font, back = o.font or "num", o.back or M.PAPER
    local f = face(font, size * self.k)
    local track = -0.02 * f.size
    local h = cap(font) * f.size
    local x = self.ox + cx * self.k - width(f, str, track, true) / 2
    local y0, y1 = floor(self.oy + cy * self.k - h / 2) - 4, ceil(self.oy + cy * self.k + h / 2) + 4
    local base = floor(self.oy + cy * self.k + h / 2 + 0.5)
    if old and #old ~= #str then old = nil end
    local out, draw, n = {}, {}, 0
    for ch in glyphs(str) do
        n = n + 1
        local w = (ch:match("^%d$") and cell(f) or RenderText:getGlyph(f, code(ch)).ax) + (n < #str and track or 0)
        if not old or old:sub(n, n) ~= ch then
            local r = { x = floor(x), y = y0, w = floor(x + w) - floor(x), h = y1 - y0 }
            self.bb:paintRect(r.x, r.y, r.w, r.h, back)
            draw[#draw + 1] = { x, ch }
            out[#out + 1] = r
        end
        x = x + w
    end
    for _, d in ipairs(draw) do paint(self.bb, f, d[1], base, d[2], o.color or M.INK, 0, true) end
    return out
end

-- Wrapped text from the top of a box; returns the height used. Draws nothing if dry.
function Pen:wrap(x, y, w, str, o, dry)
    local f, lh = face(o.font or "med", o.size * self.k), o.size * 1.2
    local lines, line = {}, ""
    for word in str:gmatch("%S+") do
        local try = line == "" and word or line .. " " .. word
        if line ~= "" and width(f, try) > w * self.k then lines[#lines + 1] = line; line = word else line = try end
    end
    lines[#lines + 1] = line
    local n = min(#lines, o.lines or 99)
    if n < #lines then lines[n] = lines[n] .. "…" end
    if not dry then
        for i = 1, n do self:text(x + (o.align == "center" and w / 2 or 0), y + lh * (i - 0.5), lines[i], setmetatable({ font = o.font or "med", max = w }, { __index = o })) end
    end
    return n * lh
end

function Pen:poly(contours, color)
    local out = {}
    for i, c in ipairs(contours) do
        local t = { hole = c.hole }
        for j = 1, #c, 2 do t[j], t[j + 1] = self.ox + c[j] * self.k, self.oy + c[j + 1] * self.k end
        out[i] = t
    end
    M.fill(self.bb, out, color or M.INK)
end
function Pen:disc(cx, cy, r, color) self:poly({ arc_points({}, cx, cy, r, 0, 2 * pi) }, color) end
-- Part of a ring from the top, clockwise; f = share of the circle.
function Pen:ring(cx, cy, r, w, f, color)
    if f <= 0 then return end
    local a = min(1, f) * 2 * pi
    if f >= 1 then
        local inner = arc_points({}, cx, cy, r - w / 2, 0, a); inner.hole = true
        self:poly({ arc_points({}, cx, cy, r + w / 2, 0, a), inner }, color)
    else
        self:poly({ arc_points(arc_points({}, cx, cy, r + w / 2, 0, a), cx, cy, r - w / 2, a, 0) }, color)
    end
end
function Pen:pie(cx, cy, r, f, color)
    if f <= 0 then return end
    self:poly({ arc_points(f < 1 and { cx, cy } or {}, cx, cy, r, 0, min(1, f) * 2 * pi) }, color)
end
function Pen:line(x1, y1, x2, y2, w, color) self:poly({ quad(x1, y1, x2, y2, w) }, color) end
function Pen:path(p, w, color)
    local c = {}
    for i = 1, #p - 2, 2 do
        c[#c + 1] = quad(p[i], p[i + 1], p[i + 2], p[i + 3], w)
        if i > 1 then c[#c + 1] = arc_points({}, p[i], p[i + 1], w / 2, 0, 2 * pi) end
    end
    self:poly(c, color)
end
function Pen:rrect(x, y, w, h, r, fill, border, bw)
    if border then
        self:rrect(x, y, w, h, r, border)
        x, y, w, h, r = x + bw, y + bw, w - 2 * bw, h - 2 * bw, max(0, r - bw)
    end
    local a = self:area(x, y, w, h)
    r = floor(min(r * self.k, a.w / 2, a.h / 2))
    if r < 1 then self.bb:paintRect(a.x, a.y, a.w, a.h, fill); return end
    self.bb:paintRect(a.x, a.y + r, a.w, a.h - 2 * r, fill)
    for _, top in ipairs({ true, false }) do
        local y0 = top and a.y or a.y + a.h - r
        self.bb:paintRect(a.x + r, y0, a.w - 2 * r, r, fill)
        local cy = top and a.y + r or a.y + a.h - r
        for _, left in ipairs({ true, false }) do
            local cx = left and a.x + r or a.x + a.w - r
            local q = (top and (left and 3 or 0) or (left and 2 or 1)) * pi / 2
            M.fill(self.bb, { arc_points({ cx, cy }, cx, cy, r, q, q + pi / 2) }, fill)
        end
    end
end
function Pen:hatch(x, y, w, h)
    local a, s = self:area(x, y, w, h), max(8, floor(10 * self.k))
    for j = 0, a.h - 1 do
        for i = -(j % s), a.w, s do
            local l, r = max(0, i), min(a.w, i + floor(s / 3))
            if r > l then self.bb:paintRect(a.x + l, a.y + j, r - l, 1, M.SOFT) end
        end
    end
end
function Pen:invert(x, y, w, h)
    local a = self:area(x, y, w, h)
    self.bb:invertRect(a.x, a.y, a.w, a.h)
end

-- Tick circles: "done", "run", "todo". cx, cy = middle, d = size.
function Pen:mark(kind, cx, cy, d, ink, paper)
    ink, paper = ink or M.INK, paper or M.PAPER
    if kind == "todo" then self:ring(cx, cy, d * 0.42, max(2, d * 0.09), 1, ink); return end
    self:disc(cx, cy, d * 0.47, ink)
    if kind == "run" then
        self:poly({ { cx - d * 0.12, cy - d * 0.21, cx + d * 0.24, cy, cx - d * 0.12, cy + d * 0.21 } }, paper)
    else
        self:path({ cx - d * 0.22, cy + d * 0.02, cx - d * 0.06, cy + d * 0.18, cx + d * 0.24, cy - d * 0.16 }, d * 0.11, paper)
    end
end

function Pen:bar(x, y, w, h, f)
    self:rrect(x, y, w, h, h / 2, M.PAPER, M.INK, 2)
    if f > 0 then self:rrect(x, y, max(h, w * min(1, f)), h, h / 2, M.INK) end
end

return M
