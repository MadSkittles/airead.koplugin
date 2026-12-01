package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed")) end
end

package.preload["device"] = function()
    return { screen = { getWidth = function() return 600 end,
        getHeight = function() return 800 end } }
end
package.preload["airead.lib.i18n"] = function()
    return { tr = function(text) return text end }
end
package.preload["ui/widget/inputdialog"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    local function noop() end
    return {
        dbg = noop, info = noop, warn = noop, err = noop,
        scoped = function()
            return { dbg = noop, info = noop, warn = noop, err = noop }
        end,
    }
end
package.preload["ui/widget/qrmessage"] = function() return {} end
package.preload["ffi/util"] = function()
    return { template = function(text) return text end }
end
local scheduled = {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, _delay, fn) scheduled[#scheduled + 1] = fn end,
        show = function() end,
        close = function() end,
    }
end
package.preload["airead.lib.protocol"] = function()
    return {
        urlencode = function(value)
            return tostring(value):gsub(" ", "%%20")
        end,
    }
end

local requests = {}
local client = {
    request = function(_self, options)
        requests[#requests + 1] = options
        return "{}", 200, {}
    end,
    decode_http_json = function()
        return { logicCode = "PENDING" }
    end,
}

local QRLogin = require("airead.lib.qr_login")
local otp_login = QRLogin:new({}, client, {})

otp_login:_poll_protocol("uid value", "")
expect(requests[1].url ==
    "https://weread.qq.com/api/auth/getLoginInfo?uid=uid%20value&otp=",
    "empty OTP was not serialized with an explicit value")

otp_login:_poll_protocol("uid value", "1234")
expect(requests[2].url ==
    "https://weread.qq.com/api/auth/getLoginInfo?uid=uid%20value&otp=1234",
    "non-empty OTP was serialized incorrectly")

local function run_login(fingerprint)
    local protocol_requests, saved = {}, nil
    local responses = {
        { "html", { ["set-cookie"] = "wr_preflight=test-preflight; Path=/" } },
        { { uid = "test-uid" } },
        { { succeed = true, webLoginVid = "test-user", accessToken = "test-access", refreshToken = "test-refresh" } },
        { { name = "Test user" } },
        { { apikey = "test-api-key" } },
    }
    local protocol_client = {
        request = function(_self, opts)
            protocol_requests[#protocol_requests + 1] = opts
            local response = table.remove(responses, 1)
            return response[1], 200, response[2] or {}
        end,
        decode_http_json = function(_self, body) return body end,
    }
    protocol_client.request_follow = protocol_client.request
    local values = { data_owner_vid = "previous-user", pending_write_books = { ["7"] = true }, books = {} }
    local settings = {
        get_device_fingerprint = function() return fingerprint end,
        update_auth = function(_self, credentials, options)
            expect(options.replace_cookies, "login should replace account cookies")
            saved = credentials
        end,
        get = function(_self, key, default) if values[key] == nil then return default end return values[key] end,
        set = function(_self, key, value) values[key] = value end,
        flush = function() end,
    }
    package.loaded["airead.lib.annotation_store"] = { new = function()
        return { clearKinds = function() return true end }
    end }
    local protocol_login = QRLogin:new({}, protocol_client, settings)
    local uid = protocol_login:_begin_protocol()
    local result = protocol_login:_poll_protocol(uid)
    protocol_login:_complete_protocol(result, protocol_login.generation)
    local expected_urls = {
        "https://weread.qq.com/r/weread-skills",
        "https://weread.qq.com/api/auth/getLoginUid",
        "https://weread.qq.com/api/auth/getLoginInfo?uid=test-uid&otp=",
        "https://weread.qq.com/api/userInfo?userVid=test-user",
        "https://weread.qq.com/api/skills/apikeyGet?only_show=1",
    }
    expect(#protocol_requests == #expected_urls, "fingerprint must not introduce a new login chain")
    for i, request in ipairs(protocol_requests) do
        expect(request.url == expected_urls[i], "classic login endpoint changed")
        expect(request.skip_cookie, "login must not inherit old account credentials")
        expect(request.headers.Cookie:find("wr_fp=" .. fingerprint, 1, true),
            "fingerprint missing from login request " .. i)
        expect(not request.headers.Cookie:find("wr_gid=", 1, true),
            "fingerprint-only experiment must not add a guest ID")
    end
    expect(protocol_requests[2].headers.Cookie:find("wr_preflight=test-preflight", 1, true),
        "fingerprint must not discard server cookies")
    expect(saved.cookies.wr_fp == fingerprint and saved.cookies.wr_skey == "test-access",
        "completed login must persist both the fingerprint and new credentials")
    expect(saved.api_key == "test-api-key" and protocol_login.login_cookies == nil,
        "login completion state changed")
    -- Another account logged in: what the previous one left waiting is not sent with it.
    expect(values.data_owner_vid == "test-user" and next(values.pending_write_books) == nil,
        "the previous account's queued writes were not dropped")
    return protocol_requests[2].headers.Cookie
end

expect(run_login("1234567890") ~= run_login("2345678901"),
    "separate device fingerprints must reach the server independently")

-- getLoginInfo is a ~55 s server long poll; abandoning it early loses the one-time
-- login result (next poll: HTTP 401 errcode -2013). The client must outwait it.
expect(type(requests[1].timeout) == "table" and requests[1].timeout[1] >= 60
    and requests[1].timeout[2] >= requests[1].timeout[1],
    "getLoginInfo must not abandon the server's long poll early")

local function new_host()
    local host = { infos = {} }
    function host:showInfo(text) self.infos[#self.infos + 1] = text end
    function host:showTransientInfo() end
    function host:showBusy() end
    function host:closeBusy() end
    function host:runOnlineTask(_label, fn) fn() end
    return host
end

-- Fake BackgroundWorker. run() executes the task like a forked child: the child
-- works on a copy of the login cookies, so the parent only sees what is returned.
local function fake_worker()
    local worker = { started = {}, cancelled = {} }
    function worker:available() return true end
    function worker:start(options)
        local request = { options = options }
        self.started[#self.started + 1] = request
        return true, request
    end
    function worker:cancel(request, reason)
        self.cancelled[#self.cancelled + 1] = { request = request, reason = reason }
    end
    function worker:run(index, owner)
        local parent_cookies, child_cookies = owner.login_cookies, {}
        for key, value in pairs(parent_cookies or {}) do child_cookies[key] = value end
        owner.login_cookies = child_cookies
        local ok, value = pcall(self.started[index].options.task, {})
        owner.login_cookies = parent_cookies
        self.started[index].options.on_done(ok and { ok = true, value = value }
            or { ok = false, error = tostring(value) })
    end
    return worker
end

local function poll_client(responses)
    local client_requests = {}
    return {
        request = function(_self, opts)
            client_requests[#client_requests + 1] = opts
            return "{}", 200, { ["set-cookie"] = "wr_poll=fresh; Path=/" }
        end,
        decode_http_json = function() return table.remove(responses, 1) end,
    }, client_requests
end

local function polling_login(responses, worker)
    local host = new_host()
    local poll_api, client_requests = poll_client(responses)
    local login = QRLogin:new(host, poll_api, {}, worker)
    login.qr_dialog = {}
    login.started_at = os.time()
    login.login_cookies = { wr_fp = "42" }
    return login, host, client_requests
end

do -- LOGIN_TIMEOUT with canRetry only ends one long-poll window: keep waiting.
    scheduled = {}
    local worker = fake_worker()
    local login, host = polling_login({ { logicCode = "LOGIN_TIMEOUT", succeed = false, canRetry = true } }, worker)
    login:_poll("uid-1", login.generation)
    expect(#worker.started == 1 and login.poll_request == worker.started[1],
        "QR poll did not run in the worker")
    worker:run(1, login)
    expect(#host.infos == 0, "LOGIN_TIMEOUT with canRetry was reported as an expired QR code")
    expect(#scheduled == 1 and login.qr_dialog ~= nil, "LOGIN_TIMEOUT with canRetry did not keep polling")
    expect(login.login_cookies.wr_poll == "fresh" and login.login_cookies.wr_fp == "42",
        "cookies merged by the worker poll were not applied in the parent")
    expect(login.poll_request == nil, "finished poll request was not released")
end

do -- canRetry=false means the QR code really expired.
    scheduled = {}
    local worker = fake_worker()
    local login, host = polling_login({ { logicCode = "LOGIN_TIMEOUT", succeed = false, canRetry = false } }, worker)
    login:_poll("uid-2", login.generation)
    worker:run(1, login)
    expect(#host.infos == 1 and host.infos[1]:find("expired", 1, true), "expired QR code was not reported")
    expect(#scheduled == 0 and login.qr_dialog == nil, "expired QR code kept polling")
end

do -- A scan confirmed during the long poll completes the login.
    scheduled = {}
    local worker = fake_worker()
    local login = polling_login({ { succeed = true, webLoginVid = "v" } }, worker)
    local completed
    login._complete = function(_self, result) completed = result end
    login:_poll("uid-3", login.generation)
    worker:run(1, login)
    expect(completed and completed.succeed == true and completed.webLoginVid == "v",
        "successful poll result did not complete the login")
end

do -- Cancelling stops the worker poll and ignores its late result.
    scheduled = {}
    local worker = fake_worker()
    local login, host = polling_login({ { succeed = true } }, worker)
    local completed = false
    login._complete = function() completed = true end
    login:_poll("uid-4", login.generation)
    local request = login.poll_request
    login:cancel()
    expect(#worker.cancelled == 1 and worker.cancelled[1].request == request,
        "cancel did not stop the worker poll")
    worker:run(1, login)
    expect(not completed and #host.infos == 0 and #scheduled == 0,
        "late poll result after cancel was not ignored")
end

do -- Worker launch failure (reported synchronously) falls back to one in-process poll.
    scheduled = {}
    local failing = { available = function() return true end }
    function failing:start(options)
        options.on_done({ ok = false, error = "low_memory" })
        return false, "low_memory"
    end
    local login, host, client_requests = polling_login(
        { { logicCode = "LOGIN_TIMEOUT", succeed = false, canRetry = true } }, failing)
    login:_poll("uid-5", login.generation)
    expect(#client_requests == 1 and #scheduled == 1 and #host.infos == 0,
        "worker launch failure did not fall back to exactly one in-process poll")
end

do -- Logging in again after an expired login resumes what was interrupted (start(on_login)).
    scheduled = {}
    local host = new_host()
    host.isNetworkOnline = function() return true end
    host.refreshLoginMenu = function() end
    local login = QRLogin:new(host, {}, {})
    login._begin_protocol = function() return "uid-5" end
    login._show_qr = function() end
    local resumed = 0
    login:start(function() resumed = resumed + 1 end)
    login._complete_protocol = function() return { name = "读者" } end
    login:_complete({ succeed = true }, login.generation)
    for _i, callback in ipairs(scheduled) do callback() end
    expect(resumed == 1 and host.infos[#host.infos]:find("successful", 1, true), "resumed once after logging in")
    scheduled = {}
    login:_complete({ succeed = true }, login.generation)
    for _i, callback in ipairs(scheduled) do callback() end
    expect(resumed == 1, "not resumed twice")
end

print("qr_login_spec: " .. checks .. " checks passed")
