-- Reading-report settings, target selection, and statistics UI.
local logger = require("airead.lib.logger")
local EinkClient = require("airead.lib.eink_client")
local EinkReadtime = require("airead.lib.eink_readtime")
local Ledger = require("airead.lib.reading_time_ledger")
local NetErrors = require("airead.lib.net_errors")
local ReadStats = require("airead.lib.read_stats")
local ReadStatsView = require("airead.ui.read_stats_view")
local UIManager = require("ui/uimanager")

local PluginUtil = require("airead.lib.plugin_util")
local _ = PluginUtil.tr
local T = PluginUtil.T
local log_error = PluginUtil.log_error
local display_error = PluginUtil.display_error

local M = {}

--- 启用阅读时间上报. A manual target without a book asks for one first.
function M:setReadReportEnabled(on)
    local cur = self.settings:get("read_report")
    cur.enabled = on and true or false
    self.settings:set("read_report", cur)
    self.settings:flush()
    if not cur.enabled then return self:stopReadReport() end
    if cur.mode ~= "auto" and cur.book_id == "" then
        self:showTransientInfo(_("Please select a target book"), 2)
        return self:showReadReportBookPicker()
    end
    self:maybeStartReadReport()
end

--- 仅在阅读时上报 (off: a manually chosen book is also reported while it is closed).
function M:setReadReportOnlyWhileReading(on)
    local cur = self.settings:get("read_report")
    cur.report_on_open = on and true or false
    self.settings:set("read_report", cur)
    self.settings:flush()
    self:stopReadReport("trigger_mode_changed")
    if cur.enabled then self:maybeStartReadReport() end
end

--- 上报间隔: handed to the running session instead of restarting it, so a report already in
--- flight can finish and write back its result.
function M:setReadReportInterval(seconds)
    local cur = self.settings:get("read_report")
    if (tonumber(cur.interval_seconds) or 30) == seconds then return end
    cur.interval_seconds = seconds
    self.settings:set("read_report", cur)
    self.settings:flush()
    if self.read_report then self.read_report:reschedule("interval_changed") end
end

--- Report the book being read (自动关联).
function M:setReadReportAuto()
    local cur = self.settings:get("read_report")
    cur.mode = "auto"
    cur.book_id = ""
    cur.book_title = ""
    self.settings:set("read_report", cur)
    self.settings:flush()
    self:stopReadReport("target_changed")
    if cur.enabled then self:maybeStartReadReport() end
end

--- Report `book` (a manual target).
function M:setReadReportBook(book)
    local book_id = type(book) == "table" and (book.book_id or book.bookId) or nil
    if not book_id then return end
    local rr = self.settings:get("read_report")
    rr.mode = "manual"
    rr.book_id = book_id
    rr.book_title = book.title or book_id
    self.settings:set("read_report", rr)
    self.settings:flush()
    self:stopReadReport("target_changed")
    self:showTransientInfo(T(_("Target book set: %1"), rr.book_title))
    self:maybeStartReadReport()
end

--- Short text for the App page: which book gets the reading time.
function M:readReportTargetText()
    local cur = self.settings:get("read_report")
    if cur.mode == "auto" then
        local title = self.read_report and self.read_report:status().target_book_title
        return title and T(_("Auto: %1"), title) or _("Auto-associate with the book you are reading")
    end
    return cur.book_title ~= "" and T(_("Manual: %1"), cur.book_title) or _("Not configured")
end

--- Short status for the App page: running or not, reports so far and the last one.
function M:readReportStatusText()
    local status = self.read_report and self.read_report:status() or {}
    local parts = { status.running and _("Running") or _("Stopped") }
    if (tonumber(status.count) or 0) > 0 then parts[#parts + 1] = T(_("Reported %1 times"), status.count) end
    if status.last_time then parts[#parts + 1] = T(_("last %1"), os.date("%H:%M", status.last_time)) end
    return table.concat(parts, " · ")
end

function M:getReadReportMenuItems()
    local rr = self.settings:get("read_report")
    return {
        {
            text = _("Enable reading time report"),
            keep_menu_open = true,
            check_callback_updates_menu = true,
            checked_func = function()
                return self.settings:get("read_report").enabled
            end,
            callback = self:safeCallback(_("Enable reading time report"), function(touchmenu_instance)
                local enable = not self.settings:get("read_report").enabled
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
                self:setReadReportEnabled(enable)
            end),
        },
        {
            text = _("Only report when reading"),
            keep_menu_open = true,
            check_callback_updates_menu = true,
            checked_func = function()
                return self.settings:get("read_report").report_on_open ~= false
            end,
            callback = self:safeCallback(_("Only report when reading"), function(touchmenu_instance)
                self:setReadReportOnlyWhileReading(self.settings:get("read_report").report_on_open == false)
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
            end),
        },
        {
            text_func = function()
                local interval = tonumber(self.settings:get("read_report").interval_seconds) or 30
                return T(_("Report interval: %1 s"), interval)
            end,
            keep_menu_open = true,
            sub_item_table_func = function()
                return self:getReportIntervalMenuItems()
            end,
        },
        {
            text_func = function()
                local current = self.settings:get("read_report")
                if current.mode == "manual" and current.book_title ~= "" then
                    return _("Select target book") .. " · " .. current.book_title
                end
                return _("Select target book")
            end,
            post_text = rr.mode == "auto" and _("Auto-associate") or nil,
            sub_item_table_func = function()
                return self:getReportTargetMenuItems()
            end,
        },
        {
            text = _("Report status"),
            keep_menu_open = true,
            callback = self:safeCallback(_("Report status"), function()
                self:onShowAiReadReportStatus()
            end),
        },
    }
end

-- Preset reporting intervals. A longer interval means fewer network wake-ups,
-- which matters on battery-powered e-ink devices.
function M:getReportIntervalMenuItems()
    local items = {}
    for _i, seconds in ipairs({ 30, 60 }) do
        local label = T(_("%1 seconds"), seconds)
        items[#items + 1] = {
            text = label,
            keep_menu_open = true,
            check_callback_updates_menu = true,
            checked_func = function()
                local current = tonumber(self.settings:get("read_report").interval_seconds) or 30
                return current == seconds
            end,
            callback = self:safeCallback(label, function(touchmenu_instance)
                self:setReadReportInterval(seconds)
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
            end),
        }
    end
    return items
end

function M:onShowAiReadReportStatus()
    local cur = self.settings:get("read_report")
    local report_status = self.read_report:status()
    local target
    if cur.mode == "auto" then
        local auto_title = report_status.target_book_title
        target = auto_title and T(_("Auto: %1"), auto_title) or _("Auto-associate")
    else
        target = cur.book_title ~= "" and cur.book_title or _("Not configured")
    end
    local status = report_status.running and _("Running") or _("Stopped")
    local count = report_status.count
    local last = report_status.last_time
        and os.date("%H:%M:%S", report_status.last_time) or "--"
    local err = report_status.last_error or ""
    local msg = T(_("Report book: %1\nStatus: %2"), target, status)
        .. "\n" .. T(_("Reported: %1 times, last: %2"), tostring(count), last)
    if err ~= "" then
        msg = msg .. "\n" .. T(_("Last error: %1"), err)
    end
    self:showInfo(msg)
    return true
end

function M:getReportTargetMenuItems()
    local rr = self.settings:get("read_report")
    return {
        {
            text = _("Auto-associate with WeRead book"),
            keep_menu_open = true,
            check_callback_updates_menu = true,
            checked_func = function()
                return self.settings:get("read_report").mode == "auto"
            end,
            callback = self:safeCallback(_("Auto-associate with WeRead book"), function(touchmenu_instance)
                self:setReadReportAuto()
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
            end),
        },
        {
            text = _("Manually set report book"),
            keep_menu_open = true,
            check_callback_updates_menu = true,
            checked_func = function()
                return self.settings:get("read_report").mode == "manual"
            end,
            post_text = rr.mode == "manual" and rr.book_title ~= "" and rr.book_title or "",
            callback = self:safeCallback(_("Manually set report book"), function(touchmenu_instance)
                local cur = self.settings:get("read_report")
                cur.mode = "manual"
                self.settings:set("read_report", cur)
                self.settings:flush()
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
                self:stopReadReport("target_changed")
                self:showReadReportBookPicker()
            end),
        },
    }
end

function M:showReadReportBookPicker()
    if not self:requireLogin(true, true) then
        return
    end
    self:refreshBookshelf(nil, {
        mode = "books",
        wp_enable = false,
        title = _("Select a book to report reading time"),
        on_select = function(book, selected_mode, view)
            if selected_mode ~= "books" then return end
            if not (book.book_id or book.bookId) then return end
            UIManager:close(view)
            if self.shelf_view == view then self.shelf_view = nil end
            self:setReadReportBook(book)
        end,
    })
end

function M:showReadStats()
    if not self:requireLogin(false, true) then
        return
    end
    -- Open on the monthly tab by default.
    self:loadReadStats("monthly", nil, nil)
end

-- Fetch reading statistics for a period and (re)show the visualization page.
-- old_view, when provided, is closed once the new data is ready (tab switch or
-- period navigation).
function M:loadReadStats(mode, base_time, old_view)
    self:showBusy(_("Loading reading statistics..."))
    self:runOnlineTask(_("Reading statistics"), function()
        local ok, data = pcall(function()
            return ReadStats.fetch(self.client, mode, base_time)
        end)
        self:closeBusy()
        if not ok then
            logger.err("load reading statistics failed:", log_error(data))
            self:showInfo(T(_("%1 failed:\n%2"), _("Reading statistics"), display_error(data)))
            return
        end
        if old_view then
            UIManager:close(old_view)
        end
        local view
        view = ReadStatsView.show(data, {
            on_prev = function()
                self:loadReadStats(mode, data.prev_base_time, view)
            end,
            on_next = function()
                self:loadReadStats(mode, data.next_base_time, view)
            end,
            on_switch = function(new_mode)
                self:loadReadStats(new_mode, nil, view)
            end,
        })
    end)
end

------------------------------------------------------------------------------
-- Reading time read offline goes out once back online (airead.lib.reading_time_backfill):
-- one report a minute while no WeRead book is being reported, in the background worker.

local BACKFILL_SETTLE_SECONDS = 5

-- The book's reading position in the cloud, sent back unchanged with the backfilled time.
local function cloud_position(client, book_id)
    local result = client:get_progress(book_id)
    local node = type(result) == "table" and (type(result.book) == "table" and result.book or result) or nil
    if type(node) ~= "table" or node.chapterUid == nil then return nil end
    return {
        chapter_uid = node.chapterUid,
        chapter_idx = tonumber(node.chapterIdx) or 0,
        chapter_offset = tonumber(node.chapterOffset) or 0,
        percent = tonumber(node.progress) or 0,
        summary = node.summary or "",
    }
end

local function reading_time(client, book_id)
    local info = client:gateway("/book/readinfo", { bookId = tostring(book_id) })
    return type(info) == "table" and tonumber(info.readingTime) or nil
end

function M:readingTimeBackfillEligible()
    local config = self.settings:get("read_report")
    if not (type(config) == "table" and config.enabled) then return false end
    if self.read_report and self.read_report.task then return false end
    return self:isNetworkConnected() == true
end

function M:startReadingTimeBackfill()
    if not self.reading_backfill then
        self.backfill_worker = self.backfill_worker or require("airead.lib.background_worker"):new{
            temp_dir = self.settings.data_dir .. "/workers",
        }
        self.reading_backfill = require("airead.lib.reading_time_backfill"):new{
            storage = {
                load = function() return self.library_db:loadOfflineReading() end,
                save = function(rows) return self.library_db:saveOfflineReading(rows) end,
            },
            eligible = function() return self:readingTimeBackfillEligible() end,
            batch = function() return self:readingTimeBackfillBatch() end,
            step = function(book_id, seconds, done) self:backfillReadingTime(book_id, seconds, done) end,
            scheduler = UIManager,
        }
    end
    if (self.library_db:loadOfflineReading() or {})[1] then self.reading_backfill:start() end
end

--- With the 墨水屏客户端授权 a book's whole backlog goes out in one e-ink request.
function M:readingTimeBackfillBatch()
    return self.einkClient ~= nil and self:einkClient():authorized()
end

--- The book's offline hours in one e-ink request (airead.lib.eink_readtime), in the background
-- worker; done{ credited | error }. The worker never renews the e-ink token (only this process
-- writes the settings): an expired token is renewed here and the runner tries again later.
function M:backfillReadingTimeEink(book_id, done)
    local entries = Ledger.entries(self.library_db:loadOfflineReading(), book_id)
    local eink = self:einkClient()
    local launched = false
    local started = self.backfill_worker:start{
        kind = "reading_time_backfill",
        task = function()
            -- The book's reading time before, to tell an upload whose answer got lost.
            local before = self.settings:is_api_configured() and select(2, pcall(reading_time, self.client, book_id))
            before = tonumber(before)
            local ok, sent = pcall(EinkReadtime.upload, eink, book_id, entries, os.time(), { no_refresh = true })
            if ok then return { credited = sent } end
            local auth = EinkClient.is_auth_error(sent)
            -- A lost answer may hide counted time: most of what was sent showing up counts as
            -- credited (sending it again would count it twice).
            if before and not auth and not NetErrors.never_left(sent) then
                local ok_after, after = pcall(reading_time, self.client, book_id)
                local rise = ok_after and tonumber(after) and tonumber(after) - before or 0
                if rise >= 0.8 * Ledger.total(entries) and rise > 0 then return { credited = rise } end
            end
            return { error = tostring(sent), auth = auth }
        end,
        on_done = function(result)
            if not launched then return end
            local value = type(result) == "table" and result.ok and type(result.value) == "table" and result.value or nil
            if value and value.auth then
                local renewed, err = pcall(eink.refresh, eink)
                logger.info("e-ink token renewal for reading time:", tostring(renewed), renewed and "" or log_error(err))
                value.renewed = renewed or nil
            end
            logger.info("reading time backfill (e-ink):", "book=", tostring(book_id), "hours=", #entries,
                "credited=", tostring(value and value.credited), "error=", tostring(value and value.error
                    or (type(result) == "table" and not result.ok and result.error) or nil))
            done(value or { error = type(result) == "table" and tostring(result.error) or "worker failed" })
        end,
    }
    if started then
        launched = true
    else
        done({ error = "worker busy" })
    end
end

--- One backfill report in the background worker; done{ credited | error }.
function M:backfillReadingTime(book_id, seconds, done)
    if self:readingTimeBackfillBatch() then return self:backfillReadingTimeEink(book_id, done) end
    local fingerprints = self.read_report:backfill_fingerprints(book_id)
    local launched = false
    local started = self.backfill_worker:start{
        kind = "reading_time_backfill",
        task = function(context)
            local before = reading_time(self.client, book_id)
            local position = before and cloud_position(self.client, book_id)
            if not position then return { error = "reading time or position unavailable" } end
            local outcome = self.read_report:backfill_child(book_id, position, seconds)
            if not outcome.accepted then
                return { error = tostring(outcome.error or "not accepted"), book = outcome.book, auth = outcome.auth }
            end
            context.sleep(BACKFILL_SETTLE_SECONDS)
            local after = reading_time(self.client, book_id)
            return { credited = after and math.max(0, after - before) or 0, book = outcome.book, auth = outcome.auth }
        end,
        on_done = function(result)
            if not launched then return end
            local value = type(result) == "table" and result.ok and type(result.value) == "table" and result.value or nil
            if value then self.read_report:apply_backfill(book_id, value, fingerprints) end
            logger.info("reading time backfill:", "book=", tostring(book_id), "sent=", seconds,
                "credited=", tostring(value and value.credited), "error=", tostring(value and value.error
                    or (type(result) == "table" and not result.ok and result.error) or nil))
            done(value or { error = type(result) == "table" and tostring(result.error) or "worker failed" })
        end,
    }
    if started then
        launched = true
    else
        done({ error = "worker busy" })
    end
end

--- Offline reading time still to report (seconds) and books it belongs to.
function M:readingTimeBacklog()
    local rows = self.library_db and self.library_db:loadOfflineReading() or {}
    return Ledger.total(rows), #Ledger.pending(rows)
end

return M
