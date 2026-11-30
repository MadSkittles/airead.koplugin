--[[--
同步阅读数据 (closed-source style): centred title, "待同步 N 项阅读数据" or "暂无待同步数据"
with the last sync time, the pending items by kind as ruled rows (笔记与划线, 书签, ...,
等待上传 last), a full-width 立即同步 button, and the reading-time report settings below.
Sizes from the closed-source video (1.0.0): 36 px headline and rows, 81 px row pitch,
78 px button with a 29 px label.

host: appPendingSummary() -> { total, progress_books, reading_seconds, notes, bookmarks,
      interactions, books, last_sync } (queued writes, offline reading time, progress waiting),
      appSyncNow(view), showAppReadingTimeSettings()
]]

local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local PluginUtil = require("airead.lib.plugin_util")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")
local SyncSummary = require("airead.lib.app.sync_summary")

local _ = PluginUtil.tr
local T = PluginUtil.T
local px = Theme.px

local ROW_H = Theme.ref(79) -- + the 2 px rule: rows 81 px apart
local FONT = Theme.ref(36)

local SyncPage = {}
SyncPage.__index = SyncPage

function SyncPage:new(host)
    return setmetatable({ host = host }, self)
end

-- A single page: the page pill shows with both arrows gray, like the other pages.
function SyncPage:pageCount() return 1 end
function SyncPage:setPage() end
function SyncPage:onShow(shell) self.shell = shell end

local function row(width, text, rule)
    local group = VerticalGroup:new{
        align = "left",
        LeftContainer:new{ dimen = Geom:new{ w = width, h = px(ROW_H) }, W.text(text, FONT, { max_width = width }) },
    }
    if rule ~= false then group[#group + 1] = W.hline(width, Theme.light) end
    return group
end

function SyncPage:render(width, _height)
    local inner = width - 2 * px(Theme.margin)
    local summary = self.host:appPendingSummary()
    local last = summary.last_sync and T(_("Last synced %1"), os.date("%Y-%m-%d %H:%M", summary.last_sync))
        or _("Not synced yet")
    local body = VerticalGroup:new{
        align = "left",
        W.pageTitle(inner, _("Sync reading data"), Theme.ref(123)),
        W.text(summary.total > 0 and T(_("%1 items waiting to sync"), summary.total) or _("Nothing waiting to sync"),
            FONT, { bold = true, max_width = inner }),
        W.vspace(Theme.ref(10)),
        W.text(last, Theme.ref(30), { max_width = inner }),
        W.vspace(Theme.ref(22)),
        W.hline(inner, Theme.light),
    }
    if summary.total > 0 then
        -- Closed-source order: 阅读进度, 阅读时长, 笔记与划线, 书签, ..., 等待上传.
        if (summary.progress_books or 0) > 0 then
            body[#body + 1] = row(inner, T(_("Reading progress: %1 books"), summary.progress_books))
        end
        if summary.reading_seconds > 0 then
            body[#body + 1] = row(inner, T(_("Reading time: %1"), SyncSummary.duration(summary.reading_seconds, _)))
        end
        for _i, line in ipairs({
            T(_("Notes and highlights: %1"), summary.notes),
            T(_("Bookmarks: %1"), summary.bookmarks or 0),
            T(_("Likes and comments: %1"), summary.interactions),
            T(_("Books: %1"), summary.books),
            T(_("Waiting to upload: %1"), summary.total),
        }) do
            body[#body + 1] = row(inner, line)
        end
    else
        body[#body + 1] = row(inner, _("No reading records waiting on this device"), false)
    end
    body[#body + 1] = W.vspace(Theme.ref(32))
    body[#body + 1] = W.pillButton(_("Sync now"), function() self.host:appSyncNow(self) end,
        { width = inner, height = Theme.ref(78), size = Theme.ref(29) })
    body[#body + 1] = W.vspace(Theme.ref(24))
    body[#body + 1] = W.linkRow(inner, _("Reading time report"), _("Reported while you read; time read offline once back online"),
        function() self.host:showAppReadingTimeSettings() end)
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return SyncPage
