-- 四角长按: which action each corner runs (defaults as in the closed-source video) and the
-- 1-second rule (KOReader's hold fires earlier; the action runs on release after 1 s).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Corner = require("airead.lib.app.corner_model")

expect(table.concat(Corner.CORNERS, ",") == "top_left,top_right,bottom_left,bottom_right", "corner order")
expect(table.concat(Corner.ACTIONS, ",") == "none,bookmark,refresh", "actions")

local actions = Corner.actions(nil)
expect(actions.top_left == "none" and actions.top_right == "bookmark" and actions.bottom_left == "none"
    and actions.bottom_right == "refresh", "defaults")
actions = Corner.actions({ top_left = "refresh", top_right = "bogus", bottom_left = 3 })
expect(actions.top_left == "refresh" and actions.top_right == "bookmark" and actions.bottom_left == "none",
    "saved choices kept, unknown ones fall back to the default")

-- Held long enough: hold event after the long-press interval, release at least 1 s after
-- the finger went down.
expect(Corner.long_enough(0.5, 0.5), "0.5 s after a 0.5 s hold = 1 s")
expect(not Corner.long_enough(0.2, 0.5), "released early")
expect(Corner.long_enough(0.3, 0.7), "longer long-press interval")
expect(Corner.long_enough(nil, 0.5) and Corner.long_enough(0.6, nil), "unknown times do not block")
print(("app_corner_model_spec: %d checks"):format(checks))
