-- Updates over Wi-Fi: fetches a newer version, checks every file, and swaps it in.
-- The version before stays in KOReader's settings folder, to go back to.
local DataStorage = require("datastorage")
local Sync = require("vd_sync")
local dir = require("vd_draw").dir
local lfs = require("libs/libkoreader-lfs")

local M = { base = "https://raw.githubusercontent.com/Coriol1s/amgi/vitals-desk/" }

local function here() return (dir:gsub("/+$", "")) end
local function place(name) return DataStorage:getSettingsDir() .. "/vitalsdesk-" .. name end

local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end
local function write(path, s)
    local f = assert(io.open(path, "wb"))
    local ok = f:write(s) and f:flush()
    f:close()
    assert(ok and read(path) == s, "the Kindle's storage is full")
end
local function remove(path)
    if lfs.attributes(path, "mode") == "directory" then
        for name in lfs.dir(path) do if name ~= "." and name ~= ".." then remove(path .. "/" .. name) end end
        lfs.rmdir(path)
    else os.remove(path) end
end

function M.version(path)
    local text = read((path or here()) .. "/_meta.lua")
    return text and text:match('version%s*=%s*"([%d.]+)"')
end
function M.previous() return M.version(place("previous")) end

function M.newer(a, b)   -- is version a newer than b?
    local x, y = a:gmatch("%d+"), b:gmatch("%d+")
    for _ = 1, 4 do
        local m, n = tonumber(x() or 0), tonumber(y() or 0)
        if m ~= n then return m > n end
    end
    return false
end

local function manifest()
    local m = require("json").decode(Sync.get(M.base .. "update.json"))
    assert(type(m.version) == "string" and type(m.files) == "table" and #m.files > 0, "the update list can't be read")
    return m
end

-- Both run in a process of their own and answer through the pipe.
function M.check()
    return Sync.run(function(send)
        local m = manifest()
        send({ version = m.version, notes = m.notes or "" })
    end)
end

function M.fetch(version)
    return Sync.run(function(send)
        local sha = require("ffi/sha2").sha256
        local m, new = manifest(), place("new")
        assert(m.version == version, "a different version has just come out, check again")
        for _, d in ipairs({ new, new .. "/fonts" }) do
            assert(lfs.attributes(d, "mode") == "directory" or lfs.mkdir(d), "the update folder can't be made")
        end
        local main, listed = nil, { fonts = true }
        for i, f in ipairs(m.files) do
            assert(f.path:match("^[%w_]+%.%w+$") or f.path:match("^fonts/[%w_]+%.%w+$"), "the update list has a strange file name")
            main = main or f.path == "main.lua"
            listed[f.path] = true
            -- Files that are the same, or that arrived before the connection dropped, are kept.
            local data = read(new .. "/" .. f.path)
            if not data or sha(data) ~= f.sha256 then data = read(here() .. "/" .. f.path) end
            if not data or sha(data) ~= f.sha256 then
                data = Sync.get(M.base .. "vitalsdesk.koplugin/" .. f.path)
                assert(sha(data) == f.sha256, f.path .. " arrived damaged, or the update is still being published")
            end
            write(new .. "/" .. f.path, data)
            send({ step = i, of = #m.files })
        end
        for _, d in ipairs({ "", "fonts/" }) do
            for name in lfs.dir(new .. "/" .. d) do
                if name ~= "." and name ~= ".." and not listed[d .. name] then remove(new .. "/" .. d .. name) end
            end
        end
        assert(main and M.version(new) == version, "the update is not complete")
        send({ ready = true })
    end)
end

-- Puts the folder `from` in place of the plugin and keeps the old one as "previous".
local function swap(from)
    local now, old, aside = here(), place("previous"), place("aside")
    remove(aside)
    assert(os.rename(from, aside))
    remove(old)
    local ok, why = os.rename(now, old)
    if not ok then os.rename(aside, from); error(why, 0) end
    ok, why = os.rename(aside, now)
    if not ok then os.rename(old, now); error(why, 0) end
end
function M.install() return pcall(swap, place("new")) end
function M.go_back() return pcall(swap, place("previous")) end

return M
