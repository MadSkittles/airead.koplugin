-- WeRead range ("start-end" rune offsets in the chapter's original HTML, end exclusive)
-- for text selected in KOReader, from the cached source spans.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
package.preload["util"] = function()
    return { htmlEntitiesToUtf8 = function(text)
        return (text:gsub("&amp;", "&"):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&nbsp;", "\194\160"))
    end }
end
local Source = require("airead.lib.annotation_source")
local Locator = require("airead.lib.app.range_locator")

local html = "<html><body><h1>标题</h1><p>窗外的风穿过树梢，带来远处山谷的回声。</p>\n<p>第二段文字。</p></body></html>"
local spans = Source.index(html)

local found = Locator.locate(spans, "带来远处山谷的回声", 0.5)
expect(found and Source.quote(spans, found.range) == "带来远处山谷的回声", "simple range: " .. tostring(found and found.range))

-- Across paragraphs (KOReader puts a newline between them).
local across = Locator.locate(spans, "回声。\n第二段", 0.5)
expect(across and Source.quote(spans, across.range) == "回声。\n第二段", "across paragraphs: "
    .. tostring(across and Source.quote(spans, across.range)))

-- Entities count as their raw characters in WeRead offsets.
local ent_spans = Source.index("<p>Tom &amp; Jerry &lt;3</p>")
local ent = Locator.locate(ent_spans, "Tom & Jerry <3", 0.5)
expect(ent and ent.range == "3-24" and Source.quote(ent_spans, ent.range) == "Tom & Jerry <3",
    "entities: " .. tostring(ent and ent.range))

-- Repeated text: the occurrence nearest the selection's position wins.
local rep_spans = Source.index("<p>同样的话。</p><p>中间的一段比较长的文字。</p><p>同样的话。</p>")
local first = Locator.locate(rep_spans, "同样的话", 0.1)
local second = Locator.locate(rep_spans, "同样的话", 0.9)
expect(first and second and first.range ~= second.range, "two occurrences")
expect(tonumber(first.range:match("^(%d+)")) < tonumber(second.range:match("^(%d+)")), "nearest by position")

-- Whitespace differences and missing text.
local ws = Locator.locate(Source.index("<p>Hello   world</p>"), "Hello world", 0.5)
expect(ws and ws.range == "3-16", "whitespace-insensitive: " .. tostring(ws and ws.range))
expect(Locator.locate(spans, "不存在的文字", 0.5) == nil, "not found")
expect(Locator.locate(spans, "  ", 0.5) == nil and Locator.locate(nil, "x", 0.5) == nil, "empty input")
print(("app_range_locator_spec: %d checks"):format(checks))
