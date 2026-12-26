#!/usr/bin/env python3
"""Prints the notes of every version in CHANGELOG.md as HTML, for the update window.

Sparkle marks the section that carries the installed app's build number. The style hides that section and
the older ones below it, so people see the notes of every version since theirs.
"""
import html
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parent.parent
STYLE = """<style>
.sparkle-installed-version, .sparkle-installed-version ~ section { display: none; }
h2 { font-size: 1.25em; margin: 1.2em 0 0.4em; }
section:first-of-type h2 { margin-top: 0; }
h3 { font-size: 1em; margin: 0.8em 0 0.3em; }
ul { margin: 0.3em 0; padding-left: 1.4em; }
li { margin: 0.3em 0; }
</style>"""


def inline(text):
    text = html.escape(text)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    text = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", text)
    return re.sub(r"\[([^\]]+)\]\((https://[^)\s]+)\)", r'<a href="\2">\1</a>', text)


def body(markdown):
    bullets = []
    for line in [*filter(None, map(str.strip, markdown.splitlines())), ""]:
        if line.startswith("- "):
            bullets.append(f"<li>{inline(line[2:])}</li>")
            continue
        if bullets:
            yield "<ul>\n" + "\n".join(bullets) + "\n</ul>"
            bullets = []
        if line.startswith("### "):
            yield f"<h3>{inline(line[4:])}</h3>"
        elif line:
            yield f"<p>{inline(line)}</p>"


def build_number(version):
    """The release workflow numbers a build by its commit count."""
    command = ["git", "-C", str(ROOT), "rev-list", "--count", f"v{version}"]
    return subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


print(STYLE)
versions = re.split(r"^## (.+)$", (ROOT / "CHANGELOG.md").read_text(encoding="utf-8"), flags=re.M)[1:]
for index in range(0, len(versions), 2):
    version, notes = versions[index : index + 2]
    # The newest version is the one on offer: nobody has it installed, and a dry run has no tag for it yet.
    build = f' data-sparkle-version="{build_number(version)}"' if index else ""
    print(f"<section{build}>", f"<h2>{html.escape(version)}</h2>", *body(notes), "</section>", sep="\n")
