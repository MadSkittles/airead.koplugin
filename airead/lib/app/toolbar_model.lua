--[[--
Cells of the reading toolbar (airead.ui.app.reader_toolbar), left to right. Local books opened
from 本机书籍 have no 书友互动 (it belongs to a WeRead book).
]]

local M = {}

local CELLS = {
    { id = "exit", icon = "arrow-left" },
    { id = "toc", icon = "toc" },
    { id = "discover", icon = "discover" },
    { id = "progress", icon = "progress" },
    { id = "typeset", icon = "font" },
    { id = "device", icon = "sliders" },
}

function M.cells(local_book)
    local result = {}
    for _i, cell in ipairs(CELLS) do
        if not (local_book and cell.id == "discover") then result[#result + 1] = cell end
    end
    return result
end

return M
