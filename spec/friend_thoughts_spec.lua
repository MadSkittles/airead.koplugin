-- Friend-thought pages controller: chapter cards, load more, detail, popular highlights, toggle.
package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local queue = {}
package.preload["ui/uimanager"] = function()
    return {
        scheduleIn = function(_self, _delay, callback) queue[#queue + 1] = callback end,
        nextTick = function(_self, callback) queue[#queue + 1] = callback end,
        show = function() end,
        close = function() end,
    }
end
local function run_queue()
    while #queue > 0 do table.remove(queue, 1)() end
end
package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["airead.lib.plugin_util"] = function()
    return {
        tr = function(text) return text end,
        T = function(text, ...)
            local args = { ... }
            return (text:gsub("%%(%d)", function(index) return tostring(args[tonumber(index)]) end))
        end,
    }
end
package.preload["airead.lib.logger"] = function()
    local noop = function() end
    return { dbg = noop, info = noop, warn = noop, err = noop }
end
local toasts = {}
package.preload["airead.ui.app.widgets"] = function()
    return { toast = function(text) toasts[#toasts + 1] = text end }
end
local popups_closed = 0
package.preload["airead.ui.thought_popup"] = function()
    return { closeVisible = function() popups_closed = popups_closed + 1 end }
end

local FriendThoughts = require("airead.ui.friend_thoughts")
local Switches = require("airead.ui.annotation_switches")

local function page_review(id, likes)
    return { reviewId = id, likesCount = likes, commentsCount = 1,
        review = { reviewId = id, author = { name = "读者" .. id }, content = "想法" .. id, createTime = 1700000000,
            abstract = "原文" } }
end

local calls = {}
local cache = { show_annotations = true }
-- The book's annotation store (meta/hidden is this book's switch).
local rows = {}
local store = {
    get = function(_self, book_id, kind, key) return rows[book_id .. "/" .. kind .. "/" .. key] end,
    put = function(_self, book_id, kind, key, value) rows[book_id .. "/" .. kind .. "/" .. key] = value end,
}
local flushed = 0
local host = setmetatable({
    _chrome_book_id = "900002",
    ui = { document = { file = "/books/900002/book.epub" } },
    _annotationBinding = function() return { book_id = "900002" } end,
    _annotationStore = function() return store end,
    chromeChapterUid = function() return 2 end,
    isNetworkConnected = function() return true end,
    settings = {
        get = function(_self, key, default) if key == "cache" then return cache end return default end,
        set = function(_self, key, value) if key == "cache" then cache = value end end,
        flush = function() flushed = flushed + 1 end,
    },
    applyAnnotationVisibility = function(self) self.applied = (self.applied or 0) + 1 end,
    client = {
        get_chapter_underlines = function(_self, book_id, uid)
            calls[#calls + 1] = { "underlines", book_id, uid }
            return true, { underlines = { { range = "300-320" }, { range = "10-30" }, { range = "500-520" } } }
        end,
        get_chapter_reviews = function(_self, book_id, uid, ranges)
            calls[#calls + 1] = { "reviews", book_id, uid, #ranges }
            return true, { reviews = {
                { range = "300-320", totalCount = 3, hasMore = 1, maxIdx = 2,
                    pageReviews = { page_review("a", 5), page_review("b", 1) } },
                { range = "10-30", totalCount = 1, hasMore = 0, pageReviews = { page_review("c", 0) } },
            } }
        end,
        get_chapter_reviews_batch = function(_self, book_id, uid, batch)
            calls[#calls + 1] = { "more", book_id, uid, batch[1].range, batch[1].maxIdx }
            return true, { reviews = { { range = batch[1].range, totalCount = 3, hasMore = 0, maxIdx = 3,
                pageReviews = { page_review("b", 1), page_review("d", 2) } } } }
        end,
        get_review_comments = function(_self, review_id, count)
            calls[#calls + 1] = { "detail", review_id, count }
            return true, { commentsCount = 1, likesCount = 5, review = { reviewId = review_id, content = "全文",
                author = { name = "读者a" } }, comments = { { author = { name = "评" }, content = "好" } } }
        end,
        gateway = function(_self, api, params)
            calls[#calls + 1] = { api, params.bookId, params.chapterUid }
            return { totalCount = 30, chapters = {}, items = { { chapterUid = 2, markText = "热", totalCount = 9 } } }
        end,
    },
}, { __index = function(_t, key) return FriendThoughts[key] or Switches[key] end })

local function view()
    local v = {}
    function v:setCards(cards, err) self.cards, self.error = cards, err end
    function v:setDetail(detail, err) self.detail, self.error = detail, err end
    function v:setHot(hot, err) self.hot, self.error = hot, err end
    function v:moreLoaded() self.more_loaded = (self.more_loaded or 0) + 1 end
    return v
end

-- Chapter cards: the underline ranges of the current chapter, with their thoughts.
local chapter_view = view()
host:loadChapterThoughts(chapter_view)
expect(chapter_view.cards == nil, "network work must wait for the next tick")
run_queue()
expect(calls[1][1] == "underlines" and calls[1][2] == "900002" and calls[1][3] == 2, "underlines request")
expect(calls[2][1] == "reviews" and calls[2][4] == 3, "thoughts requested for every range")
expect(#chapter_view.cards == 2 and chapter_view.cards[1].range == "10-30" and not chapter_view.error,
    "cards in reading order without empty ranges")

-- Load more thoughts under a passage: append only new ones, then stop.
local card = chapter_view.cards[2]
local more_view = view()
more_view.card = card
host:loadMoreRangeThoughts(more_view)
run_queue()
expect(calls[3][1] == "more" and calls[3][4] == "300-320" and calls[3][5] == 2, "load more uses maxIdx")
expect(#card.items == 3 and card.items[3].review_id == "d" and not card.has_more and more_view.more_loaded == 1,
    "new thoughts appended once, has_more updated")

-- Thought detail with comments.
local detail_view = view()
detail_view.item = card.items[1]
host:loadThoughtDetail(detail_view)
run_queue()
expect(calls[4][1] == "detail" and calls[4][2] == "a", "detail request")
expect(detail_view.detail.content == "全文" and #detail_view.detail.comments == 1, "detail parsed")

-- Popular highlights of the whole book.
local hot_view = view()
host:loadHotHighlights(hot_view)
run_queue()
expect(calls[5][1] == "/book/bestbookmarks" and calls[5][2] == "900002" and calls[5][3] == 0, "bestbookmarks request")
expect(hot_view.hot.total == 30 and #hot_view.hot.items == 1, "hot highlights parsed")

-- Not a WeRead chapter file (no chapter uid) or offline: a message instead of requests.
local before = #calls
local no_chapter = setmetatable({ chromeChapterUid = function() return nil end }, { __index = host })
local no_chapter_view = view()
no_chapter:loadChapterThoughts(no_chapter_view)
run_queue()
expect(#no_chapter_view.cards == 0 and no_chapter_view.error == "Friend thoughts need a WeRead chapter",
    "no chapter message")
local offline = setmetatable({ isNetworkConnected = function() return false end }, { __index = host })
local offline_view = view()
offline:loadHotHighlights(offline_view)
run_queue()
expect(offline_view.error == "Network is not connected" and #calls == before, "offline sends nothing")

-- 隐藏 / 显示本书划线想法: this book's switch (kept with the book), the page closed, the text
-- restyled, a toast. The master switch is left alone.
local shell = { close = function(self) self.closed = true end }
expect(host:friendThoughtsShown(), "shown by default")
host:toggleFriendThoughts(shell)
expect(rows["900002/meta/hidden"] == true and cache.show_annotations == true and flushed == 0
    and shell.closed and host.applied == 1, "hidden for this book")
expect(toasts[#toasts] == "Underlines hidden in this book" and popups_closed == 1 and not host:friendThoughtsShown(),
    "hidden toast")
host:toggleFriendThoughts(nil)
expect(rows["900002/meta/hidden"] == nil and toasts[#toasts] == "Underlines shown in this book"
    and host:friendThoughtsShown(), "shown again")
-- The master switch off: nothing changes, the toast says where to turn it on.
cache.show_annotations = false
shell.closed = nil
host:toggleFriendThoughts(shell)
expect(rows["900002/meta/hidden"] == nil and not shell.closed
    and toasts[#toasts] == "Turn on “Underlines, thoughts and notes” in Me → Settings → Reading settings first",
    "master off: the hint")
cache.show_annotations = true
-- ♡ and 💬 on a thought detail: shown at once, sent through the write queue.
local sent = {}
host.likeWeReadThought = function(_self, id, like) sent[#sent + 1] = { "like", id, like } end
host.commentWeReadThought = function(_self, id, text) sent[#sent + 1] = { "comment", id, text } end
host.showAppTextInput = function(_self, opts) host.input = opts end
host.appAccountName = function() return "我自己" end
local refreshed = 0
local detail_page = { detail = { review_id = "rv", likes = 4, liked = false, comments_count = 1, comments = {} },
    shell = { refresh = function() refreshed = refreshed + 1 end } }
host:toggleThoughtLike(detail_page)
expect(detail_page.detail.liked and detail_page.detail.likes == 5 and sent[1][3] == true and refreshed == 1, "liked")
host:toggleThoughtLike(detail_page)
expect(not detail_page.detail.liked and detail_page.detail.likes == 4 and sent[2][3] == false, "unliked")
host:promptThoughtComment(detail_page)
host.input.callback("  好想法  ")
expect(sent[3][1] == "comment" and sent[3][3] == "好想法", "comment sent trimmed")
expect(detail_page.detail.comments[1].author == "我自己" and detail_page.detail.comments_count == 2, "comment shown")
host.input.callback("   ")
expect(#sent == 3, "empty comment ignored")
-- 定位原文 / 热门划线: jump to a passage in this chapter, or open its chapter first.
local events, searched, opened = {}, {}, {}
host.ui = {
    document = { findAllText = function(_doc, pattern) searched[#searched + 1] = pattern
        return pattern:find("找不到", 1, true) and {} or { { start = "/body/p[3]/text().0" } } end },
    link = { addCurrentLocationToStack = function(link) link.added = true end },
    handleEvent = function(_ui, event) events[#events + 1] = event end,
}
host.chromeBook = function() return { book_id = "900002" } end
host.ensureChaptersLoaded = function() return { { chapterUid = 2 }, { chapterUid = 5 } } end
host.appOpenChapterNow = function(_self, _book, chapter) opened[#opened + 1] = chapter.chapterUid end
host:jumpToWeReadPassage(2, "窗外的风穿过树梢，带来远处山谷的回声。")
expect(searched[1] == "窗外的风穿过树梢，带来远处山谷的回声。" and events[1].name == "GotoXPointer"
    and events[1].arg == "/body/p[3]/text().0" and host.ui.link.added, "jump in this chapter: " .. tostring(searched[1]))
-- Repeated text: the match nearest the passage's position (range / chapter source) wins.
host._weread_store = { get = function() return { { 0, 1000, "x" } } end }
host.weReadAnnotationStore = function(self) return self._weread_store end
host.ui.document.findAllText = function() return { { start = "early" }, { start = "late" } } end
host.ui.document.getPageFromXPointer = function(_doc, xp) return xp == "early" and 1 or 4 end
host.ui.document.getPageCount = function() return 4 end
host:jumpToWeReadPassage(2, "重复的句子", "900-950")
expect(events[#events].arg == "late", "nearest occurrence by position")
host:jumpToWeReadPassage(2, "重复的句子", "10-20")
expect(events[#events].arg == "early", "early occurrence by position")
host.ui.document.findAllText = function(_doc, pattern) searched[#searched + 1] = pattern
    return pattern:find("找不到", 1, true) and {} or { { start = "/body/p[3]/text().0" } } end
local before_events = #events
host:jumpToWeReadPassage(2, "找不到的句子")
expect(toasts[#toasts] == "Passage not found in this chapter", "not found")
host:jumpToWeReadPassage(5, "第五章的句子")
expect(opened[1] == 5 and #events == before_events, "other chapter opened first")
local next_chapter = setmetatable({ chromeChapterUid = function() return 5 end }, { __index = host })
next_chapter:consumeWeReadPendingJump()
run_queue()
expect(#events == before_events + 1 and events[#events].name == "GotoXPointer" and searched[#searched] == "第五章的句子",
    "jump after opening")

-- 划线 / 写想法 on the 书友想法 list: the passage is found in the open chapter (a probe for its
-- start, one for its end), saved exactly as a highlight and synced; 写想法 opens the dialog.
local long = "窗外的风穿过树梢，带来远处山谷的回声。我们沿着小路慢慢前行，记下沿途的灯光、溪水和陌生人的问候。"
host.ui.document.findAllText = function(_doc, pattern)
    searched[#searched + 1] = pattern
    if pattern:find("找不到", 1, true) then return {} end
    if long:sub(1, #pattern) == pattern then return { { start = "s0", ["end"] = "s1" } } end
    return { { start = "x0", ["end"] = "before" }, { start = "e0", ["end"] = "e1" } }
end
host.ui.document.compareXPointers = function(_doc, a, b)
    local order = { before = 0, s0 = 1, s1 = 2, x0 = 3, e0 = 4, e1 = 5 }
    return order[b] > order[a] and 1 or -1
end
local saved, synced = {}, {}
host.ui.highlight = {
    saveHighlight = function(hl, extend) saved[#saved + 1] = { selected = hl.selected_text, extend = extend } return 7 end,
    clear = function(hl) hl.selected_text = nil end,
}
host.syncWeReadHighlight = function(_self, index) synced[#synced + 1] = index return true end
host:underlineWeReadPassage({ passage = long, chapter_uid = 2, range = "10-60" })
expect(saved[1] and saved[1].selected.pos0 == "s0" and saved[1].selected.pos1 == "e1"
    and saved[1].selected.text == long and not saved[1].extend, "passage saved exactly, end after start")
expect(synced[1] == 7 and toasts[#toasts] == "Underlined", "underline synced")
host:underlineWeReadPassage({ passage = "找不到的句子", chapter_uid = 2 })
expect(#saved == 1 and toasts[#toasts] == "Passage not found in this chapter", "not found: nothing saved")
local thought_dialogs = {}
host.showWeReadThoughtDialog = function(_self, hl) thought_dialogs[#thought_dialogs + 1] = hl.selected_text end
host:writeWeReadThoughtOnPassage({ passage = long, chapter_uid = 2 })
expect(thought_dialogs[1] and thought_dialogs[1].pos0 == "s0" and thought_dialogs[1].pos1 == "e1",
    "thought dialog on the passage")
print(("friend_thoughts_spec: %d checks"):format(checks))
