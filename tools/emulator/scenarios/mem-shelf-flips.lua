-- Scenario (MOCK profile): memory while paging through the App bookshelf without forcing a GC
-- (as on a device). Each page rebuilds the shell and decodes its covers into new bitmaps; the
-- old ones go away only when the Lua GC finalizes them, which LuaJIT does not pace by native
-- memory. Logs RSS/USS before any GC, the phase peak, and the level after a full GC.
local dev = ...
local UIManager = require("ui/uimanager")
local app = dev.plugin()
assert(app and app.settings.mock_endpoint, "mem-shelf-flips must run in the mock profile")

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

local function private_mb()
    local file = io.open("/proc/self/smaps_rollup")
    if not file then return 0 end
    local total = 0
    for line in file:lines() do
        local value = line:match("^Private_%a+:%s+(%d+)")
        if value then total = total + tonumber(value) end
    end
    file:close()
    return total / 1024
end

local function log(label)
    local s = status()
    dev.log(string.format("MEM %-30s lua=%6.1fMB rss=%6.1fMB uss=%6.1fMB peak=%6.1fMB", label,
        collectgarbage("count") / 1024, (s.VmRSS or 0) / 1024, private_mb(), (s.VmHWM or 0) / 1024))
end

local FLIPS = 40
-- Count the covers decoded, so a run without covers is not mistaken for a frugal one.
local BookWidgets = require("airead.ui.app.book_widgets")
local cover_image, decoded = BookWidgets.coverImage, 0
BookWidgets.coverImage = function(...)
    local widget = cover_image(...)
    if widget then decoded = decoded + 1 end
    return widget
end
dev.run{
    {0.5, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {3, function()
        app = dev.plugin()
        collectgarbage("collect")
        collectgarbage("collect")
        app:openWeReaderApp("shelf")
    end},
    {5, function()
        collectgarbage("collect")
        collectgarbage("collect")
        local file = io.open("/proc/self/clear_refs", "w")
        if file then file:write("5") file:close() end
        log("shelf, after a full GC")
        local shell, done = app.app_shell, 0
        local function flip()
            if done == FLIPS then
                log(FLIPS .. " page turns, no GC")
                collectgarbage("collect")
                collectgarbage("collect")
                log(FLIPS .. " page turns, after GC")
                local view = shell:currentView()
                dev.log("MEM covers decoded:", decoded, "pages:", view.pageCount and view:pageCount())
                BookWidgets.coverImage = cover_image
                shell:close()
                return dev.done()
            end
            done = done + 1
            -- Forward through the pages, then back; a one-page shelf is re-rendered instead (as
            -- after covers arrive or a page is popped): every turn decodes a page of covers.
            if not (shell:nextPage() or shell:prevPage()) then shell:refresh("ui") end
            UIManager:scheduleIn(0.4, flip)
        end
        flip()
    end},
}
