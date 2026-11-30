#!/usr/bin/env python3
"""
Shapes of the reader's own notes on the official gateway (read-only), for showing notes made in
the WeRead app on the 笔记 page: /user/notebooks (books with notes), /book/bookmarklist (the
book's underlines) and /review/list/mine (the book's thoughts).

Prints field names, counts and value types only (no note text, no titles). Books whose ids are
in AIREAD_PROTECTED_BOOK_IDS (comma separated) are skipped.

Usage:
    python3 scripts/verify_my_notes.py --settings ~/koreader-dev/profile/settings/airead.lua [--book-id ID]
"""

import argparse
import json
import os
import re
import urllib.request

GATEWAY = "https://i.weread.qq.com/api/agent/gateway"
SKILL_VERSION = "1.0.6"


def api_key(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    match = re.search(r'\["api_key"\]\s*=\s*"([^"]*)"', text)
    if not match or not match.group(1):
        raise SystemExit("no api_key in the settings file")
    return match.group(1)


def gateway(key, api, **params):
    body = json.dumps(dict(api_name=api, skill_version=SKILL_VERSION, **params)).encode()
    req = urllib.request.Request(GATEWAY, data=body, method="POST", headers={
        "Content-Type": "application/json", "Authorization": "Bearer " + key})
    with urllib.request.urlopen(req, timeout=20) as response:
        return json.loads(response.read().decode("utf-8", "replace"))


def shape(value, depth=0):
    """Field names and value types, lists as their first item and length."""
    if isinstance(value, dict):
        if depth > 4:
            return "{…}"
        return {k: shape(v, depth + 1) for k, v in value.items()}
    if isinstance(value, list):
        return [shape(value[0], depth + 1), f"… {len(value)} items"] if value else []
    if isinstance(value, str):
        # Ranges and ids are formats worth seeing; other text is not printed.
        if re.fullmatch(r"\d+-\d+", value):
            return "range 'a-b'"
        return f"str({len(value)})"
    return type(value).__name__


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--settings", required=True)
    parser.add_argument("--book-id", help="a book with notes (default: the first one with both kinds)")
    args = parser.parse_args()
    key = api_key(args.settings)
    protected = {i.strip() for i in os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").split(",") if i.strip()}

    notebooks = gateway(key, "/user/notebooks", count=20)
    books = notebooks.get("books") or []
    print("notebooks:", json.dumps(shape({k: v for k, v in notebooks.items() if k != "books"}), ensure_ascii=False))
    print("notebooks.books[0]:", json.dumps(shape(books[0]) if books else None, ensure_ascii=False))
    def first_with(field):
        if args.book_id:
            return args.book_id
        for item in books:
            if str(item.get("bookId")) not in protected and (item.get(field) or 0) > 0:
                return str(item.get("bookId"))
        return None

    marks_book, reviews_book = first_with("noteCount"), first_with("reviewCount")
    if marks_book and marks_book not in protected:
        marks = gateway(key, "/book/bookmarklist", bookId=marks_book)
        print("bookmarklist:", json.dumps(shape(marks), ensure_ascii=False))
    else:
        print("bookmarklist: no unprotected book with underlines")
    if reviews_book and reviews_book not in protected:
        reviews = gateway(key, "/review/list/mine", bookid=reviews_book, count=20)
        print("review/list/mine:", json.dumps(shape(reviews), ensure_ascii=False))
    else:
        print("review/list/mine: no unprotected book with thoughts")


if __name__ == "__main__":
    main()
