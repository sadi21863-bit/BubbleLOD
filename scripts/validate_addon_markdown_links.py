#!/usr/bin/env python3
"""Validate local relative links in Markdown files shipped with the addon.

The validator is intentionally a small, dependency-free subset rather than a
full CommonMark parser. It checks inline Markdown links and image references
(including an image nested inside a link label) against files staged in the
addon directory:

- Query strings and fragments are stripped for target-file existence checks
  only; heading anchors are not validated.
- Fenced code blocks and inline code spans are ignored.
- External URI schemes, Windows drive-letter absolute paths and standalone
  page anchors are not treated as package-relative files (drive paths are
  rejected as invalid absolute local links).
- Reference-style links, raw HTML links/images and backslash-separated paths
  are not parsed/supported.
- Target lookup compares exact case-sensitive relative paths so Windows hosts
  do not accept mismatched casing.

Usage:
    python scripts/validate_addon_markdown_links.py <staged-addon-directory>
"""

from __future__ import annotations

import argparse
import posixpath
import re
import sys
from pathlib import Path
from urllib.parse import unquote, urlsplit

FENCE_RE = re.compile(r"^[ ]{0,3}(`{3,}|~{3,})(.*)$")
WINDOWS_DRIVE_RE = re.compile(r"^[A-Za-z]:[\\/]")
ESCAPE_RE = re.compile(r"\\([!\"#$%&'()*+,\-./:;<=>?@\[\\\]^_`{|}~ ])")


def _is_escaped(text: str, position: int) -> bool:
    """Return whether position is preceded by an odd number of backslashes."""
    backslashes = 0
    index = position - 1
    while index >= 0 and text[index] == "\\":
        backslashes += 1
        index -= 1
    return (backslashes % 2) == 1


def _strip_inline_code(line: str) -> str:
    """Remove Markdown code spans (matched runs of backticks) from a line."""
    result: list[str] = []
    i = 0
    while i < len(line):
        if line[i] != "`":
            result.append(line[i])
            i += 1
            continue
        j = i
        while j < len(line) and line[j] == "`":
            j += 1
        ticks = line[i:j]
        close = line.find(ticks, j)
        if close >= 0:
            i = close + len(ticks)
            continue
        result.append(ticks)
        i = j
    return "".join(result)


def _is_opening_fence(match: re.Match[str]) -> bool:
    """Return whether a fence match opens a block, following CommonMark.

    A backtick fence may not carry a backtick in its info string, so a line
    such as ```x``` text is inline code followed by text, not an unclosed fence.
    """
    if match.group(1)[0] == "`":
        return "`" not in match.group(2)
    return True


def _strip_fenced_code(text: str) -> str:
    """Blank fenced code blocks and inline code while preserving line numbers."""
    output: list[str] = []
    fence_char = ""
    fence_len = 0
    for line in text.splitlines():
        match = FENCE_RE.match(line)
        if fence_char:
            # A closing fence uses the same character, is at least as long as
            # the opener and has no info string. A line like "```py" inside a
            # block is content, not a closer.
            if (
                match
                and match.group(1)[0] == fence_char
                and len(match.group(1)) >= fence_len
                and not match.group(2).strip()
            ):
                fence_char = ""
                fence_len = 0
            output.append("")
            continue
        if match and _is_opening_fence(match):
            fence_char = match.group(1)[0]
            fence_len = len(match.group(1))
            output.append("")
            continue
        output.append(_strip_inline_code(line))
    return "\n".join(output)


def _iter_link_destinations(text: str):
    """Yield (line_number, destination) for inline Markdown links/images."""
    yield from _iter_link_destinations_in_range(text, 0, len(text))


def _iter_link_destinations_in_range(text: str, start: int, end: int):
    """Yield links/images in text[start:end], recursing into link labels."""
    i = start
    n = end
    while i < n:
        if (
            text[i] == "!"
            and i + 1 < n
            and text[i + 1] == "["
            and not _is_escaped(text, i)
            and not _is_escaped(text, i + 1)
        ):
            label_start = i + 1
        elif text[i] == "[" and not _is_escaped(text, i):
            label_start = i
        else:
            i += 1
            continue

        # Find the matching closing bracket for the label.
        j = label_start + 1
        depth = 0
        while j < n:
            if text[j] == "\\":
                j += 2
                continue
            if text[j] == "[":
                depth += 1
            elif text[j] == "]":
                if depth == 0:
                    break
                depth -= 1
            j += 1
        if j >= n or j + 1 >= n or text[j + 1] != "(":
            i += 1
            continue

        k = j + 2
        while k < n and text[k] in " \t\r\n":
            k += 1
        if k < n and text[k] == "<":
            close_angle = text.find(">", k + 1, n)
            if close_angle < 0:
                i = j + 1
                continue
            destination = text[k + 1 : close_angle]
            k = close_angle + 1
        else:
            dest_start = k
            paren_depth = 0
            while k < n:
                c = text[k]
                if c == "\\":
                    k += 2
                    continue
                if c == "(":
                    paren_depth += 1
                elif c == ")":
                    if paren_depth == 0:
                        break
                    paren_depth -= 1
                elif c in " \t\r\n" and paren_depth == 0:
                    break
                k += 1
            destination = text[dest_start:k]

        # Skip an optional title up to the link's closing parenthesis.
        p = k
        quote = ""
        paren_depth = 0
        while p < n:
            c = text[p]
            if c == "\\":
                p += 2
                continue
            if quote:
                if c == quote:
                    quote = ""
                p += 1
                continue
            if c in ('"', "'"):
                quote = c
                p += 1
                continue
            if c == "(":
                paren_depth += 1
            elif c == ")":
                if paren_depth == 0:
                    break
                paren_depth -= 1
            p += 1
        if p < n:
            line_number = text.count("\n", 0, i) + 1
            yield line_number, destination
            # An image can be nested inside a link label, for example
            # [![badge](image.png)](target.md). Scan the label content as well
            # without attempting a full CommonMark inline parser.
            if label_start + 1 < j:
                yield from _iter_link_destinations_in_range(text, label_start + 1, j)
            i = p + 1
        else:
            i = j + 1


def _is_ignored(destination: str) -> bool:
    dest = destination.strip()
    if not dest or dest.startswith("#"):
        return True
    if WINDOWS_DRIVE_RE.match(dest):
        # Keep Windows drive paths visible to validate_tree so they are rejected
        # as absolute local paths instead of being mistaken for URI schemes.
        return False
    parsed = urlsplit(dest)
    if parsed.scheme:
        # External HTTP/HTTPS, mailto, or other URI schemes are not package files.
        return True
    return False


def validate_tree(root: Path) -> tuple[int, int, list[str]]:
    """Return (markdown_file_count, local_link_count, error_messages)."""
    root = root.resolve()
    all_files = [path for path in root.rglob("*") if path.is_file()]
    file_rel_paths = {path.relative_to(root).as_posix() for path in all_files}
    markdown_files = sorted(
        path for path in all_files if path.name.lower().endswith(".md")
    )
    errors: list[str] = []
    local_links = 0

    for markdown_file in markdown_files:
        source_rel = markdown_file.relative_to(root).as_posix()
        text = _strip_fenced_code(markdown_file.read_text(encoding="utf-8"))
        for line_number, raw_destination in _iter_link_destinations(text):
            if _is_ignored(raw_destination):
                continue
            local_links += 1
            destination = raw_destination.strip()
            if destination.startswith("<") and destination.endswith(">"):
                destination = destination[1:-1]
            if WINDOWS_DRIVE_RE.match(destination):
                errors.append(
                    f"{source_rel}:{line_number}: absolute local link "
                    f"'{raw_destination}' is not valid in the package"
                )
                continue
            path_part = unquote(urlsplit(destination).path)
            path_part = ESCAPE_RE.sub(r"\1", path_part)
            if not path_part:
                continue
            if path_part.startswith("/") or path_part.startswith("\\"):
                errors.append(
                    f"{source_rel}:{line_number}: absolute local link "
                    f"'{raw_destination}' is not valid in the package"
                )
                continue
            resolved_rel = posixpath.normpath(
                posixpath.join(posixpath.dirname(source_rel), path_part)
            )
            if resolved_rel == ".." or resolved_rel.startswith("../"):
                errors.append(
                    f"{source_rel}:{line_number}: local link '{raw_destination}' "
                    f"escapes the package root ('{resolved_rel}')"
                )
                continue
            if resolved_rel not in file_rel_paths:
                errors.append(
                    f"{source_rel}:{line_number}: missing local link target "
                    f"'{raw_destination}' (resolved to '{resolved_rel}')"
                )

    return len(markdown_files), local_links, errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("addon_dir", type=Path, help="staged addon directory to validate")
    args = parser.parse_args(argv)
    if not args.addon_dir.is_dir():
        print(f"error: addon directory not found: {args.addon_dir}", file=sys.stderr)
        return 2
    markdown_count, link_count, errors = validate_tree(args.addon_dir)
    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        print(
            f"FAILED: {len(errors)} broken local Markdown link(s) across "
            f"{markdown_count} file(s).",
            file=sys.stderr,
        )
        return 1
    print(
        f"OK: validated {link_count} local Markdown link(s) across "
        f"{markdown_count} Markdown file(s)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
