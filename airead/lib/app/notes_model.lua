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
