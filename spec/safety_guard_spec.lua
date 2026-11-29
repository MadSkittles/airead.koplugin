package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed")) end
end

local logs = {}
package.preload["logger"] = function()
    local function capture(level, ...)
        local parts = { level }
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
        logs[#logs + 1] = table.concat(parts, " ")
    end
    return {
        dbg = function(...) capture("dbg", ...) end,
        info = function(...) capture("info", ...) end,
        warn = function(...) capture("warn", ...) end,
        err = function(...) capture("err", ...) end,
    }
end

local requests = {}
package.preload["ltn12"] = function()
    return { source = { string = function(value) return function() return value end end } }
end
package.preload["socketutil"] = function()
    return {
        set_timeout = function() end,
        reset_timeout = function() end,
        table_sink = function(target)
            return function(chunk)
                if chunk then target[#target + 1] = chunk end
                return 1
            end
        end,
    }
end
package.preload["socket.http"] = function()
    return {
        request = function(options)
            requests[#requests + 1] = options
            if options.sink then options.sink("{}") end
            return 1, 200, {}, "HTTP/1.1 200 OK"
        end,
    }
end

local WeRead = require("airead.lib.protocol")
local Guard = require("airead.lib.safety_guard")

local BOOK = "3300012345"
local OTHER = "33000123456" -- contains BOOK as a substring but is a different book

-- Inactive guard never interferes.
Guard.configure(nil)
expect(not Guard.is_active(), "guard should start inactive")
expect(Guard.check("POST", "https://weread.qq.com/web/book/read", "{}") == nil,
    "inactive guard refused a request")

-- Read-only policy.
Guard.configure({ readonly = true })
expect(Guard.is_active(), "configured guard is not active")
expect(Guard.check("POST", "https://weread.qq.com/web/book/read", '{"b":"x"}'),
    "progress/reading-time report was not blocked")
expect(Guard.check("POST", "https://weread.qq.com/web/review/add", "{}"),
    "unknown web endpoint was not blocked (default deny)")
expect(Guard.check("POST", "https://weread.qq.com/mp/shelf/addToShelf", '{"bookIds":["' .. OTHER .. '"]}'),
    "加入书架 (a shelf write) was not blocked")
expect(Guard.check("POST", "https://weread.qq.com/web/book/chapter/e_0", '{"b":"abc"}') == nil,
    "chapter content read was blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/book/getProgress?bookId=" .. OTHER) == nil,
    "progress read was blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/book/bookmarklist?bookId=" .. OTHER .. "&syncKey=0") == nil,
    "my highlights and page bookmarks (read) were blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/reader/abcdef") == nil,
    "reader page read was blocked")
expect(Guard.check("POST", "https://weread.qq.com/web/login/renewal", "{}") == nil,
    "cookie renewal was blocked")
expect(Guard.check("GET", "https://weread.qq.com/api/auth/getLoginUid") == nil,
    "QR login was blocked")
expect(Guard.check("GET", "https://weread.qq.com/r/weread-skills") == nil,
    "QR login landing page was blocked")
expect(Guard.check("GET", "https://weread.qq.com/r/other-page"),
    "allowlisted exact path acted as a prefix")
expect(Guard.check("GET", "https://weread.qq.com/web/categories?synckey=0") == nil,
    "store category tree was blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/bookListInCategory/rising?rank=1") == nil,
    "ranking book list was blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/categoryinfo?categoryId=100000&rank=0") == nil,
    "category info was blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/book/info?bookId=3300240559") == nil,
    "web book info was blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/dict/query?word=abc") == nil,
    "dictionary lookup was blocked")
expect(Guard.check("POST", "https://weread.qq.com/web/ai/proxy", '{"path":"/ai/chatv2"}') == nil,
    "AI ask was blocked")
expect(Guard.check("POST", "https://weread.qq.com/web/ai/markShare", "{}"), "AI share (write) was not blocked")
-- 账户 page: the balance (a POST that only reads) and the 会员卡 summary; buying stays blocked.
expect(Guard.check("POST", "https://weread.qq.com/web/pay/balance", '{"pf":"android_html"}') == nil,
    "coin balance was blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/pay/memberCardSummary?pf=ios") == nil,
    "member card summary was blocked")
for _i, path in ipairs({ "/web/pay/buyBook", "/web/pay/buyChapters", "/web/pay/directPayBook",
    "/web/pay/memberprice", "/web/pay/memberCardCouponPacket", "/web/pay/balance/x" }) do
    expect(Guard.check("POST", "https://weread.qq.com" .. path, "{}"), path .. " was not blocked")
end
expect(Guard.check("POST", "https://i.weread.qq.com/api/agent/gateway",
    '{"api_name":"/shelf/sync","skill_version":"1"}') == nil, "shelf read was blocked")
expect(Guard.check("POST", "https://i.weread.qq.com/api/agent/gateway",
    '{"api_name":"\\/store\\/search","keyword":"x"}') == nil, "escaped gateway api name was blocked")
expect(Guard.check("POST", "https://i.weread.qq.com/api/agent/gateway",
    '{"api_name":"/book/addReview"}'), "unknown gateway API was not blocked")
for _i, api in ipairs({ "/book/recommend", "/book/similar", "/book/bestbookmarks", "/review/list/mine",
    "/review/single", "/user/notebooks", "/book/bookmarklist", "/book/chapterinfo" }) do
    expect(Guard.check("POST", "https://i.weread.qq.com/api/agent/gateway",
        '{"api_name":"' .. api .. '"}') == nil, "documented gateway read API was blocked: " .. api)
end
expect(Guard.check("POST", "https://i.weread.qq.com/api/agent/gateway", '{"keyword":"x"}'),
    "gateway request without api_name was not blocked")
expect(Guard.check("GET", "https://res.weread.qq.com/wrepub/image.jpg") == nil,
    "resource image GET was blocked")
expect(Guard.check("POST", "https://example.com/collect", "x=1"),
    "non-GET to a third-party host was not blocked")
expect(Guard.check("GET", "https://api.github.com/repos/MadSkittles/airead.koplugin/releases"),
    "updater host was not blocked")
expect(Guard.check("GET", "not a url"), "unparsable URL was not refused")

-- Blocked books: raw ids as whole tokens, encoded ids anywhere, also when not read-only.
Guard.configure({ readonly = false, blocked_book_ids = { BOOK } })
expect(Guard.check("POST", "https://weread.qq.com/web/book/read", "{}") == nil,
    "readonly=false should allow writes for other books")
expect(Guard.check("GET", "https://weread.qq.com/web/book/getProgress?bookId=" .. BOOK),
    "raw blocked id in query was not blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/book/getProgress?bookId=" .. OTHER) == nil,
    "id containing the blocked id as substring was wrongly blocked")
expect(Guard.check("POST", "https://i.weread.qq.com/api/agent/gateway",
    '{"api_name":"/book/info","bookId":"' .. BOOK .. '"}'), "gateway body book id was not blocked")
expect(Guard.check("GET", WeRead.reader_url(BOOK, 12)), "encoded id in reader URL was not blocked")
local params = WeRead.make_content_params(BOOK, 12, "psvts", { ct = 1700000000 })
local form = ('{"b":"%s","c":"%s"}'):format(params.b, params.c)
expect(Guard.check("POST", "https://weread.qq.com/web/book/chapter/e_0", form),
    "encoded id in content params was not blocked")
expect(Guard.is_book_blocked(BOOK) and not Guard.is_book_blocked(OTHER), "is_book_blocked mismatch")

-- Progress writes the user approved for specific books (allow_progress_book_ids in the dev
-- file): /web/book/read for those books only and only without reading time (the reader's
-- "enter" report has no rt, a progress upload sends rt = 0); blocked books always win.
local APPROVED = "3300099999"
local READ_URL = "https://weread.qq.com/web/book/read"
Guard.configure({ readonly = true, blocked_book_ids = { BOOK }, allow_progress_book_ids = { APPROVED, BOOK } })
local function read_body(book, rt)
    return ('{"appId":"wb1","b":"%s","c":"%s","ci":3,"co":1203,"sm":"文字","pr":4%s}'):format(
        WeRead.e(book), WeRead.e(3), rt and (',"rt":' .. rt) or "")
end
expect(Guard.check("POST", READ_URL, read_body(APPROVED)) == nil, "approved book: enter report allowed")
expect(Guard.check("POST", READ_URL, read_body(APPROVED, 0)) == nil, "approved book: progress upload allowed")
expect(Guard.check("POST", READ_URL, read_body(APPROVED, 30)), "approved book: reading time still blocked")
expect(Guard.check("POST", READ_URL, read_body(OTHER, 0)), "other books: progress still blocked")
expect(Guard.check("POST", READ_URL, read_body(BOOK, 0)), "a blocked book is never allowed")
expect(Guard.check("POST", READ_URL, '{"c":"x","co":1,"rt":0}'), "no book: blocked")
expect(Guard.check("GET", READ_URL .. "?b=" .. WeRead.e(APPROVED)), "only POST bodies count")
expect(Guard.check("POST", "https://weread.qq.com/web/review/add", '{"bookId":"' .. APPROVED .. '"}'),
    "other writes for the approved book still blocked")
expect(Guard.check("POST", "https://i.weread.qq.com/api/agent/gateway",
    '{"api_name":"/book/addReview","bookId":"' .. APPROVED .. '"}'), "gateway writes still blocked")
Guard.configure({ readonly = true })
expect(Guard.check("POST", READ_URL, read_body(APPROVED, 0)), "without approval: blocked")
-- Reading time needs its own approval (allow_reading_time_book_ids).
Guard.configure({ readonly = true, blocked_book_ids = { BOOK },
    allow_progress_book_ids = { APPROVED }, allow_reading_time_book_ids = { APPROVED, BOOK } })
expect(Guard.check("POST", READ_URL, read_body(APPROVED, 30)) == nil, "approved book: reading time allowed")
expect(Guard.check("POST", READ_URL, read_body(OTHER, 30)), "other books: reading time blocked")
expect(Guard.check("POST", READ_URL, read_body(BOOK, 30)), "blocked book: reading time never allowed")

-- Note and interaction writes the owner approved for one book (allow_write_book_ids): requests
-- that name the book; likes, comments and deletions only for thoughts approved at runtime (the
-- ones a test wrote on that book). 读完 and every other write stay blocked.
Guard.configure({ readonly = true, blocked_book_ids = { BOOK }, allow_write_book_ids = { APPROVED, BOOK } })
local function web(path) return "https://weread.qq.com" .. path end
expect(Guard.check("POST", web("/web/book/addBookmark"), '{"bookId":"' .. APPROVED .. '","range":"1-9"}') == nil,
    "highlight on the approved book")
expect(Guard.check("POST", web("/web/book/removeBookmark"), '{"bookmarkId":"' .. APPROVED .. '_3_1-9"}') == nil,
    "highlight id carries the book")
expect(Guard.check("POST", web("/web/review/add"), '{"bookId":"' .. APPROVED .. '","content":"x"}') == nil, "thought")
expect(Guard.check("POST", web("/web/review/edit"), '{"reviewId":"r1","bookId":"' .. APPROVED .. '"}') == nil, "edit")
expect(Guard.check("POST", web("/mp/shelf/addToShelf"), '{"bookIds":["' .. APPROVED .. '"]}') == nil, "shelf")
expect(Guard.check("POST", web("/web/book/addBookmark"), '{"bookId":"' .. OTHER .. '"}'), "other book blocked")
expect(Guard.check("POST", web("/web/book/removeBookmark"), '{"bookmarkId":"' .. OTHER .. '_3_1-9"}'),
    "other book's highlight blocked")
expect(Guard.check("POST", web("/web/book/addBookmark"), '{"bookId":"' .. BOOK .. '"}'), "blocked book never allowed")
expect(Guard.check("POST", web("/web/book/markStatus"), '{"bookId":"' .. APPROVED .. '","status":4}'), "读完 blocked")
expect(Guard.check("POST", web("/web/review/like"), '{"reviewId":"r1"}'), "unapproved thought: like blocked")
expect(Guard.approve_review("r1") == true, "a thought written on the approved book")
expect(Guard.check("POST", web("/web/review/like"), '{"reviewId":"r1","isUnlike":false}') == nil, "like approved thought")
expect(Guard.check("POST", web("/web/review/comment"), '{"reviewId":"r1","content":"x"}') == nil, "comment")
expect(Guard.check("POST", web("/web/review/delete"), '{"reviewId":"r1"}') == nil, "delete")
expect(Guard.check("POST", web("/web/review/like"), '{"reviewId":"r2"}'), "other thoughts stay blocked")
Guard.configure({ readonly = true })
expect(Guard.approve_review("r1") == false and Guard.check("POST", web("/web/review/like"), '{"reviewId":"r1"}'),
    "no runtime approvals without an approved book")

-- 墨水屏客户端授权 (e-ink app protocol): the login steps and reading the weekly rewards are
-- allowed; claiming a reward needs allow_reward_claims; other e-ink writes stay blocked.
local eink = function(path) return "https://i.weread.qq.com" .. path end
Guard.configure({ readonly = true })
expect(Guard.check("GET", eink("/wxticket?nonceStr=weread")) == nil, "e-ink QR ticket was blocked")
expect(Guard.check("GET", "https://open.weixin.qq.com/connect/sdk/qrconnect?appid=x") == nil
    and Guard.check("GET", "https://long.open.weixin.qq.com/connect/l/qrconnect?f=json&uuid=u") == nil,
    "WeChat QR steps were blocked")
expect(Guard.check("POST", eink("/login"), '{"code":"c","deviceId":"eink1"}') == nil, "e-ink login was blocked")
local read_rewards = '{"awardLevelId":0,"awardChoiceType":0,"isExchangeAward":0,"pf":"weread_wx"}'
local claim_reward = '{"awardLevelId":3,"awardChoiceType":1,"isExchangeAward":1,"pf":"weread_wx"}'
expect(Guard.check("POST", eink("/weekly/exchange"), read_rewards) == nil, "reading the rewards was blocked")
expect(Guard.check("POST", eink("/weekly/exchange"), claim_reward), "claiming without approval was not blocked")
expect(Guard.check("POST", eink("/weekly/exchange"), '{"isExchangeAward":"0"}')
    and Guard.check("POST", eink("/weekly/exchange"), "{}"), "unclear reward bodies count as claims")
for _i, path in ipairs({ "/shelf/delete", "/book/secret", "/book/read", "/exchange", "/pay/buyBook" }) do
    expect(Guard.check("POST", eink(path), "{}"), "e-ink " .. path .. " was not blocked")
end
Guard.configure({ readonly = true, allow_reward_claims = true })
expect(Guard.check("POST", eink("/weekly/exchange"), claim_reward) == nil, "approved claim was blocked")
expect(Guard.check("POST", eink("/shelf/delete"), "{}"), "the claim approval opened another write")

-- 移出书架 (e-ink POST /shelf/delete): only books the owner approved for removal, all of them.
Guard.configure({ readonly = true })
expect(Guard.check("POST", eink("/shelf/delete"), '{"bookIds":["' .. APPROVED .. '"]}'),
    "removal without approval was not blocked")
Guard.configure({ readonly = true, blocked_book_ids = { BOOK }, allow_shelf_remove_book_ids = { APPROVED } })
expect(Guard.check("POST", eink("/shelf/delete"), '{"bookIds":["' .. APPROVED .. '"]}') == nil,
    "approved removal was blocked")
expect(Guard.check("POST", eink("/shelf/delete"), '{"bookIds":["' .. APPROVED .. '","' .. OTHER .. '"]}'),
    "a removal including an unapproved book was not blocked")
expect(Guard.check("POST", eink("/shelf/delete"), '{"bookIds":[]}') and Guard.check("POST", eink("/shelf/delete"), "{}"),
    "a removal naming no book was not blocked")
expect(Guard.check("POST", eink("/shelf/delete"), '{"bookIds":["' .. APPROVED .. '"],"albumIds":["1"]}'),
    "albums and groups are not part of the approval")

-- 微信文章 (e-ink reads, GET only): /config, /mp/list, /review/single; and the article page.
Guard.configure({ readonly = true, blocked_book_ids = { BOOK } })
expect(Guard.check("GET", eink("/config?synckey=0")) == nil, "e-ink /config read was blocked")
expect(Guard.check("GET", eink("/mp/list?count=50&listType=0&showWx=1&synckey=0")) == nil, "article list was blocked")
expect(Guard.check("GET", eink("/review/single?reviewId=MP_WXS_1_a")) == nil, "article lookup was blocked")
expect(Guard.check("GET", eink("/mp/chapters?bookId=MP_WXS_1&count=20&offset=0&synckey=0")) == nil,
    "a public account's article list was blocked")
expect(Guard.check("POST", eink("/mp/chapters"), "{}"), "e-ink POST /mp/chapters was not blocked")
expect(Guard.check("GET", "https://mp.weixin.qq.com/s?__biz=x&mid=1") == nil, "the article page was blocked")
for _i, path in ipairs({ "/config", "/mp/list", "/review/single" }) do
    expect(Guard.check("POST", eink(path), "{}"), "e-ink POST " .. path .. " was not blocked")
end
expect(Guard.check("GET", "https://weread.qq.com/mp/list?listType=0"), "the e-ink reads opened the web host")

-- Offline reading time over e-ink: GET /feature reads; POST /book/batchUploadProgress only for
-- books approved for reading time, time only (no chapter position).
expect(Guard.check("GET", eink("/feature?synckey=0")) == nil and Guard.check("GET", eink("/config?token=1")) == nil,
    "signing parameters were blocked")
local function upload(id, extra)
    return '{"books":[{"bookId":"' .. id .. '","readingTime":60,"hours":[{"startOfHour":1795000000}]'
        .. (extra or "") .. '}],"timestamp":1,"random":2,"signature":"s"}'
end
expect(Guard.check("POST", eink("/book/batchUploadProgress"), upload(APPROVED)), "upload without approval")
Guard.configure({ readonly = true, blocked_book_ids = { BOOK }, allow_reading_time_book_ids = { APPROVED } })
expect(Guard.check("POST", eink("/book/batchUploadProgress"), upload(APPROVED)) == nil, "approved upload was blocked")
expect(Guard.check("POST", eink("/book/batchUploadProgress"), upload(OTHER)), "an unapproved book's upload")
expect(Guard.check("POST", eink("/book/batchUploadProgress"),
    '{"books":[{"bookId":"' .. APPROVED .. '"},{"bookId":"' .. OTHER .. '"}]}'), "a batch with an unapproved book")
expect(Guard.check("POST", eink("/book/batchUploadProgress"), upload(APPROVED, ',"chapterUid":3,"chapterOffset":9')),
    "a position in the upload (reading-time approval only)")
expect(Guard.check("POST", eink("/book/batchUploadProgress"), '{"books":[]}'), "an upload naming no book")
expect(Guard.check("POST", eink("/book/read"), upload(APPROVED)), "the e-ink /book/read stays blocked")
expect(Guard.check("GET", eink("/mp/list?bookId=" .. BOOK)), "an e-ink read naming a blocked book was allowed")

-- Learning ids from titles (shelf entries and search bookInfo entries).
Guard.configure({ readonly = true, blocked_titles = { "受保护的书" } })
local learned = Guard.observe_books({
    { bookId = "555", title = "受保护的书（全集）" },
    { bookId = "666", title = "剑来" },
    { bookInfo = { bookId = "777", title = "受保护的书2" } },
})
expect(learned == 2, "expected to learn 2 blocked ids, got " .. tostring(learned))
expect(Guard.observe_books({ { bookId = "555", title = "受保护的书（全集）" } }) == 0,
    "re-observing a known id counted again")
expect(Guard.check("GET", "https://weread.qq.com/web/book/getProgress?bookId=555"),
    "learned shelf id was not blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/book/getProgress?bookId=777"),
    "learned search id was not blocked")
expect(Guard.check("GET", "https://weread.qq.com/web/book/getProgress?bookId=666") == nil,
    "unrelated book was blocked")
expect(table.concat(Guard.blocked_ids(), ",") == "555,777", "blocked_ids did not list learned ids")

-- Loading from files: missing file = inactive, broken file = fail closed.
local tmp = os.tmpname()
local function write(path, text)
    local f = assert(io.open(path, "wb")); f:write(text); f:close()
end
write(tmp, 'return { readonly = true, blocked_book_ids = { "42" } }')
expect(Guard.load(tmp) and Guard.is_book_blocked("42"), "safety file was not loaded")
expect(Guard.load(tmp .. ".missing") == false and not Guard.is_active(),
    "missing safety file should deactivate the guard")
write(tmp, "return { this is not lua")
Guard.load(tmp)
expect(Guard.is_active(), "broken safety file should keep the guard active")
expect(Guard.check("GET", "https://weread.qq.com/web/book/getProgress?bookId=1"),
    "broken safety file did not block WeRead reads (fail closed)")
expect(Guard.check("GET", "https://res.weread.qq.com/a.png"), "broken file did not block weread CDN")
expect(Guard.check("GET", "https://example.com/a.png") == nil, "broken file blocked a third-party GET")
os.remove(tmp)

-- Client integration: a refused request never reaches the network; mock mode bypasses the guard.
local Client = require("airead.lib.client")
local settings = { get = function(_self, _key, default) return default end, merge_set_cookie = function() end }
local client = Client:new(settings)
Guard.configure({ readonly = true })
local ok, err = pcall(client.request, client, { url = "https://weread.qq.com/web/book/read", body = "{}" })
expect(not ok and tostring(err):find("SAFETY GUARD", 1, true), "client did not raise a guard error")
expect(#requests == 0, "blocked request reached socket.http")
local _allowed_text, code = client:request({ url = "https://weread.qq.com/web/book/getProgress?bookId=1" })
expect(code == 200 and #requests == 1, "allowed request did not reach socket.http")
settings.mock_endpoint = "http://127.0.0.1:8765"
local _text, mock_code = client:request({ url = "https://weread.qq.com/web/book/read", body = "{}" })
expect(mock_code == 200 and #requests == 2, "mock-mode request was blocked by the guard")
expect(requests[2].url:find("127.0.0.1:8765/__proxy", 1, true), "mock request was not redirected")
Guard.configure(nil)

print(("safety_guard_spec: %d checks"):format(checks))
