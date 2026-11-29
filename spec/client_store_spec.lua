package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local requests = {}
package.preload["ltn12"] = function()
    return { source = { string = function(value) return function() return value end end } }
end
package.preload["logger"] = function()
    local noop = function() end
    return { dbg = noop, info = noop, warn = noop, err = noop }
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
            if options.sink then options.sink("payload-" .. #requests) end
            return 1, 200, {}, "HTTP/1.1 200 OK"
        end,
    }
end

local Client = require("airead.lib.client")
local auth_updates = 0
local client = Client:new({
    get = function(_self, _key, default) return default end,
    merge_set_cookie = function() end,
    update_auth = function() auth_updates = auth_updates + 1 end,
})
local decoded, scripted = {}, {}
local encoded = {}
client.json_encode = function(_self, data)
    encoded[#encoded + 1] = data
    return "{}"
end
client.json_decode = function(_self, text)
    decoded[#decoded + 1] = text
    return scripted[text] or { text = text }
end

local categories = client:get_store_categories()
expect(requests[1].url == "https://weread.qq.com/web/categories?synckey=0", "categories url: " .. requests[1].url)
expect(requests[1].method == "GET" and categories.text == "payload-1", "categories not decoded")

client:get_category_books("rising", 0)
expect(requests[2].url == "https://weread.qq.com/web/bookListInCategory/rising?rank=1",
    "ranking first page url: " .. requests[2].url)
client:get_category_books("rising", 20)
expect(requests[3].url == "https://weread.qq.com/web/bookListInCategory/rising?maxIndex=20&rank=1",
    "ranking next page url: " .. requests[3].url)
client:get_category_books("100000", nil)
expect(requests[4].url == "https://weread.qq.com/web/bookListInCategory/100000",
    "category first page url: " .. requests[4].url)
client:get_category_books("1900001", 40)
expect(requests[5].url == "https://weread.qq.com/web/bookListInCategory/1900001?maxIndex=40",
    "category next page url: " .. requests[5].url)
expect(requests[5].headers.Accept:find("application/json", 1, true), "JSON accept header missing")

client:get_web_book_info("3300240559")
expect(requests[6].url == "https://weread.qq.com/web/book/info?bookId=3300240559",
    "web book info url: " .. requests[6].url)
client:get_dict_query("翻页 x")
expect(requests[7].url == "https://weread.qq.com/web/dict/query?word=%E7%BF%BB%E9%A1%B5%20x",
    "dict query url: " .. requests[7].url)
-- Expired web session (-2012): renew the cookies once, then retry the same request.
scripted["payload-8"] = { errCode = -2012, errMsg = "登录超时" }
scripted["payload-9"] = { succ = 1 }
scripted["payload-10"] = { message = { result = { { mean = "ok" } } } }
local retried = client:get_dict_query("词")
expect(requests[9].url == "https://weread.qq.com/web/login/renewal" and requests[9].method == "POST",
    "expired session did not trigger a cookie renewal")
expect(requests[10].url == requests[8].url and retried.message.result[1].mean == "ok" and auth_updates == 1,
    "request was not retried once after renewal")
scripted["payload-11"] = { errCode = -2012 }
scripted["payload-12"] = { succ = 1 }
scripted["payload-13"] = { errCode = -2012 }
local still_expired = client:get_dict_query("词")
expect(#requests == 13 and still_expired.errCode == -2012, "renewal must be attempted only once per call")

-- AI 问书: CGI calls go through /web/ai/proxy as {path, method, params, timeout}.
client:ai_proxy("/ai/chatv2", { query = "q", bookId = "1" })
local body = encoded[#encoded]
expect(requests[14].url == "https://weread.qq.com/web/ai/proxy" and requests[14].method == "POST",
    "AI proxy request: " .. tostring(requests[14].url))
expect(body.path == "/ai/chatv2" and body.method == "POST" and body.params.query == "q" and body.timeout == 5000,
    "AI proxy body shape")
scripted["payload-15"] = { errCode = -2012 }
scripted["payload-16"] = { succ = 1 }
scripted["payload-17"] = { data = { errcode = 0, result = { text = "答" } } }
local answer = client:ai_proxy("/ai/chatv2", { query = "q" })
expect(requests[16].url == "https://weread.qq.com/web/login/renewal" and requests[17].url == requests[15].url,
    "expired session during an AI ask was not renewed and retried")
expect(answer.data.result.text == "答" and encoded[#encoded].path == "/ai/chatv2", "AI retry lost the request")

-- Writes (划线 / 想法 / 点赞 / 评论) are JSON POSTs to the web API, renewing an expired session once.
scripted["payload-18"] = { errCode = -2012 }
scripted["payload-19"] = { succ = 1 }
scripted["payload-20"] = { bookmarkId = "bm-1" }
local written = client:web_write("/web/book/addBookmark", { bookId = "1", range = "1-2" })
expect(requests[18].url == "https://weread.qq.com/web/book/addBookmark" and requests[18].method == "POST",
    "write request: " .. tostring(requests[18].url))
expect(requests[19].url == "https://weread.qq.com/web/login/renewal" and requests[20].url == requests[18].url,
    "write renewed and retried")
expect(written.bookmarkId == "bm-1" and encoded[#encoded].range == "1-2", "write response and body")
local ok_bad = pcall(client.web_write, client, "/web/other", {})
expect(not ok_bad, "only known write paths are allowed")
expect(pcall(client.web_write, client, "/web/book/markStatus", { status = 4 }), "读完 is a known write")
expect(pcall(client.web_write, client, "/mp/shelf/addToShelf", { bookIds = { "1" } }), "加入书架 is a known write")
expect(pcall(client.web_write, client, "/web/review/edit", { reviewId = "r" })
    and pcall(client.web_write, client, "/web/review/delete", { reviewId = "r" }), "thought edit/delete are known writes")

-- 账户 page reads: the balance is a POST of {pf} (GET answers 404), the 会员卡 summary a GET.
local before = #requests
client:get_pay_balance("android_html")
local balance_request = requests[before + 1]
expect(balance_request.url == "https://weread.qq.com/web/pay/balance" and balance_request.method == "POST",
    "balance request: " .. tostring(balance_request.url))
expect(encoded[#encoded].pf == "android_html", "balance body")
client:get_member_card_summary()
expect(requests[before + 2].url == "https://weread.qq.com/web/pay/memberCardSummary?pf=ios"
    and requests[before + 2].method == "GET", "member card request: " .. tostring(requests[before + 2].url))
print(("client_store_spec: %d checks"):format(checks))
