#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

"""Create the canonical deterministic PSX provider release archive."""

from __future__ import annotations

import argparse
import gzip
import io
import os
import tarfile
from pathlib import Path

from reconcile_release_contract import ContractError, validate_document_bytes


def add_bytes(archive: tarfile.TarFile, name: str, data: bytes, mode: int, epoch: int) -> None:
    info = tarfile.TarInfo(name=name)
    info.size = len(data)
    info.mode = mode
    info.uid = 0
    info.gid = 0
    info.uname = "root"
    info.gname = "root"
    info.mtime = epoch
    info.type = tarfile.REGTYPE
    archive.addfile(info, io.BytesIO(data))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("source_date_epoch", type=int)
    parser.add_argument("--source-root", type=Path, default=Path.cwd())
    args = parser.parse_args()

    if os.environ.get("TZ") != "UTC" or os.environ.get("LC_ALL") != "C":
        parser.error("TZ=UTC and LC_ALL=C are required")
    if not args.binary.is_file():
        parser.error("binary not found")

    root = args.source_root.resolve()
    review = (root / "docs/psx349/LICENSE_SUPPLY_CHAIN_REVIEW.md").read_bytes()
    try:
        validate_document_bytes(review)
    except ContractError as error:
        parser.error(f"release contract rejected: {error}")

    entries = [
        ("mactop-psx-telemetry", args.binary.read_bytes(), 0o755),
        ("LICENSE", (root / "LICENSE").read_bytes(), 0o644),
        ("LICENSE_SUPPLY_CHAIN_REVIEW.md", review, 0o644),
    ]
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("wb") as raw:
        with gzip.GzipFile(
            filename="", mode="wb", fileobj=raw, compresslevel=9, mtime=args.source_date_epoch
        ) as compressed:
            with tarfile.open(
                fileobj=compressed, mode="w", format=tarfile.USTAR_FORMAT
            ) as archive:
                for name, data, mode in entries:
                    add_bytes(archive, name, data, mode, args.source_date_epoch)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
