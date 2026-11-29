-- Scenario: restart KOReader (exit code 85; run-emu.sh relaunches it) to reload plugin code.
local dev = ...
local UIManager = require("ui/uimanager")
dev.log("RESTART requested")
-- Let the inbox mark this file .done before quitting, or it would run again after restart.
UIManager:scheduleIn(0.5, function() UIManager:restartKOReader() end)
