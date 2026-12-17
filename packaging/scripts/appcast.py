#!/usr/bin/env python3
"""Writes the Sparkle appcast for one release, with its notes in every language of
packaging/metadata (the "What's new in <version>" section of each file).

  appcast.py --version 1.0.0 --build 42 --zip mobclean-1.0.0.zip --min-system 26.0 \
             --signature "sparkle:edSignature=... length=..." --out appcast.xml

The signature is what Sparkle's sign_update prints for the zip, and the minimum system the
app's LSMinimumSystemVersion, so Sparkle never offers it to a Mac that can't run it.
"""
import argparse
import email.utils
import html
import pathlib
import re
import time

REPO = "https://github.com/PierreVieira/mobclean"
METADATA = pathlib.Path(__file__).resolve().parent.parent / "metadata"


def whats_new(path: pathlib.Path, version: str) -> str:
    """The bullets under "# What's new in <version>", as HTML."""
    text = path.read_text(encoding="utf-8")
    m = re.search(rf"^# What's new in {re.escape(version)}\n(.*?)(?=^# |\Z)", text, re.S | re.M)
    if not m:
        raise SystemExit(f"{path.name}: no \"# What's new in {version}\" section")
    items = [line[2:].strip() for line in m.group(1).splitlines() if line.startswith("- ")]
    return "<ul>" + "".join(f"<li>{html.escape(i)}</li>" for i in items) + "</ul>"


def parse_signature(sig: str) -> dict:
    attrs = dict(re.findall(r'(\S+?)="?([^"\s]+)"?', sig))
    if "sparkle:edSignature" not in attrs or "length" not in attrs:
        raise SystemExit(f"not a sign_update output: {sig!r}")
    return attrs


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--version", required=True)
    p.add_argument("--build", required=True)
    p.add_argument("--zip", required=True, help="the zip's file name on the release")
    p.add_argument("--signature", required=True)
    p.add_argument("--min-system", required=True)
    p.add_argument("--out", required=True)
    a = p.parse_args()

    sig = parse_signature(a.signature)
    url = f"{REPO}/releases/download/v{a.version}/{a.zip}"
    notes = []
    # English first, without xml:lang: Sparkle falls back to it.
    for path in sorted(METADATA.glob("*.md"), key=lambda f: (f.stem != "en", f.stem)):
        lang = "" if path.stem == "en" else f' xml:lang="{path.stem}"'
        notes.append(f"      <description{lang}><![CDATA[{whats_new(path, a.version)}]]></description>")

    xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>mobclean</title>
    <link>{REPO}</link>
    <item>
      <title>{html.escape(a.version)}</title>
      <pubDate>{email.utils.formatdate(time.time(), usegmt=True)}</pubDate>
      <sparkle:version>{html.escape(a.build)}</sparkle:version>
      <sparkle:shortVersionString>{html.escape(a.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{html.escape(a.min_system)}</sparkle:minimumSystemVersion>
      <link>{REPO}/releases/tag/v{html.escape(a.version)}</link>
{chr(10).join(notes)}
      <enclosure url="{html.escape(url)}" type="application/octet-stream"
                 sparkle:edSignature="{sig['sparkle:edSignature']}" length="{sig['length']}"/>
    </item>
  </channel>
</rss>
"""
    pathlib.Path(a.out).write_text(xml, encoding="utf-8")


if __name__ == "__main__":
    main()
