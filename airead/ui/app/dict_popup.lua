--[[--
WeRead dictionary / encyclopedia result (closed-source "查询"), drawn as the 1.0.0 百科 page:
"百科" (or "字典") with × on top, the word, then each section ("字典" meanings, "百科" summary)
below its label; 修改查询 (and AI 问书) at the bottom left, "1 / 2" with ∧ | ∨ at the bottom
right. Full screen; swipe or the arrows turn pages, × or Back closes.
entry = airead.lib.app.dict_model.parse() result; on_edit(word) re-queries; on_ai(word) asks AI.
]]

local Device = require("device")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local DictModel = require("airead.lib.app.dict_model")
local I18n = require("airead.lib.i18n")
local Theme = require("airead.ui.app.theme")
local W = require("airead.ui.app.widgets")

local function _(text) return I18n.tr(text) end
local px = Theme.px
local Screen = Device.screen

-- Measured on the 1.0.0 百科 page (px on the 1072 x 1448 screen).
local MARGIN = Theme.ref(36)
local TITLE_TOP, TITLE_H = Theme.ref(31), Theme.ref(94) -- "百科" and ×, the rule below
local TITLE_SIZE, CLOSE_SIZE, CLOSE_INSET = Theme.ref(42), Theme.ref(45), Theme.ref(27)
local WORD_SIZE, SPELL_SIZE = Theme.ref(58), Theme.ref(32)
local WORD_H, WORD_LIFT = Theme.ref(110), Theme.ref(15) -- the word between the two rules
local LABEL_SIZE, LABEL_H = Theme.ref(29), Theme.ref(81) -- the label above a section
local BODY_SIZE, BODY_LINE = Theme.ref(36), 0.5925    -- 57 px lines
local SECTION_GAP = Theme.ref(30)
local BAR_H, BAR_BOTTOM = Theme.ref(80), Theme.ref(47) -- 修改查询 and the pager
local BODY_BOTTOM = Theme.ref(188)                     -- text stops this far above the bottom

local DictPopup = InputContainer:extend{ entry = nil, on_edit = nil, on_ai = nil, page = 1 }

local function body_box(text, width, opts)
    opts = opts or {}
    return TextBoxWidget:new{
        text = text, face = Theme.face(BODY_SIZE), width = width, line_height = BODY_LINE,
        fgcolor = Theme.black, height = opts.height, virtual_line_num = opts.from or 1,
    }
end

function DictPopup:init()
    self.sw, self.sh = Screen:getWidth(), Screen:getHeight()
    self.inner = self.sw - 2 * px(MARGIN)
    self.entry = self.entry or { means = {} }
    self.sections = DictModel.sections(self.entry)
    self:paginate()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.sw, h = self.sh }
    self.ges_events = {
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    if Device:hasKeys() then
        self.key_events = {
            CloseDict = { { Device.input.group.Back } },
            NextDictPage = { { Device.input.group.PgFwd } },
            PrevDictPage = { { Device.input.group.PgBack } },
        }
    end
    self:render()
end

-- Line counts of the sections, then pages of { section, label, from, to } slices.
function DictPopup:paginate()
    local counts = {}
    for index, section in ipairs(self.sections) do
        local box = body_box(section.text, self.inner)
        counts[index] = #box.vertical_string_list
        self.line_h = box.line_height_px
        box:free()
    end
    if not self.line_h then
        local probe = body_box("", self.inner)
        self.line_h = probe.line_height_px
        probe:free()
    end
    local bottom = self.sh - px(BODY_BOTTOM)
    local header = px(TITLE_TOP) + px(TITLE_H) + math.max(1, px(1))
    local word = px(WORD_H) + math.max(1, px(1))
    self.pages = DictModel.paginate(counts, {
        first = bottom - header - word, rest = bottom - header - px(SECTION_GAP),
        label = px(LABEL_H), line = self.line_h, gap = px(SECTION_GAP),
    })
    self.page = math.max(1, math.min(self.page, #self.pages))
end

function DictPopup:titleRow()
    local title = self.entry.baike and _("Encyclopedia") or _("Dictionary")
    return W.spread(self.inner, W.text(title, TITLE_SIZE, { bold = true }),
        W.tappable(HorizontalGroup:new{ W.icon("close", CLOSE_SIZE), W.hspace(CLOSE_INSET) },
            function() self:close() end), px(TITLE_H))
end

function DictPopup:wordRow()
    local row = HorizontalGroup:new{
        align = "center",
        W.text(self.entry.word or "", WORD_SIZE, { max_width = math.floor(self.inner * 0.7) }),
    }
    if self.entry.spell then
        row[#row + 1] = W.hspace(Theme.ref(20))
        row[#row + 1] = W.text(self.entry.spell, SPELL_SIZE,
            { color = Theme.gray, max_width = math.floor(self.inner * 0.28) })
    end
    return VerticalGroup:new{
        W.spread(self.inner, row, W.hspace(0), px(WORD_H) - px(WORD_LIFT)),
        W.vspace(WORD_LIFT),
    }
end

function DictPopup:bottomBar()
    local left = HorizontalGroup:new{ align = "center" }
    local pill = { width = px(Theme.ref(191)), height = BAR_H, size = Theme.ref(30) }
    left[#left + 1] = W.pillButton(_("Edit query"), function()
        self:close()
        if self.on_edit then self.on_edit(self.entry.word) end
    end, pill)
    if self.on_ai then
        left[#left + 1] = W.hspace(Theme.ref(20))
        left[#left + 1] = W.pillButton(_("Ask AI"), function()
            self:close()
            self.on_ai(self.entry.word)
        end, pill)
    end
    local count = #self.pages
    local right = HorizontalGroup:new{
        align = "center",
        W.text(self.page .. " / " .. count, Theme.ref(28)),
        W.hspace(Theme.ref(25)),
        W.pagePill(self.page, count, function() self:turn(-1) end, function() self:turn(1) end),
    }
    return W.spread(self.inner, left, right, px(BAR_H))
end

function DictPopup:render()
    local inner = self.inner
    local content = VerticalGroup:new{
        align = "left",
        W.vspace(TITLE_TOP),
        self:titleRow(),
        W.hline(inner, Theme.light),
    }
    if self.page == 1 then
        content[#content + 1] = self:wordRow()
        content[#content + 1] = W.hline(inner, Theme.light)
    else
        content[#content + 1] = W.vspace(SECTION_GAP)
    end
    if #self.sections == 0 then
        content[#content + 1] = W.vspace(SECTION_GAP)
        content[#content + 1] = W.text(_("No results"), BODY_SIZE, { color = Theme.gray })
    end
    for index, slice in ipairs(self.pages[self.page] or {}) do
        local section = self.sections[slice.section]
        if slice.label then
            if index > 1 then content[#content + 1] = W.vspace(SECTION_GAP) end
            content[#content + 1] = W.spread(inner, W.text(_(section.label), LABEL_SIZE), W.hspace(0), px(LABEL_H))
        end
        content[#content + 1] = body_box(section.text, inner,
            { from = slice.from, height = (slice.to - slice.from + 1) * self.line_h })
    end
    local bar = self:bottomBar()
    bar.overlap_offset = { 0, self.sh - px(BAR_BOTTOM) - bar:getSize().h }
    if self[1] then self[1]:free() end
    self[1] = FrameContainer:new{
        bordersize = 0, padding = 0, margin = 0, background = Theme.white,
        padding_left = px(MARGIN), padding_right = px(MARGIN),
        OverlapGroup:new{
            dimen = Geom:new{ w = inner, h = self.sh }, allow_mirroring = false,
            content, bar,
        },
    }
end

function DictPopup:turn(delta)
    local page = math.max(1, math.min(#self.pages, self.page + delta))
    if page == self.page then return end
    self.page = page
    self:render()
    UIManager:setDirty(self, "ui")
end

function DictPopup:onSwipe(_arg, ges)
    local direction = ges and ges.direction
    if direction == "west" or direction == "north" then self:turn(1)
    elseif direction == "east" or direction == "south" then self:turn(-1) end
    return true
end

function DictPopup:onNextDictPage() self:turn(1) return true end
function DictPopup:onPrevDictPage() self:turn(-1) return true end

function DictPopup:show()
    UIManager:show(self, "ui")
end

function DictPopup:onCloseDict()
    self:close()
    return true
end

function DictPopup:close()
    if self.closed then return end
    self.closed = true
    UIManager:close(self, "ui")
end

return DictPopup
