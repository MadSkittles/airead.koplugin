#!/usr/bin/env python3
"""Create self-written sample files for the 本机书籍 (local books) tests.

make_local_books.py <folder>
  <folder>/山谷样章.epub            title 山谷样章, author 测试作者甲, with a cover
  <folder>/子文件夹/旧信札.epub      title 旧信札, author 测试作者乙, no cover
  <folder>/随手记.txt               plain text
  <folder>/封面.png, <folder>/.隐藏.epub   must not show up as books
Existing files are overwritten; nothing else in <folder> is touched.
"""
import pathlib
import struct
import sys
import zipfile
import zlib


def png(width, height):
    """Gray cover with dark horizontal bands (no external libraries)."""
    rows = []
    for y in range(height):
        shade = 60 if (y // 40) % 3 == 0 else 200
        rows.append(b"\x00" + bytes([shade]) * width)
    raw = zlib.compress(b"".join(rows), 9)

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", raw) + chunk(b"IEND", b"")


def epub(path, title, author, paragraphs, cover=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    manifest = ['<item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>',
                '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>']
    meta = ""
    if cover:
        manifest.append('<item id="cover" href="cover.png" media-type="image/png"/>')
        meta = '<meta name="cover" content="cover"/>'
    opf = f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>zh</dc:language>
<dc:identifier id="id">local-sample-{title}</dc:identifier>{meta}
</metadata>
<manifest>{''.join(manifest)}</manifest>
<spine toc="ncx"><itemref idref="ch1"/></spine>
</package>"""
    ncx = f"""<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
<head><meta name="dtb:uid" content="local-sample-{title}"/></head><docTitle><text>{title}</text></docTitle>
<navMap><navPoint id="p1" playOrder="1"><navLabel><text>第一章</text></navLabel><content src="ch1.xhtml"/></navPoint></navMap>
</ncx>"""
    body = "".join(f"<p>{text}</p>" for text in paragraphs)
    chapter = f"""<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title></head>
<body><h1>第一章</h1>{body}</body></html>"""
    with zipfile.ZipFile(path, "w") as book:
        book.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        book.writestr("META-INF/container.xml", """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>""", compress_type=zipfile.ZIP_DEFLATED)
        book.writestr("content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)
        book.writestr("toc.ncx", ncx, compress_type=zipfile.ZIP_DEFLATED)
        book.writestr("ch1.xhtml", chapter, compress_type=zipfile.ZIP_DEFLATED)
        if cover:
            book.writestr("cover.png", cover, compress_type=zipfile.ZIP_STORED)


def main():
    folder = pathlib.Path(sys.argv[1])
    lines = [f"这是本机书籍测试的第 {i} 段，用来检查书架能否读出书名、作者和封面。" for i in range(1, 40)]
    epub(folder / "山谷样章.epub", "山谷样章", "测试作者甲", lines, cover=png(300, 450))
    epub(folder / "子文件夹" / "旧信札.epub", "旧信札", "测试作者乙", lines[:10])
    (folder / "随手记.txt").write_text("\n".join(lines), encoding="utf-8")
    (folder / "封面.png").write_bytes(png(60, 90))
    epub(folder / ".隐藏.epub", "隐藏", "测试", lines[:2])
    print("ok", folder)


if __name__ == "__main__":
    main()
