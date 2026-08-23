#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

"""Normalize host-local validation logs without changing semantic results."""

from __future__ import annotations

import argparse
import os
import re
from pathlib import Path
from typing import Iterable


CANONICAL_PATH = "<CANONICAL_EXECUTION_PATH>"
CANONICAL_ELAPSED = "<ELAPSED>"

PATH_ASSIGNMENT = re.compile(
    r"(?<![A-Za-z0-9_])PATH=(?:\"[^\"\n]*\"|'[^'\n]*'|[^\s]*)"
)
PATH_LINE = re.compile(r"(?m)^PATH\s*:\s*[^\n]*$")
SYSTEM_TEMP = re.compile(r"/(?:private/)?tmp/[^\s:)]*|/var/folders/[^\s:)]*")
USER_HOME = re.compile(r"/Users/[^/\s:()]+(?:/[^\s:()]*)?")
HOME_SPELLING = re.compile(r"(?:\$\{HOME\}|\$HOME|~)(?:/[^\s:)]*)?")
LOCAL_IDENTITY = re.compile(r"[A-Za-z0-9._+-]+@[^\s>]+")

GO_TEST_ELAPSED = re.compile(
    r"(?m)^((?:ok|FAIL)\s+\S+\s+)\d+(?:\.\d+)?s(?=\s*$)"
)
PYTHON_TEST_ELAPSED = re.compile(
    r"(?m)^(Ran \d+ tests? in )\d+(?:\.\d+)?s(?=\s*$)"
)
GO_VERBOSE_TEST_ELAPSED = re.compile(
    r"(?m)^(--- (?:PASS|FAIL|SKIP): [^\n(]+ \()\d+(?:\.\d+)?s(\)\s*)$"
)


def _path_spellings(value: str) -> set[str]:
    """Return stable lexical/physical spellings for a caller-supplied path."""

    if not value:
        return set()
    expanded = os.path.abspath(os.path.expanduser(value))
    spellings = {value.rstrip("/"), expanded.rstrip("/")}
    try:
        spellings.add(os.path.realpath(expanded).rstrip("/"))
    except OSError:
        pass
    return {item for item in spellings if item and item != "/"}


def _canonical_replacements(
    *,
    work_root: str,
    source_root: str,
    aliases: Iterable[tuple[str, str]],
) -> list[tuple[str, str]]:
    replacements: list[tuple[str, str]] = []
    for path, token in (
        (work_root, "<WORK_ROOT>"),
        (source_root, "<SOURCE_ROOT>"),
        *aliases,
    ):
        if not re.fullmatch(r"<[A-Z0-9_]+>", token):
            raise ValueError(f"invalid canonical token: {token}")
        replacements.extend((spelling, token) for spelling in _path_spellings(path))
    # Replace the most specific spelling first so nested work roots cannot be
    # partially consumed by a shorter source/home alias.
    return sorted(set(replacements), key=lambda item: (-len(item[0]), item[0], item[1]))


def normalize_text(
    text: str,
    *,
    work_root: str,
    source_root: str,
    aliases: Iterable[tuple[str, str]] = (),
) -> str:
    """Return deterministic evidence text.

    PATH is represented by its semantic class rather than by caller ordering,
    duplicate entries, or wrapper directories. Only known test-runner elapsed
    fields are normalized; commands, test counts, PASS/FAIL classes, and exit
    statuses remain byte-for-byte visible.
    """

    normalized = text.replace("\r\n", "\n").replace("\r", "\n")
    normalized = PATH_ASSIGNMENT.sub(f"PATH={CANONICAL_PATH}", normalized)
    normalized = PATH_LINE.sub(f"PATH={CANONICAL_PATH}", normalized)

    for spelling, token in _canonical_replacements(
        work_root=work_root,
        source_root=source_root,
        aliases=aliases,
    ):
        normalized = normalized.replace(spelling, token)

    normalized = SYSTEM_TEMP.sub("<SYSTEM_TMP>", normalized)
    normalized = USER_HOME.sub("<HOME_PATH>", normalized)
    normalized = HOME_SPELLING.sub("<HOME_PATH>", normalized)
    normalized = LOCAL_IDENTITY.sub("<LOCAL_IDENTITY>", normalized)

    normalized = GO_TEST_ELAPSED.sub(rf"\1{CANONICAL_ELAPSED}", normalized)
    normalized = PYTHON_TEST_ELAPSED.sub(rf"\1{CANONICAL_ELAPSED}", normalized)
    normalized = GO_VERBOSE_TEST_ELAPSED.sub(
        rf"\1{CANONICAL_ELAPSED}\2", normalized
    )
    return normalized


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--work-root", required=True)
    parser.add_argument("--source-root", required=True)
    parser.add_argument(
        "--path-alias",
        nargs=2,
        action="append",
        default=[],
        metavar=("PATH", "TOKEN"),
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    text = args.input.read_text(encoding="utf-8")
    normalized = normalize_text(
        text,
        work_root=args.work_root,
        source_root=args.source_root,
        aliases=args.path_alias,
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(normalized, encoding="utf-8", newline="\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
