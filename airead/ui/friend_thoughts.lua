--[[--
Friend thoughts and popular highlights for WeRead books (plugin mixin), closed-source
style: the reader toolbar's compass opens a "书友互动" hub with 本章书友想法, 热门划线,
书评 and 书籍详情. All requests are reads: /book/underlines + /book/readreviews,
/web/review/single and /book/bestbookmarks. Pages: airead.ui.app.*_page.
]]

local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local ThoughtsModel = require("airead.lib.app.thoughts_model")
local PluginUtil = require("airead.lib.plugin_util")
local logger = require("airead.lib.logger")

local _ = PluginUtil.tr
local T = PluginUtil.T

local M = {}

local NETWORK_DELAY = 0.2 -- let the page paint its loading state first
local MORE_COUNT = 20

--- { book_id, chapter_uid } of the open WeRead chapter, or nil + a message.
function M:friendThoughtsContext(need_chapter)
    if not self:isNetworkConnected() then return nil, _("Network is not connected") end
    local book_id = self._chrome_book_id
    local chapter_uid = self.chromeChapterUid and self:chromeChapterUid() or nil
    if not book_id or (need_chapter and not chapter_uid) then
        return nil, _("Friend thoughts need a WeRead chapter")
    end
    return { book_id = tostring(book_id), chapter_uid = chapter_uid }
end

function M:loadChapterThoughts(view)
    local ctx, err = self:friendThoughtsContext(true)
    if not ctx then
        UIManager:nextTick(function() view:setCards({}, err) end)
        return
    end
    UIManager:scheduleIn(NETWORK_DELAY, function()
        local ok, underlines, reason = self.client:get_chapter_underlines(ctx.book_id, ctx.chapter_uid)
        if not ok then
            logger.warn("friend thoughts: underlines failed:", tostring(reason))
            view:setCards(nil, _("Could not load friend thoughts"))
            return
        end
        local reviews_ok, reviews = self.client:get_chapter_reviews(ctx.book_id, ctx.chapter_uid,
            ThoughtsModel.ranges(underlines))
        view:setCards(ThoughtsModel.chapter_cards(underlines, reviews_ok and reviews or nil))
    end)
end

--- Fetch the next thoughts of view.card (a passage) and append the new ones.
function M:loadMoreRangeThoughts(view)
    local card = view.card
    local ctx = self:friendThoughtsContext(true)
    if not ctx then
        card.has_more = false
        UIManager:nextTick(function() view:moreLoaded() end)
        return
    end
    UIManager:scheduleIn(NETWORK_DELAY, function()
        local ok, result = self.client:get_chapter_reviews_batch(ctx.book_id, ctx.chapter_uid, {
            { range = card.range, maxIdx = card.max_idx or 0, count = MORE_COUNT, synckey = 0 },
        })
        local entry = ok and type(result) == "table" and type(result.reviews) == "table" and result.reviews[1] or nil
        local added = 0
        if entry then
            local seen = {}
            for _i, item in ipairs(card.items) do if item.review_id then seen[item.review_id] = true end end
            for _i, page_review in ipairs(type(entry.pageReviews) == "table" and entry.pageReviews or {}) do
                local item = ThoughtsModel.item(page_review)
                if not (item.review_id and seen[item.review_id]) then
                    card.items[#card.items + 1] = item
                    added = added + 1
                    if item.review_id then seen[item.review_id] = true end
                end
            end
            card.max_idx = tonumber(entry.maxIdx) or card.max_idx
        end
        card.has_more = added > 0 and entry ~= nil and (entry.hasMore == true or tonumber(entry.hasMore) == 1)
        view:moreLoaded()
    end)
end

function M:loadThoughtDetail(view)
    local review_id = view.item and view.item.review_id
    if not review_id or not self:isNetworkConnected() then
        UIManager:nextTick(function() view:setDetail(nil, _("Network is not connected")) end)
        return
    end
    UIManager:scheduleIn(NETWORK_DELAY, function()
        local ok, single, reason = self.client:get_review_comments(review_id, 20)
        if ok then
            view:setDetail(ThoughtsModel.detail(single))
        else
            logger.warn("friend thoughts: detail failed:", tostring(reason))
            view:setDetail(nil, _("Could not load comments"))
        end
    end)
end

function M:loadHotHighlights(view)
    local ctx, err = self:friendThoughtsContext(false)
    if not ctx then
        UIManager:nextTick(function() view:setHot(nil, err) end)
        return
    end
    UIManager:scheduleIn(NETWORK_DELAY, function()
        local ok, best = pcall(self.client.gateway, self.client, "/book/bestbookmarks",
            { bookId = ctx.book_id, chapterUid = 0 })
        if ok then
            view:setHot(ThoughtsModel.hot(best))
        else
            logger.warn("friend thoughts: popular highlights failed:", tostring(best))
            view:setHot(nil, _("Could not load popular highlights"))
        end
    end)
end

------------------------------------------------------------------------------
-- Navigation

--- Reader toolbar compass: the 书友互动 hub as a full-screen secondary page.
function M:chromeShowDiscover()
    local shell
    local hub = require("airead.ui.app.list_page"):new(_("Book community"), {
        { title = _("My notes"), subtitle = _("Highlights, thoughts and bookmarks in this book"),
            callback = function() shell:push(require("airead.ui.app.notes_page"):new(self)) end },
        { title = _("Chapter friend thoughts"), subtitle = _("See what other readers think of this chapter"),
            callback = function() shell:push(require("airead.ui.app.chapter_thoughts_page"):new(self)) end },
        { title = _("Popular highlights"), subtitle = _("The most highlighted passages of this book"),
            callback = function() self:showHotHighlights(shell) end },
        { title = _("Book reviews"), subtitle = _("What readers say about this book"),
            callback = function()
                shell:close()
                self:chromeShowReviews()
            end },
        { title = _("Book details"), subtitle = _("Introduction, rating and more"),
            callback = function()
                shell:close()
                self:chromeShowDetails()
            end },
    })
    shell = require("airead.ui.app.shell"):new{
        tabs = { { name = "discover", view = hub } },
        secondary_root = true,
        hide_status = true,
    }
    UIManager:show(shell)
    return shell
end

function M:showHotHighlights(shell)
    shell:push(require("airead.ui.app.hot_highlights_page"):new(self))
end

function M:openRangeThoughts(shell, card)
    shell:push(require("airead.ui.app.range_thoughts_page"):new(self, card))
end

function M:openThoughtDetail(shell, item)
    shell:push(require("airead.ui.app.thought_detail_page"):new(self, item))
end

--- ♡ on a thought detail: toggle my like (shown at once, sent through the write queue).
function M:toggleThoughtLike(view)
    local detail = view.detail
    local review_id = detail and detail.review_id or (view.item and view.item.review_id)
    if not detail or not review_id then return end
    detail.liked = not detail.liked
    detail.likes = math.max(0, (detail.likes or 0) + (detail.liked and 1 or -1))
    self:likeWeReadThought(review_id, detail.liked)
    if view.shell then view.shell:refresh() end
end

--- 💬 on a thought detail: write a comment (shown at once, sent through the write queue).
function M:promptThoughtComment(view)
    local detail = view.detail
    local review_id = detail and detail.review_id or (view.item and view.item.review_id)
    if not detail or not review_id then return end
    self:showAppTextInput{
        title = _("Comment"),
        ok_text = _("Send"),
        callback = function(text)
            text = text and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if text == "" then return end
            self:commentWeReadThought(review_id, text)
            local name = self.appAccountName and self:appAccountName() or _("Me")
            table.insert(detail.comments, 1, {
                author = name, initial = ThoughtsModel.initial(name), content = text, date = os.date("%Y/%m/%d"),
            })
            detail.comments_count = (detail.comments_count or 0) + 1
            if view.shell then view.shell:refresh() end
        end,
    }
end

------------------------------------------------------------------------------
-- 定位原文: jump to a passage (热门划线, a thought's quote). In another chapter file the
-- chapter is opened first and the jump happens once it is ready.

local PendingJump = nil

local function search_probe(text, max_chars)
    local first_line = tostring(text or ""):gsub("^%s+", ""):match("^[^\n]*") or ""
    local index, seen = 1, 0
    while index <= #first_line and seen < max_chars do
        local byte = first_line:byte(index)
        index = index + (byte < 128 and 1 or byte < 224 and 2 or byte < 240 and 3 or 4)
        seen = seen + 1
    end
    return first_line:sub(1, index - 1)
end

--- 0..1 position of a WeRead range in its chapter (from the cached chapter source), or nil.
function M:passageHint(chapter_uid, range)
    local start = tonumber(tostring(range or ""):match("^(%d+)"))
    if not start or not self.weReadAnnotationStore or not self._chrome_book_id then return nil end
    local uid = chapter_uid or (self.chromeChapterUid and self:chromeChapterUid())
    local ok, spans = pcall(function()
        return self:weReadAnnotationStore():get(tostring(self._chrome_book_id), "original", tostring(uid))
    end)
    if not ok or type(spans) ~= "table" or #spans == 0 then return nil end
    local total = tonumber(spans[#spans][2])
    return total and total > 0 and math.min(1, start / total) or nil
end

--- XPointer of the passage in the open document, or nil: a long probe first (short as a
-- fallback); among several matches the one nearest `hint` (0..1) wins.
function M:findWeReadPassage(text, hint)
    local doc = self.ui.document
    for _i, size in ipairs({ 30, 8 }) do
        local probe = search_probe(text, size)
        if probe ~= "" then
            -- findAllText searches the whole document (findText only a window of pages).
            local ok, results = pcall(doc.findAllText, doc, probe, true, 0, 20, false)
            if ok and type(results) == "table" and #results > 0 then
                if not hint or #results == 1 or not doc.getPageFromXPointer then return results[1].start end
                local count = math.max(1, (doc:getPageCount() or 1) - 1)
                local best, best_distance
                for _j, result in ipairs(results) do
                    local page_ok, page = pcall(doc.getPageFromXPointer, doc, result.start)
                    local distance = page_ok and page and math.abs((page - 1) / count - hint) or math.huge
                    if not best or distance < best_distance then best, best_distance = result.start, distance end
                end
                return best
            end
        end
    end
    return nil
end

-- Last `max_chars` characters of the passage's last line (UTF-8 aware), to find its end.
local function tail_probe(text, max_chars)
    local last_line = tostring(text or ""):gsub("%s+$", ""):match("([^\n]*)$") or ""
    local starts, index = {}, 1
    while index <= #last_line do
        starts[#starts + 1] = index
        local byte = last_line:byte(index)
        index = index + (byte < 128 and 1 or byte < 224 and 2 or byte < 240 and 3 or 4)
    end
    return last_line:sub(starts[math.max(1, #starts - max_chars + 1)] or 1)
end

--- Start and end xpointers of `text` in the open document (the occurrence nearest `hint`).
function M:findWeReadPassageRange(text, hint)
    local start = self:findWeReadPassage(text, hint)
    if not start then return nil end
    local doc = self.ui.document
    local ok, results = pcall(doc.findAllText, doc, tail_probe(text, 30), true, 0, 20, false)
    if not ok or type(results) ~= "table" then return nil end
    for _i, result in ipairs(results) do
        local finish = result["end"]
        if finish and (not doc.compareXPointers or doc:compareXPointers(start, finish) == 1) then
            return start, finish
        end
    end
    return nil
end

--- Select the passage of a 书友想法 card in the open chapter (KOReader's highlight module).
function M:selectWeReadPassage(card)
    local passage = card and card.passage or ""
    local start, finish = self:findWeReadPassageRange(passage,
        self:passageHint(card and card.chapter_uid, card and card.range))
    local hl = self.ui and self.ui.highlight
    if not (start and finish and hl) then
        require("airead.ui.app.widgets").toast(_("Passage not found in this chapter"))
        return nil
    end
    hl.selected_text = { text = passage, pos0 = start, pos1 = finish }
    return hl
end

--- 划线 on the 书友想法 list: the passage becomes my highlight, synced like any other.
function M:underlineWeReadPassage(card)
    local hl = self:selectWeReadPassage(card)
    if not hl then return false end
    local index = hl:saveHighlight() -- exactly the passage, not extended to sentences
    hl:clear()
    if index and self.syncWeReadHighlight then self:syncWeReadHighlight(index) end
    require("airead.ui.app.widgets").toast(_("Underlined"))
    return true
end

--- 写想法 on the 书友想法 list: the thought dialog for the passage.
function M:writeWeReadThoughtOnPassage(card)
    local hl = self:selectWeReadPassage(card)
    if hl then self:showWeReadThoughtDialog(hl) end
end

function M:jumpToWeReadPassage(chapter_uid, text, range)
    local current = self.chromeChapterUid and self:chromeChapterUid()
    if chapter_uid and current and tonumber(chapter_uid) ~= tonumber(current) then
        local record = self:chromeBook()
        local chapters = record and self:ensureChaptersLoaded(record) or {}
        for _i, chapter in ipairs(type(chapters) == "table" and chapters or {}) do
            if tonumber(chapter.chapterUid) == tonumber(chapter_uid) then
                PendingJump = { book_id = tostring(self._chrome_book_id), chapter_uid = tostring(chapter_uid),
                    text = text, range = range }
                self:appOpenChapterNow(record, chapter)
                return true
            end
        end
    end
    local xpointer = self:findWeReadPassage(text, self:passageHint(chapter_uid, range))
    if not xpointer then
        require("airead.ui.app.widgets").toast(_("Passage not found in this chapter"))
        return false
    end
    if self.ui.link then self.ui.link:addCurrentLocationToStack() end
    self.ui:handleEvent(Event:new("GotoXPointer", xpointer, xpointer))
    return true
end

--- Called when a WeRead chapter is ready: finish a jump started from another chapter.
function M:consumeWeReadPendingJump()
    local jump = PendingJump
    if not jump or jump.book_id ~= tostring(self._chrome_book_id) then return end
    if self.chromeChapterUid and jump.chapter_uid ~= tostring(self:chromeChapterUid()) then return end
    PendingJump = nil
    UIManager:scheduleIn(0.5, function()
        local xpointer = self:findWeReadPassage(jump.text, self:passageHint(jump.chapter_uid, jump.range))
        if xpointer then self.ui:handleEvent(Event:new("GotoXPointer", xpointer, xpointer)) end
    end)
end

function M:jumpToHotHighlight(shell, item)
    if shell then shell:close() end
    self:jumpToWeReadPassage(item.chapter_uid, item.text, item.range)
end

function M:jumpToThoughtPassage(shell, view)
    local detail, item = view.detail or {}, view.item or {}
    local passage = detail.passage ~= "" and detail.passage or item.passage
    if not passage or passage == "" then return end
    if shell then shell:close() end
    self:jumpToWeReadPassage(detail.chapter_uid or item.chapter_uid, passage, detail.range or item.range)
end

function M:showThoughtFullText(text)
    UIManager:show(require("ui/widget/textviewer"):new{ title = _("Thought"), text = text or "" })
end

function M:showHighlightText(item)
    local title = item.chapter_title ~= "" and item.chapter_title or _("Popular highlights")
    UIManager:show(require("ui/widget/textviewer"):new{
        title = title,
        text = (item.text or "") .. "\n\n" .. T(_("%1 people highlighted"), item.people),
    })
end

------------------------------------------------------------------------------
-- Show / hide friend thoughts (the dotted underlines in the text)

function M:friendThoughtsShown()
    local cache = self.settings:get("cache", {})
    return type(cache) ~= "table" or cache.show_annotations ~= false
end

--- Flip the setting, return to the text and confirm with a toast (closed-source behaviour).
function M:toggleFriendThoughts(shell)
    local was_shown = self:friendThoughtsShown()
    local cache = self.settings:get("cache", {})
    if type(cache) ~= "table" then cache = {} end
    cache.show_annotations = not was_shown
    self.settings:set("cache", cache)
    self.settings:flush()
    if was_shown then
        require("airead.ui.thought_popup").closeVisible()
        self._thought_popup_open = nil
    end
    if shell then shell:close() end
    if self.applyAnnotationVisibility then self:applyAnnotationVisibility() end
    if not was_shown and self.ensureAnnotationDisplay then
        -- Nothing downloaded yet: let the annotation flow fetch it (as the menu toggle does).
        local context = self._annotation_context
        local summary = context and self._annotationSummary and self:_annotationSummary(context)
        if not summary or summary.chapters == 0 then self:ensureAnnotationDisplay() end
    end
    require("airead.ui.app.widgets").toast(was_shown and _("Friend thoughts hidden") or _("Friend thoughts shown"))
end

return M
