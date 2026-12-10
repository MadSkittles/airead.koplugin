--[[--
账户 (reference style, read-only): two cards side by side, 书币余额 (the coins shared with
the Android app) and 会员卡 (days left and the expiry date), each over a gray bar, then the
本周阅读 card. Nothing can be bought here: the bars only say where to do it (the WeRead
app). 本周阅读 opens the weekly reading rewards, which need the 墨水屏客户端授权 (e-ink app
protocol); its row and the login status stay reachable below the cards.

Sizes from the reference video (1.0.0, frame z22): cards 124 px from the top, 466 px
tall with a 100 px bar, a 36 px gap between them, the 本周阅读 card 36 px below, 209 px tall.

host: loadAppAccount(callback(account)) with account = { balance, card, weekly, failed },
      showAppWeeklyReading(), showAccountStatus(), appLoginSubtitle(),
      einkClient(), appEinkSubtitle(), showAppEinkAuthorization()
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local RightContainer = require("ui/widget/container/rightcontainer")
local TopContainer = require("ui/widget/container/topcontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local PluginUtil = require("airead.lib.plugin_util")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local T = PluginUtil.T
local px = Theme.px

local CARD_TOP = Theme.ref(124)
local CARD_H, BAR_H = Theme.ref(366), Theme.ref(100)
local CARD_GAP = Theme.ref(36)
local WEEK_H = Theme.ref(209)
local PAD = Theme.ref(25)

local AccountPage = {}
AccountPage.__index = AccountPage

function AccountPage:new(host)
    return setmetatable({ host = host, account = nil, loading = false }, self)
end

function AccountPage:pageCount() return 1 end
function AccountPage:setPage() end

function AccountPage:onShow(shell)
    self.shell = shell
    if not self.account and not self.loading then self:reload() end
end

function AccountPage:reload()
    self.loading = true
    self.host:loadAppAccount(function(account)
        self.loading = false
        self.account = account
        if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
    end)
end

-- ⟳ left of the page pill (as in the reference frame).
function AccountPage:bottomExtra()
    return W.tappable(W.icon("refresh", 34), function()
        self:reload()
        if self.shell then self.shell:refresh("ui") end
    end)
end

local function bordered(widget, width, height, opts)
    opts = opts or {}
    return FrameContainer:new{
        bordersize = px(Theme.border),
        padding = 0,
        margin = 0,
        background = opts.background or Theme.white,
        width = width,
        height = height,
        widget,
    }
end

-- One card: a label, the big value, a small line, and the gray bar with `bar_text`.
local function card(width, label, value, note, bar_text, on_bar)
    local inner = width - 2 * px(PAD)
    local body = VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(38)),
        W.text(label, Theme.ref(36), { bold = true, max_width = inner }),
        W.vspace(Theme.ref(44)),
        W.text(value, Theme.ref(60), { bold = true, max_width = inner }),
        W.vspace(Theme.ref(34)),
        W.text(note or "", Theme.ref(24), { max_width = inner }),
    }
    local top = bordered(TopContainer:new{
        dimen = Geom:new{ w = width - 2 * px(Theme.border), h = px(CARD_H) - 2 * px(Theme.border) },
        HorizontalGroup:new{ W.hspace(PAD), body },
    }, width, px(CARD_H))
    local bar = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0, background = Theme.gray,
        CenterContainer:new{
            dimen = Geom:new{ w = width, h = px(BAR_H) },
            W.text(bar_text, Theme.ref(30), { bold = true, color = Theme.white, max_width = width - px(PAD) }),
        },
    }
    return VerticalGroup:new{ align = "left", top, W.tappable(bar, on_bar) }
end

local function balance_card(self, width)
    local a = self.account or {}
    local value = a.balance or (self.loading and "…" or "—")
    return card(width, _("Coin balance"), value, _("Coins are shared with the Android app"),
        _("Top up coins →"), function() self.host:showAppPhoneOnly(_("Top up coins in the WeRead app on your phone.")) end)
end

local function member_card(self, width)
    local c = self.account and self.account.card
    local value, note
    if not c then
        value, note = self.loading and "…" or "—", ""
    elseif c.permanent then
        value, note = _("Permanent"), ""
    elseif c.expired then
        value, note = _("Not active"), _("Expired")
    else
        local date = os.date("*t", c.expires_at)
        value = T(_("%1 days"), c.days)
        note = T(_("Expires %1/%2/%3"), date.year, date.month, date.day)
    end
    return card(width, _("Membership card"), value, note, _("Buy a membership card →"),
        function() self.host:showAppPhoneOnly(_("Buy membership cards in the WeRead app on your phone.")) end)
end

local function weekly_card(self, width)
    local w = self.account and self.account.weekly
    local summary = w and T(_("%1 min · %2 days"), w.minutes, w.days)
        or (self.loading and "…" or _("No reading data yet"))
    local inner = width - 2 * px(PAD) - px(Theme.ref(60))
    local texts = VerticalGroup:new{
        align = "left",
        W.text(_("Reading this week"), Theme.ref(36), { bold = true, max_width = inner }),
        W.vspace(Theme.ref(18)),
        W.text(summary, Theme.ref(27), { bold = true, max_width = inner }),
        W.vspace(Theme.ref(14)),
        W.text(self.host:einkClient():authorized() and _("Reading time, reading days and this week's rewards")
            or _("Authorize the e-ink client to claim the weekly rewards"), Theme.ref(23),
            { color = Theme.gray, max_width = inner }),
    }
    local row = HorizontalGroup:new{
        align = "center",
        W.hspace(PAD),
        LeftContainer:new{ dimen = Geom:new{ w = inner, h = px(WEEK_H) - 2 * px(Theme.border) }, texts },
        RightContainer:new{ dimen = Geom:new{ w = px(Theme.ref(60)), h = px(WEEK_H) - 2 * px(Theme.border) },
            W.icon("chevron-right", 21) },
    }
    return W.tappable(bordered(row, width, px(WEEK_H)), function() self.host:showAppWeeklyReading() end)
end

function AccountPage:render(width, _height)
    local inner = width - 2 * px(Theme.margin)
    local card_w = math.floor((inner - px(CARD_GAP)) / 2)
    local body = VerticalGroup:new{
        align = "left",
        W.pageTitle(inner, _("Account"), CARD_TOP),
        HorizontalGroup:new{ balance_card(self, card_w), W.hspace(CARD_GAP), member_card(self, card_w) },
        W.vspace(CARD_GAP),
        weekly_card(self, inner),
        W.vspace(Theme.ref(36)),
    }
    -- With 一次扫码登录 the authorization is the login itself: no row of its own.
    if self.host:appShowsEinkAuthorization() then
        body[#body + 1] = W.linkRow(inner, _("E-ink client authorization"), self.host:appEinkSubtitle(),
            function() self.host:showAppEinkAuthorization() end)
    end
    body[#body + 1] = W.linkRow(inner, _("Login status"), self.host:appLoginSubtitle(),
        function() self.host:showAccountStatus() end)
    if self.account and self.account.failed and not self.account.balance and not self.account.card then
        body[#body + 1] = W.vspace(Theme.ref(20))
        body[#body + 1] = W.text(_("Could not load the account. Tap ⟳ to try again."), Theme.ref(26),
            { color = Theme.gray, max_width = inner })
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return AccountPage
