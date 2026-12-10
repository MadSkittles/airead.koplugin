--[[--
The child-process half of a 章节版 download (airead.lib.background_worker task): fetches the
chapters a plan (airead.lib.range_plan) needs into the book's range workspace, one at a time at
WeRead's pace, then packs each file of the plan next to its place ("<path>.new"), reading one
chapter at a time. The parent puts the files in place and keeps the book record.

A chapter that cannot be fetched (after retries) leaves out the files that need it, except
that a file growing at its end is cut before it: the chapters before it can be read, and the
chapters fetched stay in the workspace for the next try. When WeRead asks to slow down, the
fetching stops there.
]]

local Content = require("airead.lib.content")
local Footnotes = require("airead.lib.footnotes")
local RateLimit = require("airead.lib.rate_limit")
local WorkerSettings = require("airead.lib.worker_settings")

local M = {}

local ATTEMPTS = 3

local function default_clock()
    local ok, time = pcall(require, "ui/time")
    if not ok then return os.time() end
    local now = time.now()
    if time.to_s then return tonumber(time.to_s(now)) end
    return tonumber(now) / 1e6
end

--- fn() with the worker's WeRead requests over one connection, closed when fn is done.
local function over_one_connection(client, fn)
    if type(client) == "table" and type(client.with_keepalive) == "function" then
        return client:with_keepalive(fn)
    end
    return fn()
end

-- The chapter's text finished: images into the workspace, footnotes inside the chapter.
local function finish_chapter(client, settings, book, chapter, xhtml, state, context, stats)
    local scan_ok, scan = pcall(Footnotes.scan_chapter, xhtml, chapter)
    state.image_progress = function(current, total)
        context.checkCancelled()
        context.emit { stage = "images", current = current, count = total }
    end
    local finalized = Content.finalize_single_chapter_content(client, settings, book, chapter, xhtml, state)
    if not scan_ok then return finalized end
    local uid = tostring(chapter.chapterUid or chapter.chapterId or "")
    local transformed, current = Footnotes.transform_chapter(finalized, scan,
        Footnotes.build_book_index({ [uid] = scan }, { chapter }))
    if not Footnotes.validate(transformed) then return finalized end
    if Footnotes.has_converted(current) then
        stats.footnotes = stats.footnotes + (tonumber(current and current.converted) or 0)
        if not tostring(state.css or ""):find(Footnotes.FOOTNOTES_CSS, 1, true) then
            state.css = (state.css or "") .. "\n" .. Footnotes.FOOTNOTES_CSS
        end
    end
    return transformed
end

-- The file without the chapters from `failed` on, or nil when it cannot do without them (it
-- starts there, or a range it replaces holds chapters after it).
local function trimmed(file, failed)
    if not failed or failed > file.last then return file end
    if failed <= file.first then return nil end
    for _i, range in ipairs(file.absorbs or {}) do
        if range.last >= failed then return nil end
    end
    local copy = setmetatable({ last = failed - 1, chapters = {} }, { __index = file })
    for _i, entry in ipairs(file.chapters) do
        if entry.index < failed then copy.chapters[#copy.chapters + 1] = entry end
    end
    return copy
end

--- The file's place: its own range's file, else a new file in the book folder.
function M.target_path(settings, book, file)
    local own = file.own or (file.absorbs and file.absorbs[1])
    if own and own.path then return own.path end
    return Content.range_epub_path(settings, book, file.name)
end

--- Fetch and pack `plan` for `book`. options: interval(fetched) (seconds from the start of one
--- chapter's fetch to the next), clock() (seconds).
-- Returns { files = { { index, name, path, pending, last } }, fetched, failed, rate_limited,
-- footnotes, cache_dir, reader_url, auth }.
function M.run(settings, client, book, plan, context, options)
    options = options or {}
    local interval = options.interval or function() return 0 end
    local clock = options.clock or default_clock
    local auth_result = WorkerSettings.capture(settings)
    -- Each chapter's source goes into the annotation databases the reader also uses: let SQLite
    -- retry a busy write in this process (a fork: the reader's own connections never wait).
    local has_db, AnnotationsDB = pcall(require, "airead.lib.external_annotations_db")
    if has_db and type(AnnotationsDB) == "table" and options.child ~= false then AnnotationsDB.busy_timeout_ms = 1000 end
    local workspace = Content.open_range_workspace(settings, book)
    local state = {
        workspace = workspace,
        css = Content.load_range_css(workspace),
        used_asset_names = Content.full_download_workspace_used_asset_names(workspace),
    }
    local stats = { fetched = 0, failed = 0, footnotes = 0 }
    local rate_limited
    over_one_connection(client, function()
        if #plan.fetch > 0 then
            context.emit { stage = "reader" }
            Content.ensure_reader_state(client, book)
        end
        local started
        for position, entry in ipairs(plan.fetch) do
            context.checkCancelled()
            if started then
                context.sleep(math.max(0, interval(stats.fetched + stats.failed) - (clock() - started)))
            end
            started = clock()
            local chapter = entry.chapter
            local xhtml, err
            for attempt = 1, ATTEMPTS do
                context.emit { stage = "chapter", current = position, count = #plan.fetch,
                    title = chapter.title, attempt = attempt }
                local ok, value = pcall(Content.fetch_single_chapter_source, client, settings, book, chapter, state)
                if ok then
                    xhtml, err = value, nil
                    break
                end
                err = value
                if RateLimit.is_error(value) or attempt == ATTEMPTS then break end
                context.sleep(0.8 * attempt)
            end
            if xhtml then
                context.checkCancelled()
                local ok, value = pcall(finish_chapter, client, settings, book, chapter, xhtml, state, context, stats)
                if ok then
                    Content.save_range_chapter(workspace, chapter, entry.index, value)
                    stats.fetched = stats.fetched + 1
                else
                    err = value
                end
            end
            if err then
                if tostring(err):find("__weread_worker_cancelled__", 1, true) then error(err, 0) end
                stats.failed = stats.failed + 1
                if RateLimit.is_error(err) then
                    rate_limited = true
                    break
                end
            end
        end
    end)
    if state.css then Content.save_range_css(workspace, state.css) end

    local built = {}
    for index, file in ipairs(plan.files) do
        context.checkCancelled()
        -- The first chapter this file needs that is not in the workspace.
        local missing
        for _i, entry in ipairs(file.chapters) do
            if not Content.range_chapter_exists(workspace, entry.chapter, entry.index) then
                missing = entry.index
                break
            end
        end
        local usable = trimmed(file, missing)
        if usable then
            context.emit { stage = "epub", current = index, count = #plan.files }
            local path = M.target_path(settings, book, usable)
            Content.save_range_epub(settings, book, usable.chapters, workspace, path .. ".new", usable.name)
            built[#built + 1] = { index = index, name = usable.name, path = path, pending = path .. ".new",
                last = usable.last }
        end
    end
    if #built > 0 and Content.ensure_book_cover then
        -- The book's cover beside its files, for the lock screen (book_cover_fallback).
        pcall(Content.ensure_book_cover, client, settings, book)
    end
    return {
        files = built,
        fetched = stats.fetched,
        failed = stats.failed,
        rate_limited = rate_limited or nil,
        footnotes = stats.footnotes,
        cache_dir = book.cache_dir,
        reader_url = book.reader_url,
        auth = auth_result(),
    }
end

M.trimmed = trimmed

return M
