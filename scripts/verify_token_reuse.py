#!/usr/bin/env python3
"""
Can one login serve both channels? Read-only checks with the credentials the plugin saved.

The plugin keeps two logins: the web QR login (weread.qq.com cookies wr_vid / wr_skey, and the
Skills API key) and the 墨水屏客户端授权 (i.weread.qq.com, vid + accessToken headers; see
verify_eink_protocol.py). 觅阅 6.6.6 keeps only the e-ink login. This checks whether either token
is accepted on the other channel, which would let one scan cover both:

  1. web cookies on the web (control):      GET weread.qq.com/web/book/getProgress
  2. e-ink token on the e-ink host (control): GET i.weread.qq.com/config, /book/getProgress
  3. e-ink token as the web cookie: the same web read with wr_vid / wr_skey set to the e-ink
     vid / accessToken (alone, and in place of wr_skey among the other saved cookies)
  4. web token as the e-ink token: the same e-ink reads with vid / accessToken set to the web
     wr_vid / wr_skey
  5. only when 3 is accepted: the Skills API key read with the e-ink token as the web cookie
     (GET /api/skills/apikeyGet?only_show=1 shows a key without creating one)
  6. only when 3 is accepted: chapter content through the web reader (reader page, chapterInfos,
     e_0..e_3 decoded as fetch_weread_epub.py does) with the e-ink token as the web cookie, and
     with the web login as the control; the decoded chapters are compared by digest
  7. only with --report-read: one reading-time report (POST /web/book/read, 30 s) with the
     e-ink token as the web cookie, at the position the cloud already has (the book stays where
     it is). This one writes: 30 s of reading time on 盗官记.
Last, the e-ink host again: the e-ink token still works there after its use on the web.

Reads only, except 7. Nothing is renewed or created. The book read is 盗官记 (3300149618).
Prints HTTP status, error codes, sizes and whether fields are there; never tokens, cookies, keys
or book text.

Results (2026-12-07, one account, both logins fresh, run four times within half an hour):
  1, 2 accepted; 3 accepted (alone and in the full jar); 4 refused (-2012 登录超时); 5 accepted,
  an API key in the answer; 6 the reader state (psvts, token, cloud position) and both chapters
  of the book (703 and 91812 characters of XHTML) decoded the same with either cookie; 7 accepted
  (succ 1); the e-ink token still worked on the e-ink host after, and both logins in every later run.

Usage:
    python3 scripts/verify_token_reuse.py --settings ~/koreader-dev/profile/settings/airead.lua [--report-read]
"""

import argparse
import hashlib
import http.cookiejar
import json
import os
import re
import time
import urllib.error
import urllib.request

from fetch_weread_epub import (WeReadClient, fetch_chapter, make_read_params, normalize_chapter_infos,
                               read_reader_state, reader_url_for)
from verify_eink_protocol import BASE, probe, settings_credentials

BOOK_ID = "3300149618"  # 盗官记: the book cleared for experiments (never 雪中悍刀行)
WEB = "https://weread.qq.com"
WEB_HEADERS = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) "
                  "Chrome/120.0 Safari/537.36",
    "Accept": "application/json, text/plain, */*",
    "Referer": WEB + "/",
}


def web_cookies(path):
    """The web login cookies the plugin saved, as a dict (never printed)."""
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    cookies = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))) if block else {}
    if not cookies.get("wr_vid") or not cookies.get("wr_skey"):
        raise SystemExit("no web login cookies in the settings file (log in with the plugin first)")
    return cookies


def cookie_header(cookies):
    return "; ".join(f"{key}={value}" for key, value in cookies.items())


def web_get(url, cookies):
    """HTTP status, errCode, errMsg and the answer's field names of one web read."""
    headers = dict(WEB_HEADERS)
    headers["Cookie"] = cookie_header(cookies)
    req = urllib.request.Request(url, headers=headers, method="GET")
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            status, text = response.status, response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as err:
        status, text = err.code, err.read().decode("utf-8", "replace")
    try:
        value = json.loads(text)
    except ValueError:
        value = {}
    value = value if isinstance(value, dict) else {}
    return status, value.get("errCode", value.get("errcode")), value.get("errMsg", value.get("errmsg")), sorted(value)


def accepted(status, code):
    return status == 200 and code in (None, 0)


def report(label, status, code, message, fields):
    verdict = "accepted" if accepted(status, code) else "refused"
    print(f"{label}: {verdict} (HTTP {status}, errCode={code!r}, errMsg={message!r}, fields={fields[:8]})")
    return accepted(status, code)


def reader_client(cookies):
    """fetch_weread_epub.py's web client with these cookies, in memory only (nothing saved)."""
    client = WeReadClient(cookie_file=None, cookie_string=None, save_cookies=None)
    for name, value in cookies.items():
        client.cookie_jar.set_cookie(http.cookiejar.Cookie(
            version=0, name=name, value=value, port=None, port_specified=False,
            domain=".weread.qq.com", domain_specified=True, domain_initial_dot=True,
            path="/", path_specified=True, secure=False, expires=None, discard=True,
            comment=None, comment_url=None, rest={}, rfc2109=False))
    return client


def short_error(err):
    return f"{type(err).__name__}: {str(err)[:160]}"


def read_chapters(cookies):
    """The reader state and the decoded first chapter and 30th (or last) one (never printed)."""
    client = reader_client(cookies)
    url = reader_url_for(BOOK_ID)
    state = read_reader_state(client.get_text(url, referer=url))
    catalog = client.post_json(f"{WEB}/web/book/chapterInfos", {"bookIds": [BOOK_ID]}, referer=url)
    _record, chapters = normalize_chapter_infos(catalog, BOOK_ID)
    chapters = [chapter for chapter in chapters
                if int(chapter.get("wordCount") or 0) > 0 and str(chapter.get("title") or "") != "封面"]
    texts = {}
    for pick in sorted({0, min(29, len(chapters) - 1)} if chapters else ()):
        try:
            _title, content, _css, _assets = fetch_chapter(
                client, book_id=BOOK_ID, chapter=chapters[pick], sleep_seconds=0.3, content_format=["auto"])
            texts[pick] = content
        except Exception as err:  # the failure is the finding
            texts[pick] = err
    return client, state, len(chapters), texts


def chapter_check(web, alone):
    """Step 6: the same chapters with the web login and with the e-ink token as the web cookie."""
    found = {}
    for label, cookies in (("web login", web), ("e-ink token", alone)):
        try:
            _client, state, count, texts = read_chapters(cookies)
        except Exception as err:  # the failure is the finding
            print(f"   {label}: the reader refused ({short_error(err)})")
            continue
        progress = (state.progress or {}).get("book") or {}
        print(f"   {label}: reader state psvts {bool(state.psvts)}, token {bool(state.token)}, "
              f"cloud position {bool(progress)}; {count} readable chapters")
        found[label] = {}
        for pick, text in texts.items():
            if isinstance(text, Exception):
                print(f"     chapter {pick + 1}: failed ({short_error(text)})")
                continue
            digest = hashlib.sha256(text.encode("utf-8")).hexdigest()
            found[label][pick] = digest
            print(f"     chapter {pick + 1}: {len(text)} characters, {text.count('<p')} paragraphs, "
                  f"sha256 {digest[:12]}")
    web_texts, eink_texts = found.get("web login", {}), found.get("e-ink token", {})
    same = bool(web_texts) and web_texts == eink_texts
    print(f"   the same chapters with both: {same}")
    return same


def report_read(alone):
    """Step 7 (writes): 30 s of reading time at the position the cloud has, with the e-ink token."""
    client = reader_client(alone)
    url = reader_url_for(BOOK_ID)
    state = read_reader_state(client.get_text(url, referer=url))
    book = (state.progress or {}).get("book") or {}
    if not book.get("chapterUid"):
        print("   no cloud position for the book in the reader state: not reported (it would move the book)")
        return False
    payload = make_read_params(
        book_id=BOOK_ID, chapter_uid=book.get("chapterUid"), chapter_idx=int(book.get("chapterIdx") or 0),
        chapter_offset=int(book.get("chapterOffset") or 0), progress=book.get("progress") or 0,
        summary=book.get("summary") or "", psvts=state.psvts, pclts=state.pclts, token=state.token,
        elapsed_seconds=30)
    try:
        answer = client.post_json(f"{WEB}/web/book/read", payload, referer=url)
    except Exception as err:  # the failure is the finding
        print(f"   /web/book/read refused ({short_error(err)})")
        return False
    answer = answer if isinstance(answer, dict) else {}
    ok = bool(answer.get("succ")) and answer.get("errCode", answer.get("errcode")) in (None, 0)
    print(f"   /web/book/read: {'accepted' if ok else 'refused'} (succ={answer.get('succ')!r}, "
          f"errCode={answer.get('errCode', answer.get('errcode'))!r}, fields={sorted(answer)[:8]})")
    return ok


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--settings", required=True, help="the plugin's settings/airead.lua")
    parser.add_argument("--report-read", action="store_true",
                        help="also step 7: report 30 s of reading time on 盗官记 (writes)")
    args = parser.parse_args()
    web = web_cookies(args.settings)
    eink = settings_credentials(args.settings)
    print(f"same account in both logins: {str(eink['vid']) == str(web['wr_vid'])}")
    print(f"token lengths: web wr_skey {len(web['wr_skey'])}, e-ink accessToken {len(eink['accessToken'])}")
    web_progress = f"{WEB}/web/book/getProgress?bookId={BOOK_ID}&_={int(time.time() * 1000)}"
    eink_reads = [("GET /config", f"{BASE}/config?synckey=0"), ("GET /book/getProgress", f"{BASE}/book/getProgress?bookId={BOOK_ID}")]

    print("\n1. web cookies on the web (control)")
    web_ok = report("   web getProgress", *web_get(web_progress, web))

    print("\n2. e-ink token on the e-ink host (control)")
    eink_ok = all([report(f"   e-ink {label}", *probe(url, credentials=eink)) for label, url in eink_reads])

    print("\n3. e-ink token as the web cookie")
    alone = {"wr_vid": str(eink["vid"]), "wr_skey": eink["accessToken"]}
    cross_web = report("   web getProgress, wr_vid + wr_skey only", *web_get(web_progress, alone))
    mixed = dict(web)
    mixed["wr_vid"], mixed["wr_skey"] = str(eink["vid"]), eink["accessToken"]
    cross_web = report("   web getProgress, in place of wr_skey", *web_get(web_progress, mixed)) or cross_web

    print("\n4. web token as the e-ink token")
    as_eink = {"vid": web["wr_vid"], "accessToken": web["wr_skey"], "deviceId": eink.get("deviceId", "")}
    cross_eink = all([report(f"   e-ink {label}", *probe(url, credentials=as_eink)) for label, url in eink_reads])

    chapters_ok = reported = None
    if cross_web:
        print("\n5. the Skills API key with the e-ink token as the web cookie (show only)")
        status, code, message, fields = web_get(f"{WEB}/api/skills/apikeyGet?only_show=1", alone)
        report("   apikeyGet only_show", status, code, message, fields)
        print(f"   an API key in the answer: {'apikey' in fields}")

        print("\n6. chapter content through the web reader (the first chapter, and the 30th or last)")
        chapters_ok = chapter_check(web, alone)

        if args.report_read:
            print("\n7. a reading-time report with the e-ink token as the web cookie (writes 30 s)")
            reported = report_read(alone)

    print("\nlast: the e-ink token on the e-ink host after its use on the web")
    still_ok = all([report(f"   e-ink {label}", *probe(url, credentials=eink)) for label, url in eink_reads])

    print("\nsummary:")
    print(f"  controls: web login works {web_ok}, e-ink authorization works {eink_ok}")
    print(f"  e-ink token accepted by the web: {cross_web}; web token accepted by the e-ink host: {cross_eink}")
    print(f"  chapters the same with the e-ink token: {chapters_ok}; reading-time report: {reported}; "
          f"e-ink token still works on the e-ink host: {still_ok}")
    if not (web_ok and eink_ok):
        print("  (a control failed: a refusal across channels then says less; log in again and repeat)")


if __name__ == "__main__":
    main()
