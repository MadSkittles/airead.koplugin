-- Finishing a downloaded chapter fetches something only when it has an image archive (tar) or
-- images in its text; otherwise the downloader finishes it inline instead of starting a
-- subprocess (one fork per chapter, 134-196 ms each in a 777-chapter book without images).
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

package.preload["logger"] = function()
    return { info = function() end, warn = function() end, err = function() end, dbg = function() end }
end
package.preload["airead.lib.crypto"] = function() return {} end
package.preload["airead.lib.reader_state"] = function() return {} end
package.preload["airead.lib.protocol"] = function() return {} end
package.preload["airead.lib.thoughts"] = function() return {} end

local Content = require("airead.lib.content")
expect(not Content.chapter_needs_image_fetch({ chapterUid = 1 }, "<p>只有文字</p>"), "text only: inline")
expect(Content.chapter_needs_image_fetch({ chapterUid = 1, tar = "//res.weread.qq.com/x.tar" }, "<p>x</p>"),
    "an image archive")
expect(Content.chapter_needs_image_fetch({ chapterUid = 1 }, '<p><img src="https://res.weread.qq.com/a.jpg"/></p>'),
    "an image in the text")
expect(Content.chapter_needs_image_fetch({ chapterUid = 1 }, '<svg><image xlink:href="https://x/a.png"/></svg>'),
    "an SVG image")
expect(not Content.chapter_needs_image_fetch({ chapterUid = 1, tar = "" }, nil), "nothing at all")
print(("content_image_fetch_spec: %d checks"):format(checks))
