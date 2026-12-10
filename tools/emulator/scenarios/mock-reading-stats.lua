-- Scenario (MOCK profile): 我的 → 同步阅读数据 → 阅读时间上报 → 阅读统计. The first row opens the page;
-- this device (KOReader's statistics of the profile) and WeRead (the mock's /readdata/detail) in
-- 周 / 月 / 年 / 总 with a screenshot each, the period before and back, real taps on 微信读书 and
-- 月, then WeRead offline (the week kept from before, "更新于 …").
-- Expect every "STATS ..." verdict line to end with "ok".
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local NetworkMgr = require("ui/network/manager")
assert(dev.plugin().settings.mock_endpoint, "mock-reading-stats must run in the mock profile")

local app, page
local steps = {}
local function next_step()
    local step = table.remove(steps, 1)
    if step then UIManager:scheduleIn(0.5, step) else dev.done() end
end
local function verdict(name, ok, detail)
    dev.log("STATS " .. name .. ": " .. tostring(detail or "") .. " -> " .. (ok and "ok" or "FAIL"))
end
local function loaded()
    local entry = page and page.entries[page:key()]
    return entry and not entry.loading and entry or nil
end
-- Wait for the period shown, give the screen time to paint, then done(entry).
local function when_loaded(done)
    local started = os.time()
    local function poll()
        local entry = loaded()
        if entry or os.time() - started > 30 then
            return UIManager:scheduleIn(1.2, function() done(entry) end)
        end
        UIManager:scheduleIn(0.4, poll)
    end
    poll()
end
local function describe(entry)
    local view = entry and entry.view
    if not view then return "message: " .. tostring(entry and entry.message) end
    local metrics = {}
    for _i, metric in ipairs(view.summary.metrics) do metrics[#metrics + 1] = metric.label .. " " .. metric.value end
    return ("%s | %s | %s | %s %s | rank %d | %s"):format(view.nav.label, view.summary.title, view.summary.total,
        view.chart.kind, view.chart.title, #view.rank.rows, table.concat(metrics, ", "))
end
local function tappables(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.onTapApp and widget.dimen then out[#out + 1] = widget end
    for index = 1, #widget do tappables(widget[index], out) end
    return out
end
local function tap(widget)
    local d = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", time = require("ui/time").now(),
        pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 } }))
end

steps[#steps + 1] = function()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then ReaderUI.instance:onHome() end
    UIManager:scheduleIn(2.5, function()
        app = dev.plugin()
        if app.app_shell then app:closeAiReadApp() end
        app:openAiReadApp("me")
        UIManager:scheduleIn(2, next_step)
    end)
end
-- 阅读时间上报: 阅读统计 first.
steps[#steps + 1] = function()
    app:showAppReadingTimeSettings()
    UIManager:scheduleIn(1, function()
        local settings_page = app.app_shell:currentView()
        local first = settings_page.rows and settings_page.rows[1]
        verdict("entry row", first and first.title == "阅读统计", first and (first.title .. " · " .. tostring(first.subtitle)))
        dev.shot("stats-entry")
        first.link()
        UIManager:scheduleIn(0.5, function()
            page = app.app_shell:currentView()
            verdict("page opened", page and page.entries ~= nil and page.source == "local" and page.mode == "weekly",
                page and (page.source .. " " .. page.mode))
            next_step()
        end)
    end)
end
for _i, source in ipairs({ "local", "weread" }) do
    for _j, mode in ipairs({ "weekly", "monthly", "annually", "overall" }) do
        steps[#steps + 1] = function()
            page:choose(source, mode)
            when_loaded(function(entry)
                verdict(source .. " " .. mode, entry and entry.view ~= nil, describe(entry))
                dev.shot("stats-" .. source .. "-" .. mode)
                next_step()
            end)
        end
    end
end
-- The week before, and back.
local this_week
steps[#steps + 1] = function()
    page:choose("local", "weekly")
    when_loaded(function(entry)
        this_week = entry.view.nav.label
        page:shift(-1)
        when_loaded(function(before)
            verdict("the week before", before and before.view and before.view.nav.label ~= this_week
                and before.view.nav.can_next and page:position().offset == -1, describe(before))
            dev.shot("stats-local-weekly-before")
            page:shift(1)
            when_loaded(function(back)
                verdict("back to this week", back and back.view and back.view.nav.label == this_week
                    and page:position().offset == 0 and not back.view.nav.can_next, describe(back))
                next_step()
            end)
        end)
    end)
end
-- The month before, then the 月 tab again: this month.
steps[#steps + 1] = function()
    page:choose("local", "monthly")
    when_loaded(function()
        page:shift(-1)
        when_loaded(function(before)
            page:choose("local", "monthly")
            when_loaded(function(entry)
                verdict("the tab again: this month", before and before.view and page:position().offset == 0
                    and entry and entry.view and not entry.view.nav.can_next, describe(entry))
                page:choose("local", "weekly")
                next_step()
            end)
        end)
    end)
end
-- Real taps: 微信读书, then 月.
steps[#steps + 1] = function()
    local list = tappables(app.app_shell[1])
    dev.log("STATS tappables: " .. #list)
    tap(list[2])
    UIManager:scheduleIn(1.5, function()
        verdict("tap 微信读书", page.source == "weread", page.source)
        list = tappables(app.app_shell[1])
        tap(list[4])
        -- A tap's callback runs on the next tick.
        UIManager:scheduleIn(0.6, function()
            when_loaded(function(entry)
                verdict("tap 月", page.mode == "monthly" and entry and entry.view
                    and entry.view.chart.kind == "calendar", page.mode)
                dev.shot("stats-tapped")
                next_step()
            end)
        end)
    end)
end
-- WeRead offline: the current week kept from before, with its time.
steps[#steps + 1] = function()
    local saved = { isConnected = NetworkMgr.isConnected, isOnline = NetworkMgr.isOnline }
    NetworkMgr.isConnected = function() return false end
    NetworkMgr.isOnline = function() return false end
    page.entries = {}
    page:choose("weread", "weekly")
    page:load()
    when_loaded(function(entry)
        verdict("WeRead offline", entry and entry.view and type(entry.note) == "string"
            and entry.note:find("更新于", 1, true) ~= nil, tostring(entry and entry.note))
        dev.shot("stats-weread-offline")
        page:shift(-1)
        when_loaded(function(before)
            verdict("WeRead offline, the week before", before and before.view == nil and before.message ~= nil,
                tostring(before and before.message))
            dev.shot("stats-weread-offline-before")
            -- No neighbours without data: "›" goes back to the week it came from.
            page:shift(1)
            when_loaded(function(again)
                NetworkMgr.isConnected, NetworkMgr.isOnline = saved.isConnected, saved.isOnline
                verdict("› back from a week without data", page:position().offset == 0 and again ~= nil
                    and again.view ~= nil, describe(again))
                next_step()
            end)
        end)
    end)
end
steps[#steps + 1] = function()
    if app.app_shell then app:closeAiReadApp() end
    next_step()
end

dev.run{ { 0.2, next_step } }
