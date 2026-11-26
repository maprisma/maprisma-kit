#!/usr/bin/env python3
"""Bump the pinned maprisma-kit git ref across Maprisma app pubspec.yaml files.

Resolves tags or branch names in this maprisma-kit repository to their full 40-char
commit SHA (required so Dart pub unifies maprisma_ui's transitive path dependency on
maprisma_core_kit cleanly) and records the symbolic ref as a trailing comment.

Usage:
    python3 tools/bump-kit.py <tag-or-sha> <repo-or-pubspec> [...]
    python3 tools/bump-kit.py --dry-run v0.1.0 /mnt/Data/Projects/maprisma-my-apps
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

REF_PATTERN = re.compile(
    r"(url:\s*[^\n]*maprisma-kit(?:\.git)?\s*\n\s*ref:\s*)([^\n]+)",
    re.MULTILINE,
)
SHA40 = re.compile(r"^[0-9a-f]{40}$")


def resolve_ref(ref: str, repo_root: Path) -> str:
    if SHA40.match(ref):
        return ref
    result = subprocess.run(
        ["git", "-C", str(repo_root), "rev-parse", "--verify", f"{ref}^{{commit}}"],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode == 0:
        sha = result.stdout.strip()
        if SHA40.match(sha):
            return f"{sha} # {ref}"
    print(
        f"Error: cannot resolve maprisma-kit ref {ref!r} to a 40-char commit SHA in {repo_root}.",
        file=sys.stderr,
    )
    raise SystemExit(1)


def find_pubspecs(targets: list[Path]) -> list[Path]:
    found: list[Path] = []
    for target in targets:
        if target.is_file() and target.name == "pubspec.yaml":
            found.append(target)
        elif target.is_dir():
            for pubspec in sorted(target.rglob("pubspec.yaml")):
                parts = set(pubspec.parts)
                if ".dart_tool" in parts or "build" in parts or "target" in parts:
                    continue
                found.append(pubspec)
    return found


def bump_file(path: Path, ref_line: str, dry_run: bool) -> int:
    text = path.read_text(encoding="utf-8")
    updated, count = REF_PATTERN.subn(rf"\g<1>{ref_line}", text)
    if count > 0 and updated != text:
        action = "Would update" if dry_run else "Updated"
        print(f"{action} {path} ({count} ref{'s' if count != 1 else ''})")
        if not dry_run:
            path.write_text(updated, encoding="utf-8")
        return count
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Bump pinned maprisma-kit git refs in pubspec.yaml files.")
    parser.add_argument("new_ref", help="New git tag or 40-char commit SHA (e.g. v0.1.0)")
    parser.add_argument("paths", nargs="+", type=Path, help="Repo directories or pubspec.yaml paths")
    parser.add_argument("--dry-run", action="store_true", help="Print planned changes without writing")
    args = parser.parse_args(argv)

    repo_root = Path(__file__).resolve().parent.parent
    ref_line = resolve_ref(args.new_ref, repo_root)

    pubspecs = find_pubspecs(args.paths)
    if not pubspecs:
        print("No pubspec.yaml files found.", file=sys.stderr)
        return 1

    total = 0
    for pubspec in pubspecs:
        total += bump_file(pubspec, ref_line, args.dry_run)

    if total == 0:
        print("No maprisma-kit refs needed updating.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
