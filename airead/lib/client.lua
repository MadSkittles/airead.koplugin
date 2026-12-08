local ltn12 = require("ltn12")
local logger = require("airead.lib.logger")
local socketutil = require("socketutil")
local http = require("socket.http")
local Cookie = require("airead.lib.cookie")
local DerivedLogin = require("airead.lib.derived_login")
local WeRead = require("airead.lib.protocol")
local SafetyGuard = require("airead.lib.safety_guard")
local RateLimit = require("airead.lib.rate_limit")
local Keepalive = require("airead.lib.keepalive")
local TrustedClock = require("airead.lib.trusted_clock")
local Diagnostics = require("airead.lib.diagnostics")
local ErrorText = require("airead.lib.error_text")
local NetErrors = require("airead.lib.net_errors")

local ok_json, json = pcall(require, "json")
if not ok_json then
    ok_json, json = pcall(require, "rapidjson")
end

local DEFAULT_TIMEOUT_SECONDS = 15
-- A request on KOReader's own thread taking this long or more goes to the diagnostics log.
local SLOW_REQUEST_MS = 2000
local Client = {}
Client.__index = Client

local function header_value(headers, name)
    if type(headers) ~= "table" or type(name) ~= "string" then return nil end
    if headers[name] ~= nil then return headers[name] end
    local target = name:lower()
    if headers[target] ~= nil then return headers[target] end
    for key, value in pairs(headers) do
        if type(key) == "string" and key:lower() == target then return value end
    end
    return nil
end

local function scalar_header_value(headers, name)
    local value = header_value(headers, name)
    if type(value) == "table" then
        if value[1] == nil then return nil end
        return tostring(value[1])
    end
    return value
end

local function http_error(client, code, text, headers)
    text = text or ""
    local content_type = tostring(header_value(headers, "content-type") or "unknown")
    local parts = {
        "HTTP " .. tostring(code),
        "content_type=" .. content_type,
        "body_bytes=" .. tostring(#text),
    }
    local looks_like_json = content_type:lower():find("json", 1, true)
        or text:match("^%s*{") ~= nil
        or text:match("^%s*%[") ~= nil
    if looks_like_json and #text <= 65536 then
        local ok, data = pcall(function()
            return client:json_decode(text)
        end)
        if ok and type(data) == "table" then
            local err_code = data.errCode or data.errcode or data.code
            local err_message = data.errMsg or data.errmsg or data.message or data.msg
            if err_code ~= nil then
                table.insert(parts, "error_code=" .. tostring(err_code))
            end
            if err_message ~= nil then
                local message = tostring(err_message):gsub("[%c]+", " "):sub(1, 200)
                table.insert(parts, "error_message=" .. message)
            end
        end
    end
    return table.concat(parts, ", ")
end

local function deepcopy(value)
    if type(value) ~= "table" then
        return value
    end
    local out = {}
    for key, item in pairs(value) do
        out[key] = deepcopy(item)
    end
    return out
end

local function table_summary(value)
    if type(value) ~= "table" then
        return type(value)
    end
    local count = 0
    for _key in pairs(value) do
        count = count + 1
    end
    return "table(" .. tostring(count) .. ")"
end

local function log_error(err)
    local text = tostring(err):gsub("[%c]+", " ")
    if #text > 500 then
        return text:sub(1, 500) .. "..."
    end
    return text
end

-- crash.log gets at most this much of an answer: a web page in full could carry the reader's
-- own data into a shared log (problem reports attach airead.lib.diagnostics instead).
local LOGGED_BODY_CHARS = 300

local function log_response(label, context, text)
    context = context or {}
    text = text or ""
    if #text > LOGGED_BODY_CHARS then text = text:sub(1, LOGGED_BODY_CHARS) .. "…" end
    logger.err(
        label,
        "method=", tostring(context.method or "unknown"),
        "url=", tostring(context.url or "unknown"),
        "api=", tostring(context.api_name or "unknown"),
        "status=", tostring(context.code or "unknown"),
        "content_type=", tostring(header_value(context.headers, "content-type") or "unknown"),
        "body_bytes=", tostring(#text),
        "response_body=", text
    )
end

local function merge_req_opts(default_opts, user_opts)
    default_opts = default_opts or {}
    if not user_opts then
        return deepcopy(default_opts)
    end
    local result = deepcopy(default_opts)
    for k, v in pairs(user_opts) do
        if k == "headers" and type(v) == "table" then
            result.headers = result.headers or {}
            for hk, hv in pairs(v) do
                local target = hk:lower()
                for existing_k, _ in pairs(result.headers) do
                    if type(existing_k) == "string" and existing_k:lower() == target then
                        result.headers[existing_k] = nil
                    end
                end
                result.headers[hk] = deepcopy(hv)
            end
        else
            result[k] = deepcopy(v)
        end
    end
    return result
end

local function is_weread_url(url)
    local authority = tostring(url or ""):match("^https?://([^/]+)")
    if not authority then
        return false
    end
    local host = authority:lower():gsub(":%d+$", "")
    return host == "weread.qq.com" or host:sub(-#".weread.qq.com") == ".weread.qq.com"
end

--- scheme, lower-case host and port of a URL (the port defaults by scheme).
local function url_endpoint(url)
    local scheme, authority = tostring(url or ""):match("^(https?)://([^/?#]+)")
    if not scheme then return nil end
    local host, port = authority:match("^(.-):(%d+)$")
    host = (host or authority):lower()
    return scheme, host, tonumber(port) or (scheme == "https" and 443 or 80)
end

local function absolute_url(base_url, location)
    if type(location) ~= "string" or location == "" then
        return nil
    end
    if location:match("^https?://") then
        return location
    end
    local scheme, host = tostring(base_url or ""):match("^(https?)://([^/]+)")
    if not scheme then
        return location
    end
    if location:sub(1, 1) == "/" then
        return scheme .. "://" .. host .. location
    end
    local prefix = base_url:match("^(https?://.*/)") or (scheme .. "://" .. host .. "/")
    return prefix .. location
end

local function url_origin(url)
    local scheme, authority = tostring(url or ""):match("^(https?)://([^/]+)")
    if not scheme then
        return nil
    end
    return scheme:lower() .. "://" .. authority:lower()
end

local function clear_cross_origin_headers(headers)
    for key in pairs(headers or {}) do
        local name = tostring(key):lower()
        if name == "authorization" or name == "cookie" or name == "origin" then
            headers[key] = nil
        end
    end
end

--- A short code naming the API of a request, for the diagnostics log: the gateway's api name
--- ("/shelf/sync" -> "shelf.sync") or the last part of the path ("…/chapter/e_0" -> "e_0").
-- WeRead's own hosts, whose paths name the API (others are named by their host only).
local API_HOSTS = { ["weread.qq.com"] = true, ["i.weread.qq.com"] = true }

--- A request's name for the diagnostics log: the gateway API ("shelf.sync"), or the words of a
-- WeRead path ("web.book.chapter.e_0"). A reader id, an article id or a picture's file name
-- would tell what was read, so only word segments are kept; its other hosts give the host only.
local function api_code(url, diagnostic_api)
    local name
    if diagnostic_api then
        name = tostring(diagnostic_api):gsub("/", ".")
    else
        local host, path = tostring(url or ""):match("^%a+://([^/?#:]+)[^/?#]*([^?#]*)")
        if not host then return nil end
        if API_HOSTS[host:lower()] then
            local words = {}
            for segment in path:gmatch("[^/]+") do
                if #segment <= 24 and segment:match("^%a[%a_]*%d?$") then words[#words + 1] = segment end
            end
            name = table.concat(words, ".")
        else
            name = host:lower()
        end
    end
    name = name:gsub("^%.+", ""):gsub("[^%w_%.%-]", "")
    return name ~= "" and name:sub(1, 64) or nil
end

function Client:new(settings)
    -- The shared cooldown lives next to the plugin's data (workers see it too), as does the
    -- diagnostics log.
    if type(settings) == "table" and settings.data_dir then
        RateLimit.configure(settings.data_dir)
        Diagnostics.configure(settings.data_dir)
    end
    return setmetatable({
        settings = settings,
    }, self)
end

function Client:json_encode(data)
    if not ok_json then
        error("JSON module is not available")
    end
    if json.encode then
        return json.encode(data)
    end
    return json:encode(data)
end

function Client:json_decode(text)
    if not ok_json then
        error("JSON module is not available")
    end
    if json.decode then
        return json.decode(text)
    end
    return json:decode(text)
end

function Client:decode_http_json(text, context)
    local ok, data = pcall(self.json_decode, self, text)
    if not ok then
        log_response("HTTP JSON decode failed:", context, text)
        error(data, 0)
    end

    if type(data) == "table" then
        local err_code = data.errCode or data.errcode
        local failed_succ = data.succ ~= nil
            and data.succ ~= true
            and tonumber(data.succ) ~= 1
        if (err_code ~= nil and tonumber(err_code) ~= 0) or failed_succ then
            log_response("API response reported an error:", context, text)
        end
    end
    return data
end

function Client:request(opts)
    opts = opts or {}
    local body = opts.body
    if not self.settings.mock_endpoint then
        -- Development/test installs with a safety file: refuse writes and protected books
        -- before anything is sent. Inactive (no-op) on normal installs.
        local refusal = SafetyGuard.check(opts.method or (body and "POST" or "GET"), opts.url, body)
        if refusal then error(refusal, 0) end
    end
    -- WeRead said to slow down: nothing goes to it until the cooldown ends.
    local to_weread = is_weread_url(opts.url)
    if to_weread and RateLimit.active() then
        error(RateLimit.ERROR .. ": " .. tostring(opts.url):gsub("%?.*$", ""), 0)
    end
    local response
    local headers = {
        ["User-Agent"] = WeRead.USER_AGENT,
        ["Accept"] = "application/json, text/plain, */*"
    }
    local is_handle_cookie = not opts.skip_cookie and is_weread_url(opts.url)

    if is_handle_cookie then
        local cookies = self.settings:get("cookies", {})
        local cookie_header = Cookie.to_header(cookies)
        if cookie_header ~= "" then
            headers["Cookie"] = cookie_header
        end
    end

    if body then
        headers["Content-Length"] = tostring(#body)
    end
    local block_timeout = DEFAULT_TIMEOUT_SECONDS
    local total_timeout = -1
    if type(opts.timeout) == "table" and opts.timeout[1] then
        block_timeout = opts.timeout[1]
        total_timeout = opts.timeout[2] or block_timeout
    elseif type(opts.timeout) == "number" then
        block_timeout = opts.timeout
    end
    socketutil:set_timeout(block_timeout, total_timeout)

    local sink_to_use = opts.sink
    if not sink_to_use then
        response = {}
        sink_to_use = socketutil.table_sink(response)
    end

    local req_opts = merge_req_opts({
        method = body and "POST" or "GET",
        source = body and ltn12.source.string(body) or nil,
        sink = sink_to_use,
        headers = headers,
    }, opts)
    -- Redirects are handled explicitly by request_follow so credentials can be
    -- rebuilt for every destination instead of being copied across origins.
    req_opts.redirect = false
    local diagnostic_api = req_opts.diagnostic_api
    req_opts.diagnostic_api = nil

    if self.settings.mock_endpoint then
        -- Only this plugin's requests are redirected. Never forward credentials
        -- or let an unavailable mock fall back to the original destination.
        req_opts.url = self.settings.mock_endpoint .. "/__proxy?url=" .. WeRead.urlencode(opts.url)
        local mock_headers = {}
        for key, value in pairs(req_opts.headers or {}) do
            local name = tostring(key):lower()
            if name == "content-type" or name == "content-length"
                or name == "accept" or name == "user-agent" then
                mock_headers[key] = value
            end
        end
        req_opts.headers = mock_headers
        -- LuaSocket falls back to http.PROXY for nil/false. Point this request
        -- at the mock itself so a global Internet proxy cannot intercept it.
        req_opts.proxy = self.settings.mock_endpoint
        is_handle_cookie = false
    end

    -- Inside with_keepalive (the book download worker), WeRead requests share one open HTTPS
    -- connection. Not through a proxy: socket.http would hand the proxy connection to it.
    local pool, session = self.keepalive_pool, nil
    if pool and to_weread and not self.settings.mock_endpoint and not opts.sink
        and not req_opts.proxy and not http.PROXY then
        local scheme, host, port = url_endpoint(opts.url)
        if scheme == "https" then
            session = pool:session(scheme, host, port)
            req_opts.create = function() return session end
            req_opts.headers = req_opts.headers or {}
            req_opts.headers["Connection"] = "keep-alive"
        end
    end

    -- What KOReader's thread waits on: a stall meanwhile names it (airead.lib.diagnostics), and a
    -- request of SLOW_REQUEST_MS or more there is written (other services without their name).
    local activity = Diagnostics.begin(to_weread and api_code(opts.url, diagnostic_api) or "other")
    local results = { pcall(http.request, req_opts) }
    local elapsed_ms = Diagnostics.finish(activity)
    if elapsed_ms and elapsed_ms >= SLOW_REQUEST_MS and Diagnostics.in_main_process() then
        Diagnostics.record("http_slow", { api = to_weread and api_code(opts.url, diagnostic_api) or "other",
            ms = math.floor(elapsed_ms) })
    end
    if session then
        pool:finish(session, results[1] == true and results[2] == 1, tonumber(results[3]), results[4])
    end
    socketutil:reset_timeout()
    if not results[1] then
        logger.err(
            "HTTP transport failed:",
            "method=", tostring(req_opts.method),
            "url=", tostring(req_opts.url),
            "api=", tostring(diagnostic_api or "unknown"),
            "error=", tostring(results[2])
        )
        if to_weread then
            Diagnostics.record("http_failed", { api = api_code(opts.url, diagnostic_api),
                kind = ErrorText.kind(results[2]) or "error" })
        end
        error(results[2])
    end
    local _, raw_code, resp_headers, status = results[2], results[3], results[4], results[5]
    if status == nil and type(raw_code) == "string" then
        status = raw_code
    end

    if not opts.sink then response = table.concat(response) end
    if is_handle_cookie and opts.persist_response_cookies ~= false then
        local set_cookie = header_value(resp_headers, "set-cookie")
        if set_cookie then
            self.settings:merge_set_cookie(set_cookie)
        end
    end

    local code = tonumber(raw_code)
    if to_weread then
        -- WeRead's own time (Date): the device clock's difference to it, for filing offline
        -- reading by the right hours (airead.lib.trusted_clock); saved when it moves a minute.
        local offset = TrustedClock.offset(scalar_header_value(resp_headers, "date"), os.time())
        if offset and type(self.settings.set) == "function" then
            local known = tonumber(self.settings:get("clock_offset", nil))
            if not known or math.abs(known - offset) > 60 then
                self.settings:set("clock_offset", offset)
                if type(self.settings.flush) == "function" then self.settings:flush() end
            end
        end
        -- Too fast: HTTP 429, or a rate-limit errcode in a (small) JSON answer.
        local errcode = type(response) == "string" and #response < 4096
            and response:match('"err[Cc]ode"%s*:%s*(%-?%d+)') or nil
        if code == 429 or RateLimit.code(errcode) then
            local hit_at = RateLimit.now()
            local ends = RateLimit.hit(header_value(resp_headers, "retry-after"), hit_at)
            logger.warn("WeRead rate limit: requests wait until", os.date("%H:%M:%S", ends),
                "code=", tostring(code), "errcode=", tostring(errcode))
            Diagnostics.record("rate_limited", { api = api_code(opts.url, diagnostic_api), status = code,
                errcode = tonumber(errcode), seconds = ends - hit_at })
        end
        -- The diagnostics log keeps failed requests: the API, the status and WeRead's code only.
        if not code or code >= 400 or (tonumber(errcode) and tonumber(errcode) ~= 0) then
            Diagnostics.record("http_failed", { api = api_code(opts.url, diagnostic_api), status = code,
                errcode = tonumber(errcode), kind = not code and (ErrorText.kind(raw_code) or "error") or nil })
        end
    end
    if code and code >= 400 then
        log_response("HTTP response failed:", {
            method = req_opts.method,
            url = req_opts.url,
            api_name = diagnostic_api,
            code = code,
            headers = resp_headers,
        }, type(response) == "string" and response or "")
    elseif not code then
        log_response("HTTP response unavailable:", {
            method = req_opts.method,
            url = req_opts.url,
            api_name = diagnostic_api,
            code = status or raw_code,
            headers = resp_headers,
        }, type(response) == "string" and response or "")
    end

    return response, code, resp_headers or {}, status
end

--- Runs fn(pool) with WeRead requests sharing one open HTTPS connection (airead.lib.keepalive,
--- whose pool.stats count the connections opened and reused). For the book download worker: a
--- forked process, so the connection never outlives it or reaches another process. The
--- connection is closed when fn ends, also when it fails; fn's results or error come through.
function Client:with_keepalive(fn)
    local pool = Keepalive.new()
    local previous = self.keepalive_pool
    self.keepalive_pool = pool
    local results = { n = 0 }
    local function collect(...) results = { n = select("#", ...), ... } end
    collect(pcall(fn, pool))
    self.keepalive_pool = previous
    pool:close()
    if not results[1] then error(results[2], 0) end
    return unpack(results, 2, results.n)
end

function Client:test_mock_connection(config)
    local endpoint, err = require("airead.lib.mock_environment").endpoint(config)
    if not endpoint then error(err) end
    local probe = Client:new({ get = function(_self, _key, default) return default end })
    local text, code = probe:request({
        url = endpoint .. "/health", proxy = endpoint, timeout = { 3, 3 }, skip_cookie = true,
    })
    if code ~= 200 or probe:json_decode(text).service ~= "weread-mock" then
        error("The address did not respond as a WeRead mock server")
    end
    return endpoint
end

function Client:request_follow(opts, max_redirects)
    local request_opts = deepcopy(opts or {})
    local on_redirect = request_opts.on_redirect
    request_opts.on_redirect = nil
    max_redirects = max_redirects or request_opts.maxredirects or 5
    request_opts.maxredirects = nil
    local url = request_opts.url

    for _redirect_index = 0, max_redirects do
        request_opts.url = url
        local text, code, headers, status = self:request(request_opts)
        local is_redirect = code == 301 or code == 302 or code == 303
            or code == 307 or code == 308
        if not is_redirect then
            return text, code, headers, status, url
        end

        local next_url = absolute_url(url, header_value(headers, "location"))
        if not next_url then
            return text, code, headers, status, url
        end
        if on_redirect then
            on_redirect(url, next_url, code)
        end
        if url_origin(url) ~= url_origin(next_url) then
            clear_cross_origin_headers(request_opts.headers)
        end
        if code == 303 or ((code == 301 or code == 302)
            and request_opts.method ~= "GET" and request_opts.method ~= "HEAD") then
            request_opts.method = "GET"
            request_opts.body = nil
            request_opts.source = nil
            if request_opts.headers then
                for key in pairs(request_opts.headers) do
                    if tostring(key):lower() == "content-length" then
                        request_opts.headers[key] = nil
                    end
                end
            end
        end
        url = next_url
    end
    error("Too many redirects")
end

-- Download a response directly to disk. The sink deliberately stays open when
-- LuaSocket signals end-of-response because request_follow may need to reuse it
-- after a redirect. On every redirect the partial response body is discarded.
function Client:download_to_file(url, path, opts)
    opts = opts or {}
    local part_path = path .. ".part"
    pcall(os.remove, part_path)
    local handle, open_err = io.open(part_path, "wb")
    if not handle then error(open_err or "could not create download file") end

    local bytes = 0
    local max_bytes = tonumber(opts.max_bytes)
    local function reopen()
        if handle then handle:close() end
        handle, open_err = io.open(part_path, "wb")
        if not handle then error(open_err or "could not reset download file") end
        bytes = 0
    end
    local function sink(chunk)
        if not chunk then return 1 end
        if max_bytes and bytes + #chunk > max_bytes then
            return nil, "download exceeds size limit"
        end
        local ok, err = handle:write(chunk)
        if not ok then return nil, err end
        bytes = bytes + #chunk
        return 1
    end

    local request_opts = merge_req_opts(opts, {
        url = url,
        method = "GET",
        maxredirects = 5,
        sink = sink,
        on_redirect = function()
            reopen()
        end,
        headers = {
            ["Accept"] = header_value(opts.headers, "Accept") or opts.accept or "*/*",
            ["Referer"] = header_value(opts.headers, "Referer") or opts.referer or "https://weread.qq.com/",
        },
    })
    request_opts.max_bytes = nil
    request_opts.accept = nil
    request_opts.referer = nil

    local ok, text, code, resp_headers = pcall(function()
        return self:request_follow(request_opts)
    end)
    if handle then handle:close() end
    handle = nil
    if not ok then
        pcall(os.remove, part_path)
        error(text, 0)
    end
    if not code or code < 200 or code >= 300 then
        pcall(os.remove, part_path)
        error(http_error(self, code, text, resp_headers))
    end
    if bytes == 0 then
        pcall(os.remove, part_path)
        error("download returned an empty body")
    end
    pcall(os.remove, path)
    local renamed, rename_err = os.rename(part_path, path)
    if not renamed then
        pcall(os.remove, part_path)
        error(rename_err or "could not commit downloaded file")
    end
    return path, bytes, resp_headers
end

function Client:post_json(url, data, opts)
    opts = opts or {}
    local referer = header_value(opts.headers, "Referer") or opts.referer
    local req_opts = merge_req_opts(opts, {
        url = url,
        method = "POST",
        body = self:json_encode(data),
        headers = {
            ["Content-Type"] = "application/json;charset=UTF-8",
            ["Origin"] = "https://weread.qq.com",
            ["Referer"] = referer or "https://weread.qq.com/",
        }})
    local text, code, resp_headers = self:request(req_opts)
    if code and code >= 200 and code < 300 then
        return self:decode_http_json(text, {
            method = "POST",
            url = url,
            api_name = opts.diagnostic_api,
            code = code,
            headers = resp_headers,
        }), code, resp_headers
    end
    error(http_error(self, code, text, resp_headers))
end

function Client:get_text(url, opts)
    opts = opts or {}
    local accept = header_value(opts.headers, "Accept") or opts.accept
    local referer = header_value(opts.headers, "Referer") or opts.referer
    local req_opts = merge_req_opts(opts, {
        url = url,
        method = "GET",
        headers = {
            ["Accept"] = accept or "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            ["Referer"] = referer or "https://weread.qq.com/",
        }})
    local text, code, resp_headers = self:request(req_opts)
    if code and code >= 200 and code < 300 then
        return text, code, resp_headers
    end
    error(http_error(self, code, text, resp_headers))
end

function Client:get_public_text(url, opts)
    opts = opts or {}
    local req_opts = merge_req_opts(opts, {
        maxredirects = 5,
        headers = {
            ["Accept"] = header_value(opts.headers, "Accept") or opts.accept or "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            ["Referer"] = header_value(opts.headers, "Referer") or opts.referer or "https://mp.weixin.qq.com/",
        }
    })
    local text, code, resp_headers, _status, final_url = self:request_follow(
        merge_req_opts(req_opts, { url = url, method = "GET" })
    )
    if not code or code < 200 or code >= 300 then
        error(http_error(self, code, text, resp_headers))
    end
    return text, {
        code = code,
        content_type = header_value(resp_headers, "content-type"),
        length = #(text or ""),
        url = final_url or url,
    }
end

function Client:get_binary(url, opts)
    opts = opts or {}
    local req_opts = merge_req_opts(opts, {
        maxredirects = 5,
        headers = {
            ["Accept"] = header_value(opts.headers, "Accept") or opts.accept or "*/*",
            ["Referer"] = header_value(opts.headers, "Referer") or opts.referer or "https://weread.qq.com/",
        }
    })
    local text, code, resp_headers = self:request_follow(
        merge_req_opts(req_opts, { url = url, method = "GET" })
    )
    if code and code >= 200 and code < 300 then
        return text, code, resp_headers
    end
    error(http_error(self, code, text, resp_headers))
end

--- Whether `err` is a child process's expired web session (see renewal_disabled).
Client.is_renewal_needed = NetErrors.renewal_needed

--- Renew an expired web session. In a child process (renewal_disabled set there) it is reported
--- to KOReader's own process instead: the renewal writes the settings file, which belongs to that
--- process. A login made from the e-ink authorization (一次扫码登录) renews through the e-ink
--- refresh token; a web login through /web/login/renewal, and when WeRead refuses that, the same
--- account's e-ink authorization takes over (airead.lib.derived_login), so no new scan is needed.
function Client:renew_cookie()
    if self.renewal_disabled then error(NetErrors.RENEWAL_NEEDED, 0) end
    if DerivedLogin.active(self.settings) then return DerivedLogin.renew(self) end
    local ok, result, code, resp_headers = pcall(self._renew_web_session, self)
    if ok then return result, code, resp_headers end
    if ErrorText.kind(result) == "login_expired" and DerivedLogin.adopt(self.settings) then
        logger.info("web login could not renew; continuing with the e-ink authorization of the same account")
        return DerivedLogin.renew(self)
    end
    error(result, 0)
end

function Client:_renew_web_session()
    local result, code, resp_headers = self:post_json("https://weread.qq.com/web/login/renewal", {
        rq = "%2Fweb%2Fbook%2Fread",
        ql = false,
    }, {
        -- Do not persist renewal cookies until the response explicitly confirms
        -- success; failed renewals must leave the current credential set intact.
        persist_response_cookies = false,
    })
    if not WeRead.is_success_response(result) then
        error("Cookie renewal response did not include succ=1")
    end
    local updates = {}
    local set_cookie = header_value(resp_headers, "set-cookie")
    if set_cookie then
        updates.cookies = Cookie.merge_set_cookie(
            self.settings:get("cookies", {}),
            set_cookie
        )
    end
    local wr_ticket = scalar_header_value(resp_headers, "x-wr-ticket")
    if wr_ticket and wr_ticket ~= "" then
        updates.wr_ticket = wr_ticket
    end
    local wr_wrpa = scalar_header_value(resp_headers, "x-wrpa-0")
    if wr_wrpa and wr_wrpa ~= "" then
        updates.wr_wrpa = wr_wrpa
    end
    self.settings:update_auth(updates, { replace_cookies = true })
    return result, code, resp_headers
end

function Client:gateway(api_name, params)
    local payload = merge_req_opts({
        api_name = api_name,
        skill_version = (params and params.skill_version) or WeRead.SKILL_VERSION
    }, params)

    local api_key = self.settings:get("api_key", "")
    if api_key == "" then
        error("WeRead API key is not configured")
    end
    local result, code, headers = self:post_json("https://i.weread.qq.com/api/agent/gateway", payload, {
        diagnostic_api = api_name,
        skip_cookie = true,
        headers = {
            ["Authorization"] = "Bearer " .. api_key,
        },
    })
    -- Let the safety guard (if active) learn protected book ids by title.
    if type(result) == "table" then
        SafetyGuard.observe_books(result.books)
        for _i, group in ipairs(type(result.results) == "table" and result.results or {}) do
            if type(group) == "table" then SafetyGuard.observe_books(group.books) end
        end
        if result.bookId and result.title then SafetyGuard.observe_books({ result }) end
    end
    return result, code, headers
end

function Client:get_shelf()
    logger.info(
        "shelf sync request:",
        "api=/shelf/sync",
        "skill_version=", WeRead.SKILL_VERSION,
        "auth=api_key",
        "cookies=skipped",
        "params=none"
    )
    local ok, result, code, headers = pcall(
        self.gateway,
        self,
        "/shelf/sync",
        {}
    )
    if not ok then
        logger.err(
            "shelf sync failed:",
            "api=/shelf/sync",
            "skill_version=", WeRead.SKILL_VERSION,
            "error=", log_error(result)
        )
        error(result, 0)
    end

    logger.info(
        "shelf sync completed:",
        "api=/shelf/sync",
        "http_status=", tostring(code or "unknown"),
        "response=", table_summary(result),
        "books=", table_summary(type(result) == "table" and result.books or nil),
        "archive=", table_summary(type(result) == "table" and result.archive or nil),
        "albums=", table_summary(type(result) == "table" and result.albums or nil),
        "mp=", table_summary(type(result) == "table" and result.mp or nil)
    )
    return result, code, headers
end

local JSON_ACCEPT = "application/json, text/plain, */*"
local SESSION_EXPIRED = { [-2012] = true, [-2010] = true }

--- Run fetch(); on an expired web session (errCode -2012 / -2010) renew the cookies
-- once and retry, like the web client does.
function Client:with_session_retry(fetch)
    local result = fetch()
    local code = type(result) == "table" and tonumber(result.errCode or result.errcode) or nil
    if code and SESSION_EXPIRED[code] then
        logger.info("web session expired (errCode " .. code .. "); renewing cookies and retrying once")
        self:renew_cookie()
        result = fetch()
    end
    return result
end

--- GET a WeRead web JSON API (with one session renewal on expiry).
function Client:get_web_json(url)
    return self:with_session_retry(function()
        local text = self:get_text(url, { accept = JSON_ACCEPT })
        return self:decode_http_json(text, { method = "GET", url = url })
    end)
end

--- Bookstore category tree: rankings (group type 28) and categories. Public, read-only.
function Client:get_store_categories()
    local url = "https://weread.qq.com/web/categories?synckey=0"
    return self:get_web_json(url)
end

--- Books of a category (numeric id) or ranking (e.g. "rising"); public, read-only.
-- `max_index` is the last searchIdx of the previous page (pages hold ~20 books).
function Client:get_category_books(category_id, max_index)
    category_id = tostring(category_id)
    local query = {}
    if (tonumber(max_index) or 0) > 0 then query[#query + 1] = "maxIndex=" .. math.floor(tonumber(max_index)) end
    if not category_id:match("^%d+$") then query[#query + 1] = "rank=1" end
    local url = "https://weread.qq.com/web/bookListInCategory/" .. WeRead.urlencode(category_id)
        .. (#query > 0 and ("?" .. table.concat(query, "&")) or "")
    return self:get_web_json(url)
end

--- 账户: the coin balance for `pf` ("android_html": the coins shared with the Android app).
-- The web client posts {pf}; it only reads ({balance, giftBalance, peerBalance, ...}).
function Client:get_pay_balance(pf)
    return self:with_session_retry(function()
        return self:post_json("https://weread.qq.com/web/pay/balance", { pf = pf or "android_html" },
            { diagnostic_api = "/web/pay/balance" })
    end)
end

--- 账户: the 会员卡 summary ({expiredTime, remainTime, expired, isPaying, permanent, ...}).
function Client:get_member_card_summary()
    return self:get_web_json("https://weread.qq.com/web/pay/memberCardSummary?pf=ios")
end

--- AI 问书: call an AI CGI (/ai/chatv2, /ai/chat/suggest) through /web/ai/proxy.
-- Returns the decoded proxy response; the CGI result is in `.data`.
function Client:ai_proxy(cgi, params)
    return self:with_session_retry(function()
        return self:post_json("https://weread.qq.com/web/ai/proxy", {
            path = cgi, method = "POST", params = params or {}, timeout = 5000,
        }, { diagnostic_api = cgi, timeout = { 15, 20 } })
    end)
end

-- Web writes the plugin may send (shapes verified by scripts/verify_note_writes.py).
local WRITE_PATHS = {
    ["/web/book/addBookmark"] = true,
    ["/web/book/removeBookmark"] = true,
    ["/web/review/add"] = true,
    ["/web/review/like"] = true,
    ["/web/review/comment"] = true,
    ["/web/book/markStatus"] = true,
    ["/mp/shelf/addToShelf"] = true,
    ["/web/review/edit"] = true,
    ["/web/review/delete"] = true,
}

--- POST a write to the web API (renewing an expired session once). Returns the decoded
-- response; callers classify errors (-2041 = captcha: stop all writes).
function Client:web_write(path, body)
    if not WRITE_PATHS[path] then error("unsupported WeRead write: " .. tostring(path)) end
    return self:with_session_retry(function()
        return self:post_json("https://weread.qq.com" .. path, body or {}, { diagnostic_api = path })
    end)
end

--- WeRead dictionary + encyclopedia (百科) lookup for `word`; read-only.
function Client:get_dict_query(word)
    local url = "https://weread.qq.com/web/dict/query?word=" .. WeRead.urlencode(tostring(word or ""))
    return self:get_web_json(url)
end

--- Full web bookInfo (word count, pricing, rating details); read-only, needs login.
function Client:get_web_book_info(book_id)
    local url = "https://weread.qq.com/web/book/info?bookId=" .. WeRead.urlencode(tostring(book_id))
    return self:get_web_json(url)
end

function Client:get_book_info(book_id)
    return self:gateway("/book/info", { bookId = book_id })
end

function Client:get_book_reviews(book_id, review_list_type, count)
    return self:gateway("/review/list", {
        bookId = book_id,
        reviewListType = review_list_type or 1,
        count = count or 20,
    })
end

function Client:get_progress(book_id)
    return self:gateway("/book/getprogress", { bookId = book_id })
end

function Client:get_web_progress(book_id)
    local url = "https://weread.qq.com/web/book/getProgress?bookId="
        .. WeRead.urlencode(book_id)
        .. "&_=" .. tostring(os.time() * 1000)
    local text, code, headers = self:get_text(url, {
        accept = "application/json, text/plain, */*",
        referer = WeRead.reader_url(book_id),
    })
    return self:decode_http_json(text, {
        method = "GET",
        url = url,
        code = code,
        headers = headers,
    })
end

-- Reading statistics detail.
-- mode: "weekly" | "monthly" | "annually" | "overall"
-- base_time: optional Unix timestamp; server normalizes it to the period start
--            (Monday / 1st of month / Jan 1st). Pass 0/nil for the current period.
function Client:get_read_stats(mode, base_time)
    local params = { mode = mode or "monthly" }
    if base_time and tonumber(base_time) and tonumber(base_time) > 0 then
        params.baseTime = tonumber(base_time)
    end
    return self:gateway("/readdata/detail", params)
end

--- One page of a public account's article list; offset = article groups already loaded
-- (docs/weread-api-reference.md §6.3, as the Web reader pages it).
function Client:get_mp_articles(book_id, offset, wr_ticket)
    local url = string.format(
        "https://weread.qq.com/web/mp/articles?bookId=%s&offset=%d",
        WeRead.urlencode(book_id),
        math.max(0, math.floor(tonumber(offset) or 0))
    )

    local custom_headers = {
        ["Accept"] = "application/json, text/plain, */*",
        ["Referer"] = "https://weread.qq.com/",
    }

    if wr_ticket and wr_ticket ~= "" then
        custom_headers["x-wr-ticket"] = wr_ticket
    end

    local wrpa = self.settings:get("wr_wrpa", "")
    if wrpa ~= "" then
        custom_headers["x-wrpa-0"] = wrpa
    end

    local text, code, resp_headers = self:request({
        url = url,
        method = "GET",
        headers = custom_headers,
    })

    if code and code >= 200 and code < 300 then
        local data = self:decode_http_json(text, {
            method = "GET",
            url = url,
            code = code,
            headers = resp_headers,
        })
        if data.errCode and data.errCode ~= 0 then
            return nil, data.errCode
        end
        return data, nil
    end
    error(http_error(self, code, text, resp_headers))
end

function Client:get_mp_content(review_id, opts)
    opts = opts or {}
    local url = "https://weread.qq.com/web/mp/content?reviewId=" .. WeRead.urlencode(review_id)

    local custom_headers = {
        ["Accept"] = "text/html,application/xhtml+xml,*/*",
        ["Referer"] = opts.referer or "https://weread.qq.com/",
    }
    if not opts.skip_mp_auth_headers then
        local wr_ticket = self.settings:get("wr_ticket", "")
        if wr_ticket ~= "" then custom_headers["x-wr-ticket"] = wr_ticket end

        local wrpa = self.settings:get("wr_wrpa", "")
        if wrpa ~= "" then custom_headers["x-wrpa-0"] = wrpa end
    end

    local text, code, resp_headers = self:request({
        url = url,
        method = "GET",
        headers = custom_headers,
        timeout = opts.timeout,
    })

    if code and code >= 200 and code < 300 then
        return text, {
            code = code,
            content_type = header_value(resp_headers, "content-type"),
            length = #(text or ""),
            url = url,
        }
    end
    error(http_error(self, code, text, resp_headers))
end

function Client:report_read(payload, referer)
    return self:post_json("https://weread.qq.com/web/book/read", payload, {
        referer = referer or "https://weread.qq.com/",
    })
end

function Client:get_chapter_underlines(book_id, chapter_uid)
    if not book_id or tostring(book_id) == "" then
        return false, nil, "empty book_id"
    end
    if not chapter_uid then
        return false, nil, "empty chapter_uid"
    end

    local ok, result = pcall(function()
        return self:gateway("/book/underlines", {
            bookId = tostring(book_id),
            chapterUid = chapter_uid,
        })
    end)
    if not ok then
        return false, nil, tostring(result)
    end
    if type(result) ~= "table" then
        return false, nil, "underlines: gateway returned non-table"
    end
    return true, result
end

function Client:build_chapter_review_batches(ranges)
    local BATCH_SIZE = 30
    local batches = {}
    for batch_start = 1, #(ranges or {}), BATCH_SIZE do
        local batch = {}
        for index = batch_start, math.min(batch_start + BATCH_SIZE - 1, #ranges) do
            batch[#batch + 1] = {
                range = ranges[index],
                maxIdx = 0,
                count = 30,
                synckey = 0,
            }
        end
        batches[#batches + 1] = batch
    end
    return batches
end

function Client:get_chapter_reviews_batch(book_id, chapter_uid, batch)
    if not book_id or tostring(book_id) == "" then
        return false, nil, "empty book_id"
    end
    if not chapter_uid then
        return false, nil, "empty chapter_uid"
    end
    if type(batch) ~= "table" or #batch == 0 then
        return true, { reviews = {} }
    end

    local ok, result = pcall(function()
        return self:gateway("/book/readreviews", {
            bookId = tostring(book_id),
            chapterUid = chapter_uid,
            reviews = batch,
        })
    end)
    if not ok then
        return false, nil, tostring(result)
    end
    if type(result) ~= "table" or type(result.reviews) ~= "table" then
        return false, nil, "readreviews: gateway returned invalid data"
    end
    return true, result
end

function Client:get_chapter_reviews(book_id, chapter_uid, ranges)
    if type(ranges) ~= "table" or #ranges == 0 then
        return true, { reviews = {} }
    end

    local all_reviews = {}
    local batches = self:build_chapter_review_batches(ranges)
    local socket_ok, socket = pcall(require, "socket")

    for batch_index, batch in ipairs(batches) do
        local ok, result = self:get_chapter_reviews_batch(book_id, chapter_uid, batch)
        if ok and type(result) == "table" and type(result.reviews) == "table" then
            for _, review in ipairs(result.reviews) do
                all_reviews[#all_reviews + 1] = review
            end
        end

        if batch_index < #batches and socket_ok and socket.sleep then
            socket.sleep(0.3)
        end
    end

    return true, { reviews = all_reviews }
end

--- One thought as WeRead has it now (GET /web/review/single, no comments), renewing an expired
--- web session once. A deleted thought answers errCode -2031. Raises on network errors.
function Client:get_review(review_id)
    return self:get_web_json("https://weread.qq.com/web/review/single?reviewId="
        .. WeRead.urlencode(tostring(review_id or "")) .. "&commentsCount=0&commentsDirection=0&likesCount=0&synckey=0")
end

function Client:get_review_comments(review_id, count, opts)
    opts = opts or {}
    if type(review_id) ~= "string" or review_id == "" then
        return false, nil, "empty review_id"
    end

    local comments_count = count or 20
    local url = "https://weread.qq.com/web/review/single"
        .. "?reviewId=" .. WeRead.urlencode(review_id)
        .. "&commentsCount=" .. tostring(comments_count)
        .. "&commentsDirection=" .. tostring(opts.comments_direction or 0)
        .. "&likesCount=" .. tostring(opts.likes_count or 0)
        .. "&synckey=" .. tostring(opts.synckey or 0)

    local ok, text, code, headers = pcall(function()
        return self:get_text(url, {
            accept = "application/json, text/plain, */*",
            referer = opts.referer or "https://weread.qq.com/",
            timeout = opts.timeout,
        })
    end)
    if not ok then
        return false, nil, tostring(text)
    end
    if not text or text == "" then
        return false, nil, "empty response"
    end

    local decode_ok, parsed = pcall(function()
        return self:decode_http_json(text, {
            method = "GET",
            url = url,
            code = code,
            headers = headers,
        })
    end)
    if not decode_ok or type(parsed) ~= "table" then
        return false, text, "invalid JSON"
    end
    return true, parsed, nil
end
return Client
