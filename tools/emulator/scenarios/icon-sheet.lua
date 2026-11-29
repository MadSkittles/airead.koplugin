-- Scenario: render SVG icons with KOReader's own renderer (NanoSVG, as IconWidget does) into one
-- PNG, for comparing icon shapes with the closed-source screenshots. Reads its job from
-- /tmp/icon-sheet-job.lua: return { size = 58, gap = 16, out = "/tmp/icon-sheet.png",
--   icons = { "/abs/path/a.svg", ... } }. No image cache is involved, so edited files show at once.
local dev = ...
local Blitbuffer = require("ffi/blitbuffer")
local RenderImage = require("ui/renderimage")

local job = dofile("/tmp/icon-sheet-job.lua")
local size, gap = job.size or 58, job.gap or 16
local count = #job.icons
local sheet = Blitbuffer.new(gap + count * (size + gap), size + 2 * gap, Blitbuffer.TYPE_BB8)
sheet:fill(Blitbuffer.COLOR_WHITE)
for index, path in ipairs(job.icons) do
    local ok, bb = pcall(RenderImage.renderSVGImageFile, RenderImage, path, size, size)
    if ok and bb then
        sheet:alphablitFrom(bb, gap + (index - 1) * (size + gap), gap, 0, 0, bb:getWidth(), bb:getHeight())
        bb:free()
    else
        dev.log("ICONSHEET failed " .. path .. " " .. tostring(bb))
    end
end
sheet:writePNG(job.out)
sheet:free()
dev.log("ICONSHEET wrote " .. job.out .. " icons=" .. count)
dev.done()
