-- Cookies from WeRead answers (airead.lib.cookie). An answer can never delete the web login
-- itself (wr_skey / wr_vid / wr_rt): only logging out does, so an unrelated reply with an empty
-- value or an expiry in the past cannot log the plugin out. Other cookies follow the usual
-- rules: an empty value, Max-Age=0 or an expiry in the past removes them, and none of these is
-- ever stored as a value.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Cookie = require("airead.lib.cookie")

local function jar()
    return { wr_skey = "skey-12345678", wr_vid = "1001", wr_rt = "rt-1", wr_name = "reader", wr_avatar = "a.png" }
end

-- New values come through; attributes are not cookies.
local cookies = Cookie.merge_set_cookie(jar(), "wr_skey=XXX-new; Path=/; Domain=.weread.qq.com; HttpOnly")
expect(cookies.wr_skey == "XXX-new" and cookies.Path == nil and cookies.Domain == nil, "a new login value")

-- Several cookies in one header (joined with ", "), with a comma inside an expiry date.
cookies = Cookie.merge_set_cookie(jar(),
    "wr_name=new; Expires=Thu, 01 Jan 2099 00:00:00 GMT; Path=/, wr_vid=2002; Path=/")
expect(cookies.wr_name == "new" and cookies.wr_vid == "2002", "both cookies read")

-- Deleting the web login from an answer: ignored.
for _i, header in ipairs({
    "wr_skey=; Path=/",
    "wr_skey=deleted; Max-Age=0; Path=/",
    "wr_skey=deleted; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/",
    "wr_vid=; Path=/, wr_rt=; Max-Age=0",
}) do
    cookies = Cookie.merge_set_cookie(jar(), header)
    expect(cookies.wr_skey == "skey-12345678" and cookies.wr_vid == "1001" and cookies.wr_rt == "rt-1",
        "the login survives: " .. header)
end

-- Other cookies: deletion directives are honoured, never stored as values.
cookies = Cookie.merge_set_cookie(jar(), "wr_name=; Path=/")
expect(cookies.wr_name == nil, "empty value removes it")
cookies = Cookie.merge_set_cookie(jar(), "wr_name=deleted; Max-Age=0")
expect(cookies.wr_name == nil, "Max-Age=0 removes it")
cookies = Cookie.merge_set_cookie(jar(), "wr_avatar=deleted; expires=Thu, 01-Jan-1970 00:00:01 GMT")
expect(cookies.wr_avatar == nil, "an expiry in 1970 removes it")
cookies = Cookie.merge_set_cookie(jar(), "wr_name=kept; Max-Age=3600")
expect(cookies.wr_name == "kept", "a positive Max-Age is a value")

-- Cookies that are not WeRead's are left out; a list of headers works too.
cookies = Cookie.merge_set_cookie(jar(), { "other=1; Path=/", "ptcz=p1; Path=/" })
expect(cookies.other == nil and cookies.ptcz == "p1", "only WeRead's cookies kept")

print(("cookie_spec: %d checks"):format(checks))
