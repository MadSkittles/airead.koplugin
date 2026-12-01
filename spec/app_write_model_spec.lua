-- Request bodies for WeRead writes (shapes from the web client, verified by scripts/verify_note_writes.py).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Write = require("airead.lib.app.write_model")

-- markText is sent as standard Base64 of the UTF-8 text (js-base64).
expect(Write.base64("窗外") == "56qX5aSW" and Write.base64("Tom & Jerry") == "VG9tICYgSmVycnk=", "base64")
expect(Write.base64("划线!") == "5YiS57q/IQ==" and Write.base64("ab") == "YWI=" and Write.base64("") == "", "padding")

-- 划线 (type 1). KOReader's drawer picks the WeRead line style.
local mark = Write.bookmark_payload({ book_id = 900001, chapter_uid = 2, chapter_idx = 2, book_version = 7,
    range = "143-172", text = "窗外", drawer = "lighten" })
expect(mark.bookId == "900001" and mark.chapterUid == 2 and mark.chapterIdx == 2 and mark.bookVersion == 7,
    "bookmark ids")
expect(mark.type == 1 and mark.range == "143-172" and mark.markText == "56qX5aSW", "bookmark body")
expect(mark.style == 1 and mark.colorStyle == 5, "gray block -> marker")
local line = Write.bookmark_payload({ book_id = "1", chapter_uid = 1, range = "1-2", text = "a", drawer = "underscore" })
expect(line.style == 0 and line.colorStyle == 1 and line.bookVersion == 0 and line.chapterIdx == 0, "underline -> straight")

-- 写想法 (type 1 discuss): private sends isPrivate = 1, public sends no visibility field.
local private = Write.review_payload({ book_id = "1", chapter_uid = 3, range = "5-9", abstract = "原文",
    content = "想法", private = true })
expect(private.type == 1 and private.bookId == "1" and private.chapterUid == 3 and private.range == "5-9", "review ids")
expect(private.abstract == "原文" and private.content == "想法" and private.isPrivate == 1, "private review")
local public = Write.review_payload({ book_id = "1", chapter_uid = 3, range = "5-9", abstract = "原文", content = "想法" })
expect(public.isPrivate == nil and public.friendship == nil and public.notVisibleToFriends == nil, "public review")

-- Error classification for the write queue: captcha stops every write.
expect(Write.classify({ errCode = -2041 }) == "captcha", "captcha")
expect(Write.classify({ errCode = -2012 }) == "session", "session")
expect(Write.classify({ errCode = -1, errMsg = "x" }) == "rejected" and Write.classify({ bookmarkId = "b" }) == nil,
    "rejected / success")
expect(Write.classify({ succ = 1 }) == nil and Write.classify({ reviewId = "r" }) == nil, "success shapes")
-- 页书签 (type 0): range is only the start offset; markText = first 140 characters of the page.
local long = string.rep("字", 150)
local page_mark = Write.page_bookmark_payload({ book_id = "1", chapter_uid = 4, chapter_idx = 4, start = 1234,
    text = long })
expect(page_mark.type == 0 and page_mark.style == 0 and page_mark.range == "1234" and page_mark.chapterUid == 4,
    "page bookmark fields")
expect(page_mark.markText == Write.base64(string.rep("字", 140)), "first 140 characters")

-- 读完 / 取消读完.
local finished = Write.finish_payload("1", true)
expect(finished.status == 4 and finished.bookId == "1" and finished.isCancel == 0 and finished.finishInfo == 1, "finish")
local undone = Write.finish_payload("1", false)
expect(undone.isCancel == 1 and undone.finishInfo == 0, "cancel finish")
expect(Write.path("mark_finished") == "/web/book/markStatus", "finish path")

-- Queue op types map to the web paths.
expect(Write.path("add_bookmark") == "/web/book/addBookmark" and Write.path("remove_bookmark") == "/web/book/removeBookmark"
    and Write.path("add_review") == "/web/review/add" and Write.path("like_review") == "/web/review/like"
    and Write.path("comment_review") == "/web/review/comment" and Write.path("other") == nil, "op paths")

-- 加入书架: /mp/shelf/addToShelf { bookIds = [string] }; -2001 means the shelf is full.
expect(Write.path("add_to_shelf") == "/mp/shelf/addToShelf", "shelf add path")
local shelf = Write.shelf_add_payload(3300012345)
expect(type(shelf.bookIds) == "table" and #shelf.bookIds == 1 and shelf.bookIds[1] == "3300012345", "shelf add payload")
expect(Write.classify({ errCode = -2001 }) == "shelf_full", "shelf full")
expect(Write.classify({ errCode = -2001, succ = 1 }) == "shelf_full", "error code wins over succ")

-- Editing / deleting a synced thought (the web client's /web/review/edit body for a 想法).
expect(Write.path("edit_review") == "/web/review/edit" and Write.path("delete_review") == "/web/review/delete",
    "thought edit/delete paths")
local edit = Write.review_edit_payload{ review_id = "rv", book_id = 9, content = "新", private = true, vid = 900000 }
expect(edit.reviewId == "rv" and edit.content == "新" and edit.isPrivate == 1 and edit.friendship == 0
    and edit.notVisibleToFriends == 0 and edit.bookId == "9" and edit.fromId == "900000" and edit.type == 1,
    "edit payload")
expect(Write.review_edit_payload{ review_id = "rv", book_id = 9, content = "x", private = false }.isPrivate == 0,
    "public thought stays public")

-- Before an edit goes out, the cloud's copy decides (GET /web/review/single answer): a change
-- made in the WeRead app is never overwritten, and the cloud's visibility is kept.
local queued = Write.review_edit_payload{ review_id = "rv", book_id = 9, content = "本机改过", private = true }
local function answer(review) return { reviewId = "rv", review = review, htmlContent = "<p>…</p>" } end
local sent, why = Write.thought_edit(answer{ reviewId = "rv", type = 1, content = "原来的想法", isPrivate = 0,
    friendship = 1, notVisibleToFriends = 0 }, queued, "原来的想法")
expect(sent and sent.content == "本机改过" and sent.isPrivate == 0 and sent.friendship == 1
    and sent.notVisibleToFriends == 0 and sent.reviewId == "rv" and sent.type == 1, "cloud visibility kept: " .. tostring(why))
sent = Write.thought_edit(answer{ reviewId = "rv", type = 1, content = "原来的想法", isPrivate = 1,
    intergrateAttr = 64 + 256 }, queued, "原来的想法")
expect(sent and sent.isPrivate == 1 and sent.friendship == 1 and sent.notVisibleToFriends == 1,
    "friend flags read from intergrateAttr")
-- No isPrivate in the answer: the local visibility (private unless known public) is kept.
sent = Write.thought_edit(answer{ reviewId = "rv", type = 1, content = "原来的想法" }, queued, nil)
expect(sent and sent.isPrivate == 1 and sent.friendship == 0, "never made public by a missing flag")
-- Edited in the app since our last sync: left alone.
sent, why = Write.thought_edit(answer{ reviewId = "rv", type = 1, content = "手机上改过", isPrivate = 1 }, queued, "原来的想法")
expect(sent == nil and why == "changed", "the app's edit is not overwritten")
-- Last synced text unknown (synced before this was kept): sent, with the cloud's visibility.
sent = Write.thought_edit(answer{ reviewId = "rv", type = 1, content = "手机上改过", isPrivate = 1 }, queued, nil)
expect(sent and sent.content == "本机改过", "unknown history: sent as before")
-- Already the cloud's text: nothing to send.
sent, why = Write.thought_edit(answer{ reviewId = "rv", type = 1, content = "本机改过", isPrivate = 1 }, queued, "x")
expect(sent == nil and why == "same", "already there")
-- Pictures, topics or other rich content would be lost by a plain edit.
for _i, extra in ipairs({ { pictures = { { url = "p" } } }, { topicRanges = { "1-3" } }, { atUserVids = { 1 } },
    { audioId = "a" }, { videoInfo = { id = 1 } }, { docInfo = { id = 1 } }, { pencilNote = "n" } }) do
    local review = { reviewId = "rv", type = 1, content = "原来的想法", isPrivate = 1 }
    for key, value in pairs(extra) do review[key] = value end
    sent, why = Write.thought_edit(answer(review), queued, "原来的想法")
    expect(sent == nil and why == "rich", "rich content kept: " .. next(extra))
end
local plain = { reviewId = "rv", type = 1, content = "原来的想法", isPrivate = 1, pictures = {}, topicRanges = {} }
expect(Write.thought_edit(answer(plain), queued, "原来的想法") ~= nil, "empty lists are not rich content")
-- Deleted in the app.
sent, why = Write.thought_edit({ reviewId = "rv" }, queued, "原来的想法")
expect(sent == nil and why == "gone", "a thought deleted in the app")
sent, why = Write.thought_edit(answer{ reviewId = "other", type = 1, content = "x" }, queued, nil)
expect(sent == nil and why == "gone", "another thought is not this one")
print(("app_write_model_spec: %d checks"):format(checks))
