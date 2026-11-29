-- Scenario (any profile): the black toast over the current screen, for comparing against the
-- 1.0.0 frames (z10: 已隐藏书友想法 / 已添加书签, z27: 已加入书架).
local dev = ...
for name in pairs(package.loaded) do
    if name:find("^airead%.ui%.app%.") then package.loaded[name] = nil end
end
dev.run{
    {0.2, function() require("airead.ui.app.widgets").toast("已添加书签", 3) end},
    {0.6, function() dev.shot("toast-bookmark") end},
    {3, function() dev.done() end},
}
