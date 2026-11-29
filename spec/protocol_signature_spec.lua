-- Signature encoding of airead/lib/protocol.lua.
-- Run from the repo root with:
--   luajit spec/protocol_signature_spec.lua
package.path = "./?.lua;" .. package.path
local WeRead = require("airead.lib.protocol")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- The `s` signature is computed over the sorted query the browser builds with
-- encodeURIComponent, which leaves ! ' ( ) * unescaped. Verified on the real account
-- (scripts/verify_read_signature.py): a report whose summary held "(" was ignored with the
-- RFC 3986 escaping and accepted with the browser's.
expect(WeRead.sorted_query({ sm = "(a)!'*~-_." }) == "sm=(a)!'*~-_.", "browser leaves !'()* unescaped")
expect(WeRead.sorted_query({ sm = "a b&c=d/中" }) == "sm=a%20b%26c%3Dd%2F%E4%B8%AD", "everything else is escaped")
expect(WeRead.sorted_query({ b = "x", a = 1, s = "ignored", c = true }) == "a=1&b=x&c=true", "sorted, without s")

-- URLs keep the RFC 3986 escaping.
expect(WeRead.urlencode("(a)!") == "%28a%29%21", "urlencode unchanged")

-- A read report signs the browser's query.
local payload = WeRead.make_read_payload{
    book_id = "900001", chapter_uid = 5, chapter_idx = 5, chapter_offset = 1200, progress = 12,
    summary = "雨停了，他划着一只(木舢板)船出去", elapsed_seconds = 0, psvts = "ps", pclts = "pc",
    token = "token", now = 1700000000,
}
expect(payload.s == WeRead.sign(WeRead.sorted_query(payload)), "payload signed over its sorted query")
expect(WeRead.sorted_query(payload):find("sm=%E9%9B%A8%E5%81%9C%E4%BA%86%EF%BC%8C", 1, true)
    and WeRead.sorted_query(payload):find("(%E6%9C%A8%E8%88%A2%E6%9D%BF)", 1, true), "brackets stay literal")
print(("protocol_signature_spec: %d checks"):format(checks))
