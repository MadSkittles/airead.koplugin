-- Run from a built KOReader runtime with an isolated KO_HOME:
-- ./luajit /repo/spec/koreader/airead_about_smoke.lua /repo /evidence
-- Optional third argument: SimpleUI plugin directory, to exercise its real close hook.
-- Native menu layout and fonts at three screen sizes; no network or accounts.
-- luacheck: globals fastforward_ui_events
local repo, evidence = assert(arg[1]), assert(arg[2])
require("setupkoenv")
package.path = "spec/front/unit/?.lua;" .. repo .. "/?.lua;" .. package.path
require("commonrequire")
G_reader_settings:saveSetting("language", "zh_CN")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen
local BB = require("ffi/blitbuffer")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Menu = require("airead.ui.menu")
local TouchMenu = require("ui/widget/touchmenu")
local QuickMenu = require("airead.ui.end_of_book_dialog")
local host = setmetatable({
    ui = {},
    version = "test",
    updater = { available_version = function() return nil end },
    settings = { get = function(_self, key, default)
        if key == "read_report" then return { mode = "auto" } end
        return default or {}
    end },
    safeCallback = function(_self, _label, callback) return callback end,
    detectWeReadBook = function() return "fixture-book" end,
    _xpointerOverlayPrototypeAvailable = function() return true end,
    _annotationBinding = function() return nil end,
}, { __index = Menu })
local Report = require("airead.ui.read_report")
local Annotations = require("airead.ui.annotation_sync_controller")
local simpleui, filemanager
local homescreen_returns = 0
if arg[3] then
    package.path = arg[3] .. "/?.lua;" .. package.path
    G_reader_settings:saveSetting("start_with", "homescreen_simpleui")
    filemanager = require("apps/filemanager/filemanager")
    -- Only the homepage renderer is a fixture; popup cleanup runs the actual SimpleUI hook.
    package.loaded["sui_homescreen"] = {
        show = function() homescreen_returns = homescreen_returns + 1 end,
    }
    simpleui = require("sui_patches")
end

local function top()
    return UIManager._window_stack[#UIManager._window_stack].widget
end

local function draw(name)
    fastforward_ui_events()
    Screen:shot(evidence .. "/" .. name .. ".png")
end

for _, size in ipairs({ { 600, 800 }, { 800, 600 }, { 1072, 1448 } }) do
    local width, height = size[1], size[2]
    Screen.bb:free()
    Screen.bb = BB.new(width, height)
    local background = WidgetContainer:new{
        dimen = Screen:getSize(),
        covers_fullscreen = true,
        paintTo = function(_self, buffer) buffer:fill(BB.COLOR_WHITE) end,
    }
    if simpleui then
        filemanager.instance = background
        simpleui.patchUIManagerClose({ ui = background, _goalTapCallback = function() end })
    end
    UIManager:show(background)
    for _, mode in ipairs({ "filemanager", "reader", "about" }) do
        host.ui.document = mode == "reader" and { file = "/fixtures/book.epub" } or nil
        local items = mode == "about" and host:getAboutMenuItems() or host:getMainMenuItems()
        items.icon = "appbar.menu"
        local menu = TouchMenu:new{ width = width, tab_item_table = { items } }
        UIManager:show(menu)
        draw(mode .. "-menu-" .. width .. "x" .. height)
        for _, item in ipairs(items) do
            assert(item.text ~= "升级到更完整的微信读书？", "the closed-source edition promotion is gone")
        end
        if mode == "about" then assert(items[1].text:find("版本", 1, true), "version is the first about item") end
        menu:onClose()
        assert(top() == background)
    end
    assert(host.showClosedSourceInfo == nil)

    local quick = QuickMenu.show({ show_chapter_nav = true, show_next_chapter = true })
    draw("quick-menu-" .. width .. "x" .. height)
    assert(quick.dimen.y >= 0 and quick.dimen.y + quick.dimen.h <= height,
        "quick menu extends beyond the screen")
    assert(#quick.buttons == 5, "quick menu should not include an edition guide")
    quick.buttons[#quick.buttons][1].callback()
    fastforward_ui_events()
    assert(top() == background)

    host.ui.document = { file = "/fixtures/book.epub" }
    local guides = host:getMainMenuItems()
    for _, item in ipairs(Report.getReadReportMenuItems(host)) do guides[#guides + 1] = item end
    for _, item in ipairs(Annotations.getUnifiedAnnotationMenuItems(host)) do guides[#guides + 1] = item end
    for _, item in ipairs(guides) do
        assert(not (item.text and item.text:find("（闭源版）", 1, true)),
            "separate feature promotions should be removed")
    end
    assert(top() == background)
    assert(homescreen_returns == 0, "closing menus must not trigger SimpleUI homepage restoration")
    UIManager:close(background)
    assert(#UIManager._window_stack == 0)
end
UIManager:quit()
print("PASS: menus without the edition promotion, quick menu, three screen sizes")
