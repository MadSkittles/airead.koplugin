#!/usr/bin/env python3
"""
Which fields of a thought tell its visibility and rich content? (read-only)

Before editing a synced 想法 the plugin reads the cloud copy (GET /web/review/single) so an
edit made on the phone, a visibility change made there, or pictures are not overwritten. This
prints the shape of that answer's `review` object for one thought: field names with value
types, plus the values of the visibility flags (isPrivate, friendship, notVisibleToFriends,
type) and whether pictures or HTML content are present. Never prints any text.

The thought: the user's own on an unprotected shelf book (official /review/list/mine), else a
public one (official /review/list). The web login is never renewed here; an expired session is
reported. Books in AIREAD_PROTECTED_BOOK_IDS are skipped.

Usage:
    python3 scripts/verify_review_edit_fields.py --settings ~/koreader-dev/profile/settings/airead.lua
"""

import argparse
import json
import os
import re
import sys
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from verify_my_notes import api_key, gateway, shape  # noqa: E402

FLAGS = ("isPrivate", "friendship", "notVisibleToFriends", "type", "star", "isLike")


def settings_cookie(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    cookies = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))) if block else {}
    if not cookies:
        raise SystemExit("no web login cookies in the settings file")
    return "; ".join(f"{k}={v}" for k, v in cookies.items())


def review_single(cookie, review_id):
    query = urllib.parse.urlencode({"reviewId": review_id, "commentsCount": 0, "commentsDirection": 0,
                                    "likesCount": 0, "synckey": 0})
    req = urllib.request.Request("https://weread.qq.com/web/review/single?" + query, headers={
        "Cookie": cookie, "Referer": "https://weread.qq.com/", "Accept": "application/json, text/plain, */*",
        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
                      "(KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36"})
    with urllib.request.urlopen(req, timeout=20) as response:
        return json.loads(response.read().decode("utf-8", "replace"))


def find_review(key, protected):
    shelf = gateway(key, "/shelf/sync")
    ids = [str(b.get("bookId")) for b in shelf.get("books", [])
           if str(b.get("bookId", "")).isdigit() and str(b.get("bookId")) not in protected][:12]
    for book_id in ids:
        mine = gateway(key, "/review/list/mine", bookid=book_id, count=5)
        for item in mine.get("reviews", []) or []:
            review = item.get("review") or item
            if review.get("reviewId"):
                return "own", review["reviewId"]
    for book_id in ids:
        public = gateway(key, "/review/list", bookId=book_id, count=5)
        for item in public.get("reviews", []) or []:
            review = item.get("review") or item
            if review.get("reviewId"):
                return "public", review["reviewId"]
    return None, None


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--settings", required=True)
    args = parser.parse_args()
    protected = {i.strip() for i in os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").split(",") if i.strip()}
    key, cookie = api_key(args.settings), settings_cookie(args.settings)
    kind, review_id = find_review(key, protected)
    if not review_id:
        raise SystemExit("no thought found on unprotected shelf books")
    data = review_single(cookie, review_id)
    if data.get("errCode") or data.get("errcode"):
        raise SystemExit(f"review/single: errCode {data.get('errCode') or data.get('errcode')} "
                         "(the web session may have expired; open the plugin to renew it)")
    review = data.get("review") or {}
    print(f"thought: {kind}")
    print("top-level keys:", sorted(data))
    print("review:", json.dumps(shape(review), ensure_ascii=False))
    print("flags:", {name: review.get(name) for name in FLAGS if name in review})
    print("pictures:", type(review.get("pictures")).__name__, len(review.get("pictures") or []),
          "| htmlContent:", "present" if data.get("htmlContent") or review.get("htmlContent") else "absent")


if __name__ == "__main__":
    main()
