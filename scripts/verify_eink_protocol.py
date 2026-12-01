#!/usr/bin/env python3
"""
Check the WeRead e-ink app protocol the plugin uses for 墨水屏客户端授权 and 每周阅读奖励.

The protocol is the WeRead e-ink app's (host i.weread.qq.com, app version 2.1.2). The login,
headers and the reward request follow two open-source references:
  - 觅阅 MiuRead (AGPL-3.0): miuread.koplugin/miuread/shelf_client.lua, weekly_rewards.lua
  - weread-omni (MIT): src/auth/qrlogin.ts, docs/endpoints.md

Login (one scan with WeChat, the same account as the web login):
  1. GET  i.weread.qq.com/wxticket?nonceStr=weread                 -> {signature, timeStamp}
  2. GET  open.weixin.qq.com/connect/sdk/qrconnect?appid=...       -> {errcode: 0, uuid}
     QR code: https://open.weixin.qq.com/connect/confirm?uuid=<uuid>
  3. GET  long.open.weixin.qq.com/connect/l/qrconnect?f=json&uuid= -> wx_errcode 408/404 waiting,
     405 confirmed with wx_code, 402 expired
  4. POST i.weread.qq.com/login {code, deviceId, signature=sha256(ts+deviceId+random), ...}
     -> {vid, accessToken, refreshToken}; later requests send the vid and accessToken headers.

Subcommands:
  ticket   steps 1-3 without scanning (no account involved): the QR is created and one poll
           answers "waiting". Prints only whether each step worked.
  rewards  with the credentials the plugin saved after the scan (settings key "eink"), reads
           this week's rewards: POST /weekly/exchange {isExchangeAward: 0} (a read; 1 would
           claim, which this script never sends), plus the coin balance.
  articles the 微信文章 lists: GET /config (mpBookGranted), GET /mp/list for 文章收藏 (listType 0)
           and 微信浮窗文章 (1); field names and sizes only.
  article-variants  where the 文章收藏 are when the list comes back empty: the flags of /config,
           /mp/list for listType 0-4 with showWx 1 and 0, and the e-ink shelf's mp/mpEx entries.
           On 2026-12-01 any count gave an empty list; without one the whole 文章收藏 came at once
           (no idx, oldest saved first) for every listType.
  mp-feed  the followed accounts' feed (GET /mp/list listType 2, paged with maxIdx): how many
           recent articles of one account it holds, for when /mp/chapters asks for verification.
  auth-check  how the authorization states are answered: the saved credentials on GET /config,
           an unknown access token (expired), and a renewal with an unknown refresh token on a new
           device id (revoked); the saved credentials are never renewed.
  mp-account  one public account's articles (GET /mp/chapters) and how the first one opens:
           GET /review/single -> mpInfo.doc_url -> the mp.weixin.qq.com page (#js_content), and
           the web /web/mp/content with and without the login cookie.

Nothing is claimed or changed. Tokens, codes and the QR id are never printed.

Usage:
    python3 scripts/verify_eink_protocol.py ticket
    python3 scripts/verify_eink_protocol.py rewards --settings ~/koreader-dev/profile/settings/airead.lua
    python3 scripts/verify_eink_protocol.py articles --settings ~/koreader-dev/profile/settings/airead.lua
    python3 scripts/verify_eink_protocol.py mp-account --settings ... --book-id MP_WXS_<account-id>
    python3 scripts/verify_eink_protocol.py mp-feed --settings ... --book-id MP_WXS_<account-id> --pages 5
"""

import argparse
import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://i.weread.qq.com"
APP_ID = "wxab9b71ad2b90ff34"
PLATFORM = "weread_wx-2001-iap-2001-iphone"
HEADERS = {
    "baseapi": "30", "appver": "2.1.2.10245900", "basever": "2.1.2.10245900", "osver": "11",
    "channelId": "900",
    "User-Agent": "WeRead/2.1.2 WRBrand/Onyx wr_eink Dalvik/2.1.0 (Linux; U; Android 11; BOOX Build/onyx)",
}


def request(url, body=None, credentials=None, timeout=20):
    headers = dict(HEADERS)
    if credentials:
        headers["vid"] = str(credentials["vid"])
        headers["accessToken"] = credentials["accessToken"]
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json; charset=UTF-8"
        data = json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, headers=headers, method="POST" if data else "GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            text = response.read().decode("utf-8", "replace")
            return response.status, json.loads(text) if text.strip().startswith("{") else {"raw": text[:200]}
    except urllib.error.HTTPError as err:
        return err.code, {"raw_length": len(err.read())}


def shape(value, depth=0):
    if isinstance(value, dict):
        if depth > 3:
            return "{…}"
        return {k: ("<hidden>" if k.lower() in {"accesstoken", "refreshtoken", "signature", "code", "uuid"}
                    else shape(v, depth + 1)) for k, v in value.items()}
    if isinstance(value, list):
        return [shape(value[0], depth + 1), f"… {len(value)} items"] if value else []
    return value


def ticket():
    status, data = request(f"{BASE}/wxticket?nonceStr=weread")
    ok = status == 200 and bool(data.get("signature")) and bool(data.get("timeStamp"))
    print(f"wxticket: HTTP {status}, signature and timeStamp present: {ok}, fields: {sorted(data)}")
    if not ok:
        return
    query = urllib.parse.urlencode({
        "appid": APP_ID, "noncestr": "weread", "timestamp": data["timeStamp"],
        "scope": "snsapi_userinfo,snsapi_timeline,snsapi_friend", "signature": data["signature"],
    })
    status, connect = request(f"https://open.weixin.qq.com/connect/sdk/qrconnect?{query}")
    uuid = connect.get("uuid")
    print(f"qrconnect: HTTP {status}, errcode={connect.get('errcode')}, uuid present: {bool(uuid)},"
          f" fields: {sorted(connect)}")
    if not uuid:
        return
    status, poll = request(f"https://long.open.weixin.qq.com/connect/l/qrconnect?f=json&uuid={uuid}", timeout=40)
    print(f"long poll: HTTP {status}, wx_errcode={poll.get('wx_errcode')} (408/404 = waiting for the scan)")


def settings_credentials(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["eink"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    if not block:
        raise SystemExit("no e-ink credentials in the settings file (authorize in the plugin first)")
    values = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1)))
    for key in ("vid", "accessToken", "deviceId"):
        if not values.get(key):
            raise SystemExit(f"e-ink credentials incomplete: {key} missing")
    return values


def rewards(path):
    credentials = settings_credentials(path)
    body = {"awardLevelId": 0, "awardChoiceType": 0, "isExchangeAward": 0, "pf": PLATFORM}
    status, data = request(f"{BASE}/weekly/exchange", body, credentials)
    print(f"weekly/exchange (read): HTTP {status}, fields: {sorted(data)}")
    print(f"  readingTime={data.get('readingTime')} readingDay={data.get('readingDay')}")
    for key in ("readtimeAwards", "readdayAwards", "readgoalAwards"):
        for row in data.get(key) or []:
            choices = [(c.get("choiceType"), c.get("awardNum"), c.get("canChoice")) for c in row.get("awardChoices") or []]
            print(f"  {key}: id={row.get('awardLevelId')} status={row.get('awardStatus')}"
                  f" chosen={row.get('awardChooseType')} {row.get('awardLevelDesc')!r}"
                  f" / {row.get('awardChoicesDesc')!r} / {row.get('awardStatusDesc')!r} choices={choices}")
    other = {k: v for k, v in data.items() if k not in {"readtimeAwards", "readdayAwards", "readgoalAwards"}}
    print(f"  other fields: {json.dumps(shape(other), ensure_ascii=False)[:800]}")
    for key in ("rewardRules", "rewardNotice", "readTimeGears", "validDayMinSecond", "awardStatusOuterDesc"):
        print(f"  {key}: {json.dumps(data.get(key), ensure_ascii=False)[:1200]}")
    status, balance = request(f"{BASE}/pay/balance", {"pf": PLATFORM}, credentials)
    print(f"pay/balance: HTTP {status}, fields: {sorted(balance)}")


def articles(path):
    """文章收藏 (listType 0) and 微信浮窗文章 (listType 1), as 觅阅 reads them: GET /config for the
    mpBookGranted setting, GET /mp/list, then GET /review/single for one article's doc_url and
    the article page itself. Prints counts, field names and status codes only (no titles)."""
    credentials = settings_credentials(path)
    status, config = request(f"{BASE}/config?synckey=0", credentials=credentials)
    sets = config.get("accountsets") if isinstance(config.get("accountsets"), dict) else {}
    granted = sets.get("mpBookGranted")
    print(f"config: HTTP {status}, accountsets present: {bool(sets)}, mpBookGranted={granted!r}")
    show_wx = 1 if granted in (True, 1, "1") else 0
    first_review = None
    for kind, name in ((0, "文章收藏"), (1, "微信浮窗文章")):
        # As the plugin asks: 文章收藏 without a count (with one the service answers an empty list).
        params = {"listType": kind, "showWx": show_wx, "synckey": 0}
        if kind != 0:
            params["count"] = 50
        query = urllib.parse.urlencode(params)
        status, data = request(f"{BASE}/mp/list?{query}", credentials=credentials)
        lists = {k: len(v) for k, v in data.items() if isinstance(v, list)}
        print(f"mp/list {name}: HTTP {status}, errCode={data.get('errCode', data.get('errcode'))},"
              f" fields={sorted(data)}, list sizes={lists}")
        for value in data.values():
            if isinstance(value, list) and value and isinstance(value[0], dict):
                print(f"  item fields: {sorted(value[0])}")
                inner = value[0].get("review") if isinstance(value[0].get("review"), dict) else value[0]
                first_review = first_review or inner.get("reviewId")
                break
    # The shelf's 文章收藏 entry is the book "mpbook": its article list by bookId.
    for endpoint, params in (("/book/articles", {"bookId": "mpbook", "count": 5, "offset": 0, "synckey": 0}),
                             ("/mp/chapters", {"bookId": "mpbook", "count": 5, "offset": 0, "synckey": 0})):
        status, data = request(f"{BASE}{endpoint}?{urllib.parse.urlencode(params)}", credentials=credentials)
        lists = {k: len(v) for k, v in data.items() if isinstance(v, list)}
        print(f"{endpoint} mpbook: HTTP {status}, errCode={data.get('errCode', data.get('errcode'))},"
              f" fields={sorted(data)[:14]}, list sizes={lists}")
        for value in data.values():
            if isinstance(value, list) and value and isinstance(value[0], dict):
                print(f"  item fields: {sorted(value[0])[:16]}")
                item = value[0]
                for key in ("reviewId", "review_id"):
                    first_review = first_review or item.get(key)
                if isinstance(item.get("review"), dict):
                    first_review = first_review or item["review"].get("reviewId")
                break
    # 公众号 articles (blocked by the anti-abuse ticket on the web): GET /mp/chapters with the
    # account's id from the shelf (official API), as weread-omni reads them.
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    key = re.search(r'\["api_key"\]\s*=\s*"([^"]*)"', text)
    if key and key.group(1):
        req = urllib.request.Request("https://i.weread.qq.com/api/agent/gateway", method="POST",
                                     data=json.dumps({"api_name": "/shelf/sync", "skill_version": "1.0.6"}).encode(),
                                     headers={"Authorization": "Bearer " + key.group(1), "Content-Type": "application/json",
                                              "User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(req, timeout=20) as response:
            shelf = json.loads(response.read().decode("utf-8", "replace"))
        accounts = [str(b.get("bookId")) for b in shelf.get("books") or [] if str(b.get("bookId", "")).startswith("MP_WXS_")]
        print(f"shelf: {len(accounts)} 公众号 entries")
        if accounts:
            params = {"bookId": accounts[0], "count": 5, "offset": 0, "synckey": 0}
            status, data = request(f"{BASE}/mp/chapters?{urllib.parse.urlencode(params)}", credentials=credentials)
            lists = {k: len(v) for k, v in data.items() if isinstance(v, list)}
            print(f"/mp/chapters 公众号: HTTP {status}, errCode={data.get('errCode', data.get('errcode'))},"
                  f" fields={sorted(data)[:14]}, list sizes={lists}")
            for value in data.values():
                if isinstance(value, list) and value and isinstance(value[0], dict):
                    print(f"  item fields: {sorted(value[0])[:18]}")
                    item = value[0]
                    first_review = first_review or item.get("reviewId") or (
                        item.get("review", {}).get("reviewId") if isinstance(item.get("review"), dict) else None)
                    break
    if not first_review:
        print("no article to open")
        return
    query = urllib.parse.urlencode({"reviewId": first_review})
    status, single = request(f"{BASE}/review/single?{query}", credentials=credentials)
    review = single.get("review") if isinstance(single.get("review"), dict) else {}
    info = review.get("mpInfo") if isinstance(review.get("mpInfo"), dict) else {}
    url = info.get("doc_url") or ""
    print(f"review/single: HTTP {status}, review.type={review.get('type')}, mpInfo fields={sorted(info)[:12]},"
          f" doc_url present={bool(url)}, payType={info.get('payType')}")
    if url:
        url = ("https:" + url) if url.startswith("//") else url.replace("http://", "https://", 1)
        req = urllib.request.Request(url, headers={"User-Agent": HEADERS["User-Agent"], "Accept": "text/html"})
        try:
            with urllib.request.urlopen(req, timeout=20) as response:
                html = response.read().decode("utf-8", "replace")
                print(f"article page: HTTP {response.status}, {len(html)} chars, has js_content:"
                      f" {'js_content' in html}, verification page: {'环境异常' in html or 'verify' in html[:2000]}")
        except urllib.error.HTTPError as err:
            print(f"article page: HTTP {err.code}")


def settings_web_cookie(path):
    """The web login cookie header from the plugin's settings (never printed)."""
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    cookies = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))) if block else {}
    return "; ".join(f"{k}={v}" for k, v in cookies.items())


def open_article(credentials, review_id, label, web_cookie=""):
    """How an article from the e-ink lists opens (觅阅's way): GET /review/single -> review.type 16
    with mpInfo.doc_url -> the mp.weixin.qq.com page (body in #js_content). Also tries the web
    /web/mp/content?reviewId= without any cookie, to see whether the plugin's web path would do."""
    query = urllib.parse.urlencode({"reviewId": review_id})
    status, single = request(f"{BASE}/review/single?{query}", credentials=credentials)
    review = single.get("review") if isinstance(single.get("review"), dict) else {}
    info = review.get("mpInfo") if isinstance(review.get("mpInfo"), dict) else {}
    url = info.get("doc_url") or ""
    print(f"{label} review/single: HTTP {status}, top fields={sorted(single)[:10]}, review.type={review.get('type')},"
          f" mpInfo fields={sorted(info)[:16]}, doc_url present={bool(url)}, payType={info.get('payType')},"
          f" inner={info.get('inner')!r}, isSoldOut={info.get('isSoldOut')!r}")
    content = info.get("content") if isinstance(info.get("content"), str) else ""
    print(f"  mpInfo.content: {len(content)} chars, html tags: {content.count('<')},"
          f" paragraphs: {content.count('<p')}, images: {content.count('<img')}")
    if url:
        url = ("https:" + url) if url.startswith("//") else url.replace("http://", "https://", 1)
        print(f"  doc_url host: {urllib.parse.urlsplit(url).hostname}")
        req = urllib.request.Request(url, headers={"User-Agent": HEADERS["User-Agent"], "Accept": "text/html"})
        try:
            with urllib.request.urlopen(req, timeout=20) as response:
                html = response.read().decode("utf-8", "replace")
                has_body = 'id="js_content"' in html
                print(f"  article page: HTTP {response.status}, {len(html)} chars, has js_content:"
                      f" {has_body}, verification page: {'环境异常' in html}")
        except urllib.error.HTTPError as err:
            print(f"  article page: HTTP {err.code}")
    for label, cookie in (("no cookie", ""), ("web login cookie", web_cookie)):
        if label != "no cookie" and not cookie:
            continue
        headers = {"User-Agent": "Mozilla/5.0", "Accept": "text/html", "Referer": "https://weread.qq.com/"}
        if cookie:
            headers["Cookie"] = cookie
        req = urllib.request.Request(f"https://weread.qq.com/web/mp/content?{query}", headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=20) as response:
                html = response.read().decode("utf-8", "replace")
                err = re.search(r'"errCode"\s*:\s*(-?\d+)', html[:300])
                print(f"  web mp/content ({label}): HTTP {response.status}, {len(html)} chars,"
                      f" has js_content: {'js_content' in html}, errCode={err.group(1) if err else None}")
        except urllib.error.HTTPError as err:
            print(f"  web mp/content ({label}): HTTP {err.code}")


def mp_paging(path, book_id, count, pages):
    """How a public account's article list pages (GET /mp/chapters?bookId&count&offset&synckey):
    for each page the item count, whether items repeat earlier pages, the createTime order and the
    mpInfo fields. Read-only; no titles."""
    credentials = settings_credentials(path)
    seen, previous_time = set(), None
    for page in range(pages):
        params = {"bookId": book_id, "count": count, "offset": page * count, "synckey": 0}
        status, data = request(f"{BASE}/mp/chapters?{urllib.parse.urlencode(params)}", credentials=credentials)
        items = data.get("data") if isinstance(data.get("data"), list) else []
        ids = [str(i.get("reviewId")) for i in items if isinstance(i, dict)]
        times = [i.get("createTime") for i in items if isinstance(i, dict)]
        repeats = sum(1 for i in ids if i in seen)
        seen.update(ids)
        descending = all(a >= b for a, b in zip(times, times[1:]) if a and b)
        continues = previous_time is None or not times or not times[0] or previous_time >= times[0]
        print(f"offset {page * count}: HTTP {status}, items={len(items)}, repeats={repeats},"
              f" createTime descending={descending}, continues previous page={continues},"
              f" clearAll={data.get('clearAll')!r}, synckey type={type(data.get('synckey')).__name__},"
              f" other fields={sorted(k for k in data if k not in ('data', 'clearAll', 'synckey'))}")
        if page == 0 and items:
            info = items[0].get("mpInfo") if isinstance(items[0].get("mpInfo"), dict) else {}
            print(f"  item fields={sorted(items[0])}, mpInfo fields={sorted(info)}")
            print(f"  mpInfo.time type={type(info.get('time')).__name__}, createTime type="
                  f"{type(items[0].get('createTime')).__name__}, payType={info.get('payType')!r},"
                  f" doc_url host={urllib.parse.urlsplit(str(info.get('doc_url') or '')).hostname}")
        previous_time = times[-1] if times else previous_time
        if not items:
            break


def mp_account(path, book_id, save_review_id=None):
    """A public account's articles over e-ink (GET /mp/chapters, as weread-omni reads them), then
    open_article() on the first one. Read-only; prints field names and flags, no titles.
    --save-review-id writes the first article's reviewId (a public article) to a file, for the
    emulator scenario that opens it through the plugin."""
    credentials = settings_credentials(path)
    params = {"bookId": book_id, "count": 5, "offset": 0, "synckey": 0}
    status, data = request(f"{BASE}/mp/chapters?{urllib.parse.urlencode(params)}", credentials=credentials)
    lists = {k: len(v) for k, v in data.items() if isinstance(v, list)}
    print(f"/mp/chapters: HTTP {status}, errCode={data.get('errCode', data.get('errcode'))},"
          f" fields={sorted(data)[:14]}, list sizes={lists}")
    review_id = None
    for value in data.values():
        if isinstance(value, list) and value and isinstance(value[0], dict):
            item = value[0]
            print(f"  item fields: {sorted(item)[:20]}")
            inner = item.get("review") if isinstance(item.get("review"), dict) else item
            print(f"  inner fields: {sorted(inner)[:24]}")
            review_id = inner.get("reviewId") or item.get("reviewId")
            break
    if review_id:
        print(f"  reviewId shape: {re.sub(r'[A-Za-z0-9]', 'x', str(review_id))[:60]}")
        if save_review_id:
            with open(os.path.expanduser(save_review_id), "w", encoding="utf-8") as out:
                out.write(str(review_id))
        open_article(credentials, review_id, "public account", settings_web_cookie(path))
    else:
        print("no article to open")


def mp_feed(path, book_id, pages):
    """The followed accounts' feed (GET /mp/list listType 2, paged with maxIdx), as a source of
    one account's recent articles when /mp/chapters asks for verification. Prints per page the
    item count, how many belong to --book-id and the idx range; no titles. Read-only."""
    credentials = settings_credentials(path)
    max_idx, total, mine, accounts = None, 0, 0, set()
    for page in range(pages):
        params = {"count": 20, "listType": 2, "showWx": 1}
        if max_idx is None:
            params["synckey"] = 0
        else:
            params["maxIdx"] = max_idx
        status, data = request(f"{BASE}/mp/list?{urllib.parse.urlencode(params)}", credentials=credentials)
        items = data.get("lists") if isinstance(data.get("lists"), list) else []
        own = [i for i in items if isinstance(i, dict) and str(i.get("bookId")) == book_id]
        idx = [i.get("idx") for i in items if isinstance(i, dict) and i.get("idx") is not None]
        accounts.update(str(i.get("bookId")) for i in items if isinstance(i, dict))
        total, mine = total + len(items), mine + len(own)
        print(f"page {page + 1}: HTTP {status}, errcode={data.get('errcode', data.get('errCode'))},"
              f" items={len(items)}, for this account={len(own)}, idx {idx[:1]}..{idx[-1:]},"
              f" hasMore={data.get('hasMore')!r}")
        if page == 0 and own:
            print(f"  item fields={sorted(own[0])}, url host={urllib.parse.urlsplit(str(own[0].get('url') or '')).hostname}")
        if not items or not data.get("hasMore") or not idx:
            break
        max_idx = idx[-1]
    print(f"total items={total}, accounts={len(accounts)}, this account={mine}")


def probe(url, body=None, credentials=None):
    """HTTP status, errCode and errMsg of one call, refusals included (no tokens printed)."""
    headers = dict(HEADERS)
    if credentials:
        headers["vid"] = str(credentials["vid"])
        headers["accessToken"] = credentials["accessToken"]
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json; charset=UTF-8"
        data = json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, headers=headers, method="POST" if data else "GET")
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
    code = value.get("errCode", value.get("errcode"))
    message = value.get("errMsg", value.get("errmsg"))
    return status, code, message, sorted(value)


def auth_check(path):
    """How the service answers the authorization states the plugin tells apart (read-only):
      1. the saved credentials on GET /config (the light read the plugin's check uses);
      2. the same vid with an unknown access token (what an expired access token looks like);
      3. a renewal (POST /login) with an unknown refresh token on a new device id (what a revoked
         or expired authorization looks like; no account is involved).
    The saved credentials are never renewed or changed. Prints status and error codes only."""
    import hashlib
    import random
    import time
    credentials = settings_credentials(path)
    status, code, message, fields = probe(f"{BASE}/config?synckey=0", credentials=credentials)
    print(f"1. saved credentials, GET /config: HTTP {status}, errCode={code!r}, errMsg={message!r},"
          f" field count={len(fields)}")
    unknown = dict(credentials)
    unknown["accessToken"] = "".join(random.choice("0123456789abcdef") for _i in range(len(credentials["accessToken"])))
    status, code, message, _fields = probe(f"{BASE}/config?synckey=0", credentials=unknown)
    print(f"2. unknown access token, GET /config: HTTP {status}, errCode={code!r}, errMsg={message!r}")
    device_id = "eink334691225" + "".join(random.choice("0123456789") for _i in range(19))
    timestamp = int(time.time()) * 1000
    nonce = random.randint(1, 999)
    body = {
        "deviceId": device_id, "deviceName": "BOOX", "deviceType": 3, "timestamp": timestamp,
        "random": nonce, "trackId": "",
        "signature": hashlib.sha256(f"{timestamp}{device_id}{nonce}".encode()).hexdigest(),
        "refreshToken": "".join(random.choice("0123456789abcdef") for _i in range(32)),
        "inBackground": 0, "kickType": 1, "refCgi": "",
    }
    status, code, message, fields = probe(f"{BASE}/login", body)
    print(f"3. unknown refresh token, POST /login: HTTP {status}, errCode={code!r}, errMsg={message!r},"
          f" fields={fields}")


def flags_only(value):
    """Field names, with the value only for true/false and numbers (no texts)."""
    if not isinstance(value, dict):
        return type(value).__name__
    return {k: (v if isinstance(v, (bool, int, float)) else type(v).__name__) for k, v in sorted(value.items())}


def article_variants(path):
    """Where an account's 文章收藏 are when /mp/list answers an empty list: the account flags of
    /config, /mp/list for listType 0-4 with showWx 1 and 0, and the e-ink shelf's 文章收藏
    entries (mp, mpEx). Read-only GETs; prints status codes, field names, flags and counts only."""
    credentials = settings_credentials(path)
    status, config = request(f"{BASE}/config?synckey=0", credentials=credentials)
    print(f"config: HTTP {status}, fields: {sorted(config)}")
    print(f"  accountsets: {json.dumps(flags_only(config.get('accountsets')), ensure_ascii=False)}")
    for kind in range(5):
        for show_wx in (1, 0):
            query = urllib.parse.urlencode({"count": 50, "listType": kind, "showWx": show_wx, "synckey": 0})
            status, data = request(f"{BASE}/mp/list?{query}", credentials=credentials)
            sizes = {k: len(v) for k, v in data.items() if isinstance(v, list)}
            scalars = {k: v for k, v in data.items() if isinstance(v, (bool, int)) and k != "synckey"}
            print(f"mp/list listType={kind} showWx={show_wx}: HTTP {status}, fields={sorted(data)},"
                  f" sizes={sizes}, flags={scalars}")
    status, shelf = request(f"{BASE}/shelf/sync?synckey=0", credentials=credentials)
    print(f"shelf/sync: HTTP {status}, fields: {sorted(shelf)}")
    mp = shelf.get("mp") if isinstance(shelf.get("mp"), dict) else {}
    print(f"  mp: {json.dumps(flags_only(mp), ensure_ascii=False)}")
    print(f"  mp.book: {json.dumps(flags_only(mp.get('book')), ensure_ascii=False)}")
    extra = shelf.get("mpEx") if isinstance(shelf.get("mpEx"), dict) else {}
    for key, value in sorted(extra.items()):
        book = value.get("book") if isinstance(value, dict) else None
        print(f"  mpEx.{key}: {json.dumps(flags_only(value), ensure_ascii=False)}"
              f" book: {json.dumps(flags_only(book), ensure_ascii=False)}")


def main():
    parser = argparse.ArgumentParser(description="Check the WeRead e-ink app protocol (read-only)")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("ticket", help="create a login QR and poll once (no scan, no account)")
    check = sub.add_parser("auth-check", help="how valid, expired and revoked authorizations are answered")
    check.add_argument("--settings", required=True, help="KOReader settings/airead.lua")
    read = sub.add_parser("rewards", help="read this week's rewards with the plugin's e-ink credentials")
    read.add_argument("--settings", required=True, help="KOReader settings/airead.lua")
    mp = sub.add_parser("articles", help="read the 文章收藏 / 浮窗 lists and open one article (read-only)")
    mp.add_argument("--settings", required=True, help="KOReader settings/airead.lua")
    variants = sub.add_parser("article-variants",
                              help="where the 文章收藏 are when the list is empty: flags, list types, shelf (read-only)")
    variants.add_argument("--settings", required=True, help="KOReader settings/airead.lua")
    account = sub.add_parser("mp-account", help="read one public account's articles and open one (read-only)")
    account.add_argument("--settings", required=True, help="KOReader settings/airead.lua")
    account.add_argument("--book-id", required=True, help="the account's MP_WXS_ id")
    account.add_argument("--save-review-id", help="write the first article's reviewId to this file")
    paging = sub.add_parser("mp-paging", help="how a public account's article list pages (read-only)")
    paging.add_argument("--settings", required=True, help="KOReader settings/airead.lua")
    paging.add_argument("--book-id", required=True, help="the account's MP_WXS_ id")
    paging.add_argument("--count", type=int, default=10)
    paging.add_argument("--pages", type=int, default=3)
    feed = sub.add_parser("mp-feed", help="one account's recent articles from the followed-accounts feed (read-only)")
    feed.add_argument("--settings", required=True, help="KOReader settings/airead.lua")
    feed.add_argument("--book-id", required=True, help="the account's MP_WXS_ id")
    feed.add_argument("--pages", type=int, default=3)
    args = parser.parse_args()
    if args.command == "ticket":
        ticket()
    elif args.command == "auth-check":
        auth_check(args.settings)
    elif args.command == "articles":
        articles(args.settings)
    elif args.command == "article-variants":
        article_variants(args.settings)
    elif args.command == "mp-account":
        mp_account(args.settings, args.book_id, args.save_review_id)
    elif args.command == "mp-paging":
        mp_paging(args.settings, args.book_id, args.count, args.pages)
    elif args.command == "mp-feed":
        mp_feed(args.settings, args.book_id, args.pages)
    else:
        rewards(args.settings)


if __name__ == "__main__":
    main()
