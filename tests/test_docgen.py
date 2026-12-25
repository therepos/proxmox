#!/usr/bin/env python3
# Purpose: Tests of scripts/docgen-pages.py: which scripts the page lists, and that their commands stay whole
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_docgen.py
# =============================================================================

import re
import subprocess
import sys
import unittest
from html.parser import HTMLParser

from harness import ROOT, TempCase

URL = "https://github.com/therepos/proxmox/raw/main/apps/"


def script(name, title="A Title", purpose="do a thing", boot=None, extra="", version="2026.01.02.3"):
    boot = boot if boot is not None else f"# bash <(wget -qLO- {URL}{name}?$(date +%s))"
    fence = "# " + "=" * 77
    return (f'#!/usr/bin/env bash\n{boot}\n# Name: {title}\n# Purpose: {purpose}\n{fence}\n{extra}\n'
            + (f'SCRIPT_VERSION="{version}"\n' if version else "") + "echo '<b>body</b>'\n")


class Page(HTMLParser):
    """The rows of the page: [name, version, purpose, command, download link] per section."""

    def __init__(self, text):
        super().__init__()
        self.rows, self.section, self.at = {}, None, None
        self.feed(text)

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "div" and a.get("class") == "row":
            self.row = {"name": "", "ver": "", "purpose": "", "cmd": None, "file": None}
            self.rows[self.section].append(self.row)
        elif tag == "button" and "data-cmd" in a:
            self.row["cmd"] = a["data-cmd"]
        elif tag == "a" and "download" in a:
            self.row["file"] = a["href"]
        self.at = {"h2": "section", "b": "name", "small": "ver", "p": "purpose"}.get(tag)

    def handle_endtag(self, tag):
        self.at = None

    def handle_data(self, data):
        if self.at == "section":
            self.section = data
            self.rows[data] = []
        elif self.at and self.section:
            self.row[self.at] += data


def build(folder, out="_site"):
    r = subprocess.run([sys.executable, "-B", str(ROOT / "scripts/docgen-pages.py"), str(out)], cwd=folder, text=True,
                       capture_output=True)
    if r.returncode:
        raise AssertionError(r.stderr)
    return Page((folder / out / "index.html").read_text()).rows


class Docgen(TempCase):
    def test_a_script_becomes_a_row(self):
        text = script("setup-a.sh")
        self.write("apps/setup-a.sh", text)
        rows = build(self.tmp)
        self.assertEqual(rows, {"Installers": [{
            "name": "A Title ", "ver": "v2026.01.02.3", "purpose": "Do a thing.",
            "cmd": f"bash <(wget -qLO- {URL}setup-a.sh?$(date +%s))", "file": "apps/setup-a.sh"}]})
        self.assertEqual((self.tmp / "_site/apps/setup-a.sh").read_text(), text)

    def test_only_main_scripts_are_listed(self):
        self.write("apps/setup-b.sh", script("setup-b.sh", "B"))
        self.write("apps/setup-a.sh", script("setup-a.sh", "A", version=None))
        self.write("apps/report-c.sh", script("report-c.sh", "C"))
        self.write("apps/a-part.sh", script("a-part.sh", boot='# Run by setup-a.sh, menu option "X". Not run directly.'))
        self.write("apps/setup-old.sh", script("setup-old.sh", "Old", extra="# Moved: setup-b.sh"))
        self.write("apps/a-helper.py", "print()\n")
        rows = build(self.tmp)
        self.assertEqual({s: [r["name"].strip() for r in v] for s, v in rows.items()},
                         {"Installers": ["A", "B"], "Reports": ["C"]})
        self.assertEqual(sorted(p.name for p in (self.tmp / "_site/apps").iterdir()),
                         ["report-c.sh", "setup-a.sh", "setup-b.sh"])

    def test_html_in_a_title_or_purpose_is_shown_as_text(self):
        self.write("apps/setup-a.sh", script("setup-a.sh", 'A & <b>"B"</b>', "x <script>alert(1)</script> & y."))
        row = build(self.tmp)["Installers"][0]
        self.assertEqual((row["name"].strip(), row["purpose"]), ('A & <b>"B"</b>', "X <script>alert(1)</script> & y."))

    def test_this_repo(self):
        out = self.tmp / "site"
        rows = build(ROOT, out)
        listed = [r for v in rows.values() for r in v]
        want = [p.name for p in sorted((ROOT / "apps").glob("*.sh")) if p.name.startswith(("setup-", "report-"))
                and "\n# Moved: " not in p.read_text()]
        self.assertEqual(sorted(r["file"][5:] for r in listed), sorted(want))
        for r in listed:
            with self.subTest(r["file"]):
                self.assertTrue(r["name"].strip() and r["purpose"] and re.fullmatch(r"v[\d.]+", r["ver"]))
                self.assertIn(f"/{r['file']}?", r["cmd"])
        for page in ("index.html", "github-app.html"):
            self.assertNotRegex((out / page).read_text(), r"\{(title|hint|sections|repo|github|check)\}")


if __name__ == "__main__":
    unittest.main()
