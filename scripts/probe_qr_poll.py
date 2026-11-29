#!/usr/bin/env python3
"""Probe WeRead QR-login polling behaviour WITHOUT scanning (nobody logs in).

Why: the plugin aborts each getLoginInfo long-poll after a few seconds and re-polls,
while scripts/verify_qr_login.py waits on one long-poll (70 s). On 2026-11-27 the
plugin got HTTP 401 errcode -2013 "鉴权失败" ~150 s after showing a QR code. This probe
measures what the server returns for an unscanned QR under both polling styles.

  --mode long   one long-poll at a time, client timeout 70 s (reference script style)
  --mode short  abort each poll after --short-timeout seconds and re-poll (plugin style)

Standard library only. Prints elapsed time, HTTP status and selected response fields
(logicCode, succeed, errcode, errmsg). Never prints cookies, uids or tokens.
"""
import argparse
import json
import os
import socket
import struct
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE_URL = "https://weread.qq.com"
SKILLS_PAGE_URL = BASE_URL + "/r/weread-skills"
LOGIN_UID_URL = BASE_URL + "/api/auth/getLoginUid"
LOGIN_INFO_URL = BASE_URL + "/api/auth/getLoginInfo"
USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36 Edg/135.0.0.0"
)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):  # follow manually to keep cookies per hop
        return None


OPENER = urllib.request.build_opener(NoRedirect)


def merge_cookies(jar, headers):
    for value in headers.get_all("Set-Cookie") or []:
        pair = value.split(";", 1)[0]
        if "=" in pair:
            name, val = pair.split("=", 1)
            jar[name.strip()] = val.strip()


def fetch(url, jar, timeout, referer, accept="application/json, text/plain, */*"):
    headers = {"User-Agent": USER_AGENT, "Accept": accept, "Referer": referer}
    if jar:
        headers["Cookie"] = "; ".join(f"{k}={v}" for k, v in jar.items())
    request = urllib.request.Request(url, headers=headers)
    try:
        with OPENER.open(request, timeout=timeout) as response:
            merge_cookies(jar, response.headers)
            return response.status, response.read(), response.headers
    except urllib.error.HTTPError as err:
        merge_cookies(jar, err.headers)
        return err.code, err.read(), err.headers


def summarize(body):
    try:
        data = json.loads(body.decode("utf-8", "replace"))
    except ValueError:
        return f"non-JSON ({len(body)} bytes)"
    if not isinstance(data, dict):
        return f"JSON {type(data).__name__}"
    inner = data.get("data") if isinstance(data.get("data"), dict) else {}
    fields = {
        "logicCode": data.get("logicCode"),
        "succeed": data.get("succeed"),
        "errcode": data.get("errcode", data.get("errCode", inner.get("errcode"))),
        "errmsg": data.get("errmsg", data.get("errMsg", inner.get("errmsg"))),
        "statusMessage": data.get("statusMessage"),
        "keys": sorted(data.keys())[:8],
    }
    return json.dumps({k: v for k, v in fields.items() if v is not None}, ensure_ascii=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--mode", choices=["long", "short"], required=True)
    parser.add_argument("--short-timeout", type=float, default=6.0)
    parser.add_argument("--budget", type=float, default=330.0, help="seconds before giving up")
    args = parser.parse_args()

    jar = {"wr_fp": str(struct.unpack(">I", os.urandom(4))[0])}
    url = SKILLS_PAGE_URL
    for _hop in range(5):
        status, _body, headers = fetch(url, jar, 20, BASE_URL + "/",
                                       accept="text/html,application/xhtml+xml,*/*;q=0.8")
        if status in (301, 302, 303, 307, 308) and headers.get("Location"):
            url = urllib.parse.urljoin(url, headers["Location"])
            continue
        break
    print(f"[{args.mode}] skills page HTTP {status}", flush=True)

    status, body, _headers = fetch(LOGIN_UID_URL, jar, 20, SKILLS_PAGE_URL)
    uid = json.loads(body).get("uid") if status == 200 else None
    if not uid:
        print(f"[{args.mode}] getLoginUid HTTP {status} {summarize(body)}", flush=True)
        return 2
    print(f"[{args.mode}] got QR uid (not shown); polling, nobody will scan", flush=True)

    start = time.monotonic()
    poll_url = f"{LOGIN_INFO_URL}?uid={urllib.parse.quote(uid, safe='')}&otp="
    timeout = 70.0 if args.mode == "long" else args.short_timeout
    polls = 0
    while time.monotonic() - start < args.budget:
        polls += 1
        sent = time.monotonic() - start
        try:
            status, body, _headers = fetch(poll_url, jar, timeout, SKILLS_PAGE_URL)
        except (socket.timeout, TimeoutError, urllib.error.URLError) as err:
            if polls <= 3 or polls % 10 == 0:
                print(f"[{args.mode}] t={sent:6.1f}s poll#{polls}: client timeout ({type(err).__name__})",
                      flush=True)
            continue
        elapsed = time.monotonic() - start
        print(f"[{args.mode}] t={sent:6.1f}s->{elapsed:6.1f}s poll#{polls}: HTTP {status} {summarize(body)}",
              flush=True)
        if status != 200:
            print(f"[{args.mode}] STOP: server error after {elapsed:.1f}s and {polls} polls", flush=True)
            return 0
    print(f"[{args.mode}] STOP: budget exhausted after {polls} polls without server error", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
