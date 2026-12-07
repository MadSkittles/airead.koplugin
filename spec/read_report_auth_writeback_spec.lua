-- The reading-time report runs in a child process, which never writes the settings: what it
-- renewed goes back to KOReader's own process. A login made from the e-ink authorization renews
-- the e-ink record together with wr_skey, so both go back together (a web cookie and an e-ink
-- record that disagree would cost a failed call and a renewal), and only when the parent's web
-- auth did not change meanwhile.
package.path = "./?.lua;./?/init.lua;" .. package.path

package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.protocol"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return {
        scoped = function()
            local noop = function() end
            return { dbg = noop, info = noop, warn = noop, err = noop }
        end,
    }
end

local Cookie = require("airead.lib.cookie")
local ReadReport = require("airead.lib.read_report")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function copy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, item in pairs(value) do out[key] = copy(item) end
    return out
end
local function new_settings(store)
    local settings = { store = store, flushes = 0 }
    function settings:get(key, default) if self.store[key] == nil then return default end return self.store[key] end
    function settings:set(key, value) self.store[key] = value end
    function settings:flush() self.flushes = self.flushes + 1 end
    function settings:update_auth(credentials, options)
        options = options or {}
        if type(credentials.cookies) == "table" then
            self.store.cookies = options.replace_cookies and copy(credentials.cookies)
                or Cookie.merge(self.store.cookies or {}, credentials.cookies)
        end
        for _i, key in ipairs({ "wr_ticket", "wr_wrpa" }) do
            if type(credentials[key]) == "string" then self.store[key] = credentials[key] end
        end
        if type(credentials.account) == "table" then self.store.account = copy(credentials.account) end
        if type(credentials.eink) == "table" then self.store.eink = copy(credentials.eink) end
        if options.flush ~= false then self:flush() end
        return true
    end
    return settings
end
local function derived_store()
    return {
        account = { user_vid = "900000", login_method = "eink" },
        cookies = { wr_vid = "900000", wr_skey = "tokenAAA", wr_fp = "1" },
        eink = { vid = "900000", accessToken = "tokenAAA", refreshToken = "refresh1" },
        wr_ticket = "", wr_wrpa = "",
    }
end
local function report_with(settings, pipeline)
    local report = setmetatable({ settings = settings }, ReadReport)
    report._run_pipeline = pipeline
    return report
end

-- The child renews the derived login (as airead.lib.eink_client does: the record, then wr_skey).
local parent = report_with(new_settings(derived_store()))
local fingerprints = { auth = parent:_auth_fingerprint() }
local child = report_with(new_settings(copy(parent.settings.store)), function(self)
    self.settings:set("eink", { vid = "900000", accessToken = "tokenBBB", refreshToken = "refresh1" })
    self.settings:update_auth({ cookies = { wr_vid = "900000", wr_skey = "tokenBBB" } })
    return { accepted = true }
end)
local outcome = child:_child_report("900001", true)
expect(outcome.accepted and child.settings.flushes == 0, "the child never writes the settings")
expect(outcome.auth and outcome.auth.cookies.wr_skey == "tokenBBB" and outcome.auth.eink
    and outcome.auth.eink.accessToken == "tokenBBB", "the renewed cookies and e-ink record go back together")
parent:_apply_side_effects("900001", outcome, fingerprints)
expect(parent.settings.store.cookies.wr_skey == "tokenBBB" and parent.settings.store.eink.accessToken == "tokenBBB",
    "the parent holds the new token in both")

-- Nothing renewed: nothing goes back.
child = report_with(new_settings(derived_store()), function() return { accepted = true } end)
expect(child:_child_report("900001", true).auth == nil, "no auth without a renewal")

-- The parent renewed meanwhile: its newer token stays.
parent = report_with(new_settings(derived_store()))
fingerprints = { auth = parent:_auth_fingerprint() }
child = report_with(new_settings(copy(parent.settings.store)), function(self)
    self.settings:set("eink", { vid = "900000", accessToken = "tokenBBB", refreshToken = "refresh1" })
    self.settings:update_auth({ cookies = { wr_skey = "tokenBBB" } })
    return { accepted = true }
end)
outcome = child:_child_report("900001", true)
parent.settings.store.eink.accessToken = "tokenCCC"
parent.settings.store.cookies.wr_skey = "tokenCCC"
parent:_apply_side_effects("900001", outcome, fingerprints)
expect(parent.settings.store.cookies.wr_skey == "tokenCCC" and parent.settings.store.eink.accessToken == "tokenCCC",
    "the parent's newer token is kept")

-- A web login renewed in the child: its cookies go back, the e-ink record is left alone.
local web = derived_store()
web.account.login_method = "qr"
web.cookies.wr_skey = "webSKEY1"
parent = report_with(new_settings(web))
fingerprints = { auth = parent:_auth_fingerprint() }
child = report_with(new_settings(copy(web)), function(self)
    self.settings:update_auth({ cookies = { wr_skey = "webSKEY2" } })
    return { accepted = true }
end)
outcome = child:_child_report("900001", true)
expect(outcome.auth and outcome.auth.eink == nil, "no e-ink record from a web renewal")
parent:_apply_side_effects("900001", outcome, fingerprints)
expect(parent.settings.store.cookies.wr_skey == "webSKEY2" and parent.settings.store.eink.accessToken == "tokenAAA",
    "web cookies renewed, e-ink record unchanged")

print(("read_report_auth_writeback_spec: %d checks"):format(checks))
