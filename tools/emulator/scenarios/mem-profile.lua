-- Scenario (MOCK profile): memory of KOReader with aiRead at idle, in the App tabs, across App
-- open/close cycles (leaks), while reading and around a full download. Logs "MEM" lines after a
-- full GC: the Lua heap, the process RSS, the phase's peak RSS (VmHWM, reset per phase through
-- /proc/self/clear_refs) and the RSS of subprocess workers. Compare with mem-baseline.lua, the
-- same steps without the plugin. Numbers are x86_64; a 32-bit Kindle needs less per object.
local dev = ...
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local app = dev.plugin()
assert(app and app.settings.mock_endpoint, "mem-profile must run in the mock profile")

local function status(pid)
    local out = {}
    local file = io.open("/proc/" .. pid .. "/status")
    if not file then return out end
    for line in file:lines() do
        local key, value = line:match("^(%a+):%s+(%d+)")
        if key then out[key] = tonumber(value) end
    end
    file:close()
    return out
end

local self_pid = tostring(status("self").Pid)

-- Memory only this process holds (USS: private clean + dirty pages). A forked worker shares
-- the parent's pages until either writes them, so its RSS overstates what it adds.
local function private_kb(pid)
    local file = io.open("/proc/" .. pid .. "/smaps_rollup")
    if not file then return 0 end
    local total = 0
    for line in file:lines() do
        local value = line:match("^Private_%a+:%s+(%d+)")
        if value then total = total + tonumber(value) end
    end
    file:close()
    return total
end

-- Subprocess workers: direct children of this process (their private memory).
local function children()
    local count, uss = 0, 0
    for name in lfs.dir("/proc") do
        if name:match("^%d+$") then
            local s = status(name)
            if tostring(s.PPid) == self_pid then
                count, uss = count + 1, uss + private_kb(name)
            end
        end
    end
    return count, uss
end

local peak_children = 0
local function reset_peak()
    local file = io.open("/proc/self/clear_refs", "w")
    if file then file:write("5") file:close() end
    peak_children = 0
end

local function mem(label)
    collectgarbage("collect")
    collectgarbage("collect")
    local s = status("self")
    local count, uss = children()
    dev.log(string.format("MEM %-24s lua=%6.1fMB rss=%6.1fMB uss=%6.1fMB peak=%6.1fMB workers=%d/%5.1fMB peak_workers=%5.1fMB",
        label, collectgarbage("count") / 1024, (s.VmRSS or 0) / 1024, private_kb("self") / 1024,
        (s.VmHWM or 0) / 1024, count, uss / 1024, peak_children / 1024))
end

-- Sample the workers while something runs (their peak is what a Kindle must hold at once).
local sampling = false
local function sample()
    if not sampling then return end
    local _count, uss = children()
    if uss > peak_children then peak_children = uss end
    UIManager:scheduleIn(0.25, sample)
end
local function start_sampling()
    sampling = true
    sample()
end

local function page_turns(count, delay, on_done)
    local left = count
    local function turn()
        if left == 0 then return on_done() end
        left = left - 1
        UIManager:sendEvent(Event:new("GotoViewRel", 1))
        UIManager:scheduleIn(delay, turn)
    end
    turn()
end

local function home()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then ReaderUI.instance:onHome() end
end

local cycles = 0
local downloaded
dev.run{
    {0.2, home},
    {3, function()
        app = dev.plugin()
        mem("idle file manager")
        reset_peak()
        start_sampling()
        app:openWeReaderApp("shelf")
    end},
    {6, function() mem("App shelf") app.app_shell:switchTab("store") end},
    {6, function() mem("App store") app.app_shell:switchTab("me") end},
    {3, function() mem("App me") app.app_shell:close() end},
    {3, function() mem("App closed") end},
    -- Open/close the App a few times: the heap should come back to the same level.
    {0.5, function() app:openWeReaderApp("shelf") end},
    {4, function() app.app_shell:switchTab("store") end},
    {4, function() app.app_shell:close() cycles = cycles + 1 end},
    {2, function() mem("after cycle 1") app:openWeReaderApp("shelf") end},
    {4, function() app.app_shell:switchTab("store") end},
    {4, function() app.app_shell:close() cycles = cycles + 1 end},
    {2, function() mem("after cycle 2") app:openWeReaderApp("shelf") end},
    {4, function() app.app_shell:switchTab("store") end},
    {4, function() app.app_shell:close() cycles = cycles + 1 end},
    {2, function()
        mem("after cycle 3")
        reset_peak()
        app:openWeReaderApp("shelf")
        app:appReadBook({ bookId = "900001", title = "山谷来信 · 离线测试" })
    end},
    {10, function() mem("reading (App reader)") end},
    {0.5, function()
        page_turns(30, 0.4, function() mem("after 30 page turns") end)
    end},
    {14, function() home() end},
    {4, function()
        app = dev.plugin()
        if app.app_shell and not app.app_shell.closed then app.app_shell:close() end
        mem("book closed")
        -- The same full download every run: drop what an earlier run downloaded.
        local books = app.settings:get("books", {})
        local dir = require("airead.lib.book_store").cache_dir(app.settings, "900005", books and books["900005"])
        if dir and lfs.attributes(dir, "mode") == "directory" then require("ffi/util").purgeDir(dir) end
        reset_peak()
        app:appDownloadBooks({ { bookId = "900005", title = "合成读物 04：用于长标题与分页验证" } },
            function(result) downloaded = result end)
    end},
    -- Wait for the download (6 mock chapters), then report its peak.
    {1, function()
        local waited = 0
        local function check()
            waited = waited + 1
            if downloaded or waited > 90 then
                sampling = false
                mem(downloaded and "after full download" or "download timed out")
                dev.log("MEM download result:", tostring(downloaded and downloaded.done), "cycles:", cycles)
                local current = dev.plugin()
                if current.app_shell and not current.app_shell.closed then current.app_shell:close() end
                return dev.done()
            end
            UIManager:scheduleIn(1, check)
        end
        check()
    end},
}
