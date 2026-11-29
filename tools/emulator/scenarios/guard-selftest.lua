-- Scenario: reload airead-safety.lua from disk and evaluate the policy (no network).
-- Each case: method, url, body, expect_blocked.
local dev = ...
local Guard = require("airead.lib.safety_guard")
local WeRead = require("airead.lib.protocol")

Guard.load()
-- The first protected book id of the safety file.
local protected = Guard.blocked_ids()[1]
if not protected then
    dev.log("GUARD selftest SKIP: the safety file lists no blocked_book_ids")
    return dev.done()
end
local cases = {
    { "GET", "https://weread.qq.com/web/book/getProgress?bookId=" .. protected, nil, true },
    { "POST", "https://i.weread.qq.com/api/agent/gateway",
        '{"api_name":"/book/info","bookId":"' .. protected .. '"}', true },
    { "GET", WeRead.reader_url(protected), nil, true },
    { "POST", "https://weread.qq.com/web/book/chapter/e_0",
        '{"b":"' .. WeRead.e(protected) .. '","c":"x"}', true },
    { "POST", "https://weread.qq.com/web/book/read", "{}", true },
    { "POST", "https://i.weread.qq.com/api/agent/gateway", '{"api_name":"/shelf/sync"}', false },
    { "GET", "https://weread.qq.com/web/book/getProgress?bookId=1" .. protected, nil, false },
}
local wrong = 0
for i, case in ipairs(cases) do
    local refusal = Guard.check(case[1], case[2], case[3])
    local ok = (refusal ~= nil) == case[4]
    if not ok then wrong = wrong + 1 end
    dev.log("GUARD case", i, ok and "OK" or "WRONG", refusal or "allowed")
end
dev.log("GUARD selftest", wrong == 0 and "PASS" or "FAIL", "ids=" .. table.concat(Guard.blocked_ids(), ","))
dev.done()
