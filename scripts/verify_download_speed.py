#!/usr/bin/env python3
"""
Can a book download send fewer requests and reuse connections? (read-only, a few chapters)

Round A does what the plugin used to do for each chapter: GET the chapter's reader page (for a
fresh psvts), then POST e_0 / e_1 / e_3, each on a new HTTPS connection. Round B reads one
reader page (one psvts) and then only the three content parts of each chapter, all over one
kept-alive connection to weread.qq.com, checking every chapter still decodes (MD5 checked) and
how old the psvts was. Prints timings, decode results and the server's Connection header; no
book text and no credentials. --age-test SECONDS instead uses one psvts again after that long
(and, if refused, shows what each content part answered; shape only).

Results (2026-12-01, a 36-chapter book): A 1.69 s per chapter over 24 connections; B 0.71 s per
chapter over one connection, all six chapters decoded with one psvts. A psvts still worked
after 241 s; after 301-310 s every content part answered "{}".

The login is never renewed here (that could rotate the plugin's cookies): an expired web session
is reported and the script stops. Books in AIREAD_PROTECTED_BOOK_IDS are refused; "shelf" picks
the first unprotected shelf book with enough chapters without printing its id.

Usage:
    python3 scripts/verify_download_speed.py --settings ~/koreader-dev/profile/settings/airead.lua \
        --book-id <id or "shelf"> [--chapters 6] [--skip 0] [--pause 0.5] [--age-test SECONDS]
"""

import argparse
import http.client
import json
import os
import re
import sys
import time
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fetch_weread_epub import (USER_AGENT, decode_content_shards, make_content_params,  # noqa: E402
                               normalize_chapter_infos, read_reader_state, reader_url_for)

HOST = "weread.qq.com"


def settings_cookie(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    cookies = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))) if block else {}
    if not cookies:
        raise SystemExit("no web login cookies in the settings file")
    return "; ".join(f"{k}={v}" for k, v in cookies.items())


def shelf_book_ids(path):
    """Book ids of the shelf (official gateway /shelf/sync, with the API key)."""
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    match = re.search(r'\["api_key"\]\s*=\s*"([^"]*)"', text)
    if not match:
        raise SystemExit("no api_key in the settings file")
    body = json.dumps({"api_name": "/shelf/sync", "skill_version": "1.0.6"}).encode()
    conn = http.client.HTTPSConnection("i.weread.qq.com", timeout=20)
    conn.request("POST", "/api/agent/gateway", body=body, headers={
        "Content-Type": "application/json", "Authorization": "Bearer " + match.group(1)})
    data = json.loads(conn.getresponse().read())
    return [str(b.get("bookId")) for b in data.get("books", [])]


class Session:
    """HTTPS to weread.qq.com, either one connection per request or one kept alive."""

    def __init__(self, cookie, keep_alive):
        self.cookie, self.keep_alive = cookie, keep_alive
        self.conn, self.connects, self.connection_header = None, 0, None

    def request(self, method, path, body=None, referer="https://weread.qq.com/", accept=None):
        if self.conn is None or not self.keep_alive:
            if self.conn is not None:
                self.conn.close()
            self.conn = http.client.HTTPSConnection(HOST, timeout=30)
            self.connects += 1
        headers = {"User-Agent": USER_AGENT, "Cookie": self.cookie, "Origin": "https://weread.qq.com",
                   "Referer": referer, "Accept": accept or "application/json, text/plain, */*",
                   "Connection": "keep-alive" if self.keep_alive else "close"}
        data = None
        if body is not None:
            data = json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode()
            headers["Content-Type"] = "application/json;charset=UTF-8"
        try:
            self.conn.request(method, path, body=data, headers=headers)
            response = self.conn.getresponse()
        except (http.client.HTTPException, OSError):
            # The server closed a kept-alive connection: one new connection, once.
            self.conn.close()
            self.conn = http.client.HTTPSConnection(HOST, timeout=30)
            self.connects += 1
            self.conn.request(method, path, body=data, headers=headers)
            response = self.conn.getresponse()
        payload = response.read()
        self.connection_header = response.getheader("Connection")
        if response.getheader("Connection", "").lower() == "close" and self.keep_alive:
            self.conn.close()
            self.conn = None
        return response.status, payload.decode("utf-8", "replace")


def psvts_for(session, book_id, chapter_uid):
    url = reader_url_for(book_id, chapter_uid)
    status, html = session.request("GET", urllib.parse.urlsplit(url).path, referer=url,
                                   accept="text/html,application/xhtml+xml,*/*;q=0.8")
    psvts = read_reader_state(html).psvts if status == 200 else None
    if not psvts:
        raise SystemExit(f"no psvts (HTTP {status}): the web session may have expired; open the plugin to renew it")
    return psvts


def chapter_parts(session, book_id, chapter_uid, psvts):
    referer = reader_url_for(book_id, chapter_uid)
    parts = []
    for name in ("e_0", "e_1", "e_3"):
        status, text = session.request("POST", f"/web/book/chapter/{name}",
                                       make_content_params(book_id, chapter_uid, psvts), referer=referer)
        if status != 200 or text == "{}":
            return None, f"{name}: HTTP {status}, {len(text)} bytes"
        parts.append(text)
    try:
        content = decode_content_shards(*parts)
    except Exception as exc:  # decoding failed: the psvts was refused or the shards are wrong
        return None, f"decode failed: {type(exc).__name__}"
    return len(content), None


def run(label, session, book_id, chapters, pause, reuse_psvts):
    print(f"{label}:")
    started = time.time()
    psvts, psvts_at = None, None
    ok = 0
    for chapter in chapters:
        uid = chapter["chapterUid"]
        t0 = time.time()
        if not reuse_psvts or psvts is None:
            psvts, psvts_at = psvts_for(session, book_id, uid), time.time()
        size, error = chapter_parts(session, book_id, uid, psvts)
        ok += 1 if size else 0
        print(f"  chapter idx {chapter.get('chapterIdx')}: {time.time() - t0:5.2f} s, "
              f"psvts age {time.time() - psvts_at:5.1f} s, "
              + (f"decoded {size} chars" if size else f"FAILED ({error})"))
        time.sleep(pause)
    total = time.time() - started - pause * len(chapters)
    print(f"  {ok}/{len(chapters)} chapters decoded, {total:.1f} s of requests "
          f"({total / len(chapters):.2f} s per chapter), {session.connects} connections, "
          f"last Connection header: {session.connection_header!r}")


def age_test(cookie, book_id, chapters, seconds):
    """Does a psvts still work after `seconds`? One chapter at once, the next one after the wait."""
    session = Session(cookie, keep_alive=False)
    psvts, taken = psvts_for(session, book_id, chapters[0]["chapterUid"]), time.time()
    size, error = chapter_parts(session, book_id, chapters[0]["chapterUid"], psvts)
    print(f"age test: at once: " + (f"decoded {size} chars" if size else f"FAILED ({error})"))
    time.sleep(max(0, seconds - (time.time() - taken)))
    later = Session(cookie, keep_alive=False)
    size, error = chapter_parts(later, book_id, chapters[1]["chapterUid"], psvts)
    print(f"age test: psvts {time.time() - taken:.0f} s old: "
          + (f"decoded {size} chars" if size else f"FAILED ({error})"))
    if not size:
        # What each part looks like with a stale psvts (shape only, never the text).
        referer = reader_url_for(book_id, chapters[1]["chapterUid"])
        for name in ("e_0", "e_1", "e_3"):
            status, text = later.request("POST", f"/web/book/chapter/{name}",
                                         make_content_params(book_id, chapters[1]["chapterUid"], psvts),
                                         referer=referer)
            if text.startswith("{"):
                try:
                    shape = f"JSON keys {sorted(json.loads(text))}"
                except ValueError:
                    shape = "starts with { but is not JSON"
            elif re.match(r"^[0-9A-Fa-f]{32}", text):
                shape = "starts with a 32-hex checksum"
            else:
                shape = "other text"
            print(f"  stale {name}: HTTP {status}, {len(text)} bytes, {shape}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--settings", required=True)
    parser.add_argument("--book-id", required=True)
    parser.add_argument("--chapters", type=int, default=6)
    parser.add_argument("--skip", type=int, default=0, help="chapters to skip before the ones tried")
    parser.add_argument("--pause", type=float, default=0.5, help="seconds between chapters")
    parser.add_argument("--age-test", type=int, default=0,
                        help="instead: use one psvts again after this many seconds")
    args = parser.parse_args()
    protected = {i.strip() for i in os.environ.get("AIREAD_PROTECTED_BOOK_IDS", "").split(",") if i.strip()}
    if args.book_id in protected:
        raise SystemExit("refused: a protected book")
    cookie = settings_cookie(args.settings)

    def usable(chapters):
        return [c for c in chapters if int(c.get("wordCount") or 0) > 0 and str(c.get("title") or "") != "封面"]

    catalog_session = Session(cookie, keep_alive=False)
    book_id = args.book_id
    if book_id == "shelf":
        # The first shelf book with enough chapters: one catalog request per book, at most 10.
        ids = [i for i in shelf_book_ids(args.settings) if i not in protected and i.isdigit()][:10]
        book_id, counts = None, []
        for candidate in ids:
            status, text = catalog_session.request("POST", "/web/book/chapterInfos", {"bookIds": [candidate]})
            payload = json.loads(text) if status == 200 else {}
            if isinstance(payload, dict) and payload.get("errCode"):
                raise SystemExit(f"catalog: errCode {payload.get('errCode')} {payload.get('errMsg')!r}")
            try:
                _record, found = normalize_chapter_infos(payload, candidate)
            except ValueError:
                continue
            counts.append(len(usable(found)))
            if counts[-1] >= args.skip + 2 * args.chapters:
                book_id = candidate
                break
            time.sleep(0.5)
        if not book_id:
            raise SystemExit(f"no shelf book with enough chapters (chapter counts {counts})")
        print(f"book: shelf book #{len(counts)} (id not printed)")
    status, text = catalog_session.request("POST", "/web/book/chapterInfos", {"bookIds": [book_id]})
    if status != 200:
        raise SystemExit(f"catalog: HTTP {status}")
    _record, chapters = normalize_chapter_infos(json.loads(text), book_id)
    chapters = usable(chapters)
    print(f"catalog: {len(chapters)} chapters with text")
    chapters = chapters[args.skip:args.skip + 2 * args.chapters]
    args.book_id = book_id
    if len(chapters) < 2:
        raise SystemExit("not enough chapters")
    if args.age_test:
        age_test(cookie, book_id, chapters[:2], args.age_test)
        return
    half = len(chapters) // 2
    run("A: reader page per chapter, a new connection per request", Session(cookie, keep_alive=False),
        args.book_id, chapters[:half], args.pause, reuse_psvts=False)
    run("B: one psvts, one kept-alive connection", Session(cookie, keep_alive=True),
        args.book_id, chapters[half:], args.pause, reuse_psvts=True)


if __name__ == "__main__":
    main()
