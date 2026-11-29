-- Content.fetch_mp_article_html: a short error answer of /web/mp/content (e.g. an expired web
-- login: {"errCode":-2012}) is not the article — the login is renewed and, if the web still
-- fails, the WeChat page (article.sourceUrl) is used.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Content = require("airead.lib.content")
local saved
Content.save_mp_article_html = function(_settings, _book, _article, body)
    saved = body
    return "/tmp/mp-article-fetch-spec.html"
end

local ERROR_BODY = '{"errCode":-2012,"errMsg":"login timeout"}'
local PAGE = '<html><body><div class="rich_media_content" id="js_content"><p>正文第一段</p></div><script>x</script></body></html>'
local function client_for(web_answers)
    local calls = {}
    return {
        calls = calls,
        get_mp_content = function(_self, review_id)
            calls[#calls + 1] = "web:" .. review_id
            local body = table.remove(web_answers, 1) or ERROR_BODY
            return body, { length = #body, content_type = "text/plain" }
        end,
        renew_cookie = function() calls[#calls + 1] = "renew" return true end,
        get_public_text = function(_self, url)
            calls[#calls + 1] = "source:" .. url
            return PAGE, { length = #PAGE }
        end,
    }
end
local settings = { get = function(_self, key, default)
    if key == "cache" then return { download_mp_images = false } end
    return default
end }
local book = { bookId = "MP_WXS_1" }

-- The web answers an error each time: renew, then the WeChat page.
local client = client_for({})
local path = Content.fetch_mp_article_html(client, settings, book,
    { reviewId = "MP_WXS_1_a", title = "t", sourceUrl = "https://mp.weixin.qq.com/s/a" })
local trail = table.concat(client.calls, ",")
expect(path == "/tmp/mp-article-fetch-spec.html" and saved and saved:find("正文第一段", 1, true),
    "the article came from the WeChat page: " .. trail)
expect(trail:find("renew", 1, true) and trail:find("source:https://mp.weixin.qq.com/s/a", 1, true), "renewed, then the page")

-- The web answers the article: no renewal, no WeChat page.
saved = nil
client = client_for({ PAGE })
Content.fetch_mp_article_html(client, settings, book,
    { reviewId = "MP_WXS_1_b", title = "t", sourceUrl = "https://mp.weixin.qq.com/s/b" })
expect(saved and saved:find("正文第一段", 1, true) and #client.calls == 1, "web article used directly")

-- No page to fall back to and the web keeps failing: an error, not a broken file.
client = client_for({})
local ok = pcall(Content.fetch_mp_article_html, client, settings, book, { reviewId = "MP_WXS_1_c", title = "t" })
expect(not ok, "no article: error")

print(("mp_article_fetch_spec: %d checks"):format(checks))
