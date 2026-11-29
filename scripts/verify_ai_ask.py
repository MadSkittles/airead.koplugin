#!/usr/bin/env python3
"""
Verify AI 问书 through the WeRead web proxy (/web/ai/proxy -> /ai/chat/suggest, /ai/chatv2).

What it checks (shapes only; no credentials are printed):
1. /ai/chat/suggest for a book/chapter: wrapper keys, errcode, suggested questions.
2. With --ask: /ai/chatv2 for one question, polled while result/thinking has_more:
   per poll errcode, has_more, request_interval, text length and whether the text is
   cumulative (starts with the previous text) or a delta chunk; then the final answer.
   A question leaves a record in the account's AI history: only run --ask on purpose.

Usage:
    python3 scripts/verify_ai_ask.py --settings ~/koreader-dev/profile/settings/airead.lua \\
        --book-id 3300012345 --chapter-uid 2 [--ask "这段话想表达什么？" --passage "选中的文字"]

Cookies come from --cookie / WEREAD_COOKIE or the KOReader plugin settings file.
On an expired web session (-2012) the script stops; open the plugin once (it renews and
saves the session) and retry. --renew renews in memory only, which may leave the plugin
with an outdated session afterwards.
"""

import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

UA = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/537.36 (KHTML, like Gecko) "
    "Chrome/148.0.0.0 Safari/537.36"
)
PROXY = "https://weread.qq.com/web/ai/proxy"
RENEWAL = "https://weread.qq.com/web/login/renewal"
# Books the tests must never touch: comma-separated ids in AIREAD_PROTECTED_BOOK_IDS.
PROTECTED_BOOK_IDS = set(filter(None, os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").replace(" ", "").split(",")))
SESSION_EXPIRED = {-2012, -2010}


def cookies_from_settings(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    if not block:
        raise SystemExit("no cookies table in " + path)
    pairs = re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))
    return dict(pairs)


def cookie_header(jar):
    return "; ".join(f"{k}={v}" for k, v in jar.items())


def merge_set_cookie(jar, headers):
    for value in headers.get_all("Set-Cookie") or []:
        name, _, rest = value.partition("=")
        jar[name.strip()] = rest.split(";", 1)[0]


def post(url, body, jar):
    req = urllib.request.Request(url, data=json.dumps(body).encode("utf-8"), method="POST", headers={
        "Accept": "application/json, text/plain, */*",
        "Content-Type": "application/json;charset=UTF-8",
        "Origin": "https://weread.qq.com",
        "Referer": "https://weread.qq.com/",
        "Cookie": cookie_header(jar),
        "User-Agent": UA,
    })
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8", "replace")), resp.headers
    except urllib.error.HTTPError as err:
        text = err.read().decode("utf-8", "replace")
        try:
            return err.code, json.loads(text), err.headers
        except ValueError:
            return err.code, {"raw": text[:200]}, err.headers


def proxy(cgi, params, jar, renewed):
    body = {"path": cgi, "method": "POST", "params": params, "timeout": 5000}
    status, data, _ = post(PROXY, body, jar)
    code = data.get("errCode") if isinstance(data, dict) else None
    if code in SESSION_EXPIRED and renewed[0] is None:
        raise SystemExit(f"web session expired ({code}): open the plugin once to renew it, or pass --renew")
    if code in SESSION_EXPIRED and not renewed[0]:
        renewed[0] = True
        r_status, r_data, r_headers = post(RENEWAL, {"rq": "%2Fweb%2Fbook%2Fread", "ql": False}, jar)
        print(f"session expired ({code}); renewal HTTP {r_status} succ={r_data.get('succ')}")
        merge_set_cookie(jar, r_headers)
        status, data, _ = post(PROXY, body, jar)
    return status, data


def shape(value, depth=0):
    if isinstance(value, dict):
        if depth > 1:
            return "{…}"
        return "{" + ", ".join(f"{k}: {shape(v, depth + 1)}" for k, v in value.items()) + "}"
    if isinstance(value, list):
        return f"list[{len(value)}]"
    if isinstance(value, str):
        return f"str[{len(value)}]"
    return type(value).__name__ + (f"={value}" if isinstance(value, (int, bool)) else "")


def cgi_data(response):
    if isinstance(response, dict) and isinstance(response.get("data"), dict):
        return response["data"]
    return response if isinstance(response, dict) else {}


def main():
    parser = argparse.ArgumentParser(description="Verify WeRead AI 问书 (/web/ai/proxy)")
    parser.add_argument("--cookie", default=os.environ.get("WEREAD_COOKIE", ""))
    parser.add_argument("--settings", help="KOReader settings/airead.lua with the plugin login")
    parser.add_argument("--book-id", required=True)
    parser.add_argument("--chapter-uid", type=int)
    parser.add_argument("--ask", help="question to ask (leaves a record in the AI history)")
    parser.add_argument("--passage", default="", help="selected text sent as query_context")
    parser.add_argument("--max-polls", type=int, default=60)
    parser.add_argument("--renew", action="store_true", help="renew an expired web session in memory")
    args = parser.parse_args()

    if args.book_id in PROTECTED_BOOK_IDS:
        raise SystemExit("refusing: this book is protected from testing")
    if args.cookie:
        jar = dict(part.strip().split("=", 1) for part in args.cookie.split(";") if "=" in part)
    elif args.settings:
        jar = cookies_from_settings(args.settings)
    else:
        raise SystemExit("provide --cookie, WEREAD_COOKIE or --settings")
    renewed = [False if args.renew else None]

    status, suggest = proxy("/ai/chat/suggest", {
        "bookId": args.book_id, "chapterUid": args.chapter_uid, "range": "0-0",
    }, jar, renewed)
    print(f"suggest HTTP {status}: {shape(suggest)}")
    data = cgi_data(suggest)
    for question in (data.get("questions") or [])[:6]:
        print("  suggested:", question if isinstance(question, str) else shape(question))

    if not args.ask:
        print("(no --ask: skipped /ai/chatv2)")
        return
    params = {
        "query": args.ask, "chatid": "", "session_id": "", "accept_text_type": 1,
        "bookId": args.book_id, "scene": 1,
        "airead_opt": {"current_chapter_uid": args.chapter_uid, "query_context": args.passage},
    }
    previous = ""
    for poll in range(1, args.max_polls + 1):
        status, response = proxy("/ai/chatv2", params, jar, renewed)
        data = cgi_data(response)
        if poll == 1:
            print(f"chatv2 HTTP {status}: {shape(response)}")
        result = data.get("result") or {}
        thinking = data.get("thinking_result") or {}
        text = result.get("text") or ""
        mode = "cumulative" if previous and text.startswith(previous) else ("delta" if previous else "first")
        has_more = bool(result.get("has_more") or thinking.get("has_more"))
        print(f"poll {poll}: errcode={data.get('errcode')} has_more={has_more} "
              f"interval={data.get('request_interval')} text={len(text)} ({mode}) "
              f"thinking={len(thinking.get('text') or '')}")
        if data.get("errcode") not in (0, None) or not has_more:
            break
        previous = text if mode != "delta" else previous + text
        params.update(chatid=data.get("chatid") or "", session_id=data.get("session_id") or "")
        time.sleep(max(1.0, min(5.0, (data.get("request_interval") or 1500) / 1000)))
    print("--- final answer ---")
    print(text if mode != "delta" else previous + text)


if __name__ == "__main__":
    sys.exit(main())
