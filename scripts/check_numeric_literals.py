# SPDX-License-Identifier: MPL-2.0
"""Advisory review of C exit statuses and repeated numeric bounds."""

import argparse
from collections import defaultdict
from pathlib import Path
import re
import subprocess


# Preserve line numbers while skipping comments and quoted tokens.
SKIP = re.compile(r"""//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'""", re.S)
NUMBER = r"([1-9][0-9]*)[uUlL]*\b(?!\.)"
STATUS = re.compile(r"\b(?:return\s+|(?:_exit|exit)\s*)\(?\s*" + NUMBER + r"\s*\)?\s*;")
# Recognize simple declarations, not ordinary reads like argv[4].
EXTENT = re.compile(r"\b\w+\s+\**\w+\s*\[\s*" + NUMBER + r"\s*\]")
LIMIT = re.compile(r"(?<![<>-])(?:<=?|>=?|==)\s*" + NUMBER + r"(?!\s*[*+/])")
EXCEPTION = re.compile(r"^(?://|/\*)\s*numeric-ok:\s*\w")


def findings(source):
    """Group by rule and value. A bound needs an array extent and a second use."""
    exceptions = set()

    def blank(match):
        if EXCEPTION.match(match[0]):
            exceptions.add(source.count("\n", 0, match.start()) + 1)
        return re.sub(r"[^\n]", " ", match[0])

    lines = SKIP.sub(blank, source).splitlines()
    hits = defaultdict(list)
    extents = set()
    for line, code in enumerate(lines, 1):
        if line in exceptions or code.lstrip().startswith("#"):
            continue
        for match in STATUS.finditer(code):
            value = match[1]
            if int(value) > 1:
                hits["exit", value].append(line)
        for match in EXTENT.finditer(code):
            extents.add(match[1])
            hits["bound", match[1]].append(line)
        if not re.search(r"\bargc\b", code):
            for match in LIMIT.finditer(code):
                hits["bound", match[1]].append(line)
    return {
        (rule, value): numbers
        for (rule, value), numbers in hits.items()
        if rule == "exit" or (value in extents and int(value) >= 4 and len(numbers) > 1)
    }


def git(*args):
    return subprocess.check_output(["git", *args], text=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", help="only groups with more hits than at this Git revision")
    args = parser.parse_args()
    base = {}
    if args.base:
        revision = git("rev-parse", "--verify", "--end-of-options", args.base + "^{commit}").strip()
        base = set(git("ls-tree", "-r", "--name-only", "-z", revision).split("\0"))
    files = git("ls-files", "-z", "--", "*.c", "*.h").split("\0")
    for name in sorted(set(files) - {""}):
        path = Path(name)
        if path.is_symlink() or not path.is_file():
            continue
        current = findings(path.read_text(encoding="utf-8"))
        if not current:
            continue
        old = findings(git("show", f"{revision}:{name}")) if args.base and name in base else {}
        for (rule, value), numbers in sorted(current.items()):
            if len(numbers) > len(old.get((rule, value), [])):
                where = ",".join(map(str, sorted(set(numbers))))
                print(f"{path}:{where}: review {rule} {value}")


if __name__ == "__main__":
    main()
