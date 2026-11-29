--[[--
目录 (closed-source style): the book title with 「↓ 去底部」, a 搜索目录 box, then one row per
chapter, indented by level, with ∨ / › in front of chapters that have sub-chapters
(tap to collapse / expand) and ● on the current chapter. Paged; it opens on the page
that shows the current chapter. The bottom bar adds a bookmark icon (bookmarks list).

host: weReadTocEntries() -> entries (airead.lib.app.toc_model), weReadTocTitle(),
      jumpToWeReadTocEntry(shell, entry), showWeReadBookmarks(), showAppTextInput(opts)
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local PluginUtil = require("airead.lib.plugin_util")
local TocModel = require("airead.lib.app.toc_model")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local T = PluginUtil.T
local px = Theme.px

-- Design units; proportions from the closed-source video (z01-toc, scaled to 1072 px).
local ROW_H = Theme.ref(95)  -- rows 97 px apart with the 2 px rule
local SEARCH_H = Theme.ref(78)
local GUTTER = Theme.ref(94) -- chevron column: top-level titles start 94 px in
local INDENT = Theme.ref(30) -- per level below the top one
local CHEVRON = Theme.ref(55) -- the "∨" is 50 px wide

local TocPage = {}
TocPage.__index = TocPage

function TocPage:new(host)
    return setmetatable({ host = host, page = 1, page_count = 1, collapsed = {}, keyword = nil,
        entries = host:weReadTocEntries(), open_on_current = true }, self)
end

function TocPage:pageCount() return self.page_count end
function TocPage:setPage(page) self.page = page end
function TocPage:onShow(shell) self.shell = shell end

function TocPage:refresh()
    if self.shell then self.shell:refresh("ui") end
end

function TocPage:toggle(index)
    self.collapsed[index] = not self.collapsed[index] or nil
    self:refresh()
end

function TocPage:goBottom()
    self.page = self.page_count
    self:refresh()
end

function TocPage:editKeyword()
    self.host:showAppTextInput{
        title = _("Search TOC"),
        text = self.keyword or "",
        hint = _("Chapter title"),
        clear_text = self.keyword and _("Clear") or nil,
        callback = function(text)
            text = text and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            self.keyword = text ~= "" and text or nil
            self.page = 1
            self:refresh()
        end,
    }
end

--- Bookmark icon left of the page pill: close the 目录 and list the bookmarks.
function TocPage:bottomExtra(_shell)
    return W.tappable(W.icon("bookmark", 28), function()
        if self.shell then self.shell:close() end
        self.host:showWeReadBookmarks()
    end)
end

local function search_box(width, keyword, callback)
    local h, stroke = px(SEARCH_H), px(Theme.pill_border)
    local label = keyword and T(_("Search TOC: %1"), keyword) or _("Search TOC")
    return W.tappable(FrameContainer:new{
        bordersize = stroke,
        radius = 0,
        padding = 0,
        margin = 0,
        background = Theme.white,
        CenterContainer:new{
            dimen = Geom:new{ w = width - 2 * stroke, h = h - 2 * stroke },
            W.text(label, Theme.font_sub, { bold = true, max_width = width - px(24) }),
        },
    }, callback)
end

function TocPage:row(width, row)
    local h = px(ROW_H)
    local gutter
    if row.has_children then
        gutter = W.tappable(LeftContainer:new{
            dimen = Geom:new{ w = px(GUTTER), h = h },
            HorizontalGroup:new{
                align = "center",
                W.hspace(Theme.ref(14)),
                W.icon(row.expanded and "chevron-down" or "chevron-right", CHEVRON),
            },
        }, function() self:toggle(row.index) end)
    else
        gutter = W.hspace(GUTTER)
    end
    local indent = px(row.depth * INDENT)
    local title_w = width - px(GUTTER) - indent
    local label = (row.entry.current and "● " or "") .. row.entry.title
    local title = W.tappable(LeftContainer:new{
        dimen = Geom:new{ w = title_w, h = h },
        W.text(label, Theme.font_body, { bold = row.entry.current, max_width = title_w - px(8) }),
    }, function() self.host:jumpToWeReadTocEntry(self.shell, row.entry) end)
    return VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{ align = "center", gutter, W.hspace(row.depth * INDENT), title },
        W.hline(width, Theme.light),
    }
end

function TocPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(28),
        W.spread(inner,
            W.text(self.host:weReadTocTitle(), Theme.font_page_title, { bold = true, max_width = math.floor(inner * 0.7) }),
            -- "↓ 去底部" sits a little below the title's centre line.
            W.tappable(VerticalGroup:new{
                align = "left",
                W.vspace(Theme.ref(16)),
                HorizontalGroup:new{
                    align = "center",
                    W.text("↓", Theme.font_body),
                    W.hspace(Theme.ref(10)),
                    W.text(_("Go to bottom"), Theme.font_body),
                    W.hspace(Theme.ref(31)),
                },
            }, function() self:goBottom() end)),
        W.vspace(Theme.ref(41)),
        search_box(inner, self.keyword, function() self:editKeyword() end),
        W.vspace(Theme.ref(24)),
        W.hline(inner, Theme.light),
    }
    local rows = TocModel.rows(self.entries, { collapsed = self.collapsed, keyword = self.keyword })
    local row_h = px(ROW_H) + W.hline(inner, Theme.light):getSize().h
    local per_page = math.max(1, math.floor((height - header:getSize().h) / row_h))
    self.page_count = math.max(1, math.ceil(#rows / per_page))
    if self.open_on_current then
        self.open_on_current = false
        self.page = TocModel.current_page(rows, per_page)
    end
    self.page = math.max(1, math.min(self.page, self.page_count))

    local body = VerticalGroup:new{ align = "left", header }
    if #rows == 0 then
        body[#body + 1] = W.vspace(24)
        body[#body + 1] = W.text(self.keyword and _("No matching chapters") or _("This book has no table of contents"),
            Theme.font_body, { color = Theme.gray })
    end
    for index = (self.page - 1) * per_page + 1, math.min(#rows, self.page * per_page) do
        body[#body + 1] = self:row(inner, rows[index])
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return TocPage
