-- Scenario (MOCK profile): 一次扫码登录. Logged out, the login starts with its guide (what to scan,
-- the API key it needs); 扫码登录 there shows the e-ink QR code (the mock confirms on the third
-- poll): the e-ink credentials, the web login made from them, the name and
-- the Skills API key are kept together, and the bookshelf loads with them. An expired web session
-- (control web_expire) renews through the e-ink refresh token and the read goes on. 我的 → 账户 has
-- no row of its own for the e-ink authorization. Ends with the mock login restored.
-- Expect every "SINGLE ..." verdict line to end with "ok".
local dev = ...
local UIManager = require("ui/uimanager")
local DerivedLogin = require("airead.lib.derived_login")
local plugin = dev.plugin()
assert(plugin.settings.mock_endpoint, "mock-single-login must run in the mock profile")
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") or name:find("^airead%.lib%.app%.") then package.loaded[name] = nil end
end

local function verdict(name, ok, detail)
    dev.log("SINGLE " .. name .. ": " .. tostring(detail or "") .. " -> " .. (ok and "ok" or "FAIL"))
end

local function mock_post(path, body)
    local http, ltn12 = require("socket.http"), require("ltn12")
    http.request{ url = plugin.settings.mock_endpoint .. path, method = "POST", source = ltn12.source.string(body),
        headers = { ["Content-Type"] = "application/json", ["Content-Length"] = tostring(#body) } }
end

local function wait_for(condition, seconds, done)
    local started = os.time()
    local function poll()
        local ok, value = pcall(condition)
        if ok and value then return done(true) end
        if os.time() - started > seconds then return done(false) end
        UIManager:scheduleIn(0.5, poll)
    end
    poll()
end

local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do out[key] = copy(item) end
    return out
end

local function texts(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if type(widget.text) == "string" then out[#out + 1] = widget.text end
    for index = 1, #widget do texts(widget[index], out) end
    return out
end

-- The 登录成功 message (it names the account).
local function close_login_message()
    local stack = UIManager._window_stack
    local top = stack[#stack] and stack[#stack].widget
    if top and type(top.text) == "string" and top.text:find("合成测试账号", 1, true) then UIManager:close(top) end
end

local settings = plugin.settings
local saved = {}
local steps = {}
local function next_step()
    local step = table.remove(steps, 1)
    if step then UIManager:scheduleIn(0.5, step) else dev.done() end
end

-- Logged out (the mock login kept for the end), the mock's e-ink state fresh.
steps[#steps + 1] = function()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then ReaderUI.instance:onHome() end
    for _i, key in ipairs({ "cookies", "api_key", "account", "eink", "wr_ticket", "wr_wrpa" }) do
        saved[key] = copy(settings:get(key, nil))
    end
    settings:reset_account()
    mock_post("/__eink", '{"reset":true}')
    mock_post("/__control", '{"web_expire":0}')
    verdict("logged out", not settings:is_cookie_configured() and not settings:is_api_configured(), "")
    UIManager:scheduleIn(2, next_step)
end

-- 扫码登录: the guide first (logged out), then the e-ink QR scan makes the whole login.
steps[#steps + 1] = function()
    local resumed = false
    plugin:startLogin(function() resumed = true end)
    UIManager:scheduleIn(1, function()
        local stack = UIManager._window_stack
        local guide = stack[#stack] and stack[#stack].widget
        local shown = guide and type(guide.title) == "string" and guide.title:find("API Key", 1, true) ~= nil
            and type(guide.buttons) == "table"
        verdict("login guide first", shown, shown and guide.buttons[1][1].text or "none")
        dev.shot("single-login-guide")
        if shown then guide.buttons[1][1].callback() end
        UIManager:scheduleIn(1.5, function() dev.shot("single-login-qr") end)
    end)
    wait_for(function()
        local account = settings:get("account", {})
        return account.login_method == "eink" and resumed
    end, 40, function(logged_in)
        local account, cookies, eink = settings:get("account", {}), settings:get("cookies", {}), settings:get("eink", {})
        verdict("login kept", logged_in and account.user_vid == "900000" and account.name == "合成测试账号",
            tostring(account.login_method) .. " " .. tostring(account.name))
        verdict("web login made from the e-ink token", cookies.wr_skey == eink.accessToken and cookies.wr_vid == "900000"
            and cookies.wr_fp ~= nil and cookies.wr_rt == nil and DerivedLogin.active(settings),
            "derived=" .. tostring(DerivedLogin.active(settings)))
        verdict("API key", settings:get("api_key", "") == "mock-api-key", "")
        verdict("what waited for the login ran", resumed, "")
        dev.shot("single-login-done")
        close_login_message()
        next_step()
    end)
end

-- The bookshelf with the API key; an expired web session renews through the e-ink login.
steps[#steps + 1] = function()
    local ok_shelf, shelf = pcall(plugin.client.gateway, plugin.client, "/shelf/sync", {})
    verdict("bookshelf", ok_shelf and type(shelf) == "table" and #(shelf.books or {}) > 0,
        ok_shelf and (#(shelf.books or {}) .. " books") or tostring(shelf))
    local before = settings:get("cookies", {}).wr_skey
    mock_post("/__control", '{"web_expire":1}')
    local ok, progress = pcall(plugin.client.get_web_json, plugin.client,
        "https://weread.qq.com/web/book/getProgress?bookId=900001")
    local cookies, eink = settings:get("cookies", {}), settings:get("eink", {})
    verdict("expired web session renewed through the e-ink login",
        ok and type(progress) == "table" and progress.book ~= nil and cookies.wr_skey ~= before
        and cookies.wr_skey == eink.accessToken, ok and "read after the renewal" or tostring(progress))
    next_step()
end

-- 我的 → 账户: no row of its own for the e-ink authorization.
steps[#steps + 1] = function()
    plugin:openAiReadApp("me")
    UIManager:scheduleIn(2, function()
        plugin:showAppAccount()
        UIManager:scheduleIn(3, function()
            local shown = table.concat(texts(plugin.app_shell), "|")
            verdict("account page", not plugin:appShowsEinkAuthorization()
                and not shown:find("墨水屏客户端授权", 1, true) and shown:find("登录状态", 1, true) ~= nil,
                plugin:appLoginSubtitle())
            dev.shot("single-login-account")
            plugin:closeAiReadApp()
            next_step()
        end)
    end)
end

-- The mock login back as it was.
steps[#steps + 1] = function()
    settings:update_auth({ cookies = saved.cookies or {}, api_key = saved.api_key or "", account = saved.account or {},
        wr_ticket = saved.wr_ticket or "", wr_wrpa = saved.wr_wrpa or "" }, { replace_cookies = true })
    settings:set("eink", saved.eink)
    settings:flush()
    mock_post("/__eink", '{"reset":true}')
    verdict("mock login restored", settings:get("account", {}).login_method == "mock", "")
    next_step()
end

dev.run{ { 0.5, next_step } }
