--[[--
Profile tab (我的) of the App-style UI: nickname, reading time summary and the
entry rows (账户 / 同步阅读数据 / 微信文章 / 设置 / 问题反馈 / 返回 KOReader).
]]

local VerticalGroup = require("ui/widget/verticalgroup")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")
local T = require("ffi/util").template

local function _(text) return I18n.tr(text) end
local px = Theme.px
local RELOAD_AFTER_SECONDS = 300

local ProfileTab = {}
ProfileTab.__index = ProfileTab

function ProfileTab:new(host)
    return setmetatable({ host = host, show_pager = false, profile = nil, loading = false }, self)
end

function ProfileTab:onShow(shell)
    self.shell = shell
    local stale = not self.loaded_at or os.time() - self.loaded_at > RELOAD_AFTER_SECONDS
    if stale and not self.loading then
        self.loading = true
        self.host:loadAppProfile(function(profile)
            self.loading = false
            self.loaded_at = os.time()
            self.profile = profile
            if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
        end)
    end
end

local function minutes_text(template, value)
    if value == nil then return T(template, "—") end
    return T(template, tostring(value))
end

function ProfileTab:render(width, _height)
    local host = self.host
    local inner = width - 2 * px(Theme.margin)
    local p = self.profile or {}
    local header
    if host:appLoggedIn() then
        local name = p.name or host:appAccountName() or _("Not logged in")
        local week = minutes_text(_("This week %1 min"), p.week_minutes)
        if p.read_days then week = week .. "  |  " .. T(_("%1 reading days"), p.read_days) end
        header = VerticalGroup:new{
            align = "left",
            W.text(name, Theme.ref(61), { bold = true, max_width = inner }),
            W.vspace(8.3),
            W.text(minutes_text(_("Total reading %1 min"), p.total_minutes), Theme.ref(36)),
            W.vspace(9.2),
            W.text(week, Theme.font_sub + 1),
        }
    else
        -- Logged out: the header is the way in (扫码登录).
        header = W.tappable(VerticalGroup:new{
            align = "left",
            W.text(_("Not logged in"), Theme.ref(61), { bold = true, max_width = inner }),
            W.vspace(8.3),
            W.text(_("Tap here to log in with WeChat"), Theme.ref(36), { max_width = inner }),
            W.vspace(9.2),
            W.text(_("Your bookshelf, reading progress and notes sync after logging in"), Theme.font_sub + 1,
                { color = Theme.gray, max_width = inner }),
        }, function() host:startLogin() end)
    end
    local body = VerticalGroup:new{
        align = "left",
        W.vspace(24),
        header,
        W.vspace(19),
        W.hline(inner, Theme.light),
        W.entryRow(inner, "account", _("Account"), p.account_text or _("Login status and account"),
            function() host:showAppAccount() end),
        W.entryRow(inner, "sync", _("Sync reading data"), host:appSyncSubtitle(),
            function() host:showAppReadingSync() end),
        W.entryRow(inner, "article", _("WeChat articles"), _("WeChat favorites | WeChat floating articles"),
            function() host:showAppArticles() end),
        W.entryRow(inner, "settings", _("Settings"), _("Typesetting, offline download and reading"),
            function() host:showAppSettings() end),
        W.entryRow(inner, "feedback", _("Feedback"), _("Report a problem and logs"),
            function() host:showAppFeedback() end),
        W.entryRow(inner, "arrow-left", _("Back to KOReader"), _("Exit the plugin, keep login and reading records"),
            function() host:closeAiReadApp() end),
    }
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return ProfileTab
