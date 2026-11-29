package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Dict = require("airead.lib.app.dict_model")

local entry = Dict.parse("翻页", {
    message = { result = { {
        spell = "fān yè",
        mean = "turn the page",
        means = { { mean = "翻动书页" }, { mean = "比喻事情过去" }, { mean = "" } },
    } } },
    baike = "翻页是……", baikeUrl = "https://baike.example/page",
})
expect(entry.word == "翻页" and entry.spell == "fān yè", "word and spell")
expect(#entry.means == 2 and entry.means[1] == "翻动书页" and entry.means[2] == "比喻事情过去",
    "meanings list (empty ones dropped)")
expect(entry.baike == "翻页是……" and entry.baike_url == "https://baike.example/page", "encyclopedia summary")
expect(entry.found == true, "found flag")

local only_mean = Dict.parse("x", { message = { result = { { mean = "single" } } } })
expect(#only_mean.means == 1 and only_mean.means[1] == "single", "falls back to the single mean")

local empty = Dict.parse("y", { message = { result = {} } })
expect(empty.found == false and #empty.means == 0 and empty.baike == nil, "nothing found")
expect(Dict.parse("z", nil).found == false, "nil response")

-- Sections of the 百科 page: the meanings (numbered when there are several), then 百科.
local sections = Dict.sections(entry)
expect(#sections == 2, "two sections")
expect(sections[1].label == "Dictionary" and sections[1].text == "1. 翻动书页\n2. 比喻事情过去",
    "numbered meanings")
expect(sections[2].label == "Encyclopedia" and sections[2].text == "翻页是……", "encyclopedia section")
expect(Dict.sections(only_mean)[1].text == "single", "a single meaning is not numbered")
local baike_only = Dict.sections(Dict.parse("阿德勒", { baike = "阿尔弗雷德·阿德勒" }))
expect(#baike_only == 1 and baike_only[1].label == "Encyclopedia", "encyclopedia only")
expect(#Dict.sections(empty) == 0, "no sections")

-- Pages: each section starts with its label; lines fill the page and continue on the next
-- one without the label. Heights: label 60, line 50, gap 30 before a later section.
local layout = { first = 300, rest = 400, label = 60, line = 50, gap = 30 }
local pages = Dict.paginate({ 3, 10 }, layout)
-- page 1 (300): label 60 + 3 lines 150 = 210; gap 30 + label 60 = 300 leaves no line -> next page
expect(#pages[1] == 1 and pages[1][1].section == 1 and pages[1][1].label and pages[1][1].from == 1
    and pages[1][1].to == 3, "page 1: the first section")
-- page 2 (400): label 60 + 6 lines 300 = 360
expect(#pages[2] == 1 and pages[2][1].section == 2 and pages[2][1].label and pages[2][1].from == 1
    and pages[2][1].to == 6, "page 2: the label is not orphaned")
-- page 3: the rest, without the label
expect(#pages == 3 and pages[3][1].section == 2 and not pages[3][1].label and pages[3][1].from == 7
    and pages[3][1].to == 10, "page 3: continuation")

local packed = Dict.paginate({ 1, 1 }, layout)
expect(#packed == 1 and #packed[1] == 2 and packed[1][2].label and packed[1][2].from == 1,
    "short sections share a page")
local tiny = Dict.paginate({ 2 }, { first = 10, rest = 10, label = 60, line = 50, gap = 30 })
expect(#tiny == 2 and tiny[1][1].to == 1 and tiny[2][1].from == 2, "at least one line per page")
expect(#Dict.paginate({}, layout) == 1, "an empty result still has one page")
print(("app_dict_model_spec: %d checks"):format(checks))
