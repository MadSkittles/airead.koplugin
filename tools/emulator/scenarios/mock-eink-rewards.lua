-- Scenario (MOCK profile): 墨水屏客户端授权 and 本周阅读奖励. 账户 → 本周阅读 asks for the
-- authorization → the WeChat QR (the mock confirms on the third poll) → the rewards page →
-- 领取 on a tier → the choice sheet → 2 书币 → 奖励已领取 → an expired token is renewed on the
-- next load → 取消授权. Reset the mock first: curl -X POST <mock>/__eink -d '{"reset":true}'.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-eink-rewards must run in the mock profile")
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
        dev.log("EINK no tappable for", tostring(label))
        return
    end
    local d = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end

local function top()
    local stack = UIManager._window_stack
    return stack[#stack] and stack[#stack].widget
end

-- POST to the mock's control endpoints (not the WeRead API).
local function mock_post(path, body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    local endpoint = dev.plugin().settings.mock_endpoint
    http.request{ url = endpoint .. path, method = "POST", source = ltn12.source.string(body),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#body) } }
end

local app
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:einkClient():forget()
        mock_post("/__eink", '{"reset":true}')
        app:openWeReaderApp("me")
        app:showAppAccount()
    end},
    {4, function()
        dev.log("EINK account row:", app:appEinkSubtitle())
        dev.shot("eink-account-before")
        tap(find_tappable(app.app_shell, "本周阅读"), "本周阅读")
    end},
    {1.5, function()
        local dialog = top()
        dev.log("EINK prompt:", tostring(dialog and dialog.ok_text))
        dev.shot("eink-prompt")
        if dialog and dialog.ok_callback then
            UIManager:close(dialog)
            dialog.ok_callback()
        end
    end},
    {2.5, function()
        local dialog = top()
        dev.log("EINK QR shown:", tostring(dialog and dialog.text))
        dev.shot("eink-qr")
    end},
    {8, function()
        local page = app.app_shell:currentView()
        dev.log("EINK after scan:", "authorized=" .. tostring(app:einkClient():authorized()),
            "page=" .. tostring(page.model ~= nil), "minutes=" .. tostring(page.model and page.model.minutes),
            "rows=" .. tostring(page.model and #page.model.tiers))
        dev.shot("eink-rewards")
        tap(find_tappable(app.app_shell, "领取"), "领取")
    end},
    {1.5, function()
        dev.shot("eink-claim-sheet")
        -- The 领取 pill of the innermost row that holds the label "2 书币".
        local function pill_for(widget, label)
            if type(widget) ~= "table" then return nil end
            for index = 1, #widget do
                local hit = pill_for(widget[index], label)
                if hit then return hit end
            end
            if has_text(widget, label) then return find_tappable(widget, "领取") end
        end
        tap(pill_for(top(), "2 书币"), "2 书币")
    end},
    {3, function()
        local dialog = top()
        dev.log("EINK claim result:", tostring(dialog and dialog.title))
        dev.shot("eink-claimed")
        if dialog and dialog.buttons then UIManager:close(dialog) end
        local page = app.app_shell:currentView()
        local tier = require("airead.lib.app.rewards_model").find(page.model, 3)
        dev.log("EINK tier 3:", tostring(tier and tier.status), tostring(tier and tier.chosen))
        mock_post("/__control", '{"eink_expire":1}')
        page:reload()
    end},
    {3, function()
        local page = app.app_shell:currentView()
        dev.log("EINK reload after expiry:", "model=" .. tostring(page.model ~= nil), "failed=" .. tostring(page.failed))
        app.app_shell:pop()
    end},
    {2, function()
        dev.log("EINK account row:", app:appEinkSubtitle())
        dev.shot("eink-account-after")
        app:showAppEinkAuthorization()
    end},
    {1.5, function()
        local dialog = top()
        dev.shot("eink-status")
        local revoke = dialog and dialog.buttons and dialog.buttons[1] and dialog.buttons[1][1]
        if revoke and revoke.callback then revoke.callback() end
    end},
    {2, function()
        dev.log("EINK after revoke:", "authorized=" .. tostring(app:einkClient():authorized()), app:appEinkSubtitle())
        app.app_shell:close()
        dev.done()
    end},
}
