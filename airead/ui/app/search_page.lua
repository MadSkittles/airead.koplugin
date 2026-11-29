--[[--
书城搜索 results (closed-source style): the keyword in the search box on top, then rows of
cover, title, author and 推荐值 without numbers, 6 per page; 20 more are fetched as the
reader pages on. Tap the box to search again. Built on the category list page.

host: loadAppSearchBooks(keyword, last_index, callback), showAppTextInput(opts), plus what
the category page uses (appCoverPath, loadAppCovers, appOpenBook).
]]

local VerticalGroup = require("ui/widget/verticalgroup")
local CategoryPage = require("airead.ui.app.category_page")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local function _(text) return I18n.tr(text) end
local T = require("ffi/util").template

local SearchPage = setmetatable({}, { __index = CategoryPage })
SearchPage.__index = SearchPage

--- category: { id, title } to search inside a category (分类内搜索), or nil for all books.
function SearchPage:new(host, keyword, category)
    local page = CategoryPage.new(self, host, { title = keyword }, false)
    page.keyword = keyword
    page.category = category
    page.numbered = false
    return page
end

function SearchPage:fetch(last_index, callback)
    self.host:loadAppSearchBooks(self.keyword, last_index, callback, self.category and self.category.id)
end

-- Closed-source 1.0.0: the bar 48 px from the top with the keyword in bold, the rows 48 px
-- below it (no rule).
function SearchPage:header(inner)
    return VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(48)),
        W.searchBar(inner, self.keyword, function() self:editKeyword() end, { placeholder = _("Search"), bold = true }),
        W.vspace(Theme.ref(48)),
    }
end

function SearchPage:editKeyword()
    self.host:showAppTextInput{
        title = self.category and T(_("Search %1 books"), self.category.title or "") or _("Search WeRead"),
        text = self.keyword,
        hint = _("Title or author"),
        callback = function(text)
            text = text and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if text == "" then return end
            self.keyword = text
            self.items, self.has_more, self.last_index, self.page, self.failed = {}, true, 0, 1, nil
            self:loadMore()
            if self.shell then self.shell:refresh("ui") end
        end,
    }
end

return SearchPage
