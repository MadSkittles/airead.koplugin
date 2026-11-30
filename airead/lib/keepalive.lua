--- One reusable HTTPS connection per origin for socket.http, for the book download.
---
--- socket.http opens a connection for every request and closes it afterwards ("Connection:
--- close"), so a download pays a new TLS handshake for each of the three requests of a chapter.
--- pool:session() returns an object socket.http takes for a socket (through the request's
--- `create`): it connects only when it has no open connection to that origin, and socket.http's
--- close() leaves the connection open. pool:finish() then keeps the connection for the next
--- request when the answer was complete and self-delimited and the server lets it stay open,
--- and closes it otherwise. A pool belongs to one process (Client:with_keepalive): a forked
--- worker never touches a connection it did not open.
---
--- Adapted from the keep-alive pool of MiuRead (miuread.koplugin/miuread/http.lua, AGPL-3.0).

local Keepalive = {
    IDLE_SECONDS = 15, -- a connection idle for longer is not used again
    MAX_USES = 100,    -- requests over one connection before a fresh one
}

local function lower(value) return tostring(value or ""):lower() end

local function header(headers, name)
    if type(headers) ~= "table" then return nil end
    if headers[name] ~= nil then return headers[name] end
    for key, value in pairs(headers) do
        if type(key) == "string" and key:lower() == name then return value end
    end
    return nil
end

local function default_now()
    local ok, socket = pcall(require, "socket")
    if ok and type(socket.gettime) == "function" then return socket.gettime() end
    return os.time()
end

--- An unconnected connection as socket.http would make it: LuaSec's for https (the TLS
--- handshake happens on connect, with socket.http's own TLS settings), plain TCP otherwise.
local function default_create(scheme)
    if scheme == "https" then
        local ok, https = pcall(require, "ssl.https")
        if not ok or type(https) ~= "table" or type(https.tcp) ~= "function" then
            return nil, "LuaSec is not available"
        end
        local made, conn = pcall(https.tcp({}))
        if not made then return nil, tostring(conn) end
        return conn
    end
    local ok, socket = pcall(require, "socket")
    if not ok then return nil, "LuaSocket is not available" end
    return socket.tcp()
end

--- Nothing is expected on an idle connection: if it has something to read (the server's FIN,
--- or leftovers), the server closed it or it is out of step, and it cannot carry a request.
local function default_readable(conn)
    local ok, socket = pcall(require, "socket")
    if not ok or type(socket.select) ~= "function" then return false end
    local called, readable = pcall(socket.select, { conn }, nil, 0)
    if not called then return true end
    return type(readable) == "table" and next(readable) ~= nil
end

-- The object socket.http uses as its socket for one request. Every field is set (false when
-- unused) so that only the methods below and the connection's own methods are looked up.
local Session = {}
local Session_mt = {
    __index = function(session, key)
        local method = Session[key]
        if method ~= nil then return method end
        local conn = rawget(session, "conn")
        local target = conn and conn[key]
        if type(target) ~= "function" then return nil end
        return function(_self, ...) return target(conn, ...) end
    end,
}

function Session:_drop()
    local conn = rawget(self, "conn")
    self.conn = nil
    if conn then pcall(conn.close, conn) end
end

function Session:settimeout(...)
    self.timeout = { ... }
    local conn = rawget(self, "conn")
    if conn then return conn:settimeout(...) end
    return 1
end

function Session:connect(host, port)
    port = tonumber(port) or port
    self.connects = self.connects + 1
    -- A second connect within one request means socket.http started over (it does so for an
    -- internal redirect) and abandoned the answer unread: only a new connection is clean.
    if rawget(self, "conn") and self.connects == 1 and self.host == host and self.port == port then
        self.reused = true
        self.pool.stats.reused = self.pool.stats.reused + 1
        return 1
    end
    self:_drop()
    local conn, err = self.pool.create(self.scheme)
    if not conn then return nil, err end
    self.conn, self.host, self.port, self.reused, self.uses = conn, host, port, false, 0
    self.pool.stats.opened = self.pool.stats.opened + 1
    if self.timeout then conn:settimeout(unpack(self.timeout)) end
    return conn:connect(host, port)
end

function Session:send(...)
    local conn = rawget(self, "conn")
    if not conn then return nil, "closed" end
    return conn:send(...)
end

function Session:receive(...)
    local conn = rawget(self, "conn")
    if not conn then return nil, "closed" end
    return conn:receive(...)
end

--- socket.http is done with the connection; Pool:finish decides whether it stays open.
function Session:close()
    self.done = true
    return 1
end

local Pool = {}
Pool.__index = Pool

--- opts (all optional, for tests): now() in seconds, create(scheme) -> unconnected connection
--- or nil, err, readable(conn) -> whether an idle connection has something to read.
function Keepalive.new(opts)
    opts = opts or {}
    return setmetatable({
        idle = {},
        stats = { opened = 0, reused = 0 },
        now = opts.now or default_now,
        create = opts.create or default_create,
        readable = opts.readable or default_readable,
    }, Pool)
end

--- The socket for one request to scheme://host:port, with the origin's open connection if it
--- is still usable.
function Pool:session(scheme, host, port)
    local key = tostring(scheme) .. "://" .. lower(host) .. ":" .. tostring(port)
    local entry = self.idle[key]
    self.idle[key] = nil
    if entry and (self.now() - entry.idle_since > Keepalive.IDLE_SECONDS or self.readable(entry.conn)) then
        pcall(entry.conn.close, entry.conn)
        entry = nil
    end
    return setmetatable({
        pool = self, key = key, scheme = scheme,
        conn = entry and entry.conn or nil,
        host = entry and entry.host or false, port = entry and entry.port or false,
        uses = entry and entry.uses or 0,
        connects = 0, reused = false, timeout = false, done = false,
    }, Session_mt)
end

--- After the request: ok is whether socket.http returned an answer, code and headers are the
--- answer's. The connection stays only for a complete, self-delimited answer over a single
--- connect that the server does not close.
function Pool:finish(session, ok, code, headers)
    local conn = rawget(session, "conn")
    if not conn then return end
    session.conn = nil
    local reusable = ok == true and type(code) == "number" and session.connects == 1
        and session.uses + 1 < Keepalive.MAX_USES
    if reusable then
        local delimited = header(headers, "content-length") ~= nil
            or lower(header(headers, "transfer-encoding")):find("chunked", 1, true) ~= nil
            or code == 204 or code == 304
        reusable = delimited and not lower(header(headers, "connection")):find("close", 1, true)
    end
    if not reusable then
        pcall(conn.close, conn)
        return
    end
    local previous = self.idle[session.key]
    if previous and previous.conn ~= conn then pcall(previous.conn.close, previous.conn) end
    self.idle[session.key] = {
        conn = conn, host = session.host, port = session.port,
        uses = session.uses + 1, idle_since = self.now(),
    }
end

function Pool:close()
    for key, entry in pairs(self.idle) do
        self.idle[key] = nil
        pcall(entry.conn.close, entry.conn)
    end
end

return Keepalive
