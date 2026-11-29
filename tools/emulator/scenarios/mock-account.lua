-- Scenario (MOCK profile): 我的 → 账户 (real taps). The 账户 row shows the coins and the
-- 会员卡 days; the page shows the two cards and 本周阅读 (mock: 12.50 coins, 17 days);
-- the 充值 bar only says where to top up; 本周阅读 opens the weekly statistics.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-account must run in the mock profile")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

local function texts(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if type(widget.text) == "string" then out[#out + 1] = widget.text end
    for index = 1, #widget do texts(widget[index], out) end
    return out
end

local function has_text(widget, text)
    for _i, value in ipairs(texts(widget)) do
        if value == text then return true end
    end
    return false
end

local function find_tappable(widget, text)
    if type(widget) ~= "table" then return nil end
    if widget.onTapApp and widget.dimen and has_text(widget, text) then
        -- The innermost tappable holding the text.
        for index = 1, #widget do
            local inner = find_tappable(widget[index], text)
            if inner then return inner end
        end
        return widget
    end
    for index = 1, #widget do
        local found = find_tappable(widget[index], text)
        if found then return found end
    end
end

local function tap(widget, label)
    if not widget or not widget.dimen then
        dev.log("ACCOUNT no tappable for", tostring(label))
        return
    end
    local d = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end

local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("me")
    end},
    {4, function()
        local view = app.app_shell:currentView()
        dev.log("ACCOUNT row subtitle:", tostring(view.profile and view.profile.account_text))
        dev.shot("account-profile-row")
        tap(find_tappable(app.app_shell, "账户"), "账户")
    end},
    {4, function()
        local page = app.app_shell:currentView()
        local a = page.account or {}
        dev.log("ACCOUNT page:", "balance=" .. tostring(a.balance), "days=" .. tostring(a.card and a.card.days),
            "weekly=" .. tostring(a.weekly and a.weekly.minutes), "failed=" .. tostring(a.failed))
        dev.shot("account-page")
        tap(find_tappable(app.app_shell, "充值书币 →"), "充值书币")
    end},
    {1, function()
        dev.shot("account-topup-hint")
    end},
    {3, function() tap(find_tappable(app.app_shell, "本周阅读"), "本周阅读") end},
    {4, function()
        local stack = UIManager._window_stack
        local top = stack[#stack] and stack[#stack].widget
        dev.log("ACCOUNT weekly opens:", tostring(top and (top.name or top.title or top.id)), "windows=" .. #stack)
        dev.shot("account-weekly")
        if top and top ~= app.app_shell then UIManager:close(top) end
    end},
    {2, function()
        app.app_shell:close()
        dev.done()
    end},
}
