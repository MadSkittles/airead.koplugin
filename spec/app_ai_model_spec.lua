package.path = "./?.lua;./?/init.lua;" .. package.path
local checks = 0
local function expect(condition, message)
    checks = checks + 1
    if not condition then error(message or ("check " .. checks .. " failed"), 2) end
end
local Ai = require("airead.lib.app.ai_model")

local params = Ai.chat_params("这段话想表达什么？", { book_id = "900001", chapter_uid = 2, passage = "窗外的风" })
expect(params.query == "这段话想表达什么？" and params.chatid == "" and params.session_id == "", "first turn ids")
expect(params.bookId == "900001" and params.accept_text_type == 1 and params.scene == 1, "fixed fields")
expect(params.weread_opt.current_chapter_uid == 2 and params.weread_opt.query_context == "窗外的风", "context")
local follow = Ai.chat_params("再说说", { book_id = "1", chatid = "c1", session_id = "s1" })
expect(follow.chatid == "c1" and follow.session_id == "s1", "follow-up turn keeps the chat")

-- Polled text may arrive as the full text so far or as a new chunk.
expect(Ai.merge_text("", "合成") == "合成", "first chunk")
expect(Ai.merge_text("合成", "合成 AI 回答") == "合成 AI 回答", "full text so far replaces")
expect(Ai.merge_text("合成 AI", "回答") == "合成 AI回答", "chunk appends")
expect(Ai.merge_text("合成 AI 回答", "合成 AI 回答") == "合成 AI 回答", "repeat is idempotent")

local parsed = Ai.parse_chat({ data = { errcode = 0, chatid = "c", session_id = "s",
    result = { text = "答", has_more = true } } })
expect(parsed.text == "答" and parsed.has_more == true and parsed.chatid == "c" and parsed.session_id == "s",
    "parse running answer")
-- The real server sends has_more as a number (verified on the real account: {"has_more":1}).
parsed = Ai.parse_chat({ errcode = 0, chatid = "bookid_1", session_id = "wr_session_x",
    thinking_result = { text = "", type = 2, has_more = 1 }, result = { text = "", type = 2, has_more = 1 } })
expect(parsed.has_more == true, "has_more = 1 keeps polling")
expect(Ai.parse_chat({ errcode = 0, result = { text = "完", has_more = 0 } }).has_more == false, "has_more = 0 ends")
expect(Ai.parse_chat({ data = { errcode = 10009 } }).error == "rate_limited", "rate limit code")
expect(Ai.parse_chat({ data = { errcode = 1 } }).error == "blocked", "anti-rubbish code")
expect(Ai.parse_chat({ data = { errcode = 10020 } }).error == "forbidden", "forbidden user code")
expect(Ai.parse_chat(nil).error == "bad_response", "missing data")
expect(Ai.parse_chat({ errcode = 0, chatid = "c", result = { text = "直" } }).text == "直",
    "proxy may return the CGI response without a data wrapper")
expect(Ai.parse_chat({ errCode = -2012 }).error == "session_expired", "web session error")
expect(Ai.parse_chat({ errcode = 0, result = { text = "顶" }, data = { other = 1 } }).text == "顶",
    "the real proxy returns the CGI response at the top level, even if it has a data field")
expect(Ai.merge_text("好的。", "。") == "好的。。", "a chunk equal to the tail is still a chunk")

-- Answers use light Markdown; show them as plain text on e-ink.
expect(Ai.plain_text("### 标题\n**重点**内容\n- 第一\n* 第二\n\n\n\n结尾 2*3") == "标题\n重点内容\n• 第一\n• 第二\n\n结尾 2*3",
    "markdown cleanup: " .. Ai.plain_text("### 标题\n**重点**内容\n- 第一\n* 第二\n\n\n\n结尾 2*3"))
expect(Ai.plain_text(nil) == "", "nil answer")

-- Suggested questions (/ai/chat/suggest).
local sp = Ai.suggest_params({ book_id = "900001", chapter_uid = 2 })
expect(sp.bookId == "900001" and sp.chapterUid == 2 and sp.range == "0-0", "suggest params")
local qs = Ai.parse_suggest({ data = { questions = { "问一", { text = "问二" }, "", "问三", "问四", "问五" } } })
expect(#qs == 4 and qs[1] == "问一" and qs[2] == "问二" and qs[4] == "问四", "suggestions: strings, max 4")
expect(#Ai.parse_suggest({ data = { errcode = 1 } }) == 0 and #Ai.parse_suggest(nil) == 0, "no suggestions")
-- Verified real shape (2026-11-27): unwrapped, with questionHints and dropOldMsgs.
local real = Ai.parse_suggest({ dropOldMsgs = 1, prompts = {}, questions = { "问甲", "问乙" },
    questionHints = { { question = "问甲", hints = "x" } } })
expect(#real == 2 and real[1] == "问甲", "real suggest response")

-- A chat session: ask, poll while has_more, then follow up in the same chat.
local s = Ai.session({ book_id = "900001", chapter_uid = 2, passage = "窗外的风" })
local p1 = s:ask("这段话想表达什么？")
expect(p1.query == "这段话想表达什么？" and p1.chatid == "" and p1.session_id == "", "first ask")
local step = s:apply({ data = { errcode = 0, chatid = "c", session_id = "s1",
    result = { text = "合成", has_more = true }, request_interval = 200 } })
expect(not step.done and step.delay == 1 and s:answer() == "合成", "running answer clamps the poll delay")
local p2 = s:poll_params()
expect(p2.query == p1.query and p2.chatid == "c" and p2.session_id == "s1", "poll keeps the ids")
step = s:apply({ data = { errcode = 0, chatid = "c", session_id = "s1",
    result = { text = "合成 AI 回答", has_more = false } } })
expect(step.done and not step.error and s:answer() == "合成 AI 回答" and s:question() == p1.query, "finished")
local p3 = s:ask("再说说")
expect(p3.chatid == "c" and p3.session_id == "" and s:answer() == "", "follow-up starts a new turn in the chat")
step = s:apply({ data = { errcode = 10009 } })
expect(step.done and step.error == "rate_limited" and s:error() == "rate_limited", "errors end the turn")
local slow = Ai.session({ book_id = "1" }, { max_polls = 2 })
slow:ask("q")
slow:apply({ data = { errcode = 0, result = { text = "a", has_more = true } } })
step = slow:apply({ data = { errcode = 0, result = { text = "ab", has_more = true } } })
expect(step.done and step.error == "timeout" and slow:answer() == "ab", "too many polls end the turn")
local failing = Ai.session({ book_id = "1" })
failing:ask("q")
step = failing:fail("network")
expect(step.done and step.error == "network" and failing:error() == "network" and failing:done(),
    "a failed request ends the turn")
print(("app_ai_model_spec: %d checks"):format(checks))
