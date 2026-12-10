-- Scenario (MOCK profile): the 划线想法与笔记 switches. A 章节版 book with its underlines matched:
-- this book's switch, 划线想法 in the 排版 panel's title row next to 首行缩进 (a real tap), hides
-- them for this book at once and shows them again; with the master switch off they stay hidden,
-- the switch shows off and a tap changes nothing. Each toggle is timed (the text is restyled).
-- Both switches are restored.
-- Expect every "SWITCH ..." verdict line to end with "ok".
local dev = ...
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
assert(dev.plugin().settings.mock_endpoint, "mock-annotation-switches must run in the mock profile")
local BOOK = "900010"

local function reader()
    local ReaderUI = require("apps/reader/readerui")
    return ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance or nil
end
local function reader_plugin() return reader() and reader().airead end
local function verdict(label, ok, detail)
    dev.log(("SWITCH %s: %s %s"):format(label, tostring(detail), ok and "ok" or "FAILED"))
end
local function shelf_book(id)
    for _i, book in ipairs(dev.plugin():getAppShelfSnapshot().books) do
        if tostring(book.bookId) == id then return book end
    end
    error("not on the mock shelf: " .. id)
end
local function close_dialogs()
    for _i = #UIManager._window_stack, 1, -1 do
        local widget = UIManager._window_stack[_i].widget
        if widget and widget.text and not widget.title_bar then UIManager:close(widget) end
    end
end
-- Poll `ready` every half second, at most `seconds`, then go on with done(ok).
local function wait_for(ready, seconds, done)
    local started = os.time()
    local function poll()
        local ok, value = pcall(ready)
        if ok and value then return done(true) end
        if os.time() - started > seconds then return done(false) end
        UIManager:scheduleIn(0.5, poll)
    end
    poll()
end
-- Widgets taking a tap.
local function tappables(widget, out)
    out = out or {}
    if type(widget) ~= "table" then return out end
    if widget.onTapApp and widget.dimen and widget.callback then out[#out + 1] = widget end
    for index = 1, #widget do tappables(widget[index], out) end
    return out
end
local function tap(widget)
    -- A missing widget fails its verdict; an error here would end KOReader (these steps run
    -- outside dev.run's protection).
    if not widget then return dev.log("SWITCH nothing to tap") end
    local d = widget.dimen
    UIManager:sendEvent(Event:new("Gesture", {
        ges = "tap", pos = Geom:new{ x = d.x + math.floor(d.w / 2), y = d.y + math.floor(d.h / 2), w = 0, h = 0 },
        time = require("ui/time").now(),
    }))
end
local function has_text(widget, text)
    if type(widget) ~= "table" then return false end
    if widget.text == text then return true end
    for index = 1, #widget do
        if has_text(widget[index], text) then return true end
    end
    return false
end
local function labelled(plugin, label)
    for _i, widget in ipairs(tappables(plugin._chrome_toolbar)) do
        if has_text(widget, label) then return widget end
    end
end
-- This book's switch: the tappable labelled 划线想法 in the panel's title row (with 首行缩进).
local function book_row(plugin) return labelled(plugin, "划线想法") end
-- The switch drawn on (a black track) or off. (Colours are cdata: comparing one with nil
-- raises in its __eq, so their type is tested.)
local function shows_on(widget)
    local function find(w)
        if type(w) ~= "table" then return nil end
        if w.radius and w.bordersize and type(w.background) == "cdata" and w.padding then return w end
        for index = 1, #w do
            local found = find(w[index])
            if found then return found end
        end
    end
    local track = find(widget)
    return track and track.background == require("airead.ui.app.theme").black
end
local function state(label)
    local p = reader_plugin()
    local overlay = p and p._xpointer_overlay
    local book_id = p and p:annotationBookId()
    local hidden = book_id and p:_annotationStore():get(book_id, "meta", "hidden")
    dev.log("SWITCH", label, "shown=", tostring(p and p:annotationsShown()),
        "overlay_enabled=", tostring(overlay and overlay.enabled), "records=", tostring(overlay and #(overlay.records or {})),
        "meta_hidden=", tostring(hidden))
    return p, overlay, hidden
end

local steps = {}
local function next_step()
    local step = table.remove(steps, 1)
    if step then UIManager:scheduleIn(0.5, step) else dev.done() end
end

steps[#steps + 1] = function()
    if reader() then reader():onHome() end
    UIManager:scheduleIn(2.5, next_step)
end
steps[#steps + 1] = function()
    local app = dev.plugin()
    app:setAnnotationsMasterOn(true)
    -- Downloaded afresh: while the underlines are matched (automatically, after the open), the
    -- read-ahead downloading the next chapters writes their sources into the book's database
    -- (the match retries when it is busy).
    if app.settings:get_book(BOOK) then dev.log("SWITCH reset: cleared=", tostring(app:clearBookCache(BOOK))) end
    app:appStartReading(shelf_book(BOOK))
    wait_for(function() return reader_plugin() ~= nil end, 30, function() UIManager:scheduleIn(4, next_step) end)
end
steps[#steps + 1] = function()
    local p = reader_plugin()
    if not p:bookAnnotationsOn() then p:setBookAnnotationsOn(true) end
    -- The file's underlines are downloaded and matched automatically after the open.
    wait_for(function() return p._external_annotation_sync == nil and p._xpointer_overlay
        and #(p._xpointer_overlay.records or {}) > 0 end, 90, function(ok)
        close_dialogs()
        local _p, overlay = state("matched")
        verdict("underlines matched and shown", ok and overlay.enabled == true, "records=" .. #(overlay.records or {}))
        dev.shot("switch-lines")
        UIManager:scheduleIn(1, next_step)
    end)
end
steps[#steps + 1] = function()
    reader_plugin():showWeReadReaderToolbar("typeset")
    UIManager:scheduleIn(1.5, function()
        dev.shot("switch-panel")
        local p = reader_plugin()
        local row, indent = book_row(p), labelled(p, "首行缩进")
        local function middle(w) return w.dimen.y + w.dimen.h / 2 end
        verdict("the switch is in the 排版 title row, before 首行缩进", row ~= nil and indent ~= nil
            and math.abs(middle(row) - middle(indent)) < 4 and row.dimen.x + row.dimen.w <= indent.dimen.x,
            row and indent and ("y=" .. row.dimen.y .. "/" .. indent.dimen.y .. " x=" .. row.dimen.x .. "/" .. indent.dimen.x) or "-")
        verdict("it shows on", shows_on(row) == true, tostring(shows_on(row)))
        local started = require("ui/time").now()
        tap(row)
        UIManager:scheduleIn(2, function()
            local _p, overlay, hidden = state("book off")
            verdict("a tap hides this book's underlines", overlay.enabled == false and hidden == true and p:annotationsMasterOn(),
                "overlay_enabled=" .. tostring(overlay.enabled))
            verdict("the switch shows off", shows_on(book_row(p)) == false, tostring(shows_on(book_row(p))))
            dev.log("SWITCH tap to settled (ms, upper bound):",
                require("ui/time").to_ms(require("ui/time").now() - started))
            dev.shot("switch-book-off")
            tap(book_row(p))
            UIManager:scheduleIn(2, next_step)
        end)
    end)
end
steps[#steps + 1] = function()
    local p, overlay, hidden = state("book on")
    verdict("a second tap shows them again", overlay.enabled == true and hidden == nil, "overlay_enabled=" .. tostring(overlay.enabled))
    -- How long a toggle takes (restyling the text included).
    local time = require("ui/time")
    local t0 = time.now()
    p:toggleBookAnnotations()
    local t1 = time.now()
    p:toggleBookAnnotations()
    local t2 = time.now()
    dev.log("SWITCH toggle ms: off=", time.to_ms(t1 - t0), "on=", time.to_ms(t2 - t1))
    -- The master switch off: hidden whatever the book says, and the row says so.
    p:setAnnotationsMasterOn(false)
    p._chrome_toolbar:refresh()
    UIManager:scheduleIn(1.5, function()
        local _p, master_overlay = state("master off")
        verdict("master off hides them", master_overlay.enabled == false and p:bookAnnotationsOn(), "book switch kept on")
        verdict("with the master off the switch shows off", shows_on(book_row(p)) == false,
            tostring(shows_on(book_row(p))))
        dev.shot("switch-master-off")
        local before = p:_annotationStore():get(p:annotationBookId(), "meta", "hidden")
        tap(book_row(p))
        UIManager:scheduleIn(1.5, function()
            local after = p:_annotationStore():get(p:annotationBookId(), "meta", "hidden")
            verdict("with the master off the row changes nothing", before == after and after == nil, tostring(after))
            p:setAnnotationsMasterOn(true)
            UIManager:scheduleIn(1, next_step)
        end)
    end)
end
steps[#steps + 1] = function()
    local _p, overlay = state("restored")
    verdict("both on again", overlay.enabled == true, "overlay_enabled=" .. tostring(overlay.enabled))
    local p = reader_plugin()
    if p._chrome_toolbar then p._chrome_toolbar:close() end
    UIManager:scheduleIn(1, next_step)
end

dev.run{ { 0.2, next_step } }
