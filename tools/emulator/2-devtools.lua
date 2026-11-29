-- Dev-only helpers for the desktop emulator. Inactive unless one of these env vars is set:
--   KO_DEVSHOT_AT="8,15"  take screenshots at those seconds after startup
--   KO_DEVSHOT_EXIT=1     quit after the last timed screenshot
--   KO_DEV_SCRIPT=/abs/path/scenario.lua  run a scenario once the UI is up
--   KO_DEV_WATCH=1        run scenarios dropped into $KO_HOME/dev-inbox/*.lua while running
--                         (each file is renamed to .done / .failed; errors go to .err)
-- Screenshots are written to $KO_HOME/screenshots/<name>.png
local at = os.getenv("KO_DEVSHOT_AT")
local script = os.getenv("KO_DEV_SCRIPT")
local watch = os.getenv("KO_DEV_WATCH")
if not at and not script and not watch then return end

local DataStorage = require("datastorage")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local logger = require("logger")

local dev = {}

function dev.shot(name)
    local path = string.format("%s/screenshots/%s.png", DataStorage:getDataDir(), name)
    Screen:shot(path)
    logger.info("DEVSHOT saved", path)
    return path
end

function dev.quit()
    UIManager:quit()
end

-- Log a line that tools can grep for ("DEVLOG ...").
function dev.log(...)
    logger.info("DEVLOG", ...)
end

-- Mark the end of a scenario (tools/ko-run.sh waits for this).
function dev.done(...)
    logger.info("DEVLOG", "SCENARIO_DONE", ...)
end

-- The AIRead plugin instance attached to the current app.
function dev.plugin()
    local app = dev.app()
    return app and app.airead
end

-- Current top-level app: ReaderUI if a book is open, otherwise FileManager.
-- Call it inside dev.run steps: apps don't exist yet when this patch loads.
function dev.app()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then return ReaderUI.instance end
    return require("apps/filemanager/filemanager").instance
end

-- The TouchMenu currently shown by the app's main menu, if any.
function dev.touchmenu()
    local app = dev.app()
    local container = app and app.menu and app.menu.menu_container
    return container and container[1]
end

local function item_text(item)
    if item.text_func then
        local ok, text = pcall(item.text_func)
        if ok then return text end
    end
    return item.text
end

-- Tap the first item of the open TouchMenu whose text contains `needle` (plain match).
function dev.select(needle)
    local menu = dev.touchmenu()
    assert(menu and menu.item_table, "no TouchMenu is open")
    for _i, item in ipairs(menu.item_table) do
        local text = item_text(item)
        if text and text:find(needle, 1, true) then
            menu:onMenuSelect(item)
            return item
        end
    end
    error("menu item not found: " .. needle)
end

-- Run steps sequentially: steps = { {seconds_after_previous, function}, ... }
function dev.run(steps)
    local i = 0
    local function next_step()
        i = i + 1
        local step = steps[i]
        if not step then return end
        UIManager:scheduleIn(step[1], function()
            local ok, err = xpcall(step[2], debug.traceback)
            if not ok then
                logger.err("DEVSCRIPT step", i, "failed:", err)
                dev.shot(string.format("error-step-%d", i))
                if os.getenv("KO_DEVSHOT_EXIT") then UIManager:quit() end
                return
            end
            next_step()
        end)
    end
    next_step()
end

if at then
    local times = {}
    for t in at:gmatch("[%d%.]+") do table.insert(times, tonumber(t)) end
    table.sort(times)
    for i, t in ipairs(times) do
        UIManager:scheduleIn(t, function()
            dev.shot("devshot-" .. t)
            if i == #times and os.getenv("KO_DEVSHOT_EXIT") and not script then
                UIManager:quit()
            end
        end)
    end
end

if script then
    local chunk, err = loadfile(script)
    if not chunk then
        logger.err("DEVSCRIPT load failed:", err)
    else
        logger.info("DEVSCRIPT running", script)
        chunk(dev)
    end
end

if watch then
    local lfs = require("libs/libkoreader-lfs")
    local inbox = DataStorage:getDataDir() .. "/dev-inbox"
    if lfs.attributes(inbox, "mode") ~= "directory" then lfs.mkdir(inbox) end
    local function write(path, text)
        local f = io.open(path, "w")
        if f then f:write(text) f:close() end
    end
    local function poll()
        local names = {}
        for name in lfs.dir(inbox) do
            if name:match("%.lua$") then table.insert(names, name) end
        end
        table.sort(names)
        for _i, name in ipairs(names) do
            local path = inbox .. "/" .. name
            local running = path .. ".running"
            if os.rename(path, running) then
                logger.info("DEVINBOX running", name)
                local chunk, load_err = loadfile(running)
                local ok, run_err = false, load_err
                if chunk then ok, run_err = xpcall(function() chunk(dev) end, debug.traceback) end
                os.rename(running, path .. (ok and ".done" or ".failed"))
                if not ok then
                    logger.err("DEVINBOX failed", name, tostring(run_err))
                    write(path .. ".err", tostring(run_err))
                end
            end
        end
        UIManager:scheduleIn(1, poll)
    end
    logger.info("DEVINBOX watching", inbox)
    UIManager:scheduleIn(2, poll)
end
