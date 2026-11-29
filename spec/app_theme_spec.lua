-- 字体大小: the App interface text scales (小 / 标准 / 大 / 特大); reading typesetting is separate.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
package.preload["ffi/blitbuffer"] = function()
    return { COLOR_BLACK = 0, COLOR_WHITE = 1, COLOR_DARK_GRAY = 2, COLOR_LIGHT_GRAY = 3, COLOR_GRAY = 4 }
end
package.preload["device"] = function()
    return { screen = { scaleBySize = function(_self, value) return value end } }
end
package.preload["ui/font"] = function()
    return { getFace = function(_self, name, size) return { name = name, size = size } end }
end

local Theme = require("airead.ui.app.theme")
expect(Theme.face(20).size == 20, "standard size")
expect(table.concat(Theme.FONT_SCALES, ",") == "0.9,1,1.1,1.2", "scale steps")
Theme.setFontScale(1.1)
expect(Theme.face(20).size == 22 and Theme.face(15).size == 17, "larger interface text (rounded)")
Theme.setFontScale(0.9)
expect(Theme.face(20).size == 18, "smaller interface text")
Theme.setFontScale(5)
expect(Theme.fontScale() == 1.2, "clamped to the largest step")
Theme.setFontScale("bogus")
expect(Theme.fontScale() == 1, "unknown value: standard")
print(("app_theme_spec: %d checks"):format(checks))
