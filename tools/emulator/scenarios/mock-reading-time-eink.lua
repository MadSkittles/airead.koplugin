-- Scenario (MOCK profile): reading time read offline goes out over the e-ink protocol, all of it
-- in one request per book, once the 墨水屏客户端授权 is there.
--   0. a row of the earlier per-day ledger is moved to hour rows on load.
--   A. offline, turning pages: each tick goes to the ledger (hour rows).
--   B. book closed, back online: each book's backlog goes out in one signed
--      /book/batchUploadProgress; the mock checks the signatures and credits it in full.
-- Reading-report settings are restored at the end.
local dev = ...
local Event = require("ui/event")
assert(dev.plugin().settings.mock_endpoint, "mock-reading-time-eink must run in the mock profile")
local BOOK, LEGACY_BOOK = "900001", "900002"

local function reader_plugin()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.airead
end

local results = {}
local function verdict(label, ok, detail)
    results[#results + 1] = (ok and "PASS " or "FAIL ") .. label
    dev.log("RTE " .. (ok and "PASS " or "FAIL ") .. label, detail or "")
end

local Ledger = require("airead.lib.reading_time_ledger")
local function backlog(book)
    local rows = dev.plugin().library_db:loadOfflineReading()
    return book and Ledger.seconds(rows, book) or Ledger.total(rows)
end

local function reading_time(book)
    local ok, info = pcall(dev.plugin().client.gateway, dev.plugin().client, "/book/readinfo", { bookId = book })
    return ok and type(info) == "table" and tonumber(info.readingTime) or nil
end

local saved_report, recorded, before, before_legacy
local steps = {
    {0.2, function()
        local app = dev.plugin()
        saved_report = app.settings:get("read_report")
        local config = {}
        for key, value in pairs(saved_report or {}) do config[key] = value end
        config.enabled, config.mode, config.interval_seconds, config.report_on_open = true, "auto", 10, true
        app.settings:set("read_report", config)
        local current = reader_plugin()
        if current then current.ui:onHome() end
    end},
    {2.5, function()
        local app = dev.plugin()
        if not app:einkClient():authorized() then
            dev.log("RTE authorizing the e-ink client (the mock confirms the QR)")
            app:einkLogin():start(function() dev.log("RTE authorized") end)
        end
    end},
    {9, function()
        local app = dev.plugin()
        verdict("e-ink client authorized", app:einkClient():authorized())
        -- 0. A row of the earlier per-day layout, written straight into the old table.
        app.library_db:saveOfflineReading({}, { clear_legacy = true })
        local db = app.library_db:open()
        db:exec(string.format("INSERT INTO offline_reading (book_id, day, seconds, updated_at) VALUES ('%s', '%s', 90, %d)",
            LEGACY_BOOK, os.date("%Y-%m-%d"), os.time() - 300))
        pcall(function() db:close() end)
        local rows = app.library_db:loadOfflineReading()
        local entries = Ledger.entries(rows, LEGACY_BOOK)
        local again = app.library_db:loadOfflineReading()
        verdict("per-day row moved to hour rows", Ledger.seconds(rows, LEGACY_BOOK) == 90 and #entries >= 1
            and entries[1].zone:match("^[+-]%d%d:%d%d$") and Ledger.seconds(again, LEGACY_BOOK) == 90,
            ("%d s in %d hour row(s), reloaded %d s"):format(Ledger.seconds(rows, LEGACY_BOOK), #entries,
                Ledger.seconds(again, LEGACY_BOOK)))
        before_legacy = reading_time(LEGACY_BOOK)
        local record = app.settings:get("books", {})[BOOK]
        local path = record and record.cached_chapters and record.cached_chapters["1"]
        dev.log("RTE opening:", tostring(path))
        app:openFile(path)
    end},
    {4, function()
        local plugin = reader_plugin()
        plugin.read_report.is_online = function() return false end
        dev.log("RTE offline; report running:", tostring(plugin.read_report.task ~= nil))
    end},
}
-- A. about 40 seconds of reading offline, a page turn every 8 seconds.
for turn = 1, 5 do
    steps[#steps + 1] = {8, function()
        reader_plugin().ui:handleEvent(Event:new("GotoViewRel", turn % 2 == 1 and 1 or -1))
    end}
end
steps[#steps + 1] = {2, function()
    recorded = backlog(BOOK)
    local rows = dev.plugin().library_db:loadOfflineReading()
    local entries = Ledger.entries(rows, BOOK)
    verdict("offline reading time recorded in hour rows", recorded >= 30 and recorded <= 60 and #entries >= 1
        and entries[#entries].hour % 3600 == 0, recorded .. " s")
    before = reading_time(BOOK)
    dev.log("RTE mock reading time before:", tostring(before), tostring(before_legacy))
    reader_plugin().ui:onHome()
end}
-- B. back in the file manager / App: each book's backlog in one request (first check after 20 s,
-- the next book 5 s later).
steps[#steps + 1] = {45, function()
    local after, after_legacy = reading_time(BOOK), reading_time(LEGACY_BOOK)
    verdict("backlog sent in one e-ink request per book and credited in full",
        backlog() == 0 and after and before and after - before == recorded
            and after_legacy and before_legacy and after_legacy - before_legacy == 90,
        ("backlog %d s; %s: +%s of %d; %s: +%s of 90"):format(backlog(), BOOK, tostring(after and before and after - before),
            recorded, LEGACY_BOOK, tostring(after_legacy and before_legacy and after_legacy - before_legacy)))
end}
steps[#steps + 1] = {1, function()
    dev.plugin().settings:set("read_report", saved_report)
    dev.log("RTE summary: " .. table.concat(results, " | "))
    dev.done()
end}
dev.run(steps)
