#!/usr/bin/env python3
"""Check how /web/book/read signatures are verified when the summary holds ! ' ( ) *.

The `s` field signs the sorted query of all fields. The browser builds that query with
encodeURIComponent, which leaves ! ' ( ) * unescaped; the plugin escaped them. This script
sends one progress-only report (rt = 0: no reading time) for the approved test book with the
chosen encoding, or a deliberately wrong signature, and prints only the server's verdict
(errCode / errMsg / succ), never cookies, tokens or the payload.

Without --write nothing is sent: it prints whether the two encodings differ for the summary.
Protected books are refused, and so is any book other than --approved-book.

usage: verify_read_signature.py --settings <settings/airead.lua> --book-id <id> --approved-book <id>
       [--summary TEXT] [--encoding js|rfc] [--bad-signature] [--write]
"""

from __future__ import annotations

import argparse
import os
import json
import random
import sys
import time
from pathlib import Path

from fetch_weread_epub import (
    WeReadClient,
    read_reader_state,
    reader_url_for,
    sorted_query,
    web_app_id,
    weread_e,
    weread_sign,
)
from verify_progress_sync import DEFAULT_READER_TOKEN, ValidationError, cookie_progress, load_settings
import hashlib

# Books the tests must never touch: comma-separated ids in AIREAD_PROTECTED_BOOK_IDS.
PROTECTED_BOOK_IDS = set(filter(None, os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").replace(" ", "").split(",")))


def build_payload(book_id: str, node: dict, summary: str, state) -> dict:
    ts = int(time.time() * 1000)
    rn = random.randint(0, 999)
    ct = int(ts / 1000)
    pc = state.pclts if state.pclts not in (None, "", "0", 0) else weread_e(ct)
    return {
        "appId": web_app_id(),
        "b": weread_e(book_id),
        "c": weread_e(node.get("chapterUid") or 0),
        "ci": int(node.get("chapterIdx") or 0),
        "co": int(node.get("chapterOffset") or 0),
        "sm": summary[:20],
        "pr": int(node.get("progress") or 0),
        "rt": 0,
        "ts": ts,
        "rn": rn,
        "sg": hashlib.sha256(f"{ts}{rn}{state.token or DEFAULT_READER_TOKEN}".encode("utf-8")).hexdigest(),
        "ct": ct,
        "ps": state.psvts,
        "pc": pc,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--settings", type=Path, required=True)
    parser.add_argument("--book-id", required=True)
    parser.add_argument("--approved-book", required=True, help="the one book the owner approved writes on")
    parser.add_argument("--summary", help="summary to send (default: the stored one)")
    parser.add_argument("--encoding", choices=("js", "rfc"), default="js")
    parser.add_argument("--bad-signature", action="store_true", help="send s=0 to see how a bad signature is answered")
    parser.add_argument("--write", action="store_true", help="really send the report")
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
        raise ValidationError("no stored progress to report against")
    summary = args.summary if args.summary is not None else str(node.get("summary") or "")
    print(f"position: chapterUid={node.get('chapterUid')} chapterOffset={node.get('chapterOffset')} "
          f"progress={node.get('progress')} summary={summary[:20]!r}")

    referer = reader_url_for(book_id, node.get("chapterUid"))
    state = read_reader_state(client.get_text(referer, referer=referer))
    payload = build_payload(book_id, node, summary, state)
    js = weread_sign(sorted_query(payload, js_compatible=True))
    rfc = weread_sign(sorted_query(payload, js_compatible=False))
    print(f"encodings differ for this summary: {js != rfc}")
    payload["s"] = "0" if args.bad_signature else (js if args.encoding == "js" else rfc)
    if not args.write:
        print("dry run: nothing sent")
        return 0
    result = client.post_json("https://weread.qq.com/web/book/read", payload, referer=referer)
    verdict = {key: result.get(key) for key in ("succ", "errCode", "errcode", "errMsg", "errmsg")
               if isinstance(result, dict) and key in result}
    print("sent with", "bad signature" if args.bad_signature else f"{args.encoding} encoding",
          "→", json.dumps(verdict, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ValidationError as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
