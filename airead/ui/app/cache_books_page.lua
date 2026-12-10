--[[--
清理缓存 → 选择书籍: the downloaded books, the largest first, each with its size and when it was
last read. Tap a book to choose it (a book with notes or reading progress not synced yet cannot
be chosen); 「清理」 in the bottom bar asks, then clears the chosen books. 「全选」 chooses every
book that can be cleared.

host: appCacheBooks() -> rows (airead.lib.app.cache_model.book_rows), clearAppCacheBooks(ids)
]]

local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local CacheModel = require("airead.lib.app.cache_model")
local PluginUtil = require("airead.lib.plugin_util")
local ShelfModel = require("airead.lib.app.shelf_model")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local T = PluginUtil.T
local px = Theme.px

local CHECK_SIZE = Theme.ref(34)
local ROW_PAD = Theme.ref(22)      -- above and below a book's two lines
local LINE_GAP = Theme.ref(8)
local TITLE_SIZE = Theme.ref(34)
local SUB_SIZE = Theme.ref(27)

local CacheBooksPage = {}
CacheBooksPage.__index = CacheBooksPage

function CacheBooksPage:new(host)
    return setmetatable({ host = host, page = 1, page_count = 1, per_page = 6, selected = {} }, self)
end

function CacheBooksPage:onShow(shell)
    self.shell = shell
    self.rows = self.host:appCacheBooks()
end

function CacheBooksPage:pageCount() return self.page_count end
function CacheBooksPage:setPage(page) self.page = page end

function CacheBooksPage:refresh()
    if self.shell then self.shell:refresh("ui") end
end

function CacheBooksPage:chosen()
    return CacheModel.selection(self.rows or {}, self.selected)
end

function CacheBooksPage:toggle(row)
    if row.protected then
        W.toast(_("This book has notes or reading progress not synced yet"))
        return
    end
    self.selected[row.book_id] = not self.selected[row.book_id] or nil
    self:refresh()
end

--- 全选 / 取消全选: every book that can be cleared.
function CacheBooksPage:toggleAll()
    local all = self:allChosen()
    self.selected = {}
    if not all then
        for _i, row in ipairs(self.rows or {}) do
            if not row.protected then self.selected[row.book_id] = true end
        end
    end
    self:refresh()
end

function CacheBooksPage:allChosen()
    local total, chosen = 0, self:chosen().count
    for _i, row in ipairs(self.rows or {}) do
        if not row.protected then total = total + 1 end
    end
    return total > 0 and chosen == total
end

function CacheBooksPage:clear()
    local chosen = self:chosen()
    if chosen.count == 0 then return end
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = T(_("Clear the %1 chosen books (%2)? Their downloads and cached notes data will be deleted."),
            chosen.count, CacheModel.size_text(chosen.size)),
        ok_text = _("Clean up"),
        ok_callback = function()
            self.host:clearAppCacheBooks(chosen.ids)
            self.selected = {}
            self.rows = self.host:appCacheBooks()
            self:refresh()
        end,
    })
end

local function last_read_text(row)
    if row.protected then return _("Notes or reading progress not synced yet") end
    if not row.last_read then return _("Last read: unknown") end
    return T(_("Last read: %1"), os.date("%Y-%m-%d", row.last_read))
end

function CacheBooksPage:entry(row, width)
    local chosen = self.selected[row.book_id] == true
    local mark = row.protected and W.hspace(CHECK_SIZE) or W.icon(chosen and "check-filled" or "check-empty", CHECK_SIZE)
    local size = W.text(CacheModel.size_text(row.size), SUB_SIZE + 2, { bold = true })
    local text_w = width - px(CHECK_SIZE) - px(Theme.ref(24)) - size:getSize().w - px(Theme.ref(24))
    local lines = VerticalGroup:new{
        align = "left",
        W.text(row.title, TITLE_SIZE, { bold = true, max_width = text_w,
            color = row.protected and Theme.gray or nil }),
        W.vspace(LINE_GAP),
        W.text(last_read_text(row), SUB_SIZE, { color = Theme.gray, max_width = text_w }),
    }
    local h = lines:getSize().h + 2 * px(ROW_PAD)
    local left = HorizontalGroup:new{ align = "center", mark, W.hspace(Theme.ref(24)), lines }
    local line = W.spread(width, left, size, h)
    return W.tappable(VerticalGroup:new{ align = "left", line, W.hline(width, Theme.light) },
        function() self:toggle(row) end)
end

-- 「全选」 / 「取消全选」 right after "←".
function CacheBooksPage:bottomLeft()
    local any
    for _i, row in ipairs(self.rows or {}) do
        if not row.protected then any = true break end
    end
    if not any then return nil end
    return HorizontalGroup:new{
        align = "center",
        W.hspace(Theme.ref(30)),
        W.tappable(W.text(self:allChosen() and _("Deselect all") or _("Select all"), Theme.font_action, { bold = true }),
            function() self:toggleAll() end),
    }
end

-- 「清理」 next to the page pill, gray while nothing is chosen.
function CacheBooksPage:bottomExtra()
    local chosen = self:chosen()
    return W.pillButton(chosen.count > 0 and T(_("Clean up (%1)"), chosen.count) or _("Clean up"),
        function() self:clear() end,
        { height = Theme.ref(64), size = Theme.ref(29), disabled = chosen.count == 0 })
end

function CacheBooksPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local chosen = self:chosen()
    -- Measured apart: a VerticalGroup keeps its first measured layout, entries come later.
    local header = VerticalGroup:new{
        align = "left",
        W.pageTitle(inner, _("Choose books to clear")),
        W.text(T(_("%1 chosen · %2"), chosen.count, CacheModel.size_text(chosen.size)), SUB_SIZE,
            { color = Theme.gray, max_width = inner }),
        W.vspace(Theme.ref(12)),
        W.hline(inner, Theme.light),
    }
    local header_h = header:getSize().h
    local body = VerticalGroup:new{ align = "left", header }
    local rows = self.rows or {}
    if #rows == 0 then
        self.page, self.page_count = 1, 1
        body[#body + 1] = W.vspace(Theme.ref(30))
        body[#body + 1] = W.text(_("No downloaded books"), SUB_SIZE + 2, { color = Theme.gray, max_width = inner })
    else
        local probe = self:entry(rows[1], inner)
        local pitch = probe:getSize().h
        probe:free()
        self.per_page = math.max(1, math.floor((height - header_h) / pitch))
        self.page_count = math.max(1, math.ceil(#rows / self.per_page))
        self.page = math.max(1, math.min(self.page, self.page_count))
        for _i, row in ipairs(ShelfModel.page(rows, self.page, self.per_page)) do
            body[#body + 1] = self:entry(row, inner)
        end
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), LeftContainer:new{
        dimen = Geom:new{ w = inner, h = body:getSize().h }, body } }
end

return CacheBooksPage
