#!/usr/bin/env python3
"""Measure how /web/book/read credits reading time (`rt`) — for offline backfill.

Sends an "enter" report and then one periodic report per --rt value at the book's stored
position (progress, offset and summary unchanged), --gap seconds apart, and prints how much
the book's reading time (gateway /book/readinfo readingTime) grew after each one. Writes to
the account only with --write, and only for --approved-book; protected books are refused.
Prints no cookies, tokens or payloads.

usage: verify_read_time.py --settings <settings/airead.lua> --book-id <id> --approved-book <id>
       --rt 30 --rt 120 [--gap 10] [--settle 5] [--write]
"""

from __future__ import annotations

import argparse
import os
import hashlib
import json
import random
import sys
import time
from pathlib import Path

from fetch_weread_epub import WeReadClient, read_reader_state, reader_url_for, sorted_query, web_app_id, weread_e, weread_sign
from verify_progress_sync import (DEFAULT_READER_TOKEN, GATEWAY_URL, SKILL_VERSION, ValidationError, cookie_progress,
                                  load_settings, request_json)

# Books the tests must never touch: comma-separated ids in AIREAD_PROTECTED_BOOK_IDS.
PROTECTED_BOOK_IDS = set(filter(None, os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").replace(" ", "").split(",")))


def reading_time(api_key: str, book_id: str) -> int:
    info = request_json(GATEWAY_URL, method="POST",
                        data={"api_name": "/book/readinfo", "skill_version": SKILL_VERSION,
                              "bookId": book_id, "_t": int(time.time() * 1000)},
                        headers={"Authorization": f"Bearer {api_key}"})
    return int(info.get("readingTime") or 0) if isinstance(info, dict) else -1


def payload(book_id: str, node: dict, state, rt: int | None) -> dict:
    ts = int(time.time() * 1000)
    ct = int(ts / 1000)
    body = {
        "appId": web_app_id(),
        "b": weread_e(book_id),
        "c": weread_e(node.get("chapterUid") or 0),
        "ci": int(node.get("chapterIdx") or 0),
        "co": int(node.get("chapterOffset") or 0),
        "sm": str(node.get("summary") or "")[:20],
        "pr": int(node.get("progress") or 0),
        "ct": ct,
        "ps": state.psvts,
        "pc": state.pclts if state.pclts not in (None, "", "0", 0) else weread_e(ct),
    }
    if rt is not None:
        rn = random.randint(0, 999)
        body.update(rt=rt, ts=ts, rn=rn,
                    sg=hashlib.sha256(f"{ts}{rn}{state.token or DEFAULT_READER_TOKEN}".encode("utf-8")).hexdigest())
    body["s"] = weread_sign(sorted_query(body))
    return body


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--settings", type=Path, required=True)
    parser.add_argument("--book-id", required=True)
    parser.add_argument("--approved-book", required=True)
    parser.add_argument("--rt", type=int, action="append", required=True, help="reading seconds per report")
    parser.add_argument("--gap", type=float, default=10, help="seconds between reports")
    parser.add_argument("--settle", type=float, default=5, help="seconds before reading the total back")
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    book_id = str(args.book_id)
    if book_id in PROTECTED_BOOK_IDS or book_id != str(args.approved_book):
        print("refused: not the approved book", file=sys.stderr)
        return 2
    settings = load_settings(args.settings)
    client = WeReadClient(cookie_file=None, save_cookies=None,
                          cookie_string="; ".join(f"{k}={v}" for k, v in settings["cookies"].items()))
    web = cookie_progress(client, book_id)
    if isinstance(web, dict) and web.get("errCode") is not None and client.renew():
        web = cookie_progress(client, book_id)
    node = web.get("book") if isinstance(web, dict) and isinstance(web.get("book"), dict) else web
    if not isinstance(node, dict) or node.get("chapterUid") is None:
        raise ValidationError("no stored position to report at")
    referer = reader_url_for(book_id, node.get("chapterUid"))
    state = read_reader_state(client.get_text(referer, referer=referer))
    before = reading_time(settings["api_key"], book_id)
    print(f"reading time before: {before}s; position chapter={node.get('chapterUid')} co={node.get('chapterOffset')}")
    if not args.write:
        print("dry run: nothing sent")
        return 0

    def send(rt):
        result = client.post_json("https://weread.qq.com/web/book/read", payload(book_id, node, state, rt), referer=referer)
        return {k: result.get(k) for k in ("succ", "errCode", "errMsg") if isinstance(result, dict) and k in result}

    print("enter →", json.dumps(send(None), ensure_ascii=False))
    total = before
    for rt in args.rt:
        time.sleep(args.gap)
        verdict = send(rt)
        time.sleep(args.settle)
        now = reading_time(settings["api_key"], book_id)
        print(f"rt={rt} → {json.dumps(verdict, ensure_ascii=False)}; reading time {now}s (+{now - total})")
        total = now
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ValidationError as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
