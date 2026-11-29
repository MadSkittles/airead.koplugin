--[[--
Pure parser for /web/dict/query (WeRead dictionary with the 百科 summary attached).
]]

local DictModel = {}

local function text(value)
    if type(value) ~= "string" then return nil end
    value = value:gsub("^%s+", ""):gsub("%s+$", "")
    return value ~= "" and value or nil
end

--- { word, spell, means = { "..." }, baike, baike_url, found }
function DictModel.parse(word, result)
    local entry = { word = word, means = {} }
    local message = type(result) == "table" and type(result.message) == "table" and result.message or {}
    local first = type(message.result) == "table" and message.result[1] or nil
    if type(first) == "table" then
        entry.spell = text(first.spell)
        for _i, item in ipairs(type(first.means) == "table" and first.means or {}) do
            local mean = type(item) == "table" and text(item.mean) or nil
            if mean then entry.means[#entry.means + 1] = mean end
        end
        if #entry.means == 0 and text(first.mean) then entry.means[1] = text(first.mean) end
    end
    if type(result) == "table" then
        entry.baike = text(result.baike)
        entry.baike_url = text(result.baikeUrl)
    end
    entry.found = #entry.means > 0 or entry.baike ~= nil
    return entry
end

--- Sections of the 百科 page: { { label = i18n key, text } }: the meanings (numbered when
-- there are several), then the 百科 summary.
function DictModel.sections(entry)
    local sections = {}
    local means = entry and entry.means or {}
    if #means == 1 then
        sections[1] = { label = "Dictionary", text = means[1] }
    elseif #means > 1 then
        local lines = {}
        for index, mean in ipairs(means) do lines[index] = index .. ". " .. mean end
        sections[1] = { label = "Dictionary", text = table.concat(lines, "\n") }
    end
    if entry and entry.baike then
        sections[#sections + 1] = { label = "Encyclopedia", text = entry.baike }
    end
    return sections
end

--- Splits sections of `counts[i]` lines into pages. layout (px): first / rest = height for
-- the sections on the first / later pages, label = a section label, line = a text line,
-- gap = space before a section that does not start a page. A label is never left alone at the
-- bottom of a page, and a page always gets at least one line.
-- Returns pages: { { { section, label = true when it starts there, from, to } } }.
function DictModel.paginate(counts, layout)
    local pages, page, used, capacity = {}, {}, 0, layout.first
    local function new_page()
        pages[#pages + 1] = page
        page, used, capacity = {}, 0, layout.rest
    end
    for section, count in ipairs(counts) do
        local from, labelled = 1, false
        while from <= count do
            local head = 0
            if not labelled then head = layout.label + (#page > 0 and layout.gap or 0) end
            local fit = math.floor((capacity - used - head) / layout.line)
            if fit < 1 and #page > 0 then
                new_page()
            else
                local to = math.min(count, from + math.max(fit, 1) - 1)
                page[#page + 1] = { section = section, label = not labelled, from = from, to = to }
                used = used + head + (to - from + 1) * layout.line
                labelled, from = true, to + 1
                if from <= count then new_page() end
            end
        end
    end
    pages[#pages + 1] = page
    return pages
end

return DictModel
