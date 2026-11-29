#!/usr/bin/env python3
"""
Verify the WeRead highlight write path the plugin uses (/web/book/addBookmark with a
Base64 markText, /web/book/bookmarklist, /web/book/removeBookmark).

The test passage comes from the book's public popular highlights (gateway
/book/bestbookmarks), so `range` and `markText` are WeRead's own values; the script never
opens the reader page or reports progress.

Default (dry run): only reads (popular highlights, your highlight list) and prints the
request it would send. With --write: adds the highlight, checks it appears in your
highlight list with the same range, then removes it again and checks it is gone.
A highlight is visible only to you, but WeRead may count it in "N 人划线".

Usage:
    python3 scripts/verify_note_writes.py --settings ~/koreader-dev/profile/settings/airead.lua \\
        --book-id 3300012345 [--write]
"""

import argparse
import base64
import json
import os
import re
import sys
import urllib.error
import urllib.request

UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36")
GATEWAY = "https://i.weread.qq.com/api/agent/gateway"
WEB = "https://weread.qq.com"
# Books the tests must never touch: comma-separated ids in AIREAD_PROTECTED_BOOK_IDS.
PROTECTED_BOOK_IDS = set(filter(None, os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").replace(" ", "").split(",")))


def settings_values(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    cookies = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))) if block else {}
    key = re.search(r'\["api_key"\]\s*=\s*"([^"]*)"', text)
    return cookies, key.group(1) if key else ""


def call(url, body=None, cookie=None, bearer=None):
    headers = {"Accept": "application/json, text/plain, */*", "User-Agent": UA, "Referer": WEB + "/",
               "Origin": WEB}
    if cookie:
        headers["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookie.items())
    if bearer:
        headers["Authorization"] = "Bearer " + bearer
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json;charset=UTF-8"
        data = json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, headers=headers, method="POST" if data else "GET")
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status, json.loads(response.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as err:
        return err.code, {"raw": err.read().decode("utf-8", "replace")[:200]}


def main():
    parser = argparse.ArgumentParser(description="Verify WeRead highlight writes")
    parser.add_argument("--settings", required=True, help="KOReader settings/airead.lua with the plugin login")
    parser.add_argument("--book-id", required=True)
    parser.add_argument("--write", action="store_true", help="really add and then remove one highlight")
    args = parser.parse_args()
    if args.book_id in PROTECTED_BOOK_IDS:
        raise SystemExit("refusing: this book is protected from testing")
    cookies, api_key = settings_values(args.settings)
    if not cookies or not api_key:
        raise SystemExit("login cookies or API key missing in the settings file")

    status, best = call(GATEWAY, {"api_name": "/book/bestbookmarks", "skill_version": "1.0.6",
                                  "bookId": args.book_id, "chapterUid": 0}, bearer=api_key)
    items = best.get("items") or []
    print(f"popular highlights: HTTP {status}, {len(items)} items, total {best.get('totalCount')}")
    if not items:
        raise SystemExit("no popular highlight to use as the test passage")
    mark = items[-1]  # least popular of the batch
    chapters = {c.get("chapterUid"): c for c in best.get("chapters") or []}
    chapter = chapters.get(mark["chapterUid"], {})
    payload = {
        "bookId": args.book_id, "chapterUid": mark["chapterUid"], "chapterIdx": chapter.get("chapterIdx", 0),
        "bookVersion": 0, "type": 1, "style": 1, "colorStyle": 5, "range": mark["range"],
        "markText": base64.b64encode(mark["markText"].encode()).decode(),
    }
    print(f"test passage: chapterUid={mark['chapterUid']} range={mark['range']} text={len(mark['markText'])} chars")

    status, mine = call(f"{WEB}/web/book/bookmarklist?bookId={args.book_id}&syncKey=0", cookie=cookies)
    print(f"your highlights: HTTP {status}, keys={sorted(mine)[:8]}, updated={len(mine.get('updated') or [])}")
    if not args.write:
        print("dry run; would POST /web/book/addBookmark with fields:", sorted(payload))
        return 0

    status, added = call(WEB + "/web/book/addBookmark", payload, cookie=cookies)
    print(f"addBookmark: HTTP {status} -> {added}")
    bookmark_id = added.get("bookmarkId")
    if not bookmark_id:
        return 1
    status, mine = call(f"{WEB}/web/book/bookmarklist?bookId={args.book_id}&syncKey=0", cookie=cookies)
    found = [b for b in mine.get("updated") or [] if b.get("bookmarkId") == bookmark_id]
    print("listed with the same range:", bool(found and found[0].get("range") == mark["range"]))
    status, removed = call(WEB + "/web/book/removeBookmark", {"bookmarkId": bookmark_id}, cookie=cookies)
    print(f"removeBookmark: HTTP {status} -> {removed}")
    status, mine = call(f"{WEB}/web/book/bookmarklist?bookId={args.book_id}&syncKey=0", cookie=cookies)
    print("gone afterwards:", not any(b.get("bookmarkId") == bookmark_id for b in mine.get("updated") or []))
    return 0


if __name__ == "__main__":
    sys.exit(main())
