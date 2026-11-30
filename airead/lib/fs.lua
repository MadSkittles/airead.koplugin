--[[--
File-system helpers that do not fork. os.execute("mkdir -p") forks a shell from the KOReader
process (100+ MB): on an e-reader that is the slowest way to make a folder, and it ran for every
book record on every save and for every downloaded chapter.
]]

local ok_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not ok_lfs or type(lfs) ~= "table" then lfs = nil end

local Fs = {}

--- Make `path` and its missing parents; true when it is a folder afterwards.
function Fs.make_dir(path)
    if type(path) ~= "string" or path == "" then return false end
    if not lfs then
        -- Outside KOReader (scripts, plain LuaJIT): the shell does it.
        local result = os.execute("mkdir -p " .. string.format("%q", path))
        return result == true or result == 0
    end
    if lfs.attributes(path, "mode") == "directory" then return true end
    local current = path:sub(1, 1) == "/" and "" or "."
    for part in path:gmatch("[^/]+") do
        current = current .. "/" .. part
        if lfs.attributes(current, "mode") ~= "directory" then lfs.mkdir(current) end
    end
    return lfs.attributes(path, "mode") == "directory"
end

--- The size of a file; nil when it is missing or cannot be told (no lfs).
function Fs.size(path)
    if not lfs or type(path) ~= "string" then return nil end
    return lfs.attributes(path, "size")
end

return Fs
