--[[--
A privacy-safe diagnostics log for problem reports, as 觅阅 keeps one: what the plugin did and
how it went, never what was read or who read it. Only the fields listed in FIELDS are written,
and only numbers, true/false or short codes (at most 64 characters of letters, digits, _ . -);
anything else is left out, so titles, notes, names, addresses and credentials cannot get in. At
most MAX_BYTES, with one older file kept. 问题反馈 exports it, with the versions and the device,
to a file the reader can attach instead of KOReader's whole crash.log.
]]

local Diagnostics = {
    MAX_BYTES = 256 * 1024,
}

local FIELDS = {
    api = true, status = true, errcode = true, kind = true, ms = true, seconds = true,
    chapters = true, failed = true, done = true, count = true, reason = true, outcome = true,
    stage = true, connections = true, reused = true, result = true,
    version = true, koreader = true, device = true, memory_kb = true,
    -- Progress checks: what started one, how many tries, both positions as percents.
    trigger = true, attempt = true, local_percent = true, remote_percent = true,
    -- Online checks and the tasks that waited on them (background: decided without a lookup on
    -- KOReader's thread); WeChat article lists.
    task = true, show_wx = true, fields = true, more = true, background = true,
    -- How long the way back to the App took after a book closed, and a book's opening.
    close_ms = true, open_ms = true,
}

--- KOReader's monotonic clock in whole milliseconds (seconds' worth where it is not there).
function Diagnostics.now_ms()
    local ok, time = pcall(require, "ui/time")
    if ok and type(time) == "table" and type(time.now) == "function" and type(time.to_ms) == "function" then
        return math.floor(time.to_ms(time.now()))
    end
    return os.time() * 1000
end

-- Moments kept across plugin instances (a book closes in one, the App opens in the next).
local moments = {}

--- Remember now as `name` (a book closing, a file opening); returns that time.
function Diagnostics.mark(name)
    moments[name] = Diagnostics.now_ms()
    return moments[name]
end

--- Milliseconds since mark(name), once; nil when not marked or longer ago than limit_ms.
function Diagnostics.since(name, limit_ms)
    local at = moments[name]
    moments[name] = nil
    if not at then return nil end
    local elapsed = Diagnostics.now_ms() - at
    if limit_ms and elapsed > limit_ms then return nil end
    return elapsed
end

local path

--- Where the log is kept (the plugin's data folder); nil turns it off.
function Diagnostics.configure(data_dir)
    path = data_dir and (data_dir .. "/diagnostics.log") or nil
end

local function safe(value)
    local kind = type(value)
    if kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then return nil end
        return value == math.floor(value) and string.format("%d", value) or string.format("%g", value)
    end
    if kind == "boolean" then return tostring(value) end
    if kind == "string" and #value > 0 and #value <= 64 and value:match("^[%w_%.%-]+$") then return value end
    return nil
end

local function size_of(file_path)
    local file = io.open(file_path, "rb")
    if not file then return 0 end
    local size = file:seek("end") or 0
    file:close()
    return size
end

--- One line: "<UTC time> <event> key=value ..." with the listed, safe fields only.
function Diagnostics.record(event, fields, now)
    if not path or type(event) ~= "string" or not event:match("^[%w_]+$") then return end
    local keys = {}
    for key in pairs(type(fields) == "table" and fields or {}) do
        if FIELDS[key] then keys[#keys + 1] = key end
    end
    table.sort(keys)
    local parts = { os.date("!%Y-%m-%dT%H:%M:%SZ", now or os.time()), event }
    for _i, key in ipairs(keys) do
        local value = safe(fields[key])
        if value then parts[#parts + 1] = key .. "=" .. value end
    end
    local line = table.concat(parts, " ") .. "\n"
    if size_of(path) + #line > Diagnostics.MAX_BYTES then
        os.remove(path .. ".1")
        os.rename(path, path .. ".1")
    end
    local file = io.open(path, "ab")
    if not file then return end
    file:write(line)
    file:close()
end

local function available_kb(meminfo)
    local values = {}
    for key, value in tostring(meminfo or ""):gmatch("([%a_]+):%s*(%d+)%s*kB") do
        values[key] = tonumber(value)
    end
    if values.MemAvailable then return values.MemAvailable end
    if values.MemFree then return values.MemFree + (values.Buffers or 0) + (values.Cached or 0) end
end

--- What a report needs to know about where it ran: the plugin's and KOReader's versions, the
--- device model and the memory free now. `meminfo` defaults to /proc/meminfo.
function Diagnostics.environment(plugin_version, meminfo)
    local env = { version = plugin_version }
    local ok_version, Version = pcall(require, "version")
    if ok_version and type(Version) == "table" and type(Version.getCurrentRevision) == "function" then
        local ok, revision = pcall(Version.getCurrentRevision, Version)
        if ok then env.koreader = revision end
    end
    local ok_device, Device = pcall(require, "device")
    if ok_device and type(Device) == "table" then env.device = Device.model end
    if meminfo == nil then
        local file = io.open("/proc/meminfo", "rb")
        if file then
            meminfo = file:read("*a")
            file:close()
        end
    end
    env.memory_kb = available_kb(meminfo)
    return env
end

--- Save the log, after a header with `header` (safe fields only), as a text file in
--- `target_dir`. Returns its path, or nil and why.
function Diagnostics.export(target_dir, header, now)
    if not path then return nil, "diagnostics are not configured" end
    now = now or os.time()
    local target = target_dir .. "/airead-diagnostics-" .. os.date("!%Y%m%d-%H%M%S", now) .. ".txt"
    local out, err = io.open(target, "wb")
    if not out then return nil, tostring(err) end
    out:write("airead diagnostics\n")
    local keys = {}
    for key in pairs(type(header) == "table" and header or {}) do keys[#keys + 1] = key end
    table.sort(keys)
    for _i, key in ipairs(keys) do
        local value = FIELDS[key] and safe(header[key])
        if value then out:write(key, "=", value, "\n") end
    end
    out:write("\n")
    for _i, part in ipairs({ path .. ".1", path }) do
        local file = io.open(part, "rb")
        if file then
            out:write(file:read("*a"))
            file:close()
        end
    end
    out:close()
    return target
end

return Diagnostics
