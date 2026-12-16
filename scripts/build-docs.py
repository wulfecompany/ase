#!/usr/bin/env python3
"""Renders CHANGELOG.md for the help site and for Sparkle's update window.

  scripts/build-docs.py                 writes docs/changelog.html
  scripts/build-docs.py --notes 0.1.0   prints that version's notes as HTML (for appcast.xml)
"""
import html, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

def inline(text):
    text = html.escape(text, quote=False)
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"`(.+?)`", r"<code>\1</code>", text)
    text = re.sub(r"\[(.+?)\]\((https?://[^)]+)\)", r'<a href="\2">\1</a>', text)
    return text

def render(lines):
    out, in_list = [], False
    for line in lines:
        if line.startswith("- "):
            if not in_list:
                out.append("<ul>"); in_list = True
            out.append(f"<li>{inline(line[2:])}</li>")
            continue
        if in_list:
            out.append("</ul>"); in_list = False
        if line.startswith("### "):
            out.append(f"<h3>{inline(line[4:])}</h3>")
        elif line.strip():
            out.append(f"<p>{inline(line)}</p>")
    if in_list:
        out.append("</ul>")
    return "\n".join(out)

def sections():
    text = (ROOT / "CHANGELOG.md").read_text()
    parts = re.split(r"^## ", text, flags=re.M)[1:]
    for part in parts:
        head, *body = part.splitlines()
        version = head.split(" ")[0]
        yield version, head, body

def notes(version):
    for v, _, body in sections():
        if v == version:
            return render(body)
    sys.exit(f"CHANGELOG.md has no section for {version}")

def page():
    releases = "\n".join(
        f'<section class="release" id="v{v}"><h2>{inline(head)}</h2>\n{render(body)}</section>'
        for v, head, body in sections())
    return f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>What's new in Ase</title><link rel="stylesheet" href="style.css"><link rel="icon" href="images/icon.png"></head>
<body>
<header class="top"><div class="inner"><img src="images/icon.png" alt=""><div><h1>What's new in Ase</h1>
<p>Every version, newest first. Ase updates itself; this is what changed.</p></div>
<nav><a href="index.html">Help</a><a href="https://github.com/wulfecompany/ase/releases">Downloads</a></nav></div></header>
<div class="layout" style="grid-template-columns: 1fr; max-width: 820px"><main>
{releases}
</main></div></body></html>
"""

if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--notes":
        print(notes(sys.argv[2]))
    else:
        (ROOT / "docs" / "changelog.html").write_text(page())
        print("Wrote docs/changelog.html")
