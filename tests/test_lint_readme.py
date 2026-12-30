#!/usr/bin/env python3
# Purpose: Tests of scripts/lint-readme.py: which notes it rewrites, and which readmes it refuses
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_lint_readme.py
# =============================================================================

import subprocess
import sys
import unittest

from harness import ROOT, TempCase

GOOD = """## Usage

Sets up an app on the host.

## Structure

```
App
├── Install
└── <id>.pw
```

- **Install** - what it is for.
  - **Data** - kept on an update.
- **Password** - `<id>.pw` holds it.

## References

- [A long link](https://example.com/%s)

## Resources

- [Another](https://example.com)
""" % ("x" * 200)


class Readme(TempCase):
    def run_on(self, text, *args):
        f = self.write("a.md", text)
        r = subprocess.run([sys.executable, "-B", str(ROOT / "scripts/lint-readme.py"), *args, str(f)],
                           text=True, capture_output=True)
        self.assertEqual(r.stderr, "")
        return r, f.read_text()

    def fixed(self, text):
        return self.run_on(text, "--fix")[1]

    def notes(self, *lines):
        return GOOD.replace("- **Install** - what it is for.", "\n".join(lines))


class Check(Readme):
    def problems(self, text):
        r, after = self.run_on(text)
        self.assertEqual(after, text)          # a check changes nothing
        found = r.stdout.splitlines()
        self.assertEqual(r.returncode, 1 if found else 0, r)
        return found

    def test_a_correct_readme_passes(self):
        self.assertEqual(self.problems(GOOD), [])

    def test_the_readmes_of_this_repo_pass(self):
        files = [ROOT / "README.md", *sorted((ROOT / "docs").glob("*.md"))]
        r = subprocess.run([sys.executable, "-B", str(ROOT / "scripts/lint-readme.py"), *map(str, files)],
                           text=True, capture_output=True)
        self.assertEqual((r.returncode, r.stdout), (0, ""), r)

    def test_each_mistake_gives_one_problem(self):
        cases = {
            "Structure not second": GOOD.replace("## Structure", "## App"),
            "section twice": GOOD.replace("## References", "## App\n\n- a\n\n## App\n\n- b\n\n## References"),
            "small heading": GOOD.replace("- **Install**", "### Notes\n- **Install**"),
            "References not last": GOOD + "\n## App\n\n- text\n",
            "Usage of two lines": GOOD.replace("on the host.\n", "on the host.\nAnd more.\n"),
            "text outside a list": GOOD.replace("- **Install**", "Some text.\n- **Install**"),
            "too long": self.notes("- **Install** - " + "x" * 165),
            "tree with a comment": GOOD.replace("├── Install", "├── Install   what it does"),
            "sub-note indented by 3": GOOD.replace("  - **Data**", "   - **Data**"),
            "sub-note without a parent": self.notes("- **Install** - a.", "    - deeper"),
            "code first": self.notes("- `Install` - a"),
            "note that is only code": self.notes("- **Install** - `install`"),
            "colon label": self.notes("- **Install:** what it is for."),
            "numbered": self.notes("1. **Install:** what it is for."),
            "wrapped": self.notes("- **Install** - what", "  it is for."),
        }
        for name, text in cases.items():
            with self.subTest(name):
                self.assertNotEqual(text, GOOD)
                found = self.problems(text)
                self.assertEqual(len(found), 1, found)

    def test_it_must_start_with_usage(self):
        for text in ("# Title\n\n" + GOOD, GOOD.replace("## Usage", "## How to"), ""):
            self.assertTrue([p for p in self.problems(text) if 'start with "## Usage"' in p], text[:20])

    def test_an_open_code_block_is_found(self):
        self.assertIn("not closed", self.problems(GOOD + "\n```\n## Not a heading\n")[-1])

    def test_180_characters_fit(self):
        note = "- **Install** - "
        self.assertEqual(self.problems(self.notes(note + "x" * (180 - len(note)))), [])
        self.assertEqual(len(self.problems(self.notes(note + "x" * (181 - len(note))))), 1)


class Fix(Readme):
    def test_numbered_wrapped_and_code_labels_become_one_line_notes(self):
        text = self.notes("1. **`Install`:** what", "   it is", "   for.")
        self.assertEqual(self.fixed(text), self.notes("- **Install** - what it is for."))

    def test_a_label_that_needs_its_code_marks_keeps_them(self):
        text = self.notes("- **`<id>.pw`** - the password")
        self.assertEqual(self.fixed(text), text)

    def test_code_blocks_and_correct_text_stay(self):
        text = GOOD.replace("App\n├", "1. **a:** b\n   c\nApp\n├")
        self.assertEqual(self.fixed(text), text)
        r, _ = self.run_on(GOOD, "--fix")
        self.assertEqual((r.returncode, r.stdout), (0, ""))

    def test_a_second_run_changes_nothing(self):
        once = self.fixed(self.notes("1. **a:** b", "   c", "2. **d:** e", "", "text", "  - **f** - g", "    h"))
        self.assertEqual(self.fixed(once), once)

    def test_no_word_is_lost(self):
        text = self.notes("1. **a:** one", "   two", "", "   three", "- **b** - four", "  - five", "   six")
        self.assertEqual(self.fixed(text).replace("- **a** -", "1. **a:**").split(), text.split())


if __name__ == "__main__":
    unittest.main()
