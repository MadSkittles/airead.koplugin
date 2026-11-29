#!/usr/bin/env python3
"""
Read-only check for the App's 账户 page (书币余额, 会员卡, 本周阅读).

The web reader reads these itself (they are GETs without side effects):
  GET https://weread.qq.com/web/pay/balance?pf=ios_html       -> {balance, giftBalance, peerBalance, ...}
  GET https://weread.qq.com/web/pay/balance?pf=android_html
  GET https://weread.qq.com/web/pay/memberCardSummary?pf=ios  -> {isPaying, payingRemainTime, ...}
and this week's reading comes from the official gateway /readdata/detail (mode weekly).

The weekly reading reward itself (claim status, 领取) is not available to the web login: it
lives in the e-ink app protocol (/mobileSync readingExchange, POST /exchange), which needs the
app's device login. This script does not call it.

Nothing is written. Prints field names, types and numbers only (no cookies, no keys).

Usage:
    python3 scripts/verify_account_info.py --settings ~/koreader-dev/profile/settings/airead.lua
"""

import argparse
import json
import os
import re
import time
import urllib.error
import urllib.request

UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36")
GATEWAY = "https://i.weread.qq.com/api/agent/gateway"
WEB = "https://weread.qq.com"


def settings_values(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    cookies = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))) if block else {}
    key = re.search(r'\["api_key"\]\s*=\s*"([^"]*)"', text)
    return cookies, key.group(1) if key else ""


def request(url, body=None, cookies=None, bearer=None):
    headers = {"Accept": "application/json, text/plain, */*", "User-Agent": UA,
               "Referer": WEB + "/", "Origin": WEB}
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json;charset=UTF-8"
        data = json.dumps(body).encode()
    if cookies:
        headers["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
    if bearer:
        headers["Authorization"] = "Bearer " + bearer
    req = urllib.request.Request(url, data=data, headers=headers, method="POST" if data else "GET")
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            return response.status, json.loads(response.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as err:
        return err.code, {"raw_length": len(err.read())}


def shape(value, depth=0):
    """Field names with types; numbers and short strings shown (they are not credentials)."""
    if isinstance(value, dict):
        if depth > 2:
            return "{…}"
        return {k: shape(v, depth + 1) for k, v in value.items()}
    if isinstance(value, list):
        return [shape(value[0], depth + 1), f"… {len(value)} items"] if value else []
    if isinstance(value, str) and len(value) > 40:
        return f"str[{len(value)}]"
    return value


def main():
    parser = argparse.ArgumentParser(description="Read-only check for the 账户 page data")
    parser.add_argument("--settings", required=True, help="KOReader settings/airead.lua with the plugin login")
    args = parser.parse_args()
    cookies, api_key = settings_values(args.settings)
    if not cookies:
        raise SystemExit("login cookies missing in the settings file")

    for pf in ("ios_html", "android_html"):
        # GET answers 404: the web client posts {pf} (a read; nothing is bought or changed).
        status, data = request(f"{WEB}/web/pay/balance", body={"pf": pf}, cookies=cookies)
        print(f"balance pf={pf}: HTTP {status} {json.dumps(shape(data), ensure_ascii=False)}")
    status, data = request(f"{WEB}/web/pay/memberCardSummary?pf=ios", cookies=cookies)
    print(f"memberCardSummary: HTTP {status} {json.dumps(shape(data), ensure_ascii=False)}")
    for key in ("expiredTime", "remainTime", "payingRemainTime", "expireTime", "endTime"):
        if isinstance(data, dict) and isinstance(data.get(key), (int, float)) and data[key] > 10 ** 9:
            print(f"  {key} as a date: {time.strftime('%Y-%m-%d %H:%M', time.localtime(data[key]))}")

    if api_key:
        body = {"api_name": "/readdata/detail", "mode": "weekly", "baseTime": int(time.time()),
                "skill_version": "1.0.6"}
        status, data = request(GATEWAY, body, bearer=api_key)
        print(f"readdata weekly: HTTP {status} {json.dumps(shape(data), ensure_ascii=False)[:1500]}")


if __name__ == "__main__":
    main()
