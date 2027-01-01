"""Tests for tools/bump-kit.py. Run: python3 -m unittest discover -s tools -p 'test_*.py'"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

_SPEC = importlib.util.spec_from_file_location("bump_kit", Path(__file__).with_name("bump-kit.py"))
bump = importlib.util.module_from_spec(_SPEC)
assert _SPEC.loader is not None
sys.modules["bump_kit"] = bump
_SPEC.loader.exec_module(bump)

URL = "https://github.com/maprisma/maprisma-kit.git"
SHA = "1ba01ed20b111e85f18df3008d8efe2acc151e88"

APP = textwrap.dedent(
    f"""\
    name: demo_app
    version: 1.2.3

    environment:
      sdk: ^3.13.5

    dependencies:
      flutter:
        sdk: flutter
      maprisma_core_kit:
        git:
          url: {URL}
          ref: {SHA} # v0.4.1
          path: packages/maprisma_core_kit

      demo_core:
        path: ../packages/demo_core
      maprisma_ui:
        git:
          url: {URL}
          ref: {SHA} # v0.4.1
          path: packages/maprisma_ui
      path: ^1.9.1

    dev_dependencies:
      flutter_test:
        sdk: flutter
    """
)

# maprisma/flutter_app: path before ref, only maprisma_ui, old SDK bound.
MAPRISMA = textwrap.dedent(
    f"""\
    name: maprisma_app
    environment:
      sdk: '>=3.8.0 <4.0.0'
    dependencies:
      maprisma_core:
        path: ../packages/maprisma_core
      maprisma_ui:
        git:
          url: {URL}
          path: packages/maprisma_ui
          ref: {SHA} # v0.4.1
      flutter:
        sdk: flutter
    """
)

CORE = textwrap.dedent(
    f"""\
    name: demo_core
    environment:
      sdk: '>=3.8.0 <4.0.0'
    dependencies:
      maprisma_core_kit:
        git:
          url: {URL}
          ref: {SHA} # v0.4.1
          path: packages/maprisma_core_kit
      path: ^1.9.1
    """
)


def entry(name: str, constraint: str, url: str = URL, indent: str = "  ", path: str | None = None) -> str:
    return (
        f"{indent}{name}:\n"
        f"{indent}  git:\n"
        f"{indent}    url: {url}\n"
        f"{indent}    path: {path or 'packages/' + name}\n"
        f"{indent}    tag_pattern: v{{{{version}}}}\n"
        f"{indent}  version: {constraint}\n"
    )


def run(*argv: str) -> tuple[int, str, str]:
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        try:
            code = bump.main(list(argv))
        except SystemExit as exit_:
            code = exit_.code
    return code, out.getvalue(), err.getvalue()


class RewriteTest(unittest.TestCase):
    def test_app_both_entries(self):
        new, notes = bump.rewrite_pubspec(APP, "^0.5.0")
        self.assertIn(entry("maprisma_core_kit", "^0.5.0"), new)
        self.assertIn(entry("maprisma_ui", "^0.5.0"), new)
        self.assertNotIn("ref:", new)
        self.assertEqual(new.count("tag_pattern"), 2)
        self.assertIn("\n\n  demo_core:\n    path: ../packages/demo_core\n", new)
        self.assertIn("  path: ^1.9.1\n", new)
        self.assertIn("  sdk: ^3.13.5\n", new)
        self.assertIn("dev_dependencies:\n  flutter_test:\n", new)
        self.assertEqual(notes, [f"maprisma_core_kit: {SHA} -> tag_pattern + ^0.5.0", f"maprisma_ui: {SHA} -> tag_pattern + ^0.5.0"])

    def test_path_before_ref_order(self):
        new, notes = bump.rewrite_pubspec(MAPRISMA, "^0.5.0")
        self.assertIn(entry("maprisma_ui", "^0.5.0"), new)
        self.assertNotIn(SHA, new)
        self.assertIn("  sdk: ^3.9.0\n", new)
        self.assertIn("environment sdk -> ^3.9.0", notes)
        self.assertIn("  maprisma_core:\n    path: ../packages/maprisma_core\n", new)
        self.assertTrue(new.endswith("  flutter:\n    sdk: flutter\n"))

    def test_core_package_and_sdk(self):
        new, _ = bump.rewrite_pubspec(CORE, "^0.5.0")
        self.assertIn(entry("maprisma_core_kit", "^0.5.0"), new)
        self.assertIn("  sdk: ^3.9.0\n", new)
        self.assertIn("  path: ^1.9.1\n", new)

    def test_exact(self):
        new, _ = bump.rewrite_pubspec(APP, "0.5.0")
        self.assertIn(entry("maprisma_ui", "0.5.0"), new)
        self.assertNotIn("^0.5.0", new)

    def test_idempotent_and_upgrade(self):
        once, _ = bump.rewrite_pubspec(APP, "^0.5.0")
        self.assertEqual(bump.rewrite_pubspec(once, "^0.5.0"), (once, []))
        later, notes = bump.rewrite_pubspec(once, "^0.5.1")
        self.assertIn(entry("maprisma_core_kit", "^0.5.1"), later)
        self.assertIn("maprisma_ui: ^0.5.0 -> tag_pattern + ^0.5.1", notes)

    def test_untouched_without_kit(self):
        text = "name: x\nenvironment:\n  sdk: any\ndependencies:\n  maprisma_ui:\n    path: ../ui\n"
        self.assertEqual(bump.rewrite_pubspec(text, "^0.5.0"), (text, []))
        other = text.replace("    path: ../ui\n", "    git:\n      url: https://example.com/other.git\n")
        self.assertEqual(bump.rewrite_pubspec(other, "^0.5.0"), (other, []))

    def test_dependency_overrides_never_rewritten(self):
        override = (
            "dependency_overrides:\n  maprisma_core_kit:\n    git:\n"
            f"      url: {URL}\n      ref: experimental-branch\n      path: packages/maprisma_core_kit\n"
        )
        new, _ = bump.rewrite_pubspec(APP + override, "^0.5.0")
        self.assertTrue(new.endswith(override))
        self.assertIn(entry("maprisma_ui", "^0.5.0"), new)
        only = "name: x\nenvironment:\n  sdk: ^3.8.0\n" + override
        self.assertEqual(bump.rewrite_pubspec(only, "^0.5.0"), (only, []))

    def test_column_zero_comment_inside_dependencies(self):
        text = APP.replace("  demo_core:\n", "# app-local packages\n  demo_core:\n")
        new, notes = bump.rewrite_pubspec(text, "^0.5.0")
        self.assertEqual(len(notes), 2)
        self.assertIn(entry("maprisma_ui", "^0.5.0"), new)

    def test_keeps_custom_git_path_and_ignores_keys_after_git_block(self):
        text = (
            "name: x\nenvironment:\n  sdk: ^3.9.0\ndependencies:\n"
            "  maprisma_ui:\n    git:\n      path: kit/packages/maprisma_ui\n      url: " + URL + "\n"
            "    path: not/the/git/path\n"
        )
        new, _ = bump.rewrite_pubspec(text, "^0.5.0")
        self.assertIn(entry("maprisma_ui", "^0.5.0", path="kit/packages/maprisma_ui"), new)
        self.assertNotIn("not/the/git/path", new)

    def test_crlf_kept(self):
        crlf = APP.replace("\n", "\r\n")
        new, notes = bump.rewrite_pubspec(crlf, "^0.5.0")
        self.assertEqual(len(notes), 2)
        self.assertIn(entry("maprisma_ui", "^0.5.0").replace("\n", "\r\n"), new)
        self.assertEqual(new.count("\n"), new.count("\r\n"))
        self.assertEqual(new.replace("\r\n", "\n"), bump.rewrite_pubspec(APP, "^0.5.0")[0])

    def test_inline_comments_and_quotes(self):
        text = (
            "name: x\nenvironment:\n  sdk: '>=3.8.0 <4.0.0'\t# old bound\ndependencies:\n"
            "  maprisma_ui: # the kit\n    git: # pinned\n"
            f"      url: \"{URL}\" # upstream\n      path: 'packages/maprisma_ui'\n"
            "      tag_pattern: v{{version}}\n    version: \"0.4.0\" # exact\n"
        )
        new, notes = bump.rewrite_pubspec(text, "^0.5.0")
        self.assertIn(entry("maprisma_ui", "^0.5.0"), new)
        self.assertIn("  sdk: ^3.9.0\n", new)
        self.assertEqual(notes, ["maprisma_ui: 0.4.0 -> tag_pattern + ^0.5.0", "environment sdk -> ^3.9.0"])

    def test_flow_style_refused(self):
        head = "name: x\nenvironment:\n  sdk: ^3.9.0\ndependencies:\n"
        for body in (
            f"  maprisma_ui: {{git: {{url: {URL}, path: packages/maprisma_ui}}}}\n",
            f"  maprisma_ui:\n    git: {{url: {URL}, path: packages/maprisma_ui}}\n",
            f"  maprisma_ui:\n    git: {URL}\n",
        ):
            with self.assertRaises(bump.BumpError) as caught:
                bump.rewrite_pubspec(head + body, "^0.5.0", "/x/pubspec.yaml")
            self.assertRegex(str(caught.exception), r"^/x/pubspec.yaml:[56]: maprisma_ui .*block style first$")

    def test_unreadable_or_missing_sdk_is_an_error(self):
        for sdk in ("'>3.8.0 <4.0.0'", "any", "'<4.0.0'"):
            text = CORE.replace("'>=3.8.0 <4.0.0'", sdk)
            with self.assertRaises(bump.BumpError) as caught:
                bump.rewrite_pubspec(text, "^0.5.0", "/y/pubspec.yaml")
            self.assertIn("/y/pubspec.yaml:3", str(caught.exception))
        with self.assertRaises(bump.BumpError):
            bump.rewrite_pubspec(CORE.replace("environment:\n  sdk: '>=3.8.0 <4.0.0'\n", ""), "^0.5.0")

    def test_no_trailing_newline(self):
        new, _ = bump.rewrite_pubspec(CORE.rstrip("\n"), "^0.5.0")
        self.assertTrue(new.endswith("\n  path: ^1.9.1"))

    def test_sdk_bounds(self):
        self.assertEqual(bump.sdk_lower_bound("'>=3.8.0 <4.0.0'"), (3, 8, 0))
        self.assertEqual(bump.sdk_lower_bound('">=3.10.0 <4.0.0"'), (3, 10, 0))
        self.assertEqual(bump.sdk_lower_bound("^3.9.0"), (3, 9, 0))
        self.assertIsNone(bump.sdk_lower_bound(">3.8.0"))
        self.assertFalse(bump.raise_sdk(["environment:", "  sdk: ^3.9.0"]))
        lines = ["environment:", "  flutter: '>=3.0.0'", "  sdk: ^3.8.1"]
        self.assertTrue(bump.raise_sdk(lines))
        self.assertEqual(lines[2], "  sdk: ^3.9.0")
        # Only the environment section counts.
        lines = ["dependencies:", "  x:", "    sdk: ^3.8.0", "environment:", "  sdk: ^3.9.0"]
        self.assertFalse(bump.raise_sdk(lines))
        self.assertEqual(lines[2], "    sdk: ^3.8.0")
        lines = ["environment:", "  flutter: '>=3.0.0'", "other:", "  sdk: ^3.8.0"]
        with self.assertRaises(bump.BumpError):
            bump.raise_sdk(lines)
        self.assertEqual(lines[3], "  sdk: ^3.8.0")

    def test_strip_comment_and_unquote(self):
        self.assertEqual(bump.strip_comment("a # b"), "a")
        self.assertEqual(bump.strip_comment("a\t# b"), "a")
        self.assertEqual(bump.strip_comment("a#b"), "a#b")
        self.assertEqual(bump.strip_comment("'a # b' # c"), "'a # b'")
        self.assertEqual(bump.unquote("'it''s'"), "it's")
        self.assertEqual(bump.unquote('"x"'), "x")


class ConsumersCommandTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.kit = self.root / "maprisma-kit"
        (self.kit / "packages/maprisma_ui").mkdir(parents=True)
        (self.kit / "packages/maprisma_ui/pubspec.yaml").write_text(APP)
        files = {
            "app-a/flutter_app/pubspec.yaml": APP,
            "app-a/packages/demo_core/pubspec.yaml": CORE,
            "maprisma/flutter_app/pubspec.yaml": MAPRISMA,
            "app-a/dist/stage/pubspec.yaml": APP,
            "app-a/flutter_app/.flutter-previews/pubspec.yaml": APP,
            "app-a/flutter_app/build/x/pubspec.yaml": APP,
            "app-a/flutter_app/.dart_tool/x/pubspec.yaml": APP,
            "plain/pubspec.yaml": "name: plain\n",
        }
        for rel, text in files.items():
            (self.root / rel).parent.mkdir(parents=True, exist_ok=True)
            (self.root / rel).write_text(text)
        (self.root / "odd/pubspec.yaml").mkdir(parents=True)  # a directory, not a file

    def tearDown(self):
        self.tmp.cleanup()

    def kit_run(self, *argv: str) -> tuple[int, str, str]:
        return run("--kit-root", str(self.kit), *argv)

    def test_dry_run_default_lists_and_skips(self):
        code, out, _ = self.kit_run("consumers", "0.5.0", str(self.root))
        self.assertEqual(code, 0)
        for rel in ("app-a/flutter_app/pubspec.yaml", "app-a/packages/demo_core/pubspec.yaml", "maprisma/flutter_app/pubspec.yaml"):
            self.assertIn(f"Would update {self.root.resolve() / rel}\n", out)
        for skipped in ("dist", ".flutter-previews", "/build/", ".dart_tool", "maprisma-kit", "plain", "odd"):
            self.assertNotIn(skipped, out)
        self.assertIn("3 file(s) would change", out)
        self.assertEqual((self.root / "app-a/flutter_app/pubspec.yaml").read_text(), APP)

    def test_write_atomic_keeps_mode_and_crlf(self):
        crlf = self.root / "app-a/flutter_app/pubspec.yaml"
        crlf.write_bytes(APP.replace("\n", "\r\n").encode())
        os.chmod(crlf, 0o640)
        original_mode = crlf.stat().st_mode & 0o777
        code, out, _ = self.kit_run("consumers", "0.5.0", str(self.root), "--write")
        self.assertEqual(code, 0)
        self.assertIn("Updated", out)
        data = crlf.read_bytes().decode()
        self.assertIn(entry("maprisma_ui", "^0.5.0").replace("\n", "\r\n"), data)
        self.assertEqual(crlf.stat().st_mode & 0o777, original_mode)
        self.assertEqual(list(crlf.parent.glob(".pubspec.yaml.*")), [])
        self.assertIn(entry("maprisma_ui", "^0.5.0"), (self.root / "maprisma/flutter_app/pubspec.yaml").read_text())
        self.assertIn("sdk: ^3.9.0", (self.root / "app-a/packages/demo_core/pubspec.yaml").read_text())
        self.assertEqual((self.root / "app-a/dist/stage/pubspec.yaml").read_text(), APP)
        self.assertEqual((self.kit / "packages/maprisma_ui/pubspec.yaml").read_text(), APP)
        _, out, _ = self.kit_run("consumers", "0.5.0", str(self.root))
        self.assertIn("No maprisma-kit dependencies needed updating", out)

    def test_exact_flag(self):
        self.kit_run("consumers", "0.5.0", str(self.root / "app-a/flutter_app/pubspec.yaml"), "--exact", "--write")
        text = (self.root / "app-a/flutter_app/pubspec.yaml").read_text()
        self.assertIn("  version: 0.5.0\n", text)
        self.assertNotIn("^0.5.0", text)

    def test_dedupes_overlapping_targets_and_symlinks(self):
        target = self.root / "maprisma/flutter_app/pubspec.yaml"
        link = self.root / "link"
        link.mkdir()
        (link / "pubspec.yaml").symlink_to(target)
        code, out, _ = self.kit_run("consumers", "0.5.0", str(self.root), str(target), str(link / "pubspec.yaml"))
        self.assertEqual(code, 0)
        self.assertEqual(out.count(str(target.resolve())), 1)
        self.assertIn("3 file(s) would change", out)
        self.kit_run("consumers", "0.5.0", str(link), "--write")
        self.assertTrue((link / "pubspec.yaml").is_symlink())
        self.assertIn("tag_pattern", target.read_text())

    def test_bad_arguments(self):
        code, _, err = self.kit_run("consumers", "v0.5.0", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("not a plain X.Y.Z", err)
        code, _, err = self.kit_run("consumers", "0.5.0", str(self.root / "missing"))
        self.assertEqual(code, 1)
        self.assertIn("no such file or directory", err)
        (self.root / "notes.txt").write_text("x")
        code, _, err = self.kit_run("consumers", "0.5.0", str(self.root / "notes.txt"))
        self.assertEqual(code, 1)
        self.assertIn("not a pubspec.yaml file", err)
        code, _, _ = self.kit_run("consumers", "0.5.0", str(self.root), "--url", "file:///x")
        self.assertEqual(code, 2)  # --url is gone

    def test_plans_everything_before_writing(self):
        for name, data in (("zz-sdk", CORE.replace("'>=3.8.0 <4.0.0'", "any").encode()), ("zz-bytes", b"\xff\xfe name: x\n")):
            bad = self.root / name / "pubspec.yaml"
            bad.parent.mkdir()
            bad.write_bytes(data)
            code, _, err = self.kit_run("consumers", "0.5.0", str(self.root), "--write")
            self.assertEqual(code, 1)
            self.assertIn(str(bad.resolve()), err)
            self.assertEqual((self.root / "app-a/flutter_app/pubspec.yaml").read_text(), APP)
            bad.unlink()


KIT_CORE = "name: maprisma_core_kit\npublish_to: none\nversion: 0.5.0\n\nenvironment:\n  sdk: ^3.9.0\nresolution: workspace\n"
KIT_UI = (
    "name: maprisma_ui\npublish_to: none\nversion: 0.5.0\n\nenvironment:\n  sdk: ^3.9.0\nresolution: workspace\n\n"
    "dependencies:\n  flutter:\n    sdk: flutter\n" + entry("maprisma_core_kit", "^0.5.0") + "\ndev_dependencies:\n  flutter_lints: ^6.0.0\n"
)
CHANGELOG = "# Changelog\n\nIntro.\n\n## [0.5.0] - 2026-12-09\n\n### Changed\n- Ranges.\n"


class KitCommandsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.kit = Path(self.tmp.name)
        self.write_kit(KIT_CORE, KIT_UI, CHANGELOG)

    def tearDown(self):
        self.tmp.cleanup()

    def write_kit(self, core: str, ui: str, log: str) -> None:
        for rel, text in {
            "packages/maprisma_core_kit/pubspec.yaml": core,
            "packages/maprisma_ui/pubspec.yaml": ui,
            "CHANGELOG.md": log,
        }.items():
            (self.kit / rel).parent.mkdir(parents=True, exist_ok=True)
            (self.kit / rel).write_bytes(text.encode())

    def git(self, *argv: str) -> str:
        return subprocess.run(
            ["git", "-C", str(self.kit), "-c", "user.name=t", "-c", "user.email=t@example.com", *argv],
            capture_output=True, text=True, check=True,
        ).stdout

    def commit(self) -> None:
        if not (self.kit / ".git").exists():
            self.git("init", "-q")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "kit")

    def kit_run(self, *argv: str) -> tuple[int, str, str]:
        return run("--kit-root", str(self.kit), *argv)

    def test_release_dry_run_then_write(self):
        code, out, _ = self.kit_run("release", "0.5.1", "--date", "2027-01-02")
        self.assertEqual(code, 0)
        self.assertIn("Dry run", out)
        self.assertEqual((self.kit / "packages/maprisma_ui/pubspec.yaml").read_text(), KIT_UI)
        code, out, _ = self.kit_run("release", "0.5.1", "--date", "2027-01-02", "--write")
        self.assertEqual(code, 0)
        core = (self.kit / "packages/maprisma_core_kit/pubspec.yaml").read_text()
        ui = (self.kit / "packages/maprisma_ui/pubspec.yaml").read_text()
        self.assertIn("\nversion: 0.5.1\n", core)
        self.assertIn("\nversion: 0.5.1\n", ui)
        self.assertIn(entry("maprisma_core_kit", "^0.5.1"), ui)
        self.assertIn("resolution: workspace", ui)
        log = (self.kit / "CHANGELOG.md").read_text()
        self.assertIn("Intro.\n\n## [0.5.1] - 2027-01-02\n\n### Changed\n- TODO: describe the changes.\n\n## [0.5.0]", log)
        code, out, _ = self.kit_run("release", "0.5.1", "--write")
        self.assertEqual(code, 0)
        self.assertNotIn("Updated", out)
        self.assertEqual((self.kit / "CHANGELOG.md").read_text(), log)

    def test_release_refuses_older_for_either_package(self):
        code, _, err = self.kit_run("release", "0.4.9", "--write")
        self.assertEqual(code, 1)
        self.assertIn("older", err)
        self.write_kit(KIT_CORE, KIT_UI.replace("version: 0.5.0", "version: 0.5.2"), CHANGELOG)
        code, _, err = self.kit_run("release", "0.5.1", "--write")
        self.assertEqual(code, 1)
        self.assertIn("older than the current 0.5.2", err)
        self.assertIn("version: 0.5.0", (self.kit / "packages/maprisma_core_kit/pubspec.yaml").read_text())
        self.write_kit(KIT_CORE.replace("version: 0.5.0", "version: '0.5.2' # quoted"), KIT_UI, CHANGELOG)
        code, _, err = self.kit_run("release", "0.5.1", "--write")
        self.assertEqual(code, 1)
        self.assertIn("older than the current 0.5.2", err)
        self.assertEqual((self.kit / "CHANGELOG.md").read_text(), CHANGELOG)

    def test_release_keeps_crlf(self):
        self.write_kit(KIT_CORE.replace("\n", "\r\n"), KIT_UI.replace("\n", "\r\n"), CHANGELOG.replace("\n", "\r\n"))
        code, _, _ = self.kit_run("release", "0.5.1", "--date", "2027-01-02", "--write")
        self.assertEqual(code, 0)
        for rel in ("packages/maprisma_core_kit/pubspec.yaml", "packages/maprisma_ui/pubspec.yaml", "CHANGELOG.md"):
            data = (self.kit / rel).read_bytes().decode()
            self.assertEqual(data.count("\n"), data.count("\r\n"), rel)
        ui = (self.kit / "packages/maprisma_ui/pubspec.yaml").read_bytes().decode()
        self.assertIn("\r\nversion: 0.5.1\r\n", ui)
        self.assertIn(entry("maprisma_core_kit", "^0.5.1").replace("\n", "\r\n"), ui)

    def test_release_needs_ui_git_dependency(self):
        (self.kit / "packages/maprisma_ui/pubspec.yaml").write_text(
            "name: maprisma_ui\nversion: 0.5.0\ndependencies:\n  maprisma_core_kit:\n    path: ../maprisma_core_kit\n"
        )
        code, _, err = self.kit_run("release", "0.5.1", "--write")
        self.assertEqual(code, 1)
        self.assertIn("no maprisma_core_kit git dependency", err)

    def test_tag(self):
        self.commit()
        code, out, _ = self.kit_run("tag", "0.5.0")
        self.assertEqual(code, 0)
        self.assertIn("Would run", out)
        self.assertEqual(self.git("tag", "-l"), "")
        code, out, _ = self.kit_run("tag", "0.5.0", "--write")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.git("tag", "-l").strip(), "v0.5.0")
        self.assertEqual(self.git("cat-file", "-t", "v0.5.0").strip(), "tag")
        self.assertEqual(self.git("remote").strip(), "")
        code, _, err = self.kit_run("tag", "0.5.0")
        self.assertEqual(code, 1)
        self.assertIn("tag v0.5.0 already exists", err)

    def test_tag_refuses_mismatch_and_dirty(self):
        self.commit()
        code, _, err = self.kit_run("tag", "0.5.1", "--write")
        self.assertEqual(code, 1)
        self.assertIn("maprisma_core_kit version in HEAD is 0.5.0", err)
        self.assertIn("maprisma_ui version in HEAD is 0.5.0", err)
        self.assertIn("wants `version: ^0.5.1`", err)
        self.assertIn("no [0.5.1] section", err)
        (self.kit / "CHANGELOG.md").write_text(CHANGELOG + "x\n")
        code, _, err = self.kit_run("tag", "0.5.0", "--write")
        self.assertEqual(code, 1)
        self.assertIn("not clean", err)
        self.assertEqual(self.git("tag", "-l"), "")

    def test_tag_refuses_only_ui_version_mismatch(self):
        self.write_kit(KIT_CORE, KIT_UI.replace("\nversion: 0.5.0\n", "\nversion: 0.4.0\n"), CHANGELOG)
        self.commit()
        code, _, err = self.kit_run("tag", "0.5.0")
        self.assertEqual(code, 1)
        self.assertEqual(err.strip(), "Error: maprisma_ui version in HEAD is 0.4.0, not 0.5.0")

    def test_tag_refuses_todo_stub(self):
        self.write_kit(KIT_CORE, KIT_UI, CHANGELOG.replace("- Ranges.", "- TODO: describe the changes."))
        self.commit()
        code, _, err = self.kit_run("tag", "0.5.0")
        self.assertEqual(code, 1)
        self.assertIn("still holds the TODO stub", err)

    def test_tag_checks_ui_dependency_exactly(self):
        good = entry("maprisma_core_kit", "^0.5.0")
        broken = {
            "range": good.replace("^0.5.0", "^0.4.0"),
            "ref": good.replace("    path:", "    ref: deadbeef\n    path:"),
            "url": good.replace(URL, "file:///tmp/local/maprisma-kit.git"),
            "path": good.replace("packages/maprisma_core_kit", "packages/wrong_path"),
            "pattern": good.replace("v{{version}}", "v{{version}}-broken"),
            "commented": good.replace("  version: ^0.5.0\n", "  # version: ^0.5.0\n  version: ^0.4.0\n"),
            "dev_only": "",
            "extra_key": good + "    path: ../maprisma_core_kit\n",
        }
        for name, block in broken.items():
            ui = KIT_UI.replace(good, block)
            if name == "dev_only":
                ui += good
            with self.subTest(name):
                self.write_kit(KIT_CORE, ui, CHANGELOG)
                self.commit() if not (self.kit / ".git").exists() else self.git("commit", "-q", "-am", name)
                code, _, err = self.kit_run("tag", "0.5.0")
                self.assertEqual(code, 1, name)
                self.assertIn("maprisma_ui", err)
        accepted = {
            "quoted": KIT_UI.replace("  version: ^0.5.0\n", "  version: \"^0.5.0\" # note\n"),
            "crlf": KIT_UI.replace("\n", "\r\n"),
            "no_newline": KIT_UI.rstrip("\n"),
        }
        for name, ui in accepted.items():
            with self.subTest(name):
                self.write_kit(KIT_CORE, ui, CHANGELOG)
                self.git("add", ".")
                self.git("commit", "-q", "--allow-empty", "-m", name)
                code, out, err = self.kit_run("tag", "0.5.0")
                self.assertEqual(code, 0, err)
                self.assertIn("Would run", out)


if __name__ == "__main__":
    unittest.main()
