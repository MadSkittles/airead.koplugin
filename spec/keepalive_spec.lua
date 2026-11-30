-- One reusable HTTPS connection per origin for socket.http (airead.lib.keepalive). socket.http
-- opens and closes a connection for every request; a book download sends three requests per
-- chapter, each paying a new TLS handshake. A session hands socket.http the open connection,
-- ignores its close(), and afterwards the pool keeps the connection only when the answer was
-- complete and the server lets it stay open.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local Keepalive = require("airead.lib.keepalive")

local made = {}
local function fake_conn()
    local conn = { closed = false, timeouts = {}, sent = {} }
    function conn:settimeout(...) self.timeouts[#self.timeouts + 1] = { ... }; return 1 end
    function conn:connect(host, port) self.target = host .. ":" .. tostring(port); return 1 end
    function conn:send(data) self.sent[#self.sent + 1] = data; return #data end
    function conn:receive() return "HTTP/1.1 200 OK" end
    function conn:close() self.closed = true; return 1 end
    function conn:getfd() return 7 end
    made[#made + 1] = conn
    return conn
end

local clock = 100
local pool = Keepalive.new {
    now = function() return clock end,
    create = function(scheme) expect(scheme == "https", "TLS connections"); return fake_conn() end,
    readable = function(conn) return conn.readable == true end,
}
local LENGTH = { ["content-length"] = "120" }

-- What socket.http does with the object create() returns.
local function exchange(session, host)
    expect(session:settimeout(15) == 1, "settimeout before connect")
    local ok, err = session:connect(host or "weread.qq.com", 443)
    expect(ok == 1, tostring(err))
    session:send("POST /web/book/chapter/e_0 HTTP/1.1\r\n")
    expect(session:receive(5) == "HTTP/1.1 200 OK", "receive goes to the connection")
    expect(session:getfd() == 7, "other socket methods go to the connection")
    session:close()
end

-- The first request opens a connection; socket.http's close() leaves it open.
local first = pool:session("https", "weread.qq.com", 443)
exchange(first)
expect(#made == 1 and made[1].target == "weread.qq.com:443", "connected once")
expect(made[1].timeouts[1] and made[1].timeouts[1][1] == 15, "the timeout socket.http set first")
expect(not made[1].closed and not first.reused, "still open after the answer")
pool:finish(first, true, 200, LENGTH)
expect(not made[1].closed, "kept for the next request")

-- The next request to the same origin uses it: no new connection.
local second = pool:session("https", "weread.qq.com", 443)
exchange(second)
expect(#made == 1 and second.reused, "reused the open connection")
expect(#made[1].sent == 2, "both requests went over the one connection")
pool:finish(second, true, 200, { ["transfer-encoding"] = "chunked" })
expect(pool.stats.opened == 1 and pool.stats.reused == 1, "one opened, one reused")

-- The server closes it: not kept.
local third = pool:session("https", "weread.qq.com", 443)
exchange(third)
pool:finish(third, true, 200, { ["content-length"] = "5", connection = "close" })
expect(made[1].closed, "Connection: close ends it")
local fourth = pool:session("https", "weread.qq.com", 443)
exchange(fourth)
expect(#made == 2 and not fourth.reused, "a new connection after a close")

-- An answer without a length (read until the server closes) is not reusable.
pool:finish(fourth, true, 200, {})
expect(made[2].closed, "an answer without a length ends it")

-- A failed request never leaves its connection behind.
local failed = pool:session("https", "weread.qq.com", 443)
exchange(failed)
pool:finish(failed, false)
expect(made[3].closed, "a failed request closes its connection")

-- Idle too long: closed and replaced.
local idle = pool:session("https", "weread.qq.com", 443)
exchange(idle)
pool:finish(idle, true, 200, LENGTH)
clock = clock + Keepalive.IDLE_SECONDS + 1
local after_idle = pool:session("https", "weread.qq.com", 443)
exchange(after_idle)
expect(made[4].closed and #made == 5 and not after_idle.reused, "a long-idle connection is replaced")
pool:finish(after_idle, true, 200, LENGTH)

-- The server closed it while idle (it became readable): replaced.
made[5].readable = true
local after_stale = pool:session("https", "weread.qq.com", 443)
exchange(after_stale)
expect(made[5].closed and #made == 6 and not after_stale.reused, "a connection the server closed is replaced")
pool:finish(after_stale, true, 200, LENGTH)

-- Another origin gets its own connection; both stay.
local other = pool:session("https", "i.weread.qq.com", 443)
exchange(other, "i.weread.qq.com")
expect(#made == 7 and made[7].target == "i.weread.qq.com:443", "a separate connection per origin")
pool:finish(other, true, 200, LENGTH)
expect(not made[6].closed and not made[7].closed, "both kept")

-- A second connect within one request (socket.http starting over) drops the first connection
-- and the exchange is not kept.
local twice = pool:session("https", "weread.qq.com", 443)
twice:connect("weread.qq.com", 443)
expect(twice.reused, "reused at first")
twice:connect("weread.qq.com", 443)
expect(made[6].closed and #made == 8, "started over on a new connection")
pool:finish(twice, true, 200, LENGTH)
expect(made[8].closed, "an exchange that connected twice is not kept")

-- Closing the pool closes what it keeps.
pool:close()
expect(made[7].closed, "the pool closes its idle connections")
local fresh = pool:session("https", "i.weread.qq.com", 443)
exchange(fresh, "i.weread.qq.com")
expect(not fresh.reused, "nothing left after close")
pool:finish(fresh, false)

-- A connection that cannot be opened fails the request like any socket error.
local broken = Keepalive.new { create = function() return nil, "no route to host" end }
local session = broken:session("https", "weread.qq.com", 443)
local ok, err = session:connect("weread.qq.com", 443)
expect(ok == nil and err == "no route to host", tostring(err))
expect(session:send("x") == nil, "nothing to send on")
broken:finish(session, false)

print(("keepalive_spec: %d checks"):format(checks))
