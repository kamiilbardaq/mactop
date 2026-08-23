#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

from __future__ import annotations

import importlib.util
import io
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
MODULE_PATH = ROOT / "scripts/psx349/reconcile_release_contract.py"
SPEC = importlib.util.spec_from_file_location("psx349_release_contract", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
sys.modules[SPEC.name] = MODULE
SPEC.loader.exec_module(MODULE)

VALID_DOCUMENT = (ROOT / "docs/psx349/LICENSE_SUPPLY_CHAIN_REVIEW.md").read_bytes()

VALID_SIGNING_REPORT = """RESULT=PASS
MACH_O_SIGNING_STATE=AD_HOC_VALID
SIGNATURE_CLASSIFICATION=AD_HOC_PLATFORM_LAUNCH_SEAL
LOCAL_EXECUTION_LAUNCH_SEAL=REQUIRED_AND_VALID
LC_CODE_SIGNATURE_COUNT=1
CODESIGN_DISPLAY_EXIT=0
CODESIGN_VERIFY_STRICT_VERBOSE_2_EXIT=0
SIGNING_IDENTITY=ABSENT
CERTIFICATE_CHAIN=ABSENT
PROVISIONING_PROFILE=ABSENT
ENTITLEMENTS=ABSENT
CDHASH=0123456789abcdef0123456789abcdef01234567
CANDIDATE_CDHASH_FULL_SHA256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
BINARY_SHA256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
VERSION_BINDING=VERIFIED
SOURCE_COMMIT_BINDING=VERIFIED
SOURCE_TREE_BINDING=VERIFIED
POLICY=AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED
ARTIFACT_CLASS=AD_HOC_LAUNCH_SEALED_REVIEW_ARTIFACT
PROVIDER_EXECUTION_AUTHORIZED=NO
RELEASE_SEALED=NO
NEXT_ACTION=FRESH_INDEPENDENT_PR_CONTRACT_REVIEW_THEN_HUMAN_OWNER_SEAL_AND_FRESH_R2
EXIT=0
"""

PSX388_EXACT_CONTRADICTION = b"""# PSX-355 R1.1 license and supply-chain review

The archive contains only the unsigned provider binary, root MIT LICENSE, and this review.
ld64's linker-generated ad-hoc signature is removed and LC_CODE_SIGNATURE must be absent.
The resulting object is accurately classified UNSIGNED_STATIC_REVIEW_ARTIFACT.
"""


def write_tar(path: Path, entries: list[tuple[str, bytes]]) -> None:
    with tarfile.open(path, mode="w:gz") as archive:
        for name, data in entries:
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o644
            archive.addfile(info, io.BytesIO(data))


class DocumentContractTests(unittest.TestCase):
    def test_checked_in_document_is_exact_r12_contract(self):
        fields = MODULE.validate_document_bytes(VALID_DOCUMENT)
        self.assertEqual(fields, MODULE.EXPECTED_DOCUMENT_FIELDS)

    def test_exact_psx388_contradiction_fails_closed(self):
        with self.assertRaisesRegex(MODULE.ContractError, "stale revision"):
            MODULE.validate_document_bytes(PSX388_EXACT_CONTRADICTION)

    def test_stale_r11_revision_fails_closed(self):
        fixture = VALID_DOCUMENT.replace(b"R1.2", b"R1.1", 1)
        with self.assertRaisesRegex(MODULE.ContractError, "stale revision"):
            MODULE.validate_document_bytes(fixture)

    def test_unsigned_classification_fails_closed(self):
        fixture = VALID_DOCUMENT.replace(
            b"AD_HOC_LAUNCH_SEALED_REVIEW_ARTIFACT",
            b"UNSIGNED_STATIC_REVIEW_ARTIFACT",
            1,
        )
        with self.assertRaisesRegex(MODULE.ContractError, "unsigned"):
            MODULE.validate_document_bytes(fixture)

    def test_removed_signature_claim_fails_closed(self):
        fixture = VALID_DOCUMENT + b"\nThe ad-hoc signature is removed.\n"
        with self.assertRaisesRegex(MODULE.ContractError, "removed signature"):
            MODULE.validate_document_bytes(fixture)

    def test_absent_lc_signature_claim_fails_closed(self):
        fixture = VALID_DOCUMENT + b"\nLC_CODE_SIGNATURE must be absent.\n"
        with self.assertRaisesRegex(MODULE.ContractError, "LC_CODE_SIGNATURE"):
            MODULE.validate_document_bytes(fixture)

    def test_duplicate_contract_field_fails_closed(self):
        fixture = VALID_DOCUMENT + b"\n- revision: `R1.2`\n"
        with self.assertRaisesRegex(MODULE.ContractError, "duplicate"):
            MODULE.validate_document_bytes(fixture)


class SignatureAndArchiveReconciliationTests(unittest.TestCase):
    def setUp(self):
        self.document_fields = MODULE.validate_document_bytes(VALID_DOCUMENT)
        self.signing = MODULE.parse_signing_report(VALID_SIGNING_REPORT)

    def test_document_and_valid_signature_report_reconcile(self):
        MODULE.validate_document_against_signing(self.document_fields, self.signing)

    def test_manifest_unsigned_state_disagrees_and_fails_closed(self):
        fixture = VALID_SIGNING_REPORT.replace(
            "MACH_O_SIGNING_STATE=AD_HOC_VALID", "MACH_O_SIGNING_STATE=UNSIGNED"
        )
        with self.assertRaisesRegex(MODULE.ContractError, "MACH_O_SIGNING_STATE"):
            MODULE.parse_signing_report(fixture)

    def test_archive_packaged_document_byte_mismatch_fails_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            archive = Path(temporary) / "candidate.tar.gz"
            binary = b"fixture"
            signing = dict(self.signing, BINARY_SHA256=MODULE.sha256_bytes(binary))
            write_tar(
                archive,
                [
                    ("mactop-psx-telemetry", binary),
                    ("LICENSE", b"MIT License\n"),
                    (
                        "LICENSE_SUPPLY_CHAIN_REVIEW.md",
                        VALID_DOCUMENT.replace(b"PSX-389", b"PSX-355", 1),
                    ),
                ],
            )
            with self.assertRaisesRegex(MODULE.ContractError, "bytes differ"):
                MODULE.validate_release_archive(
                    archive, VALID_DOCUMENT, self.document_fields, signing
                )

    def test_archive_duplicate_entry_fails_closed(self):
        with tempfile.TemporaryDirectory() as temporary:
            archive = Path(temporary) / "candidate.tar.gz"
            write_tar(
                archive,
                [
                    ("mactop-psx-telemetry", b"fixture"),
                    ("LICENSE", b"MIT License\n"),
                    ("LICENSE", b"MIT License\n"),
                    ("LICENSE_SUPPLY_CHAIN_REVIEW.md", VALID_DOCUMENT),
                ],
            )
            with self.assertRaisesRegex(MODULE.ContractError, "duplicate tar entry"):
                MODULE.read_tar_entries(archive)

    def test_build_manifest_signing_disagreement_fails_closed(self):
        manifest = {
            "schema_version": "psx349.source-build-manifest.v4",
            "source": {
                "commit": "1" * 40,
                "tree": "2" * 40,
                "rollback_parent": MODULE.ROLLBACK_ANCESTOR,
                "correction_base": MODULE.CORRECTION_BASE,
            },
            "version": {
                "value": "psx349-r1.2+111111111111",
                "rule": "psx349-r1.2+first12(source_commit)",
                "embedded_source_commit": "1" * 40,
                "embedded_source_tree": "2" * 40,
            },
            "artifacts": {
                "binary": {"sha256": "a" * 64},
                "archive": {"sha256": "b" * 64},
            },
            "signing": {
                "policy": "NO_AD_HOC",
                "mach_o_state": "UNSIGNED",
            },
        }
        with self.assertRaisesRegex(MODULE.ContractError, "signing classification"):
            MODULE.validate_build_manifest(
                manifest,
                commit="1" * 40,
                tree="2" * 40,
                version="psx349-r1.2+111111111111",
                binary_hash="a" * 64,
                archive_hash="b" * 64,
                signature_metadata_hash="c" * 64,
                cdhash_full="d" * 64,
                document_fields=self.document_fields,
            )


if __name__ == "__main__":
    unittest.main()
