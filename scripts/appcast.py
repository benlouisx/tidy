#!/usr/bin/env python3
"""Adds one release of Tidy to its Sparkle appcast (the update feed at https://tidy.here/appcast.xml).

scripts/release.sh calls this after it has signed the update zip with Sparkle's sign_update. The newest
release goes first. A release whose build number is already in the feed is refused, so a feed never
offers two copies of one version.

usage: appcast.py --appcast <appcast.xml> --version 1.0.0 --build 202612031200 \
                  --url https://github.com/<owner>/<repo>/releases/download/v1.0.0/Tidy-1.0.0.zip \
                  --signature 'sparkle:edSignature="..." length="12345"' [--min-system 14.0]
       appcast.py --appcast <appcast.xml> --init      write an empty feed (no releases yet)
"""
import argparse, os, re, sys, xml.dom.minidom
from email.utils import formatdate
from xml.sax.saxutils import escape

EMPTY = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Tidy</title>
    <link>https://tidy.here/appcast.xml</link>
    <description>Updates for Tidy, the free, open source app that tidies your Mac.</description>
    <language>en</language>
  </channel>
</rss>
"""

def main():
    a = argparse.ArgumentParser()
    a.add_argument("--appcast", required=True)
    a.add_argument("--init", action="store_true")
    a.add_argument("--version"); a.add_argument("--build"); a.add_argument("--url"); a.add_argument("--signature")
    a.add_argument("--min-system", default="14.0")
    o = a.parse_args()

    if o.init:
        if os.path.exists(o.appcast):
            sys.exit(f"appcast: {o.appcast} already exists, left as it is")
        open(o.appcast, "w", encoding="utf-8").write(EMPTY)
        print(f"appcast: wrote an empty feed to {o.appcast}")
        return

    for k in ("version", "build", "url", "signature"):
        if not getattr(o, k):
            sys.exit(f"appcast: --{k} is required")
    if not re.fullmatch(r'sparkle:edSignature="[A-Za-z0-9+/=]+" length="\d+"', o.signature.strip()):
        sys.exit(f"appcast: that doesn't look like sign_update's output: {o.signature!r}")
    if not o.url.startswith("https://"):
        sys.exit("appcast: the download URL must be https")

    feed = open(o.appcast, encoding="utf-8").read() if os.path.exists(o.appcast) else EMPTY
    if f"<sparkle:version>{escape(o.build)}</sparkle:version>" in feed:
        sys.exit(f"appcast: build {o.build} is already in the feed")

    item = f"""    <item>
      <title>Tidy {escape(o.version)}</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{escape(o.build)}</sparkle:version>
      <sparkle:shortVersionString>{escape(o.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(o.min_system)}</sparkle:minimumSystemVersion>
      <enclosure url="{escape(o.url, {'"': '&quot;'})}" type="application/octet-stream" {o.signature.strip()}/>
    </item>
"""
    anchor = "    <language>en</language>\n"
    if anchor not in feed:
        sys.exit("appcast: the feed doesn't have the expected <language> line to add after")
    feed = feed.replace(anchor, anchor + item, 1)
    xml.dom.minidom.parseString(feed.encode("utf-8"))   # still well-formed, or stop before writing
    open(o.appcast, "w", encoding="utf-8").write(feed)
    print(f"appcast: added Tidy {o.version} (build {o.build}) to {o.appcast}")

if __name__ == "__main__":
    main()
