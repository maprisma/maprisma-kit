"""Tests for tools/check-runner.py. Run: python3 -m unittest discover -s tools -p 'test_*.py'"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path

_SPEC = importlib.util.spec_from_file_location("check_runner", Path(__file__).with_name("check-runner.py"))
check = importlib.util.module_from_spec(_SPEC)
assert _SPEC.loader is not None
sys.modules["check_runner"] = check
_SPEC.loader.exec_module(check)

KIT = Path(__file__).resolve().parent.parent


class CheckRunnerTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.canonical = check.kit_headers(KIT)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def app(self, name: str, headers: dict[str, bytes] | None = None, sub: str = "flutter_app") -> Path:
        runner = self.root / name / sub / "linux" / "runner"
        runner.mkdir(parents=True)
        (runner / "my_application.cc").write_text("// app\n")
        for header, data in (headers or {}).items():
            (runner / header).write_bytes(data)
        return self.root / name

    def run_main(self, *argv: str) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = check.main([*argv, "--kit", str(KIT)])
        return code, out.getvalue(), err.getvalue()

    def test_kit_has_both_headers(self) -> None:
        self.assertEqual(set(self.canonical), {"desktop_session.h", "maprisma_window.h"})
        self.assertIn(b"maprisma_on_hyprland", self.canonical["desktop_session.h"])
        self.assertIn(b"GDK_WINDOW_STATE_LEFT_TILED", self.canonical["maprisma_window.h"])

    def test_identical_copies_pass(self) -> None:
        app = self.app("radio", dict(self.canonical))
        code, out, _ = self.run_main(str(app))
        self.assertEqual(code, 0, out)
        self.assertIn("desktop_session.h same, maprisma_window.h same", out)
        self.assertIn("desktop_session.h identical in 1/1; maprisma_window.h identical in 1/1", out)

    def test_one_changed_byte_fails(self) -> None:
        changed = self.canonical["maprisma_window.h"].replace(b"min_width", b"min_widht", 1)
        app = self.app("chords", {"desktop_session.h": self.canonical["desktop_session.h"], "maprisma_window.h": changed})
        code, out, _ = self.run_main(str(app))
        self.assertEqual(code, 1)
        self.assertIn("FAIL", out)
        self.assertIn("maprisma_window.h differs", out)

    def test_trailing_newline_differs(self) -> None:
        app = self.app("mail", {"desktop_session.h": self.canonical["desktop_session.h"] + b"\n"})
        code, out, _ = self.run_main(str(app))
        self.assertEqual(code, 1)
        self.assertIn("desktop_session.h differs", out)

    def test_missing_header_is_reported_not_failed(self) -> None:
        app = self.app("launcher", {"desktop_session.h": self.canonical["desktop_session.h"]})
        code, out, _ = self.run_main(str(app))
        self.assertEqual(code, 0, out)
        self.assertIn("maprisma_window.h missing", out)

    def test_require_makes_missing_fail(self) -> None:
        app = self.app("launcher", {"desktop_session.h": self.canonical["desktop_session.h"]})
        code, out, _ = self.run_main("--require", "maprisma_window.h", str(app))
        self.assertEqual(code, 1)
        self.assertIn("FAIL", out)

    def test_symlink_copy_fails(self) -> None:
        app = self.app("theme")
        runner = app / "flutter_app" / "linux" / "runner"
        os.symlink(KIT / "runner" / "desktop_session.h", runner / "desktop_session.h")
        code, out, _ = self.run_main(str(app))
        self.assertEqual(code, 1)
        self.assertIn("desktop_session.h symlink", out)

    def test_several_apps_and_skipped_folders(self) -> None:
        a = self.app("a", dict(self.canonical))
        b = self.app("b", {"desktop_session.h": self.canonical["desktop_session.h"]}, sub="settings")
        stale = a / "dist" / "old" / "linux" / "runner"
        stale.mkdir(parents=True)
        (stale / "desktop_session.h").write_text("stale copy\n")
        eph = a / "flutter_app" / "linux" / "flutter" / "ephemeral" / "linux" / "runner"
        eph.mkdir(parents=True)
        code, out, _ = self.run_main(str(a), str(b))
        self.assertEqual(code, 0, out)
        self.assertNotIn("dist", out)
        self.assertNotIn("ephemeral", out)
        self.assertIn("2 runner(s)", out)
        self.assertIn("desktop_session.h identical in 2/2; maprisma_window.h identical in 1/2", out)

    def test_runner_folder_given_directly_and_deduplicated(self) -> None:
        app = self.app("x", dict(self.canonical))
        runner = app / "flutter_app" / "linux" / "runner"
        code, out, _ = self.run_main(str(runner), str(app))
        self.assertEqual(code, 0, out)
        self.assertIn("1 runner(s)", out)

    def test_bad_targets(self) -> None:
        code, _, err = self.run_main(str(self.root / "nope"))
        self.assertEqual(code, 2)
        self.assertIn("no such folder", err)
        empty = self.root / "empty"
        empty.mkdir()
        code, _, err = self.run_main(str(empty))
        self.assertEqual(code, 2)
        self.assertIn("no linux/runner folder", err)

    def test_missing_kit_header(self) -> None:
        fake_kit = self.root / "kit"
        (fake_kit / "runner").mkdir(parents=True)
        (fake_kit / "runner" / "desktop_session.h").write_text("x")
        app = self.app("y")
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = check.main([str(app), "--kit", str(fake_kit)])
        self.assertEqual(code, 2)
        self.assertIn("kit header missing", err.getvalue())


if __name__ == "__main__":
    unittest.main()
