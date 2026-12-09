#!/usr/bin/env python3
"""Check that Maprisma apps carry byte-identical copies of the kit's runner headers.

The kit keeps the canonical C headers of the Linux runners in runner/:

    runner/desktop_session.h   maprisma_on_hyprland()
    runner/maprisma_window.h   size monitor, clamped resize, window geometry (all 5 GDK tiled
                               flags), live header-bar colours

Apps copy them into <app>/.../linux/runner/ (next to my_application.cc). This tool finds every
linux/runner folder under the given app repos (or takes runner folders directly) and reports,
per header, whether the app has it and whether it is byte-identical to the kit's copy:

    python3 tools/check-runner.py /mnt/Data/Projects/maprisma-radio /mnt/Data/Projects/maprisma-chords
    python3 tools/check-runner.py --require maprisma_window.h <repos...>

Exit status 1 when a copy differs (or is a symlink), or when a --require'd header is missing;
2 for bad arguments. A header an app does not have is only reported ("missing").
"""

from __future__ import annotations

import argparse
import sys
from dataclasses import dataclass
from pathlib import Path

KIT_ROOT = Path(__file__).resolve().parent.parent
HEADERS = ("desktop_session.h", "maprisma_window.h")
SKIP_DIRS = {"dist", ".flutter-previews", "build", ".dart_tool", "target", ".git", "node_modules", "ephemeral"}

SAME = "same"
DIFFERS = "differs"
MISSING = "missing"
SYMLINK = "symlink"


class CheckError(Exception):
    pass


@dataclass
class RunnerReport:
    runner: Path
    status: dict[str, str]

    def failed(self, required: set[str]) -> bool:
        return any(
            s in (DIFFERS, SYMLINK) or (s == MISSING and h in required) for h, s in self.status.items()
        )


def kit_headers(kit_root: Path = KIT_ROOT) -> dict[str, bytes]:
    out: dict[str, bytes] = {}
    for name in HEADERS:
        path = kit_root / "runner" / name
        if not path.is_file() or path.is_symlink():
            raise CheckError(f"kit header missing: {path}")
        out[name] = path.read_bytes()
    return out


def find_runners(targets: list[Path]) -> list[Path]:
    """Every linux/runner folder under targets (a target may itself be one), de-duplicated."""
    found: list[Path] = []
    for target in targets:
        if not target.is_dir():
            raise CheckError(f"no such folder: {target}")
        if target.name == "runner" and target.parent.name == "linux":
            candidates = [target]
        else:
            candidates = []
            for runner in sorted(target.rglob("linux/runner")):
                rel = runner.relative_to(target).parts
                if any(part in SKIP_DIRS for part in rel) or not runner.is_dir() or runner.is_symlink():
                    continue
                candidates.append(runner)
        for runner in candidates:
            resolved = runner.resolve()
            if resolved not in found:
                found.append(resolved)
    return found


def check_runner(runner: Path, canonical: dict[str, bytes]) -> RunnerReport:
    status: dict[str, str] = {}
    for name, want in canonical.items():
        path = runner / name
        if path.is_symlink():
            status[name] = SYMLINK
        elif not path.exists():
            status[name] = MISSING
        elif not path.is_file():
            status[name] = DIFFERS
        else:
            status[name] = SAME if path.read_bytes() == want else DIFFERS
    return RunnerReport(runner, status)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("targets", nargs="+", type=Path, help="app repos or linux/runner folders")
    parser.add_argument(
        "--require",
        action="append",
        default=[],
        choices=HEADERS,
        help="fail when an app lacks this header (repeatable)",
    )
    parser.add_argument("--kit", type=Path, default=KIT_ROOT, help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    try:
        canonical = kit_headers(args.kit)
        runners = find_runners(args.targets)
    except CheckError as e:
        print(f"check-runner: {e}", file=sys.stderr)
        return 2
    if not runners:
        print("check-runner: no linux/runner folder found", file=sys.stderr)
        return 2
    required = set(args.require)
    failed = False
    have = {name: 0 for name in HEADERS}
    for report in (check_runner(r, canonical) for r in runners):
        bad = report.failed(required)
        failed |= bad
        for name, s in report.status.items():
            if s == SAME:
                have[name] += 1
        cells = ", ".join(f"{name} {s}" for name, s in report.status.items())
        print(f"{'FAIL' if bad else 'ok  '}  {report.runner}: {cells}")
    summary = "; ".join(f"{name} identical in {have[name]}/{len(runners)}" for name in HEADERS)
    print(f"{len(runners)} runner(s): {summary}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
