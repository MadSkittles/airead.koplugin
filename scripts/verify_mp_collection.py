#!/usr/bin/env python3
"""
Verify reading WeRead's 文章收藏 (the shelf's "mp" entry, bookId "mpbook": articles saved
from WeChat favorites and floating windows) through the public-account article list
/web/mp/articles, sending the same request and headers as the plugin's
Client:get_mp_articles (cookies, x-wr-ticket, x-wrpa-0 from the plugin settings).

Read-only: one GET per page and no session renewal (renewing here would rotate the
session the plugin saved). Prints only the response shape: key names, counts, and the
values of short enum-like fields (to find what tells 微信收藏 and 微信浮窗 apart). Titles,
names, ids and urls are never printed.

Result on a real account (2026-11-27): -2012 with the stale saved session; after the
plugin renewed it (tools/emulator/scenarios/mp-collection-shape.lua), -2041. The renewal
response carried neither x-wr-ticket nor x-wrpa-0, so the list needs the ticket the web
page's anti-abuse script generates, which the plugin does not have.

Usage:
    python3 scripts/verify_mp_collection.py --settings ~/koreader-dev/profile/settings/airead.lua \\
        [--book-id mpbook] [--count 20] [--pages 1]
"""

import argparse
import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict

UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36")
URL = "https://weread.qq.com/web/mp/articles?bookId={book}&maxIdx={max_idx}&count={count}"
PRIVATE_KEY = re.compile(r"title|name|nick|url|cover|avatar|id$|Id$|content|abstract|desc|pic|img", re.I)


def settings_values(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    block = re.search(r'\["cookies"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    cookies = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1))) if block else {}
    rest = text.replace(block.group(0), "") if block else text

    def scalar(name):
        match = re.search(r'\["%s"\]\s*=\s*"([^"]*)"' % name, rest)
        return match.group(1) if match else ""

    return cookies, scalar("wr_ticket"), scalar("wr_wrpa")


def get(url, cookies, ticket, wrpa):
    headers = {"Accept": "application/json, text/plain, */*", "Referer": "https://weread.qq.com/",
               "User-Agent": UA, "Cookie": "; ".join(f"{k}={v}" for k, v in cookies.items())}
    if ticket:
        headers["x-wr-ticket"] = ticket
    if wrpa:
        headers["x-wrpa-0"] = wrpa
    request = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status, json.loads(response.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as err:
        return err.code, {"raw_length": len(err.read())}


def flatten(value, path, out):
    if isinstance(value, dict):
        for key, item in value.items():
            flatten(item, f"{path}.{key}" if path else key, out)
    elif isinstance(value, list):
        out[path + "[]"].append(len(value))
        for item in value[:50]:
            flatten(item, path + "[]", out)
    else:
        out[path].append(value)


def articles_of(data):
    result = []
    for group in data.get("reviews") or []:
        for sub in group.get("subReviews") or []:
            result.append(sub)
    return result


def main():
    parser = argparse.ArgumentParser(description="Verify reading WeRead's 文章收藏 (mpbook)")
    parser.add_argument("--settings", required=True, help="KOReader settings/airead.lua with the plugin login")
    parser.add_argument("--book-id", default="mpbook")
    parser.add_argument("--count", type=int, default=20)
    parser.add_argument("--pages", type=int, default=1)
    args = parser.parse_args()
    cookies, ticket, wrpa = settings_values(args.settings)
    if not cookies:
        raise SystemExit("login cookies missing in the settings file")
    print(f"headers: x-wr-ticket {'set' if ticket else 'missing'}, x-wrpa-0 {'set' if wrpa else 'missing'}")

    max_idx, all_articles = 0, []
    for page in range(1, args.pages + 1):
        url = URL.format(book=urllib.parse.quote(args.book_id, safe=""), max_idx=max_idx, count=args.count)
        status, data = get(url, cookies, ticket, wrpa)
        print(f"page {page}: HTTP {status}, errCode {data.get('errCode', 'none')}, top-level keys "
              f"{sorted(data.keys())}")
        if data.get("errCode") not in (None, 0):
            print("stopped: -2012 = session expired (open the plugin once), -2041 = ticket rejected")
            return
        groups = data.get("reviews") or []
        articles = articles_of(data)
        print(f"  groups {len(groups)}, articles {len(articles)}")
        if groups:
            print(f"  group keys {sorted(groups[0].keys())}")
        if not articles:
            break
        all_articles.extend(articles)
        indexes = [a.get("review", {}).get("idx") for a in articles if isinstance(a.get("review"), dict)]
        indexes = [i for i in indexes if isinstance(i, int)]
        if not indexes:
            break
        max_idx = min(indexes)

    fields = defaultdict(list)
    for article in all_articles:
        flatten(article, "", fields)
    print(f"\n{len(all_articles)} articles, fields:")
    for path in sorted(fields):
        values = fields[path]
        kinds = sorted({type(v).__name__ for v in values})
        line = f"  {path}: {'/'.join(kinds)} x{len(values)}"
        leaf = path.split(".")[-1].rstrip("[]")
        distinct = {json.dumps(v, ensure_ascii=False) for v in values}
        if not PRIVATE_KEY.search(leaf) and len(distinct) <= 6 and all(
                not isinstance(v, str) or len(v) <= 12 for v in values):
            counts = defaultdict(int)
            for v in values:
                counts[json.dumps(v, ensure_ascii=False)] += 1
            line += "  values " + ", ".join(f"{k}×{n}" for k, n in sorted(counts.items()))
        print(line)


if __name__ == "__main__":
    main()
