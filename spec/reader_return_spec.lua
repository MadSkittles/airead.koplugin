-- 「‹ 返回原进度」: shown after a jump while KOReader's location history has entries and the
-- reader stays near the jump target; tapping it goes back. Seeking records the origin once.
package.path = "./?.lua;./?/init.lua;" .. package.path

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["ui/event"] = function()
    return { new = function(_self, name, arg) return { name = name, arg = arg } end }
end
package.preload["ui/uimanager"] = function()
    return { scheduleIn = function() end, setDirty = function() end, show = function() end, close = function() end }
end
package.preload["airead.lib.plugin_util"] = function()
    return { tr = function(text) return text end, T = function(text) return text end }
end

local Chrome = require("airead.ui.reader_chrome")

local page = 10
local events = {}
local link = { location_stack = {} }
function link:addCurrentLocationToStack() table.insert(self.location_stack, { page = page }) end
function link:onGoBackLink()
    local location = table.remove(self.location_stack)
    if location then page = location.page end
    return true
end
local host = setmetatable({
    ui = {
        link = link,
        getCurrentPage = function() return page end,
        handleEvent = function(_self, event) events[#events + 1] = event end,
    },
}, { __index = Chrome })

-- No history: no pill, taps fall through to page turning.
expect(host:chromeReturnState() == nil, "no pill without history")
expect(host:onAIReadReturnTap() == false, "tap passes through without the pill")

-- A jump (e.g. from the TOC) adds history; the pill shows on the landing page.
link:addCurrentLocationToStack()
page = 80
expect(host:chromeReturnState() ~= nil, "pill after a jump")
page = 83
expect(host:chromeReturnState() ~= nil, "still near the jump target")
page = 95
expect(host:chromeReturnState() == nil, "hidden after reading on past the target")
page = 81
expect(host:chromeReturnState() ~= nil, "shown again back near the target")

-- Tapping the pill goes back to the saved location and the pill disappears.
expect(host:onAIReadReturnTap() == true and page == 10, "tap returns to the original page")
expect(host:chromeReturnState() == nil, "no pill once the history is used")

-- Going back while older history remains does not show the pill again until a new jump.
link:addCurrentLocationToStack() -- jump 1 from page 10
page = 40
link:addCurrentLocationToStack() -- jump 2 from page 40
page = 70
expect(host:chromeReturnState() ~= nil, "pill after the second jump")
host:onAIReadReturnTap()
expect(page == 40 and #link.location_stack == 1 and host:chromeReturnState() == nil,
    "no pill right after going back, even with older history")
link:addCurrentLocationToStack()
page = 120
expect(host:chromeReturnState() ~= nil, "a new jump shows the pill again")
host:onAIReadReturnTap()
link.location_stack = {}
expect(host:chromeReturnState() == nil, "history cleared")

-- Seeking with the progress slider records the origin once per toolbar session.
host:chromeSeek(0.5)
host:chromeSeek(0.6)
expect(#link.location_stack == 1 and events[#events].name == "GotoPercent", "one origin for repeated seeks")
host:chromeToolbarClosed()
host:chromeSeek(0.7)
expect(#link.location_stack == 2, "a new toolbar session records a new origin")
print(("reader_return_spec: %d checks"):format(checks))
