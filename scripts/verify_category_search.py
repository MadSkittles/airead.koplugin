#!/usr/bin/env python3
"""
Read-only check for 分类内搜索 (search inside a bookstore category, e.g. 「搜索 文学 的书籍」).

No documented WeRead search takes a category (web /web/search/*, /api/store/search and the
official gateway /store/search document keyword / scope / maxIdx / count only). This script:

1. /web/bookListInCategory/<id> (anonymous GET): the category's own books, to see how a book
   names its category (bookInfo.categories[] ids and titles).
2. gateway /store/search, a few pages: whether each result carries the same category data.
3. the same search with extra fields (default: categoryId) holding the category id, the
   first results' categories read back with /book/info, and the next page.

Results on the real service (2026-11-28), which the plugin relies on:
- Search results carry no category data (so filtering on the device is not possible).
- The undocumented categoryId field filters: 鲁迅 in 计算机 (700000) finds nothing, 算法 in
  计算机 only 计算机 books, 红楼 in the sub-category 古典文学 (300001) only 古典文学 books.
  Other names (category_id, categoryIds) are ignored.
- Web novels (男生/女生小说, e.g. 1900001) need scope 16; e-book categories scope 10.
- maxIdx is the number of results to skip; every book of a page has searchIdx = maxIdx + 1.

Nothing is written. Prints ids, titles and category fields only (no credentials).

Usage:
    python3 scripts/verify_category_search.py --settings ~/koreader-dev/profile/settings/airead.lua \\
        --category-id 300000 --keyword 鲁迅 [--pages 3]
"""

import argparse
import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request

UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/148.0.0.0 Safari/537.36")
GATEWAY = "https://i.weread.qq.com/api/agent/gateway"
CATEGORY_LIST = "https://weread.qq.com/web/bookListInCategory/"


def api_key_from(path):
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    key = re.search(r'\["api_key"\]\s*=\s*"([^"]*)"', text)
    return key.group(1) if key else ""


def request(url, body=None, bearer=None):
    headers = {"Accept": "application/json, text/plain, */*", "User-Agent": UA,
               "Referer": "https://weread.qq.com/", "Origin": "https://weread.qq.com"}
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json;charset=UTF-8"
        data = json.dumps(body).encode()
    if bearer:
        headers["Authorization"] = "Bearer " + bearer
    req = urllib.request.Request(url, data=data, headers=headers, method="POST" if data else "GET")
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            return response.status, json.loads(response.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as err:
        return err.code, {"raw_length": len(err.read())}


def categories_of(book_info):
    """(ids, titles) of a bookInfo: categories[] entries plus the flat category string."""
    ids, titles = set(), []
    for item in book_info.get("categories") or []:
        if isinstance(item, dict):
            for key in ("categoryId", "subCategoryId"):
                if item.get(key) not in (None, "", 0):
                    ids.add(str(item[key]))
            if item.get("title"):
                titles.append(str(item["title"]))
    if book_info.get("category"):
        titles.append(str(book_info["category"]))
    return ids, titles


def parent_of(category_id):
    """Top category of a numeric sub-category id (300004 -> 300000, 1900001 -> 1900000)."""
    if not category_id.isdigit() or int(category_id) < 100000:
        return None
    return str(int(category_id) // 100000 * 100000)


SCOPE = 10


def search_page(api_key, keyword, max_idx, extra=None):
    body = {"api_name": "/store/search", "keyword": keyword, "scope": SCOPE, "count": 20,
            "maxIdx": max_idx, "skill_version": "1.0.6"}
    body.update(extra or {})
    status, data = request(GATEWAY, body, bearer=api_key)
    books, has_more = [], False
    for result in data.get("results") or []:
        if result.get("scope") in (10, None) or result.get("books"):
            books.extend(result.get("books") or [])
            has_more = has_more or bool(result.get("hasMore") or data.get("hasMore"))
    return status, books, has_more or bool(data.get("hasMore"))


def main():
    parser = argparse.ArgumentParser(description="Read-only check for search inside a category")
    parser.add_argument("--settings", required=True, help="KOReader settings/airead.lua with the plugin login")
    parser.add_argument("--category-id", required=True, help="e.g. 300000")
    parser.add_argument("--keyword", required=True)
    parser.add_argument("--pages", type=int, default=3)
    parser.add_argument("--fields", default="categoryId",
                        help="comma-separated extra search fields to try with the category id")
    parser.add_argument("--check-info", type=int, default=5,
                        help="read /book/info of this many filtered results to show their category")
    parser.add_argument("--scope", type=int, default=10, help="search scope: 10 e-books, 16 web novels, 0 all")
    args = parser.parse_args()
    global SCOPE
    SCOPE = args.scope
    api_key = api_key_from(args.settings)
    if not api_key:
        raise SystemExit("API key missing in the settings file")

    status, listing = request(CATEGORY_LIST + urllib.parse.quote(args.category_id))
    books = listing.get("books") or []
    print(f"category list: HTTP {status}, {len(books)} books, hasMore={listing.get('hasMore')}")
    for item in books[:5]:
        info = item.get("bookInfo") or {}
        ids, titles = categories_of(info)
        print(f"  {info.get('bookId')} {info.get('title')!r} ids={sorted(ids)} titles={titles}"
              f" raw={json.dumps(info.get('categories'), ensure_ascii=False)[:200]}")

    seen, matched, max_idx = [], [], 0
    for page in range(args.pages):
        status, results, has_more = search_page(api_key, args.keyword, max_idx)
        print(f"search page {page + 1}: HTTP {status}, {len(results)} books, hasMore={has_more}")
        for item in results:
            info = item.get("bookInfo") or {}
            ids, titles = categories_of(info)
            in_category = any(i == args.category_id or parent_of(i) == args.category_id for i in ids)
            seen.append(str(info.get("bookId")))
            if in_category:
                matched.append(info.get("title"))
            print(f"  idx={item.get('searchIdx')} {info.get('bookId')} {info.get('title')!r}"
                  f" ids={sorted(ids)} titles={titles} {'MATCH' if in_category else ''}")
        if not results or not has_more:
            break
        max_idx = max(int(item.get("searchIdx") or 0) for item in results)
        if max_idx <= 0:
            max_idx = len(seen)
    print(f"summary: {len(seen)} results, {len(matched)} in category {args.category_id}: {matched[:10]}")

    def ids_of(items):
        return [str((item.get("bookInfo") or {}).get("bookId")) for item in items]

    _status, again, _more = search_page(api_key, args.keyword, 0)
    print(f"plain search repeated: same first page: {ids_of(again) == seen[:len(again)]}")
    for field in args.fields.split(","):
        status, filtered, more = search_page(api_key, args.keyword, 0, {field: args.category_id})
        print(f"search with {field}={args.category_id}: HTTP {status}, {len(filtered)} books, hasMore={more},"
              f" same as plain: {ids_of(filtered) == ids_of(again)}")
        for index, item in enumerate(filtered[:8]):
            info = item.get("bookInfo") or {}
            category = ""
            if index < args.check_info:
                # The results carry no category: read it from the book's metadata (read-only).
                _s, meta = request(GATEWAY, {"api_name": "/book/info", "bookId": str(info.get("bookId")),
                                             "skill_version": "1.0.6"}, bearer=api_key)
                category = f" category={meta.get('category')!r}"
            print(f"    idx={item.get('searchIdx')} {info.get('bookId')} {info.get('title')!r}"
                  f" / {info.get('author')!r}{category}")
        if field == "categoryId" and filtered and more:
            _s, second, more2 = search_page(api_key, args.keyword, len(filtered), {field: args.category_id})
            overlap = set(ids_of(second)) & set(ids_of(filtered))
            print(f"  next page (maxIdx={len(filtered)}): {len(second)} books, hasMore={more2},"
                  f" overlap with page 1: {len(overlap)}")
            for item in second[:3]:
                info = item.get("bookInfo") or {}
                print(f"    idx={item.get('searchIdx')} {info.get('bookId')} {info.get('title')!r}")


if __name__ == "__main__":
    main()
