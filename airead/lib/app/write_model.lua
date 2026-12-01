--[[--
Request bodies for WeRead writes, following the web client (verified by
scripts/verify_note_writes.py): /web/book/addBookmark (划线, markText in
Base64), /web/review/add (想法), plus response classification for the write queue.
]]

local bit = require("bit")

local WriteModel = {}

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

--- Standard Base64 with "=" padding (js-base64 encode of UTF-8 text).
function WriteModel.base64(text)
    text = tostring(text or "")
    local out = {}
    for index = 1, #text, 3 do
        local a, b, c = text:byte(index, index + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local d1, d2 = math.floor(n / 262144) % 64, math.floor(n / 4096) % 64
        local d3, d4 = math.floor(n / 64) % 64, n % 64
        out[#out + 1] = B64:sub(d1 + 1, d1 + 1) .. B64:sub(d2 + 1, d2 + 1)
            .. (b and B64:sub(d3 + 1, d3 + 1) or "=") .. (c and B64:sub(d4 + 1, d4 + 1) or "=")
    end
    return table.concat(out)
end

-- KOReader highlight drawer -> WeRead line style and colour (web defaults: STRAIGHT with
-- PINK, MARKER with YELLOW).
local STYLES = {
    underscore = { style = 0, color = 1 },
    lighten = { style = 1, color = 5 },
    strikeout = { style = 0, color = 1 },
    invert = { style = 1, color = 5 },
}

--- 划线. ctx = { book_id, chapter_uid, chapter_idx, book_version, range, text, drawer }
function WriteModel.bookmark_payload(ctx)
    local style = STYLES[ctx.drawer] or STYLES.lighten
    return {
        bookId = tostring(ctx.book_id),
        chapterUid = tonumber(ctx.chapter_uid),
        chapterIdx = tonumber(ctx.chapter_idx) or 0,
        bookVersion = tonumber(ctx.book_version) or 0,
        type = 1,
        style = style.style,
        colorStyle = style.color,
        range = ctx.range,
        markText = WriteModel.base64(ctx.text),
    }
end

local function first_chars(text, count)
    text = tostring(text or "")
    local index, seen = 1, 0
    while index <= #text and seen < count do
        local byte = text:byte(index)
        index = index + (byte < 128 and 1 or byte < 224 and 2 or byte < 240 and 3 or 4)
        seen = seen + 1
    end
    return text:sub(1, index - 1)
end

--- 页书签 (type 0): only the start offset as range, markText = the page's first 140 characters.
-- ctx = { book_id, chapter_uid, chapter_idx, book_version, start, text }
function WriteModel.page_bookmark_payload(ctx)
    return {
        bookId = tostring(ctx.book_id),
        chapterUid = tonumber(ctx.chapter_uid),
        chapterIdx = tonumber(ctx.chapter_idx) or 0,
        bookVersion = tonumber(ctx.book_version) or 0,
        type = 0,
        style = 0,
        range = tostring(ctx.start),
        markText = WriteModel.base64(first_chars(ctx.text, 140)),
    }
end

--- 读完 (finished = true) or 取消读完 (false).
function WriteModel.finish_payload(book_id, finished)
    return {
        status = 4,
        bookId = tostring(book_id),
        isCancel = finished and 0 or 1,
        finishInfo = finished and 1 or 0,
    }
end

--- 想法 on a passage. ctx = { book_id, chapter_uid, range, abstract, content, private }
function WriteModel.review_payload(ctx)
    return {
        type = 1, -- ReviewTypeDiscuss
        bookId = tostring(ctx.book_id),
        chapterUid = tonumber(ctx.chapter_uid),
        range = ctx.range,
        abstract = ctx.abstract,
        content = ctx.content or "",
        isPrivate = ctx.private and 1 or nil,
    }
end

local PATHS = {
    add_bookmark = "/web/book/addBookmark",
    remove_bookmark = "/web/book/removeBookmark",
    add_review = "/web/review/add",
    like_review = "/web/review/like",
    comment_review = "/web/review/comment",
    mark_finished = "/web/book/markStatus",
    add_to_shelf = "/mp/shelf/addToShelf",
    edit_review = "/web/review/edit",
    delete_review = "/web/review/delete",
}

--- Web path of a write-queue op type (nil when unknown).
function WriteModel.path(op_type)
    return PATHS[op_type]
end

--- /web/review/edit body for a 想法, as the web client sends it (visibility unchanged:
-- 私密 or 公开). opts: { review_id, book_id, content, private, vid }. The web client also
-- sends pictures = [], left out here (an empty Lua table may encode as {}).
function WriteModel.review_edit_payload(opts)
    return {
        reviewId = opts.review_id,
        content = opts.content,
        isPrivate = opts.private and 1 or 0,
        friendship = 0,
        notVisibleToFriends = 0,
        bookId = tostring(opts.book_id),
        fromId = tostring(opts.vid or ""),
        type = 1,
    }
end

-- Parts of a 想法 that a plain-text edit would drop (as 觅阅 checks before editing).
local RICH_PARTS = { "pictures", "pencilNote", "docInfo", "topicRanges", "audioId", "videoInfo",
    "htmlContent", "atUserVids" }

local function has_value(value)
    local kind = type(value)
    if kind == "string" then return value ~= "" end
    if kind == "table" then return next(value) ~= nil end
    if kind == "number" then return value ~= 0 end
    return value == true
end

local function flag(value)
    if value == true or tonumber(value) == 1 then return 1 end
    if value == false or tonumber(value) == 0 then return 0 end
    return nil
end

local function trimmed(text) return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

--- An edit of a synced 想法 checked against the cloud's copy (the GET /web/review/single answer).
--- Returns the edit to send (the queued one with the cloud's visibility), or nil and why not:
---   "gone"     the thought is not on WeRead any more
---   "rich"     it has pictures, topics or other parts a plain-text edit would drop
---   "changed"  it was edited elsewhere since our last sync (last_synced: the text last sent)
---   "same"     WeRead already has this text
--- isPrivate comes from the cloud when the answer has it; otherwise the queued (local) value
--- stays, so a private thought is never made public by a missing field. The friend flags come
--- from the answer (or its intergrateAttr bits 64 and 256) when it has them.
function WriteModel.thought_edit(answer, queued, last_synced)
    local review = type(answer) == "table" and answer.review or nil
    if type(review) ~= "table"
        or tostring(review.reviewId or answer.reviewId or "") ~= tostring(queued.reviewId) then
        return nil, "gone"
    end
    for _i, key in ipairs(RICH_PARTS) do
        if has_value(review[key]) then return nil, "rich" end
    end
    local cloud_text = trimmed(review.content)
    if cloud_text == trimmed(queued.content) then return nil, "same" end
    if last_synced ~= nil and cloud_text ~= trimmed(last_synced) then return nil, "changed" end
    local edit = {}
    for key, value in pairs(queued) do edit[key] = value end
    local private = flag(review.isPrivate)
    if private ~= nil then edit.isPrivate = private end
    local attr = tonumber(review.intergrateAttr)
    local friend, hidden = flag(review.friendship), flag(review.notVisibleToFriends)
    if friend == nil and attr then friend = bit.band(attr, 64) ~= 0 and 1 or 0 end
    if hidden == nil and attr then hidden = bit.band(attr, 256) ~= 0 and 1 or 0 end
    if friend ~= nil then edit.friendship = friend end
    if hidden ~= nil then edit.notVisibleToFriends = hidden end
    edit.type = tonumber(review.type) or edit.type
    return edit
end

--- 加入书架 body for one book.
function WriteModel.shelf_add_payload(book_id)
    return { bookIds = { tostring(book_id) } }
end

--- nil when the response is a success; otherwise "captcha" (-2041: stop all writes),
-- "session" (-2012/-2010), "shelf_full" (-2001, 加入书架) or "rejected".
function WriteModel.classify(response)
    if type(response) ~= "table" then return "rejected" end
    local code = tonumber(response.errCode or response.errcode)
    if code == -2041 then return "captcha" end
    if code == -2001 then return "shelf_full" end
    if code == -2012 or code == -2010 then return "session" end
    if code and code ~= 0 then return "rejected" end
    if response.succ == 1 or response.bookmarkId or response.reviewId or response.commentId then return nil end
    return code == 0 and nil or "rejected"
end

return WriteModel
