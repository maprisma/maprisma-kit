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

    # 3. apps (and their *_core packages): kit dependencies under
    #    dependencies:/dev_dependencies: -> tag_pattern + ^0.5.1 (--exact
    #    writes `version: 0.5.1`); SDK lower bounds < 3.9.0 -> ^3.9.0
    python3 tools/bump-kit.py consumers 0.5.1 <repo> [<repo> ...] [--exact] [--write]

To check an untagged/unpushed kit commit in an app first, keep the github url
and redirect git to a local mirror (see README, "Checking before a push").
"""

from __future__ import annotations

import argparse
import datetime as _dt
import os
import re
import stat
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

KIT_URL = "https://github.com/maprisma/maprisma-kit.git"
KIT_PACKAGES = ("maprisma_core_kit", "maprisma_ui")
TAG_PATTERN = "v{{version}}"
MIN_SDK = (3, 9, 0)
DEP_SECTIONS = ("dependencies", "dev_dependencies")
SKIP_DIRS = {"dist", ".flutter-previews", "build", ".dart_tool", "target", ".git", "node_modules"}
STUB_LINE = "- TODO: describe the changes."
VERSION_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
KIT_URL_RE = re.compile(r"maprisma-kit(?:\.git)?/?$")
LINE_RE = re.compile(r"^(?P<indent> *)(?P<key>[A-Za-z_][\w-]*)[ \t]*:(?:[ \t]+(?P<rest>.*))?$")


class BumpError(Exception):
    pass


def parse_version(text: str) -> tuple[int, int, int]:
    match = VERSION_RE.match(text)
    if not match:
        raise BumpError(f"not a plain X.Y.Z version: {text!r}")
    return (int(match[1]), int(match[2]), int(match[3]))


# --- tiny YAML line helpers (block style only; flow style is refused) -------


def strip_comment(value: str) -> str:
    """Drop a `#` comment (preceded by space/tab or at the start), outside quotes."""
    quote = None
    for i, char in enumerate(value):
        if quote:
            if char == quote:
                quote = None
        elif char in "'\"":
            quote = char
        elif char == "#" and (i == 0 or value[i - 1] in " \t"):
            return value[:i].rstrip(" \t")
    return value.rstrip(" \t")


def unquote(value: str) -> str:
    value = value.strip(" \t")
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
        inner = value[1:-1]
        return inner.replace("''", "'") if value[0] == "'" else inner
    return value


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def _is_content(line: str) -> bool:
    stripped = line.strip(" \t")
    return bool(stripped) and not stripped.startswith("#")


def parse_line(line: str) -> tuple[int, str, str] | None:
    """(indent, key, value without comment) for a `key: value` line."""
    match = LINE_RE.match(line)
    if not match:
        return None
    return len(match["indent"]), match["key"], strip_comment(match["rest"] or "")


def split_eol(text: str) -> tuple[list[str], str, bool]:
    """Lines without endings, the file's line ending, and whether it ended with one."""
    eol = "\r\n" if "\r\n" in text else "\n"
    body = text.replace("\r\n", "\n")
    trailing = body.endswith("\n")
    lines = body.split("\n")
    if trailing:
        lines.pop()
    return lines, eol, trailing


def join_eol(lines: list[str], eol: str, trailing: bool) -> str:
    return eol.join(lines) + (eol if trailing else "")


def read_text(path: Path) -> str:
    try:
        return path.read_bytes().decode("utf-8")
    except (OSError, UnicodeDecodeError) as error:
        raise BumpError(f"cannot read {path}: {error}") from error


def atomic_write(path: Path, text: str) -> None:
    """Write via a sibling temp file + fsync + os.replace, keeping the file mode."""
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as handle:
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise


# --- kit dependency entries ------------------------------------------------


@dataclass
class KitEntry:
    name: str
    section: str
    start: int  # line index of `maprisma_xxx:`
    end: int  # exclusive; trailing blank/comment lines stay outside
    indent: int
    keys: dict[str, str] = field(default_factory=dict)  # entry-level keys (version, git)
    git: dict[str, str] = field(default_factory=dict)  # keys inside the git map

    @property
    def url(self) -> str:
        return self.git.get("url", "")

    @property
    def path(self) -> str | None:
        return self.git.get("path")


def _block_end(lines: list[str], start: int, indent: int) -> int:
    last = start
    for j in range(start + 1, len(lines)):
        if _is_content(lines[j]):
            if _indent(lines[j]) <= indent:
                break
            last = j
    return last + 1


def find_kit_entries(lines: list[str], where: str = "pubspec.yaml") -> list[KitEntry]:
    """Kit git dependencies directly under dependencies:/dev_dependencies:.

    Order of url/path/ref/tag_pattern does not matter; comments are ignored.
    A flow-style (`{...}`) or short (`git: <url>`) kit entry raises BumpError.
    """
    entries: list[KitEntry] = []
    section: str | None = None
    child_indent: int | None = None
    for i, line in enumerate(lines):
        if not _is_content(line):
            continue
        level = _indent(line)
        parsed = parse_line(line)
        if level == 0:
            section = parsed[1] if parsed else None
            child_indent = None
            continue
        if section not in DEP_SECTIONS:
            continue
        if child_indent is None:
            child_indent = level
        if level != child_indent or not parsed or parsed[1] not in KIT_PACKAGES:
            continue
        name, value = parsed[1], parsed[2]
        end = _block_end(lines, i, level)
        if value:
            if "maprisma-kit" in value:
                raise BumpError(f"{where}:{i + 1}: {name} uses a flow-style map; write it in block style first")
            continue
        entry = KitEntry(name, section, i, end, level)
        body_indent: int | None = None
        git_indent: int | None = None
        for j in range(i + 1, end):
            if not _is_content(lines[j]):
                continue
            sub = parse_line(lines[j])
            sub_level = _indent(lines[j])
            if body_indent is None:
                body_indent = sub_level
            if sub_level == body_indent:
                git_indent = None
                if not sub:
                    continue
                entry.keys[sub[1]] = unquote(sub[2])
                if sub[1] == "git":
                    if sub[2]:
                        if "maprisma-kit" in sub[2]:
                            raise BumpError(
                                f"{where}:{j + 1}: {name} has an inline `git:` value; write url/path in block style first"
                            )
                    else:
                        git_indent = sub_level
            elif git_indent is not None and sub and sub_level > git_indent:
                entry.git.setdefault(sub[1], unquote(sub[2]))
        if KIT_URL_RE.search(entry.url):
            entries.append(entry)
    return entries


def render_entry(entry: KitEntry, constraint: str) -> list[str]:
    pad = " " * entry.indent
    path = entry.path or f"packages/{entry.name}"
    return [
        f"{pad}{entry.name}:",
        f"{pad}  git:",
        f"{pad}    url: {entry.url}",
        f"{pad}    path: {path}",
        f"{pad}    tag_pattern: {TAG_PATTERN}",
        f"{pad}  version: {constraint}",
    ]


def sdk_lower_bound(value: str) -> tuple[int, int, int] | None:
    value = unquote(value)
    match = re.match(r"^\^(\d+)\.(\d+)\.(\d+)", value) or re.match(r"^>=\s*(\d+)\.(\d+)\.(\d+)", value)
    if not match:
        return None
    return (int(match[1]), int(match[2]), int(match[3]))


def raise_sdk(lines: list[str], where: str = "pubspec.yaml") -> bool:
    """Set `environment: sdk:` to ^3.9.0 when its lower bound is older."""
    in_env = False
    for i, line in enumerate(lines):
        if not _is_content(line):
            continue
        if _indent(line) == 0:
            parsed = parse_line(line)
            in_env = bool(parsed) and parsed[1] == "environment"
            continue
        if not in_env:
            continue
        parsed = parse_line(line)
        if parsed and parsed[1] == "sdk":
            bound = sdk_lower_bound(parsed[2])
            if bound is None:
                raise BumpError(
                    f"{where}:{i + 1}: cannot read the SDK constraint {parsed[2]!r}; set it to ^3.9.0 or newer by hand"
                )
            if bound >= MIN_SDK:
                return False
            lines[i] = f"{' ' * parsed[0]}sdk: ^{'.'.join(map(str, MIN_SDK))}"
            return True
    raise BumpError(f"{where}: no `environment: sdk:` constraint; tag_pattern needs sdk ^3.9.0")


def rewrite_pubspec(text: str, constraint: str, where: str = "pubspec.yaml") -> tuple[str, list[str]]:
    """Return (new text, change notes). Untouched when there is no kit git dependency."""
    lines, eol, trailing = split_eol(text)
    entries = find_kit_entries(lines, where)
    if not entries:
        return text, []
    notes: list[str] = []
    for entry in reversed(entries):
        new = render_entry(entry, constraint)
        if lines[entry.start : entry.end] != new:
            was = entry.git.get("ref") or entry.keys.get("version") or "?"
            notes.append(f"{entry.name}: {was} -> tag_pattern + {constraint}")
            lines[entry.start : entry.end] = new
    notes.reverse()
    if raise_sdk(lines, where):
        notes.append("environment sdk -> ^3.9.0")
    new_text = join_eol(lines, eol, trailing)
    return (text, []) if new_text == text else (new_text, notes)


def find_pubspecs(targets: list[Path], kit_root: Path) -> list[Path]:
    """Resolved, de-duplicated regular pubspec.yaml files (never the kit's own)."""
    found: list[Path] = []
    kit_root = kit_root.resolve()
    for target in targets:
        if target.is_file():
            if target.name != "pubspec.yaml":
                raise BumpError(f"not a pubspec.yaml file: {target}")
            candidates = [target]
        elif target.is_dir():
            candidates = []
            for pubspec in sorted(target.rglob("pubspec.yaml")):
                rel = pubspec.relative_to(target).parts[:-1]
                if any(part in SKIP_DIRS for part in rel) or not pubspec.is_file():
                    continue
                candidates.append(pubspec)
        else:
            raise BumpError(f"no such file or directory: {target}")
        for pubspec in candidates:
            resolved = pubspec.resolve()
            if resolved == kit_root or kit_root in resolved.parents:
                continue  # the kit's own pubspecs belong to `release`
            if resolved not in found:
                found.append(resolved)
    return found


def cmd_consumers(args: argparse.Namespace) -> int:
    version = args.version
    parse_version(version)
    constraint = version if args.exact else f"^{version}"
    plans: list[tuple[Path, str, list[str]]] = []
    for pubspec in find_pubspecs(args.paths, args.kit_root):
        text = read_text(pubspec)
        new_text, notes = rewrite_pubspec(text, constraint, str(pubspec))
        if new_text != text:
            plans.append((pubspec, new_text, notes))
    # Everything is planned (and every error raised) before the first write.
    for pubspec, new_text, notes in plans:
        print(f"{'Updated' if args.write else 'Would update'} {pubspec}")
        for note in notes:
            print(f"    {note}")
        if args.write:
            atomic_write(pubspec, new_text)
    if not plans:
        print("No maprisma-kit dependencies needed updating.")
    elif not args.write:
        print(f"Dry run: {len(plans)} file(s) would change. Add --write to apply.")
    return 0


# --- kit release + tag -----------------------------------------------------


def top_version(lines: list[str]) -> tuple[int, str] | None:
    for i, line in enumerate(lines):
        if _is_content(line) and _indent(line) == 0:
            parsed = parse_line(line)
            if parsed and parsed[1] == "version":
                return i, unquote(parsed[2])
    return None


def changelog_section(text: str, version: str) -> str | None:
    text = text.replace("\r\n", "\n")
    match = re.search(rf"^## \[{re.escape(version)}\][^\n]*\n", text, re.MULTILINE)
    if not match:
        return None
    following = re.search(r"^## \[", text[match.end() :], re.MULTILINE)
    return text[match.end() : match.end() + following.start()] if following else text[match.end() :]


def changelog_stub(text: str, version: str, date: str) -> str:
    if changelog_section(text, version) is not None:
        return text
    eol = "\r\n" if "\r\n" in text else "\n"
    stub = f"## [{version}] - {date}{eol}{eol}### Changed{eol}{STUB_LINE}{eol}{eol}"
    match = re.search(r"^## \[", text, re.MULTILINE)
    if match:
        return text[: match.start()] + stub + text[match.start() :]
    return text.rstrip("\r\n") + eol + eol + stub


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
    plans: list[tuple[Path, str, str]] = []
    for path in (core, ui):
        text = read_text(path)
        lines, eol, trailing = split_eol(text)
        current = top_version(lines)
        if current is None:
            raise BumpError(f"no top-level version: line in {path}")
        if parse_version(current[1]) > new:
            raise BumpError(f"{version} is older than the current {current[1]} in {path}")
        lines[current[0]] = f"version: {version}"
        new_text = join_eol(lines, eol, trailing)
        if path == ui:
            if not any(e.name == "maprisma_core_kit" for e in find_kit_entries(split_eol(new_text)[0], str(ui))):
                raise BumpError(f"{ui} has no maprisma_core_kit git dependency on the kit")
            new_text, _ = rewrite_pubspec(new_text, f"^{version}", str(ui))
        plans.append((path, text, new_text))
    date = args.date or _dt.date.today().isoformat()
    text = read_text(changelog)
    plans.append((changelog, text, changelog_stub(text, version, date)))
    for path, old, new_text in plans:
        if old == new_text:
            continue
        print(f"{'Updated' if args.write else 'Would update'} {path}")
        if args.write:
            atomic_write(path, new_text)
    if not args.write:
        print("Dry run. Add --write to apply.")
    else:
        print(f"Next: edit CHANGELOG.md, commit, then `tools/bump-kit.py tag {version} --write`.")
    return 0


def _git(root: Path, *argv: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", "-C", str(root), *argv], capture_output=True, text=True, check=False)


def check_ui_dependency(ui_text: str, version: str) -> list[str]:
    """Problems with maprisma_ui's maprisma_core_kit dependency (empty = canonical)."""
    try:
        entries = find_kit_entries(split_eol(ui_text)[0], "maprisma_ui/pubspec.yaml")
    except BumpError as error:
        return [str(error)]
    core = [e for e in entries if e.name == "maprisma_core_kit" and e.section == "dependencies"]
    if len(core) != 1:
        return ["maprisma_ui has no maprisma_core_kit git dependency under dependencies:"]
    entry = core[0]
    want_git = {"url": KIT_URL, "path": "packages/maprisma_core_kit", "tag_pattern": TAG_PATTERN}
    want_keys = {"git": "", "version": f"^{version}"}
    problems = []
    if entry.git != want_git:
        problems.append(f"maprisma_ui's maprisma_core_kit git map is {entry.git}, want exactly {want_git}")
    if entry.keys != want_keys:
        problems.append(f"maprisma_ui's maprisma_core_kit wants `version: ^{version}` (and nothing else), has {entry.keys}")
    return problems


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
        current = top_version(split_eol(shown.stdout)[0])
        if current is None or current[1] != version:
            problems.append(f"{package} version in HEAD is {current[1] if current else None}, not {version}")
        if package == "maprisma_ui":
            problems.extend(check_ui_dependency(shown.stdout, version))
    section = changelog_section(_git(root, "show", "HEAD:CHANGELOG.md").stdout, version)
    if section is None:
        problems.append(f"CHANGELOG.md in HEAD has no [{version}] section")
    elif STUB_LINE in section or not section.strip():
        problems.append(f"CHANGELOG.md [{version}] still holds the TODO stub; describe the changes")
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
