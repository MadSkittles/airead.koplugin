--[[--
Offline reading time over the WeRead e-ink app protocol: one POST /book/batchUploadProgress
reports a book's whole backlog (hour buckets), instead of one web report a minute.

  GET  /config?token=1     {token}: key of the envelope signature
  GET  /feature?synckey=0  {feature: {guest_token}}: absent on the real service, the app's default
  POST /book/batchUploadProgress {books: [book], timestamp (ms), random, signature} -> {succ: 1}

The book is the app's time-only body (BaseBookReadPostBody): no chapter or offset, so the cloud
reading position stays as it is (checked on the real service: reading time +120 s, position
unchanged; scripts/verify_eink_readtime.py).

Third-party code (see NOTICE):
  - sign() is adapted from AnkioTomas/moon, book.koplugin/source/wechat/app.lua, revision
    43b2181da6eb5285b62114da85e1413d2f8464e4 (GPL-3.0), and checked against its reference vector
    (a request captured from the official app; scripts/verify_eink_readtime.py selftest
    --moon-spec). The GPL-3.0 portions keep that licence; the combined work is distributed under
    AGPL-3.0 (GPLv3 and AGPLv3 section 13).
  - The batch body follows 觅阅 MiuRead, miuread.koplugin/miuread/readtime_protocol.lua (AGPL-3.0).
]]

local bit = require("bit")
local Crypto = require("airead.lib.crypto")

local EinkReadtime = {}

-- The app's built-in guest token (a protocol constant, not an account credential).
EinkReadtime.DEFAULT_GUEST_TOKEN = "5ecdcfd7f"
local SALT = "5a6f1"

local REMAP = {
    52, 202, 85, 64, 29, 182, 147, 198, 49, 48, 41, 53, 50, 167, 184, 17,
    194, 181, 22, 250, 139, 177, 36, 164, 16, 144, 4, 233, 8, 248, 59, 138,
    156, 140, 68, 249, 188, 92, 105, 226, 161, 218, 210, 211, 117, 137, 247, 30,
    45, 80, 86, 215, 114, 83, 191, 34, 251, 32, 15, 1, 46, 69, 135, 110,
    102, 72, 242, 224, 205, 254, 103, 169, 67, 244, 148, 81, 206, 165, 74, 238,
    19, 38, 142, 204, 170, 51, 20, 93, 14, 57, 187, 207, 145, 43, 129, 77,
    234, 153, 236, 26, 44, 133, 197, 217, 54, 116, 75, 24, 225, 241, 61, 157,
    65, 159, 180, 23, 13, 214, 76, 190, 220, 175, 151, 40, 119, 240, 98, 255,
    113, 193, 200, 39, 143, 108, 104, 168, 155, 230, 89, 28, 27, 18, 9, 152,
    78, 63, 6, 55, 0, 186, 31, 10, 25, 47, 201, 213, 208, 87, 73, 111,
    253, 37, 228, 97, 12, 66, 203, 150, 100, 95, 219, 173, 96, 35, 141, 154,
    109, 195, 196, 94, 62, 185, 146, 106, 189, 91, 7, 127, 118, 149, 237, 79,
    171, 132, 122, 128, 231, 120, 199, 229, 235, 115, 131, 107, 252, 56, 70, 125,
    71, 101, 179, 82, 99, 58, 5, 209, 239, 163, 166, 222, 158, 60, 2, 174,
    178, 123, 160, 246, 243, 42, 192, 172, 134, 3, 90, 84, 11, 245, 130, 212,
    126, 227, 223, 176, 216, 221, 33, 232, 124, 136, 162, 121, 88, 112, 183, 21,
}

-- Bytewise order (not the locale's).
local function byte_less(a, b)
    for index = 1, math.min(#a, #b) do
        local x, y = a:byte(index), b:byte(index)
        if x ~= y then return x < y end
    end
    return #a < #b
end

-- Rotate right by (xor of all bytes) % 11.
local function rotate(value)
    local checksum = 0
    for index = 1, #value do checksum = bit.bxor(checksum, value:byte(index)) end
    local offset = (checksum % 11) % #value
    if offset == 0 then return value end
    return value:sub(#value - offset + 1) .. value:sub(1, #value - offset)
end

local function remap(text)
    return (tostring(text):gsub(".", function(char) return string.char(REMAP[char:byte() + 1]) end))
end

--- The app's request signature over `parts` (guest token, random, timestamp, payload).
function EinkReadtime.sign(parts)
    local encoded = { SALT }
    for _i, part in ipairs(parts) do encoded[#encoded + 1] = remap(part) end
    table.sort(encoded, byte_less)
    return Crypto.sha256_hex(rotate(Crypto.sha256_hex(rotate(table.concat(encoded)))))
end

function EinkReadtime.guest_token(feature)
    local map = type(feature) == "table" and feature.feature or nil
    local value = type(map) == "table" and map.guest_token or nil
    if type(value) == "string" and value ~= "" then return value end
    return EinkReadtime.DEFAULT_GUEST_TOKEN
end

--- "+08:00" for the local zone at `stamp`, without daylight saving time (the app uses the raw
-- offset).
function EinkReadtime.time_zone(stamp)
    stamp = stamp or os.time()
    local z = os.date("%z", stamp)
    if type(z) ~= "string" or not z:match("^[+-]%d%d%d%d$") then return "+08:00" end
    local minutes = (tonumber(z:sub(2, 3)) * 60 + tonumber(z:sub(4, 5))) * (z:sub(1, 1) == "-" and -1 or 1)
    local fields = os.date("*t", stamp)
    if fields and fields.isdst then
        fields.isdst = false
        local standard = os.time(fields)
        if standard then minutes = minutes - (standard - stamp) / 60 end
    end
    if minutes % 1 ~= 0 or math.abs(minutes) > 24 * 60 then return "+08:00" end
    local absolute = math.abs(minutes)
    return string.format("%s%02d:%02d", minutes < 0 and "-" or "+", math.floor(absolute / 60), absolute % 60)
end

--- The app's hour buckets from ledger entries ({ hour, zone, seconds }): merged per hour and
-- zone, oldest first. nil when empty, nil and "invalid" for a malformed entry.
function EinkReadtime.hours(entries)
    local buckets, list = {}, {}
    for _i, entry in ipairs(entries or {}) do
        local hour, seconds, zone = tonumber(entry.hour), tonumber(entry.seconds), tostring(entry.zone or "")
        if not hour or hour <= 0 or hour % 3600 ~= 0 or not seconds or seconds % 1 ~= 0 or seconds < 0
            or not zone:match("^[+-]%d%d:%d%d$") then
            return nil, "invalid"
        end
        if seconds > 0 then
            local key = string.format("%.0f", hour) .. zone
            local bucket = buckets[key]
            if not bucket then
                bucket = { startOfHour = hour, timeZone = zone, readingTime = 0, ttsTime = 0 }
                buckets[key] = bucket
                list[#list + 1] = bucket
            end
            bucket.readingTime = bucket.readingTime + seconds
            if bucket.readingTime > 3600 then return nil, "invalid" end
        end
    end
    if #list == 0 then return nil end
    table.sort(list, function(a, b)
        if a.startOfHour ~= b.startOfHour then return a.startOfHour < b.startOfHour end
        return a.timeZone < b.timeZone
    end)
    return list
end

--- The app's time-only book body for `hours`, signed.
function EinkReadtime.book_body(credentials, book_id, hours, guest_token, now, random)
    local total = 0
    for _i, hour in ipairs(hours) do total = total + hour.readingTime end
    local zone = EinkReadtime.time_zone(now)
    local body = {
        bookId = tostring(book_id), bookVersion = 0, appId = "", deviceId = credentials.deviceId,
        installId = "", summary = "", progress = 0, currentProgress = 0, autoTime = 0, isLecture = 0,
        isResendReadingInfo = 1, lectureTime = 0, lectureTextTime = 0, novalTime = 0, ttsTime = 0,
        finish = false, risk = 0, readingTime = total, recordCreateTimeZone = zone,
        timestamp = now, random = random, hours = hours,
    }
    local parts = { tostring(credentials.vid), body.deviceId, body.appId, body.bookId, "0", zone, tostring(total), "0" }
    for _i, hour in ipairs(hours) do
        parts[#parts + 1] = string.format("%.0f_%s_%d_%d", hour.startOfHour, hour.timeZone, hour.readingTime, hour.ttsTime)
    end
    body.signature = EinkReadtime.sign({ guest_token, tostring(random), string.format("%.0f", now), table.concat(parts, "_") })
    return body
end

--- The request body of POST /book/batchUploadProgress for one book. envelope (optional):
-- { timestamp = ms, random } of the outer signature.
function EinkReadtime.batch(credentials, book_id, hours, guest_token, config_token, now, random, envelope)
    assert(type(config_token) == "string" and config_token ~= "", "no config token")
    assert(type(hours) == "table" and #hours > 0, "no reading time")
    local book = EinkReadtime.book_body(credentials, book_id, hours, guest_token, now, random)
    envelope = envelope or {}
    local timestamp = envelope.timestamp or now * 1000
    local nonce = envelope.random or random
    return {
        books = { book }, timestamp = timestamp, random = nonce,
        signature = Crypto.sha256_hex(string.format("%.0f", timestamp) .. config_token .. tostring(nonce)),
    }
end

--- Upload `entries` (the book's ledger entries) through an authorized airead.lib.eink_client.
-- Returns the seconds sent when the service confirmed them ({succ: 1}); raises otherwise.
-- request_opts go to every request (e.g. { no_refresh = true } in a background worker).
function EinkReadtime.upload(eink, book_id, entries, now, request_opts)
    local hours, why = EinkReadtime.hours(entries)
    if not hours then error("reading time: " .. tostring(why or "nothing to send"), 0) end
    local config = eink:request("GET", "/config", { token = 1 }, request_opts)
    local token = type(config) == "table" and config.token or nil
    if type(token) ~= "string" or token == "" then error("reading time: no /config token", 0) end
    local guest = EinkReadtime.guest_token(eink:request("GET", "/feature", { synckey = 0 }, request_opts))
    local credentials = eink:credentials()
    if not credentials then error("reading time: e-ink client not authorized", 0) end
    now = now or os.time()
    local body = EinkReadtime.batch(credentials, book_id, hours, guest, token, now, math.random(0, 999),
        { timestamp = now * 1000 + math.random(0, 999), random = math.random(0, 999) })
    local result = eink:request("POST", "/book/batchUploadProgress", body, request_opts)
    if not (type(result) == "table" and (result.succ == true or tonumber(result.succ) == 1)) then
        error("reading time: not confirmed", 0)
    end
    return body.books[1].readingTime
end

return EinkReadtime
