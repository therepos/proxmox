#!/usr/bin/env python3
# Purpose: Repository files of pve-nosub.sh
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_pve_nosub.py
# =============================================================================

import unittest

from harness import Script, TempCase

SCRIPT = "apps/pve-nosub.sh"


class Sources(TempCase):
    def test_every_stanza_is_disabled(self):
        one = "Types: deb\nURIs: https://enterprise.proxmox.com/debian/pve\nSuites: trixie"
        for name, text in {
            "enabled": one + "\nEnabled: yes\n", "lower case": one + "\nenabled: true\n", "no line": one + "\n",
            "no final newline": one, "blank line at the end": one + "\n\n", "two stanzas": f"{one}\n\n{one}\n",
            "one of two set": f"{one}\nEnabled: true\n\n{one}\n",
        }.items():
            with self.subTest(name):
                f = self.write("x.sources", text)
                for _ in range(2):                          # a second run changes nothing
                    r = Script(SCRIPT).run(f'disable_sources_file "{f}"')
                    self.assertEqual(r.rc, 0, r)
                    stanzas = [s for s in f.read_text().split("\n\n") if s.strip()]
                    self.assertEqual(len(stanzas), text.count("Types:"))
                    for s in stanzas:
                        lines = s.strip().split("\n")
                        self.assertEqual([x for x in lines if x.lower().startswith("enabled")], ["Enabled: false"])
                        self.assertIn("Suites: trixie", lines)

    def test_only_proxmox_and_debian_lists_are_removed(self):
        go = {
            "pve-enterprise.list": "# deb https://enterprise.proxmox.com/debian/pve bookworm pve-enterprise\n",
            "pve-install-repo.list": "deb http://download.proxmox.com/debian/pve bookworm pve-no-subscription\n",
            "backports.list": "deb [arch=amd64] http://deb.debian.org/debian bookworm-backports main\n",
        }
        stay = {
            "webmin.list": "deb [signed-by=/usr/share/keyrings/w.gpg] https://download.webmin.com/download/newkey/repository stable contrib\n",
            "tailscale.list": "# Tailscale packages\ndeb https://pkgs.tailscale.com/stable/debian trixie main\n",
            "lookalike.list": "deb https://notdebian.org/debian stable main\n",
            "mixed.list": "deb http://deb.debian.org/debian trixie main\ndeb https://example.com/apt stable main\n",
            "note.list": "# nothing here\n",
        }
        for name, text in {**go, **stay}.items():
            self.write(f"d/{name}", text)
        r = Script(SCRIPT).run(self.call())
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(sorted(p.name for p in (self.tmp / "d").iterdir()), sorted(stay))

    def call(self):
        """The line of the PVE 9 branch that clears old lists."""
        (line,) = [x for x in Script(SCRIPT).text.split("\n") if x.startswith("    remove_own_lists ")]
        return line.replace("/etc/apt/sources.list.d", str(self.tmp / "d"))

    def test_no_lists_is_fine(self):
        (self.tmp / "d").mkdir()
        self.assertEqual(Script(SCRIPT).run(self.call()).rc, 0)


if __name__ == "__main__":
    unittest.main()
