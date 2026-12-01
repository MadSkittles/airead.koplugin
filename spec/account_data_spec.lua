-- What is waiting to be sent belongs to the account that made it (airead.lib.account_data):
-- logging in again with the same account keeps it; logging in with another account drops it,
-- so nothing of one account is ever sent with another account's login.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end

local AccountData = require("airead.lib.account_data")

local function fake_settings(values)
    local flushes = 0
    local settings = { values = values }
    function settings:get(key, default)
        local value = self.values[key]
        if value == nil then return default end
        return value
    end
    function settings:set(key, value) self.values[key] = value end
    function settings:flush() flushes = flushes + 1 end
    function settings.flushes() return flushes end
    return settings
end

local cleared = {}
local store = { clearKinds = function(_self, book_id, kinds)
    cleared[#cleared + 1] = tostring(book_id) .. ":" .. table.concat(kinds, ",")
    return true
end }

local function books()
    return {
        ["100"] = { book_id = "100", title = "Kept", cached_chapters = { ["1"] = "/c/1.epub" },
            last_local_position = { percent = 10 },
            pending_upload_position = { percent = 42 }, pending_upload_reason = "close",
            agreed_position = { percent = 40 }, last_uploaded_position = { percent = 40 },
            verified_at = 5, local_changed_at = 6, psvts = "S", psvts_at = 7 },
        ["200"] = { book_id = "200", title = "Other" },
    }
end

-- Nobody owns the data yet (first login): the account takes it, nothing is dropped.
local settings = fake_settings({ books = books(), pending_write_books = { ["100"] = true } })
expect(AccountData.claim(settings, "A", { store = store }) == "new", "first owner")
expect(settings.values.data_owner_vid == "A" and #cleared == 0, "owned, nothing dropped")

-- The same account again (a new scan after the login expired): everything is kept.
expect(AccountData.claim(settings, "A", { store = store }) == "same", "same account")
expect(#cleared == 0 and settings.values.pending_write_books["100"], "queue kept")
expect(settings.values.books["100"].pending_upload_position.percent == 42, "position kept")

-- Another account: the previous one's queued writes, unsent positions and sync baselines go.
expect(AccountData.claim(settings, "B", { store = store }) == "switched", "switched")
table.sort(cleared)
expect(table.concat(cleared, " ") == "100:write 200:write", table.concat(cleared, " "))
expect(next(settings.values.pending_write_books) == nil, "no books with queued writes")
local kept = settings.values.books["100"]
expect(kept.pending_upload_position == nil and kept.pending_upload_reason == nil, "unsent position dropped")
expect(kept.agreed_position == nil and kept.last_uploaded_position == nil and kept.verified_at == nil
    and kept.local_changed_at == nil, "sync baselines of the old cloud dropped")
expect(kept.psvts == nil and kept.psvts_at == nil, "the old login's reader session dropped")
expect(kept.title == "Kept" and kept.cached_chapters["1"] == "/c/1.epub"
    and kept.last_local_position.percent == 10, "downloads and local reading kept")
expect(settings.values.data_owner_vid == "B" and settings.flushes() > 0, "now owned by B, saved")

-- Only data of the account that is logged in may be sent.
settings.values.account = { user_vid = "B" }
expect(AccountData.matches(settings), "B logged in, B's data")
settings.values.account = { user_vid = "C" }
expect(not AccountData.matches(settings), "C logged in, B's data: not sent")
settings.values.account = {}
settings.values.cookies = { wr_vid = "C" }
expect(not AccountData.matches(settings), "C's web login (cookie only): not sent either")
settings.values.cookies = { wr_vid = "B" }
expect(AccountData.matches(settings), "B's web login (cookie only): sent")
settings.values.cookies = {}
expect(AccountData.matches(settings), "no account id known: as before")

-- An install from before owners were kept: whoever is logged in when it starts owns the data.
local legacy = fake_settings({ account = { user_vid = "L" } })
AccountData.adopt(legacy)
expect(legacy.values.data_owner_vid == "L", "adopted by the logged-in account")
expect(AccountData.matches(legacy), "and it may be sent")
local logged_out = fake_settings({ account = {} })
AccountData.adopt(logged_out)
expect(logged_out.values.data_owner_vid == nil, "nobody to adopt it")
expect(AccountData.matches(fake_settings({ account = { user_vid = "X" } })), "no owner known: as before")

-- A login without an account id changes nothing.
expect(AccountData.claim(settings, "", { store = store }) == "unknown", "no id")
expect(settings.values.data_owner_vid == "B", "owner unchanged")

print(("account_data_spec: %d checks"):format(checks))
