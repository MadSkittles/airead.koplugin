-- Offline reading time over the e-ink protocol (POST /book/batchUploadProgress): the app's
-- signature, hour buckets and the time-only batch body.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Crypto = require("airead.lib.crypto")
local Readtime = require("airead.lib.eink_readtime")

-- A synthetic vector. The signature code was checked against the reference vector of
-- AnkioTomas/moon (tests/source/wechat/app_spec.lua, a request captured from the official app;
-- not copied here because it holds a real account id: `scripts/verify_eink_readtime.py selftest
-- --moon-spec <app_spec.lua>`) and accepted by the real service; this vector keeps it unchanged.
local payload = table.concat({
    "900000", "eink3346912250000000000000000000", "", "3300000001", "0", "+08:00", "150", "0",
}, "_") .. "_1795000800_+08:00_150_0"
expect(Readtime.sign({ "5ecdcfd7f", "321", "1795003600", payload })
    == "c0383972816cbcc1a1fcb586a2a48e411cfe3de16c12db9f06e3ee01843f8b5a", "app signature")

-- /feature carries no guest token on the real service: the app's default is used.
expect(Readtime.guest_token({ feature = { other = 1 } }) == "5ecdcfd7f", "default guest token")
expect(Readtime.guest_token({ feature = { guest_token = "abc" } }) == "abc", "service guest token")
expect(Readtime.guest_token(nil) == "5ecdcfd7f", "no feature response")

-- Hour buckets from the ledger's entries: merged per hour and zone, oldest first, at most an
-- hour each.
local hours = Readtime.hours({
    { hour = 7200, zone = "+08:00", seconds = 30 },
    { hour = 3600, zone = "+08:00", seconds = 100 },
    { hour = 7200, zone = "+08:00", seconds = 20 },
})
expect(#hours == 2 and hours[1].startOfHour == 3600 and hours[1].readingTime == 100
    and hours[2].startOfHour == 7200 and hours[2].readingTime == 50 and hours[2].ttsTime == 0
    and hours[2].timeZone == "+08:00", "merged buckets")
local bad, why = Readtime.hours({ { hour = 3600, zone = "+08:00", seconds = 3601 } })
expect(bad == nil and why == "invalid", "more than an hour in an hour")
bad, why = Readtime.hours({ { hour = 3601, zone = "+08:00", seconds = 10 } })
expect(bad == nil and why == "invalid", "not an hour start")
bad, why = Readtime.hours({ { hour = 3600, zone = "8", seconds = 10 } })
expect(bad == nil and why == "invalid", "zone format")
expect(Readtime.hours({}) == nil, "nothing to send")

-- The batch: the app's time-only body (no chapter or offset, so the position stays), the
-- book signed like the app, the envelope signed with the /config token.
local credentials = { vid = "900000", deviceId = "eink3346912250000000000000000000", accessToken = "t" }
local now = 1795003600
local body = Readtime.batch(credentials, "3300000001", hours, "5ecdcfd7f", "cfg-token", now, 123,
    { timestamp = now * 1000 + 45, random = 678 })
local book = body.books[1]
expect(#body.books == 1 and book.bookId == "3300000001" and book.readingTime == 150 and book.hours == hours,
    "book with its hours")
expect(book.chapterUid == nil and book.chapterOffset == nil and book.chapterIdx == nil
    and book.progress == 0 and book.isResendReadingInfo == 1 and book.finish == false, "time only")
expect(book.timestamp == now and book.random == 123 and book.deviceId == credentials.deviceId and book.appId == ""
    and book.recordCreateTimeZone:match("^[+-]%d%d:%d%d$"), "book fields")
local parts = { "900000", credentials.deviceId, "", "3300000001", "0", book.recordCreateTimeZone, "150", "0",
    "3600_+08:00_100_0", "7200_+08:00_50_0" }
expect(book.signature == Readtime.sign({ "5ecdcfd7f", "123", tostring(now), table.concat(parts, "_") }),
    "book signature over the app's payload")
expect(body.timestamp == now * 1000 + 45 and body.random == 678
    and body.signature == Crypto.sha256_hex(string.format("%.0f", now * 1000 + 45) .. "cfg-token" .. "678"),
    "envelope signature")
expect(not pcall(Readtime.batch, credentials, "3300000001", hours, "5ecdcfd7f", "", now, 1), "no config token")

-- upload(): /config token, /feature, then the batch; confirmed by {succ: 1}. The request options
-- (no renewal in a worker) reach every request.
local calls = {}
local function fake_eink(final)
    return {
        credentials = function() return credentials end,
        request = function(_self, method, path, params, opts)
            calls[#calls + 1] = { method = method, path = path, params = params, opts = opts }
            if path == "/config" then return { token = "cfg-token", timestamp = 1 } end
            if path == "/feature" then return { feature = {} } end
            return final
        end,
    }
end
local entries = { { hour = 1795000000 - 400, zone = "+08:00", seconds = 90 } }
local sent = Readtime.upload(fake_eink({ succ = 1 }), "3300000001", entries, 1795000000, { no_refresh = true })
expect(sent == 90 and #calls == 3 and calls[1].path == "/config" and calls[1].params.token == 1
    and calls[2].path == "/feature" and calls[3].method == "POST" and calls[3].path == "/book/batchUploadProgress",
    "the three requests")
expect(calls[3].opts.no_refresh and calls[1].opts.no_refresh, "request options passed on")
local upload_body = calls[3].params
expect(upload_body.books[1].hours[1].readingTime == 90 and upload_body.books[1].bookId == "3300000001", "batch sent")
expect(not pcall(Readtime.upload, fake_eink({ errCode = -1 }), "3300000001", entries, 1795000000),
    "an unconfirmed upload raises")
expect(not pcall(Readtime.upload, fake_eink({ succ = 1 }), "3300000001", {}, 1795000000), "nothing to send")

-- Time zones look like +08:00 (DST is not added, like the app).
expect(Readtime.time_zone(now):match("^[+-]%d%d:%d%d$"), "zone format")

print("eink_readtime_spec: " .. checks .. " checks")
