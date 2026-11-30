-- Scenario (a profile WITHOUT aiRead): the baseline for mem-profile.lua. KOReader alone at idle,
-- reading the same mock book (pass its EPUB in KO_MEM_BOOK) for 30 page turns, and closed again.
local dev = ...
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local book = assert(os.getenv("KO_MEM_BOOK"), "set KO_MEM_BOOK to an EPUB path")

local function status()
    local out = {}
    local file = io.open("/proc/self/status")
    if not file then return out end
    for line in file:lines() do
        local key, value = line:match("^(%a+):%s+(%d+)")
        if key then out[key] = tonumber(value) end
    end
    file:close()
    return out
end

local function reset_peak()
    local file = io.open("/proc/self/clear_refs", "w")
    if file then file:write("5") file:close() end
end

-- Memory only this process holds (USS: private clean + dirty pages).
local function private_kb()
    local file = io.open("/proc/self/smaps_rollup")
    if not file then return 0 end
    local total = 0
    for line in file:lines() do
        local value = line:match("^Private_%a+:%s+(%d+)")
        if value then total = total + tonumber(value) end
    end
    file:close()
    return total
end

local function mem(label)
    collectgarbage("collect")
    collectgarbage("collect")
    local s = status()
    dev.log(string.format("MEM %-24s lua=%6.1fMB rss=%6.1fMB uss=%6.1fMB peak=%6.1fMB",
        label, collectgarbage("count") / 1024, (s.VmRSS or 0) / 1024, private_kb() / 1024, (s.VmHWM or 0) / 1024))
end

local function home()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then ReaderUI.instance:onHome() end
end

dev.run{
    {0.2, home},
    {3, function()
        mem("idle file manager")
        reset_peak()
        require("apps/reader/readerui"):showReader(book)
    end},
    {8, function() mem("reading") end},
    {0.5, function()
        local left = 30
        local function turn()
            if left == 0 then return mem("after 30 page turns") end
            left = left - 1
            UIManager:sendEvent(Event:new("GotoViewRel", 1))
            UIManager:scheduleIn(0.4, turn)
        end
        turn()
    end},
    {14, home},
    {4, function()
        mem("book closed")
        dev.done()
    end},
}
