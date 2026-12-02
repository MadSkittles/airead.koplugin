-- Unit tests for airead/lib/position_mapper.lua.
-- Run from the repo root with:
--   lua spec/position_mapper_spec.lua

package.path = "./?.lua;" .. package.path
local Mapper = require("airead.lib.position_mapper")

local chapters = {
    { chapterUid = 11, chapterIdx = 1, wordCount = 100 },
    { chapterUid = 22, chapterIdx = 2, wordCount = 300 },
    { chapterUid = 33, chapterIdx = 3, wordCount = 600 },
}

local failures, checks = 0, 0
local current_test

local function eq(got, want, label)
    checks = checks + 1
    if got ~= want then
        failures = failures + 1
        print(string.format("FAIL [%s] %s: got %s, want %s",
            current_test, label, tostring(got), tostring(want)))
    end
end

local function near(got, want, tolerance, label)
    checks = checks + 1
    if math.abs(got - want) > tolerance then
        failures = failures + 1
        print(string.format("FAIL [%s] %s: got %.6f, want %.6f",
            current_test, label, got, want))
    end
end

local function test(name, fn)
    current_test = name
    fn()
end

test("full book maps overall position to chapter", function()
    local position = assert(Mapper.local_to_remote(chapters, 0.25, {
        is_full_book = true,
    }))
    eq(position.percent, 25, "integer percent")
    eq(position.chapter_uid, 22, "chapter uid")
    eq(position.chapter_idx, 2, "chapter idx")
    eq(position.chapter_offset, 150, "chapter offset")
end)

test("full book end maps to last chapter end", function()
    local position = assert(Mapper.local_to_remote(chapters, 1, {
        is_full_book = true,
    }))
    eq(position.percent, 100, "percent")
    eq(position.chapter_uid, 33, "chapter uid")
    eq(position.chapter_offset, 600, "chapter offset")
end)

test("cached and uncached catalogs preserve empty chapter boundaries", function()
    local sparse = {
        { chapterUid = 1, wordCount = 0 },
        { chapterUid = 2, wordCount = 100 },
        { chapterUid = 3, wordCount = -10 },
        { chapterUid = 4, wordCount = "300" },
        { chapterUid = 5 },
    }
    local catalog = Mapper.catalog(sparse)
    for _, case in ipairs({
        { -1, 2, 0 }, { 0, 2, 0 }, { 0.125, 2, 50 },
        { 0.25, 4, 0 }, { 0.5, 4, 100 }, { 1, 4, 300 }, { 2, 4, 300 },
    }) do
        for _, cached in ipairs({ false, true }) do
            local position = assert(Mapper.local_to_remote(sparse, case[1], {
                is_full_book = true, catalog = cached and catalog or nil,
            }))
            eq(position.chapter_uid, case[2], "boundary chapter")
            eq(position.chapter_offset, case[3], "boundary offset")
        end
    end
    local position = assert(Mapper.local_to_remote(sparse, 0.5, {
        current_chapter_uid = 4, catalog = catalog,
    }))
    eq(position.chapter_offset, 150, "cached single chapter offset")
    near(position.fraction, 0.625, 0.0001, "cached single chapter fraction")
    local empty, reason = Mapper.local_to_remote({ { wordCount = 0 } }, 0.5, {
        is_full_book = true,
    })
    eq(empty, nil, "empty catalog rejected")
    eq(reason, "catalog_empty", "empty catalog reason")
end)

test("single chapter computes whole book percent", function()
    local position = assert(Mapper.local_to_remote(chapters, 0.5, {
        current_chapter_uid = 22,
        is_full_book = false,
    }))
    eq(position.chapter_offset, 150, "chapter offset")
    eq(position.percent, 25, "whole book percent")
    near(position.fraction, 0.25, 0.0001, "whole book fraction")
end)

test("single chapter requires a known chapter", function()
    local position, reason = Mapper.local_to_remote(chapters, 0.5, {
        current_chapter_uid = 99,
        is_full_book = false,
    })
    eq(position, nil, "position rejected")
    eq(reason, "current_chapter_not_found", "reason")
end)

test("the cloud percent is kept: chapterOffset counts source characters, not words", function()
    local normalized = assert(Mapper.normalize_remote({
        progress = 99,
        chapterUid = 22,
        chapterIdx = 2,
        chapterOffset = 150,
        summary = "文字",
    }, "book", "gateway", chapters))
    eq(normalized.percent, 99, "cloud percent")
    eq(normalized.chapter_offset, 150, "offset as stored")
    eq(normalized.summary, "文字", "summary as stored")
    eq(normalized.position_basis, "cloud_percent", "basis")
end)

test("a located position uses the Web Reader's progress formula", function()
    local position = assert(Mapper.position_at(chapters, 22, 0.5, 4321, {
        summary = "文字", precise = true,
    }))
    eq(position.percent, 25, "floor(100 * (100 + round(300 * 0.5)) / 1000)")
    near(position.fraction, 0.25, 0.0001, "book fraction")
    eq(position.chapter_uid, 22, "chapter uid")
    eq(position.chapter_idx, 2, "chapter idx")
    eq(position.chapter_offset, 4321, "source offset kept")
    near(position.chapter_fraction, 0.5, 0.0001, "chapter fraction")
    eq(position.summary, "文字", "summary")
    eq(position.precise, true, "precise flag")
    eq(Mapper.position_at(chapters, 33, 0.996, 1).percent, 99, "floor, not round")
    eq(Mapper.position_at(chapters, 33, 0.996, 1).precise, false, "not precise unless told")
    local missing, reason = Mapper.position_at(chapters, 99, 0.5, 1)
    eq(missing, nil, "unknown chapter rejected")
    eq(reason, "chapter_not_found", "unknown chapter reason")
    missing, reason = Mapper.position_at({ { chapterUid = 1, wordCount = 0 } }, 1, 0.5, 1)
    eq(missing, nil, "empty catalog rejected")
    eq(reason, "catalog_empty", "empty catalog reason")
end)

test("remote position with the chapter source uses the located fraction", function()
    local remote = { percent = 25, chapter_uid = 22, chapter_offset = 5000 }
    local target = assert(Mapper.remote_to_local(chapters, remote, {
        is_full_book = true, within = 0.25,
    }))
    near(target.within, 0.25, 0.0001, "chapter fraction")
    near(target.fraction, 0.175, 0.0001, "full book: book fraction")
    eq(target.requires_chapter_open, false, "no chapter switch")
    eq(target.chapter.chapterUid, 22, "target chapter")
    target = assert(Mapper.remote_to_local(chapters, remote, {
        current_chapter_uid = 22, within = 0.25,
    }))
    near(target.fraction, 0.25, 0.0001, "single chapter: chapter fraction")
    eq(target.requires_chapter_open, false, "same chapter")
end)

test("remote position without the chapter source estimates from the cloud percent", function()
    local target = assert(Mapper.remote_to_local(chapters, {
        percent = 25, chapter_uid = 22, chapter_offset = 5000,
    }, { is_full_book = true }))
    near(target.within, 0.5, 0.0001, "(25% of 1000 - 100) / 300")
    near(target.fraction, 0.25, 0.0001, "book fraction")
    target = assert(Mapper.remote_to_local(chapters, {
        percent = 99, chapter_uid = 22, chapter_offset = 150,
    }, { is_full_book = true }))
    near(target.within, 1, 0.0001, "percent past the chapter: its end")
    target = assert(Mapper.remote_to_local(chapters, {
        percent = 5, chapter_uid = 22, chapter_offset = 150,
    }, { is_full_book = true }))
    near(target.within, 0, 0.0001, "percent before the chapter: its start")
end)

test("remote single chapter requests chapter switch", function()
    local target = assert(Mapper.remote_to_local(chapters, {
        percent = 25,
        chapter_uid = 22,
        chapter_offset = 150,
    }, {
        is_full_book = false,
        current_chapter_uid = 11,
    }))
    near(target.fraction, 0.5, 0.0001, "chapter fraction")
    eq(target.requires_chapter_open, true, "chapter switch")
    eq(target.chapter.chapterUid, 22, "target chapter")
end)

test("remote source conflict chooses newest but flags conflict", function()
    local selected = Mapper.choose_remote(
        { percent = 20, updated_at = 10, source = "web" },
        { percent = 40, updated_at = 20, source = "gateway" },
        2
    )
    eq(selected.source, "gateway", "newest selected")
    eq(selected.conflict, true, "conflict flagged")
end)

test("compare uses percentage point threshold", function()
    local state = Mapper.compare({ percent = 25 }, { percent = 28 }, 2)
    eq(state, "remote_ahead", "remote ahead")
    state = Mapper.compare({ percent = 25 }, { percent = 24 }, 2)
    eq(state, "same", "within threshold")
    state = Mapper.compare(
        { percent = 25, chapter_uid = 11 },
        { percent = 25, chapter_uid = 22 },
        2
    )
    eq(state, "different", "chapter mismatch is not same")
end)

test("missing remote offset keeps the cloud percent", function()
    local normalized = assert(Mapper.normalize_remote({
        progress = 40,
        chapterUid = 22,
    }, "book", "web", chapters))
    eq(normalized.position_basis, "cloud_percent", "basis")
    eq(normalized.percent, 40, "raw percent preserved")
    eq(normalized.has_chapter_offset, false, "no offset")
end)

-- The same place, as 觅阅 decides: the chapter and WeRead's chapterOffset (UTF-16 units into the
-- chapter source) within a line, never the percent. A long book's chapter is far less than a
-- percent, and the cloud keeps its highest percent even when the reader went back.
test("same place is the chapter and its offset, not the percent", function()
    local here = { chapter_uid = 22, chapter_offset = 1200, percent = 30, precise = true }
    local cloud = { chapter_uid = 22, chapter_offset = 1210, percent = 30, has_chapter_offset = true }
    eq(Mapper.same_place(here, cloud), true, "a few characters apart: the same line")
    cloud.chapter_offset = 1700
    eq(Mapper.same_place(here, cloud), false, "a page further in the same chapter (the same percent)")
    eq(Mapper.same_place(here, { chapter_uid = 22, chapter_offset = 1200, percent = 64, has_chapter_offset = true }),
        true, "the cloud's highest percent does not move the place")
    eq(Mapper.same_place(here, { chapter_uid = 33, chapter_offset = 1200, percent = 30, has_chapter_offset = true }),
        false, "another chapter at the same percent")
    eq(Mapper.same_place(here, { chapter_uid = 22, chapter_offset = 1700, percent = 30, precise = true }),
        false, "two precise positions of this device")
end)

test("without a comparable offset on both sides, the chapter decides", function()
    -- An estimated position counts words into the chapter, not chapterOffset; a cloud answer may
    -- carry no offset; records saved by older versions mark neither.
    local estimate = { chapter_uid = 22, chapter_offset = 40, percent = 30 }
    local cloud = { chapter_uid = 22, chapter_offset = 1700, percent = 30, has_chapter_offset = true }
    eq(Mapper.same_place(estimate, cloud), true, "an estimate: the same chapter")
    eq(Mapper.same_place(estimate, { chapter_uid = 33, chapter_offset = 40, has_chapter_offset = true }), false,
        "an estimate in another chapter")
    eq(Mapper.same_place({ chapter_uid = 22, chapter_offset = 900, precise = true },
        { chapter_uid = 22, chapter_offset = 0, has_chapter_offset = false }), true, "a cloud answer without an offset")
    -- A position without its chapter (a cloud answer with the percent only): the percent, as before.
    eq(Mapper.same_place({ percent = 30, chapter_uid = 22 }, { percent = 31 }), true, "no chapter: within 2 percent")
    eq(Mapper.same_place({ percent = 30 }, { percent = 35 }), false, "no chapter, further than 2 percent")
    eq(Mapper.same_place(nil, cloud), false, "nothing to compare")
end)

print(string.format("position_mapper_spec: %d checks, %d failure(s)", checks, failures))
os.exit(failures == 0 and 0 or 1)
