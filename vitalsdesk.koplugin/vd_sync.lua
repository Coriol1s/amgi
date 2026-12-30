-- Talks to the Vitals relay from a background process, so the clock never waits
-- for the network. The process keeps the relay's live connection open, fetches
-- what changed, and passes it on through a pipe, one line of JSON at a time.
local ffi = require("ffi")
local ffiutil = require("ffi/util")
local Data = require("vd_data")
local C = ffi.C
pcall(ffi.cdef, "int getppid(void);")
pcall(ffi.cdef, "ssize_t read(int, void *, size_t);")
pcall(ffi.cdef, "int close(int);")

local M = {}
M.__index = M

local dir = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local PING, PONG_WAIT, KEEP_DAYS = 45, 20, 60

function M.address(text)
    local s = tostring(text or ""):gsub("%s+", ""):gsub("/+$", "")
    if s == "" then return nil end
    if not s:find("://", 1, true) then s = "https://" .. s end
    local scheme, host, port = s:match("^(https?)://([^/:]+):?(%d*)$")
    if not host then return nil, "That address doesn't look right" end
    local home = host == "localhost" or host:match("^127%.") or host:match("^192%.168%.") or host:match("^10%.")
    if scheme == "http" and not home then return nil, "The address must start with https://" end
    return { tls = scheme == "https", host = host, port = tonumber(port) or (scheme == "https" and 443 or 80), text = s }
end

-- ------------------------------------------------------------- in the process

local function covers(pattern, host)
    pattern, host = pattern:lower(), host:lower()
    if pattern == host then return true end
    local rest = pattern:match("^%*(%..+)$")
    return rest ~= nil and host:match("^[^.]+(%..+)$") == rest
end

local function dial(to, timeout)
    -- IPv4 only: this Kindle has no IPv6, and trying it hides the real reason of a failure.
    local socket = require("socket")
    local s = assert((socket.tcp4 or socket.tcp)())
    s:settimeout(timeout)
    assert(s:connect(to.host, to.port))
    if to.tls then
        local ssl = require("ssl")
        s = assert(ssl.wrap(s, { mode = "client", protocol = "any", options = { "all", "no_sslv2", "no_sslv3" }, verify = "peer", cafile = dir .. "cacert.pem" }))
        s:sni(to.host)
        s:settimeout(timeout)
        local ok, why = s:dohandshake()
        if not ok then s:close(); error("secure connection failed: " .. tostring(why), 0) end
        local names = (s:getpeercertificate():extensions()["2.5.29.17"] or {}).dNSName or {}
        local ok_name = false
        for _, n in ipairs(names) do ok_name = ok_name or covers(n, to.host) end
        if not ok_name then s:close(); error("that server's certificate is for another address", 0) end
    end
    return s
end

local function headers(s)
    local status = assert(s:receive("*l"))
    local h = {}
    while true do
        local line = assert(s:receive("*l"))
        if line == "" then break end
        local k, v = line:match("^([^:]+):%s*(.-)%s*$")
        if k then h[k:lower()] = v end
    end
    return tonumber(status:match("^HTTP/%d%.%d (%d+)")), h
end

local function body(s, h)
    if h["transfer-encoding"] and h["transfer-encoding"]:lower():find("chunked", 1, true) then
        local out = {}
        while true do
            local n = tonumber(assert(s:receive("*l")):match("^%x+"), 16)
            if n > 0 then out[#out + 1] = assert(s:receive(n)) end
            assert(s:receive("*l"))
            if n == 0 then return table.concat(out) end
        end
    end
    return assert(s:receive(tonumber(h["content-length"]) or 0))
end

-- One public file over https. The connection is kept for the next file, and a
-- dropped one is tried again, a little later each time.
local kept = {}
function M.get(url)
    local origin, path = url:match("^(https?://[^/]+)(/.*)$")
    local to, why = assert(M.address(origin)), nil
    for try = 1, 5 do
        local ok, status, h, data = pcall(function()
            if kept.origin ~= origin or not kept.conn then kept = { origin = origin, conn = dial(to, 20) } end
            assert(kept.conn:send(("GET %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: VitalsDesk\r\n\r\n"):format(path, to.host)))
            local st, hd = headers(kept.conn)
            return st, hd, body(kept.conn, hd)
        end)
        if ok and status == 200 then
            if (h.connection or ""):lower() == "close" then kept.conn:close(); kept = {} end
            return data
        end
        if kept.conn then kept.conn:close() end
        kept = {}
        if ok and status == 404 then error("no update has been published yet", 0) end
        why = ok and "GitHub answered " .. tostring(status) or tostring(status)
        if why:find("certificate", 1, true) then break end
        if try < 5 then require("socket").sleep(try * 2) end
    end
    error("the connection to GitHub kept failing (" .. why:gsub("^.-:%d+: ", "") .. "). Try again in a minute", 0)
end

local HTTP_MONTHS = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }
local function http_date(s)
    local d, m, y, t = (s or ""):match("(%d+) (%a+) (%d+) (%d+:%d+:%d+)")
    return HTTP_MONTHS[m] and Data.iso(("%s-%02d-%sT%sZ"):format(y, HTTP_MONTHS[m], d, t)) or nil
end

local function worker(to, key, since, send)
    local json, socket = require("json"), require("socket")
    local conn

    local function post(text)
        local req = ("POST /sync HTTP/1.1\r\nHost: %s\r\nAuthorization: Bearer %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s")
            :format(to.host, key, #text, text)
        for try = 1, 2 do   -- a kept connection may have been closed meanwhile
            local fresh = conn == nil
            local ok, status, h, b = pcall(function()
                conn = conn or dial(to, 20)
                assert(conn:send(req))
                local st, hd = headers(conn)
                return st, hd, body(conn, hd)
            end)
            if ok then
                if (h.connection or ""):lower() == "close" then conn:close(); conn = nil end
                return status, h, b
            end
            if conn then conn:close(); conn = nil end
            if fresh or try == 2 then error(status, 0) end
        end
    end

    local function fetch()
        local status, h, b = post(json.encode({ since = since, items = setmetatable({}, json.array_mt) }):gsub('"items":{}', '"items":[]'))
        if status == 401 then error("the key was not accepted", 0) end
        if status ~= 200 then error("the relay answered " .. tostring(status), 0) end
        local r = json.decode(b)
        local m = { seq = r.seq, now = http_date(h.date), reset = since == 0 or r.seq < since or nil, items = {} }
        local oldest = os.time() - KEEP_DAYS * 86400
        for _, i in ipairs(r.items) do
            local v = type(i.v) == "string" and Data.clean(json.decode(i.v)) or nil
            if i.id == "timer" then m.timer = v and v.active or false
            elseif i.id == "feed" then m.feed = v or false
            else
                local s = v and Data.slim(i.id, v)
                if s and (s.to or s.day) and (s.to or s.day) < oldest then s = nil end
                m.items[i.id] = s or false
            end
        end
        since = r.seq
        send(m)
    end

    local function live()
        local ws = dial(to, 20)
        local function run()
            assert(ws:send(("GET /live HTTP/1.1\r\nHost: %s\r\nAuthorization: Bearer %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: %s\r\n\r\n")
                :format(to.host, key, (require("mime").b64(("%016d"):format(math.random(1, 1e9)))))))
            local status = headers(ws)
            if status == 401 then error("the key was not accepted", 0) end
            if status ~= 101 then error("live updates refused: " .. tostring(status), 0) end
            -- A client's frames must be masked; a mask of zeros leaves them as they are.
            local function frame(op, text) assert(ws:send(string.char(0x80 + op, 0x80 + #text, 0, 0, 0, 0) .. text)) end
            local waiting = false
            while true do
                ws:settimeout(waiting and PONG_WAIT or PING)
                local two, why, part = ws:receive(2)
                if not two then
                    if C.getppid() == 1 then C._exit(0) end
                    if (why ~= "timeout" and why ~= "wantread") or (part and #part > 0) or waiting then error("connection lost", 0) end
                    frame(9, "")
                    waiting = true
                else
                    waiting = false
                    ws:settimeout(20)
                    local op, n = two:byte(1) % 16, two:byte(2) % 128
                    if n == 126 then local a, b = assert(ws:receive(2)):byte(1, 2); n = a * 256 + b
                    elseif n == 127 then error("message too long", 0) end
                    local text = n > 0 and assert(ws:receive(n)) or ""
                    if op == 1 then
                        local seq = tonumber(text:match('"seq"%s*:%s*(%d+)'))
                        if seq and seq ~= since then fetch() end
                    elseif op == 8 then error("connection closed", 0)
                    elseif op == 9 then frame(10, text) end
                end
            end
        end
        local ok, why = pcall(run)
        pcall(ws.close, ws)
        return ok, why
    end

    local wait = 3
    while true do
        local at = os.time()
        local ok, why = pcall(function() fetch(); live() end)
        if os.time() - at > 60 then wait = 3 end
        if C.getppid() == 1 then C._exit(0) end
        -- A live connection that merely dropped is no news: fetching still works.
        if not ok then send({ error = tostring(why) }) end
        socket.sleep(wait)
        wait = math.min(60, wait * 2)
    end
end

-- ------------------------------------------------------------- in KOReader

-- Runs work(send) in a process of its own; poll() gives what it sent.
function M.run(work)
    local pid, fd = ffiutil.runInSubProcess(function(_, write_fd)
        local json = require("json")
        local function send(m)
            if not ffiutil.writeToFD(write_fd, json.encode(m) .. "\n") then C._exit(0) end
        end
        local ok, why = pcall(work, send)
        if not ok then send({ error = tostring(why):gsub("^.-:%d+: ", "") .. "" }) end
    end, true)
    if not pid then return nil end
    return setmetatable({ pid = pid, fd = fd, buffer = "" }, M)
end

function M.start(address, key, since)
    local to = M.address(address)
    if not to or key == "" then return nil end
    return M.run(function(send) worker(to, key, since or 0, send) end)
end

-- Messages that have arrived, without waiting.
function M:poll()
    local out = {}
    for _ = 1, 30 do
        local n = self.fd and ffiutil.getNonBlockingReadSize(self.fd) or 0
        if n == 0 then break end
        local buf = ffi.new("char[?]", n)
        local got = tonumber(C.read(self.fd, buf, n))
        if got <= 0 then break end
        self.buffer = self.buffer .. ffi.string(buf, got)
    end
    if self.buffer:find("\n", 1, true) then
        local json = require("json")
        for line in self.buffer:gmatch("([^\n]*)\n") do
            local ok, m = pcall(json.decode, line)
            if ok then out[#out + 1] = Data.clean(m) end
        end
        self.buffer = self.buffer:match("([^\n]*)$")
    end
    return out
end

function M:alive() return self.pid ~= nil and not ffiutil.isSubProcessDone(self.pid) end

function M:stop()
    if not self.pid then return end
    local pid, fd = self.pid, self.fd
    self.pid, self.fd = nil, nil
    ffiutil.terminateSubProcess(pid)
    C.close(fd)
    require("ui/uimanager"):scheduleIn(2, function() ffiutil.isSubProcessDone(pid) end)
end

return M
