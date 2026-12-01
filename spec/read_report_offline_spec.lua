-- ReadReport: reading time while offline, idle readers, interval cap.
-- Run from the repo root with:
--   luajit spec/read_report_offline_spec.lua
package.path = "./?.lua;" .. package.path
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.protocol"] = function()
    return { e = function(value) return "e:" .. tostring(value) end, web_app_id = function() return "app" end,
        reader_url = function(id) return "https://reader/" .. tostring(id) end,
        is_success_response = function(value) return type(value) == "table" and value.succ == 1 end }
end
local ReadReport = require("airead.lib.read_report")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function fixture(options)
    options = options or {}
    local state = { now = options.now or 1796095534, online = options.online == true, xpointer = "/body/p[1]",
        recorded = {} }
    local config = { enabled = true, mode = options.mode or "auto", interval_seconds = options.interval or 30,
        book_id = options.book_id, report_on_open = options.report_on_open }
    local document
    if not options.no_document then
        document = { file = "/book.epub", getXPointer = function() return state.xpointer end }
    end
    local report = ReadReport:new{
        settings = {
            get = function(_self, key)
                if key == "read_report" then return config end
                if key == "books" then return { book = { title = "Book" } } end
                if key == "clock_offset" then return options.clock_offset end
                return {}
            end,
            is_cookie_configured = function() return true end,
        },
        client = {},
        scheduler = { scheduleIn = function() end, unschedule = function() end },
        get_document = function() return document end,
        detect_book = function() return options.detected or "book" end,
        is_online = function() return state.online end,
        now = function() return state.now end,
        subprocess = false,
        offline_ledger = {
            add = function(_self, book_id, seconds, now)
                state.recorded[#state.recorded + 1] = { book_id = book_id, seconds = seconds, now = now }
            end,
        },
    }
    local function tick(turn_page)
        state.now = state.now + report:_interval()
        if turn_page then state.xpointer = state.xpointer .. "+" end
        return report:_precheck()
    end
    return report, state, tick
end

-- Offline: the reading time of each tick goes to the ledger instead of being lost, while
-- the reader turns pages.
local report, state, tick = fixture()
expect(tick(true) == false and report:status().state == "offline", "offline tick sends nothing")
tick(true)
expect(#state.recorded == 2 and state.recorded[1].book_id == "book" and state.recorded[1].seconds == 30,
    "offline seconds recorded per tick")

-- Nobody reading: after five minutes without a page turn nothing more is recorded.
state, tick = select(2, fixture())
for _i = 1, 12 do tick(false) end
expect(#state.recorded == 11, "five minutes without a page turn still count, then idle: " .. #state.recorded)
tick(true)
expect(#state.recorded == 12, "a page turn counts again")

-- Online the same rule pauses reports, like the Web reader's anti-idle rule.
report, state, tick = fixture({ online = true })
for _i = 1, 11 do expect(tick(false) == true, "active reader reports") end
expect(tick(false) == false and report:status().state == "idle", "idle reader does not report")
expect(tick(true) == true, "page turn resumes reports")
expect(#state.recorded == 0, "online time is reported, not recorded")

-- Reporting for a chosen book with nothing open keeps working and records nothing offline.
state, tick = select(2, fixture({ mode = "manual", book_id = "book", report_on_open = false, no_document = true }))
state.online = true
expect(tick() == true, "background reporting for a chosen book")
state.online = false
tick()
expect(#state.recorded == 0, "no document: nothing recorded offline")

-- 微信文章 (文章收藏 / 浮窗) are kept in folders named MP_WXS_EINK_*: not a WeRead book id, so no
-- reading time is reported or recorded for them.
report, state, tick = fixture({ detected = "MP_WXS_EINK_favorites" })
local target, _title, why = report:resolve_target()
expect(target == nil and why == "document_not_weread", "an article folder is no report target")
expect(tick(true) == false and #state.recorded == 0, "nothing recorded for an article")

-- A device clock years off (a flat battery) with WeRead's time known: filed by the corrected
-- time (airead.lib.trusted_clock). With no server time known and a clock that cannot be right,
-- nothing is filed.
local three_years = 3 * 365 * 86400
state, tick = select(2, fixture({ now = 1796095534 - three_years, clock_offset = three_years }))
tick(true)
expect(#state.recorded == 1 and state.recorded[1].now == 1796095534 + 30, "filed at WeRead's time: "
    .. tostring(state.recorded[1] and state.recorded[1].now))
state, tick = select(2, fixture({ now = 1700000000 }))
tick(true)
expect(#state.recorded == 0, "an impossible clock and no server time: nothing filed")

-- WeRead credits at most 60 seconds per report (more is not counted at all).
report = fixture({ interval = 120 })
expect(report:_interval() == 60, "interval capped at 60 seconds")
report = fixture({ interval = 5 })
expect(report:_interval() == 10, "minimum interval kept")
print(("read_report_offline_spec: %d checks"):format(checks))
