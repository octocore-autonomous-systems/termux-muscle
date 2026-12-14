# SPDX-License-Identifier: MPL-2.0
"""Run the advisory command in a disposable repository."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


CHECK = Path(__file__).resolve().parents[2] / "scripts" / "check_numeric_literals.py"


class NumericReview(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git("init", "-q")

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.root, check=True)

    def scan(self, *args):
        return subprocess.check_output(
            [sys.executable, "-B", CHECK, *args], cwd=self.root, text=True
        ).splitlines()

    def add(self, name, source):
        (self.root / name).write_text(source, encoding="utf-8")
        self.git("add", "--", name)

    def test_status_and_guard(self):
        self.add("probe.c", "char data[256];\nif (n > 256U) return 73;\n_exit(127);\n")
        self.add("fixture.h", "char first[42];\nchar second[42];\n")
        self.assertEqual(self.scan(), [
            "fixture.h:1,2: review bound 42",
            "probe.c:1,2: review bound 256",
            "probe.c:3: review exit 127",
            "probe.c:2: review exit 73",
        ])

    def test_intentional(self):
        self.add("test.c", r'''
            if (result == 0) return 0;
            if (fread(&header, sizeof header, 1, file) != 1) return 1;
            size_t size = strlen(name) + 1;
            assert(WEXITSTATUS(status) == 69);
            return 69; /* numeric-ok: simulate absent PT_INTERP */
            exit(22); // numeric-ok: mock curl HTTP failure
            /* exit(90);
               return 73; */
            puts("exit(42);");
            enum { UNAVAILABLE = 88 };
            return UNAVAILABLE;
            char one[32];
            items[32] = 5;
        ''')
        self.assertEqual(self.scan(), [])

    def test_working_tree_against_base(self):
        self.add("file.c", "exit(82);\nchar buf[80];\n")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.org",
                 "commit", "--no-gpg-sign", "-qm", "base")
        with (self.root / "file.c").open("a") as out:
            out.write("if (n >= 80) return 99; // numeric-ok:\n")
        self.add("new.c", "return 31;\n")
        self.assertEqual(self.scan("--base", "HEAD"), [
            "file.c:2,3: review bound 80",
            "file.c:3: review exit 99",
            "new.c:1: review exit 31",
        ])


if __name__ == "__main__":
    unittest.main()
