#!/usr/bin/env python3
"""Release maprisma-kit versions and move Maprisma apps onto them.

Since kit 0.5.0 apps depend on the kit by version range, not by commit SHA:

    maprisma_ui:
      git:
        url: https://github.com/maprisma/maprisma-kit.git
        path: packages/maprisma_ui
        tag_pattern: v{{version}}
      version: ^0.5.0

Dart pub (SDK >= 3.9) picks the newest `vX.Y.Z` tag that fits the range and
writes the resolved commit into pubspec.lock, so builds stay reproducible.
Never write `ref: <sha>` again: it cannot be unified with maprisma_ui's own
tag_pattern dependency on maprisma_core_kit.

Every command is a dry run unless `--write` is given.

    # 1. kit: set both package versions, maprisma_ui's maprisma_core_kit
    #    range and a CHANGELOG stub (then edit CHANGELOG + commit yourself)
    python3 tools/bump-kit.py release 0.5.1 [--date 2026-12-09] [--write]

    # 2. kit: create the annotated tag v0.5.1 on HEAD (never pushes)
    python3 tools/bump-kit.py tag 0.5.1 [--write]

    # 3. apps (and their *_core packages): kit dependencies -> tag_pattern +
    #    ^0.5.1 (--exact writes `version: 0.5.1`; --url overrides the git url,
    #    e.g. a file:// mirror for checks); SDK lower bounds < 3.9.0 -> ^3.9.0
    python3 tools/bump-kit.py consumers 0.5.1 /mnt/Data/Projects [...] [--exact] [--write]
"""

from __future__ import annotations

import argparse
import datetime as _dt
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

KIT_PACKAGES = ("maprisma_core_kit", "maprisma_ui")
TAG_PATTERN = "v{{version}}"
MIN_SDK = (3, 9, 0)
SKIP_DIRS = {"dist", ".flutter-previews", "build", ".dart_tool", "target", ".git", "node_modules"}
VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
KIT_URL_RE = re.compile(r"maprisma-kit(?:\.git)?/?$")
ENTRY_RE = re.compile(r"^(?P<indent>[ ]*)(?P<name>maprisma_core_kit|maprisma_ui):[ ]*(?:#.*)?$")
KEY_RE = re.compile(r"^(?P<indent>[ ]*)(?P<key>[A-Za-z_][\w-]*):[ ]*(?P<value>.*?)[ ]*$")
TOP_VERSION_RE = re.compile(r"^version:[ ]*(\S+)[ ]*$", re.MULTILINE)
SDK_RE = re.compile(r"^(?P<lead>[ ]+sdk:[ ]*)(?P<value>.+?)[ ]*$")


class BumpError(Exception):
    pass


def parse_version(text: str) -> tuple[int, int, int]:
    match = VERSION_RE.match(text)
    if not match:
        raise BumpError(f"not a plain X.Y.Z version: {text!r}")
    return (int(match[1]), int(match[2]), int(match[3]))


def _unquote(value: str) -> str:
    value = value.split(" #", 1)[0].strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
        return value[1:-1]
    return value


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def _is_content(line: str) -> bool:
    stripped = line.strip()
    return bool(stripped) and not stripped.startswith("#")


@dataclass
class KitEntry:
    name: str
    start: int  # line index of `maprisma_xxx:`
    end: int  # exclusive; trailing blank/comment lines stay outside
    indent: int
    url: str
    path: str | None


def find_kit_entries(lines: list[str]) -> list[KitEntry]:
    """Kit git dependencies, whatever order url/ref/path/tag_pattern have."""
    entries: list[KitEntry] = []
    i = 0
    while i < len(lines):
        match = ENTRY_RE.match(lines[i])
        if not match:
            i += 1
            continue
        indent = len(match["indent"])
        end = i + 1
        last = i
        while end < len(lines):
            if _is_content(lines[end]):
                if _indent(lines[end]) <= indent:
                    break
                last = end
            end += 1
        end = last + 1
        git_url = git_path = None
        git_indent: int | None = None
        in_git = False
        for line in lines[i + 1 : end]:
            key = KEY_RE.match(line) if _is_content(line) else None
            if not key:
                continue
            level = len(key["indent"])
            if in_git and level <= git_indent:
                in_git = False
            if in_git:
                if key["key"] == "url":
                    git_url = _unquote(key["value"])
                elif key["key"] == "path":
                    git_path = _unquote(key["value"])
            elif key["key"] == "git" and not key["value"] and git_indent is None:
                in_git = True
                git_indent = level
        if git_url and KIT_URL_RE.search(git_url):
            entries.append(KitEntry(match["name"], i, end, indent, git_url, git_path))
            i = end
        else:
            i += 1
    return entries


def render_entry(entry: KitEntry, constraint: str, url: str | None) -> list[str]:
    pad = " " * entry.indent
    path = entry.path or f"packages/{entry.name}"
    return [
        f"{pad}{entry.name}:\n",
        f"{pad}  git:\n",
        f"{pad}    url: {url or entry.url}\n",
        f"{pad}    path: {path}\n",
        f"{pad}    tag_pattern: {TAG_PATTERN}\n",
        f"{pad}  version: {constraint}\n",
    ]


def sdk_lower_bound(value: str) -> tuple[int, int, int] | None:
    value = _unquote(value)
    match = re.match(r"^\^(\d+)\.(\d+)\.(\d+)", value) or re.match(r"^>=\s*(\d+)\.(\d+)\.(\d+)", value)
    if not match:
        return None
    return (int(match[1]), int(match[2]), int(match[3]))


def raise_sdk(lines: list[str]) -> bool:
    """Set `environment: sdk:` to ^3.9.0 when its lower bound is older."""
    in_env = False
    for i, line in enumerate(lines):
        if _is_content(line) and _indent(line) == 0:
            in_env = line.startswith("environment:")
            continue
        if not in_env:
            continue
        match = SDK_RE.match(line.rstrip("\n"))
        if match:
            bound = sdk_lower_bound(match["value"])
            if bound is None or bound >= MIN_SDK:
                return False
            lines[i] = f"{match['lead']}^{'.'.join(map(str, MIN_SDK))}\n"
            return True
    return False


def rewrite_pubspec(text: str, constraint: str, url: str | None = None) -> tuple[str, list[str]]:
    """Return (new text, change notes). Untouched when there is no kit git dependency."""
    lines = text.splitlines(keepends=True)
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    entries = find_kit_entries(lines)
    if not entries:
        return text, []
    notes: list[str] = []
    for entry in reversed(entries):
        new = render_entry(entry, constraint, url)
        if lines[entry.start : entry.end] != new:
            old = "".join(lines[entry.start : entry.end])
            ref = re.search(r"ref:\s*([^\n]+)", old)
            ver = re.search(r"^\s*version:\s*([^\n]+)", old, re.MULTILINE)
            was = ref[1].strip() if ref else (ver[1].strip() if ver else "?")
            notes.append(f"{entry.name}: {was} -> tag_pattern + {constraint}")
            lines[entry.start : entry.end] = new
    notes.reverse()
    if raise_sdk(lines):
        notes.append("environment sdk -> ^3.9.0")
    new_text = "".join(lines)
    if not text.endswith("\n"):
        new_text = new_text[:-1]
    return new_text, notes


def find_pubspecs(targets: list[Path], kit_root: Path) -> list[Path]:
    found: list[Path] = []
    kit_root = kit_root.resolve()
    for target in targets:
        if target.is_file() and target.name == "pubspec.yaml":
            candidates = [target]
        elif target.is_dir():
            candidates = []
            for pubspec in sorted(target.rglob("pubspec.yaml")):
                rel = pubspec.relative_to(target).parts[:-1]
                if any(part in SKIP_DIRS for part in rel):
                    continue
                candidates.append(pubspec)
        else:
            raise BumpError(f"no such file or directory: {target}")
        for pubspec in candidates:
            resolved = pubspec.resolve()
            if resolved == kit_root or kit_root in resolved.parents:
                continue  # the kit's own pubspecs belong to `release`
            if pubspec not in found:
                found.append(pubspec)
    return found


def cmd_consumers(args: argparse.Namespace) -> int:
    version = args.version
    parse_version(version)
    constraint = version if args.exact else f"^{version}"
    changed = 0
    for pubspec in find_pubspecs(args.paths, args.kit_root):
        text = pubspec.read_text(encoding="utf-8")
        new_text, notes = rewrite_pubspec(text, constraint, args.url)
        if new_text == text:
            continue
        changed += 1
        print(f"{'Updated' if args.write else 'Would update'} {pubspec}")
        for note in notes:
            print(f"    {note}")
        if args.write:
            pubspec.write_text(new_text, encoding="utf-8")
    if changed == 0:
        print("No maprisma-kit dependencies needed updating.")
    elif not args.write:
        print(f"Dry run: {changed} file(s) would change. Add --write to apply.")
    return 0


def _top_version(text: str) -> str | None:
    match = TOP_VERSION_RE.search(text)
    return match[1] if match else None


def changelog_stub(text: str, version: str, date: str) -> str:
    if re.search(rf"^## \[{re.escape(version)}\]", text, re.MULTILINE):
        return text
    stub = f"## [{version}] - {date}\n\n### Changed\n- TODO: describe the changes.\n\n"
    match = re.search(r"^## \[", text, re.MULTILINE)
    if match:
        return text[: match.start()] + stub + text[match.start() :]
    return text.rstrip("\n") + "\n\n" + stub


def _core_kit_block(ui_text: str) -> str | None:
    lines = ui_text.splitlines(keepends=True)
    for entry in find_kit_entries(lines):
        if entry.name == "maprisma_core_kit":
            return "".join(lines[entry.start : entry.end])
    return None


def cmd_release(args: argparse.Namespace) -> int:
    version = args.version
    new = parse_version(version)
    root: Path = args.kit_root
    core = root / "packages/maprisma_core_kit/pubspec.yaml"
    ui = root / "packages/maprisma_ui/pubspec.yaml"
    changelog = root / "CHANGELOG.md"
    for path in (core, ui, changelog):
        if not path.is_file():
            raise BumpError(f"missing {path}")
    current = _top_version(core.read_text(encoding="utf-8"))
    if current and VERSION_RE.match(current) and parse_version(current) > new:
        raise BumpError(f"{version} is older than the current {current}")
    plans: list[tuple[Path, str, str]] = []
    for path in (core, ui):
        text = path.read_text(encoding="utf-8")
        new_text, count = TOP_VERSION_RE.subn(f"version: {version}", text, count=1)
        if count != 1:
            raise BumpError(f"no top-level version: line in {path}")
        if path == ui:
            if _core_kit_block(new_text) is None:
                raise BumpError(f"{ui} has no maprisma_core_kit git dependency on the kit")
            new_text, _ = rewrite_pubspec(new_text, f"^{version}")
        plans.append((path, text, new_text))
    date = args.date or _dt.date.today().isoformat()
    text = changelog.read_text(encoding="utf-8")
    plans.append((changelog, text, changelog_stub(text, version, date)))
    for path, old, new_text in plans:
        if old == new_text:
            continue
        print(f"{'Updated' if args.write else 'Would update'} {path}")
        if args.write:
            path.write_text(new_text, encoding="utf-8")
    if not args.write:
        print("Dry run. Add --write to apply.")
    else:
        print(f"Next: edit CHANGELOG.md, commit, then `tools/bump-kit.py tag {version} --write`.")
    return 0


def _git(root: Path, *argv: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", "-C", str(root), *argv], capture_output=True, text=True, check=False)


def cmd_tag(args: argparse.Namespace) -> int:
    version = args.version
    parse_version(version)
    root: Path = args.kit_root
    tag = f"v{version}"
    problems: list[str] = []
    status = _git(root, "status", "--porcelain")
    if status.returncode != 0:
        raise BumpError(f"{root} is not a git checkout")
    if status.stdout.strip():
        problems.append("working tree is not clean")
    for package in KIT_PACKAGES:
        shown = _git(root, "show", f"HEAD:packages/{package}/pubspec.yaml")
        if shown.returncode != 0:
            problems.append(f"HEAD has no packages/{package}/pubspec.yaml")
            continue
        if _top_version(shown.stdout) != version:
            problems.append(f"{package} version in HEAD is {_top_version(shown.stdout)}, not {version}")
        if package == "maprisma_ui":
            block = _core_kit_block(shown.stdout) or ""
            if f"version: ^{version}\n" not in block or f"tag_pattern: {TAG_PATTERN}" not in block:
                problems.append(f"maprisma_ui does not depend on maprisma_core_kit tag_pattern ^{version}")
    log = _git(root, "show", "HEAD:CHANGELOG.md").stdout
    if not re.search(rf"^## \[{re.escape(version)}\]", log, re.MULTILINE):
        problems.append(f"CHANGELOG.md in HEAD has no [{version}] section")
    if _git(root, "rev-parse", "--verify", "--quiet", f"refs/tags/{tag}").returncode == 0:
        problems.append(f"tag {tag} already exists")
    if problems:
        for problem in problems:
            print(f"Error: {problem}", file=sys.stderr)
        return 1
    if not args.write:
        print(f"Would run: git tag -a {tag} -m 'Maprisma Kit {version}' (on HEAD). Add --write to tag.")
        return 0
    result = _git(root, "tag", "-a", tag, "-m", f"Maprisma Kit {version}")
    if result.returncode != 0:
        raise BumpError(f"git tag failed: {result.stderr.strip()}")
    print(f"Tagged {tag}. Not pushed: run `git push origin {tag}` (and the branch) yourself.")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--kit-root", type=Path, default=Path(__file__).resolve().parent.parent, help=argparse.SUPPRESS)
    sub = parser.add_subparsers(dest="command", required=True)

    release = sub.add_parser("release", help="bump kit package versions + CHANGELOG stub")
    release.add_argument("version")
    release.add_argument("--date", help="CHANGELOG date (default today)")
    release.add_argument("--write", action="store_true")
    release.set_defaults(func=cmd_release)

    tag = sub.add_parser("tag", help="create the annotated tag vX.Y.Z on HEAD (no push)")
    tag.add_argument("version")
    tag.add_argument("--write", action="store_true")
    tag.set_defaults(func=cmd_tag)

    consumers = sub.add_parser("consumers", help="move app pubspecs to tag_pattern + ^X.Y.Z")
    consumers.add_argument("version")
    consumers.add_argument("paths", nargs="+", type=Path)
    consumers.add_argument("--exact", action="store_true", help="write `version: X.Y.Z` instead of ^X.Y.Z")
    consumers.add_argument("--url", help="git url to write (default: keep each entry's url)")
    consumers.add_argument("--write", action="store_true")
    consumers.set_defaults(func=cmd_consumers)
    return parser


def main(argv: list[str]) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.func(args)
    except BumpError as error:
        print(f"Error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
