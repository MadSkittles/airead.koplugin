-- The plugin class is composed from the feature modules listed in main.lua (airead.lib.mixin):
-- two of them defining the same method stops KOReader from loading the plugin at all
-- ("duplicate plugin method"). Every listed module is loaded for real here (anything outside
-- the plugin is a permissive stand-in) and no method name may come from two of them, nor from
-- one of them and main.lua itself.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

-- A stand-in that can be indexed, called, compared and counted, so a module's own top-level
-- code runs whatever it reads from KOReader.
local stand_in
do
    local mt = {}
    stand_in = setmetatable({}, mt)
    mt.__index = function() return stand_in end
    mt.__call = function() return stand_in end
    for _i, op in ipairs({ "__add", "__sub", "__mul", "__div", "__mod", "__pow", "__unm" }) do
        mt[op] = function() return 0 end
    end
    mt.__concat = function() return "" end
    mt.__lt = function() return false end
    mt.__le = function() return false end
    mt.__len = function() return 0 end
end
local searchers = package.loaders or package.searchers -- luacheck: ignore 143
table.insert(searchers, function(name)
    if name:match("^airead%.") then return nil end
    return function() return stand_in end
end)
G_reader_settings = G_reader_settings or stand_in

local file = assert(io.open("main.lua", "rb"))
local main = file:read("*a")
file:close()
local list = main:match("Mixin%.apply%(WeReadPlugin, (%b{})%)")
expect(list, "the mixin list in main.lua")
local modules = {}
for name in list:gmatch('require%("([%w%._]+)"%)') do modules[#modules + 1] = name end
expect(#modules >= 20, "the mixin modules found: " .. #modules)

local owners = {}
-- main.lua's own methods (function WeReadPlugin:name / WeReadPlugin.name).
for name in main:gmatch("function WeReadPlugin[:%.]([%w_]+)") do owners[name] = "main.lua" end
local clashes = {}
for _i, name in ipairs(modules) do
    local ok, methods = pcall(require, name)
    expect(ok and type(methods) == "table", "loads: " .. name .. " " .. tostring(not ok and methods or ""))
    for key in pairs(methods) do
        if owners[key] then clashes[#clashes + 1] = key .. " (" .. owners[key] .. ", " .. name .. ")" end
        owners[key] = owners[key] or name
    end
end
expect(#clashes == 0, "methods defined twice: " .. table.concat(clashes, "; "))

print(("mixin_collisions_spec: %d checks, %d modules"):format(checks, #modules))
