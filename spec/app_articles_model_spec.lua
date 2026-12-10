-- 微信文章 (e-ink protocol): the 文章收藏 / 微信浮窗文章 lists (/mp/list) and opening one article
-- (/review/single -> mpInfo.doc_url).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Articles = require("airead.lib.app.articles_model")

-- /config accountsets.mpBookGranted decides showWx; anything else can't be decided.
expect(Articles.show_wx({ accountsets = { mpBookGranted = true } }) == 1, "granted")
expect(Articles.show_wx({ accountsets = { mpBookGranted = 0 } }) == 0, "not granted")
expect(Articles.show_wx({ accountsets = {} }) == nil and Articles.show_wx(nil) == nil, "unknown")

-- 文章收藏: no count. With a count the service answers an empty list (any listType, checked
-- 2026-12-01); without one, the whole list at once.
local first = Articles.list_query(Articles.FAVORITES, nil, 1)
expect(first.count == nil and first.listType == 0 and first.showWx == 1 and first.synckey == 0 and first.maxIdx == nil,
    "文章收藏: the whole list, no count")
-- 微信浮窗文章 keeps the paged query: without a count the service ignores listType and answers
-- the 文章收藏 again. First page: synckey 0; later pages: maxIdx = the smallest idx seen so far.
local floating_first = Articles.list_query(Articles.FLOATING, nil, 1)
expect(floating_first.count == 50 and floating_first.listType == 1 and floating_first.synckey == 0, "浮窗 first page")
local next_page = Articles.list_query(Articles.FLOATING, 1200, 0)
expect(next_page.listType == 1 and next_page.maxIdx == 1200 and next_page.synckey == nil and next_page.count == 50,
    "next page query")

local function item(id, idx, extra)
    local row = { reviewId = id, idx = idx, title = "标题 " .. id, account = "账号 " .. id, key = "k" .. id }
    for k, v in pairs(extra or {}) do row[k] = v end
    return row
end

-- The real (empty) response: { lists = {}, synckey = n }.
local empty = Articles.merge(nil, { lists = {}, synckey = 7 }, Articles.FAVORITES)
expect(empty and #empty.rows == 0 and empty.more == false and empty.cursor == nil, "empty list")

-- The whole 文章收藏 (the real shape, 2026-12-01): no idx, oldest saved first, no paging fields.
local saved = {}
for n = 1, 60 do
    saved[n] = { reviewId = "MP_WXS_1_" .. n, bookId = "MP_WXS_1", account = "账号", mpavatar = "", title = "文章 " .. n,
        url = "http://mp.weixin.qq.com/s/" .. n, thumbUrl = "", type = 0, fromWechat = 1, updateTime = 1500000000 + n,
        key = "key" .. n }
end
local whole = Articles.merge(nil, { lists = saved, removed = {}, removedKeys = {}, synckey = 9 }, Articles.FAVORITES)
expect(whole and #whole.rows == 60, "all saved articles")
expect(whole.rows[1].review_id == "MP_WXS_1_60" and whole.rows[60].review_id == "MP_WXS_1_1",
    "newest saved first: " .. tostring(whole.rows[1].review_id))
expect(whole.rows[1].title == "文章 60" and whole.rows[1].account == "账号" and whole.rows[1].key == "key60", "row fields")
expect(whole.more == false and whole.cursor == nil, "nothing more to load")

-- Rows newest first (largest idx), the cursor is the smallest idx, continueFlag says more.
local state = Articles.merge(nil, { lists = { item("a", 30), item("b", 50), item("c", 40) }, continueFlag = 1 },
    Articles.FAVORITES)
expect(#state.rows == 3 and state.rows[1].review_id == "b" and state.rows[3].review_id == "a", "sorted by idx")
expect(state.rows[1].title == "标题 b" and state.rows[1].account == "账号 b" and state.rows[1].key == "kb", "row fields")
expect(state.cursor == 30 and state.more == true, "cursor and more")

-- Next page: appended, duplicates updated in place, removedKeys dropped.
local more = Articles.merge(state, { lists = { item("d", 20), item("c", 40, { title = "新标题" }) },
    removedKeys = { "ka" }, continueFlag = 0 }, Articles.FAVORITES)
expect(#more.rows == 3, "a removed, d added, c not duplicated")
expect(more.rows[1].review_id == "b" and more.rows[2].title == "新标题" and more.rows[3].review_id == "d", "merged order")
expect(more.cursor == 20 and more.more == false, "no more pages")

-- Without continueFlag a full page (50 items) means there may be more.
local full = {}
for index = 1, 50 do full[index] = item("f" .. index, 100 + index) end
local guessed = Articles.merge(nil, { data = full }, Articles.FLOATING)
expect(guessed.more == true and guessed.cursor == 101 and #guessed.rows == 50, "full page without continueFlag")
-- A cursor that does not move down stops paging (no endless loop).
local stuck = Articles.merge(guessed, { data = { item("f1", 101) }, continueFlag = 1 }, Articles.FLOATING)
expect(stuck.more == false, "cursor did not move")

-- What a list response held, for the diagnostics log: how many articles, and its field names
-- (names only, letters first; never more than 64 characters).
local shape = Articles.shape({ lists = { {}, {} }, synckey = 3, removed = {}, removedKeys = {} })
expect(shape.count == 2 and shape.fields == "lists.removed.removedKeys.synckey", tostring(shape.fields))
shape = Articles.shape({ ["odd key"] = 1, data = { {} }, updated = { {} } })
expect(shape.count == 2 and shape.fields == "data.updated", "odd names left out: " .. tostring(shape.fields))
local wide = {}
for index = 1, 20 do wide["field" .. string.format("%02d", index)] = true end
shape = Articles.shape(wide)
expect(#shape.fields <= 64 and shape.fields:sub(1, 16) == "field01.field02." and not shape.fields:find("%.$"),
    "whole names, at most 64 characters: " .. shape.fields)
expect(Articles.shape(nil).count == 0 and Articles.shape(nil).fields == "none", "no response")

-- Malformed responses are errors, not empty lists.
local bad, err = Articles.merge(nil, { synckey = 1 }, Articles.FAVORITES)
expect(bad == nil and err == "invalid", "no list field")
bad, err = Articles.merge(nil, { lists = { { idx = 3 } } }, Articles.FAVORITES)
expect(bad == nil and err == "invalid", "item without reviewId")
bad, err = Articles.merge(nil, { lists = {}, listType = 1 }, Articles.FAVORITES)
expect(bad == nil and err == "other_list", "the service answered with the other list")

-- /review/single: a type-16 review with mpInfo.doc_url on mp.weixin.qq.com (real shape).
local function single(info, overrides)
    local review = { reviewId = "r1", type = 16, mpInfo = info }
    for k, v in pairs(overrides or {}) do review[k] = v end
    return { reviewId = "r1", review = review, synckey = 1 }
end
local source = Articles.source(single({ doc_url = "http://mp.weixin.qq.com/s?__biz=x&mid=1", payType = 0, inner = 0,
    title = "文章", mp_name = "账号" }), "r1")
expect(source and source.url == "https://mp.weixin.qq.com/s?__biz=x&mid=1" and source.title == "文章"
    and source.account == "账号", "http doc_url upgraded to https")
expect(Articles.source(single({ doc_url = "//mp.weixin.qq.com/s/abc" }), "r1").url == "https://mp.weixin.qq.com/s/abc",
    "protocol-relative doc_url, payType missing = free")
local function reason(response, id)
    local value, why = Articles.source(response, id or "r1")
    expect(value == nil, "expected a refusal")
    return why
end
expect(reason(single({ doc_url = "https://mp.weixin.qq.com/s/a" }), "other") == "mismatch", "another article")
expect(reason(single({ doc_url = "https://mp.weixin.qq.com/s/a" }, { type = 1 })) == "unsupported", "not an article")
expect(reason(single({ doc_url = "https://mp.weixin.qq.com/s/a", inner = 1 })) == "unsupported", "inner article")
expect(reason(single({ doc_url = "https://mp.weixin.qq.com/s/a", isSoldOut = true })) == "sold_out", "sold out")
expect(reason(single({ doc_url = "https://mp.weixin.qq.com/s/a", payType = 2 })) == "paid", "paid article")
expect(reason(single({ doc_url = "https://example.com/s/a" })) == "incomplete", "not a WeChat article page")
expect(reason(single({ payType = 0 })) == "incomplete", "no doc_url")
expect(reason({ errCode = -2012 }) == "mismatch" or reason({ errCode = -2012 }) == "incomplete", "error response")

-- 公众号: one account's articles (GET /mp/chapters). Like the official clients: the first page
-- with synckey and no offset, later pages with offset and no synckey.
local q = Articles.account_query("MP_WXS_1", 0, 10)
expect(q.bookId == "MP_WXS_1" and q.count == 10 and q.synckey == 0 and q.offset == nil, "first page query")
q = Articles.account_query("MP_WXS_1", 20, 10)
expect(q.offset == 20 and q.synckey == nil and q.count == 10, "next page query")

-- 订阅的公众号: the accounts the user follows, from the subscribed feed (GET /mp/list listType 2:
-- { lists = { { bookId, account, mpavatar, idx (1, 2, …), reviewId, title, url } }, hasMore }),
-- paged with maxIdx = the last idx; accounts in the order they first appear.
local feed_q = Articles.feed_query(nil, 1)
expect(feed_q.listType == 2 and feed_q.showWx == 1 and feed_q.synckey == 0 and feed_q.maxIdx == nil, "feed first page")
expect(Articles.feed_query(20, 1).maxIdx == 20 and Articles.feed_query(20, 1).synckey == nil, "feed next page")
local function feed_item(idx, id, name)
    return { idx = idx, bookId = id, account = name, mpavatar = "https://wx.qlogo.cn/" .. id, reviewId = id .. "_" .. idx,
        title = "t" .. idx, url = "http://mp.weixin.qq.com/s/" .. idx, updateTime = 1795000000 }
end
local subs = Articles.merge_feed_accounts(nil, { lists = { feed_item(1, "MP_WXS_1", "甲"), feed_item(2, "MP_WXS_2", "乙"),
    feed_item(3, "MP_WXS_1", "甲") }, hasMore = 1 })
expect(subs and #subs.accounts == 2 and subs.accounts[1].bookId == "MP_WXS_1" and subs.accounts[1].title == "甲"
    and subs.accounts[1].cover == "https://wx.qlogo.cn/MP_WXS_1" and subs.cursor == 3 and subs.more == true,
    "accounts in order of appearance, cursor = last idx")
subs = Articles.merge_feed_accounts(subs, { lists = { feed_item(4, "MP_WXS_3", "丙"), feed_item(5, "MP_WXS_2", "乙") },
    hasMore = 0 })
expect(#subs.accounts == 3 and subs.accounts[3].title == "丙" and subs.cursor == 5 and subs.more == false, "next page")
expect(Articles.merge_feed_accounts(nil, { lists = { { idx = 1, account = "x" } } }).accounts[1] == nil,
    "items without an account id are skipped")
expect(Articles.merge_feed_accounts(nil, { synckey = 1 }) == nil, "no list field")
local function chapter(id, time, info)
    local mp = { title = "文章 " .. id, mp_name = "账号", doc_url = "http://mp.weixin.qq.com/s/" .. id, payType = 0,
        inner = 0, time = time }
    for k, v in pairs(info or {}) do mp[k] = v end
    return { reviewId = id, createTime = time, mpInfo = mp }
end
-- The real shape: { data = { { reviewId, createTime, mpInfo } }, clearAll, synckey }.
local account = Articles.merge_account(nil, { data = { chapter("a1", 300), chapter("a2", 200) }, clearAll = 0, synckey = 9 }, 2)
expect(account and #account.rows == 2 and account.offset == 2 and account.more == true, "a full page: maybe more")
expect(account.rows[1].review_id == "a1" and account.rows[1].title == "文章 a1" and account.rows[1].time == 300
    and account.rows[1].account == "账号", "account row fields")
local next_part = Articles.merge_account(account, { data = { chapter("a2", 200), chapter("a3", 100) } }, 2)
expect(#next_part.rows == 3 and next_part.rows[3].review_id == "a3" and next_part.offset == 4, "next page, no repeats")
local last = Articles.merge_account(next_part, { data = {} }, 2)
expect(last.more == false and #last.rows == 3, "an empty page ends the list")
local short = Articles.merge_account(nil, { data = { chapter("b1", 1) } }, 10)
expect(short.more == false, "a short page ends the list")
bad, err = Articles.merge_account(nil, { synckey = 1 }, 10)
expect(bad == nil and err == "invalid", "no data field")
-- Opening: the row already holds mpInfo (no /review/single needed).
local opened = Articles.row_source(account.rows[1])
expect(opened and opened.url == "https://mp.weixin.qq.com/s/a1", "row source")
local paid_row = Articles.merge_account(nil, { data = { chapter("p1", 5, { payType = 2 }) } }, 10).rows[1]
local refused_source, refused_why = Articles.row_source(paid_row)
expect(refused_source == nil and refused_why == "paid", "paid article refused")

-- When /mp/chapters asks for verification: one account's recent articles from the followed
-- feed (/mp/list listType 2 pages), shaped like account rows; the feed's url is the link.
local feed_pages = {
    { lists = {
        { bookId = "MP_WXS_1", account = "甲", reviewId = "MP_WXS_1_x", title = "旧", updateTime = 100,
            url = "https://mp.weixin.qq.com/s/old", idx = 1 },
        { bookId = "MP_WXS_2", account = "乙", reviewId = "MP_WXS_2_y", title = "别的", updateTime = 300, idx = 2 },
    }, hasMore = 1 },
    { lists = {
        { bookId = "MP_WXS_1", account = "甲", reviewId = "MP_WXS_1_z", title = "新", updateTime = 200,
            url = "https://mp.weixin.qq.com/s/new", idx = 3 },
        { bookId = "MP_WXS_1", account = "甲", reviewId = "MP_WXS_1_x", title = "旧", updateTime = 100, idx = 4 },
        "junk",
    } },
}
local feed_rows = Articles.account_rows_from_feed("MP_WXS_1", feed_pages)
expect(#feed_rows == 2 and feed_rows[1].review_id == "MP_WXS_1_z" and feed_rows[2].review_id == "MP_WXS_1_x",
    "the account's feed items, newest first, once each")
expect(feed_rows[1].title == "新" and feed_rows[1].account == "甲" and feed_rows[1].time == 200, "row fields")
local feed_source = Articles.row_source(feed_rows[1])
expect(feed_source and feed_source.url == "https://mp.weixin.qq.com/s/new", "a feed row opens its link directly")
expect(#Articles.account_rows_from_feed("MP_WXS_9", feed_pages) == 0, "another account: nothing")
expect(#Articles.account_rows_from_feed("MP_WXS_1", nil) == 0, "no pages")

-- Rows loaded earlier (cached) and feed rows together: once each, newest first.
local cached_rows = { { review_id = "MP_WXS_1_z", title = "新", time = 200, info = {} },
    { review_id = "MP_WXS_1_w", title = "更早", time = 50, info = {} } }
local together = Articles.merge_rows(cached_rows, feed_rows)
local ids = {}
for _i, row in ipairs(together) do ids[#ids + 1] = row.review_id end
expect(table.concat(ids, ",") == "MP_WXS_1_z,MP_WXS_1_x,MP_WXS_1_w", table.concat(ids, ","))
expect(together[1].info.doc_url == "https://mp.weixin.qq.com/s/new", "the feed row's link wins for the same article")

-- Articles with the same time keep the service's order (newest first as listed).
local same = {}
for n = 1, 12 do same[n] = { review_id = "r" .. n, time = 500, info = {} } end
local kept_order = Articles.merge_rows(same, {})
local order = {}
for _i, row in ipairs(kept_order) do order[#order + 1] = row.review_id end
expect(table.concat(order, ",") == "r1,r2,r3,r4,r5,r6,r7,r8,r9,r10,r11,r12", table.concat(order, ","))

print("app_articles_model_spec: " .. checks .. " checks")
