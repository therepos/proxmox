#!/usr/bin/env python3
# Purpose: Report Storage (webmin-disk.sh): sizes, and a report that always reaches its checks
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_webmin_disk.py
# =============================================================================

import time
import unittest

from harness import Script, TempCase

SCRIPT = "apps/webmin-disk.sh"
DF = """case "$*" in *pcent*) printf 'Use%%\\n 42%%\\n' ;; *) printf 'B\\n 107374182400\\n' ;; esac"""


class Report(TempCase):
    def report(self, du, docker="exit 1", **env):
        return Script(SCRIPT).main("report", env={"MEDIA": str(self.tmp), **env}, stubs={
            "du": du, "df": DF, "docker": docker, "journalctl": "echo 'Archived logs take up 1.2G in the file system.'"})

    def test_checks_follow_when_du_fails(self):
        for name, du in {"a file vanished": "printf '9G\\t/\\n5G\\t/var\\n'; exit 1", "nothing to list": "exit 1"}.items():
            with self.subTest(name):
                r = self.report(du)
                self.assertEqual(r.rc, 0, r)
                self.assertIn("2 passed, 1 warning", r.out)
                self.assertIn("To fix:", r.out)

    def test_the_saved_report_replaces_a_link_and_never_follows_it(self):
        mine, out = self.write("mine", "keep"), self.tmp / "report.txt"
        out.symlink_to(mine)
        r = self.report("printf '9G\\t/\\n5G\\t/var\\n'", REPORT_FILE=str(out))
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(mine.read_text(), "keep")
        self.assertFalse(out.is_symlink())
        time.sleep(0.5)
        self.assertIn("Report complete", out.read_text())
        self.assertIn("5G", out.read_text())

    def test_checks_follow_when_docker_fails_halfway(self):
        r = self.report("exit 0", docker='[ "$1" = info ]')
        self.assertEqual(r.rc, 0, r)
        self.assertIn("3 passed", r.out)

    def test_a_long_image_list_does_not_end_the_report(self):
        docker = ("case \"$1 $2\" in 'image ls') for i in $(seq 20000); do printf '5GB\\tsha%s\\tapp:%s\\n' $i $i; done ;;"
                  " 'system df') case \"$*\" in *format*) printf 'Images\\t1GB (3%%)\\n' ;; esac ;; esac")
        r = self.report("exit 0", docker=docker)
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(r.out.count(" unused  app:"), 15)
        self.assertIn("3 passed", r.out)


class Sizes(unittest.TestCase):
    def test_docker_sizes(self):
        for text, size in {"0B": 0, "1.53kB": 1530, "3.8MB": 3800000, "5.109GB": 5109000000}.items():
            with self.subTest(text):
                self.assertEqual(Script(SCRIPT).run(f"to_bytes {text}").out, str(size))

    def test_journal_sizes(self):
        for line, size in {"take up 1.2G in": 1288490189, "take up 8.0M in": 8388608, "": 0}.items():
            with self.subTest(line):
                self.assertEqual(Script(SCRIPT).run("journal_bytes", stubs={"journalctl": f"echo '{line}'"}).out, str(size))

    def test_only_images_and_build_cache_count_as_spare(self):
        df = "printf 'Images\\t5GB (30%%)\\nContainers\\t1GB\\nLocal Volumes\\t9GB\\nBuild Cache\\t2GB\\n'"
        self.assertEqual(Script(SCRIPT).run("docker_spare", stubs={"docker": df}).out, "7000000000")


if __name__ == "__main__":
    unittest.main()
