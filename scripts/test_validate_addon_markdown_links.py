#!/usr/bin/env python3
"""Tests for validate_addon_markdown_links.py."""

from __future__ import annotations

import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import validate_addon_markdown_links as validator


class ValidateAddonMarkdownLinksTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        (self.root / "docs").mkdir()
        (self.root / "docs" / "guide.md").write_text("# Guide\n", encoding="utf-8")
        (self.root / "docs" / "my file.md").write_text("# Spaced\n", encoding="utf-8")
        (self.root / "docs" / "image.png").write_bytes(b"not-a-real-png")
        (self.root / "README.md").write_text(
            "# Addon\n\n"
            "Valid relative: [guide](docs/guide.md)\n"
            "Fragment: [guide section](docs/guide.md#section)\n"
            "Query and fragment: [guide raw](docs/guide.md?raw=1#section)\n"
            "External: [Godot](https://godotengine.org)\n"
            "Email: [mail](mailto:test@example.com)\n"
            "Anchor only: [top](#addon)\n"
            "Encoded space: [spaced](docs/my%20file.md)\n"
            "Angle destination: [angled](<docs/my file.md>)\n"
            "Image: ![image](docs/image.png)\n"
            "\n"
            "```markdown\n"
            "[not a real link](missing-in-fence.md)\n"
            "![not a real image](missing-image-in-fence.png)\n"
            "```\n"
            "\n"
            "Inline code `[not a link](missing-inline.md)` is ignored.\n",
            encoding="utf-8",
        )

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_valid_links_and_ignored_forms_pass(self) -> None:
        files, links, errors = validator.validate_tree(self.root)
        self.assertEqual(errors, [])
        self.assertEqual(files, 3)
        self.assertEqual(links, 6)

    def test_missing_target_is_reported_with_source_and_target(self) -> None:
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nMissing: [gone](docs/gone.md)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("README.md", errors[0])
        self.assertIn("docs/gone.md", errors[0])
        self.assertIn("missing local link target", errors[0])

    def test_missing_image_is_reported(self) -> None:
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nBad image: ![gone](docs/gone.png)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("docs/gone.png", errors[0])

    def test_path_escaping_package_root_is_rejected(self) -> None:
        with (self.root / "docs" / "guide.md").open("a", encoding="utf-8") as fh:
            fh.write("\nEscape: [outside](../../outside.md)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("docs/guide.md", errors[0])
        self.assertIn("escapes the package root", errors[0])

    def test_absolute_local_link_is_rejected(self) -> None:
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nAbsolute: [root](/docs/guide.md)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("absolute local link", errors[0])

    def test_link_with_parentheses_in_filename(self) -> None:
        (self.root / "docs" / "file(1).md").write_text("# Paren\n", encoding="utf-8")
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nParen: [paren](docs/file(1).md)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(errors, [])

    def test_escaped_markdown_brackets_are_not_links(self) -> None:
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nEscaped: \\[not a link](missing-escaped.md)\n")
            fh.write("Escaped image: !\\[not an image](missing-image.png)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(errors, [])

    def test_escaped_backslash_before_link_still_checks_target(self) -> None:
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nDouble backslash: \\\\[real](missing-real.md)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("missing-real.md", errors[0])

    def test_windows_drive_absolute_paths_are_rejected(self) -> None:
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nDrive: [drive](C:/Users/example/file.md)\n")
            fh.write("Backslash drive: [backslash](D:\\docs\\file.md)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 2)
        for error in errors:
            self.assertIn("absolute local link", error)

    def test_target_lookup_is_case_sensitive(self) -> None:
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nWrong case: [guide](docs/Guide.md)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("docs/Guide.md", errors[0])

    def test_inline_backticks_at_line_start_do_not_open_a_fence(self) -> None:
        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\n```x``` then [real link](missing-after-inline.md)\n")
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("missing-after-inline.md", errors[0])

    def test_fence_info_string_does_not_close_the_block(self) -> None:
        (self.root / "fence.md").write_text(
            "# Fence\n\n"
            "```markdown\n"
            "```py\n"
            "[still fenced](missing-inside-fence.md)\n"
            "```\n",
            encoding="utf-8",
        )
        _, _, errors = validator.validate_tree(self.root)
        self.assertEqual(errors, [])

    def test_image_nested_inside_link_label_is_checked(self) -> None:
        (self.root / "docs" / "nested.md").write_text(
            "# Nested\n\n"
            "[![badge](missing-badge.png)](guide.md)\n"
            "[![image](image.png)](guide.md)\n",
            encoding="utf-8",
        )
        _, links, errors = validator.validate_tree(self.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("docs/nested.md", errors[0])
        self.assertIn("missing-badge.png", errors[0])
        self.assertEqual(links, 10)

    def test_cli_exit_codes_and_messages(self) -> None:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = validator.main([str(self.root)])
        self.assertEqual(code, 0)
        self.assertIn("OK: validated", out.getvalue())

        with (self.root / "README.md").open("a", encoding="utf-8") as fh:
            fh.write("\nBroken CLI: [gone](docs/gone-cli.md)\n")
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = validator.main([str(self.root)])
        self.assertEqual(code, 1)
        self.assertIn("README.md", err.getvalue())
        self.assertIn("docs/gone-cli.md", err.getvalue())
        self.assertIn("FAILED:", err.getvalue())

        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            code = validator.main([str(self.root / "does-not-exist")])
        self.assertEqual(code, 2)
        self.assertIn("addon directory not found", err.getvalue())


if __name__ == "__main__":
    unittest.main()
