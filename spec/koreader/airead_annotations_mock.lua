-- luacheck: globals disable_plugins load_plugin
-- Real KOReader/HTTP/SQLite regression for chapter mapping and annotation jobs.
-- Start scripts/mock_weread.py with a fresh --run-dir; run from the KOReader
-- runtime with KO_HOME=<run-dir>/profile and EMULATE_READER=1. See docs/mock-weread.md.
require('setupkoenv')
local home = assert(os.getenv('KO_HOME'))
package.path = 'spec/front/unit/?.lua;' .. package.path
require('commonrequire')
disable_plugins()
G_reader_settings:saveSetting('language', 'zh_CN')
G_reader_settings:saveSetting('extra_plugin_paths', { home .. '/plugins' })
load_plugin('airead.koplugin')
package.path = home .. '/plugins/airead.koplugin/?.lua;' .. package.path
local UIManager = require('ui/uimanager')
local Screen = require('device').screen
-- KOReader's dummy framebuffer defaults to 600x800 regardless of SDL env.
-- Size its real BlitBuffer explicitly for offscreen layout coverage.
local width = tonumber(os.getenv('EMULATE_READER_W')) or 600
local height = tonumber(os.getenv('EMULATE_READER_H')) or 800
if Screen:getWidth() ~= width or Screen:getHeight() ~= height then
    local BB = require('ffi/blitbuffer')
    Screen.bb:free()
    Screen.bb = BB.new(width, height)
    Screen.bb:fill(BB.COLOR_WHITE)
    Screen.screen_size = Screen:getRawSize()
end
assert(Screen:getWidth() == width and Screen:getHeight() == height)
print(string.format('Framebuffer: %dx%d', width, height))
local socket = require('socket')
local ffiutil = require('ffi/util')
local json = require('json')
local http = require('socket.http')
local ltn12 = require('ltn12')
local settings = require('airead.lib.settings'):new()
assert(settings.mock_endpoint and settings.data_dir:match('/airead%-mock$'))
local function control(values)
    local chunks, body = {}, values and json.encode(values)
    local _, status = http.request { url = settings.mock_endpoint .. (values and '/__control' or '/__state'),
        method = values and 'POST' or 'GET', headers = { ['Content-Type'] = 'application/json',
            ['Content-Length'] = body and #body or 0 },
        source = body and ltn12.source.string(body), sink = ltn12.sink.table(chunks) }
    assert(status == 200, tostring(status))
    return json.decode(table.concat(chunks))
end
local function annotation_requests()
    local count = 0
    for _, row in ipairs(control().requests) do
        if row.api == '/book/underlines' or row.api == '/book/readreviews' then count = count + 1 end
    end
    return count
end
UIManager:setRunForeverMode()
UIManager:setInputTimeout(0)
local function pump_until(predicate, timeout)
    local deadline = socket.gettime() + (timeout or 15)
    repeat
        UIManager:handleInput()
        if predicate() then return end
        assert(socket.gettime() < deadline, 'UI condition timed out')
        ffiutil.usleep(10000)
    until false
end
local function pump_for(seconds)
    local deadline = socket.gettime() + seconds
    pump_until(function() return socket.gettime() >= deadline end, seconds + 3)
end
local function dismiss_info()
    local top = UIManager._window_stack[#UIManager._window_stack]
    if top and getmetatable(top.widget) == require('ui/widget/infomessage') then UIManager:close(top.widget) end
end
local function shot(name)
    UIManager:forceRePaint()
    Screen:shot(home .. '/../evidence/' .. name .. '.png')
end
local Content = require('airead.lib.content')
local client = require('airead.lib.client'):new(settings)
local book = client:get_book_info('900001')
Content.ensure_reader_state(client, book)
local chapters = Content.fetch_catalog(client, book)
Content.save_catalog_cache(client, settings, book, chapters)
local path = Content.fetch_chapters_epub(client, settings, book, chapters, { suffix = 'annotation-test' })
settings:set('books', { [book.bookId] = book }); settings:flush()
local reader, plugin
local function open_reader(automatic)
    reader = require('apps/reader/readerui'):new { dimen = Screen:getSize(),
        document = require('document/documentregistry'):openDocument(path) }
    UIManager:show(reader)
    plugin = assert(reader.airead)
    -- The manual sections count every request: the automatic work (划线想法与笔记 on) is held
    -- off, except in the section about it.
    if not automatic then plugin.automateAnnotations = function() return nil end end
    pump_for(0.3)
end
open_reader()
local picker = assert(plugin:chooseAnnotationChapters())
assert(picker.model.count == 0 and picker.model.by_uid['1'] and picker.model.by_uid['6'])
local first = picker.model.by_uid['1']
assert(first.chapter and first.state == 'ready_to_fetch')
shot('01-matched-default-unchecked')
-- Native checkbox changes only one chapter, not its siblings.
picker.layout[2][1].callback()
pump_until(function() return picker.model.count == 1 end)
assert(picker.model.count == 1 and picker.model.by_uid['2'].selected)
picker:edit(first)
local menu = UIManager._window_stack[#UIManager._window_stack].widget
assert(menu.choices and menu.on_remove, 'native chapter chooser')
shot('02-change-chapter-menu')
menu.action_button.callback()
pump_until(function() return not picker.model.by_uid['1'] end)
assert(not picker.model.by_uid['1'] and picker.model.count == 1)
local unmatched = picker.model.nodes[first.index]
assert(not unmatched.chapter and not unmatched.selectable)
shot('03-unmatched-keeps-selection')
picker:edit(unmatched)
menu = UIManager._window_stack[#UIManager._window_stack].widget
menu.layout[1][1].callback()
pump_until(function() return picker.model.by_uid['1'] ~= nil end)
assert(picker.model.by_uid['1'] and picker.model.by_uid['2'].selected and picker.model.count == 1)
-- Slow real HTTP request, real progress dialog, real Trapper child.
control { match = '/book/readreviews', delay = 3, times = 0 }
picker.action_button.callback()
pump_until(function()
    local r = plugin._external_annotation_sync
    return r and r.progress and r.progress.dismiss_callback
        and plugin:_annotationStore():get('900001', 'download', '2')
end)
local request = plugin._external_annotation_sync
shot('04-cancel-during-thought-request')
local elapsed, requested_at = nil, socket.gettime()
UIManager:scheduleIn(0.1, function()
    request.progress.buttons[1][1].callback()
    elapsed = socket.gettime() - requested_at
end)
pump_until(function() return elapsed ~= nil end)
assert(elapsed < 0.6 and not plugin._external_annotation_sync, 'cancel blocked on HTTP')
local context = plugin:_prepareAnnotationContext(false)
local store = context.store
assert(store:get('900001', 'download', '2') and not store:get('900001', 'source_status', '2'))
pump_for(3.2)
assert(not plugin._external_annotation_sync and not store:get('900001', 'source_status', '2'), 'late response wrote source')
print(string.format('PASS: real dialog cancellation %.3fs; checkpoint retained; late response ignored', elapsed))
control { match = '', delay = 0, times = 0 }
local before_resume = annotation_requests()
plugin:startUnifiedAnnotationSync { chapters = { chapters[2] } }
pump_until(function() return plugin._external_annotation_sync ~= nil end)
pump_until(function() return not plugin._external_annotation_sync end)
assert(annotation_requests() == before_resume + 1, 'manual resume must request only the remaining thoughts batch')
context = plugin:_prepareAnnotationContext(false)
assert(context.statuses[store:projectionKey(context.document_key, '2')], 'manual matching did not finish')
assert(store:get('900001', 'source', '2').underlines[1].metadata == json.decode('null'),
    'HTTP/worker/SQLite roundtrip lost the JSON null fixture')
dismiss_info()
picker = plugin:chooseAnnotationChapters()
assert(picker.model.by_uid['2'].state == 'matched' and picker.model.count == 0)
shot('05-retrieved-default-unchecked')
picker:onClose()
-- 划线想法与笔记, automatic work in the real runtime. Hidden: nothing is asked of WeRead.
-- Shown: the chapters around the reader are downloaded in the background process (pages keep
-- turning) and then matched here; a reopen asks nothing more. Turning a switch off stops a
-- running download and the one queued after it; without a background process nothing is
-- downloaded on the reader's thread instead.
local Event = require('ui/event')
local function requests_for(api, chapter)
    local count = 0
    for _, row in ipairs(control().requests) do
        if row.api == api and tostring(row.chapter) == tostring(chapter) then count = count + 1 end
    end
    return count
end
local function reopen(automatic)
    reader:onClose(); open_reader(automatic)
end
-- The reader goes to chapter 4, where an unfinished download waits (its underlines saved).
context = plugin:_prepareAnnotationContext(false); store = context.store
reader:handleEvent(Event:new('GotoXPointer', assert(context.ranges['4']).start_xpointer))
pump_for(0.3)
local ok, data = plugin.client:get_chapter_underlines('900001', 4)
assert(ok)
store:put('900001', 'download', '4', { underlines = data.underlines, next_batch = 1, revision = '1' }, '4')
local underlines_4 = requests_for('/book/underlines', 4)
local before_hidden = annotation_requests()
for _, hidden in ipairs({ 'master', 'book' }) do
    if hidden == 'master' then
        plugin:setAnnotationsMasterOn(false)
    else
        plugin:setAnnotationsMasterOn(true)
        plugin:setBookAnnotationsOn(false)
    end
    reopen(true)
    pump_for(4)
    assert(not plugin._external_annotation_sync and annotation_requests() == before_hidden,
        'hidden underlines were downloaded (' .. hidden .. ' switch off)')
    assert(plugin:_annotationStore():get('900001', 'download', '4'), 'opening lost the checkpoint')
end
print('PASS: master switch off, then this book only: real reopens ask WeRead nothing; checkpoint kept')
-- This book's switch on again: the work starts at once, in the background process.
control { match = '/book/readreviews', delay = 2, times = 0 }
plugin:setBookAnnotationsOn(true)
pump_until(function()
    return plugin._external_annotation_sync and plugin._external_annotation_sync.worker_handle
end)
assert(not plugin._external_annotation_sync.progress, 'background showed progress UI')
local ticks, max_gap, previous = 0, 0, socket.gettime()
local function tick()
    local now = socket.gettime()
    ticks, max_gap, previous = ticks + 1, math.max(max_gap, now - previous), now
    if plugin._external_annotation_sync then UIManager:scheduleIn(0.1, tick) end
end
UIManager:scheduleIn(0.1, tick)
local page = reader:getCurrentPage()
reader.rolling:onGotoPage(page + 1)
pump_for(0.2)
assert(reader:getCurrentPage() == page + 1)
shot('06-page-turn-during-automatic-download')
pump_until(function() return not plugin._external_annotation_sync end, 30)
assert(ticks >= 10 and max_gap < 0.6, 'background worker blocked UI ticks')
-- Downloaded: matched here, without a question, a moment later.
pump_until(function()
    context = plugin:_prepareAnnotationContext(false); store = context.store
    return not plugin._external_annotation_sync
        and context.statuses[store:projectionKey(context.document_key, '4')] ~= nil
        and context.statuses[store:projectionKey(context.document_key, '5')] ~= nil
end, 30)
assert(requests_for('/book/underlines', 4) == underlines_4, 'the saved underlines were downloaded again')
assert(requests_for('/book/underlines', 5) >= 1 and store:get('900001', 'source_status', '5'),
    'the next chapter was not downloaded')
dismiss_info()
shot('07-matched-automatically')
local settled = annotation_requests()
control { match = '', delay = 0, times = 0 }
reopen(true)
pump_for(5)
-- Your own notes may still be fetched and matched after the other readers' work.
pump_until(function() return not plugin._external_annotation_sync end, 15)
assert(annotation_requests() == settled, 'a reopen downloaded the chapters again')
print(string.format('PASS: shown again, background download (%d UI ticks, maximum gap %.3fs) then matched '
    .. 'here; reopen asks nothing more', ticks, max_gap))
-- A switch off stops a running download and the one queued after it; what was saved stays.
for index, uid in ipairs({ 3, 6 }) do
    control { match = '/book/readreviews', delay = 2, times = 0 }
    plugin:prefetchChapterAnnotations(book, chapters[uid])
    -- Wait on the worker's progress channel, rather than reopening SQLite
    -- every UI tick while the child is committing its first checkpoint.
    pump_until(function()
        local job = plugin.prefetch_worker.job
        local state = job and plugin.prefetch_worker:_decode(job.progress_path)
        return state and state.stage == 'thoughts'
    end)
    pump_for(0.5)
    plugin:prefetchChapterAnnotations(book, chapters[1])
    assert(plugin._annotation_pending_prefetch)
    if index == 1 then plugin:setAnnotationsMasterOn(false) else plugin:setBookAnnotationsOn(false) end
    assert(plugin._external_annotation_sync.cancelled and not plugin._annotation_pending_prefetch)
    page = reader:getCurrentPage()
    reader.rolling:onGotoPage(page + 1)
    pump_for(0.2)
    assert(reader:getCurrentPage() == page + 1)
    pump_until(function() return not plugin._external_annotation_sync end, 8)
    assert(store:get('900001', 'download', tostring(uid))
        and not store:get('900001', 'source_status', tostring(uid))
        and not store:get('900001', 'download', '1'), 'a switch off lost progress or launched queued work')
    control { match = '', delay = 0, times = 0 }
    if index == 1 then plugin:setAnnotationsMasterOn(true) else plugin:setBookAnnotationsOn(true) end
    pump_until(function() return not plugin._external_annotation_sync end, 15)
end
-- No background process: nothing is downloaded on the reader's thread instead.
local runner, before_unavailable = plugin.prefetch_worker.runner, annotation_requests()
plugin.prefetch_worker.runner = nil -- fault at the subprocess-launch boundary
store:put('900001', 'source_status', '5', nil)
plugin:automateAnnotations('test')
pump_for(0.4)
assert(not plugin._external_annotation_sync and annotation_requests() == before_unavailable,
    'unavailable subprocess fell back to UI network work')
plugin.prefetch_worker.runner = runner
-- Your notes made in the WeRead app (the mock: underlines in chapters 2 and 4, a thought in
-- chapter 3): fetched in the background process once the other readers' work is done (kept:
-- the 笔记 page's copy), matched here for the chapters around the reader and drawn in their
-- own style; a tap on your thought shows it first. Not fetched again within ten minutes.
local function own_requests()
    local count = 0
    for _, row in ipairs(control().requests) do
        if row.api == '/book/bookmarklist' or row.api == '/review/list/mine' then count = count + 1 end
    end
    return count
end
local kept = assert(plugin:ownNotesKept('900001'), 'your notes were not fetched')
assert(#kept.marks.updated == 2 and #kept.reviews.reviews == 1, 'your notes were not kept whole')
local fetched = own_requests()
assert(fetched >= 2, 'your notes were not asked of WeRead')
context = plugin:_prepareAnnotationContext(false); store = context.store
reader:handleEvent(Event:new('GotoXPointer', assert(context.ranges['3']).start_xpointer))
local own_key = store:projectionKey(context.document_key, '3')
pump_until(function()
    return not plugin._external_annotation_sync and store:get('900001', 'own_projection', own_key) ~= nil
end, 30)
local mine = store:get('900001', 'own_projection', own_key).records
assert(#mine == 1 and mine[1].style == 'own_review', 'your thought was not matched in chapter 3')
assert(own_requests() == fetched, 'your notes were fetched again within ten minutes')
-- Its page: drawn (a solid line, a mark at its end), and a tap on it shows your thought first.
reader:handleEvent(Event:new('GotoXPointer', mine[1].pos0))
pump_for(0.3)
UIManager:forceRePaint()
shot('09-own-thought-drawn')
local tap, widest, painted = nil, 0, {}
for _, entry in ipairs(plugin._xpointer_overlay.visible) do
    local rect = entry.rect
    painted[#painted + 1] = string.format('%s@%d,%d+%d', tostring(entry.record.style), rect.x, rect.y, rect.w)
    if entry.record.style == 'own_review' and rect.w > widest then
        tap, widest = { x = rect.x + math.floor(rect.w / 2), y = rect.y + math.floor(rect.h / 2) }, rect.w
    end
end
assert(tap, string.format('your thought was not drawn (%d records; painted: %s)',
    #plugin._xpointer_overlay.records, table.concat(painted, ' ')))
-- The passage may sit in a page-turn edge of this layout (taps there turn the page, for
-- everyone's underlines): the setting that keeps edge taps for thoughts.
local cache = plugin.settings:get('cache')
local edge = cache.ignore_edge_thought_taps
cache.ignore_edge_thought_taps = false
plugin.settings:set('cache', cache)
assert(plugin:_onXPointerOverlayTap({ pos = tap }), 'a tap on your thought did nothing')
cache.ignore_edge_thought_taps = edge
plugin.settings:set('cache', cache)
pump_for(0.3)
local popup = UIManager._window_stack[#UIManager._window_stack].widget
assert(popup.items and popup.items[1].author == '我的想法'
    and tostring(popup.items[1].content):find('沿途的灯光', 1, true), 'your thought was not first')
shot('10-own-thought-popup')
UIManager:close(popup)
pump_for(0.2)
print('PASS: your notes fetched in the background process, matched by chapter, drawn in their own style; '
    .. 'a tap shows your thought first')
-- The rest counts every request: the automatic work is held off again.
plugin.automateAnnotations = function() return nil end
print('PASS: a switch off stops the running and the queued download; progress survives; unavailable worker never runs in UI')
-- Refetch is deliberate replacement; an empty success must clear old thoughts.
control { empty_annotations = true }
plugin:startUnifiedAnnotationSync { chapters = { chapters[2] }, clear_existing = true }
pump_until(function() return plugin._external_annotation_sync ~= nil end)
pump_until(function() return not plugin._external_annotation_sync end)
context = plugin:_prepareAnnotationContext(false); store = context.store
local source = assert(store:get('900001', 'source', '2'))
assert(#source.underlines == 0 and #source.reviews == 0)
dismiss_info()
picker = plugin:chooseAnnotationChapters()
assert(picker.model.by_uid['2'].state == 'matched' and picker.model.count == 0)
shot('07-empty-success-retrieved')
picker:onClose()
control { empty_annotations = false }
print('PASS: selected chapter refetch clears old data; successful empty result remains Matched')
-- A fresh display must activate as soon as its first chapter commits, even
-- if a later real HTTP request fails and the user resumes it afterward.
dismiss_info()
store:put('900001', 'display', context.document_key, nil)
plugin._unified_annotations_active = false
plugin:startUnifiedAnnotationSync { chapters = { chapters[1], chapters[2] }, clear_existing = true }
pump_until(function() return plugin._external_annotation_sync ~= nil end)
pump_until(function()
    return store:get('900001', 'status', store:projectionKey(context.document_key, '1')) ~= nil
end)
assert(plugin._unified_annotations_active and store:get('900001', 'display', context.document_key),
    'first completed chapter was not activated before the next network request')
control { match = '/book/underlines', status = 503, times = -1 }
pump_until(function() return not plugin._external_annotation_sync end, 25)
assert(store:get('900001', 'source_status', '1') and not store:get('900001', 'source_status', '2'))
assert(plugin._unified_annotations_active and store:get('900001', 'display', context.document_key))
dismiss_info()
reader.rolling:onGotoPage(1)
pump_for(0.2)
assert(#plugin._xpointer_overlay.records > 0, 'later HTTP failure hid completed underline records')
shot('08-completed-chapter-after-http-failure')
control { match = '', delay = 0, times = 0 }
local before_retry = annotation_requests()
plugin:startUnifiedAnnotationSync { chapters = { chapters[1], chapters[2] } }
pump_until(function() return plugin._external_annotation_sync ~= nil end)
pump_until(function() return not plugin._external_annotation_sync end)
assert(annotation_requests() == before_retry + 2, 'resume refetched the already completed first chapter')
assert(store:get('900001', 'status', store:projectionKey(context.document_key, '2')))
print('PASS: later HTTP failure preserves visible completed chapter; resume fetches only the unfinished chapter')
assert(not plugin:_annotationStore().legacy.busy_timeout_ms, 'child lock timeout leaked into UI')
assert(UIManager._prevent_standby_count == 0, 'standby guard leaked')
reader:onClose(); UIManager:quit()
print('PASS: annotation mock regression complete')
