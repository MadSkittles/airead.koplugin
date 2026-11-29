#!/usr/bin/env python3
"""
Check the WeRead e-ink app's offline reading-time upload (POST /book/batchUploadProgress), which
the plugin uses to report reading time recorded offline in one request instead of one web report
a minute.

Protocol (WeRead e-ink app 2.1.2, host i.weread.qq.com, the plugin's e-ink credentials):
  GET  /config?token=1         -> {token}: key of the outer signature
  GET  /feature?synckey=0      -> {feature: {guest_token}} (the app's default "5ecdcfd7f" when absent)
  POST /book/batchUploadProgress {books: [book], timestamp (ms), random, signature}
       outer signature = sha256(timestamp + config token + random)
       book = the app's time-only body: bookId, readingTime, hours [{startOfHour, timeZone,
       readingTime, ttsTime}], no chapter or offset (the reading position is not touched), and
       signature = sign(guest_token, random, timestamp, vid_deviceId_appId_bookId_risk_zone_readingTime_0_<hours>)
  -> {succ: 1}

sign(): every part passes through a byte table, the salt "5a6f1" joins them, the parts are sorted
bytewise and concatenated, rotated right by (xor of all bytes) % 11, sha256'd, and the hex digest
is rotated and sha256'd again. The transformation is adapted from AnkioTomas/moon (GPL-3.0,
book.koplugin/source/wechat/app.lua, revision 43b2181), whose reference vector is a request
captured from the official app; the batch body follows 觅阅 MiuRead (AGPL-3.0,
miuread/readtime_protocol.lua). See NOTICE.

Subcommands:
  selftest  sign() against a synthetic vector, and with --moon-spec against moon's captured app
            request (read from a local copy of its app_spec.lua; not copied into this repository
            because it holds a real account id). Offline.
  params    reads /config?token=1 and /feature (prints only whether the tokens are present).
  send      uploads SECONDS of reading time for a book you allow tests to write to (its id must be
            in AIREAD_TEST_BOOK_IDS), split into the hours before now; prints the
            response, then the book's reading time and cloud position before and after (the
            official gateway), so a changed position would show.

Tokens, cookies and keys are never printed.

Usage:
    python3 scripts/verify_eink_readtime.py selftest [--moon-spec /path/to/moon/tests/source/wechat/app_spec.lua]
    python3 scripts/verify_eink_readtime.py params --settings ~/koreader-dev/profile/settings/airead.lua
    python3 scripts/verify_eink_readtime.py send --settings ... --book-id <book-id> --seconds 120 --approved
"""

import argparse
import hashlib
import json
import os
import random
import re
import time
import urllib.error
import urllib.request

BASE = "https://i.weread.qq.com"
HEADERS = {
    "baseapi": "30", "appver": "2.1.2.10245900", "basever": "2.1.2.10245900", "osver": "11",
    "channelId": "900",
    "User-Agent": "WeRead/2.1.2 WRBrand/Onyx wr_eink Dalvik/2.1.0 (Linux; U; Android 11; BOOX Build/onyx)",
}
DEFAULT_GUEST_TOKEN = "5ecdcfd7f"  # the app's built-in default (not an account credential)
SALT = b"5a6f1"
# Books the account owner allows reading-time writes on: comma-separated ids in AIREAD_TEST_BOOK_IDS.
APPROVED_BOOKS = set(filter(None, os.environ.get("AIREAD_TEST_BOOK_IDS", "").replace(" ", "").split(",")))

REMAP = [
    52, 202, 85, 64, 29, 182, 147, 198, 49, 48, 41, 53, 50, 167, 184, 17,
    194, 181, 22, 250, 139, 177, 36, 164, 16, 144, 4, 233, 8, 248, 59, 138,
    156, 140, 68, 249, 188, 92, 105, 226, 161, 218, 210, 211, 117, 137, 247, 30,
    45, 80, 86, 215, 114, 83, 191, 34, 251, 32, 15, 1, 46, 69, 135, 110,
    102, 72, 242, 224, 205, 254, 103, 169, 67, 244, 148, 81, 206, 165, 74, 238,
    19, 38, 142, 204, 170, 51, 20, 93, 14, 57, 187, 207, 145, 43, 129, 77,
    234, 153, 236, 26, 44, 133, 197, 217, 54, 116, 75, 24, 225, 241, 61, 157,
    65, 159, 180, 23, 13, 214, 76, 190, 220, 175, 151, 40, 119, 240, 98, 255,
    113, 193, 200, 39, 143, 108, 104, 168, 155, 230, 89, 28, 27, 18, 9, 152,
    78, 63, 6, 55, 0, 186, 31, 10, 25, 47, 201, 213, 208, 87, 73, 111,
    253, 37, 228, 97, 12, 66, 203, 150, 100, 95, 219, 173, 96, 35, 141, 154,
    109, 195, 196, 94, 62, 185, 146, 106, 189, 91, 7, 127, 118, 149, 237, 79,
    171, 132, 122, 128, 231, 120, 199, 229, 235, 115, 131, 107, 252, 56, 70, 125,
    71, 101, 179, 82, 99, 58, 5, 209, 239, 163, 166, 222, 158, 60, 2, 174,
    178, 123, 160, 246, 243, 42, 192, 172, 134, 3, 90, 84, 11, 245, 130, 212,
    126, 227, 223, 176, 216, 221, 33, 232, 124, 136, 162, 121, 88, 112, 183, 21,
]


def rotate(data: bytes) -> bytes:
    checksum = 0
    for byte in data:
        checksum ^= byte
    offset = (checksum % 11) % len(data)
    return data[len(data) - offset:] + data[:len(data) - offset] if offset else data


def sign(parts):
    encoded = [SALT] + [bytes(REMAP[b] for b in str(part).encode()) for part in parts]
    encoded.sort()  # bytewise
    first = hashlib.sha256(rotate(b"".join(encoded))).hexdigest().encode()
    return hashlib.sha256(rotate(first)).hexdigest()


def time_zone(stamp):
    offset = time.localtime(stamp).tm_gmtoff
    if time.localtime(stamp).tm_isdst > 0:
        offset -= 3600
    sign_char = "-" if offset < 0 else "+"
    offset = abs(offset)
    return "%s%02d:%02d" % (sign_char, offset // 3600, offset % 3600 // 60)


def hours_before(now, seconds, zone):
    """seconds of reading that ended at `now`, split into hour buckets (oldest first)."""
    buckets, end, left = [], now, seconds
    while left > 0:
        hour = (end - 1) - (end - 1) % 3600
        part = min(left, end - hour)
        buckets.append(dict(startOfHour=hour, timeZone=zone, readingTime=part, ttsTime=0))
        end, left = end - part, left - part
    return sorted(buckets, key=lambda b: b["startOfHour"])


def book_body(credentials, book_id, hours, guest_token, now, nonce):
    zone = time_zone(now)
    total = sum(h["readingTime"] for h in hours)
    body = dict(bookId=str(book_id), bookVersion=0, appId="", deviceId=credentials["deviceId"], installId="",
                summary="", progress=0, currentProgress=0, autoTime=0, isLecture=0, isResendReadingInfo=1,
                lectureTime=0, lectureTextTime=0, novalTime=0, ttsTime=0, finish=False, risk=0,
                readingTime=total, recordCreateTimeZone=zone, timestamp=now, random=nonce, hours=hours)
    parts = [str(credentials["vid"]), body["deviceId"], body["appId"], body["bookId"], "0", zone, str(total), "0"]
    parts += ["%d_%s_%d_%d" % (h["startOfHour"], h["timeZone"], h["readingTime"], h["ttsTime"]) for h in hours]
    body["signature"] = sign([guest_token, str(nonce), str(now), "_".join(parts)])
    return body


def batch(credentials, book_id, hours, guest_token, config_token, now):
    book = book_body(credentials, book_id, hours, guest_token, now, random.randint(0, 999))
    stamp, nonce = now * 1000 + random.randint(0, 999), random.randint(0, 999)
    return dict(books=[book], timestamp=stamp, random=nonce,
                signature=hashlib.sha256(("%d%s%d" % (stamp, config_token, nonce)).encode()).hexdigest())


def moon_vector(path):
    """The reference vector of moon's tests/source/wechat/app_spec.lua (a /book/read captured from
    the official app), read from a local copy of that file: it holds a real account id, so it is
    not copied into this repository."""
    text = open(os.path.expanduser(path), encoding="utf-8").read()
    concat = re.search(r"table\.concat\(\{(.*?)\},\s*\"_\"\)\s*\.\.\s*\"([^\"]*)\"", text, re.S)
    call = re.search(r"App\.sign\(\{\s*\"([^\"]*)\",\s*\"([^\"]*)\",\s*\"([^\"]*)\",\s*payload\s*\}\)\s*,\s*\"([0-9a-f]{64})\"",
                     text, re.S)
    if not concat or not call:
        raise SystemExit("no reference vector found in " + path)
    payload = "_".join(re.findall(r"\"([^\"]*)\"", concat.group(1))) + concat.group(2)
    return [call.group(1), call.group(2), call.group(3), payload], call.group(4)


def selftest(moon_spec=None):
    # A synthetic vector (spec/eink_readtime_spec.lua has the same one).
    payload = "_".join(["900000", "eink3346912250000000000000000000", "", "3300000001", "0", "+08:00", "150", "0"])
    vectors = [(["5ecdcfd7f", "321", "1795003600", payload + "_1795000800_+08:00_150_0"],
                "c0383972816cbcc1a1fcb586a2a48e411cfe3de16c12db9f06e3ee01843f8b5a", "synthetic")]
    if moon_spec:
        parts, expected = moon_vector(moon_spec)
        vectors.append((parts, expected, "moon's captured app request"))
    ok = True
    for parts, expected, label in vectors:
        got = sign(parts)
        print(f"sign() {label} vector:", "OK" if got == expected else "MISMATCH " + got)
        ok = ok and got == expected
    hours = hours_before(7210, 30, "+08:00")
    print("hour split:", [(h["startOfHour"], h["readingTime"]) for h in hours])
    return ok


def settings_text(path):
    return open(os.path.expanduser(path), encoding="utf-8").read()


def eink_credentials(text):
    block = re.search(r'\["eink"\]\s*=\s*\{(.*?)\n\s*\}', text, re.S)
    if not block:
        raise SystemExit("no e-ink credentials in the settings file (authorize in the plugin first)")
    values = dict(re.findall(r'\["([^"]+)"\]\s*=\s*"([^"]*)"', block.group(1)))
    for key in ("vid", "accessToken", "deviceId"):
        if not values.get(key):
            raise SystemExit(f"e-ink credentials incomplete: {key} missing")
    return values


def eink(method, path, credentials, body=None):
    headers = dict(HEADERS, vid=str(credentials["vid"]), accessToken=credentials["accessToken"])
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json; charset=UTF-8"
        data = json.dumps(body, separators=(",", ":")).encode()
    req = urllib.request.Request(BASE + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            return response.status, json.loads(response.read().decode("utf-8", "replace") or "{}")
    except urllib.error.HTTPError as err:
        text = err.read().decode("utf-8", "replace")
        return err.code, json.loads(text) if text.strip().startswith("{") else {"raw_length": len(text)}


def gateway(text, api, **params):
    key = re.search(r'\["api_key"\]\s*=\s*"([^"]*)"', text)
    if not key or not key.group(1):
        raise SystemExit("no gateway key in the settings file")
    req = urllib.request.Request(BASE + "/api/agent/gateway", method="POST",
                                 data=json.dumps(dict(api_name=api, skill_version="1.0.6", **params)).encode(),
                                 headers={"Authorization": "Bearer " + key.group(1), "Content-Type": "application/json",
                                          "User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=20) as response:
        return json.loads(response.read().decode("utf-8", "replace"))


def signing_params(credentials):
    status, config = eink("GET", "/config?token=1", credentials)
    token = config.get("token") if isinstance(config.get("token"), str) else ""
    status2, feature = eink("GET", "/feature?synckey=0", credentials)
    inner = feature.get("feature") if isinstance(feature.get("feature"), dict) else {}
    guest = inner.get("guest_token") if isinstance(inner.get("guest_token"), str) and inner.get("guest_token") else ""
    print(f"config?token=1: HTTP {status}, token present: {bool(token)}, fields: {sorted(config)[:12]}")
    print(f"feature: HTTP {status2}, guest_token present: {bool(guest)}"
          f" (else the app default), feature fields: {len(inner)}")
    return token, guest or DEFAULT_GUEST_TOKEN


def position(text, book_id):
    data = gateway(text, "/book/getprogress", bookId=book_id)
    node = data.get("book") if isinstance(data.get("book"), dict) else data
    return {k: node.get(k) for k in ("chapterUid", "chapterIdx", "chapterOffset", "progress")}


def reading_time(text, book_id):
    return gateway(text, "/book/readinfo", bookId=book_id).get("readingTime")


def send(path, book_id, seconds):
    if book_id not in APPROVED_BOOKS:
        raise SystemExit("refused: only the book approved for reading-time tests")
    if not 1 <= seconds <= 600:
        raise SystemExit("refused: 1..600 seconds")
    text = settings_text(path)
    credentials = eink_credentials(text)
    config_token, guest_token = signing_params(credentials)
    if not config_token:
        raise SystemExit("no config token: nothing sent")
    before_time, before_pos = reading_time(text, book_id), position(text, book_id)
    print(f"before: readingTime={before_time} position={before_pos}")
    now = int(time.time())
    hours = hours_before(now, seconds, time_zone(now))
    body = batch(credentials, book_id, hours, guest_token, config_token, now)
    status, result = eink("POST", "/book/batchUploadProgress", credentials, body)
    print(f"batchUploadProgress: HTTP {status}, response: {json.dumps(result, ensure_ascii=False)[:300]}"
          f" (hours sent: {[(h['startOfHour'] % 86400, h['readingTime']) for h in hours]})")
    time.sleep(5)
    after_time, after_pos = reading_time(text, book_id), position(text, book_id)
    print(f"after:  readingTime={after_time} (+{(after_time or 0) - (before_time or 0)}) position={after_pos}"
          f" unchanged={after_pos == before_pos}")


def main():
    parser = argparse.ArgumentParser(description="Check the e-ink offline reading-time upload")
    sub = parser.add_subparsers(dest="command", required=True)
    check = sub.add_parser("selftest", help="sign() against the reference vectors (offline)")
    check.add_argument("--moon-spec", help="a local copy of moon's tests/source/wechat/app_spec.lua")
    params = sub.add_parser("params", help="read the signing parameters (read-only)")
    params.add_argument("--settings", required=True)
    upload = sub.add_parser("send", help="upload reading time for the approved test book")
    upload.add_argument("--settings", required=True)
    upload.add_argument("--book-id", required=True)
    upload.add_argument("--seconds", type=int, required=True)
    upload.add_argument("--approved", action="store_true", help="confirm the owner approved this write")
    args = parser.parse_args()
    if args.command == "selftest":
        raise SystemExit(0 if selftest(args.moon_spec) else 1)
    if args.command == "params":
        signing_params(eink_credentials(settings_text(args.settings)))
    elif args.command == "send":
        if not args.approved:
            raise SystemExit("refused: pass --approved (owner-approved reading-time test)")
        send(args.settings, args.book_id, args.seconds)


if __name__ == "__main__":
    main()
