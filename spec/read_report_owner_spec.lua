-- One reading-time ticker per KOReader process. Each FileManager and ReaderUI has its own plugin
-- instance; with 仅在阅读时上报 off the ticker of a closed instance kept going next to the new
-- one, and every switch between the shelf and a book added one more (each forking every tick).
package.path = "./?.lua;./?/init.lua;" .. package.path

package.preload["airead.lib.content"] = function() return {} end
package.preload["airead.lib.protocol"] = function() return {} end
package.preload["airead.lib.logger"] = function()
    return {
        scoped = function()
            local noop = function() end
            return { dbg = noop, info = noop, warn = noop, err = noop }
        end,
    }
end

local ReadReport = require("airead.lib.read_report")

local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local function make_report(name)
    local report = setmetatable({ name = name, generation = 0, ticks = 0, scheduled = {} }, ReadReport)
    report.settings = {
        get = function(_self, key)
            if key == "read_report" then return { enabled = true, interval_seconds = 30 } end
        end,
    }
    report.scheduler = {
        scheduleIn = function(_self, _delay, fn) table.insert(report.scheduled, fn) end,
        unschedule = function() end,
    }
    report.resolve_target = function() return "900001", "书", "manual" end
    report._tick = function(self) self.ticks = self.ticks + 1 end
    return report
end

-- The shelf's instance starts; then a book opens with its own instance.
local shelf, reader = make_report("shelf"), make_report("reader")
expect(shelf:start("plugin_start") and #shelf.scheduled == 1, "the shelf's ticker runs")
expect(reader:start("reader_ready") and #reader.scheduled == 1, "the reader's ticker runs")

-- The older ticker gives way at its next tick, the new one reports.
shelf.scheduled[1]()
expect(shelf.ticks == 0 and shelf.task == nil, "the shelf's ticker stopped itself")
reader.scheduled[1]()
expect(reader.ticks == 1, "the reader's ticker reports")

-- Stopping frees the place; the next start takes it.
reader:stop("document_closed")
local next_shelf = make_report("next shelf")
expect(next_shelf:start("plugin_start"), "a new start")
next_shelf.scheduled[1]()
expect(next_shelf.ticks == 1, "the new ticker reports")

-- A stopped instance that starts again takes over, the other gives way.
expect(reader:start("resume"), "started again")
next_shelf.scheduled[#next_shelf.scheduled + 1] = next_shelf.task
next_shelf.scheduled[#next_shelf.scheduled]()
expect(next_shelf.ticks == 1 and next_shelf.task == nil, "the other gave way")
print(("read_report_owner_spec: %d checks"):format(checks))
