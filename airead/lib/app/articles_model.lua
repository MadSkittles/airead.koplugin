--[[--
微信文章 over the e-ink protocol: the 文章收藏 (listType 0) and 微信浮窗文章 (listType 1) lists,
and the page an article opens from.

  GET /config?synckey=0            accountsets.mpBookGranted -> showWx (1 or 0)
  GET /mp/list?listType=0&showWx=&synckey=0 (文章收藏, the whole list at once)
      -> { lists = { { reviewId, bookId, account, title, url, key, updateTime, … } }, removedKeys }
         without idx, oldest saved first
  GET /mp/list?count=50&listType=1&showWx=&synckey=0 (浮窗, first page) or &maxIdx=<smallest idx>
      -> { lists|data|updated = { { reviewId, idx, title, account, key } }, removedKeys, continueFlag }
  GET /review/single?reviewId=     review.type 16, review.mpInfo.doc_url (mp.weixin.qq.com)

The request and paging rules follow 觅阅 MiuRead (miuread/eink_client.lua mp_list / mp_content and
miuread/mp.lua native_feed, AGPL-3.0), except the count of 文章收藏: with a count the service now
answers an empty list (scripts/verify_eink_protocol.py article-variants, 2026-12-01). Checked with
scripts/verify_eink_protocol.py on the real service: /review/single answers type 16 with mpInfo.doc_url,
payType, inner, title and mp_name (mpInfo.content is only a short summary), and the doc_url page
holds the article in #js_content. Pure: no network, no UI texts.
]]

local ArticlesModel = {}

ArticlesModel.FAVORITES = 0 -- 文章收藏
ArticlesModel.FLOATING = 1  -- 微信浮窗文章
ArticlesModel.PAGE_SIZE = 50
ArticlesModel.LIMIT = 250 -- rows kept per list

local LIST_FIELDS = { "lists", "data", "updated" }

local function flag(value)
    return value == true or tonumber(value) == 1
end

local function scalar(value)
    if type(value) == "string" then return value end
    if type(value) == "number" then return string.format("%.0f", value) end
    return ""
end

--- showWx for /mp/list from /config: 1 when WeChat articles are granted, 0 when not, nil when the
-- response doesn't say.
function ArticlesModel.show_wx(config)
    local sets = type(config) == "table" and config.accountsets or nil
    local granted = nil
    if type(sets) == "table" then granted = sets.mpBookGranted end
    if granted == true or granted == false or tonumber(granted) == 0 or tonumber(granted) == 1 then
        return flag(granted) and 1 or 0
    end
    return nil
end

--- The /mp/list query. 文章收藏 has no count: with one the service answers an empty list for
-- every listType, without one the whole 文章收藏 at once (checked 2026-12-01). 微信浮窗文章 keeps
-- the paged query, as the service then ignores listType and would answer the 文章收藏 again.
function ArticlesModel.list_query(kind, cursor, show_wx)
    local query = { listType = kind, showWx = show_wx }
    if kind ~= ArticlesModel.FAVORITES then query.count = ArticlesModel.PAGE_SIZE end
    if cursor then query.maxIdx = cursor else query.synckey = 0 end
    return query
end

-- Items without idx (the whole 文章收藏) come oldest saved first: read them from the end.
local function newest_first(list)
    for _i, item in ipairs(list) do
        if type(item) == "table" and item.idx ~= nil then return list end
    end
    local reversed = {}
    for index = #list, 1, -1 do reversed[#reversed + 1] = list[index] end
    return reversed
end

--- What a /mp/list response held, for the diagnostics log: { count = articles in its list
-- fields, fields = its field names joined by "." (letters first, whole names, at most 64
-- characters; "none" for none) }. Never a value.
function ArticlesModel.shape(response)
    local count, names = 0, {}
    if type(response) == "table" then
        for _i, field in ipairs(LIST_FIELDS) do
            if type(response[field]) == "table" then count = count + #response[field] end
        end
        for key in pairs(response) do
            if type(key) == "string" and key:match("^%a[%w_]*$") then names[#names + 1] = key end
        end
        table.sort(names)
    end
    local joined = ""
    for _i, name in ipairs(names) do
        local next_value = joined == "" and name or (joined .. "." .. name)
        if #next_value > 64 then break end
        joined = next_value
    end
    return { count = count, fields = joined ~= "" and joined or "none" }
end

--- Merge one /mp/list response into the list state (nil for the first page).
-- state = { rows = { { review_id, idx, title, account, key } }, cursor, more }, newest first.
-- Returns the new state, or nil and "invalid" | "other_list".
function ArticlesModel.merge(state, response, kind)
    if type(response) ~= "table" then return nil, "invalid" end
    if response.listType ~= nil and tonumber(response.listType) ~= kind then return nil, "other_list" end
    local cursor = state and state.cursor or nil
    local rows, positions, removed = {}, {}, {}
    local recognized = false
    if type(response.removedKeys) == "table" then
        recognized = true
        for _i, key in ipairs(response.removedKeys) do removed[scalar(key)] = true end
    end
    for _i, row in ipairs(state and state.rows or {}) do
        if not removed[row.key] then
            rows[#rows + 1] = row
            positions[row.review_id] = #rows
        end
    end
    local next_cursor, received = nil, 0
    for _i, field in ipairs(LIST_FIELDS) do
        local list = response[field]
        if list ~= nil then
            if type(list) ~= "table" then return nil, "invalid" end
            recognized = true
            for _j, item in ipairs(newest_first(list)) do
                local id = type(item) == "table" and scalar(item.reviewId) or ""
                if id == "" then return nil, "invalid" end
                local previous = rows[positions[id] or 0] or {}
                local idx = tonumber(item.idx or previous.idx or 0)
                if not idx or idx < 0 or idx % 1 ~= 0 then return nil, "invalid" end
                received = received + 1
                if idx > 0 then next_cursor = math.min(next_cursor or idx, idx) end
                local row = {
                    review_id = id, idx = idx,
                    title = item.title ~= nil and scalar(item.title) or previous.title or "",
                    account = item.account ~= nil and scalar(item.account) or previous.account or "",
                    key = item.key ~= nil and scalar(item.key) or previous.key,
                }
                if not (row.key and removed[row.key]) then
                    if positions[id] then
                        rows[positions[id]] = row
                    else
                        rows[#rows + 1] = row
                        positions[id] = #rows
                    end
                end
            end
        end
    end
    if not recognized then return nil, "invalid" end
    local order = {}
    for index, row in ipairs(rows) do order[row.review_id] = index end
    table.sort(rows, function(a, b)
        if a.idx ~= b.idx then return a.idx > b.idx end
        return order[a.review_id] < order[b.review_id]
    end)
    while #rows > ArticlesModel.LIMIT do rows[#rows] = nil end
    local continues = flag(response.continueFlag)
        or (response.continueFlag == nil and received >= ArticlesModel.PAGE_SIZE)
    local more = continues and next_cursor ~= nil and (not cursor or next_cursor < cursor)
        and #rows < ArticlesModel.LIMIT
    return { rows = rows, cursor = next_cursor or cursor, more = more and true or false }
end

-- The page of an article from its mpInfo: { url, title, account } or nil and a reason.
local function info_source(info)
    if type(info) ~= "table" or flag(info.inner) then return nil, "unsupported" end
    if flag(info.isSoldOut) then return nil, "sold_out" end
    local pay_type = info.payType == nil and 0 or tonumber(info.payType)
    if pay_type == 2 then return nil, "paid" end
    local url = type(info.doc_url) == "string" and info.doc_url or ""
    if url:sub(1, 2) == "//" then url = "https:" .. url end
    url = url:gsub("^http://", "https://")
    if (pay_type ~= 0 and pay_type ~= 1) or url:find("[%z%c%s]") or not url:match("^https://mp%.weixin%.qq%.com/") then
        return nil, "incomplete"
    end
    return { url = url, title = scalar(info.title), account = scalar(info.mp_name) }
end

--- Where an article opens, from GET /review/single: { url, title, account } or nil and
-- "mismatch" | "unsupported" | "sold_out" | "paid" | "incomplete".
function ArticlesModel.source(response, review_id)
    review_id = scalar(review_id)
    local review = type(response) == "table" and response.review
    if type(review) ~= "table" or review_id == "" then return nil, "incomplete" end
    if (response.reviewId ~= nil and scalar(response.reviewId) ~= review_id)
        or (review.reviewId ~= nil and scalar(review.reviewId) ~= review_id) then
        return nil, "mismatch"
    end
    if tonumber(review.type) ~= 16 then return nil, "unsupported" end
    return info_source(review.mpInfo)
end

------------------------------------------------------------------------------
-- 公众号: one account's articles, GET /mp/chapters?bookId=MP_WXS_…&count&offset&synckey=0 →
-- { data = { { reviewId, createTime, mpInfo } }, clearAll, synckey }, newest first (checked on the
-- real service with scripts/verify_eink_protocol.py mp-account; the e-ink app's MPListService,
-- as listed by weread-omni). Each item carries mpInfo, so an article opens without /review/single.

--- Query of one page: like the official clients, the first page with synckey and no offset,
-- later pages with offset and no synckey (weread-omni notes that mixing them matches neither).
function ArticlesModel.account_query(book_id, offset, count)
    local query = { bookId = tostring(book_id), count = count or ArticlesModel.PAGE_SIZE }
    if offset and offset > 0 then query.offset = offset else query.synckey = 0 end
    return query
end

------------------------------------------------------------------------------
-- 订阅的公众号 (the accounts the user follows in WeChat; shelf entry subscribedMPBook of the e-ink
-- /shelf/sync): GET /mp/list?listType=2 is their article feed, { lists = { { bookId (MP_WXS_…),
-- account, mpavatar, idx (1, 2, …), reviewId, title, url, updateTime } }, hasMore, synckey },
-- paged with maxIdx = the last idx (checked on the real service).

ArticlesModel.SUBSCRIBED = 2

function ArticlesModel.feed_query(cursor, show_wx)
    local query = { count = 20, listType = ArticlesModel.SUBSCRIBED, showWx = show_wx or 1 }
    if cursor then query.maxIdx = cursor else query.synckey = 0 end
    return query
end

--- The followed accounts seen in the feed so far (state nil for the first page):
-- { accounts = { { bookId, title, cover } } in order of appearance, cursor, more }; nil for a
-- malformed response.
function ArticlesModel.merge_feed_accounts(state, response)
    local list = type(response) == "table" and response.lists
    if type(list) ~= "table" then return nil end
    local accounts, seen = {}, {}
    for _i, account in ipairs(state and state.accounts or {}) do
        accounts[#accounts + 1] = account
        seen[account.bookId] = true
    end
    local cursor = state and state.cursor or nil
    for _i, item in ipairs(list) do
        if type(item) == "table" then
            local idx = tonumber(item.idx)
            if idx and (not cursor or idx > cursor) then cursor = idx end
            local id = scalar(item.bookId)
            if id:sub(1, 7) == "MP_WXS_" and not seen[id] then
                seen[id] = true
                accounts[#accounts + 1] = { bookId = id, title = scalar(item.account),
                    cover = type(item.mpavatar) == "string" and item.mpavatar or nil }
            end
        end
    end
    return { accounts = accounts, cursor = cursor, more = flag(response.hasMore) and #list > 0 }
end

--- Merge one /mp/chapters page into the account's state (nil for the first page):
-- { rows = { { review_id, title, account, time, info } }, offset, more }. nil and "invalid" for a
-- malformed response.
function ArticlesModel.merge_account(state, response, count)
    local list = type(response) == "table" and response.data
    if type(list) ~= "table" then return nil, "invalid" end
    local rows, seen = {}, {}
    for _i, row in ipairs(state and state.rows or {}) do
        rows[#rows + 1] = row
        seen[row.review_id] = true
    end
    for _i, item in ipairs(list) do
        local id = type(item) == "table" and scalar(item.reviewId) or ""
        if id == "" then return nil, "invalid" end
        if not seen[id] then
            seen[id] = true
            local info = type(item.mpInfo) == "table" and item.mpInfo or {}
            rows[#rows + 1] = {
                review_id = id, title = scalar(info.title), account = scalar(info.mp_name),
                time = tonumber(item.createTime) or tonumber(info.time), info = info,
            }
        end
    end
    while #rows > ArticlesModel.LIMIT do rows[#rows] = nil end
    local offset = (state and state.offset or 0) + #list
    return { rows = rows, offset = offset, more = #list >= (count or ArticlesModel.PAGE_SIZE) and #rows < ArticlesModel.LIMIT }
end

--- Where a row of an account's list opens: { url, title, account } or nil and a reason.
function ArticlesModel.row_source(row)
    return info_source(type(row) == "table" and row.info or nil)
end


------------------------------------------------------------------------------
-- When /mp/chapters asks for verification (-2041), an account's page is filled from the rows
-- loaded earlier and its recent articles in the followed feed (checked on the real service with
-- scripts/verify_eink_protocol.py mp-feed).

-- Newest first; rows with the same time keep their order (the service lists newest first).
local function sort_newest_first(rows)
    for index, row in ipairs(rows) do row._order = index end
    table.sort(rows, function(a, b)
        local ta, tb = a.time or 0, b.time or 0
        if ta ~= tb then return ta > tb end
        return a._order < b._order
    end)
    for _i, row in ipairs(rows) do row._order = nil end
end

--- One account's rows from followed-feed pages, newest first, shaped like merge_account rows; the
--- feed item's url is the article link (info.doc_url), so it opens without /review/single.
function ArticlesModel.account_rows_from_feed(book_id, responses)
    local rows, seen = {}, {}
    for _i, response in ipairs(type(responses) == "table" and responses or {}) do
        local list = type(response) == "table" and response.lists
        for _j, item in ipairs(type(list) == "table" and list or {}) do
            local id = type(item) == "table" and scalar(item.reviewId) or ""
            if id ~= "" and not seen[id] and scalar(item.bookId) == tostring(book_id) then
                seen[id] = true
                rows[#rows + 1] = {
                    review_id = id, title = scalar(item.title), account = scalar(item.account),
                    time = tonumber(item.updateTime),
                    info = { doc_url = type(item.url) == "string" and item.url or nil,
                        title = scalar(item.title), mp_name = scalar(item.account) },
                }
            end
        end
    end
    sort_newest_first(rows)
    return rows
end

--- Two row lists as one: each article once (the second list's row replaces the first's, so a feed
--- row with its link wins), newest first, at most LIMIT.
function ArticlesModel.merge_rows(first, second)
    local by_id, order = {}, {}
    for _i, list in ipairs({ first or {}, second or {} }) do
        for _j, row in ipairs(list) do
            if type(row) == "table" and row.review_id then
                if not by_id[row.review_id] then order[#order + 1] = row.review_id end
                by_id[row.review_id] = row
            end
        end
    end
    local rows = {}
    for _i, id in ipairs(order) do rows[#rows + 1] = by_id[id] end
    sort_newest_first(rows)
    while #rows > ArticlesModel.LIMIT do rows[#rows] = nil end
    return rows
end

return ArticlesModel
