--[[--
本周阅读奖励 (closed-source style, 1.0.0 video frames z23 and z24): the bold title, this week's
reading time and effective reading days side by side, then one ruled row per tier: its name
(读 1 小时), the reward (可得 1 天无限卡或 2 书币) and, on the right, the state: 已领取, what is
still missing (差6分钟), or a black 领取 pill. 领取 opens the choice sheet (体验卡 days or 书币);
the claim is read back before it counts as received. ⟳ reloads.

Data comes from the e-ink protocol (airead.lib.app.rewards_model); the page needs the
墨水屏客户端授权.

host: loadAppRewards(callback(model, err)), claimAppReward(tier_id, kind, callback(state, model, err))
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local RightContainer = require("ui/widget/container/rightcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local PluginUtil = require("airead.lib.plugin_util")
local RewardsModel = require("airead.lib.app.rewards_model")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local T = PluginUtil.T
local px = Theme.px

-- Measured on the frames (px on the 1072 x 1448 screen).
local PER_PAGE = 8
local ROW_H = Theme.ref(118)
local RIGHT_W = Theme.ref(210)
local PILL_W, PILL_H = Theme.ref(138), Theme.ref(62)

local RewardsPage = {}
RewardsPage.__index = RewardsPage

function RewardsPage:new(host)
    return setmetatable({ host = host, model = nil, loading = false, page = 1 }, self)
end

function RewardsPage:onShow(shell)
    self.shell = shell
    if not self.model and not self.loading then self:reload() end
end

function RewardsPage:refresh()
    if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
end

function RewardsPage:reload()
    self.loading = true
    self.failed = nil
    self.host:loadAppRewards(function(model, err)
        self.loading = false
        if model then self.model = model else self.failed = err or true end
        self:refresh()
    end)
end

function RewardsPage:bottomExtra()
    return W.tappable(W.icon("refresh", 34), function()
        self:reload()
        self:refresh()
    end)
end

function RewardsPage:rows()
    return RewardsModel.rows(self.model)
end

function RewardsPage:pageCount()
    return math.max(1, math.ceil(#self:rows() / PER_PAGE))
end

function RewardsPage:setPage(page)
    self.page = page
end

-- Worded like the service's own reward texts (可得 1 天无限卡或 2 书币).
local function choice_label(choice)
    if choice.kind == 1 then return T(_("%1-day unlimited card"), choice.quantity) end
    return T(_("%1 coins"), choice.quantity)
end

-- 规则: the service's rule sentences.
function RewardsPage:showRules()
    local rules = self.model and self.model.rules or {}
    UIManager:show(require("ui/widget/infomessage"):new{ text = table.concat(rules, "\n\n"), show_icon = false })
end

-- The small framed 规则 button right of the title (frame z23).
function RewardsPage:rulesButton()
    return W.tappable(FrameContainer:new{
        bordersize = px(Theme.border), padding = 0, margin = 0, background = Theme.white,
        CenterContainer:new{
            dimen = Geom:new{ w = px(Theme.ref(112)), h = px(Theme.ref(76)) },
            W.text(_("Rules"), Theme.ref(26)),
        },
    }, function() self:showRules() end)
end

function RewardsPage:claim(row)
    local rows = {}
    for _i, choice in ipairs(row.choices) do
        rows[#rows + 1] = {
            label = choice_label(choice),
            button = _("Claim"),
            callback = function()
                self.host:claimAppReward(row.id, choice.kind, function(state, model, err)
                    if model then self.model = model end
                    self:refresh()
                    self:showResult(state, err)
                end)
            end,
        }
    end
    require("airead.ui.app.import_sheet"):new{ title = _("Claim reward"), subtitle = row.title, rows = rows }:show()
end

-- After a claim: 已领取 with 确定 (as in the video), or why it is not confirmed.
function RewardsPage:showResult(state, err)
    local text
    if state == "received" then
        text = _("Reward claimed")
    elseif state == "changed" then
        text = _("This reward can no longer be claimed. The list has been refreshed.")
    elseif state == "offline" then
        text = _("Network is not connected")
    else
        text = _("The claim could not be confirmed. Tap ⟳ to check the list.")
        if err then require("airead.lib.logger").warn("reward claim:", tostring(err)) end
    end
    local dialog
    dialog = require("ui/widget/buttondialog"):new{
        title = text,
        title_align = "center",
        buttons = { { { text = _("OK"), callback = function() UIManager:close(dialog) end } } },
    }
    UIManager:show(dialog)
end

local function black_pill(label, callback)
    local h = px(PILL_H)
    return W.tappable(FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0, radius = math.floor(h / 2), background = Theme.black,
        CenterContainer:new{
            dimen = Geom:new{ w = px(PILL_W), h = h },
            W.text(label, Theme.ref(28), { bold = true, color = Theme.white }),
        },
    }, callback)
end

function RewardsPage:rowWidget(row, width)
    local right
    if row.state == "claimable" then
        right = black_pill(_("Claim"), function() self:claim(row) end)
    else
        local status = row.state == "claimed" and _("Claimed")
            or row.state == "unavailable" and _("Not available yet")
            or row.status or _("Not reached")
        right = W.text(status, Theme.ref(25), { max_width = px(RIGHT_W) })
    end
    local text_w = width - px(RIGHT_W)
    local texts = VerticalGroup:new{
        align = "left",
        W.text(row.title ~= "" and row.title or _("Reading reward"), Theme.ref(33), { bold = true, max_width = text_w }),
        W.vspace(Theme.ref(8)),
        W.text(row.detail, Theme.ref(25), { max_width = text_w }),
    }
    return VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = text_w, h = px(ROW_H) }, texts },
            RightContainer:new{ dimen = Geom:new{ w = px(RIGHT_W), h = px(ROW_H) }, right },
        },
        W.hline(width, Theme.light),
    }
end

local function stat(width, label, value)
    return VerticalGroup:new{
        align = "left",
        W.text(label, Theme.ref(24), { max_width = width }),
        W.vspace(Theme.ref(10)),
        W.text(value, Theme.ref(40), { bold = true, max_width = width }),
    }
end

function RewardsPage:render(width, _height)
    local inner = width - 2 * px(Theme.margin)
    local model = self.model
    local half = math.floor(inner / 2)
    local title = W.text(_("Weekly reading rewards"), Theme.ref(38), { bold = true, max_width = inner - px(Theme.ref(140)) })
    local has_rules = model and model.rules and #model.rules > 0
    local body = VerticalGroup:new{
        align = "left",
        W.vspace(Theme.ref(24)),
        has_rules and W.spread(inner, title, self:rulesButton(), px(Theme.ref(80)))
            or LeftContainer:new{ dimen = Geom:new{ w = inner, h = px(Theme.ref(80)) }, title },
        W.vspace(Theme.ref(12)),
        HorizontalGroup:new{
            align = "top",
            LeftContainer:new{ dimen = Geom:new{ w = half, h = px(Theme.ref(92)) },
                stat(half, _("Reading time this week"),
                    model and model.minutes and T(_("%1 min"), model.minutes) or "—") },
            LeftContainer:new{ dimen = Geom:new{ w = inner - half, h = px(Theme.ref(92)) },
                stat(inner - half, _("Effective reading days"),
                    model and model.days and T(_("%1 days"), model.days) or "—") },
        },
        W.vspace(Theme.ref(14)),
        W.hline(inner, Theme.light),
    }
    local rows = self:rows()
    local page = math.min(math.max(1, self.page), self:pageCount())
    for index = (page - 1) * PER_PAGE + 1, math.min(#rows, page * PER_PAGE) do
        body[#body + 1] = self:rowWidget(rows[index], inner)
    end
    if #rows == 0 then
        local message = self.loading and _("Loading…")
            or self.failed and _("Could not load the rewards. Tap ⟳ to try again.")
            or _("No rewards this week")
        body[#body + 1] = CenterContainer:new{
            dimen = Geom:new{ w = inner, h = px(160) },
            W.text(message, Theme.font_body, { color = Theme.gray, max_width = inner }),
        }
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), body }
end

return RewardsPage
