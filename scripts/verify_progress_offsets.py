#!/usr/bin/env python3
"""Check what the in-chapter offset of WeRead reading progress counts (read-only).

The plugin maps KOReader positions to WeRead's chapterOffset (``co``). This script
pulls the saved progress of one book, downloads that chapter's source (e_0 + e_1 + e_3,
as the plugin does) and tests several readings of ``co`` against the progress summary
(the text WeRead stores for the position):

* utf16-xhtml  UTF-16 code units into the whole decoded chapter XHTML (BOM removed)
* chars-xhtml  Unicode code points into the same XHTML
* chars-text   code points into the visible text (tags removed)
* text-nows    code points into the visible text without whitespace

Only GET-style reads are made (progress, reader page, chapter content); nothing is
written to the account. Credentials come from KOReader's settings/airead.lua and are
never printed. Protected books are refused.

usage: verify_progress_offsets.py --settings <settings/airead.lua> --book-id <id>
"""

from __future__ import annotations

import argparse
import os
import html
import json
import re
import sys
import unicodedata
from pathlib import Path
from typing import Any, Optional

from fetch_weread_epub import (
    WeReadClient,
    decode_content_shards,
    make_content_params,
    read_reader_state,
    reader_url_for,
)
from verify_progress_sync import (
    ValidationError,
    cookie_progress,
    find_progress_node,
    gateway_progress,
    load_settings,
)

# Books the tests must never touch: comma-separated ids in AIREAD_PROTECTED_BOOK_IDS.
PROTECTED_BOOK_IDS = set(filter(None, os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").replace(" ", "").split(",")))
SNIPPET = 24


def utf16_prefix_to_index(text: str, units: int) -> Optional[int]:
    """Index into ``text`` after ``units`` UTF-16 code units (None when it splits a pair or overflows)."""
    count = 0
    for index, char in enumerate(text):
        if count == units:
            return index
        count += 2 if ord(char) > 0xFFFF else 1
        if count > units:
            return None
    return len(text) if count == units else None


def visible_after(source: str, index: int, length: int = SNIPPET) -> tuple[str, bool]:
    """Visible text from ``index`` on (tags dropped, entities decoded) and whether ``index`` was inside a tag."""
    in_tag = source.rfind("<", 0, index) > source.rfind(">", 0, index)
    rest = source[index:]
    if in_tag:
        close = rest.find(">")
        rest = rest[close + 1:] if close >= 0 else ""
    text = html.unescape(re.sub(r"<[^>]*>", "", rest))
    text = re.sub(r"\s+", "", text)
    return text[:length], in_tag


def visible_text(source: str) -> str:
    body = re.sub(r"<(script|style)\b.*?</\1>", "", source, flags=re.I | re.S)
    return html.unescape(re.sub(r"<[^>]*>", "", body))


def normalize(text: str) -> str:
    text = unicodedata.normalize("NFKC", text or "")
    return re.sub("[\\s\u200b\u00ad\ufeff]+", "", text)


def summary_matches(summary: str, candidate: str) -> bool:
    a, b = normalize(summary), normalize(candidate)
    if len(a) < 4 or len(b) < 4:
        return False
    probe = a[: min(len(a), 8)]
    return b.startswith(probe) or probe in b[:12]


def fetch_chapter_source(client: WeReadClient, book_id: str, chapter_uid: Any) -> str:
    referer = reader_url_for(book_id, chapter_uid)
    state = None
    for attempt in range(2):
        reader_html = client.get_text(referer, referer=referer)
        try:
            state = read_reader_state(reader_html)
        except (ValueError, json.JSONDecodeError):
            state = None
        if state and state.psvts:
            break
        if attempt == 0 and not client.renew():
            break
    if not state or not state.psvts:
        raise ValidationError("Could not load the Web Reader session for the chapter")

    def post(endpoint: str) -> str:
        params = make_content_params(book_id, chapter_uid, state.psvts, style=False, sc=1)
        result = client.request("https://weread.qq.com" + endpoint, method="POST", data=params,
                                referer=referer).decode("utf-8", "replace")
        if result == "{}":
            raise ValidationError(f"{endpoint} returned an empty object")
        return result

    e0 = post("/web/book/chapter/e_0")
    if e0.startswith("{") and '"bookId"' in e0:
        raise ValidationError("This book is a TXT book; the check covers EPUB chapters only")
    source = decode_content_shards(e0, post("/web/book/chapter/e_1"), post("/web/book/chapter/e_3"))
    return source[1:] if source.startswith("\ufeff") else source


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--settings", type=Path, required=True)
    parser.add_argument("--book-id", required=True)
    parser.add_argument("--save-source", type=Path,
                        help="also write the decoded chapter XHTML here (for cross-checking the Lua code)")
    args = parser.parse_args()
    book_id = str(args.book_id)
    if book_id in PROTECTED_BOOK_IDS:
        print("refused: protected book", file=sys.stderr)
        return 2

    settings = load_settings(args.settings)
    client = WeReadClient(cookie_file=None, save_cookies=None,
                          cookie_string="; ".join(f"{k}={v}" for k, v in settings["cookies"].items()))

    web = cookie_progress(client, book_id)
    if isinstance(web, dict) and web.get("errCode") is not None and client.renew():
        web = cookie_progress(client, book_id)  # session expired (-2012): renew once and retry
    if isinstance(web, dict) and web.get("errCode") is not None:
        raise ValidationError(f"Web progress failed: errCode={web.get('errCode')} errMsg={web.get('errMsg')!r}")
    node = web.get("book") if isinstance(web, dict) and isinstance(web.get("book"), dict) else web
    if not isinstance(node, dict) or node.get("chapterUid") is None:
        raise ValidationError(f"No Web progress for book {book_id}: {sorted(web) if isinstance(web, dict) else web!r}")
    co = int(node.get("chapterOffset") or 0)
    summary = str(node.get("summary") or "")
    print(f"book {book_id}: chapterUid={node.get('chapterUid')} chapterIdx={node.get('chapterIdx')} "
          f"chapterOffset={co} progress={node.get('progress')} updateTime={node.get('updateTime')}")
    print(f"summary ({len(summary)} chars): {summary[:40]!r}")
    try:
        gateway = find_progress_node(gateway_progress(settings["api_key"], book_id), book_id)
        print(f"gateway: chapterUid={gateway.get('chapterUid')} chapterOffset={gateway.get('chapterOffset')} "
              f"progress={gateway.get('progress')}")
    except Exception as exc:  # the gateway is a second opinion only
        print(f"gateway: unavailable ({type(exc).__name__})")

    source = fetch_chapter_source(client, book_id, node["chapterUid"])
    if args.save_source:
        args.save_source.write_text(source, encoding="utf-8")
        print(f"chapter source written to {args.save_source}")
    text = visible_text(source)
    text_nows = re.sub(r"\s+", "", text)
    utf16_len = sum(2 if ord(c) > 0xFFFF else 1 for c in source)
    print(f"chapter source: {len(source)} code points, {utf16_len} UTF-16 units; "
          f"visible text {len(text)} chars ({len(text_nows)} without whitespace)")

    readings: list[tuple[str, str, bool]] = []
    index = utf16_prefix_to_index(source, co)
    if index is not None:
        snippet, in_tag = visible_after(source, index)
        readings.append(("utf16-xhtml", snippet, in_tag))
    if co <= len(source):
        snippet, in_tag = visible_after(source, co)
        readings.append(("chars-xhtml", snippet, in_tag))
    if co <= len(text):
        readings.append(("chars-text", re.sub(r"\s+", "", text[co:])[:SNIPPET], False))
    if co <= len(text_nows):
        readings.append(("text-nows", text_nows[co:co + SNIPPET], False))

    matched = []
    for name, snippet, in_tag in readings:
        ok = summary_matches(summary, snippet)
        if ok:
            matched.append(name)
        flag = " (offset inside a tag)" if in_tag else ""
        print(f"  {name:12s} {'MATCH' if ok else '     '} {snippet!r}{flag}")
    if not summary or len(normalize(summary)) < 4:
        print("result: no usable summary to compare with; see the snippets above")
        return 1
    print("result: " + (", ".join(matched) if matched else "no reading matches the summary"))
    return 0 if matched else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ValidationError as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
