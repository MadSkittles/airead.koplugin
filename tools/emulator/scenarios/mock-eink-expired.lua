-- Scenario (MOCK profile): a 墨水屏客户端授权 the service revoked. Authorize (QR, the mock confirms
-- on the third poll), revoke it in the mock (control eink_revoked), open 我的 → 账户: the quiet check
-- finds it refused and the row reads 已失效 · 请重新扫码授权. 本周阅读 then asks for a new scan, which
-- keeps the device id and opens the rewards. Revoked again while the rewards page reloads: the page
-- asks for the scan itself. Ends with the authorization revoked and the mock reset.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-eink-expired must run in the mock profile")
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
        dev.log("EXPIRED no tappable for", tostring(label))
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

-- Confirm the prompt on top (a ConfirmBox): its OK starts the scan.
local function confirm_top(label)
    local dialog = top()
    dev.log("EXPIRED " .. label .. ":", tostring(dialog and dialog.text))
    if dialog and dialog.ok_callback then
        UIManager:close(dialog)
        dialog.ok_callback()
    end
end

local app, device_id
dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:einkClient():forget()
        mock_post("/__eink", '{"reset":true}')
        mock_post("/__control", '{"eink_revoked":false}')
        app:openWeReaderApp("me")
        app:showAppEinkAuthorization()
    end},
    {1.5, function() confirm_top("first prompt") end},
    {8, function()
        local credentials = app:einkClient():credentials()
        device_id = credentials and credentials.deviceId
        dev.log("EXPIRED authorized:", tostring(app:einkClient():authorized()))
        -- WeRead revokes it (removed from the login devices, or run out).
        mock_post("/__control", '{"eink_revoked":true}')
        app:showAppAccount()
    end},
    {4, function()
        dev.log("EXPIRED account row:", app:appEinkSubtitle(), "expired=" .. tostring(app:einkClient():expired()))
        dev.shot("eink-expired-account")
        tap(find_tappable(app.app_shell, "本周阅读"), "本周阅读")
    end},
    {1.5, function()
        dev.shot("eink-expired-prompt")
        confirm_top("weekly prompt")
    end},
    {8, function()
        local credentials = app:einkClient():credentials()
        local page = app.app_shell:currentView()
        dev.log("EXPIRED after the new scan:", "authorized=" .. tostring(app:einkClient():authorized()),
            "same device=" .. tostring(credentials and credentials.deviceId == device_id),
            "rewards=" .. tostring(page.model ~= nil))
        dev.shot("eink-expired-rescanned")
        mock_post("/__control", '{"eink_revoked":true}')
        page:reload()
    end},
    {3, function()
        local page = app.app_shell:currentView()
        dev.log("EXPIRED reload while revoked:", "failed=" .. tostring(page.failed ~= nil),
            "expired=" .. tostring(app:einkClient():expired()))
        dev.shot("eink-expired-feature-prompt")
        confirm_top("rewards prompt")
    end},
    {8, function()
        local page = app.app_shell:currentView()
        dev.log("EXPIRED rewards after the scan:", "authorized=" .. tostring(app:einkClient():authorized()),
            "rewards=" .. tostring(page.model ~= nil), "failed=" .. tostring(page.failed))
        app.app_shell:pop()
    end},
    {2.5, function()
        dev.log("EXPIRED account row:", app:appEinkSubtitle())
        dev.shot("eink-expired-account-after")
        app:einkClient():forget()
        mock_post("/__control", '{"eink_revoked":false}')
        mock_post("/__eink", '{"reset":true}')
        app.app_shell:close()
        dev.done()
    end},
}
