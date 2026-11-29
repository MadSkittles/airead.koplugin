--[[--
Pure helpers for AI 问书 (/web/ai/proxy -> /ai/chatv2 and /ai/chat/suggest): request
parameters, merging polled answer text, response parsing and a small chat session
(ask -> poll while has_more -> follow up in the same chat).
]]

local AiModel = {}

local ERRORS = { [1] = "blocked", [10009] = "rate_limited", [10020] = "forbidden" }
local SESSION_ERRORS = { [-2012] = true, [-2010] = true }
local MAX_SUGGESTIONS = 4
local DEFAULT_MAX_POLLS = 90
local MIN_DELAY, MAX_DELAY, DEFAULT_DELAY = 1, 5, 1.5

--- /ai/chatv2 params. ctx = { book_id, chapter_uid, passage, chatid, session_id }
function AiModel.chat_params(question, ctx)
    ctx = ctx or {}
    return {
        query = question or "",
        chatid = ctx.chatid or "",
        session_id = ctx.session_id or "",
        accept_text_type = 1,
        bookId = ctx.book_id and tostring(ctx.book_id) or nil,
        weread_opt = {
            current_chapter_uid = ctx.chapter_uid,
            query_context = ctx.passage,
        },
        scene = 1,
    }
end

--- /ai/chat/suggest params (no selection range: "0-0", like the web reader).
function AiModel.suggest_params(ctx)
    ctx = ctx or {}
    return {
        bookId = ctx.book_id and tostring(ctx.book_id) or nil,
        chapterUid = ctx.chapter_uid,
        range = ctx.range or "0-0",
    }
end

--- Combine the answer so far with a polled piece that is either the full text so far
-- or only the new chunk.
function AiModel.merge_text(previous, incoming)
    previous, incoming = previous or "", incoming or ""
    if incoming == "" then return previous end
    if previous == "" or incoming:sub(1, #previous) == previous then return incoming end
    return previous .. incoming
end

--- Light Markdown (headings, bold, bullets) to plain text for e-ink display.
function AiModel.plain_text(text)
    if type(text) ~= "string" then return "" end
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
        line = line:gsub("^%s*#+%s+", "")
            :gsub("%*%*", ""):gsub("__", "")
            :gsub("^(%s*)[-*]%s+", "%1• ")
        lines[#lines + 1] = line
    end
    local result = table.concat(lines, "\n"):gsub("\n\n\n+", "\n\n")
    return (result:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- The real proxy returns the CGI response itself (verified for /ai/chat/suggest); accept a
-- `data`-wrapped response too, as in the web client's iframe bridge.
local function cgi_data(response)
    if type(response) ~= "table" then return nil end
    if response.errcode ~= nil or response.result ~= nil or response.chatid ~= nil
        or response.questions ~= nil then
        return response
    end
    if type(response.data) == "table" then return response.data end
    return nil
end

--- { text, has_more, chatid, session_id, interval, error }
function AiModel.parse_chat(response)
    local web_code = type(response) == "table" and tonumber(response.errCode) or nil
    if web_code and SESSION_ERRORS[web_code] then
        return { error = "session_expired", text = "", has_more = false }
    end
    local data = cgi_data(response)
    if not data then return { error = "bad_response", text = "", has_more = false } end
    local code = tonumber(data.errcode) or 0
    if code ~= 0 then
        return { error = ERRORS[code] or ("error_" .. code), text = "", has_more = false }
    end
    local result = type(data.result) == "table" and data.result or {}
    local thinking = type(data.thinking_result) == "table" and data.thinking_result or {}
    -- The server sends has_more as 1/0 (verified on the real account), the web code as booleans.
    local function more(value) return value == true or tonumber(value) == 1 end
    return {
        text = type(result.text) == "string" and result.text or "",
        has_more = more(result.has_more) or more(thinking.has_more),
        chatid = data.chatid,
        session_id = data.session_id,
        interval = tonumber(data.request_interval),
    }
end

--- Suggested questions as a list of non-empty strings (at most four).
function AiModel.parse_suggest(response)
    local data = cgi_data(response)
    local list = {}
    if not data or (tonumber(data.errcode) or 0) ~= 0 or type(data.questions) ~= "table" then return list end
    for _i, item in ipairs(data.questions) do
        local text = type(item) == "table" and (item.text or item.question) or item
        if type(text) == "string" and text:match("%S") then
            list[#list + 1] = text
            if #list >= MAX_SUGGESTIONS then break end
        end
    end
    return list
end

------------------------------------------------------------------------------
-- Chat session

local Session = {}
Session.__index = Session

--- ctx = { book_id, chapter_uid, passage }; opts = { max_polls }
function AiModel.session(ctx, opts)
    return setmetatable({
        ctx = ctx or {},
        max_polls = (opts and opts.max_polls) or DEFAULT_MAX_POLLS,
        chatid = "",
        turn = nil,
    }, Session)
end

--- Start a new question in this chat; returns the /ai/chatv2 params.
function Session:ask(question)
    self.turn = { question = question, answer = "", session_id = "", polls = 0 }
    return AiModel.chat_params(question, {
        book_id = self.ctx.book_id, chapter_uid = self.ctx.chapter_uid,
        passage = self.ctx.passage, chatid = self.chatid,
    })
end

--- Params for polling the running answer.
function Session:poll_params()
    local turn = self.turn or {}
    return AiModel.chat_params(turn.question, {
        book_id = self.ctx.book_id, chapter_uid = self.ctx.chapter_uid,
        passage = self.ctx.passage, chatid = self.chatid, session_id = turn.session_id,
    })
end

--- Feed a /ai/chatv2 response. Returns { done, error, delay (seconds, when not done) }.
function Session:apply(response)
    local turn = self.turn
    if not turn then return { done = true, error = "no_question" } end
    local parsed = AiModel.parse_chat(response)
    if parsed.error then
        turn.error, turn.done = parsed.error, true
        return { done = true, error = parsed.error }
    end
    if parsed.chatid and parsed.chatid ~= "" then self.chatid = parsed.chatid end
    if parsed.session_id and parsed.session_id ~= "" then turn.session_id = parsed.session_id end
    turn.answer = AiModel.merge_text(turn.answer, parsed.text)
    turn.polls = turn.polls + 1
    if not parsed.has_more then
        turn.done = true
        return { done = true }
    end
    if turn.polls >= self.max_polls then
        turn.error, turn.done = "timeout", true
        return { done = true, error = "timeout" }
    end
    local delay = parsed.interval and parsed.interval / 1000 or DEFAULT_DELAY
    return { done = false, delay = math.max(MIN_DELAY, math.min(MAX_DELAY, delay)) }
end

--- End the running turn because a request failed (network, guard, HTTP error).
function Session:fail(code)
    if self.turn then self.turn.error, self.turn.done = code, true end
    return { done = true, error = code }
end

function Session:question() return self.turn and self.turn.question end
function Session:answer() return self.turn and self.turn.answer or "" end
function Session:error() return self.turn and self.turn.error end
function Session:done() return self.turn == nil or self.turn.done == true end

return AiModel
