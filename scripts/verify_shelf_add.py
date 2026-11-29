#!/usr/bin/env python3
"""
Verify 加入书架, the write the plugin's book detail page sends:
POST https://weread.qq.com/mp/shelf/addToShelf {"bookIds": ["<id>"]}  ->  {"succ": 1}
(-2001 when the shelf is full, -2041 when WeRead asks for a verification).

Default (dry run): only reads your shelf (gateway /shelf/sync) to say whether the book is
already there, and prints the request it would send. With --write: sends it, then reads the
shelf again and checks the book is there.

There is no known API to remove a book from the shelf again (移出书架 was not found in the
web client), so after --write remove the test book in the WeRead app if you do not want it.
Depending on your privacy settings, friends may see the book on your shelf.

Usage:
    python3 scripts/verify_shelf_add.py --settings ~/koreader-dev/profile/settings/airead.lua \\
        --book-id 3300012345 [--write]
"""

import argparse
import json
import os
import re
import urllib.error
import urllib.request

UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36")
GATEWAY = "https://i.weread.qq.com/api/agent/gateway"
SHELF_ADD = "https://weread.qq.com/mp/shelf/addToShelf"
# Books the tests must never touch: comma-separated ids in AIREAD_PROTECTED_BOOK_IDS.
PROTECTED_BOOK_IDS = set(filter(None, os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").replace(" ", "").split(",")))


def settings_values(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    cookies = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))) if block else {}
    key = re.search(r'\["api_key"\]\s*=\s*"([^"]*)"', text)
    return cookies, key.group(1) if key else ""


def post(url, body, cookie=None, bearer=None):
    headers = {"Accept": "application/json, text/plain, */*", "User-Agent": UA,
               "Referer": "https://weread.qq.com/", "Origin": "https://weread.qq.com",
               "Content-Type": "application/json;charset=UTF-8"}
    if cookie:
        headers["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookie.items())
    if bearer:
        headers["Authorization"] = "Bearer " + bearer
    request = urllib.request.Request(url, data=json.dumps(body).encode(), headers=headers, method="POST")
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status, json.loads(response.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as err:
        return err.code, {"raw_length": len(err.read())}


def on_shelf(api_key, book_id):
    status, shelf = post(GATEWAY, {"api_name": "/shelf/sync", "skill_version": "1.0.6"}, bearer=api_key)
    books = shelf.get("books") or []
    return status, len(books), any(str(b.get("bookId")) == book_id for b in books)


def main():
    parser = argparse.ArgumentParser(description="Verify 加入书架 (/mp/shelf/addToShelf)")
    parser.add_argument("--settings", required=True, help="KOReader settings/airead.lua with the plugin login")
    parser.add_argument("--book-id", required=True)
    parser.add_argument("--write", action="store_true", help="really add the book to your shelf")
    args = parser.parse_args()
    if args.book_id in PROTECTED_BOOK_IDS:
        raise SystemExit("refusing: this book is protected from testing")
    cookies, api_key = settings_values(args.settings)
    if not cookies or not api_key:
        raise SystemExit("login cookies or API key missing in the settings file")

    status, count, present = on_shelf(api_key, args.book_id)
    print(f"shelf: HTTP {status}, {count} books, test book on shelf: {present}")
    body = {"bookIds": [args.book_id]}
    print(f"request: POST {SHELF_ADD} {json.dumps(body)}")
    if not args.write:
        print("dry run: nothing sent (add --write to send it)")
        return
    if present:
        raise SystemExit("the book is already on your shelf; pick another one to see the change")
    status, response = post(SHELF_ADD, body, cookie=cookies)
    print(f"addToShelf: HTTP {status}, keys {sorted(response)}, succ {response.get('succ')}, "
          f"errCode {response.get('errCode', 'none')}")
    status, count, present = on_shelf(api_key, args.book_id)
    print(f"shelf after: HTTP {status}, {count} books, test book on shelf: {present}")
    print("PASS" if present else "FAIL: the book did not appear on the shelf")


if __name__ == "__main__":
    main()
