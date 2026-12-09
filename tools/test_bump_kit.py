"""Tests for tools/bump-kit.py. Run: python3 -m unittest discover -s tools -p 'test_*.py'"""

from __future__ import annotations

import contextlib
import importlib.util
import io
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


def entry(name: str, constraint: str, url: str = URL, indent: str = "  ") -> str:
    return (
        f"{indent}{name}:\n"
        f"{indent}  git:\n"
        f"{indent}    url: {url}\n"
        f"{indent}    path: packages/{name}\n"
        f"{indent}    tag_pattern: v{{{{version}}}}\n"
        f"{indent}  version: {constraint}\n"
    )


def run(*argv: str) -> tuple[int, str, str]:
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        code = bump.main(list(argv))
    return code, out.getvalue(), err.getvalue()


class RewriteTest(unittest.TestCase):
    def test_app_both_entries(self):
        new, notes = bump.rewrite_pubspec(APP, "^0.5.0")
        self.assertIn(entry("maprisma_core_kit", "^0.5.0"), new)
        self.assertIn(entry("maprisma_ui", "^0.5.0"), new)
        self.assertNotIn("ref:", new)
        self.assertEqual(new.count("tag_pattern"), 2)
        # Neighbours and blank line kept, sdk already >= 3.9 kept.
        self.assertIn("\n\n  demo_core:\n    path: ../packages/demo_core\n", new)
        self.assertIn("  path: ^1.9.1\n", new)
        self.assertIn("  sdk: ^3.13.5\n", new)
        self.assertIn("dev_dependencies:\n  flutter_test:\n", new)
        self.assertEqual(len(notes), 2)
        self.assertIn(f"maprisma_core_kit: {SHA} # v0.4.1 -> tag_pattern + ^0.5.0", notes)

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

    def test_exact_and_url(self):
        new, _ = bump.rewrite_pubspec(APP, "0.5.0", "file:///tmp/m/maprisma-kit.git")
        self.assertIn(entry("maprisma_ui", "0.5.0", "file:///tmp/m/maprisma-kit.git"), new)
        self.assertNotIn("^0.5.0", new)
        self.assertNotIn(URL, new)

    def test_idempotent_and_upgrade(self):
        once, _ = bump.rewrite_pubspec(APP, "^0.5.0")
        twice, notes = bump.rewrite_pubspec(once, "^0.5.0")
        self.assertEqual(once, twice)
        self.assertEqual(notes, [])
        later, notes = bump.rewrite_pubspec(once, "^0.5.1")
        self.assertIn(entry("maprisma_core_kit", "^0.5.1"), later)
        self.assertIn("maprisma_ui: ^0.5.0 -> tag_pattern + ^0.5.1", notes)

    def test_keeps_custom_git_path_and_ignores_keys_after_git_block(self):
        text = (
            "name: x\nenvironment:\n  sdk: ^3.9.0\ndependencies:\n"
            "  maprisma_ui:\n    git:\n      path: kit/packages/maprisma_ui\n      url: " + URL + "\n"
            "    path: not/the/git/path\n"
        )
        new, _ = bump.rewrite_pubspec(text, "^0.5.0")
        self.assertIn("      path: kit/packages/maprisma_ui\n", new)
        self.assertNotIn("not/the/git/path", new)

    def test_untouched_without_kit(self):
        text = "name: x\nenvironment:\n  sdk: '>=3.0.0 <4.0.0'\ndependencies:\n  maprisma_ui:\n    path: ../ui\n"
        self.assertEqual(bump.rewrite_pubspec(text, "^0.5.0"), (text, []))
        other = text.replace("    path: ../ui\n", "    git:\n      url: https://example.com/other.git\n")
        self.assertEqual(bump.rewrite_pubspec(other, "^0.5.0"), (other, []))

    def test_override_path_entry_not_kit_git(self):
        text = "name: x\ndependency_overrides:\n  maprisma_core_kit:\n    path: /mnt/Data/Projects/maprisma-kit/packages/maprisma_core_kit\n"
        self.assertEqual(bump.rewrite_pubspec(text, "^0.5.0")[0], text)

    def test_no_trailing_newline(self):
        text = CORE.rstrip("\n")
        new, _ = bump.rewrite_pubspec(text, "^0.5.0")
        self.assertFalse(new.endswith("\n"))
        self.assertTrue(new.endswith("  path: ^1.9.1"))

    def test_sdk_bounds(self):
        self.assertEqual(bump.sdk_lower_bound("'>=3.8.0 <4.0.0'"), (3, 8, 0))
        self.assertEqual(bump.sdk_lower_bound('">=3.10.0 <4.0.0"'), (3, 10, 0))
        self.assertEqual(bump.sdk_lower_bound("^3.9.0"), (3, 9, 0))
        lines = ["environment:\n", "  sdk: ^3.9.0\n"]
        self.assertFalse(bump.raise_sdk(lines))
        lines = ["environment:\n", "  flutter: '>=3.0.0'\n", "  sdk: ^3.8.1\n"]
        self.assertTrue(bump.raise_sdk(lines))
        self.assertEqual(lines[2], "  sdk: ^3.9.0\n")
        # A flutter `sdk: flutter` dependency is never the environment bound.
        lines = ["dependencies:\n", "  flutter:\n", "    sdk: flutter\n"]
        self.assertFalse(bump.raise_sdk(lines))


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

    def tearDown(self):
        self.tmp.cleanup()

    def test_dry_run_default_lists_and_skips(self):
        code, out, _ = run("--kit-root", str(self.kit), "consumers", "0.5.0", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn("Would update", out)
        for rel in ("app-a/flutter_app/pubspec.yaml", "app-a/packages/demo_core/pubspec.yaml", "maprisma/flutter_app/pubspec.yaml"):
            self.assertIn(str(self.root / rel), out)
        for skipped in ("dist", ".flutter-previews", "/build/", ".dart_tool", "maprisma-kit", "plain"):
            self.assertNotIn(skipped, out)
        self.assertIn("3 file(s) would change", out)
        self.assertEqual((self.root / "app-a/flutter_app/pubspec.yaml").read_text(), APP)

    def test_write(self):
        code, out, _ = run("--kit-root", str(self.kit), "consumers", "0.5.0", str(self.root), "--write")
        self.assertEqual(code, 0)
        self.assertIn("Updated", out)
        self.assertIn(entry("maprisma_ui", "^0.5.0"), (self.root / "maprisma/flutter_app/pubspec.yaml").read_text())
        self.assertIn("sdk: ^3.9.0", (self.root / "app-a/packages/demo_core/pubspec.yaml").read_text())
        self.assertEqual((self.root / "app-a/dist/stage/pubspec.yaml").read_text(), APP)
        self.assertEqual((self.kit / "packages/maprisma_ui/pubspec.yaml").read_text(), APP)
        _, out, _ = run("--kit-root", str(self.kit), "consumers", "0.5.0", str(self.root))
        self.assertIn("No maprisma-kit dependencies needed updating", out)

    def test_exact_flag(self):
        run("--kit-root", str(self.kit), "consumers", "0.5.0", str(self.root / "app-a/flutter_app/pubspec.yaml"), "--exact", "--write")
        text = (self.root / "app-a/flutter_app/pubspec.yaml").read_text()
        self.assertIn("  version: 0.5.0\n", text)
        self.assertNotIn("^0.5.0", text)

    def test_bad_version_and_path(self):
        code, _, err = run("--kit-root", str(self.kit), "consumers", "v0.5.0", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("not a plain X.Y.Z", err)
        code, _, err = run("--kit-root", str(self.kit), "consumers", "0.5.0", str(self.root / "missing"))
        self.assertEqual(code, 1)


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
        for rel, text in {
            "packages/maprisma_core_kit/pubspec.yaml": KIT_CORE,
            "packages/maprisma_ui/pubspec.yaml": KIT_UI,
            "CHANGELOG.md": CHANGELOG,
        }.items():
            (self.kit / rel).parent.mkdir(parents=True, exist_ok=True)
            (self.kit / rel).write_text(text)

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *argv: str) -> str:
        return subprocess.run(
            ["git", "-C", str(self.kit), "-c", "user.name=t", "-c", "user.email=t@example.com", *argv],
            capture_output=True, text=True, check=True,
        ).stdout

    def test_release_dry_run_then_write(self):
        code, out, _ = run("--kit-root", str(self.kit), "release", "0.5.1", "--date", "2027-01-02")
        self.assertEqual(code, 0)
        self.assertIn("Dry run", out)
        self.assertEqual((self.kit / "packages/maprisma_ui/pubspec.yaml").read_text(), KIT_UI)
        code, out, _ = run("--kit-root", str(self.kit), "release", "0.5.1", "--date", "2027-01-02", "--write")
        self.assertEqual(code, 0)
        core = (self.kit / "packages/maprisma_core_kit/pubspec.yaml").read_text()
        ui = (self.kit / "packages/maprisma_ui/pubspec.yaml").read_text()
        self.assertIn("\nversion: 0.5.1\n", core)
        self.assertIn("\nversion: 0.5.1\n", ui)
        self.assertIn(entry("maprisma_core_kit", "^0.5.1"), ui)
        self.assertIn("resolution: workspace", ui)
        log = (self.kit / "CHANGELOG.md").read_text()
        self.assertIn("Intro.\n\n## [0.5.1] - 2027-01-02\n\n### Changed\n- TODO", log)
        self.assertLess(log.index("[0.5.1]"), log.index("[0.5.0]"))
        # Second run keeps a single stub.
        run("--kit-root", str(self.kit), "release", "0.5.1", "--write")
        self.assertEqual((self.kit / "CHANGELOG.md").read_text().count("[0.5.1]"), 1)

    def test_release_refuses_older(self):
        code, _, err = run("--kit-root", str(self.kit), "release", "0.4.9", "--write")
        self.assertEqual(code, 1)
        self.assertIn("older", err)
        self.assertIn("version: 0.5.0", (self.kit / "packages/maprisma_core_kit/pubspec.yaml").read_text())

    def test_release_needs_ui_git_dependency(self):
        (self.kit / "packages/maprisma_ui/pubspec.yaml").write_text(
            "name: maprisma_ui\nversion: 0.5.0\ndependencies:\n  maprisma_core_kit:\n    path: ../maprisma_core_kit\n"
        )
        code, _, err = run("--kit-root", str(self.kit), "release", "0.5.1", "--write")
        self.assertEqual(code, 1)
        self.assertIn("no maprisma_core_kit git dependency", err)

    def test_tag(self):
        self.git("init", "-q")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "0.5.0")
        code, out, _ = run("--kit-root", str(self.kit), "tag", "0.5.0")
        self.assertEqual(code, 0)
        self.assertIn("Would run", out)
        self.assertEqual(self.git("tag", "-l"), "")
        code, out, _ = run("--kit-root", str(self.kit), "tag", "0.5.0", "--write")
        self.assertEqual(code, 0, out)
        self.assertEqual(self.git("tag", "-l").strip(), "v0.5.0")
        self.assertEqual(self.git("cat-file", "-t", "v0.5.0").strip(), "tag")  # annotated
        self.assertEqual(self.git("remote").strip(), "")
        code, _, err = run("--kit-root", str(self.kit), "tag", "0.5.0")
        self.assertEqual(code, 1)
        self.assertIn("tag v0.5.0 already exists", err)

    def test_tag_refuses_mismatch_and_dirty(self):
        self.git("init", "-q")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "0.5.0")
        code, _, err = run("--kit-root", str(self.kit), "tag", "0.5.1", "--write")
        self.assertEqual(code, 1)
        self.assertIn("maprisma_core_kit version in HEAD is 0.5.0", err)
        self.assertIn("maprisma_ui does not depend on maprisma_core_kit tag_pattern ^0.5.1", err)
        self.assertIn("no [0.5.1] section", err)
        (self.kit / "CHANGELOG.md").write_text(CHANGELOG + "x\n")
        code, _, err = run("--kit-root", str(self.kit), "tag", "0.5.0", "--write")
        self.assertEqual(code, 1)
        self.assertIn("not clean", err)
        self.assertEqual(self.git("tag", "-l"), "")

    def test_tag_checks_ui_constraint(self):
        (self.kit / "packages/maprisma_ui/pubspec.yaml").write_text(KIT_UI.replace("version: ^0.5.0", "version: ^0.4.0"))
        self.git("init", "-q")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "0.5.0")
        code, _, err = run("--kit-root", str(self.kit), "tag", "0.5.0", "--write")
        self.assertEqual(code, 1)
        self.assertIn("maprisma_ui does not depend", err)


if __name__ == "__main__":
    unittest.main()
