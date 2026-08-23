#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

from __future__ import annotations

import gzip
import hashlib
import importlib.util
import io
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ASSEMBLER = ROOT / "scripts/psx349/assemble_evidence.py"
NORMALIZER_PATH = ROOT / "scripts/psx349/normalize_evidence.py"
CONTRACT_PATH = ROOT / "scripts/psx349/reconcile_release_contract.py"
EPOCH = 1_700_000_000
COMMIT = "1" * 40
TREE = "2" * 40
VERSION = f"psx349-r1.2+{COMMIT[:12]}"
CDHASH_FULL = "3" * 64


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


NORMALIZER = load_module("psx349_evidence_normalizer", NORMALIZER_PATH)
CONTRACT = load_module("psx349_evidence_contract", CONTRACT_PATH)


RUNS = {
    "a": {
        "work": "/Users/alice/work/output/.work",
        "source": "/Users/alice/work/mactop",
        "go": "/Users/alice/toolchains/go1.25.4/bin/go",
        "python": "/Users/alice/.pyenv/versions/3.10.20/bin/python3",
        "path": "/runtime/wrapper-a:/usr/bin:/bin:/usr/bin",
        "go_elapsed": "1.024s",
        "python_elapsed": "0.004s",
    },
    "b": {
        "work": "/Volumes/ci-b/output/.work",
        "source": "/Volumes/ci-b/mactop",
        "go": "/opt/pinned/go1.25.4/bin/go",
        "python": "/opt/pinned/python3.10.20/bin/python3",
        "path": "/bin:/runtime/wrapper-b:/usr/bin:/bin:/runtime/wrapper-b",
        "go_elapsed": "1.025s",
        "python_elapsed": "0.009s",
    },
}


def raw_reports(run: dict[str, str]) -> dict[str, str]:
    return {
        "dependency_and_symbol_scan.txt": (
            f"COMMAND=env PATH={run['path']} {run['python']} "
            "scripts/psx349/generate_api_inventory.py <BINARY>\n"
            f"WORKDIR={run['work']}/checkout-a\n"
            "RESULT=PASS_STATIC\nSYMBOLS=126\nUNDETERMINED=0\nEXIT=0\n"
        ),
        "filesystem_write_surface.txt": (
            f"COMMAND=env PATH={run['path']} PSX349_SCAN_TMPDIR={run['work']} "
            "scripts/psx349/filesystem_write_surface.sh <BINARY>\n"
            f"WORKDIR={run['source']}\n"
            "RESULT=PASS_STATIC\nPROVIDER_SOURCE_FILESYSTEM_MUTATION=NONE\n"
            "EXIT=0\n"
        ),
        "unit_mock_test_report.txt": (
            f"COMMAND=env PATH={run['path']} {run['go']} test -race -count=1 "
            "./internal/psxtelemetry\n"
            f"WORKDIR={run['work']}/checkout-a\n"
            "ok  github.com/metaspartan/mactop/v2/internal/psxtelemetry  "
            f"{run['go_elapsed']}\n"
            f"Ran 12 tests in {run['python_elapsed']}\n"
            "TEST_COUNT=12\nLITERAL_RESULT=PASS\nEXIT=0\n"
        ),
    }


def normalize_reports(run: dict[str, str]) -> dict[str, str]:
    aliases = (
        (run["go"], "<GO_1_25_4>"),
        (run["python"], "<PYTHON_3_10_20>"),
    )
    return {
        name: NORMALIZER.normalize_text(
            text,
            work_root=run["work"],
            source_root=run["source"],
            aliases=aliases,
        )
        for name, text in raw_reports(run).items()
    }


def add_tar_bytes(
    archive: tarfile.TarFile, name: str, data: bytes, mode: int = 0o644
) -> None:
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = mode
    info.uid = info.gid = 0
    info.uname = info.gname = "root"
    info.mtime = EPOCH
    archive.addfile(info, io.BytesIO(data))


def create_release_archive(path: Path, binary: bytes) -> None:
    with path.open("wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=EPOCH) as compressed:
            with tarfile.open(
                fileobj=compressed, mode="w", format=tarfile.USTAR_FORMAT
            ) as archive:
                add_tar_bytes(archive, "mactop-psx-telemetry", binary, 0o755)
                add_tar_bytes(archive, "LICENSE", (ROOT / "LICENSE").read_bytes())
                add_tar_bytes(
                    archive,
                    "LICENSE_SUPPLY_CHAIN_REVIEW.md",
                    (ROOT / "docs/psx349/LICENSE_SUPPLY_CHAIN_REVIEW.md").read_bytes(),
                )


def signing_report(binary_hash: str) -> str:
    values = dict(CONTRACT.EXPECTED_SIGNING_REPORT)
    values.update(
        {
            "CDHASH": "4" * 40,
            "CANDIDATE_CDHASH_FULL_SHA256": CDHASH_FULL,
            "BINARY_SHA256": binary_hash,
        }
    )
    return "\n".join(f"{key}={value}" for key, value in values.items()) + "\n"


def codesign_metadata() -> str:
    return (
        "Identifier=a.out\n"
        "Format=Mach-O thin (arm64)\n"
        "Signature=adhoc\n"
        "TeamIdentifier=not set\n"
        f"CandidateCDHashFull sha256={CDHASH_FULL}\n"
    )


class EvidenceNormalizationTests(unittest.TestCase):
    def test_path_order_multiplicity_spelling_and_elapsed_time_are_canonical(self):
        normalized_a = normalize_reports(RUNS["a"])
        normalized_b = normalize_reports(RUNS["b"])
        self.assertEqual(normalized_a, normalized_b)
        unit_report = normalized_a["unit_mock_test_report.txt"]
        self.assertIn("PATH=<CANONICAL_EXECUTION_PATH>", unit_report)
        self.assertIn("<GO_1_25_4> test -race -count=1", unit_report)
        self.assertIn("<WORK_ROOT>/checkout-a", unit_report)
        self.assertIn("<ELAPSED>", unit_report)
        self.assertIn("TEST_COUNT=12", unit_report)
        self.assertIn("LITERAL_RESULT=PASS", unit_report)
        self.assertIn("EXIT=0", unit_report)

    def test_semantic_result_and_exit_status_are_not_normalized(self):
        baseline = normalize_reports(RUNS["a"])["unit_mock_test_report.txt"]
        failing = raw_reports(RUNS["a"])["unit_mock_test_report.txt"].replace(
            "LITERAL_RESULT=PASS\nEXIT=0", "LITERAL_RESULT=FAIL\nEXIT=1"
        )
        normalized_failing = NORMALIZER.normalize_text(
            failing,
            work_root=RUNS["a"]["work"],
            source_root=RUNS["a"]["source"],
            aliases=((RUNS["a"]["go"], "<GO_1_25_4>"),),
        )
        self.assertNotEqual(baseline, normalized_failing)
        self.assertIn("LITERAL_RESULT=FAIL", normalized_failing)
        self.assertIn("EXIT=1", normalized_failing)

    def test_arbitrary_duration_input_remains_visible(self):
        left = NORMALIZER.normalize_text(
            "COMMAND_TIMEOUT=1.024s\nEXIT=0\n",
            work_root="/work/a",
            source_root="/source/a",
        )
        right = NORMALIZER.normalize_text(
            "COMMAND_TIMEOUT=1.025s\nEXIT=0\n",
            work_root="/work/b",
            source_root="/source/b",
        )
        self.assertNotEqual(left, right)


class AdversarialAssemblyTests(unittest.TestCase):
    def assemble(self, base: Path, label: str, run: dict[str, str]) -> tuple[Path, Path]:
        run_root = base / label
        evidence = run_root / "evidence"
        evidence.mkdir(parents=True)
        for name, text in normalize_reports(run).items():
            (evidence / name).write_text(text, encoding="utf-8", newline="\n")

        binary = b"deterministic static-inspection fixture\n"
        binary_path = run_root / "mactop-psx-telemetry"
        binary_path.write_bytes(binary)
        archive = run_root / "release.tar.gz"
        create_release_archive(archive, binary)
        go_deps = run_root / "go-deps.txt"
        go_deps.write_text(
            "github.com/metaspartan/mactop/v2/cmd/mactop-psx-telemetry\n"
            "github.com/metaspartan/mactop/v2/internal/psxtelemetry\n"
            "encoding/json\n",
            encoding="utf-8",
        )
        signing = evidence / "signing_state.txt"
        signing.write_text(
            signing_report(hashlib.sha256(binary).hexdigest()), encoding="utf-8"
        )
        codesign = evidence / "codesign_metadata.txt"
        codesign.write_text(codesign_metadata(), encoding="utf-8")
        bundle = run_root / f"{CONTRACT.BUNDLE_PREFIX}.tar.gz"

        command = [
            sys.executable,
            str(ASSEMBLER),
            "--source-root",
            str(ROOT),
            "--evidence-dir",
            str(evidence),
            "--bundle",
            str(bundle),
            "--binary",
            str(binary_path),
            "--archive",
            str(archive),
            "--go-deps",
            str(go_deps),
            "--signing-state",
            str(signing),
            "--codesign-metadata",
            str(codesign),
            "--commit",
            COMMIT,
            "--tree",
            TREE,
            "--version",
            VERSION,
            "--epoch",
            str(EPOCH),
            "--pr-url",
            "https://github.com/kamiilbardaq/mactop/pull/391",
        ]
        environment = dict(os.environ)
        environment.update(
            {"PATH": run["path"], "TZ": "UTC", "LC_ALL": "C", "LANG": "C"}
        )
        result = subprocess.run(
            command,
            env=environment,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("ARCHIVE_CONTRACT_RECONCILIATION=PASS", result.stdout)
        self.assertIn("UNDETERMINED=0", result.stdout)
        return evidence, bundle

    def test_two_assemblies_ignore_adversarial_path_and_timing_variants(self):
        with tempfile.TemporaryDirectory() as temporary:
            base = Path(temporary)
            evidence_a, bundle_a = self.assemble(base, "a", RUNS["a"])
            evidence_b, bundle_b = self.assemble(base, "b", RUNS["b"])
            for relative in (
                "dependency_and_symbol_scan.txt",
                "filesystem_write_surface.txt",
                "unit_mock_test_report.txt",
                "evidence_manifest.json",
                "evidence_manifest.sha256",
            ):
                self.assertEqual(
                    (evidence_a / relative).read_bytes(),
                    (evidence_b / relative).read_bytes(),
                    relative,
                )
            self.assertEqual(bundle_a.read_bytes(), bundle_b.read_bytes())


if __name__ == "__main__":
    unittest.main()
