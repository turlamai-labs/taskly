#!/usr/bin/env python3
"""Reject desktop dependency regressions; historical prose and future Apple code are not runtime inputs."""
import argparse
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OLD = re.compile(r"(?i)\brivet(?:[-/\\.]|\b)|\brvt1\b")
# This script and the older pin checker necessarily name the forbidden framework.
CHECKERS = {"scripts/check-desktop-framework.py", "scripts/check-dependency-pins.sh"}
SOURCE_SUFFIXES = {".rkt", ".rktd", ".ts", ".tsx", ".js", ".mjs", ".cjs",
                   ".py", ".sh", ".cmd", ".bat", ".ps1", ".json", ".yml", ".yaml",
                   ".toml", ".lock", ".css", ".html"}
ROOT_INPUTS = {"glaze.rktd", "product.rktd", "taskly-acceptance.rktd",
               "package.json", "pnpm-lock.yaml", "glaze-schema.json",
               "README.md", "README.zh-CN.md"}
PREFIXES = ("racket/", "backend/", "apps/desktop/", "packages/core/",
            "scripts/", ".github/workflows/", "flatpak/")
OBSOLETE_FILES = {"rivet.rktd", "rivet-schema.json", "rivet-acceptance.rktd",
                  "racket/taskly/rivet-schema.rkt", "racket/tests/rivet-schema-test.rkt"}

def scan():
    tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT)
    errors = []
    for name in tracked.decode("utf-8").split("\0"):
        if not name or name in CHECKERS:
            continue
        path = ROOT / name
        if name in OBSOLETE_FILES:
            errors.append(f"{name}: obsolete desktop contract")
            continue
        if name not in ROOT_INPUTS and not (name.startswith(PREFIXES)
                and path.suffix.lower() in SOURCE_SUFFIXES):
            continue
        # Match executable references as well as stale current README guidance.
        # A historical comment is not a dependency; configuration and README
        # lines are checked in full, including workflow comments.
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if path.suffix in {".rkt", ".ts", ".tsx", ".js", ".mjs", ".cjs", ".py", ".sh"}:
                if line.lstrip().startswith((";", "//", "# ")):
                    continue
            if OLD.search(line):
                errors.append(f"{name}:{number}: obsolete desktop framework reference")
    return errors

def installed():
    inventory = subprocess.check_output(["raco", "pkg", "show", "--all"],
                                        cwd=ROOT, text=True)
    # The package name is the first field; auto-installed packages carry '*'.
    return [f"installed obsolete package: {line.strip().split()[0]}"
            for line in inventory.splitlines()
            if re.match(r"^\s*rivet(?:-[\w.-]+)?\*?(?:\s|$)", line, re.I)]

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--installed", action="store_true")
    args = parser.parse_args()
    errors = scan()
    if args.installed:
        errors.extend(installed())
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Desktop framework isolation: source/configuration clean"
          + ("; installed package inventory clean" if args.installed else ""))
    return 0

if __name__ == "__main__":
    sys.exit(main())
