--[[--
清理缓存 (reference style): centred title, then one row per category (图片 / 公众号 /
30天未读书籍 / 全部书籍) with its size and a 「清理」 pill, gray when there is nothing to
clear. 清理 asks first, then clears and measures again. Sizes from the reference video
(1.0.0): content 32 px from the screen edges, rows 170 px apart, 30 px sizes, 142x78 px
pills. 「选择书籍」 below them opens the downloaded books to clear some of them
(airead/ui/app/cache_books_page.lua).

host: appCacheCategories() -> categories (airead.lib.app.cache_model), clearAppCacheCategory(c)
]]

local HorizontalGroup = require("ui/widget/horizontalgroup")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local CacheModel = require("airead.lib.app.cache_model")
local PluginUtil = require("airead.lib.plugin_util")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local T = PluginUtil.T
local px = Theme.px

local INSET = Theme.ref(32)   -- nearer the screen edges than the other pages
local ROW_H = Theme.ref(168)  -- + the 2 px rule: rows 170 px apart
local TEXT_TOP = Theme.ref(30)

local CachePage = {}
CachePage.__index = CachePage

function CachePage:new(host)
    return setmetatable({ host = host }, self)
end

-- A single page: the page pill shows with both arrows gray, as on the reference page.
function CachePage:pageCount() return 1 end
function CachePage:setPage() end

function CachePage:onShow(shell)
    self.shell = shell
    self.categories = self.host:appCacheCategories()
end

local function label(category)
    if category.key == "images" then return _("Images") end
    if category.key == "mp" then return _("Public accounts") end
    if category.key == "stale" then return _("Books unread for 30 days") end
    return _("All books")
end

local function question(category)
    if category.key == "images" then return _("Clear the cached cover images?") end
    if category.key == "mp" then
        return _("Clear all public account cache? Downloaded articles and cached article lists will be deleted.")
    end
    if category.key == "stale" then
        return T(_("Clear %1 books not read for 30 days? Their downloads and cached notes data will be deleted."),
            #category.ids)
    end
    return T(_("Clear all %1 downloaded books? Their downloads and cached notes data will be deleted."), #category.ids)
end

function CachePage:clear(category)
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = question(category),
        ok_text = _("Clean up"),
        ok_callback = function()
            self.host:clearAppCacheCategory(category)
            self.categories = self.host:appCacheCategories()
            if self.shell then self.shell:refresh("ui") end
        end,
    })
end

function CachePage:row(width, category)
    local pill = W.pillButton(_("Clean up"), function() self:clear(category) end, {
        width = px(Theme.ref(142)), height = Theme.ref(78), size = Theme.ref(29),
        disabled = (category.size or 0) <= 0,
    })
    return W.settingRow(width, label(category), CacheModel.size_text(category.size), pill, nil,
        { height = ROW_H, text_top = TEXT_TOP, sub_size = Theme.ref(30) })
end

-- 「选择书籍」: how many books there are; opens the list to choose from.
function CachePage:chooseRow(width)
    local count = 0
    for _i, category in ipairs(self.categories or {}) do
        if category.key == "books" then count = #category.ids + (category.skipped or 0) end
    end
    return W.linkRow(width, _("Choose books"), T(_("%1 downloaded books"), count), function()
        if self.shell then self.shell:push(require("airead.ui.app.cache_books_page"):new(self.host)) end
    end, { height = ROW_H, text_top = TEXT_TOP, sub_size = Theme.ref(30) })
end

function CachePage:render(width, _height)
    local inner = width - 2 * px(INSET)
    local body = VerticalGroup:new{ align = "left", W.pageTitle(inner, _("Clear cache"), Theme.ref(120)) }
    for _i, category in ipairs(self.categories or {}) do
        body[#body + 1] = self:row(inner, category)
    end
    body[#body + 1] = self:chooseRow(inner)
    return HorizontalGroup:new{ W.hspace(INSET), body }
end

return CachePage
