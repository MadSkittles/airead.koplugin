#!/usr/bin/env python3
"""Synthetic WeRead HTTP server and isolated KOReader launcher (stdlib only).

No upstream requests. Unknown routes fail with HTTP 501. This models the
contracts consumed by this plugin, not authentication or the real service.
"""

from __future__ import annotations

import argparse
import base64
import calendar
from collections import deque
import hashlib
import html
import ipaddress
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import struct
import subprocess
import threading
import time
from urllib.parse import parse_qs, urlsplit
import zipfile
import zlib

from fetch_weread_epub import swap_positions, weread_e

REPO = Path(__file__).resolve().parent.parent
BOOK_ID = "900001"
TITLES = ["启程", "雨中的小站", "山间来信", "海边的夜晚", "重逢", "归途"]
QUOTE = "窗外的风穿过树梢，带来远处山谷的回声。"
BOOKS = [dict(bookId=str(900001 + i), title=("山谷来信 · 离线测试" if i == 0 else f"合成读物 {i:02d}：用于长标题与分页验证"),
              author="测试作者", cover="https://weread.qq.com/mock/cover.png",
              category="文学", intro="自写合成内容，用于 KOReader 集成测试。", wordCount=12000,
              totalChapter=6, type=0, updateTime=1700000000 + i) for i in range(26)]
# Store-only books: found by search and readable, on the shelf only after 加入书架.
STORE_BOOK_ID = "900101"
STORE_BOOKS = [dict(BOOKS[1], bookId=STORE_BOOK_ID, title="书城新书 · 加入书架测试", updateTime=1700000101)]
# A long serial for 章节版 (chapter-range) files: 120 chapters of its own, on the shelf when the
# long_book control is on.
LONG_BOOK_ID = "900201"
LONG_BOOKS = [dict(BOOKS[0], bookId=LONG_BOOK_ID, title="长篇连载 · 章节版测试", intro="自写合成长篇，用于章节版下载测试。",
                   wordCount=312000, totalChapter=120, updateTime=1700000401)]
ALL_BOOKS = BOOKS + STORE_BOOKS + LONG_BOOKS
# 账户 page: the synthetic account's coins (shared with the Android app).
MOCK_ANDROID_COINS = 12.5
# Category ids of the mock books' `category` (for 分类内搜索); sub-categories (300001) count
# as their top category, as on the real service.
MOCK_CATEGORIES = {"300000": "文学"}


EINK_APP_ID = "wxab9b71ad2b90ff34"
WECHAT_HOSTS = {"open.weixin.qq.com", "long.open.weixin.qq.com"}
ARTICLE_HOST = "mp.weixin.qq.com"
EINK_CONFIG_TOKEN = "mock-config-token"  # /config?token=1: key of the reading-time batch signature


def initial_rewards():
    """This week's reading rewards (e-ink /weekly/exchange): tiers 3, 6 and 7 can be claimed."""
    def choice(kind, number):
        return dict(choiceType=kind, awardNum=number, canChoice=1)

    def tier(level, status, title, detail, missing, choices, chosen=0):
        return dict(awardLevelId=level, awardStatus=status, awardChooseType=chosen, awardLevelDesc=title,
                    awardChoicesDesc=detail, awardStatusDesc=missing, awardChoices=choices)
    # Real shape (verified 2026-11-28): rewardRules is a list of sentences (synthetic here).
    rules = ["1. 合成规则：每天阅读满 5 分钟算作一个有效阅读天。", "2. 合成规则：各平台的阅读时长都会计入。"]
    return dict(readingTime=174 * 60, readingDay=4, rewardRules=rules, validDayMinSecond=300, readtimeAwards=[
        tier(1, 2, "读 5 分钟", "可得 1 天无限卡或 1 书币", "已领取", [choice(1, 1), choice(2, 1)], chosen=1),
        tier(2, 2, "读 30 分钟", "可得 1 天无限卡或 1 书币", "已领取", [choice(1, 1), choice(2, 1)], chosen=2),
        tier(3, 1, "读 1 小时", "可得 1 天无限卡或 2 书币", "", [choice(1, 1), choice(2, 2)]),
        tier(4, 0, "读 3 小时", "可得 2 天无限卡或 2 书币", "差6分钟", [choice(1, 2), choice(2, 2)]),
        tier(5, 0, "读 5 小时", "可得 2 天无限卡或 2 书币", "差126分钟", [choice(1, 2), choice(2, 2)]),
    ], readdayAwards=[
        tier(6, 1, "读 2 天", "可得 2 天无限卡或 2 书币", "", [choice(1, 2), choice(2, 2)]),
        tier(7, 1, "读 4 天", "可得 2 天无限卡或 4 书币", "", [choice(1, 2), choice(2, 4)]),
        tier(8, 0, "读 7 天", "可得 2 天无限卡", "差3天", [choice(1, 2)]),
    ])


def china_midnight(year, month, day):
    """00:00 China time of a date, as a Unix timestamp."""
    return calendar.timegm((year, month, day, 0, 0, 0)) - 8 * 3600


def read_detail(mode, base_time):
    """Gateway /readdata/detail with the real fields (synthetic numbers), periods in China time:
    weekly gives seconds per day from Monday 00:00, monthly per day of the month, annually per
    month, overall per year since 2023; readDays counts the days with any reading; readLongest
    names three shelf books; the year and overall carry reading preferences."""
    most_read = [dict(book=dict(bookId=book["bookId"], title=book["title"], author=book["author"]), readTime=seconds)
                 for book, seconds in zip(BOOKS[:3], (4200, 1800, 600))]
    preferences = dict(preferTimeWord="晚上", preferCategory=[dict(categoryTitle="文学", readingTime=5000,
                                                                      readingCount=2)])
    if mode == "overall":
        this_year = time.gmtime(time.time() + 8 * 3600).tm_year
        times = {str(china_midnight(year, 1, 1)): 36000 + (year - 2023) * 7200 for year in range(2023, this_year + 1)}
        return dict(totalReadTime=sum(times.values()), readDays=120, dayAverageReadTime=3000, baseTime=0,
                    readTimes=times, readLongest=most_read, registTime=1500000000, **preferences)
    china = time.gmtime(base_time + 8 * 3600)
    if mode == "monthly":
        first = china_midnight(china.tm_year, china.tm_mon, 1)
        days = calendar.monthrange(china.tm_year, china.tm_mon)[1]
        seconds = [0 if day % 3 == 0 else (day * 37) % 7 * 600 for day in range(1, days + 1)]
        times = {str(first + index * 86400): s for index, s in enumerate(seconds)}
        return dict(readTimes=times, readDays=sum(1 for s in seconds if s > 0), totalReadTime=sum(seconds),
                    dayAverageReadTime=sum(seconds) // days, baseTime=first, readLongest=most_read, compare=-0.05)
    if mode == "annually":
        seconds = [month * 5 % 9 * 3600 for month in range(1, 13)]
        times = {str(china_midnight(china.tm_year, month, 1)): s for month, s in zip(range(1, 13), seconds)}
        return dict(readTimes=times, readDays=150, totalReadTime=sum(seconds), dayAverageReadTime=sum(seconds) // 365,
                    baseTime=china_midnight(china.tm_year, 1, 1), readLongest=most_read, **preferences)
    shifted = base_time + 8 * 3600
    monday = shifted // 86400 * 86400 - ((shifted // 86400 + 3) % 7) * 86400 - 8 * 3600
    seconds = [1800, 2700, 0, 900, 240, 0, 0]
    times = {str(monday + i * 86400): s for i, s in enumerate(seconds)}
    return dict(readTimes=times, readDays=sum(1 for s in seconds if s > 0), totalReadTime=sum(seconds),
                dayAverageReadTime=sum(seconds) // 7, baseTime=monday, readLongest=most_read, compare=0.1)


def top_category(category_id):
    text = str(category_id)
    return str(int(text) // 100000 * 100000) if text.isdigit() and int(text) >= 100000 else text
# A TXT-format book, served the way WeRead serves imported TXT books: e_0 answers with a JSON
# object and the text comes from t_0 + t_1. Readable, but on no shelf or store list (scenarios
# open it directly), so the other fixtures stay as they are.
TXT_BOOK_ID = "900301"
TXT_BOOKS = [dict(BOOKS[0], bookId=TXT_BOOK_ID, title="夜航随笔 · TXT 测试", format="txt", updateTime=1700000301)]
READABLE_BOOKS = ALL_BOOKS + TXT_BOOKS
TXT_LINE = "夜里的灯塔一明一灭，船舱里的人低声交谈，"
# Public-account entries (shelf only, with the mp_shelf control): the App's 公众号 folder.
MP_BOOKS = [dict(bookId=f"MP_WXS_39{i:02d}", title=title, author="", cover="https://weread.qq.com/mock/cover.png",
                 updateTime=1700000300 + i, readUpdateTime=1700000300 + i - (1 if i == 0 else 0))
            for i, title in enumerate(["山谷周刊", "科学札记", "合成作者的网络日志"])]
# 微信文章 (e-ink /mp/list): 文章收藏 has 60 articles (two service pages of 50), the third one
# paid; 微信浮窗文章 has 4. idx falls by 10 per article, newest first.
ARTICLE_TOPICS = ["城市夜跑的十个小建议", "一杯咖啡里的化学", "旧书店的周末", "如何读完一本厚书", "雨季的阳台花园",
                  "地铁上的十分钟阅读", "给初学者的天文入门", "慢慢写字的乐趣", "老街巷里的早餐", "整理书架的方法"]
ARTICLE_ACCOUNTS = ["合成科普", "合成周刊", "合成作者的网络日志"]


def make_articles(kind, count):
    prefix = "fav" if kind == 0 else "float"
    return [dict(reviewId=f"MP_WXS_3900{kind}_{prefix}{n:02d}", idx=1000 - n * 10, key=f"{prefix}-key-{n}",
                 title=f"{'付费 · ' if kind == 0 and n == 2 else ''}合成文章 {n + 1:02d}：{ARTICLE_TOPICS[n % 10]}",
                 account=ARTICLE_ACCOUNTS[n % 3])
            for n in range(count)]


ARTICLES = {0: make_articles(0, 60), 1: make_articles(1, 4)}
ARTICLES_BY_ID = {a["reviewId"]: a for lists in ARTICLES.values() for a in lists}


def make_account_articles(account, count):
    return [dict(reviewId=f"{account['bookId']}_art{n:02d}", title=f"{account['title']} · 第 {count - n} 期：{ARTICLE_TOPICS[n % 10]}",
                 account=account["title"], createTime=1795000000 - n * 86400)
            for n in range(count)]


# /mp/chapters lists (filled in once MP_BOOKS is defined).
ACCOUNT_ARTICLES = {}


def article_page(article):
    paragraphs = "".join(f"<p>这是《{article['title']}》的第{i}段。合成正文用于验证文章下载、排版和分页。</p>"
                         for i in range(1, 13))
    return ('<!DOCTYPE html><html><head><meta charset="utf-8"/><title>' + article["title"] + '</title></head>'
            '<body><h1 id="activity-name">' + article["title"] + '</h1>'
            '<div class="rich_media_content" id="js_content">' + paragraphs + '</div>'
            '<script>var mock = 1;</script></body></html>')


for _index, _account in enumerate(MP_BOOKS):
    ACCOUNT_ARTICLES[_account["bookId"]] = make_account_articles(_account, 25 if _index == 0 else 3)
    ARTICLES_BY_ID.update({a["reviewId"]: a for a in ACCOUNT_ARTICLES[_account["bookId"]]})
FOLLOWED_ACCOUNTS = [dict(bookId=f"MP_WXS_391{i}", title=title, avatar="https://weread.qq.com/mock/cover.png")
                     for i, title in enumerate(["晨读周刊", "城市漫步", "旧物志"])]
for _index, _account in enumerate(FOLLOWED_ACCOUNTS):
    ACCOUNT_ARTICLES[_account["bookId"]] = make_account_articles(_account, 25 if _index == 0 else 3)
    ARTICLES_BY_ID.update({a["reviewId"]: a for a in ACCOUNT_ARTICLES[_account["bookId"]]})
# The listType 2 feed: the followed accounts' articles, newest first, idx 1, 2, ….
FOLLOWED_FEED = sorted((dict(a, avatar=acc["avatar"]) for acc in FOLLOWED_ACCOUNTS
                        for a in ACCOUNT_ARTICLES[acc["bookId"]]), key=lambda a: -a["createTime"])
FOLLOWED_IDS = {acc["bookId"] for acc in FOLLOWED_ACCOUNTS}
# Chapters 4 and 5 are sub-chapters of chapter 3 (nested 目录).
CHAPTERS = [dict(chapterUid=i, chapterIdx=i, title=f"第{i}章 {title}", level=2 if i in (4, 5) else 1,
                 wordCount=1800) for i, title in enumerate(TITLES, 1)]
# The long serial's chapters (uids 1001..1120, so no uid belongs to two books).
LONG_CHAPTERS = [dict(chapterUid=1000 + i, chapterIdx=i, title=f"第{i}章 长路之{i}", level=1, wordCount=2600)
                 for i in range(1, 121)]
ALL_CHAPTERS = CHAPTERS + LONG_CHAPTERS


def chapters_of(book_id):
    return LONG_CHAPTERS if str(book_id) == LONG_BOOK_ID else CHAPTERS


def chapter_of(uid):
    return next(c for c in ALL_CHAPTERS if c["chapterUid"] == uid)


def chapter_html(uid):
    heading = chapter_of(uid)["title"]
    paragraphs = [f"<p>{QUOTE}这是第{uid}章的第{i}段。我们沿着小路慢慢前行，"
                  "记下沿途的灯光、溪水和陌生人的问候。每一次翻页，都能看见新的文字。</p>"
                  for i in range(1, 19)]
    return ('<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
            f'<head><title>{heading}</title></head><body><h1>{heading}</h1>'
            + "\n".join(paragraphs)
            + '<p>脚注验证<a href="#note1" epub:type="noteref">[1]</a></p>'
              '<aside id="note1" epub:type="footnote"><p>这是自写的原书脚注。</p></aside>'
              '<p><img src="https://weread.qq.com/mock/illustration.png" alt="合成插图"/></p>'
              '</body></html>')


def chapter_text(uid):
    """Plain text of a TXT book chapter: Windows line breaks, full-width indents, a blank line and
    one emoji (two UTF-16 units: offsets after it differ from code-point offsets)."""
    lines = [CHAPTERS[uid - 1]["title"], ""]
    for n in range(1, 25):
        moon = "🌙" if n == 3 else ""
        lines.append(f"　　{TXT_LINE}这是第{uid}章的第{n}行{moon}。他们说起海风和远方的港口。")
    return "\r\n".join(lines)


def utf16_len(text):
    return sum(2 if ord(char) > 0xFFFF else 1 for char in text)


def utf16_index(text, units):
    """str index of the character at `units` UTF-16 code units."""
    count = 0
    for index, char in enumerate(text):
        if count >= units:
            return index
        count += 2 if ord(char) > 0xFFFF else 1
    return len(text)


def is_txt(book_id):
    return str(book_id) == TXT_BOOK_ID


def visible_from(source, index, count=30):
    """Visible text of the chapter source from a UTF-16 offset (all BMP here, so a str index):
    tags dropped, entities decoded, whitespace removed. WeRead's progress summary is this text."""
    in_tag = source.rfind("<", 0, index) > source.rfind(">", 0, index)
    rest = source[index:]
    if in_tag:
        rest = rest[rest.find(">") + 1:]
    rest = re.sub(r"<(script|style|title)\b.*?</\1>", "", rest, flags=re.S)
    return re.sub(r"\s+", "", html.unescape(re.sub(r"<[^>]*>", "", rest)))[:count]


def txt_visible(text, start=0, stop=None, count=30):
    return re.sub(r"\s+", "", text[start:stop])[:count]


def position_check(uid, co, summary, book_id=BOOK_ID):
    """Whether an uploaded position's summary is the text at its chapterOffset (co = 0: the
    chapter start, as WeRead writes it). TXT books: UTF-16 units of the plain text."""
    if is_txt(book_id):
        text = chapter_text(uid)
        at = txt_visible(text, utf16_index(text, co))
    else:
        source = chapter_html(uid)
        at = visible_from(source, co if co > 0 else source.index("<body"))
    probe = re.sub(r"\s+", "", summary or "")[:8]
    return dict(chapterUid=uid, chapterOffset=co, summary=summary, text_at_offset=at,
                ok=bool(probe) and at.startswith(probe))


def seeded_progress(data):
    """A cloud position at a paragraph (TXT books: a line) of a chapter (skip: characters into
    it), as WeRead would store it: UTF-16 chapterOffset, 30-character summary, Web Reader percent."""
    uid, paragraph, skip = int(data["chapterUid"]), int(data["paragraph"]), int(data.get("skip", 0))
    lines = 24 if is_txt(data.get("bookId")) else 18
    chapters = chapters_of(data.get("bookId"))
    index = next((i for i, c in enumerate(chapters) if c["chapterUid"] == uid), None)
    if index is None or not 0 <= paragraph <= lines or not 0 <= skip < 60:
        raise ValueError("chapterUid of the book (1..6; long serial 1001..1120), paragraph 0 (chapter start)..18 "
                         "(TXT: 24), skip 0..59")
    words = chapters[index]["wordCount"]
    if is_txt(data.get("bookId")):
        text = chapter_text(uid)
        at = 0 if paragraph == 0 else text.index(f"　　{TXT_LINE}这是第{uid}章的第{paragraph}行") + skip
        co, before, total = utf16_len(text[:at]), len(txt_visible(text, 0, at, 10 ** 6)), len(txt_visible(text, count=10 ** 6))
        summary = txt_visible(text, at)
    else:
        source = chapter_html(uid)
        body = source.index("<body")
        co = 0 if paragraph == 0 else source.index(f"<p>{QUOTE}这是第{uid}章的第{paragraph}段") + len("<p>") + skip
        before = len(visible_from(source[:co], body, 10 ** 6)) if co else 0
        total = len(visible_from(source, body, 10 ** 6))
        summary = visible_from(source, co or body)
    read = sum(c["wordCount"] for c in chapters[:index]) + round(words * before / total)
    return dict(chapterUid=uid, chapterIdx=chapters[index]["chapterIdx"], chapterOffset=co, summary=summary,
                progress=100 * read // sum(c["wordCount"] for c in chapters), updateTime=int(time.time()))


def annotation(uid):
    source = chapter_html(uid)
    start = source.index(QUOTE)
    return dict(range=f"{start}-{start + len(QUOTE)}", markText=QUOTE, count=12, metadata=None)


def shards(text, count=3):
    """Inverse of the existing decoder; real Client still checks MD5 and decodes."""
    encoded = base64.urlsafe_b64encode(text.encode()).decode().rstrip("=")
    chars = list(encoded)
    positions = swap_positions(encoded)
    for i in range(0, len(positions), 2):
        for k in (0, 1):
            a, b = positions[i] + k, positions[i + 1] + k
            chars[a], chars[b] = chars[b], chars[a]
    body = "0" + "".join(chars)
    parts = [body[len(body) * i // count:len(body) * (i + 1) // count] for i in range(count)]
    return [hashlib.md5(part.encode()).hexdigest().upper() + part for part in parts]


def png():
    def chunk(kind, data):
        return struct.pack("!I", len(data)) + kind + data + struct.pack("!I", zlib.crc32(kind + data))
    pixels = b"".join(b"\0" + bytes((60 + y, 120, 90)) * 64 for y in range(96))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!2I5B", 64, 96, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))


def review(uid=1):
    return dict(reviewId=f"mock-review-{uid}", author={"nick": "合成读者"}, abstract=QUOTE,
                content=("这是一条合成想法，用来检查中文、换行与长文本翻页。🌿\n" * 18),
                createTime=1700000000, likesCount=7, commentsCount=2, star=90)


WRITE_PATHS = {"/web/book/addBookmark", "/web/book/removeBookmark", "/web/review/add", "/web/review/like",
               "/web/review/comment", "/web/book/markStatus", "/mp/shelf/addToShelf", "/web/review/edit",
               "/web/review/delete"}
READERS = ["林间小鹿", "TOM WOO", "防草Artemis", "一直很安静", "。深邃", "徐", "乔治", "二月八", "晚风", "山海"]
RICH_THOUGHT_COUNTS = [12, 9, 5, 3, 1, 7]
MOCK_REVIEW_STARS = [100, 100, 60, 20, 100, 60, 100, 20]  # 书评 levels: 推荐 / 一般 / 不行


def paragraph_mark(uid, paragraph, **extra):
    """A mark over the opening sentence of a paragraph (real chapter text at its range)."""
    text = f"{QUOTE}这是第{uid}章的第{paragraph}段。"
    start = chapter_html(uid).index(text)
    return dict(range=f"{start}-{start + len(text)}", markText=text, **extra)


def my_passage(uid, paragraph):
    """A passage of a chapter as WeRead locates it: UTF-16 offsets into the chapter source."""
    source, text = chapter_html(uid), f"这是第{uid}章的第{paragraph}段"
    start = utf16_len(source[:source.index(text)])
    return text, f"{start}-{start + utf16_len(text)}"


def my_marks(book_id):
    """Gateway /book/bookmarklist: the reader's own underlines made in the WeRead app."""
    updated = []
    for uid, paragraph in ((2, 4), (4, 6)) if book_id == BOOK_ID else ():
        text, span = my_passage(uid, paragraph)
        updated.append(dict(bookId=book_id, chapterUid=uid, chapterIdx=uid, markText=text, range=span,
                            bookmarkId=f"{book_id}_{uid}_{span}", type=1, createTime=1700000000 + uid))
    chapters = [dict(chapterUid=m["chapterUid"], chapterIdx=m["chapterIdx"], title=CHAPTERS[m["chapterUid"] - 1]["title"])
                for m in updated]
    return dict(synckey=1, updated=updated, removed=[], chapters=chapters, book=dict(bookId=book_id))


def my_reviews(book_id):
    """Gateway /review/list/mine: the reader's own thoughts on passages made in the WeRead app."""
    if book_id != BOOK_ID:
        return dict(reviews=[], totalCount=0, hasMore=0, synckey=0)
    text, span = my_passage(3, 8)
    review = dict(reviewId=f"{book_id}_mine_1", content="合成的想法：沿途的灯光很好看。", abstract=text,
                  chapterUid=3, chapterIdx=3, range=span, createTime=1700000300, isPrivate=1,
                  chapterName=CHAPTERS[2]["title"])
    return dict(reviews=[dict(review=review)], totalCount=1, hasMore=0, synckey=1)


def annotations(book_id, uid):
    """Underline heat map. The regression book keeps one mark per chapter (smoke contract);
    other books get six marks per chapter for the friend-thought pages."""
    if book_id == BOOK_ID:
        return [annotation(uid)]
    return [paragraph_mark(uid, p, count=p, score=100.0 - p, type=0, metadata=None) for p in (1, 4, 7, 10, 13, 16)]


def rich_reviews(uid, mark_index, mark):
    """Thoughts under one mark, in the real /book/readreviews shape (counts on the pageReview)."""
    total = RICH_THOUGHT_COUNTS[mark_index % len(RICH_THOUGHT_COUNTS)]
    page = []
    for n in range(1, total + 1):
        review_id = f"mock-review-{uid}-{mark_index * 100 + n}"
        name = READERS[(mark_index + n) % len(READERS)]
        page.append(dict(reviewId=review_id, likesCount=(total - n) * 3, commentsCount=n % 4, hotComments=[],
                         review=dict(reviewId=review_id, author=dict(name=name, nick=name), abstract=mark["markText"],
                                     range=mark["range"], chapterUid=uid, createTime=1700000000 + n * 86400,
                                     content=f"合成想法 {n}：{name}读到这里，想起了沿途的灯光和溪水。" * (1 + n % 3))))
    return dict(range=mark["range"], metadata=None, totalCount=total, hasMore=0, maxIdx=total, synckey=0,
                bookMarkCount=total * 2, pageReviews=page)


def best_bookmarks():
    """Popular highlights across chapters (at most 20 items, like the real API)."""
    marks = [paragraph_mark(uid, p, chapterUid=uid, bookmarkId=f"mock-best-{uid}-{p}",
                            totalCount=1000 - (uid * 37 + p * 53) % 900)
             for uid in range(1, len(CHAPTERS) + 1) for p in (2, 5, 8, 11, 14, 17)]
    marks.sort(key=lambda mark: mark["totalCount"], reverse=True)
    items = marks[:20]
    uids = sorted({mark["chapterUid"] for mark in items})
    chapters = [dict(bookId=BOOK_ID, chapterUid=uid, chapterIdx=uid, title=CHAPTERS[uid - 1]["title"]) for uid in uids]
    return dict(synckey=0, totalCount=len(marks), items=items, chapters=chapters)


class MockServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port=8765, log_path=None, bind="127.0.0.1"):
        address = ipaddress.IPv4Address(bind)
        if bind != "0.0.0.0" and not any(address in ipaddress.IPv4Network(network) for network in
                                          ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8")):
            raise ValueError("bind must be a LAN/loopback IPv4 address or 0.0.0.0")
        super().__init__((bind, port), Handler)
        self.lock = threading.Lock()
        self.log_path = log_path
        self.events = deque(maxlen=500)
        self.progress = {}
        self.position_checks = deque(maxlen=50)
        # Reading time per book, credited like the real server (see test_reading_time_rules).
        self.reading_time = {}
        self.last_reading_report = None
        self.control = dict(delay=0, match="", status=503, times=0,
                            empty_shelf=False, empty_annotations=False, captcha=False, mp_shelf=False,
                            eink_expire=0, eink_decline=False, mp_verify=False, eink_revoked=False,
                            long_book=False, web_expire=0)
        self.bookmarks = {}
        self.reviews = {}
        self.finished = set()
        self.shelf_added = set()
        self.write_seq = 0
        self.reset_eink()

    def reset_eink(self):
        """墨水屏客户端授权 state: QR polls, issued WeChat codes and refresh tokens, rewards."""
        self.eink = dict(seq=0, polls={}, codes=set(), refresh=set(), rewards=initial_rewards())
        self.shelf_removed = set()  # 移出书架 (e-ink /shelf/delete)

    def wechat(self, host, path, query, control):
        """WeChat's open-platform QR login for the e-ink client: a QR id, then a long poll that
        answers 408 (waiting), 404 (scanned) and 405 with a code (confirmed) on the third poll."""
        if host == "open.weixin.qq.com" and path == "/connect/sdk/qrconnect":
            if query.get("appid", [""])[0] != EINK_APP_ID or not query.get("signature"):
                return 200, dict(errcode=-1)
            with self.lock:
                self.eink["seq"] += 1
                uuid = "mock-uuid-%d" % self.eink["seq"]
                self.eink["polls"][uuid] = 0
            return 200, dict(errcode=0, uuid=uuid, appname="微信读书", qrcode="")
        if host == "long.open.weixin.qq.com" and path == "/connect/l/qrconnect":
            uuid = query.get("uuid", [""])[0]
            with self.lock:
                if uuid not in self.eink["polls"]:
                    return 200, dict(wx_errcode=402, wx_code="")
                if control["eink_decline"]:
                    return 200, dict(wx_errcode=403, wx_code="")
                self.eink["polls"][uuid] += 1
                count = self.eink["polls"][uuid]
                if count >= 3:
                    code = "mock-wx-code-" + uuid
                    self.eink["codes"].add(code)
                    return 200, dict(wx_errcode=405, wx_code=code)
            return 200, dict(wx_errcode=408 if count == 1 else 404, wx_code="")
        raise LookupError("route is not implemented")

    def eink_login(self, data):
        """POST /login: the signature is sha256(timestamp + deviceId + random); a WeChat code or a
        refresh token issued here gives new tokens for the mock account (vid 900000). An unknown
        refresh token, or any while the authorization is revoked (control eink_revoked), is refused
        as the real service does: HTTP 401 errcode -2013 鉴权失败. A new scan ends the revocation."""
        signed = ("%s%s%s" % (data.get("timestamp"), data.get("deviceId"), data.get("random"))).encode()
        if data.get("signature") != hashlib.sha256(signed).hexdigest():
            return 200, dict(errCode=-1, errMsg="signature mismatch")
        with self.lock:
            if data.get("code") in self.eink["codes"]:
                self.eink["codes"].discard(data["code"])
                self.control["eink_revoked"] = False
            elif self.control["eink_revoked"] or data.get("refreshToken") not in self.eink["refresh"]:
                return 401, dict(errcode=-2013, errlog="mock", errmsg="鉴权失败")
            self.eink["seq"] += 1
            token = "mock-eink-token-%d" % self.eink["seq"]
            refresh = data.get("refreshToken") or "mock-eink-refresh-%d" % self.eink["seq"]
            self.eink["refresh"].add(refresh)
        return 200, dict(vid=900000, accessToken=token, refreshToken=refresh, user=dict(name="合成测试账号"))

    def weekly_exchange(self, data):
        """POST /weekly/exchange: isExchangeAward 0 reads the week's tiers, 1 claims one choice."""
        with self.lock:
            if self.control["eink_expire"] > 0:
                self.control["eink_expire"] -= 1
                return dict(errCode=-2012, errMsg="登录超时")
            rewards = self.eink["rewards"]
            if int(data.get("isExchangeAward") or 0) != 1:
                return json.loads(json.dumps(rewards))
            level, kind = int(data.get("awardLevelId") or 0), int(data.get("awardChoiceType") or 0)
            for tier in rewards["readtimeAwards"] + rewards["readdayAwards"]:
                if tier["awardLevelId"] == level:
                    if tier["awardStatus"] != 1 or not any(c["choiceType"] == kind and c["canChoice"]
                                                           for c in tier["awardChoices"]):
                        return dict(errCode=-1, errMsg="不能领取")
                    tier.update(awardStatus=2, awardChooseType=kind, awardStatusDesc="已领取")
                    return dict(succ=1)
            return dict(errCode=-1, errMsg="unknown reward")

    def eink_reading_time(self, data):
        """POST /book/batchUploadProgress: offline reading time in hour buckets, signed like the
        app (scripts/verify_eink_readtime.py); time only (no position). Credited in full."""
        from verify_eink_readtime import DEFAULT_GUEST_TOKEN, sign
        stamp, nonce = data.get("timestamp"), data.get("random")
        outer = hashlib.sha256(("%d%s%d" % (stamp, EINK_CONFIG_TOKEN, nonce)).encode()).hexdigest()
        books = data.get("books") or []
        if data.get("signature") != outer or not books:
            return dict(errCode=-1, errMsg="bad batch signature")
        now = time.time()
        for book in books:
            hours = book.get("hours") or []
            if "chapterUid" in book or "chapterOffset" in book or not hours:
                return dict(errCode=-1, errMsg="time only")
            if any(h["startOfHour"] % 3600 or not 0 < h["readingTime"] <= 3600 or h["startOfHour"] > now
                   for h in hours) or sum(h["readingTime"] for h in hours) != book.get("readingTime"):
                return dict(errCode=-1, errMsg="bad hours")
            parts = ["900000", book["deviceId"], book["appId"], book["bookId"], str(book["risk"]),
                     book["recordCreateTimeZone"], str(book["readingTime"]), "0"]
            parts += ["%d_%s_%d_%d" % (h["startOfHour"], h["timeZone"], h["readingTime"], h["ttsTime"]) for h in hours]
            expected = sign([DEFAULT_GUEST_TOKEN, str(book["random"]), str(book["timestamp"]), "_".join(parts)])
            if book.get("signature") != expected:
                return dict(errCode=-1, errMsg="bad book signature")
        with self.lock:
            for book in books:
                self.reading_time[book["bookId"]] = self.reading_time.get(book["bookId"], 0) + book["readingTime"]
        return dict(succ=1)

    def eink_articles(self, path, query):
        """微信文章 reads: /config (mpBookGranted), /mp/list (paged by maxIdx), /review/single."""
        if path == "/config":
            return dict(accountsets=dict(mpBookGranted=True), synckey=1)
        if path == "/review/single":
            article = ARTICLES_BY_ID[query["reviewId"][0]]
            info = dict(doc_url=f"http://{ARTICLE_HOST}/s/{article['reviewId']}", inner=0,
                        payType=2 if article["title"].startswith("付费") else 0,
                        title=article["title"], mp_name=article["account"], content=article["title"][:16])
            return dict(reviewId=article["reviewId"], review=dict(reviewId=article["reviewId"], type=16, mpInfo=info),
                        synckey=1)
        kind, count = int(query["listType"][0]), int(query.get("count", ["50"])[0])
        cursor = int(query["maxIdx"][0]) if "maxIdx" in query else None
        if kind == 2:
            start = cursor or 0
            page = FOLLOWED_FEED[start:start + count]
            return dict(lists=[dict(idx=start + n + 1, bookId=a["reviewId"].rsplit("_art", 1)[0], account=a["account"],
                                    mpavatar=a["avatar"], reviewId=a["reviewId"], title=a["title"], type=0, fromWechat=1,
                                    url=f"http://{ARTICLE_HOST}/s/{a['reviewId']}", thumbUrl="", key=a["reviewId"],
                                    updateTime=1795000000)
                               for n, a in enumerate(page)],
                        hasMore=1 if start + count < len(FOLLOWED_FEED) else 0, synckey=1)
        if "count" not in query:
            # Like the real service (2026-12-01): without a count, the whole 文章收藏 whatever
            # listType says, oldest saved first and without idx.
            whole = [{k: v for k, v in a.items() if k != "idx"} for a in reversed(ARTICLES[0])]
            return dict(lists=whole, removed=[], removedKeys=[], synckey=1)
        rest = [a for a in ARTICLES[kind] if cursor is None or a["idx"] < cursor]
        return dict(lists=rest[:count], continueFlag=1 if len(rest) > count else 0, synckey=1)

    def record(self, event):
        with self.lock:
            self.events.append(event)
            if self.log_path:
                with self.log_path.open("a") as out:
                    out.write(json.dumps(event, ensure_ascii=False) + "\n")

    def route(self, method, target, data):
        url = urlsplit(target)
        path = url.path
        if url.hostname not in {"weread.qq.com", "i.weread.qq.com", ARTICLE_HOST} | WECHAT_HOSTS:
            raise LookupError("host is not implemented")
        query = parse_qs(url.query)
        api = data.get("api_name", "") if path == "/api/agent/gateway" else ""
        with self.lock:
            control = self.control.copy()
            matches = not control["match"] or control["match"] in (api or path)
            fail = matches and control["times"] != 0
            if fail and control["times"] > 0:
                self.control["times"] -= 1
        if matches:
            time.sleep(control["delay"])
        if fail:
            return control["status"], dict(errcode=-1, errmsg="Injected mock failure")

        if url.hostname in WECHAT_HOSTS:
            return self.wechat(url.hostname, path, query, control)
        if url.hostname == ARTICLE_HOST and method == "GET" and path.startswith("/s/"):
            return 200, article_page(ARTICLES_BY_ID[path[3:]])
        # A revoked e-ink authorization; the official gateway (/api/, API key) is not affected.
        if (url.hostname == "i.weread.qq.com" and path not in ("/wxticket", "/login") and not path.startswith("/api/")
                and control["eink_revoked"]):
            return 401, dict(errcode=-2012, errlog="mock", errmsg="登录超时")
        if url.hostname == "i.weread.qq.com" and method == "GET" and path == "/config" and "token" in query:
            return 200, dict(token=EINK_CONFIG_TOKEN, timestamp=int(time.time()))
        if url.hostname == "i.weread.qq.com" and method == "GET" and path == "/feature":
            return 200, dict(feature=dict(show_ai=1, mp_reader=1), synckey=1)  # no guest_token, like the service
        if url.hostname == "i.weread.qq.com" and method == "POST" and path == "/book/batchUploadProgress":
            return 200, self.eink_reading_time(data)
        if url.hostname == "i.weread.qq.com" and method == "GET" and path in ("/config", "/mp/list", "/review/single"):
            return 200, self.eink_articles(path, query)
        if url.hostname == "i.weread.qq.com" and method == "GET" and path == "/mp/chapters":
            if control["mp_verify"]:
                return 499, dict(errcode=-2041, errlog="mock", errmsg="-2041")
            book_id = query["bookId"][0]
            articles = ACCOUNT_ARTICLES[book_id]
            offset, count = int(query.get("offset", ["0"])[0]), int(query.get("count", ["20"])[0])

            def info(a):
                if book_id in FOLLOWED_IDS:
                    return dict(title=a["title"], pic_url="", payType=0)
                return dict(title=a["title"], mp_name=a["account"], doc_url=f"http://{ARTICLE_HOST}/s/{a['reviewId']}",
                            payType=0, inner=0, time=a["createTime"], content=a["title"][:16])
            return 200, dict(data=[dict(reviewId=a["reviewId"], createTime=a["createTime"], mpInfo=info(a))
                                   for a in articles[offset:offset + count]], clearAll=1 if offset == 0 else 0, synckey=1)
        if url.hostname == "i.weread.qq.com" and path == "/wxticket" and method == "GET":
            return 200, dict(signature="mock-ticket-signature", timeStamp=str(int(time.time())), expires_in=7200)
        if url.hostname == "i.weread.qq.com" and path == "/login" and method == "POST":
            return self.eink_login(data)
        if url.hostname == "i.weread.qq.com" and path == "/weekly/exchange" and method == "POST":
            return 200, self.weekly_exchange(data)
        if url.hostname == "i.weread.qq.com" and path == "/shelf/delete" and method == "POST":
            ids = [str(i) for i in data.get("bookIds") or []]
            known = {b["bookId"] for b in ALL_BOOKS}
            if not ids or any(i not in known for i in ids):
                return 200, dict(errCode=-1, errMsg="unknown book")
            with self.lock:
                self.shelf_removed.update(ids)
                self.shelf_added.difference_update(ids)
            return 200, dict(succ=1)
        # 一次扫码登录 reads the account name and the Skills API key with the web session made from
        # the e-ink token (as the web QR login does with its own session).
        if url.hostname == "weread.qq.com" and path == "/api/userInfo" and method == "GET":
            return 200, dict(name="合成测试账号", vid=900000)
        if url.hostname == "weread.qq.com" and path == "/api/skills/apikeyGet" and method == "GET":
            return 200, dict(apikey="mock-api-key", created_at=1795800000, last_used_at=1795800000)
        # An expired web session (control web_expire: that many web reads answer 登录超时).
        if url.hostname == "weread.qq.com" and path.startswith("/web/"):
            with self.lock:
                expired = self.control["web_expire"] > 0
                if expired:
                    self.control["web_expire"] -= 1
            if expired:
                return 200, dict(errCode=-2012, errMsg="登录超时")
        if path == "/web/mp/content" and method == "GET" and query.get("reviewId", [""])[0] in ARTICLES_BY_ID:
            return 200, article_page(ARTICLES_BY_ID[query["reviewId"][0]])
        book_id = str(data.get("bookId") or query.get("bookId", [BOOK_ID])[0])
        if path == "/api/agent/gateway" and method == "POST":
            if api in {"/book/info", "/book/getprogress", "/book/readinfo", "/review/list", "/book/underlines", "/book/readreviews",
                       "/book/bestbookmarks"}:
                if "bookId" not in data or not any(b["bookId"] == book_id for b in READABLE_BOOKS):
                    raise ValueError("missing or unknown bookId")
            if api == "/book/bestbookmarks":
                return 200, best_bookmarks()
            if api == "/book/bookmarklist":
                return 200, my_marks(book_id)
            if api == "/review/list/mine":
                return 200, my_reviews(str(data.get("bookid") or ""))
            if api == "/shelf/sync":
                with self.lock:
                    shelf = [b for b in BOOKS if b["bookId"] not in self.shelf_removed]
                    shelf += [b for b in STORE_BOOKS if b["bookId"] in self.shelf_added]
                    shelf += MP_BOOKS if control["mp_shelf"] else []
                    shelf += LONG_BOOKS if control["long_book"] else []
                    books = [dict(b, finishReading=1 if b["bookId"] in self.finished else 0) for b in shelf]
                return 200, dict(books=[] if control["empty_shelf"] else books, archive=[
                    dict(archiveId=1, name="旅途", bookIds=[b["bookId"] for b in BOOKS[:15]]),
                    dict(archiveId=2, name="待读", bookIds=[b["bookId"] for b in BOOKS[15:]]),
                    dict(archiveId=3, name="空分组", bookIds=[])])
            if api == "/book/info":
                return 200, next(b for b in READABLE_BOOKS if b["bookId"] == book_id)
            if api == "/book/recommend":
                offset, count = int(data.get("maxIdx", 0)), int(data.get("count", 6))
                pool = ALL_BOOKS[1:]
                picks = [pool[(offset + i) % len(pool)] for i in range(count)]
                return 200, dict(books=[dict(bookInfo=b, reason="根据你的阅读推荐") for b in picks])
            if api == "/user":
                return 200, dict(name="合成测试账号", avatar="https://weread.qq.com/mock/cover.png", signature="")
            if api == "/readdata/detail":
                return 200, read_detail(data.get("mode", "weekly"), int(data.get("baseTime") or time.time()))
            if api == "/store/search":
                keyword = data.get("keyword", "")
                found = [b for b in ALL_BOOKS if keyword in b["title"] or keyword in b["author"]]
                if data.get("categoryId") is not None:
                    # 分类内搜索: the undocumented categoryId keeps one category's books.
                    title = MOCK_CATEGORIES.get(top_category(data["categoryId"]))
                    found = [b for b in found if b.get("category") == title]
                # Real paging: maxIdx results are skipped and every book of the page carries
                # searchIdx = maxIdx + 1 (the service's default page is 15 books).
                offset, count = int(data.get("maxIdx") or 0), int(data.get("count") or 15)
                page = found[offset:offset + count]
                return 200, dict(hasMore=1 if offset + count < len(found) else 0, results=[dict(
                    scope=int(data.get("scope", 10)), books=[dict(bookInfo=b, searchIdx=offset + 1) for b in page])])
            if api == "/book/getprogress":
                return 200, self.get_progress(book_id)
            if api == "/book/readinfo":
                with self.lock:
                    seconds = self.reading_time.get(book_id, 0)
                return 200, dict(readingTime=seconds, readingProgress=self.get_progress(book_id)["book"]["progress"],
                                 totalReadDay=1, markedStatus=2, finishedBookCount=0, readingBookCount=1)
            if api == "/review/list":
                # Real shape: the counts sit next to the inner review, filtered by level
                # (reviewListType 0 all, 1 推荐, 4 一般, 2 不行).
                wanted = {1: 100, 4: 60, 2: 20}.get(int(data.get("reviewListType", 1)))
                reviews = [dict(idx=i, review=dict(
                    reviewId=f"mock-book-review-{i}", likesCount=(i * 37) % 500, commentsCount=i % 4,
                    review=dict(reviewId=f"mock-book-review-{i}", author={"nick": READERS[i % len(READERS)]},
                                content=f"合成书评 {i}：{QUOTE}" * (1 + i % 3), createTime=1700000000 + i * 86400,
                                star=star)))
                    for i, star in enumerate(MOCK_REVIEW_STARS, 1) if wanted in (None, star)]
                return 200, dict(reviewsCnt=len(reviews), reviewsHasMore=0, reviews=reviews)
            if api in {"/book/underlines", "/book/readreviews"}:
                uid = int(data["chapterUid"])
                if not any(c["chapterUid"] == uid for c in ALL_CHAPTERS):
                    raise ValueError("unknown chapterUid")
                # The long serial has no underlines or thoughts.
                marks = [] if book_id == LONG_BOOK_ID else annotations(book_id, uid)
                if api == "/book/underlines":
                    return 200, dict(chapterUid=uid, underlines=[] if control["empty_annotations"] else marks)
                if control["empty_annotations"]:
                    return 200, dict(reviews=[])
                if book_id == BOOK_ID:  # regression book: unchanged single thought per mark
                    return 200, dict(reviews=[
                        dict(range=item["range"], metadata=None, totalCount=1, hasMore=0, maxIdx=1, synckey=0,
                             pageReviews=[dict(review=review(uid))])
                        for item in data.get("reviews", []) if item["range"] == marks[0]["range"]])
                by_range = {mark["range"]: index for index, mark in enumerate(marks)}
                return 200, dict(bookId=book_id, chapterUid=uid, reviews=[
                    rich_reviews(uid, by_range[item["range"]], marks[by_range[item["range"]]])
                    for item in data.get("reviews", []) if item["range"] in by_range])
        if path.startswith("/web/reader/") and method == "GET":
            encoded = path.rsplit("/", 1)[1].split("k")
            book = next(b for b in READABLE_BOOKS if weread_e(b["bookId"]) == encoded[0])
            first = chapters_of(book["bookId"])[0]
            chapter = next((c for c in ALL_CHAPTERS if len(encoded) > 1 and weread_e(c["chapterUid"]) == encoded[1]), first)
            state = dict(reader=dict(bookInfo=book, psvts="mock-session", pclts="mock-clock",
                                     currentChapter=chapter, progress=self.get_progress(book["bookId"])))
            return 200, "<script>window.__INITIAL_STATE__=" + json.dumps(state, ensure_ascii=False) + ";(function(){})();</script>"
        if path == "/web/book/chapterInfos" and method == "POST":
            if not isinstance(data.get("bookIds"), list) or not data["bookIds"] or any(
                not any(b["bookId"] == str(book_id) for b in READABLE_BOOKS) for book_id in data["bookIds"]
            ):
                raise ValueError("missing or unknown bookIds")
            return 200, dict(data=[dict(bookId=str(b), updated=chapters_of(b)) for b in data["bookIds"]])
        if path.startswith("/web/book/chapter/") and method == "POST":
            if not any(weread_e(b["bookId"]) == data.get("b") for b in READABLE_BOOKS):
                raise ValueError("unknown encoded book")
            uid = next(c["chapterUid"] for c in ALL_CHAPTERS if weread_e(c["chapterUid"]) == data["c"])
            part = path.rsplit("/", 1)[1]
            if part == "e_2":
                return 200, shards("p { line-height: 1.5; } img { max-width: 100%; }", 1)[0]
            if data.get("b") == weread_e(TXT_BOOK_ID):
                if part == "e_0":
                    return 200, dict(bookId=TXT_BOOK_ID, chapterUid=uid, format="txt")
                if part in {"t_0", "t_1"}:
                    return 200, shards(chapter_text(uid), 2)[["t_0", "t_1"].index(part)]
            elif part in {"e_0", "e_1", "e_3"}:
                return 200, shards(chapter_html(uid))[["e_0", "e_1", "e_3"].index(part)]
        if path == "/web/review/single" and method == "GET":
            review_id = query.get("reviewId", ["mock-review-1"])[0]
            comments = [dict(commentId=f"mock-comment-{i}", reviewId=review_id, content=f"合成回复 {i}：我也有同感。" * i,
                             author={"nick": "测试读者", "name": READERS[i % len(READERS)]}, createTime=1700000000 + i)
                        for i in range(1, 6)]
            return 200, dict(review=dict(review(), reviewId=review_id, book=dict(bookId=BOOK_ID, title=BOOKS[0]["title"])),
                             comments=comments, commentsHasMore=0, commentsCount=len(comments), likesCount=7,
                             likes=[], hotComments=[])
        if path == "/web/book/getProgress" and method == "GET":
            return 200, self.get_progress(book_id)
        if path == "/web/book/read" and method == "POST":
            book_id = next(b["bookId"] for b in READABLE_BOOKS if weread_e(b["bookId"]) == data["b"])
            uid = next(c["chapterUid"] for c in ALL_CHAPTERS if weread_e(c["chapterUid"]) == data["c"])
            check = position_check(uid, int(data["co"]), data.get("sm", ""), book_id)
            with self.lock:
                self.progress[book_id] = dict(chapterUid=uid, chapterIdx=data["ci"],
                                              chapterOffset=data["co"], progress=data["pr"], summary=data.get("sm", ""))
                self.position_checks.append(dict(check, bookId=book_id, progress=data["pr"]))
                if "rt" in data:
                    self.credit_reading_time(book_id, int(data["rt"]))
            return 200, dict(succ=1)
        if path in WRITE_PATHS and method == "POST":
            if control["captcha"]:
                return 200, dict(errCode=-2041, errMsg="需要验证")
            return 200, self.write(path, data)
        if path == "/web/book/bookmarklist" and method == "GET":
            with self.lock:
                updated = [b for b in self.bookmarks.values() if b["bookId"] == book_id]
            return 200, dict(synckey=self.write_seq, updated=updated, removed=[], chapters=[])
        if path == "/web/ai/proxy" and method == "POST":
            return 200, self.ai_proxy(data.get("path"), data.get("params") or {})
        if path == "/web/pay/balance" and method == "POST":
            # 账户 (real shape): balance is the coins of `pf`, peerBalance the other platform's.
            android = data.get("pf") == "android_html"
            coins = MOCK_ANDROID_COINS
            return 200, dict(balance=coins if android else 0, giftBalance=coins if android else 0,
                             peerBalance=0 if android else coins, peerGiftBalance=0 if android else coins,
                             isPromoting=0, paperBalance=0)
        if path == "/web/pay/memberCardSummary" and method == "GET":
            # Ends on the last second of the day 17 days from now (China time), as on the service.
            now = int(time.time())
            day_end = (now + 8 * 3600) // 86400 * 86400 + 86400 - 1 - 8 * 3600
            expires = day_end + 17 * 86400
            return 200, dict(expiredTime=expires, remainTime=expires - now, timestamp=now, expired=0,
                             isPaying=1, permanent=0, payingRemainTime=expires - now)
        if path in {"/mock/cover.png", "/mock/illustration.png"} and method == "GET":
            return 200, png()
        raise LookupError("route is not implemented")

    def write(self, path, data):
        """Highlights, thoughts, likes and comments, kept in memory. A highlight's range must
        cover its (Base64) markText in the chapter HTML, ignoring tags and whitespace."""
        with self.lock:
            self.write_seq += 1
            seq = self.write_seq
            if path == "/web/book/addBookmark":
                uid = int(data["chapterUid"])
                text = base64.b64decode(data["markText"]).decode()
                if int(data.get("type", 1)) == 0:  # page bookmark: range is the start offset only
                    begin = int(data["range"])
                    following = re.sub(r"\s+", "", re.sub(r"<[^>]*>", "", chapter_html(uid)[begin:]))
                    if not following.startswith(re.sub(r"\s+", "", text)[:20]):
                        return dict(errCode=-1, errMsg="page text does not start at range")
                else:
                    begin, end = map(int, str(data["range"]).split("-"))
                    covered = re.sub(r"<[^>]*>", "", chapter_html(uid)[begin:end])
                    if re.sub(r"\s+", "", covered) != re.sub(r"\s+", "", text):
                        return dict(errCode=-1, errMsg="range does not cover markText")
                bookmark_id = f"mock-bm-{seq}"
                self.bookmarks[bookmark_id] = dict(data, bookmarkId=bookmark_id, markText=text,
                                                   createTime=1700000000 + seq)
                return dict(bookmarkId=bookmark_id)
            if path == "/web/book/removeBookmark":
                if self.bookmarks.pop(data.get("bookmarkId"), None) is None:
                    return dict(errCode=-1, errMsg="no such bookmark")
                return dict(succ=1)
            if path == "/web/review/add":
                if not data.get("bookId") or not str(data.get("content", "")).strip():
                    return dict(errCode=-1, errMsg="content required")
                review_id = f"mock-review-new-{seq}"
                self.reviews[review_id] = dict(data, reviewId=review_id, likes=0, comments=[])
                return dict(reviewId=review_id)
            if path == "/web/review/edit":
                review = self.reviews.get(data.get("reviewId"))
                if review is None or not str(data.get("content", "")).strip():
                    return dict(errCode=-1, errMsg="unknown review or empty content")
                review.update(content=data["content"], isPrivate=data.get("isPrivate", review.get("isPrivate")))
                return dict(succ=1)
            if path == "/web/review/delete":
                if self.reviews.pop(data.get("reviewId"), None) is None:
                    return dict(errCode=-1, errMsg="no such review")
                return dict(succ=1)
            if path == "/web/book/markStatus":
                if data.get("isCancel"):
                    self.finished.discard(str(data["bookId"]))
                else:
                    self.finished.add(str(data["bookId"]))
                return dict(succ=1)
            if path == "/mp/shelf/addToShelf":
                ids = [str(book_id) for book_id in data.get("bookIds") or []]
                if not ids or any(not any(b["bookId"] == book_id for b in ALL_BOOKS) for book_id in ids):
                    return dict(errCode=-1, errMsg="unknown bookIds")
                self.shelf_added.update(ids)
                return dict(succ=1)
            if path == "/web/review/like":
                review = self.reviews.setdefault(data["reviewId"], dict(likes=0, comments=[]))
                review["likes"] += -1 if data.get("isUnlike") else 1
                return dict(succ=1)
            if path == "/web/review/comment":
                if not str(data.get("content", "")).strip():
                    return dict(errCode=-1, errMsg="content required")
                review = self.reviews.setdefault(data["reviewId"], dict(likes=0, comments=[]))
                review["comments"].append(data["content"])
                return dict(commentId=f"mock-comment-new-{seq}")
        raise LookupError("route is not implemented")

    def ai_proxy(self, cgi, params):
        """AI 问书 through /web/ai/proxy: suggestions, and a two-step polled answer.
        Like the real proxy, the CGI response is returned unwrapped (verified for /ai/chat/suggest)."""
        if cgi == "/ai/chat/suggest":
            questions = ["这段话想表达什么？", "作者为什么这样写？"]
            return dict(dropOldMsgs=1, prompts=[], questions=questions,
                        questionHints=[dict(question=q, hints="") for q in questions])
        if cgi != "/ai/chatv2":
            raise LookupError("route is not implemented")
        query = str(params.get("query", ""))
        answer = f"合成 AI 回答：关于“{query}”，这段文字描写了沿途的风景与心情。"
        if "详细" in query:  # long Markdown answer: exercises scrolling and plain-text cleanup
            points = "\n".join(f"- 第 {n} 点：**沿途**的灯光、溪水和陌生人的问候，都在提醒读者放慢脚步。"
                               for n in range(1, 9))
            answer = f"### 合成 AI 详细回答\n关于“{query}”，可以从几个方面理解：\n{points}\n\n" + answer * 3
        first_poll = not params.get("session_id")
        return dict(errcode=0, chatid="mock-chat", session_id="mock-session", query=query,
                    result=dict(text=answer[:10] if first_poll else answer, has_more=first_poll),
                    thinking_result=dict(text="", has_more=False), request_interval=200)

    def credit_reading_time(self, book_id, rt):
        """At most 60 seconds per report (more is not counted at all), and no more than the time since
        the previous report. Called with the lock held."""
        if not 0 <= rt <= 60:
            return 0
        now = time.time()
        credit = rt if self.last_reading_report is None else min(rt, max(0, int(now - self.last_reading_report)))
        self.last_reading_report = now
        self.reading_time[book_id] = self.reading_time.get(book_id, 0) + credit
        return credit

    def get_progress(self, book_id):
        with self.lock:
            first = chapters_of(book_id)[0]["chapterUid"]
            return dict(book=self.progress.get(book_id, dict(chapterUid=first, chapterIdx=1,
                                                             chapterOffset=0, progress=0, summary="" )).copy())


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass  # Structured log below deliberately excludes credentials and headers.

    def do_GET(self):
        self.handle_request()

    def do_POST(self):
        self.handle_request()

    def handle_request(self):
        target = self.path
        data = {}
        try:
            size = int(self.headers.get("Content-Length", 0))
            if not 0 <= size <= 1024 * 1024:
                raise ValueError("request too large")
            data = json.loads(self.rfile.read(size)) if size else {}
            if not isinstance(data, dict):
                data = {}
                raise ValueError("request JSON must be an object")
            path = urlsplit(self.path)
            if path.path == "/health" and self.command == "GET":
                status, result = 200, dict(service="weread-mock", fixture_version=1)
            elif path.path == "/__state" and self.command == "GET":
                with self.server.lock:
                    status, result = 200, dict(control=self.server.control.copy(), requests=list(self.server.events),
                                               progress=self.server.progress.copy(),
                                               position_checks=list(self.server.position_checks))
            elif path.path == "/__progress" and self.command == "POST":
                book_id = str(data.get("bookId") or BOOK_ID)
                if book_id not in {b["bookId"] for b in READABLE_BOOKS}:
                    raise ValueError("unknown book")
                progress = seeded_progress(data)
                with self.server.lock:
                    self.server.progress[book_id] = progress
                status, result = 200, dict(ok=True, progress=progress)
            elif path.path == "/__control" and self.command == "POST":
                self.set_control(data)
                status, result = 200, dict(ok=True)
            elif path.path == "/__eink" and self.command == "POST":
                if data.get("reset") is True:
                    with self.server.lock:
                        self.server.reset_eink()
                status, result = 200, dict(ok=True)
            else:
                if path.path == "/__proxy":
                    target = parse_qs(path.query)["url"][0]
                else:
                    target = "https://weread.qq.com" + self.path
                status, result = self.server.route(self.command, target, data)
        except (ValueError, KeyError, TypeError, StopIteration) as exc:
            status, result = 400, dict(errcode=-1, errmsg="Invalid mock request: " + str(exc))
        except LookupError as exc:
            status, result = 501, dict(errcode=-1, errmsg="Unimplemented mock route: " + str(exc))
        try:
            parsed = urlsplit(target)
        except ValueError:
            parsed = urlsplit("")
        self.server.record(dict(method=self.command, host=parsed.hostname, path=parsed.path,
                                api=data.get("api_name"), book=data.get("bookId"), chapter=data.get("chapterUid"),
                                encoded_chapter=data.get("c"), status=status))
        if isinstance(result, bytes):
            content_type, body = "image/png", result
        elif isinstance(result, str):
            content_type, body = "text/plain; charset=utf-8", result.encode()
        else:
            content_type, body = "application/json", json.dumps(result, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass  # Expected when the real downloader cancels a delayed request.

    def set_control(self, data):
        with self.server.lock:
            candidate = self.server.control | data
            if set(candidate) != set(self.server.control):
                raise ValueError("unknown control key")
            if type(candidate["delay"]) not in (float, int) or not 0 <= candidate["delay"] <= 60:
                raise ValueError("delay must be 0..60 seconds")
            if type(candidate["times"]) is not int or candidate["times"] < -1:
                raise ValueError("times must be -1 (always) or a non-negative integer")
            if type(candidate["status"]) is not int or not 400 <= candidate["status"] <= 599:
                raise ValueError("status must be 400..599")
            if not isinstance(candidate["match"], str):
                raise ValueError("match must be a string")
            for key in ("empty_shelf", "empty_annotations", "captcha", "mp_shelf", "eink_decline", "mp_verify",
                        "eink_revoked"):
                if type(candidate[key]) is not bool:
                    raise ValueError(key + " must be boolean")
            for key in ("eink_expire", "web_expire"):
                if type(candidate[key]) is not int or candidate[key] < 0:
                    raise ValueError(key + " must be a non-negative integer")
            self.server.control = candidate


def prepare(run_dir, runtime, port):
    """Fresh directory only: never read or overwrite the user's KOReader profile."""
    if not (runtime / "luajit").is_file() or not (runtime / "reader.lua").is_file():
        raise ValueError("--koreader must point to the built runtime containing luajit and reader.lua")
    if (runtime / "plugins/airead.koplugin").exists() or (runtime / "plugins/airead.koplugin").is_symlink():
        raise ValueError("remove the duplicate runtime/plugins/airead.koplugin installation first")
    run_dir.mkdir(parents=True, exist_ok=False)
    profile = run_dir / "profile"
    for name in ("settings", "plugins"):
        (profile / name).mkdir(parents=True)
    (run_dir / "books").mkdir()
    (run_dir / "evidence").mkdir()
    archive = run_dir / "candidate.zip"
    subprocess.run(["bash", str(REPO / "scripts/package_release.sh"), str(archive)], check=True)
    with zipfile.ZipFile(archive) as package:
        package.extractall(profile / "plugins")
    (run_dir / "evidence/package.sha256").write_text(hashlib.sha256(archive.read_bytes()).hexdigest() + "  candidate.zip\n")
    (run_dir / "evidence/build.json").write_text(json.dumps(dict(
        fixture_version=1, plugin_sha=subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip(),
        workspace_status=subprocess.check_output(["git", "status", "--short"], cwd=REPO, text=True),
        runtime=str(runtime), ko_home=str(profile),
    ), ensure_ascii=False, indent=2) + "\n")
    (profile / "settings.reader.lua").write_text('return { language = "zh_CN", color_rendering = false, auto_save_settings_interval_minutes = 0 }\n')
    (profile / "settings/airead-environment.lua").write_text(
        f'return {{ enabled = true, host = "127.0.0.1", port = {port} }}\n')
    (run_dir / "books/开始测试.html").write_text('<html><head><meta charset="utf-8"/></head><body><h1>本地微信读书测试</h1><p>按 F1 → 工具 → 微信读书 → 我的书架。</p></body></html>')
    bootstrap = profile / "launch.lua"
    bootstrap.write_text('require("setupkoenv")\ndofile("reader.lua")\n')
    launcher = run_dir / "launch.command"
    launcher.write_text("#!/bin/sh\nset -eu\n" + "\n".join(f"export {key}={shlex.quote(str(value))}" for key, value in {
        "KO_HOME": profile,
        "EMULATE_READER": 1, "EMULATE_READER_W": 600, "EMULATE_READER_H": 800, "EMULATE_READER_DPI": 167,
    }.items()) + f"\ncd {shlex.quote(str(runtime))}\nexec ./luajit {shlex.quote(str(bootstrap))} {shlex.quote(str(run_dir / 'books'))} > {shlex.quote(str(run_dir / 'evidence/runtime.log'))} 2>&1\n")
    launcher.chmod(0o755)
    app = run_dir / "WeReadMock.app/Contents"
    (app / "MacOS").mkdir(parents=True)
    shutil.copyfile(launcher, app / "MacOS/WeReadMock")
    (app / "MacOS/WeReadMock").chmod(0o755)
    (app / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleExecutable="WeReadMock", CFBundleIdentifier="local.weread.mock", CFBundleName="WeRead Mock", CFBundlePackageType="APPL", NSHighResolutionCapable=True)))
    return launcher


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--bind", default="127.0.0.1", help="listen address; use 0.0.0.0 for Kindle on the same LAN")
    parser.add_argument("--run-dir", type=Path, help="create a NEW isolated candidate installation")
    parser.add_argument("--koreader", type=Path, help="built KOReader runtime directory (not source root)")
    parser.add_argument("--log", type=Path, help="JSONL request log, without headers or private data")
    parser.add_argument("--smoke", action="store_true", help="run real KOReader offscreen smoke, save evidence, then exit")
    args = parser.parse_args()
    if bool(args.run_dir) != bool(args.koreader):
        parser.error("--run-dir and --koreader must be provided together")
    if args.smoke and not args.run_dir:
        parser.error("--smoke requires a fresh --run-dir and --koreader")
    if args.run_dir and args.bind not in ("127.0.0.1", "0.0.0.0"):
        parser.error("local launcher requires --bind 127.0.0.1 or 0.0.0.0; use --bind LAN_IP without --run-dir for a device-only server")
    server = MockServer(args.port, args.log, args.bind)
    if args.run_dir:
        args.run_dir = args.run_dir.resolve()
        launcher = prepare(args.run_dir, args.koreader.resolve(), server.server_port)
        server.log_path = args.run_dir / "evidence/requests.jsonl"
        print(f"Launch: {launcher}", flush=True)
    print(f"Mock server: http://{args.bind}:{server.server_port} (Ctrl-C to stop)", flush=True)
    if args.smoke:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        env = os.environ | dict(KO_HOME=str(args.run_dir / "profile"),
                                EMULATE_READER="1", EMULATE_READER_W="600", EMULATE_READER_H="800", EMULATE_READER_DPI="167")
        log = args.run_dir / "evidence/smoke.log"
        try:
            with log.open("w") as out:
                result = subprocess.run(["./luajit", str(REPO / "spec/koreader/airead_mock_smoke.lua")],
                                        cwd=args.koreader, env=env, stdout=out, stderr=subprocess.STDOUT, timeout=90)
            if result.returncode == 0:
                full_books = list((args.run_dir / "profile/airead-mock/cache").rglob("* - full.epub"))
                assert len(full_books) == 1, "expected one completed full EPUB"
                with zipfile.ZipFile(full_books[0]) as epub:
                    assert epub.testzip() is None, "corrupt EPUB"
                    pages = [epub.read(name).decode() for name in epub.namelist() if name.startswith("OEBPS/text/") and name.endswith(".xhtml")]
                    for uid in range(1, 7):
                        assert any(f"这是第{uid}章的第1段" in page for page in pages), f"missing chapter {uid}"
                    assert any("images/" in name for name in epub.namelist()), "missing image asset"
            print(("PASS" if result.returncode == 0 else "FAIL") + f": {log}")
            raise SystemExit(result.returncode)
        finally:
            server.shutdown()
            server.server_close()
            thread.join()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
