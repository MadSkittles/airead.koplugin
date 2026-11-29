-- Scenario (any profile, no network): the 查询 result page with fixed entries: 阿德勒 (百科
-- only, two pages, as in the 1.0.0 video) and 山谷 (pinyin, meanings and 百科). Screenshots of
-- each page, with a real tap on ∨ and a swipe back.
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
package.loaded["airead.ui.app.dict_popup"] = nil
package.loaded["airead.lib.app.dict_model"] = nil
local DictPopup = require("airead.ui.app.dict_popup")

local function gesture(kind, x, y, direction)
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, direction = direction, pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end

local ADLER = "阿尔弗雷德·阿德勒（Alfred Adler，1870年-1937年），出生于奥地利维也纳，博士研究生毕业于"
    .. "维也纳大学，奥地利精神病学家，个体心理学创始人，人本主义心理学先驱。阿德勒毕业后先为眼科和"
    .. "内科医生，后转向精神病学，曾追随弗洛伊德探讨神经症问题，1902年参加弗洛伊德周三讨论会，是当时"
    .. "精神分析学派的核心成员之一。1910年任维也纳精神分析学会主席。1911年因突出强调社会因素的作用，"
    .. "公开反对弗洛伊德的泛性论而两人关系破裂，阿德勒创立个体心理学（individual psychology），另建自由"
    .. "精神分析研究会，在1922年至1930年主持召开了五次国际个体心理学会议。1926年任美国哥伦比亚大学的"
    .. "客座教授，1932年他到长岛医学院任美国医学心理学的第一个讲座。1934年定居纽约。著有《超越自卑》"
    .. "《个体心理学的实践与理论》《儿童人格形成及培养》《洞察人性》《生活的科学》等，1937年赴苏格兰"
    .. "亚伯丁做讲演旅行时病逝。\n“我们每个人都有不同程度的自卑感，因为我们都发现我们自己所处的地位是"
    .. "我们希望加以改进的。如果我们一直保持着我们的勇气，便能以直接、实际而完美的方法来改善环境，"
    .. "使我们脱离这种感觉。”"

local popup
local function open(entry)
    popup = DictPopup:new{
        entry = entry,
        on_edit = function(word) dev.log("DICT edit", word) end,
        on_ai = function(word) dev.log("DICT ai", word) end,
    }
    popup:show()
end

local function state(label)
    dev.log("DICT " .. label .. ": page=" .. popup.page .. "/" .. #popup.pages, "sections=" .. #popup.sections,
        "line_h=" .. tostring(popup.line_h))
end

dev.run{
    {0.5, function()
        open({ word = "阿德勒", means = {}, baike = ADLER, found = true })
    end},
    {1.5, function()
        state("adler")
        dev.shot("dict-adler-1")
        -- ∨: the right half of the pager pill at the bottom right
        local Screen = require("device").screen
        local s = Screen:scaleBySize(1)
        gesture("tap", Screen:getWidth() - math.floor(62 * s), Screen:getHeight() - math.floor(48 * s))
    end},
    {1.5, function()
        state("adler p2")
        dev.shot("dict-adler-2")
        local Screen = require("device").screen
        gesture("swipe", math.floor(Screen:getWidth() / 2), math.floor(Screen:getHeight() / 2), "east")
    end},
    {1.2, function()
        state("adler back")
        popup:close()
        open({
            word = "山谷", spell = "shān gǔ", found = true,
            means = { "两山之间低凹而狭窄的地方，中间多有涧溪流过。", "比喻处境低下或人生的低谷。" },
            baike = "山谷是两山间低凹而狭窄处，其间多有涧溪流过。山谷是一种地貌，指两山或两块高地之间的低地，"
                .. "通常由河流长期侵蚀而成，也可由冰川作用、地壳运动形成。",
        })
    end},
    {1.5, function()
        state("shangu")
        dev.shot("dict-shangu")
        popup:close()
        dev.done()
    end},
}
