--[[--
笔记 (closed-source style): "笔记" with 仅显示书签 / 显示全部 on the right, the book title,
"已读 10% · 4 条笔记 · 阅读 97 分钟", then note rows (chapter, type label, text, quoted
passage for thoughts), paged. Tap a row to jump there (「‹ 返回原进度」 brings you back).
Sizes from the closed-source video (1.0.0): 46 px title, 45 px book title, bold 36 px
summary; rows: bold 29 px chapter, 23 px type label, 31 px text, 27 px passage, all black.

host: weReadNoteRows(only_bookmarks) -> rows (airead.lib.app.notes_model), weReadNotesHeader()
      -> { title, stats }, jumpToWeReadNote(shell, row)
]]

local HorizontalGroup = require("ui/widget/horizontalgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local PluginUtil = require("airead.lib.plugin_util")
local Theme = require("airead.ui.app.theme")
local TW = require("airead.ui.app.thought_widgets")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local px = Theme.px

local NotesPage = {}
NotesPage.__index = NotesPage

function NotesPage:new(host)
    return setmetatable({ host = host, page = 1, page_count = 1, only_bookmarks = false }, self)
end

function NotesPage:pageCount() return self.page_count end
function NotesPage:setPage(page) self.page = page end
function NotesPage:onShow(shell)
    self.shell = shell
    -- Notes made in the WeRead app arrive in the background; the page shows them when they do.
    if self.host.weReadNotesRefresh then
        self.host:weReadNotesRefresh(function()
            if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
        end)
    end
end

local function note_row(width, row, callback)
    local group = VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(15)),
        W.spread(width, W.text(row.chapter ~= "" and row.chapter or " ", Theme.ref(29), { bold = true,
            max_width = math.floor(width * 0.7) }), W.text(_(row.label), Theme.ref(23))),
    }
    if row.text ~= "" then
        group[#group + 1] = W.vspace(Theme.ref(28))
        group[#group + 1] = TW.clippedText(row.text, width, Theme.font_body, 2)
    end
    if row.quote and row.quote ~= "" then
        group[#group + 1] = W.vspace(Theme.ref(48))
        group[#group + 1] = TW.clippedText("「" .. row.quote .. "」", width, Theme.ref(27), 1)
    end
    group[#group + 1] = W.vspace(Theme.ref(row.text ~= "" and 36 or 20))
    group[#group + 1] = W.hline(width, Theme.light)
    return W.tappable(group, callback)
end

function NotesPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local header_info = self.host:weReadNotesHeader()
    -- The toggle stops 47 px before the right margin, as in the video.
    local toggle = W.tappable(HorizontalGroup:new{
            W.text(self.only_bookmarks and _("Show all") or _("Bookmarks only"), Theme.font_body),
            W.hspace(Theme.ref(47)),
        },
        function()
            self.only_bookmarks = not self.only_bookmarks
            self.page = 1
            if self.shell then self.shell:refresh() end
        end)
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(43)),
        W.spread(inner, W.text(_("Notes"), Theme.font_page_title, { bold = true }), toggle),
        W.vspace(Theme.ref(33)),
        W.text(header_info.title or "", Theme.ref(45), { bold = true, max_width = inner }),
        W.vspace(Theme.ref(10)),
        W.text(header_info.stats or "", Theme.ref(36), { bold = true, max_width = inner }),
        W.vspace(Theme.ref(19)),
        W.hline(inner, Theme.light),
    }
    local body = VerticalGroup:new{ align = "left", header }
    local rows = self.host:weReadNoteRows(self.only_bookmarks)
    if #rows == 0 then
        body[#body + 1] = W.vspace(24)
        body[#body + 1] = W.text(self.only_bookmarks and _("No bookmarks yet") or _("No notes yet"), Theme.font_body,
            { color = Theme.gray })
        self.page, self.page_count = 1, 1
    else
        -- Rows differ in height (bookmarks are short): fill pages greedily.
        local pages, current, used, capacity = {}, {}, 0, height - header:getSize().h
        for _i, row in ipairs(rows) do
            local widget = note_row(inner, row, function() self.host:jumpToWeReadNote(self.shell, row) end)
            local h = widget:getSize().h
            if #current > 0 and used + h > capacity then
                pages[#pages + 1] = current
                current, used = {}, 0
            end
            current[#current + 1] = widget
            used = used + h
        end
        pages[#pages + 1] = current
        self.page_count = #pages
        self.page = math.max(1, math.min(self.page, self.page_count))
        for _i, widget in ipairs(pages[self.page]) do body[#body + 1] = widget end
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return NotesPage
