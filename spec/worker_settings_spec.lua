-- A background worker does not write the settings: the auth it renewed goes back to KOReader's
-- own process, merged only when that process's auth did not change meanwhile. A login made from
-- the e-ink authorization renews the e-ink record with the web cookies: both go back together.
-- What the worker did not change (its fork-time copy of the e-ink record) never goes back.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Cookie = require("airead.lib.cookie")
local WorkerSettings = require("airead.lib.worker_settings")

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

-- The parent before launching, the child after the fork (a copy of the same settings).
local parent = new_settings(derived_store())
local expected = WorkerSettings.fingerprint(parent)
local child = new_settings(copy(parent.store))
local outcome = WorkerSettings.capture(child)
expect(outcome() == nil, "nothing changed, nothing goes back")
-- The child renews the e-ink token (the record and the cookies, as airead.lib.eink_client does).
child:set("eink", { vid = "900000", accessToken = "tokenBBB", refreshToken = "refresh1" })
child:update_auth({ cookies = { wr_vid = "900000", wr_skey = "tokenBBB" } })
expect(child.flushes == 0, "the child never flushes")
local auth = outcome()
expect(auth and auth.cookies.wr_skey == "tokenBBB" and auth.eink and auth.eink.accessToken == "tokenBBB",
    "the cookies and the e-ink record go back together")
expect(WorkerSettings.merge(parent, expected, auth), "merged")
expect(parent.store.cookies.wr_skey == "tokenBBB" and parent.store.eink.accessToken == "tokenBBB",
    "the parent holds the new token in both")

-- A web renewal in the child does not send back its stale copy of the e-ink record.
parent = new_settings(derived_store())
parent.store.account.login_method = "qr"
parent.store.cookies.wr_skey = "webSKEY1"
expected = WorkerSettings.fingerprint(parent)
child = new_settings(copy(parent.store))
outcome = WorkerSettings.capture(child)
child:update_auth({ cookies = { wr_skey = "webSKEY2" } })
auth = outcome()
expect(auth and auth.cookies.wr_skey == "webSKEY2" and auth.eink == nil and auth.account == nil,
    "only what the child changed goes back")
expect(WorkerSettings.merge(parent, expected, auth) and parent.store.cookies.wr_skey == "webSKEY2"
    and parent.store.eink.accessToken == "tokenAAA", "the web renewal merged, the e-ink record untouched")

-- The parent renewed the derived login meanwhile (the record and wr_skey): not merged.
parent = new_settings(derived_store())
expected = WorkerSettings.fingerprint(parent)
child = new_settings(copy(parent.store))
outcome = WorkerSettings.capture(child)
child:set("eink", { vid = "900000", accessToken = "tokenBBB", refreshToken = "refresh1" })
child:update_auth({ cookies = { wr_skey = "tokenBBB" } })
parent.store.eink = { vid = "900000", accessToken = "tokenCCC", refreshToken = "refresh1" }
parent.store.cookies.wr_skey = "tokenCCC"
expect(WorkerSettings.fingerprint(parent) ~= expected, "a derived renewal changes the fingerprint")
expect(not WorkerSettings.merge(parent, expected, outcome()) and parent.store.eink.accessToken == "tokenCCC",
    "the parent's newer token stays")

-- A web login: the parent renewed its e-ink authorization meanwhile, the child its web cookies;
-- both are kept (no conflict, nothing renewed twice).
parent = new_settings(derived_store())
parent.store.account.login_method = "qr"
parent.store.cookies.wr_skey = "webSKEY1"
expected = WorkerSettings.fingerprint(parent)
child = new_settings(copy(parent.store))
outcome = WorkerSettings.capture(child)
child:update_auth({ cookies = { wr_skey = "webSKEY2" } })
parent.store.eink = { vid = "900000", accessToken = "tokenCCC", refreshToken = "refresh1" }
expect(WorkerSettings.merge(parent, expected, outcome()) and parent.store.cookies.wr_skey == "webSKEY2"
    and parent.store.eink.accessToken == "tokenCCC", "the web renewal merged, the parent's e-ink token kept")

-- A web login moved to the e-ink authorization in the child: the account goes back too.
parent = new_settings(derived_store())
parent.store.account.login_method = "qr"
expected = WorkerSettings.fingerprint(parent)
child = new_settings(copy(parent.store))
outcome = WorkerSettings.capture(child)
child:update_auth({ cookies = { wr_vid = "900000", wr_skey = "tokenAAA" }, account = { user_vid = "900000",
    login_method = "eink" } }, { replace_cookies = true })
auth = outcome()
expect(auth and auth.account and auth.account.login_method == "eink", "the account change goes back")
expect(WorkerSettings.merge(parent, expected, auth) and parent.store.account.login_method == "eink", "merged")

print("worker_settings_spec: " .. checks .. " checks passed")
