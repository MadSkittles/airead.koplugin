-- 我的: the page shows what was known at once (the last answer kept) and reads the rest in a
-- background worker, so it takes taps meanwhile (the four reads took seconds on a Kindle, with
-- the page frozen). The child never renews the web session; KOReader's own process does and
-- reads once more. Without child processes the reads run here, as before.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/uimanager"] = function()
    return { show = function() end, close = function() end, scheduleIn = function() end, nextTick = function() end }
end
local function template(text, ...)
    local values = { ... }
    return (text:gsub("%%(%d+)", function(index) return tostring(values[tonumber(index)] or "") end))
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = template, log_error = tostring, display_error = tostring }
end
package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["ffi/util"] = function()
    return { template = function(text, ...)
        local values = { ... }
        return (text:gsub("%%(%d+)", function(index) return tostring(values[tonumber(index)] or "") end))
    end }
end

local NetErrors = require("airead.lib.net_errors")
local App = require("airead.ui.app_controller")

local extras = {}
local renewals = 0
local reads = {}
local balance_fails_with
local client = {
    gateway = function(_self, path, params)
        reads[#reads + 1] = path
        if path == "/user" then return { name = "新的名字" } end
        if path == "/readdata/detail" then
            return params.mode == "overall" and { totalReadTime = 600 * 60, readDays = 12 } or { totalReadTime = 90 * 60 }
        end
    end,
    get_pay_balance = function(_self)
        reads[#reads + 1] = "balance"
        if balance_fails_with then
            local message = balance_fails_with
            -- The session is valid again once KOReader's own process renewed it.
            if NetErrors.renewal_needed(message) and renewals > 0 then message = "ok" end
            if message ~= "ok" then error(message, 0) end
        end
        return { balance = 18.6, peerBalance = 0 }
    end,
    get_member_card_summary = function()
        reads[#reads + 1] = "card"
        return { expiredTime = os.time() + 20 * 86400, expired = 0 }
    end,
}
client.renew_cookie = function() renewals = renewals + 1 end

-- A worker whose task runs as in a child process: the client's renewal_disabled is the child's.
local jobs = {}
local worker_available = true
local worker = {
    start = function(_self, options)
        if not worker_available then return false, "no subprocess support" end
        jobs[#jobs + 1] = options
        return true
    end,
}
local function finish_job(index)
    local job = jobs[index]
    local saved = client.renewal_disabled
    local ok, value = pcall(job.task, {})
    client.renewal_disabled = saved
    job.on_done(ok and { ok = true, value = value } or { ok = false, error = tostring(value) })
end

local link = true
local inline = 0
local host = setmetatable({
    settings = {
        is_api_configured = function() return true end,
        is_cookie_configured = function() return true end,
        get = function(_self, key, default) if key == "account" then return { name = "缓存的名字" } end return default end,
        data_dir = "/data",
    },
    client = client,
    library_db = {
        getShelfExtra = function(_self, key) return extras[key] end,
        cacheShelfExtra = function(_self, key, value) extras[key] = value return true end,
    },
    isNetworkConnected = function() return link end,
    runOnlineTask = function(_self, _label, task) inline = inline + 1 task() return true end,
    appProfileWorker = function() return worker end,
}, { __index = App })

local shown = {}
local function load() host:loadAppProfile(function(profile) shown[#shown + 1] = profile end) end

-- What was kept from last time shows at once; nothing is read on KOReader's own thread.
extras.app_profile = { name = "缓存的名字", account_text = "书币 1.00", total_minutes = 100 }
load()
expect(#shown == 1 and shown[1].account_text == "书币 1.00" and shown[1].total_minutes == 100, "the kept answer at once")
expect(#reads == 0 and #jobs == 1 and jobs[1].kind == "profile", "the reads wait for the worker")

-- The worker answers: the page and the kept answer get the new values.
finish_job(1)
expect(#shown == 2 and shown[2].name == "新的名字" and shown[2].total_minutes == 600 and shown[2].week_minutes == 90,
    "the new values")
expect(shown[2].account_text and shown[2].account_text:find("18.60", 1, true), "coins: " .. tostring(shown[2].account_text))
expect(extras.app_profile.total_minutes == 600 and extras.app_profile.name == "新的名字", "kept for next time")
expect(inline == 0 and renewals == 0, "no read and no renewal here")

-- The child found the web session expired: renewed here, read once more.
balance_fails_with = "web session expired; the renewal is left to KOReader's own process"
shown, jobs = {}, {}
load()
finish_job(1)
expect(renewals == 1 and #jobs == 2, "renewed here, a second worker read")
finish_job(2)
expect(shown[#shown].account_text and shown[#shown].account_text:find("18.60", 1, true), "then the account row")
balance_fails_with = nil

-- A read that failed keeps the value shown before.
client.gateway = function() error("HTTP 502") end
shown, jobs = {}, {}
load()
finish_job(1)
expect(shown[#shown].total_minutes == 600 and shown[#shown].name == "新的名字", "failed reads keep the kept values")

-- No child processes: the reads run here, as before.
worker_available = false
inline = 0
client.gateway = function(_self, path) if path == "/user" then return { name = "在这里读的" } end return {} end
shown, jobs = {}, {}
load()
expect(inline == 1 and shown[#shown].name == "在这里读的", "read here without a worker")
worker_available = true

-- No Wi-Fi link: only the kept answer.
link = false
shown, jobs = {}, {}
load()
expect(#shown == 1 and #jobs == 0, "offline: the kept answer only")

print(("app_profile_background_spec: %d checks"):format(checks))
