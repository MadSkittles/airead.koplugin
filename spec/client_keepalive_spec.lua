-- Inside client:with_keepalive(fn) (the book download worker), requests to WeRead over HTTPS
-- share one open connection (airead.lib.keepalive) and ask the server to keep it open; the
-- pool is closed when fn ends, also when it fails. Outside it, and for other hosts, the mock
-- server or a proxy, every request still gets its own connection as before.
package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end

local connections = {}
package.preload["ssl.https"] = function()
    return { tcp = function(_params)
        return function()
            local conn = { closed = false, requests = 0 }
            function conn:settimeout() return 1 end
            function conn:connect() return 1 end
            function conn:send() self.requests = self.requests + 1; return 1 end
            function conn:receive() return "" end
            function conn:close() self.closed = true; return 1 end
            connections[#connections + 1] = conn
            return conn
        end
    end }
end
package.preload["socket"] = function()
    return { gettime = function() return 1000 end, select = function() return {} end }
end

local sent = {}
local http = {}
function http.request(options)
    sent[#sent + 1] = options
    if options.create then
        -- What socket.http does with a socket from create().
        local sock = options.create()
        sock:settimeout(15)
        local ok, err = sock:connect("weread.qq.com", 443)
        if not ok then return nil, err end
        sock:send("request")
        sock:close()
    end
    if options.sink then options.sink("{}") end
    return 1, 200, { ["content-length"] = "2" }, "HTTP/1.1 200 OK"
end
package.preload["socket.http"] = function() return http end
package.preload["ltn12"] = function()
    return { source = { string = function(value) return function() return value end end } }
end
package.preload["logger"] = function()
    return { info = function() end, err = function() end, warn = function() end, dbg = function() end }
end
package.preload["socketutil"] = function()
    return {
        set_timeout = function() end, reset_timeout = function() end,
        table_sink = function(target) return function(chunk) if chunk then target[#target + 1] = chunk end return 1 end end,
    }
end
package.preload["airead.lib.protocol"] = function()
    return { USER_AGENT = "spec", urlencode = function(value) return value end }
end

local Client = require("airead.lib.client")
local settings = { get = function(_self, _key, default) return default end, merge_set_cookie = function() end }
local client = Client:new(settings)
local E0 = "https://weread.qq.com/web/book/chapter/e_0"

local function header(options, name)
    for key, value in pairs(options.headers or {}) do
        if key:lower() == name then return value end
    end
end

-- Outside a keep-alive block: a connection per request, as socket.http does it.
client:request({ url = E0, method = "POST", body = "{}", skip_cookie = true })
expect(sent[1].create == nil and header(sent[1], "connection") == nil, "no shared connection outside")

-- Inside: the requests to WeRead share one connection, kept open between them.
local pool_seen
local result = client:with_keepalive(function(pool)
    pool_seen = pool
    for _i = 1, 3 do
        local text, code = client:request({ url = E0, method = "POST", body = "{}", skip_cookie = true })
        expect(text == "{}" and code == 200, "the answer comes through")
    end
    expect(sent[4].create ~= nil and header(sent[4], "connection") == "keep-alive",
        "asks the server to keep the connection open")
    expect(#connections == 1 and connections[1].requests == 3 and not connections[1].closed,
        "three requests over one connection")
    -- Other hosts keep their own connections.
    client:request({ url = "https://res.weread.qq.com.cdn.example/x.jpg", skip_cookie = true })
    expect(sent[5].create == nil, "not for other hosts")
    -- A request streaming to a file keeps the plain path too.
    client:request({ url = E0, skip_cookie = true, sink = function() return 1 end })
    expect(sent[6].create == nil, "not for a request with its own sink")
    return "done"
end)
expect(result == "done", "returns what the block returns")
expect(pool_seen.stats.opened == 1 and pool_seen.stats.reused == 2, "opened once, reused twice")
expect(connections[1].closed and client.keepalive_pool == nil, "closed when the block ends")

-- After the block: back to one connection per request.
client:request({ url = E0, skip_cookie = true })
expect(sent[#sent].create == nil, "no pool after the block")

-- A failing block still closes its connection, and the error comes through.
local ok, err = pcall(client.with_keepalive, client, function()
    client:request({ url = E0, skip_cookie = true })
    error("chapter failed", 0)
end)
expect(not ok and err == "chapter failed", tostring(err))
expect(connections[2].closed and client.keepalive_pool == nil, "closed after a failure")

-- Through a proxy, socket.http connects to the proxy: no shared connection then.
http.PROXY = "http://proxy.example:3128"
client:with_keepalive(function()
    client:request({ url = E0, skip_cookie = true })
end)
expect(sent[#sent].create == nil, "not through a proxy")
http.PROXY = nil

-- The mock server (development) keeps its own path.
local mock_client = Client:new({ get = settings.get, merge_set_cookie = function() end,
    mock_endpoint = "http://127.0.0.1:8765" })
mock_client:with_keepalive(function()
    mock_client:request({ url = E0, skip_cookie = true })
end)
expect(sent[#sent].create == nil, "not for the mock server")

print(("client_keepalive_spec: %d checks"):format(checks))
