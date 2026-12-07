--[[--
阅读统计 (我的 → 同步阅读数据 → 阅读时间上报 → 阅读统计), after 觅阅's reading statistics:
[本机 | 微信读书], 周 / 月 / 年 / 总, "‹ period ›", then the summary card (the total, days read, the
daily average, pages read or the change from the period before), the chart card (a week's rhythm
with its dots, a month's calendar, a year's months, the years) and the most-read books. One
screen, nothing scrolls; ↻ in the bottom bar reads the period again.

host: loadAppReadingStats(source, mode, base_time, callback(period | nil, message, note))
      (airead.ui.reading_stats_controller); periods go through airead.lib.app.reading_chart_model.
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local Widget = require("ui/widget/widget")
local Model = require("airead.lib.app.reading_chart_model")
local PluginUtil = require("airead.lib.plugin_util")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local _ = PluginUtil.tr
local px = Theme.px
local R = Theme.ref

local SOURCES = { { key = "local", label = "This device" }, { key = "weread", label = "WeRead" } }
local MODES = { { key = "weekly", label = "Week" }, { key = "monthly", label = "Month" },
    { key = "annually", label = "Year" }, { key = "overall", label = "Total" } }

-- Sizes in pixels of the 1072 px reference screen (Theme.ref).
local SIZE = {
    top = R(20), title_h = R(64), title_gap = R(14),
    switch_h = R(72), switch_gap = R(16), switch_font = R(30),
    tabs_gap = R(10), tabs_h = R(66), tab_font = R(30), underline = R(5),
    nav_h = R(62), nav_side = R(96), nav_font = R(29), nav_icon = R(30),
    note_h = R(34), note_font = R(22),
    gap = R(16), bottom = R(10),
    card_pad = R(20), card_radius = R(16),
    card_title_h = R(46), card_title_font = R(27),
    summary_h = R(250), summary_title_h = R(40), total_h = R(72), total_font = R(52),
    metric_value_font = R(31), metric_label_font = R(22),
    axis_h = R(36), axis_font = R(22), dots_h = R(48), dot = R(28), day_text_h = R(32), small_font = R(20),
    calendar_head_h = R(36), calendar_font = R(21), calendar_radius = R(8),
    rank_rows = 5, rank_row_h = R(46), rank_font = R(25), rank_time_font = R(23), rank_track = R(5),
    rank_extra_h = R(38), chart_min_h = R(300),
}

local ReadingStatsPage = {}
ReadingStatsPage.__index = ReadingStatsPage

function ReadingStatsPage:new(host)
    -- positions[source .. mode]: { offset (0: the current period, -1 the one before, ...), base_time }
    return setmetatable({ host = host, source = "local", mode = "weekly", positions = {}, entries = {},
        show_pager = false }, self)
end

function ReadingStatsPage:position()
    return self.positions[self.source .. self.mode] or { offset = 0 }
end

function ReadingStatsPage:key()
    return self.source .. ":" .. self.mode .. ":" .. self:position().offset
end

function ReadingStatsPage:onShow(shell)
    self.shell = shell
    self:load()
end

function ReadingStatsPage:refresh()
    if self.shell and self.shell:currentView() == self then self.shell:refresh("ui") end
end

--- Read the period shown, unless it is read or being read (reload: read it again).
function ReadingStatsPage:load(reload)
    local key = self:key()
    local entry = self.entries[key]
    if entry and (entry.loading or not reload) then return end
    entry = { loading = true }
    self.entries[key] = entry
    self.host:loadAppReadingStats(self.source, self.mode, self:position().base_time, function(period, message, note)
        if self.entries[key] ~= entry then return end
        if period == nil and message == nil then
            -- Replaced by a newer request: read again when shown.
            self.entries[key] = nil
            if self:key() == key then self:load() end
            return
        end
        entry.loading = false
        entry.message, entry.note = message, note
        entry.view = period and Model.build(period, _, os.time()) or nil
        entry.period = period
        if self:key() == key then self:refresh() end
    end)
end

--- Another source or period tab; the tab shown again: back to the current period.
function ReadingStatsPage:choose(source, mode)
    source, mode = source or self.source, mode or self.mode
    if source == self.source and mode == self.mode then
        if self:position().offset == 0 then return end
        self.positions[source .. mode] = nil
    end
    self.source, self.mode = source, mode
    self:load()
    self:refresh()
end

--- The period before (-1) or after (1) the one shown. A period that could not be read (offline)
--- has no neighbours of its own: "›" goes back to the one it was reached from.
function ReadingStatsPage:shift(delta)
    local entry = self.entries[self:key()]
    local period = entry and entry.period
    local here = self:position()
    local target
    if period then
        if (delta < 0 and not period.allow_prev) or (delta > 0 and not period.allow_next) then return end
        local offset = here.offset + delta
        target = { offset = offset, back = here,
            base_time = offset ~= 0 and (delta < 0 and period.prev_base_time or period.next_base_time) or nil }
    elseif delta > 0 and here.back then
        target = here.back
    else
        return
    end
    self.positions[self.source .. self.mode] = target.offset ~= 0 and target or nil
    self:load()
    self:refresh()
end

function ReadingStatsPage:bottomExtra()
    return W.tappable(W.icon("refresh", 34), function()
        self:load(true)
        self:refresh()
    end)
end

------------------------------------------------------------------------------
-- Pieces

local function card(w, h, content)
    local border = px(Theme.border)
    local pad = px(SIZE.card_pad)
    return FrameContainer:new{
        bordersize = border, radius = px(SIZE.card_radius), padding = pad, margin = 0,
        color = Theme.gray, background = Theme.white,
        OverlapGroup:new{ dimen = Geom:new{ w = w - 2 * (pad + border), h = math.max(1, h - 2 * (pad + border)) },
            allow_mirroring = false, content },
    }
end

local function inner_size(w, h)
    local edge = 2 * (px(SIZE.card_pad) + px(Theme.border))
    return w - edge, math.max(1, h - edge)
end

local function card_title(text, w)
    return LeftContainer:new{ dimen = Geom:new{ w = w, h = px(SIZE.card_title_h) },
        W.text(text, SIZE.card_title_font, { bold = true, max_width = w }) }
end

local function placed(widget, x, y)
    widget.overlap_offset = { x, y }
    return widget
end

local function circle(diameter, filled, faint)
    local border = math.max(1, math.floor(px(Theme.border) + 0.5))
    return FrameContainer:new{
        bordersize = border, radius = math.floor(diameter / 2), padding = 0, margin = 0,
        color = faint and Theme.light or Theme.black, background = filled and Theme.black or Theme.white,
        Widget:new{ dimen = Geom:new{ w = diameter - 2 * border, h = diameter - 2 * border } },
    }
end

-- Bars over their labels in equal columns: a bar's height is its ratio of bars_h.
local function bar_chart(list, w, bars_h)
    local n = math.max(1, #list)
    local cell = math.floor(w / n)
    local label_h = px(SIZE.axis_h)
    local chart = OverlapGroup:new{ dimen = Geom:new{ w = w, h = bars_h + label_h }, allow_mirroring = false }
    local rule = math.max(1, px(1))
    chart[#chart + 1] = placed(LineWidget:new{ dimen = Geom:new{ w = cell * n, h = rule }, background = Theme.light },
        0, bars_h - rule)
    local bar_w = math.max(px(R(10)), math.floor(cell * 0.42))
    local top_room = px(R(6))
    for index, item in ipairs(list) do
        local x = (index - 1) * cell
        local bar_h = math.floor((tonumber(item.ratio) or 0) * (bars_h - top_room) + 0.5)
        if bar_h > 0 then
            chart[#chart + 1] = placed(LineWidget:new{ dimen = Geom:new{ w = bar_w, h = bar_h },
                background = Theme.black }, x + math.floor((cell - bar_w) / 2), bars_h - bar_h)
        end
        chart[#chart + 1] = placed(CenterContainer:new{ dimen = Geom:new{ w = cell, h = label_h },
            W.text(item.label, SIZE.axis_font, { color = item.future and Theme.gray or Theme.black, max_width = cell }) },
            x, bars_h)
    end
    return chart
end

local function week_chart(chart, w, h)
    local cell = math.floor(w / 7)
    local dots_h, text_h = px(SIZE.dots_h), px(SIZE.day_text_h)
    local bars_h = math.max(px(R(60)), h - px(SIZE.axis_h) - dots_h - text_h)
    local diameter = math.min(px(SIZE.dot), math.floor(cell * 0.5))
    local dots = HorizontalGroup:new{ align = "center" }
    local texts = HorizontalGroup:new{ align = "center" }
    for _i, check in ipairs(chart.checks) do
        dots[#dots + 1] = CenterContainer:new{ dimen = Geom:new{ w = cell, h = dots_h },
            circle(diameter, check.done, check.future) }
        texts[#texts + 1] = CenterContainer:new{ dimen = Geom:new{ w = cell, h = text_h },
            W.text(check.text, SIZE.small_font, { max_width = cell }) }
    end
    return VerticalGroup:new{ align = "left", bar_chart(chart.bars, w, bars_h), dots, texts }
end

-- Calendar shades: none, under 15 minutes, under 45, more (airead.lib.app.reading_chart_model).
local SHADES = {
    [0] = { background = Theme.white, text = Theme.black, border = true },
    [1] = { background = Theme.light, text = Theme.black },
    [2] = { background = Theme.gray, text = Theme.white },
    [3] = { background = Theme.black, text = Theme.white },
}

local function calendar(chart, w, h)
    local cell = math.floor(w / 7)
    local head_h = px(SIZE.calendar_head_h)
    local rows = math.max(1, chart.rows)
    local row_h = math.floor((h - head_h) / rows)
    local size = math.max(px(R(24)), math.min(math.floor(cell * 0.78), math.floor(row_h * 0.86)))
    local head = HorizontalGroup:new{ align = "center" }
    for _i, name in ipairs(chart.weekdays) do
        head[#head + 1] = CenterContainer:new{ dimen = Geom:new{ w = cell, h = head_h },
            W.text(name, SIZE.axis_font, { color = Theme.gray }) }
    end
    local grid = OverlapGroup:new{ dimen = Geom:new{ w = w, h = row_h * rows }, allow_mirroring = false }
    local thin = math.max(1, px(1))
    for _i, day in ipairs(chart.cells) do
        local shade = SHADES[day.level] or SHADES[0]
        local border = (day.future or not shade.border) and 0 or thin
        local box = FrameContainer:new{
            bordersize = border, radius = px(SIZE.calendar_radius), padding = 0, margin = 0,
            color = Theme.light, background = day.future and Theme.white or shade.background,
            CenterContainer:new{ dimen = Geom:new{ w = size - 2 * border, h = size - 2 * border },
                W.text(tostring(day.day), SIZE.calendar_font, { bold = day.level >= 2,
                    color = day.future and Theme.light or shade.text }) },
        }
        grid[#grid + 1] = placed(box, (day.column - 1) * cell + math.floor((cell - size) / 2),
            (day.row - 1) * row_h + math.floor((row_h - size) / 2))
    end
    return VerticalGroup:new{ align = "left", head, grid }
end

------------------------------------------------------------------------------
-- Cards

-- Title, the total, then the numbers in equal columns: three rows of fixed height.
local function summary_card(summary, w, h)
    local iw, ih = inner_size(w, h)
    local title_h, total_h = px(SIZE.summary_title_h), px(SIZE.total_h)
    local metric_h = math.max(1, ih - title_h - total_h)
    local count = math.max(1, #summary.metrics)
    local column = math.floor(iw / count)
    local metrics = HorizontalGroup:new{ align = "top" }
    for index, metric in ipairs(summary.metrics) do
        local cw = index == count and iw - column * (count - 1) or column
        metrics[#metrics + 1] = CenterContainer:new{ dimen = Geom:new{ w = cw, h = metric_h },
            VerticalGroup:new{
                align = "center",
                W.text(metric.value, SIZE.metric_value_font, { bold = true, max_width = cw - px(R(8)) }),
                W.vspace(R(6)),
                W.text(metric.label, SIZE.metric_label_font, { color = Theme.gray, max_width = cw - px(R(8)) }),
            } }
    end
    return card(w, h, VerticalGroup:new{
        align = "left",
        LeftContainer:new{ dimen = Geom:new{ w = iw, h = title_h },
            W.text(summary.title, SIZE.card_title_font, { bold = true, max_width = iw }) },
        LeftContainer:new{ dimen = Geom:new{ w = iw, h = total_h },
            W.text(summary.total, SIZE.total_font, { bold = true, max_width = iw }) },
        metrics,
    })
end

local function chart_card(chart, w, h)
    local iw, ih = inner_size(w, h)
    local body_h = ih - px(SIZE.card_title_h)
    local body
    if chart.kind == "week" then
        body = week_chart(chart, iw, body_h)
    elseif chart.kind == "calendar" then
        body = calendar(chart, iw, body_h)
    else
        body = bar_chart(chart.bars, iw, math.max(px(R(60)), body_h - px(SIZE.axis_h)))
    end
    return card(w, h, VerticalGroup:new{ align = "left", card_title(chart.title, iw), body })
end

local function rank_card(rank, w, h)
    local iw, ih = inner_size(w, h)
    local row_h = px(SIZE.rank_row_h)
    local extra_h = rank.extra and px(SIZE.rank_extra_h) or 0
    local content = VerticalGroup:new{ align = "left", card_title(rank.title, iw) }
    if rank.empty then
        content[#content + 1] = CenterContainer:new{ dimen = Geom:new{ w = iw, h = row_h },
            W.text(rank.empty, SIZE.rank_font, { color = Theme.gray, max_width = iw }) }
    else
        local fit = math.max(0, math.floor((ih - px(SIZE.card_title_h) - extra_h) / row_h))
        local track_h = px(SIZE.rank_track)
        for index = 1, math.min(#rank.rows, fit) do
            local row = rank.rows[index]
            local time = W.text(row.text, SIZE.rank_time_font, { color = Theme.gray })
            local name = W.text(row.index .. ". " .. row.title, SIZE.rank_font,
                { bold = row.index == 1, max_width = iw - time:getSize().w - px(R(16)) })
            local text_h = row_h - track_h - px(R(10))
            local track = OverlapGroup:new{ dimen = Geom:new{ w = iw, h = track_h }, allow_mirroring = false,
                LineWidget:new{ dimen = Geom:new{ w = iw, h = track_h }, background = Theme.light },
                LineWidget:new{ dimen = Geom:new{ w = math.max(1, math.floor(iw * row.ratio + 0.5)), h = track_h },
                    background = Theme.black },
            }
            content[#content + 1] = VerticalGroup:new{ align = "left", W.spread(iw, name, time, text_h), track,
                W.vspace(R(10)) }
        end
    end
    if rank.extra then
        content[#content + 1] = LeftContainer:new{ dimen = Geom:new{ w = iw, h = extra_h },
            W.text(rank.extra, SIZE.small_font, { color = Theme.gray, max_width = iw }) }
    end
    return card(w, h, content)
end

------------------------------------------------------------------------------
-- Header: title, source switch, period tabs, navigation

function ReadingStatsPage:sourceSwitch(inner)
    local gap = px(SIZE.switch_gap)
    local box_w = math.floor((inner - gap) / 2)
    local border = px(Theme.border)
    local row = HorizontalGroup:new{ align = "center" }
    for index, source in ipairs(SOURCES) do
        local active = source.key == self.source
        if index > 1 then row[#row + 1] = W.hspace(SIZE.switch_gap) end
        row[#row + 1] = W.tappable(FrameContainer:new{
            bordersize = border, radius = px(R(12)), padding = 0, margin = 0,
            background = active and Theme.black or Theme.white,
            CenterContainer:new{
                dimen = Geom:new{ w = (index == 2 and inner - box_w - gap or box_w) - 2 * border,
                    h = px(SIZE.switch_h) - 2 * border },
                W.text(_(source.label), SIZE.switch_font, { bold = true, color = active and Theme.white or Theme.black }),
            },
        }, function() self:choose(source.key, nil) end)
    end
    return row
end

function ReadingStatsPage:modeTabs(inner)
    local cell = math.floor(inner / #MODES)
    local h = px(SIZE.tabs_h)
    local row = HorizontalGroup:new{ align = "center" }
    for index, mode in ipairs(MODES) do
        local active = mode.key == self.mode
        local w = index == #MODES and inner - cell * (#MODES - 1) or cell
        local tab = OverlapGroup:new{ dimen = Geom:new{ w = w, h = h }, allow_mirroring = false,
            CenterContainer:new{ dimen = Geom:new{ w = w, h = h },
                W.text(_(mode.label), SIZE.tab_font, { bold = active, color = active and Theme.black or Theme.gray }) },
        }
        if active then
            local line_w, line_h = math.floor(w * 0.34), px(SIZE.underline)
            tab[#tab + 1] = placed(LineWidget:new{ dimen = Geom:new{ w = line_w, h = line_h }, background = Theme.black },
                math.floor((w - line_w) / 2), h - line_h)
        end
        row[#row + 1] = W.tappable(tab, function() self:choose(nil, mode.key) end)
    end
    return row
end

function ReadingStatsPage:navRow(inner, nav)
    local h = px(SIZE.nav_h)
    local entry = self.entries[self:key()]
    if not nav and entry and not entry.loading and self:position().back then
        -- A period that could not be read: back to the one it was reached from.
        nav = { label = "", can_prev = false, can_next = true }
    end
    if not nav or self.mode == "overall" then
        return CenterContainer:new{ dimen = Geom:new{ w = inner, h = h },
            W.text(nav and nav.label or "", SIZE.nav_font, { bold = true, max_width = inner }) }
    end
    local side = px(SIZE.nav_side)
    local function arrow(icon, enabled, delta)
        local box = CenterContainer:new{ dimen = Geom:new{ w = side, h = h },
            W.icon(icon, SIZE.nav_icon, { dim = not enabled }) }
        return enabled and W.tappable(box, function() self:shift(delta) end) or box
    end
    return HorizontalGroup:new{
        align = "center",
        arrow("chevron-left", nav.can_prev, -1),
        CenterContainer:new{ dimen = Geom:new{ w = inner - 2 * side, h = h },
            W.text(nav.label, SIZE.nav_font, { bold = true, max_width = inner - 2 * side }) },
        arrow("chevron-right", nav.can_next, 1),
    }
end

function ReadingStatsPage:render(width, height)
    local inner = width - 2 * px(Theme.margin)
    local entry = self.entries[self:key()]
    local view = entry and entry.view
    local header = VerticalGroup:new{
        align = "left",
        W.vspace(SIZE.top),
        CenterContainer:new{ dimen = Geom:new{ w = inner, h = px(SIZE.title_h) },
            W.text(_("Reading statistics"), Theme.font_page_title, { bold = true, max_width = inner }) },
        W.vspace(SIZE.title_gap),
        self:sourceSwitch(inner),
        W.vspace(SIZE.tabs_gap),
        self:modeTabs(inner),
        self:navRow(inner, view and view.nav),
    }
    if entry and entry.note then
        header[#header + 1] = CenterContainer:new{ dimen = Geom:new{ w = inner, h = px(SIZE.note_h) },
            W.text(entry.note, SIZE.note_font, { color = Theme.gray, max_width = inner }) }
    end
    header[#header + 1] = W.vspace(SIZE.gap)
    local remaining = height - header:getSize().h - px(SIZE.bottom)
    local body
    if not view then
        local text = entry and entry.message or _("Loading…")
        body = CenterContainer:new{ dimen = Geom:new{ w = inner, h = math.max(1, math.min(remaining, px(R(420)))) },
            TextBoxWidget:new{ text = text, face = Theme.face(Theme.font_body), width = inner - px(R(60)),
                alignment = "center", fgcolor = Theme.gray } }
    else
        -- The ranking keeps room for five books and a line under them, the chart takes the rest:
        -- the cards stay in place from one period or source to the next.
        local gap = px(SIZE.gap)
        local summary_h = px(SIZE.summary_h)
        local rank_h = 2 * (px(SIZE.card_pad) + px(Theme.border)) + px(SIZE.card_title_h)
            + SIZE.rank_rows * px(SIZE.rank_row_h) + px(SIZE.rank_extra_h)
        local chart_h = math.max(px(SIZE.chart_min_h), remaining - summary_h - rank_h - 2 * gap)
        rank_h = math.max(px(SIZE.card_title_h) * 2, remaining - summary_h - chart_h - 2 * gap)
        body = VerticalGroup:new{
            align = "left",
            summary_card(view.summary, inner, summary_h),
            W.vspace(SIZE.gap),
            chart_card(view.chart, inner, chart_h),
            W.vspace(SIZE.gap),
            rank_card(view.rank, inner, rank_h),
        }
    end
    return HorizontalGroup:new{ W.hspace(Theme.margin), VerticalGroup:new{ align = "left", header, body } }
end

return ReadingStatsPage
