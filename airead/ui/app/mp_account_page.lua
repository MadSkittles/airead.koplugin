--[[--
One 公众号's articles (opened from the bookshelf's 公众号 folder): the account name as the page
title, then the same entries as the 微信文章 page (bold title, gray line with the date), ⟳ and
paging; turning to the last page loads the next part. Tap an article to read it.

The web list needs an anti-abuse ticket, so the articles come from the e-ink protocol
(GET /mp/chapters, airead.lib.app.articles_model); the page needs the 墨水屏客户端授权. When that
list asks for a verification (-2041), the rows loaded earlier and the account's recent articles
in the followed feed stand in, with a short note.

host: loadAppAccountArticles(book, state, callback(state, err)), openAppAccountArticle(book, row)
]]

local ArticlesPage = require("airead.ui.app.articles_page")
local VerticalGroup = require("ui/widget/verticalgroup")
local PluginUtil = require("airead.lib.plugin_util")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr

local MpAccountPage = setmetatable({}, { __index = ArticlesPage })
MpAccountPage.__index = MpAccountPage

function MpAccountPage:new(host, book)
    local page = ArticlesPage.new(self, host)
    page.book = book
    return page
end

function MpAccountPage:fetch(_kind, state, callback)
    self.host:loadAppAccountArticles(self.book, state, callback)
end

function MpAccountPage:open(row)
    self.host:openAppAccountArticle(self.book, row)
end

function MpAccountPage:sourceLine(row)
    return row.time and os.date("%Y-%m-%d", row.time) or ""
end

-- The account's name as the page title (like 分类 and the other secondary pages), and the list's
-- note when it only holds recent articles (the e-ink list asked for a verification).
function MpAccountPage:header(inner)
    local title = self.book and (self.book.title or self.book.name) or ""
    local group = VerticalGroup:new{
        align = "left",
        W.pageTitle(inner, title ~= "" and title or _("Official account"), Theme.ref(140)),
    }
    local list = self.lists and self.lists[self.kind]
    if list and list.note then
        group[#group + 1] = W.text(list.note, Theme.font_status, { color = Theme.gray, max_width = inner })
        group[#group + 1] = W.vspace(Theme.ref(16))
    end
    return group
end

return MpAccountPage
