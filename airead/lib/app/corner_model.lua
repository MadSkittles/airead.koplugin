--[[--
四角长按 (pure): the action each screen corner runs on a 1-second hold, and the hold check.
KOReader reports a hold after its long-press interval (0.5 s by default); the action runs
when the finger is released at least 1 s after it went down (earlier release cancels).
]]

local CornerModel = {}

CornerModel.CORNERS = { "top_left", "top_right", "bottom_left", "bottom_right" }
CornerModel.ACTIONS = { "none", "bookmark", "refresh" }
-- As configured in the closed-source demo: 右上角 添加／取消书签, 右下角 全屏刷新.
CornerModel.DEFAULTS = { top_left = "none", top_right = "bookmark", bottom_left = "none", bottom_right = "refresh" }

local KNOWN = {}
for _i, action in ipairs(CornerModel.ACTIONS) do KNOWN[action] = true end

--- corner -> action from the saved table (unknown or missing entries use the defaults).
function CornerModel.actions(saved)
    saved = type(saved) == "table" and saved or {}
    local result = {}
    for _i, corner in ipairs(CornerModel.CORNERS) do
        result[corner] = KNOWN[saved[corner]] and saved[corner] or CornerModel.DEFAULTS[corner]
    end
    return result
end

--- held_s: seconds between the hold event and the release; interval_s: KOReader's
-- long-press interval. Unknown values do not block the action.
function CornerModel.long_enough(held_s, interval_s)
    if not held_s then return true end
    return held_s + (interval_s or 0.5) >= 1 - 1e-6
end

return CornerModel
