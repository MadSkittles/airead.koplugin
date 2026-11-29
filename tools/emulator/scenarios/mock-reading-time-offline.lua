-- Scenario (MOCK profile): reading time read offline is kept and reported later.
--   A. offline (the reporter's link check says so), turning pages: each 10-second tick goes
--      to the ledger instead of being lost.
--   B. book closed, back online: the backlog goes out one report a minute (at most 60 s each),
--      the mock credits it by the real server's rules, and the ledger empties.
-- Reading-report settings are restored at the end.
local dev = ...
local Event = require("ui/event")
assert(dev.plugin().settings.mock_endpoint, "mock-reading-time-offline must run in the mock profile")
local BOOK = "900001"

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local results = {}
local function verdict(label, ok, detail)
    results[#results + 1] = (ok and "PASS " or "FAIL ") .. label
    dev.log("RT " .. (ok and "PASS " or "FAIL ") .. label, detail or "")
end

local function backlog()
    local Ledger = require("airead.lib.reading_time_ledger")
    return Ledger.total(dev.plugin().library_db:loadOfflineReading())
end

local function reading_time()
    local ok, info = pcall(dev.plugin().client.gateway, dev.plugin().client, "/book/readinfo", { bookId = BOOK })
    return ok and type(info) == "table" and tonumber(info.readingTime) or nil
end

local saved_report, recorded, before
local steps = {
    {0.2, function()
        local app = dev.plugin()
        saved_report = app.settings:get("read_report")
        local config = {}
        for key, value in pairs(saved_report or {}) do config[key] = value end
        config.enabled, config.mode, config.interval_seconds, config.report_on_open = true, "auto", 10, true
        app.settings:set("read_report", config)
        app.library_db:saveOfflineReading({})
        -- The web path: without the 墨水屏客户端授权 (with it, see mock-reading-time-eink).
        app:einkClient():forget()
        local current = reader_plugin()
        if current then current.ui:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        local record = app.settings:get("books", {})[BOOK]
        local path = record and record.cached_chapters and record.cached_chapters["1"]
        dev.log("RT opening:", tostring(path))
        app:openFile(path)
    end},
    {4, function()
        local plugin = reader_plugin()
        plugin.read_report.is_online = function() return false end
        dev.log("RT offline; report running:", tostring(plugin.read_report.task ~= nil))
    end},
}
-- A. about 70 seconds of reading offline, a page turn every 8 seconds.
for turn = 1, 9 do
    steps[#steps + 1] = {8, function()
        reader_plugin().ui:handleEvent(Event:new("GotoViewRel", turn % 2 == 1 and 1 or -1))
    end}
end
steps[#steps + 1] = {2, function()
    recorded = backlog()
    verdict("offline reading time recorded", recorded >= 50 and recorded <= 90, recorded .. " s")
    before = reading_time()
    dev.log("RT mock reading time before:", tostring(before))
    reader_plugin().ui:onHome()
end}
-- B. back in the file manager / App: the backlog goes out (first check after 20 s, then a
-- report a minute).
steps[#steps + 1] = {100, function()
    local after = reading_time()
    verdict("backlog reported and credited", backlog() == 0 and after and before and after - before == recorded,
        ("backlog %d s, credited %s s of %d"):format(backlog(), tostring(after and before and after - before), recorded))
end}
steps[#steps + 1] = {1, function()
    dev.plugin().settings:set("read_report", saved_report)
    dev.log("RT summary: " .. table.concat(results, " | "))
    dev.done()
end}
dev.run(steps)
