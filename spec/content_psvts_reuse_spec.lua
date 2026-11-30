-- A chapter download no longer opens the chapter's Web Reader page for every chapter: the
-- reader session (psvts) of an earlier chapter is used again while it is younger than
-- Content.PSVTS_REUSE_SECONDS. Verified on a real account with
-- scripts/verify_download_speed.py: one psvts decoded six chapters in a row and still worked
-- after 241 s; after about 300 s every content part answers "{}". A reused session that fails
-- is opened again once; a fresh one that fails, or a rate limit, is not retried here.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.lib.crypto"] = function() return {} end
package.preload["airead.lib.thoughts"] = function() return {} end
package.preload["airead.lib.reader_state"] = function()
    return {
        extract = function(html) return { psvts = html:match("psvts=(%w+)") } end,
        apply_to_book = function(book) return book end,
    }
end
package.preload["airead.lib.protocol"] = function()
    return {
        reader_url = function(book_id, uid)
            return "https://weread.qq.com/web/reader/" .. tostring(book_id) .. (uid and ("k" .. uid) or "")
        end,
        make_content_params = function(book_id, uid, psvts) return { b = book_id, c = uid, ps = psvts } end,
    }
end

local RateLimit = require("airead.lib.rate_limit")
local Content = require("airead.lib.content")
local clock = 1000
Content.now = function() return clock end
Content.decode_content_shards = function(a, b, c) return table.concat({ a, b, c }, "|") end
Content.cache_annotation_source = function() end

local pages, sent, answers = 0, {}, {}
local function normal(part, params) return part .. ":" .. params.ps, 200 end
local function empty() return "{}", 200 end
local client = {
    get_text = function(_self, _url)
        pages = pages + 1
        return "psvts=P" .. pages
    end,
    json_encode = function(_self, value) return value end,
    json_decode = function(_self, text) return text end,
    request = function(_self, opts)
        local part = opts.url:match("/web/book/chapter/([et]_%d)$")
        sent[#sent + 1] = part .. ":" .. tostring(opts.body.ps)
        return (table.remove(answers, 1) or normal)(part, opts.body)
    end,
}
local settings = { get = function(_self, _key, default) return default end }
local book = { book_id = "B" }
local function fetch(uid) return Content.fetch_chapter_xhtml(client, settings, book, { chapterUid = uid }) end

-- No session yet: the reader page is opened once, and the time it was opened is kept.
expect(fetch(1) == "e_0:P1|e_1:P1|e_3:P1" and pages == 1, "first chapter")
expect(book.psvts == "P1" and book.psvts_at == 1000, "session and its time kept")

-- Within the reuse time: no reader page, the same session.
clock = 1000 + Content.PSVTS_REUSE_SECONDS - 1
expect(fetch(2) == "e_0:P1|e_1:P1|e_3:P1" and pages == 1, "reused")
expect(Content.PSVTS_REUSE_SECONDS <= 240, "inside the verified 241 s")

-- Past it: opened again.
clock = 1000 + Content.PSVTS_REUSE_SECONDS
expect(fetch(3) == "e_0:P2|e_1:P2|e_3:P2" and pages == 2 and book.psvts_at == clock, "renewed when old")

-- A reused session the server no longer accepts ("{}"): opened again and the chapter retried.
clock = clock + 10
sent = {}
answers = { normal, empty }
expect(fetch(4) == "e_0:P3|e_1:P3|e_3:P3" and pages == 3, "retried with a new session")
expect(table.concat(sent, " ") == "e_0:P2 e_1:P2 e_0:P3 e_1:P3 e_3:P3", table.concat(sent, " "))

-- It fails again with the new session: that error comes through, no loop.
clock = clock + 10
answers = { empty, empty }
local ok, err = pcall(fetch, 5)
expect(not ok and tostring(err):find("empty object", 1, true) and pages == 4, tostring(err))

-- A session opened for this very chapter is not opened twice.
book.psvts, book.psvts_at = nil, nil
answers = { empty }
ok = pcall(fetch, 6)
expect(not ok and pages == 5, "a fresh session's failure is not retried")

-- Rate limited: nothing is opened again, the error comes through as it is.
clock = clock + 1
answers = { function() error(RateLimit.ERROR .. ": https://weread.qq.com/web/book/chapter/e_0", 0) end }
ok, err = pcall(fetch, 7)
expect(not ok and RateLimit.is_error(err) and pages == 5, tostring(err))

-- A session "from the future" (the clock was set back) is not trusted.
clock = book.psvts_at - 100
fetch(8)
expect(pages == 6 and book.psvts_at == clock, "renewed after the clock went back")

-- Text-only books (t_0/t_1) reuse the session the same way.
local text_book = { book_id = "T", _content_format = "txt" }
local before = pages
Content.fetch_chapter_xhtml(client, settings, text_book, { chapterUid = 1 })
sent = {}
local xhtml = Content.fetch_chapter_xhtml(client, settings, text_book, { chapterUid = 2 })
expect(pages == before + 1 and sent[1] == "t_0:P" .. pages and xhtml:find("<p>", 1, true), "text books too")

print(("content_psvts_reuse_spec: %d checks"):format(checks))
