--[[--
笔记 page model: the book's KOReader annotations as closed-source note rows, in book
order: chapter, type label (书签 / 划线 / 私密想法 / 公开想法), text, quoted passage for
thoughts, and the position to jump to. Labels are i18n keys (translated by the page).
]]

local NotesModel = {}

local function one_line(text)
    return (tostring(text or ""):gsub("%s*\n%s*", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function local_id(item)
    return tostring(item.datetime or "") .. "|" .. tostring(item.pos0 or "")
end

--- opts = { only_bookmarks = bool, privacy = function(local_id) -> false for public thoughts }
function NotesModel.items(annotations, opts)
    opts = opts or {}
    local rows = {}
    for _i, item in ipairs(type(annotations) == "table" and annotations or {}) do
        local kind
        if not item.pos0 then
            kind = "bookmark"
        elseif item.note and item.note ~= "" then
            kind = "thought"
        else
            kind = "highlight"
        end
        if not opts.only_bookmarks or kind == "bookmark" then
            local row = {
                kind = kind,
                chapter = item.chapter or "",
                position = item.pos0 or item.page,
                local_id = local_id(item),
            }
            if kind == "bookmark" then
                row.label, row.text = "Bookmark", ""
            elseif kind == "highlight" then
                row.label, row.text = "Highlight", one_line(item.text)
            else
                local public = opts.privacy and opts.privacy(row.local_id) == false
                row.label = public and "Public thought" or "Private thought"
                row.text, row.quote = one_line(item.note), one_line(item.text)
            end
            rows[#rows + 1] = row
        end
    end
    return rows
end

local function range_start(range)
    return tonumber(tostring(range or ""):match("^(%d+)")) or 0
end

--- Notes made in the WeRead app, as note rows in book order (read-only): the underlines of
-- gateway /book/bookmarklist and the thoughts on passages of /review/list/mine (book reviews
-- without a passage are not notes). Each row says where it is: chapter_uid, start (UTF-16
-- offset in the chapter) and anchor, the text to look for there. `catalog` (the book's chapters)
-- names and orders the chapters the answers leave out.
function NotesModel.cloud_rows(marks, reviews, catalog)
    local titles, order = {}, {}
    local function learn(list)
        for _i, chapter in ipairs(type(list) == "table" and list or {}) do
            local uid = tostring(chapter.chapterUid or "")
            titles[uid] = titles[uid] or chapter.title
            order[uid] = order[uid] or tonumber(chapter.chapterIdx)
        end
    end
    learn(type(marks) == "table" and marks.chapters or nil)
    learn(catalog)
    local rows = {}
    for _i, mark in ipairs(type(marks) == "table" and type(marks.updated) == "table" and marks.updated or {}) do
        local uid = tostring(mark.chapterUid or "")
        if uid ~= "" and type(mark.markText) == "string" and mark.markText ~= "" then
            order[uid] = order[uid] or tonumber(mark.chapterIdx)
            rows[#rows + 1] = {
                kind = "highlight", label = "Highlight", cloud = true, id = mark.bookmarkId,
                chapter_uid = mark.chapterUid, start = range_start(mark.range),
                text = one_line(mark.markText), anchor = one_line(mark.markText),
            }
        end
    end
    for _i, entry in ipairs(type(reviews) == "table" and type(reviews.reviews) == "table" and reviews.reviews or {}) do
        local review = type(entry) == "table" and (entry.review or entry) or {}
        local uid = tostring(review.chapterUid or "")
        local passage = one_line(review.abstract)
        if uid ~= "" and passage ~= "" then
            titles[uid] = titles[uid] or review.chapterName
            local private = review.isPrivate == 1 or review.isPrivate == true
            rows[#rows + 1] = {
                kind = "thought", label = private and "Private thought" or "Public thought", cloud = true,
                id = review.reviewId, chapter_uid = review.chapterUid, start = range_start(review.range),
                text = one_line(review.content), quote = passage, anchor = passage,
            }
        end
    end
    for _i, row in ipairs(rows) do
        local uid = tostring(row.chapter_uid)
        row.chapter = titles[uid] or ""
        row.chapter_order = order[uid] or math.huge
    end
    table.sort(rows, function(a, b)
        if a.chapter_order ~= b.chapter_order then return a.chapter_order < b.chapter_order end
        if a.start ~= b.start then return a.start < b.start end
        return tostring(a.id) < tostring(b.id)
    end)
    return rows
end

--- This device's note rows and those from the WeRead app in one list. A note made here (and
-- synced up) is listed once; a chapter's notes from the app follow those made here, chapters
-- in `chapter_titles` order (others last, as they come).
function NotesModel.merge(local_rows, cloud_rows, chapter_titles)
    local here = {}
    for _i, row in ipairs(local_rows or {}) do
        here[(row.chapter or "") .. "\0" .. (row.text or "")] = true
    end
    local rank = {}
    for index, title in ipairs(chapter_titles or {}) do rank[title] = rank[title] or index end
    local entries = {}
    local function add(row, group)
        local position = rank[row.chapter or ""] or math.huge
        entries[#entries + 1] = { row = row, chapter = position, group = group, seq = #entries }
    end
    for _i, row in ipairs(local_rows or {}) do add(row, 0) end
    for _i, row in ipairs(cloud_rows or {}) do
        if not here[(row.chapter or "") .. "\0" .. (row.text or "")] then add(row, 1) end
    end
    table.sort(entries, function(a, b)
        if a.chapter ~= b.chapter then return a.chapter < b.chapter end
        if a.group ~= b.group then return a.group < b.group end
        return a.seq < b.seq
    end)
    local rows = {}
    for index, entry in ipairs(entries) do rows[index] = entry.row end
    return rows
end

local function fill(template, ...)
    local args = { ... }
    return (template:gsub("%%(%d)", function(index) return tostring(args[tonumber(index)]) end))
end

--- "已读 10% · 4 条笔记 · 阅读 97 分钟"; tr translates the template (identity by default).
function NotesModel.stats(percent_text, count, minutes, tr)
    tr = tr or function(text) return text end
    if minutes then
        return fill(tr("Read %1 · %2 notes · %3 min read"), percent_text, count, minutes)
    end
    return fill(tr("Read %1 · %2 notes"), percent_text, count)
end

return NotesModel
