-- Scenario (MOCK profile): a category list, a ranking list and search results with six preset
-- books each, for comparing against the closed-source frames (books as in the demo video; no
-- covers, so the placeholder covers show, as in the video).
local dev = ...
assert(dev.plugin().settings.mock_endpoint, "mock-category-fidelity must run in the mock profile")

local CATEGORY = {
    { "红楼梦（人民文学版）", "曹雪芹著 无名氏续 程伟元 高鹗整理", "93.2%" },
    { "我与地坛", "史铁生", "91.5%" },
    { "平凡的世界（全三册）", "路遥", "92.9%" },
    { "你当像鸟飞往你的山", "[美]塔拉·韦斯特弗", "87.3%" },
    { "卡拉马佐夫兄弟（套装上下册）（陀思妥耶夫斯基文集2015）", "[俄]陀思妥耶夫斯基", "93.4%" },
    { "撒哈拉的故事", "三毛", "93.9%" },
}
local RANKING = {
    { "彭德怀自述", "彭德怀", "88.2%" },
    { "我用尽全力，过好平凡的一生（毛姆人生随笔）", "[英]威廉·萨默塞特·毛姆", "92.1%" },
    { "马驹桥的时间：清华博士的日结手记", "丛瑞安", "85.7%" },
    { "文学是生活的答案（微信读书特别版）", "梁永安", "95.1%" },
    { "二千年间", "胡绳", "80.2%" },
    { "毛选的底层逻辑：普通人可复制的成事心法", "韦海生", "85.2%" },
}

local SEARCH = {
    { "鲁迅全集（全20卷）", "鲁迅", "93.4%" },
    { "鲁迅全集（全十八卷）", "鲁迅", "94.9%" },
    { "朝花夕拾", "鲁迅", "92.5%" },
    { "呐喊（人民文学社版）", "鲁迅", "92.0%" },
    { "肥皂(鲁迅短篇小说)", "鲁迅", "95.3%" },
    { "阿q正传", "鲁迅 湘一", "90.9%" },
}

local app
local function push(entry, is_ranking, books, keyword)
    local page = keyword and require("airead.ui.app.search_page"):new(app, keyword)
        or require("airead.ui.app.category_page"):new(app, entry, is_ranking)
    page.has_more = true
    page.loadMore = function() end
    for index, book in ipairs(books) do
        page.items[index] = { bookId = tostring(990100 + index), title = book[1], author = book[2], rating = book[3] }
    end
    app.app_shell:push(page)
end

dev.run{
    {0.2, function()
        local ReaderUI = require("apps/reader/readerui")
        if ReaderUI.instance then ReaderUI.instance:onHome() end
    end},
    {2.5, function()
        app = dev.plugin()
        app:openWeReaderApp("store")
        push({ id = "x1", title = "文学" }, false, CATEGORY)
    end},
    {2, function()
        dev.shot("category-fidelity")
        app.app_shell:pop()
        push({ id = "x2", title = "飙升榜", total = 50 }, true, RANKING)
    end},
    {2, function()
        dev.shot("ranking-fidelity")
        app.app_shell:pop()
        push(nil, false, SEARCH, "鲁迅")
    end},
    {2, function()
        dev.shot("search-fidelity")
        app.app_shell:close()
        dev.done()
    end},
}
