#!/usr/bin/env python3
"""Run with python3 scripts/test_mock_weread.py; no KOReader or network account."""
import hashlib
import json
import threading
import time
import unittest
from urllib.error import HTTPError
from urllib.parse import quote
from urllib.request import ProxyHandler, Request, build_opener

from fetch_weread_epub import decode_content_shards, decode_style_shard, weread_e
from mock_weread import (BOOK_ID, CHAPTERS, LONG_BOOK_ID, QUOTE, STORE_BOOK_ID, TXT_BOOK_ID, MockServer, annotation,
                         chapter_html, chapter_text, shards)


class MockTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = MockServer(0)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.base = f"http://127.0.0.1:{cls.server.server_port}"
        cls.opener = build_opener(ProxyHandler({}))

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()

    def request(self, path, data=None):
        request = Request(self.base + path, data=None if data is None else json.dumps(data).encode(),
                          headers={"Content-Type": "application/json"})
        try:
            response = self.opener.open(request, timeout=3)
        except HTTPError as exc:
            response = exc
        with response:
            body = response.read()
            if response.headers["Content-Type"] == "application/json":
                body = json.loads(body)
            return response.status, body

    def gateway(self, api, **params):
        return self.request("/api/agent/gateway", dict(api_name=api, **params))

    def setUp(self):
        self.request("/__control", dict(delay=0, match="", status=503, times=0,
                                        empty_shelf=False, empty_annotations=False, captcha=False,
                                        mp_shelf=False, eink_expire=0, eink_decline=False, mp_verify=False,
                                        eink_revoked=False, long_book=False, web_expire=0))

    def test_single_login_reads_and_web_expiry(self):
        # 一次扫码登录: the name and the Skills API key, read with the web session made from the
        # e-ink token; an expired web session (web_expire) answers 登录超时 that many times.
        _, user = self.request("/api/userInfo?userVid=900000")
        self.assertEqual(user["name"], "合成测试账号")
        _, key = self.request("/api/skills/apikeyGet?only_show=1")
        self.assertEqual(key["apikey"], "mock-api-key")
        self.request("/__control", dict(web_expire=1))
        _, expired = self.request("/web/book/getProgress?bookId=" + BOOK_ID)
        self.assertEqual(expired["errCode"], -2012)
        _, progress = self.request("/web/book/getProgress?bookId=" + BOOK_ID)
        self.assertIn("book", progress)
        _, shelf = self.gateway("/shelf/sync")
        self.assertIn("books", shelf)  # the gateway (API key) is not a web session
        status, _ = self.request("/__control", dict(web_expire=-1))
        self.assertEqual(status, 400)

    def test_long_serial_has_its_own_chapters(self):
        # 章节版 tests: a 120-chapter book, on the shelf with the long_book control.
        ids = [b["bookId"] for b in self.gateway("/shelf/sync")[1]["books"]]
        self.assertNotIn(LONG_BOOK_ID, ids)
        self.request("/__control", dict(long_book=True))
        ids = [b["bookId"] for b in self.gateway("/shelf/sync")[1]["books"]]
        self.assertIn(LONG_BOOK_ID, ids)
        _, infos = self.request("/web/book/chapterInfos", dict(bookIds=[LONG_BOOK_ID]))
        chapters = infos["data"][0]["updated"]
        self.assertEqual(len(chapters), 120)
        self.assertEqual(chapters[0]["chapterUid"], 1001)
        params = dict(b=weread_e(LONG_BOOK_ID), c=weread_e(1050))
        parts = [self.request("/web/book/chapter/" + part, params)[1].decode() for part in ("e_0", "e_1", "e_3")]
        self.assertEqual(decode_content_shards(*parts), chapter_html(1050))

    def test_public_account_entries_only_with_mp_shelf(self):
        ids = [b["bookId"] for b in self.gateway("/shelf/sync")[1]["books"]]
        self.assertFalse(any(i.startswith("MP_WXS_") for i in ids))
        self.request("/__control", dict(mp_shelf=True))
        books = self.gateway("/shelf/sync")[1]["books"]
        mp = [b for b in books if b["bookId"].startswith("MP_WXS_")]
        self.assertEqual(len(mp), 3)
        self.assertTrue(all(b["title"] and b["updateTime"] for b in mp))

    def test_recommendations_page_through_the_store(self):
        # 猜你喜欢: /book/recommend pages by maxIdx (offset) and count, with a reason per book.
        _, first = self.gateway("/book/recommend", count=6, maxIdx=0, context="test")
        _, second = self.gateway("/book/recommend", count=6, maxIdx=6, context="test")
        first_ids = [item["bookInfo"]["bookId"] for item in first["books"]]
        second_ids = [item["bookInfo"]["bookId"] for item in second["books"]]
        self.assertEqual(len(first_ids), 6)
        self.assertEqual(len(second_ids), 6)
        self.assertFalse(set(first_ids) & set(second_ids))
        self.assertTrue(all(item.get("reason") for item in first["books"]))

    def test_search_pages_and_categories(self):
        # Real shape (verified 2026-11-28): maxIdx skips results, every book of a page has
        # searchIdx = maxIdx + 1, and the undocumented categoryId keeps one category's books.
        _, first = self.gateway("/store/search", keyword="合成读物", scope=10, count=20, maxIdx=0)
        _, second = self.gateway("/store/search", keyword="合成读物", scope=10, count=20, maxIdx=20)
        first_books, second_books = first["results"][0]["books"], second["results"][0]["books"]
        self.assertEqual((len(first_books), first["hasMore"]), (20, 1))
        self.assertEqual((len(second_books), second["hasMore"]), (5, 0))
        self.assertEqual({b["searchIdx"] for b in first_books}, {1})
        self.assertEqual({b["searchIdx"] for b in second_books}, {21})
        ids = [b["bookInfo"]["bookId"] for b in first_books + second_books]
        self.assertEqual(len(set(ids)), 25)
        _, literature = self.gateway("/store/search", keyword="合成读物", count=20, categoryId="300000")
        _, sub = self.gateway("/store/search", keyword="合成读物", count=20, categoryId="300001")
        _, computers = self.gateway("/store/search", keyword="合成读物", count=20, categoryId="700000")
        self.assertEqual(len(literature["results"][0]["books"]), 20)
        self.assertEqual(len(sub["results"][0]["books"]), 20)
        self.assertEqual(computers["results"][0]["books"], [])

    def test_account_reads(self):
        # 账户 page (real shapes, verified 2026-11-28): the balance is a POST of {pf}, the
        # 会员卡 summary a GET; synthetic numbers.
        status, android = self.request("/web/pay/balance", dict(pf="android_html"))
        self.assertEqual(status, 200)
        self.assertEqual((android["balance"], android["peerBalance"]), (12.5, 0))
        _, ios = self.request("/web/pay/balance", dict(pf="ios_html"))
        self.assertEqual((ios["balance"], ios["peerBalance"]), (0, 12.5))
        _, card = self.request("/web/pay/memberCardSummary?pf=ios")
        self.assertEqual(card["expired"], 0)
        self.assertGreater(card["expiredTime"], card["timestamp"])
        self.assertEqual(card["remainTime"], card["expiredTime"] - card["timestamp"])
        # 本周阅读: weekly /readdata/detail starts on Monday 00:00 China time (1795363200 was one).
        _, week = self.gateway("/readdata/detail", mode="weekly", baseTime=1795800000)
        self.assertEqual(week["baseTime"], 1795363200)
        self.assertEqual((len(week["readTimes"]), week["readDays"], week["totalReadTime"]), (7, 4, 5640))
        # 阅读统计: November 2026 per day, 2026 per month, everything per year (China time).
        _, month = self.gateway("/readdata/detail", mode="monthly", baseTime=1795800000)
        self.assertEqual(month["baseTime"], 1793462400)  # 1 November 2026, 00:00 China time
        self.assertEqual(len(month["readTimes"]), 30)
        self.assertEqual(month["totalReadTime"], sum(month["readTimes"].values()))
        self.assertEqual(month["readDays"], sum(1 for seconds in month["readTimes"].values() if seconds))
        _, year = self.gateway("/readdata/detail", mode="annually", baseTime=1795800000)
        self.assertEqual((year["baseTime"], len(year["readTimes"])), (1767196800, 12))
        self.assertEqual((year["preferTimeWord"], year["preferCategory"][0]["categoryTitle"]), ("晚上", "文学"))
        _, overall = self.gateway("/readdata/detail", mode="overall", baseTime=0)
        self.assertIn(str(1672502400), overall["readTimes"])  # 2023
        self.assertEqual(overall["totalReadTime"], sum(overall["readTimes"].values()))
        self.assertEqual([item["readTime"] for item in overall["readLongest"]], [4200, 1800, 600])

    def proxy(self, url, data=None):
        return self.request("/__proxy?url=" + quote(url, safe=""), data)

    def test_eink_authorization_and_rewards(self):
        # 墨水屏客户端授权: ticket -> WeChat QR -> long poll (408, 404, 405 + code) -> signed /login.
        self.request("/__eink", dict(reset=True))
        _, ticket = self.proxy("https://i.weread.qq.com/wxticket?nonceStr=weread")
        self.assertTrue(ticket["signature"] and ticket["timeStamp"])
        _, connect = self.proxy("https://open.weixin.qq.com/connect/sdk/qrconnect?appid=wxab9b71ad2b90ff34"
                                "&noncestr=weread&timestamp=1&scope=x&signature=" + ticket["signature"])
        self.assertEqual(connect["errcode"], 0)
        poll = "https://long.open.weixin.qq.com/connect/l/qrconnect?f=json&uuid=" + connect["uuid"]
        states = [self.proxy(poll)[1] for _ in range(3)]
        self.assertEqual([s["wx_errcode"] for s in states], [408, 404, 405])
        login = dict(code=states[2]["wx_code"], deviceId="eink3346912251234", timestamp=1795832792000, random=7)
        login["signature"] = hashlib.sha256(b"1795832792000eink33469122512347").hexdigest()
        _, bad = self.proxy("https://i.weread.qq.com/login", dict(login, signature="x"))
        self.assertEqual(bad["errCode"], -1)
        _, tokens = self.proxy("https://i.weread.qq.com/login", login)
        self.assertEqual(tokens["vid"], 900000)
        self.assertTrue(tokens["accessToken"] and tokens["refreshToken"])
        # Rewards: reading (isExchangeAward 0) never claims; a claim marks the tier and the kind.
        exchange = "https://i.weread.qq.com/weekly/exchange"
        _, week = self.proxy(exchange, dict(isExchangeAward=0, awardLevelId=0, awardChoiceType=0))
        tier = next(t for t in week["readtimeAwards"] if t["awardStatus"] == 1)
        _, claimed = self.proxy(exchange, dict(isExchangeAward=1, awardLevelId=tier["awardLevelId"], awardChoiceType=2))
        self.assertEqual(claimed.get("succ"), 1)
        _, week = self.proxy(exchange, dict(isExchangeAward=0))
        after = next(t for t in week["readtimeAwards"] if t["awardLevelId"] == tier["awardLevelId"])
        self.assertEqual((after["awardStatus"], after["awardChooseType"]), (2, 2))
        _, again = self.proxy(exchange, dict(isExchangeAward=1, awardLevelId=tier["awardLevelId"], awardChoiceType=1))
        self.assertEqual(again["errCode"], -1)
        # An expired token answers -2012 once; /login with the refresh token renews it.
        self.request("/__control", dict(eink_expire=1))
        _, expired = self.proxy(exchange, dict(isExchangeAward=0))
        self.assertEqual(expired["errCode"], -2012)
        renew = dict(refreshToken=tokens["refreshToken"], deviceId="eink3346912251234", timestamp=1795832793000, random=8)
        renew["signature"] = hashlib.sha256(b"1795832793000eink33469122512348").hexdigest()
        _, renewed = self.proxy("https://i.weread.qq.com/login", renew)
        self.assertTrue(renewed["accessToken"] and renewed["accessToken"] != tokens["accessToken"])
        self.assertIn("readtimeAwards", self.proxy(exchange, dict(isExchangeAward=0))[1])

    def scan_code(self):
        """A WeChat code from the QR flow (ticket, connect, three polls)."""
        _, ticket = self.proxy("https://i.weread.qq.com/wxticket?nonceStr=weread")
        _, connect = self.proxy("https://open.weixin.qq.com/connect/sdk/qrconnect?appid=wxab9b71ad2b90ff34"
                                "&noncestr=weread&timestamp=1&scope=x&signature=" + ticket["signature"])
        poll = "https://long.open.weixin.qq.com/connect/l/qrconnect?f=json&uuid=" + connect["uuid"]
        return [self.proxy(poll)[1] for _ in range(3)][2]["wx_code"]

    def test_eink_revoked_authorization(self):
        # A revoked authorization answers like the real service (scripts/verify_eink_protocol.py
        # auth-check): authenticated calls HTTP 401 errcode -2012 登录超时, the renewal HTTP 401
        # errcode -2013 鉴权失败; an unknown refresh token is refused the same way. A new scan works.
        self.request("/__eink", dict(reset=True))
        renew = dict(refreshToken="mock-eink-refresh-1", deviceId="eink3346912251234", timestamp=1795832793000, random=8)
        renew["signature"] = hashlib.sha256(b"1795832793000eink33469122512348").hexdigest()
        status, unknown = self.proxy("https://i.weread.qq.com/login", renew)
        self.assertEqual((status, unknown["errcode"], unknown["errmsg"]), (401, -2013, "鉴权失败"))
        login = dict(code=self.scan_code(), deviceId="eink3346912251234", timestamp=1795832792000, random=7)
        login["signature"] = hashlib.sha256(b"1795832792000eink33469122512347").hexdigest()
        tokens = self.proxy("https://i.weread.qq.com/login", login)[1]
        self.request("/__control", dict(eink_revoked=True))
        status, config = self.proxy("https://i.weread.qq.com/config?synckey=0")
        self.assertEqual((status, config["errcode"]), (401, -2012))
        status, week = self.proxy("https://i.weread.qq.com/weekly/exchange", dict(isExchangeAward=0))
        self.assertEqual((status, week["errcode"]), (401, -2012))
        status, refused = self.proxy("https://i.weread.qq.com/login", dict(renew, refreshToken=tokens["refreshToken"]))
        self.assertEqual((status, refused["errcode"]), (401, -2013))
        # The official gateway (same host, API key) is another authorization: it keeps working.
        status, shelf = self.proxy("https://i.weread.qq.com/api/agent/gateway", dict(api_name="/shelf/sync"))
        self.assertEqual(status, 200)
        self.assertTrue(shelf["books"])
        # A new scan authorizes again.
        login = dict(login, code=self.scan_code())
        status, again = self.proxy("https://i.weread.qq.com/login", login)
        self.assertEqual(status, 200)
        self.assertTrue(again["accessToken"] and again["refreshToken"])
        status, config = self.proxy("https://i.weread.qq.com/config?synckey=0")
        self.assertEqual((status, config["accountsets"]["mpBookGranted"]), (200, True))

    def test_my_notes(self):
        # The reader's own notes made in the WeRead app (gateway, shapes as on the service:
        # scripts/verify_my_notes.py): underlines of one book, and thoughts on passages.
        _, marks = self.gateway("/book/bookmarklist", bookId=BOOK_ID)
        self.assertTrue(marks["updated"] and all(m["range"].count("-") == 1 for m in marks["updated"]))
        self.assertEqual({c["chapterUid"] for c in marks["chapters"]}, {m["chapterUid"] for m in marks["updated"]})
        mark = marks["updated"][0]
        text = chapter_html(mark["chapterUid"])
        start, end = (int(x) for x in mark["range"].split("-"))
        self.assertEqual(text.encode("utf-16-le")[start * 2:end * 2].decode("utf-16-le"), mark["markText"])
        _, mine = self.gateway("/review/list/mine", bookid=BOOK_ID, count=100)
        review = mine["reviews"][0]["review"]
        self.assertTrue(review["abstract"] and review["content"] and review["chapterUid"])
        self.assertEqual(self.gateway("/book/bookmarklist", bookId="900002")[1]["updated"], [])

    def test_remove_from_shelf(self):
        # 移出书架 over the e-ink protocol: POST /shelf/delete {bookIds}; the shelf no longer lists
        # the book; /__eink reset puts it back.
        self.addCleanup(self.request, "/__eink", dict(reset=True))
        target = self.gateway("/shelf/sync")[1]["books"][3]["bookId"]
        _, removed = self.proxy("https://i.weread.qq.com/shelf/delete", dict(bookIds=[target]))
        self.assertEqual(removed, dict(succ=1))
        ids = [b["bookId"] for b in self.gateway("/shelf/sync")[1]["books"]]
        self.assertNotIn(target, ids)
        _, unknown = self.proxy("https://i.weread.qq.com/shelf/delete", dict(bookIds=["999"]))
        self.assertEqual(unknown["errCode"], -1)
        self.request("/__eink", dict(reset=True))
        self.assertIn(target, [b["bookId"] for b in self.gateway("/shelf/sync")[1]["books"]])

    def test_wechat_articles(self):
        # 微信文章 over the e-ink protocol: /config grants WeChat articles; /mp/list without a count
        # answers the whole 文章收藏 (no idx, oldest saved first), with one it pages by maxIdx
        # (smallest idx so far); /review/single gives the article page on mp.weixin.qq.com.
        _, config = self.proxy("https://i.weread.qq.com/config?synckey=0")
        self.assertIs(config["accountsets"]["mpBookGranted"], True)
        _, whole = self.proxy("https://i.weread.qq.com/mp/list?listType=0&showWx=1&synckey=0")
        self.assertEqual((len(whole["lists"]), whole["removedKeys"]), (60, []))
        self.assertFalse(any("idx" in item for item in whole["lists"]))
        self.assertEqual(whole["lists"][-1]["reviewId"], "MP_WXS_39000_fav00")
        _, first = self.proxy("https://i.weread.qq.com/mp/list?count=50&listType=0&showWx=1&synckey=0")
        self.assertEqual((len(first["lists"]), first["continueFlag"]), (50, 1))
        cursor = min(item["idx"] for item in first["lists"])
        _, rest = self.proxy(f"https://i.weread.qq.com/mp/list?count=50&listType=0&showWx=1&maxIdx={cursor}")
        self.assertEqual(rest["continueFlag"], 0)
        self.assertTrue(rest["lists"] and all(item["idx"] < cursor for item in rest["lists"]))
        _, floating = self.proxy("https://i.weread.qq.com/mp/list?count=50&listType=1&showWx=1&synckey=0")
        self.assertEqual(len(floating["lists"]), 4)
        item = floating["lists"][0]
        self.assertTrue({"reviewId", "idx", "title", "account", "key"} <= set(item))
        _, single = self.proxy("https://i.weread.qq.com/review/single?reviewId=" + quote(item["reviewId"]))
        info = single["review"]["mpInfo"]
        self.assertEqual((single["reviewId"], single["review"]["type"], info["payType"]), (item["reviewId"], 16, 0))
        status, page = self.proxy(info["doc_url"])
        self.assertEqual(status, 200)
        self.assertIn('id="js_content"', page.decode())
        status, web = self.proxy("https://weread.qq.com/web/mp/content?reviewId=" + quote(item["reviewId"]))
        self.assertIn('id="js_content"', web.decode())
        paid = next(i for i in first["lists"] if "付费" in i["title"])
        _, single = self.proxy("https://i.weread.qq.com/review/single?reviewId=" + quote(paid["reviewId"]))
        self.assertEqual(single["review"]["mpInfo"]["payType"], 2)
        status, _ = self.proxy("https://i.weread.qq.com/review/single?reviewId=unknown")
        self.assertEqual(status, 400)

    def test_public_account_articles(self):
        # 公众号 articles over e-ink: GET /mp/chapters pages by offset; items carry mpInfo with the
        # article page; the mp_verify control answers like the service's -2041 refusal.
        account = "MP_WXS_3900"
        _, first = self.proxy(f"https://i.weread.qq.com/mp/chapters?bookId={account}&count=10&offset=0&synckey=0")
        self.assertEqual(len(first["data"]), 10)
        item = first["data"][0]
        self.assertTrue({"reviewId", "createTime", "mpInfo"} <= set(item))
        self.assertEqual(item["mpInfo"]["mp_name"], "山谷周刊")
        _, rest = self.proxy(f"https://i.weread.qq.com/mp/chapters?bookId={account}&count=20&offset=10&synckey=0")
        self.assertEqual(len(rest["data"]), 15)
        self.assertFalse({i["reviewId"] for i in first["data"]} & {i["reviewId"] for i in rest["data"]})
        self.assertTrue(first["data"][0]["createTime"] > rest["data"][-1]["createTime"])
        status, page = self.proxy(item["mpInfo"]["doc_url"])
        self.assertEqual(status, 200)
        self.assertIn('id="js_content"', page.decode())
        status, unknown = self.proxy("https://i.weread.qq.com/mp/chapters?bookId=MP_WXS_404&count=10&offset=0")
        self.assertEqual(status, 400)
        self.request("/__control", dict(mp_verify=True))
        status, refused = self.proxy(f"https://i.weread.qq.com/mp/chapters?bookId={account}&count=10&offset=0")
        self.assertEqual((status, refused["errcode"]), (499, -2041))

    def test_followed_accounts_feed(self):
        # 订阅的公众号 (followed in WeChat, not on the shelf): /mp/list listType 2 is their article
        # feed (idx 1, 2, … paged by maxIdx = last idx, hasMore); /mp/chapters for such an account
        # answers mpInfo without the article link (like the real service), /review/single has it.
        _, first = self.proxy("https://i.weread.qq.com/mp/list?count=20&listType=2&showWx=1&synckey=0")
        items = first["lists"]
        self.assertEqual(([i["idx"] for i in items[:3]], first["hasMore"]), ([1, 2, 3], 1))
        self.assertTrue({"bookId", "account", "mpavatar", "reviewId", "title", "url", "idx"} <= set(items[0]))
        _, rest = self.proxy(f"https://i.weread.qq.com/mp/list?count=20&listType=2&showWx=1&maxIdx={items[-1]['idx']}")
        self.assertEqual((rest["lists"][0]["idx"], rest["hasMore"]), (21, 0))
        accounts = {i["bookId"] for i in items + rest["lists"]}
        self.assertEqual(len(accounts), 3)
        _, shelf = self.gateway("/shelf/sync")
        self.assertFalse(accounts & {b["bookId"] for b in shelf["books"]})
        followed = items[0]["bookId"]
        _, chapters = self.proxy(f"https://i.weread.qq.com/mp/chapters?bookId={followed}&count=20&synckey=0")
        self.assertEqual(set(chapters["data"][0]["mpInfo"]), {"title", "pic_url", "payType"})
        _, single = self.proxy("https://i.weread.qq.com/review/single?reviewId=" + quote(chapters["data"][0]["reviewId"]))
        self.assertIn("doc_url", single["review"]["mpInfo"])

    def test_eink_reading_time_upload(self):
        # Offline reading time over e-ink: /config?token=1 and /feature give the signing
        # parameters; a correctly signed time-only batch is credited in full; a bad signature,
        # a position or an hour over 3600 s is refused.
        from verify_eink_readtime import DEFAULT_GUEST_TOKEN, batch, hours_before, time_zone
        _, config = self.proxy("https://i.weread.qq.com/config?token=1")
        _, feature = self.proxy("https://i.weread.qq.com/feature?synckey=0")
        self.assertTrue(config["token"] and "guest_token" not in feature["feature"])
        credentials = dict(vid="900000", deviceId="eink3346912250000000000000000001", accessToken="t")
        now = int(time.time())
        hours = hours_before(now, 150, time_zone(now))

        def read_time():
            return self.gateway("/book/readinfo", bookId=BOOK_ID)[1]["readingTime"]

        before = read_time()
        body = batch(credentials, BOOK_ID, hours, DEFAULT_GUEST_TOKEN, config["token"], now)
        _, result = self.proxy("https://i.weread.qq.com/book/batchUploadProgress", body)
        self.assertEqual(result, dict(succ=1))
        self.assertEqual(read_time() - before, 150)
        bad = batch(credentials, BOOK_ID, hours, DEFAULT_GUEST_TOKEN, config["token"], now)
        bad["books"][0]["readingTime"] += 1
        _, refused = self.proxy("https://i.weread.qq.com/book/batchUploadProgress", bad)
        self.assertEqual(refused["errCode"], -1)
        moved = batch(credentials, BOOK_ID, hours, DEFAULT_GUEST_TOKEN, config["token"], now)
        moved["books"][0]["chapterUid"] = 3
        _, refused = self.proxy("https://i.weread.qq.com/book/batchUploadProgress", moved)
        self.assertEqual(refused["errCode"], -1)
        self.assertEqual(read_time() - before, 150)

    def test_add_to_shelf(self):
        # A store-only book is found by search but joins the shelf only after 加入书架.
        self.addCleanup(self.server.shelf_added.clear)  # the server is shared by the tests
        _, shelf = self.gateway("/shelf/sync")
        self.assertNotIn(STORE_BOOK_ID, [b["bookId"] for b in shelf["books"]])
        _, found = self.gateway("/store/search", keyword="加入书架测试")
        self.assertEqual([b["bookInfo"]["bookId"] for b in found["results"][0]["books"]], [STORE_BOOK_ID])
        _, info = self.gateway("/book/info", bookId=STORE_BOOK_ID)
        self.assertEqual(info["bookId"], STORE_BOOK_ID)
        _, added = self.request("/mp/shelf/addToShelf", dict(bookIds=[STORE_BOOK_ID]))
        self.assertEqual(added, dict(succ=1))
        _, shelf = self.gateway("/shelf/sync")
        self.assertIn(STORE_BOOK_ID, [b["bookId"] for b in shelf["books"]])
        _, unknown = self.request("/mp/shelf/addToShelf", dict(bookIds=["999"]))
        self.assertEqual(unknown["errCode"], -1)
        self.request("/__control", dict(captcha=True))
        _, blocked = self.request("/mp/shelf/addToShelf", dict(bookIds=[STORE_BOOK_ID]))
        self.assertEqual(blocked["errCode"], -2041)

    def test_edit_and_delete_thought(self):
        _, review = self.request("/web/review/add", dict(type=1, bookId=BOOK_ID, chapterUid=1, range="0-4",
                                                         abstract="窗外", content="原想法", isPrivate=1))
        review_id = review["reviewId"]
        _, edited = self.request("/web/review/edit", dict(reviewId=review_id, content="改过", isPrivate=1, friendship=0,
                                                          notVisibleToFriends=0, bookId=BOOK_ID, fromId="900000", type=1))
        self.assertEqual(edited["succ"], 1)
        self.assertEqual(self.server.reviews[review_id]["content"], "改过")
        _, empty = self.request("/web/review/edit", dict(reviewId=review_id, content=" "))
        self.assertEqual(empty["errCode"], -1)
        _, deleted = self.request("/web/review/delete", dict(reviewId=review_id))
        self.assertEqual(deleted["succ"], 1)
        self.assertNotIn(review_id, self.server.reviews)
        _, missing = self.request("/web/review/delete", dict(reviewId=review_id))
        self.assertEqual(missing["errCode"], -1)

    def test_writes_highlight_thought_like_comment(self):
        import base64
        mark = annotation(1)
        text = base64.b64encode(mark["markText"].encode()).decode()
        body = dict(bookId=BOOK_ID, chapterUid=1, chapterIdx=1, bookVersion=0, type=1, style=1, colorStyle=5,
                    range=mark["range"], markText=text)
        _, added = self.request("/web/book/addBookmark", body)
        self.assertTrue(added["bookmarkId"])
        # The range must cover markText in the chapter HTML (catches wrong offsets).
        _, wrong = self.request("/web/book/addBookmark", dict(body, range="0-5"))
        self.assertEqual(wrong["errCode"], -1)
        _, listed = self.request("/web/book/bookmarklist?bookId=" + BOOK_ID)
        self.assertIn(added["bookmarkId"], [b["bookmarkId"] for b in listed["updated"]])
        _, removed = self.request("/web/book/removeBookmark", dict(bookmarkId=added["bookmarkId"]))
        self.assertEqual(removed["succ"], 1)
        _, review = self.request("/web/review/add", dict(type=1, bookId=BOOK_ID, chapterUid=1, range=mark["range"],
                                                         abstract=mark["markText"], content="合成想法", isPrivate=1))
        self.assertTrue(review["reviewId"])
        _, liked = self.request("/web/review/like", dict(reviewId=review["reviewId"], isUnlike=False))
        self.assertEqual(liked["succ"], 1)
        _, comment = self.request("/web/review/comment", dict(reviewId=review["reviewId"], content="回复"))
        self.assertTrue(comment["commentId"])
        # Page bookmark (type 0): range is the start offset of the page text.
        page_text = "这是第1章的第3段。我们沿着小路慢慢前行"
        start = chapter_html(1).index(page_text)
        page = dict(body, type=0, style=0, range=str(start),
                    markText=base64.b64encode(page_text.encode()).decode())
        _, page_mark = self.request("/web/book/addBookmark", page)
        self.assertTrue(page_mark["bookmarkId"])
        _, wrong_page = self.request("/web/book/addBookmark", dict(page, range="5"))
        self.assertEqual(wrong_page["errCode"], -1)
        # 读完 shows on the shelf.
        _, marked = self.request("/web/book/markStatus", dict(status=4, bookId=BOOK_ID, isCancel=0, finishInfo=1))
        self.assertEqual(marked["succ"], 1)
        _, shelf = self.gateway("/shelf/sync")
        self.assertEqual(next(b for b in shelf["books"] if b["bookId"] == BOOK_ID)["finishReading"], 1)
        self.request("/web/book/markStatus", dict(status=4, bookId=BOOK_ID, isCancel=1, finishInfo=0))
        _, shelf = self.gateway("/shelf/sync")
        self.assertEqual(next(b for b in shelf["books"] if b["bookId"] == BOOK_ID)["finishReading"], 0)
        # Captcha mode: every write answers -2041 like the real server asking for verification.
        self.request("/__control", dict(captcha=True))
        status, blocked = self.request("/web/review/like", dict(reviewId=review["reviewId"], isUnlike=True))
        self.assertEqual((status, blocked["errCode"]), (200, -2041))

    def test_contract_and_real_reference_decoder(self):
        status, shelf = self.gateway("/shelf/sync")
        self.assertEqual(status, 200)
        self.assertEqual(len(shelf["books"]), 26)
        self.assertEqual(len(shelf["archive"]), 3)
        _, catalog = self.request("/web/book/chapterInfos", dict(bookIds=[BOOK_ID]))
        self.assertEqual(catalog["data"][0]["updated"], CHAPTERS)
        for uid in range(1, 7):
            params = dict(b=weread_e(BOOK_ID), c=weread_e(uid))
            parts = [self.request("/web/book/chapter/" + part, params)[1].decode()
                     for part in ("e_0", "e_1", "e_3")]
            self.assertEqual(decode_content_shards(*parts), chapter_html(uid))
            mark = annotation(uid)
            begin, end = map(int, mark["range"].split("-"))
            self.assertEqual(chapter_html(uid)[begin:end], mark["markText"])
        self.assertIn("line-height", decode_style_shard(self.request("/web/book/chapter/e_2", params)[1].decode()))
        for text in ("", "a", "你好", "🌿" * 31, "abcdef" * 103):
            self.assertEqual(decode_content_shards(*shards(text)), text)

    def test_annotations_and_progress_write_read(self):
        _, result = self.gateway("/book/underlines", bookId=BOOK_ID, chapterUid=2)
        mark = result["underlines"][0]
        self.assertIn("metadata", mark)
        self.assertIsNone(mark["metadata"])
        _, thoughts = self.gateway("/book/readreviews", bookId=BOOK_ID, chapterUid=2, reviews=[dict(range=mark["range"])])
        self.assertEqual(thoughts["reviews"][0]["range"], mark["range"])
        self.assertIn("metadata", thoughts["reviews"][0])
        self.assertIsNone(thoughts["reviews"][0]["metadata"])
        self.assertGreater(len(thoughts["reviews"][0]["pageReviews"][0]["review"]["content"]), 100)
        self.request("/web/book/read", dict(b=weread_e(BOOK_ID), c=weread_e(2), ci=2, co=120, pr=25))
        _, progress = self.gateway("/book/getprogress", bookId=BOOK_ID)
        self.assertEqual(progress["book"]["chapterOffset"], 120)

    def test_progress_seeding_and_position_checks(self):
        # A cloud position seeded at a paragraph: chapterOffset is the UTF-16 offset of its first
        # character in the chapter source (all BMP here), the summary the 30 characters from there.
        status, seeded = self.request("/__progress", dict(bookId=BOOK_ID, chapterUid=2, paragraph=12))
        self.assertEqual(status, 200)
        source = chapter_html(2)
        co = seeded["progress"]["chapterOffset"]
        self.assertTrue(source[co:].startswith(QUOTE + "这是第2章的第12段"))
        self.assertEqual(seeded["progress"]["summary"], (QUOTE + "这是第2章的第12段。")[:30])
        self.assertTrue(17 < seeded["progress"]["progress"] < 33, seeded["progress"]["progress"])  # inside chapter 2
        _, progress = self.gateway("/book/getprogress", bookId=BOOK_ID)
        self.assertEqual(progress["book"]["chapterOffset"], co)
        # skip: characters into the paragraph (a page that starts mid-paragraph).
        _, seeded = self.request("/__progress", dict(bookId=BOOK_ID, chapterUid=2, paragraph=12, skip=40))
        self.assertEqual(seeded["progress"]["chapterOffset"], co + 40)
        self.assertTrue(seeded["progress"]["summary"].startswith(source[co + 40:co + 48]))
        # Uploads are checked against the source: the summary must be the text at co (the
        # chapter start for co = 0).
        for offset, summary in ((co, QUOTE[:20]), (co + 5, QUOTE[:20]), (0, "第2章 雨中的小站")):
            self.request("/web/book/read", dict(b=weread_e(BOOK_ID), c=weread_e(2), ci=2, co=offset, pr=20,
                                                sm=summary))
        checks = self.request("/__state")[1]["position_checks"][-3:]
        self.assertEqual([c["ok"] for c in checks], [True, False, True], checks)
        self.assertEqual(checks[1]["text_at_offset"][:5], QUOTE[5:10])
        _, seeded = self.request("/__progress", dict(bookId=BOOK_ID, chapterUid=3, paragraph=0))
        self.assertEqual(seeded["progress"]["chapterOffset"], 0)  # the chapter start
        self.assertTrue(seeded["progress"]["summary"].startswith("第3章"), seeded["progress"]["summary"])
        status, _ = self.request("/__progress", dict(bookId=BOOK_ID, chapterUid=99, paragraph=1))
        self.assertEqual(status, 400)

    def test_progress_seeding_long_book(self):
        # The long serial (120 chapters, each under one percent of the book) is seeded the same
        # way: positions paragraphs apart in one chapter share their percent.
        _, first = self.request("/__progress", dict(bookId=LONG_BOOK_ID, chapterUid=1060, paragraph=4))
        _, later = self.request("/__progress", dict(bookId=LONG_BOOK_ID, chapterUid=1060, paragraph=10))
        first, later = first["progress"], later["progress"]
        self.assertTrue(chapter_html(1060)[first["chapterOffset"]:].startswith(QUOTE + "这是第1060章的第4段"))
        self.assertEqual(first["chapterIdx"], 60)
        self.assertEqual(first["progress"], 49)  # 59 of 120 chapters before it
        self.assertEqual(later["progress"], first["progress"])
        self.assertGreater(later["chapterOffset"], first["chapterOffset"] + 300)
        _, progress = self.gateway("/book/getprogress", bookId=LONG_BOOK_ID)
        self.assertEqual(progress["book"]["chapterOffset"], later["chapterOffset"])
        status, _ = self.request("/__progress", dict(bookId=LONG_BOOK_ID, chapterUid=3, paragraph=1))
        self.assertEqual(status, 400)  # a chapter of another book

    def test_reading_time_rules(self):
        # Modelled on the real server (scripts/verify_read_time.py): a report counts at most 60
        # seconds (more is not counted at all) and no more than the time since the last report.
        def read(rt, book=BOOK_ID):
            self.request("/web/book/read", dict(b=weread_e(book), c=weread_e(1), ci=1, co=0, pr=0, sm="", rt=rt))
            return self.gateway("/book/readinfo", bookId=book)[1]["readingTime"]
        self.server.last_reading_report = None
        start = self.gateway("/book/readinfo", bookId=BOOK_ID)[1]["readingTime"]
        self.assertEqual(read(30) - start, 30)              # first report: as sent
        self.assertEqual(read(61) - start, 30)              # over 60: not counted
        self.assertLess(read(60) - start, 33)               # right after: capped by the elapsed time
        self.server.last_reading_report -= 120              # two minutes later
        before = self.gateway("/book/readinfo", bookId=BOOK_ID)[1]["readingTime"]
        self.assertEqual(read(60) - before, 60)

    def test_txt_book_contract(self):
        # A TXT-format book: e_0 answers with a JSON object, the text is t_0 + t_1 (decoded by
        # the real reference decoder); positions count UTF-16 units of that text.
        params = dict(b=weread_e(TXT_BOOK_ID), c=weread_e(1))
        status, marker = self.request("/web/book/chapter/e_0", params)
        self.assertEqual(status, 200)
        self.assertEqual(marker["bookId"], TXT_BOOK_ID)
        parts = [self.request("/web/book/chapter/" + part, params)[1].decode() for part in ("t_0", "t_1")]
        self.assertEqual(decode_content_shards(parts[0], parts[1], ""), chapter_text(1))
        self.assertIn("\r\n　　", chapter_text(1))
        _, seeded = self.request("/__progress", dict(bookId=TXT_BOOK_ID, chapterUid=1, paragraph=5, skip=4))
        progress = seeded["progress"]
        text = chapter_text(1)
        line = text.index("　　夜里的灯塔一明一灭，船舱里的人低声交谈，这是第1章的第5行")
        self.assertIn("🌙", text[:line])
        self.assertEqual(progress["chapterOffset"], line + 4 + 1)  # the moon in line 3: one more unit
        self.assertTrue(progress["summary"].startswith(text[line + 4:line + 8]))
        self.request("/web/book/read", dict(b=weread_e(TXT_BOOK_ID), c=weread_e(1), ci=1,
                                            co=progress["chapterOffset"], pr=1, sm=progress["summary"][:20]))
        self.request("/web/book/read", dict(b=weread_e(TXT_BOOK_ID), c=weread_e(1), ci=1,
                                            co=line + 4, pr=1, sm=progress["summary"][:20]))  # code points: wrong
        checks = self.request("/__state")[1]["position_checks"][-2:]
        self.assertEqual([c["ok"] for c in checks], [True, False], checks)
        shelf = self.gateway("/shelf/sync")[1]["books"]
        self.assertNotIn(TXT_BOOK_ID, [b["bookId"] for b in shelf])

    def test_friend_thoughts_and_hot_highlights(self):
        # The regression book keeps one mark per chapter; other books get richer data.
        _, single_mark = self.gateway("/book/underlines", bookId=BOOK_ID, chapterUid=1)
        self.assertEqual(len(single_mark["underlines"]), 1)
        rich_book = "900002"
        _, marks = self.gateway("/book/underlines", bookId=rich_book, chapterUid=2)
        self.assertEqual(len(marks["underlines"]), 6)
        ranges = [m["range"] for m in marks["underlines"]]
        _, reviews = self.gateway("/book/readreviews", bookId=rich_book, chapterUid=2,
                                  reviews=[dict(range=r, maxIdx=0, count=30, synckey=0) for r in ranges])
        self.assertEqual([r["range"] for r in reviews["reviews"]], ranges)
        first = reviews["reviews"][0]
        self.assertEqual(first["totalCount"], len(first["pageReviews"]))
        self.assertGreaterEqual(first["totalCount"], 9)
        self.assertIn("likesCount", first["pageReviews"][0])  # counts live on the pageReview (real shape)
        self.assertIn("name", first["pageReviews"][0]["review"]["author"])
        _, legacy = self.gateway("/book/readreviews", bookId=BOOK_ID, chapterUid=1,
                                 reviews=[dict(range=single_mark["underlines"][0]["range"])])
        self.assertEqual(legacy["reviews"][0]["totalCount"], 1)
        _, best = self.gateway("/book/bestbookmarks", bookId=rich_book, chapterUid=0)
        self.assertEqual(len(best["items"]), 20)
        self.assertGreater(best["totalCount"], 20)
        counts = [item["totalCount"] for item in best["items"]]
        self.assertEqual(counts, sorted(counts, reverse=True))
        item = best["items"][0]
        begin, end = map(int, item["range"].split("-"))
        self.assertEqual(chapter_html(item["chapterUid"])[begin:end], item["markText"])
        self.assertTrue({c["chapterUid"] for c in best["chapters"]} >= {i["chapterUid"] for i in best["items"]})
        _, detail = self.request("/web/review/single?reviewId=mock-review-2-1")
        self.assertEqual(detail["commentsCount"], len(detail["comments"]))
        self.assertIn("likesCount", detail)
        self.assertIn("title", detail["review"]["book"])

    def test_ai_ask_book_polls_until_complete(self):
        _, suggest = self.request("/web/ai/proxy", dict(path="/ai/chat/suggest", method="POST",
                                                        params=dict(bookId=BOOK_ID, chapterUid=2, range="0-0")))
        self.assertTrue(suggest["questions"])  # the real proxy returns the CGI response unwrapped
        params = dict(query="这段话想表达什么？", chatid="", session_id="", accept_text_type=1, bookId=BOOK_ID, scene=1)
        _, first = self.request("/web/ai/proxy", dict(path="/ai/chatv2", method="POST", params=params))
        self.assertEqual(first["errcode"], 0)
        self.assertTrue(first["result"]["has_more"])
        params.update(chatid=first["chatid"], session_id=first["session_id"])
        _, final = self.request("/web/ai/proxy", dict(path="/ai/chatv2", method="POST", params=params))
        self.assertFalse(final["result"]["has_more"])
        self.assertIn("这段话想表达什么？", final["result"]["text"])
        params.update(query="请详细说说", session_id="mock-session")
        _, long_answer = self.request("/web/ai/proxy", dict(path="/ai/chatv2", method="POST", params=params))
        self.assertIn("### ", long_answer["result"]["text"])
        self.assertGreater(len(long_answer["result"]["text"]), 400)
        status, _ = self.request("/web/ai/proxy", dict(path="/ai/unknown", method="POST", params={}))
        self.assertEqual(status, 501)

    def test_fault_once_delay_and_recovery(self):
        self.request("/__control", dict(match="/book/info", times=1, status=503, delay=0.02))
        start = time.monotonic()
        self.assertEqual(self.gateway("/book/info", bookId=BOOK_ID)[0], 503)
        self.assertGreaterEqual(time.monotonic() - start, 0.02)
        self.assertEqual(self.gateway("/book/info", bookId=BOOK_ID)[0], 200)
        self.assertEqual(self.gateway("/shelf/sync")[0], 200)
        self.request("/__control", dict(empty_shelf=True, empty_annotations=True))
        self.assertEqual(self.gateway("/shelf/sync")[1]["books"], [])
        self.assertEqual(self.gateway("/book/underlines", bookId=BOOK_ID, chapterUid=1)[1]["underlines"], [])

    def test_unknown_routes_and_malformed_control_fail(self):
        with self.assertRaises(ValueError):
            MockServer(0, bind="8.8.8.8")
        lan_server = MockServer(0, bind="0.0.0.0")
        self.assertEqual(lan_server.server_address[0], "0.0.0.0")
        lan_server.server_close()
        self.assertEqual(self.request("/unknown")[0], 501)
        self.assertEqual(self.request("/__proxy?url=https%3A%2F%2Fexample.invalid%2Fx")[0], 501)
        self.assertEqual(self.gateway("/unknown")[0], 501)
        self.assertEqual(self.gateway("/book/info", bookId="unknown")[0], 400)
        self.assertEqual(self.gateway("/book/underlines", chapterUid=1)[0], 400)
        self.assertEqual(self.request("/web/book/chapterInfos", dict(bookIds=["unknown"]))[0], 400)
        self.assertEqual(self.request("/__control", dict(delay=-1))[0], 400)
        self.assertEqual(self.request("/__control", dict(times="forever"))[0], 400)
        self.assertEqual(self.request("/__control", dict(unknown=True))[0], 400)
        self.assertEqual(self.request("/web/book/chapter/e_0", dict(b="unknown", c="bad"))[0], 400)
        self.assertEqual(self.request("/__control", [1, 2])[0], 400)
        self.assertEqual(self.request("/__proxy?url=http%3A%2F%2F%5Bbad")[0], 400)
        _, state = self.request("/__state")
        self.assertTrue(any(event["status"] == 501 for event in state["requests"]))
        self.assertTrue(all("headers" not in event for event in state["requests"]))


if __name__ == "__main__":
    unittest.main()
