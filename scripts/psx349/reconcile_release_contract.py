#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

"""Fail-closed reconciliation for the PSX-391 R1.2 archive contract.

This module performs only byte/static inspection. It never executes the provider.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import tarfile
from pathlib import Path, PurePosixPath
from typing import Any


ISSUE = "PSX-391"
ISSUE_ID = "01a02edc-8f69-7344-aa9c-0cac825e537a"
BUNDLE_PREFIX = "PSX-391_R1_2_EVIDENCE"
ROLLBACK_ANCESTOR = "1bee20a79e4bec587a38a220afe551d22ddee6c8"
CORRECTION_BASE = "688d9f193d2f100a58fa110090e903ed6855508d"
REVIEW_RESULT = "R1_2_EVIDENCE_DETERMINISM_CORRECTED_AWAITING_INDEPENDENT_REVIEW"

EXPECTED_DOCUMENT_FIELDS = {
    "revision": "R1.2",
    "version_rule": "psx349-r1.2+first12(source_commit)",
    "architecture": "THIN_ARM64",
    "mach_o_signing_state": "AD_HOC_VALID",
    "artifact_class": "AD_HOC_LAUNCH_SEALED_REVIEW_ARTIFACT",
    "lc_code_signature_count": "1",
    "codesign_verify_strict_verbose_2": "PASS",
    "signing_identity": "ABSENT",
    "certificate_chain": "ABSENT",
    "provisioning_profile": "ABSENT",
    "entitlements": "ABSENT",
    "platform_launch_seal": "PRESENT",
    "human_owner_ssh_tag_seal": "ABSENT",
    "provider_execution_authorized": "NO",
    "release_sealed": "NO",
}

EXPECTED_SIGNING_REPORT = {
    "RESULT": "PASS",
    "MACH_O_SIGNING_STATE": "AD_HOC_VALID",
    "SIGNATURE_CLASSIFICATION": "AD_HOC_PLATFORM_LAUNCH_SEAL",
    "LOCAL_EXECUTION_LAUNCH_SEAL": "REQUIRED_AND_VALID",
    "LC_CODE_SIGNATURE_COUNT": "1",
    "CODESIGN_DISPLAY_EXIT": "0",
    "CODESIGN_VERIFY_STRICT_VERBOSE_2_EXIT": "0",
    "SIGNING_IDENTITY": "ABSENT",
    "CERTIFICATE_CHAIN": "ABSENT",
    "PROVISIONING_PROFILE": "ABSENT",
    "ENTITLEMENTS": "ABSENT",
    "VERSION_BINDING": "VERIFIED",
    "SOURCE_COMMIT_BINDING": "VERIFIED",
    "SOURCE_TREE_BINDING": "VERIFIED",
    "POLICY": "AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED",
    "ARTIFACT_CLASS": "AD_HOC_LAUNCH_SEALED_REVIEW_ARTIFACT",
    "PROVIDER_EXECUTION_AUTHORIZED": "NO",
    "RELEASE_SEALED": "NO",
    "NEXT_ACTION": "FRESH_INDEPENDENT_PR_CONTRACT_REVIEW_THEN_HUMAN_OWNER_SEAL_AND_FRESH_R2",
    "EXIT": "0",
}

HEX40 = re.compile(r"^[0-9a-f]{40}$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")
DOCUMENT_FIELD = re.compile(r"^- ([a-z0-9_]+): `([^`\n]+)`$", re.MULTILINE)
REPORT_FIELD = re.compile(r"^([A-Z][A-Z0-9_]*)=(.*)$")


class ContractError(ValueError):
    """A deterministic contract mismatch."""


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ContractError(message)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ContractError(f"invalid JSON {path.name}: {error}") from error


def validate_document_bytes(data: bytes) -> dict[str, str]:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ContractError("packaged review document is not UTF-8") from error

    require(
        text.startswith("# PSX-391 R1.2 license and supply-chain review\n"),
        "packaged review document names a stale revision or issue",
    )
    forbidden = {
        "R1.1": "stale R1.1 revision",
        "PSX-355": "stale PSX-355 revision",
        "UNSIGNED_STATIC_REVIEW_ARTIFACT": "stale unsigned artifact classification",
        "archive contains only the unsigned provider binary": "stale unsigned binary claim",
        "linker-generated ad-hoc signature is removed": "stale removed-signature claim",
        "LC_CODE_SIGNATURE` must be absent": "stale absent-signature claim",
    }
    lowered = text.lower()
    for literal, label in forbidden.items():
        require(literal.lower() not in lowered, label)
    require(
        re.search(r"\b(?:binary|provider|artifact|object)\b[^\n]{0,96}\bis unsigned\b", lowered)
        is None,
        "packaged review document claims an unsigned candidate",
    )
    require(
        re.search(r"\b(?:ad-hoc )?signature\b[^\n]{0,96}\b(?:removed|stripped)\b", lowered)
        is None,
        "packaged review document claims a removed signature",
    )
    require(
        re.search(r"lc_code_signature[^\n]{0,80}\b(?:absent|removed|zero)\b", lowered)
        is None,
        "packaged review document claims LC_CODE_SIGNATURE is absent",
    )

    pairs = DOCUMENT_FIELD.findall(text)
    fields: dict[str, str] = {}
    for key, value in pairs:
        require(key not in fields, f"duplicate document contract field: {key}")
        fields[key] = value
    require(
        set(fields) == set(EXPECTED_DOCUMENT_FIELDS),
        "document contract fields differ from the exact R1.2 schema",
    )
    for key, expected in EXPECTED_DOCUMENT_FIELDS.items():
        require(fields[key] == expected, f"document contract mismatch: {key}")

    for marker in ("MIT", "thin arm64", "platform ad-hoc", "human-owner"):
        require(marker.lower() in lowered, f"document is missing required marker: {marker}")
    for boundary in ("A-B01", "A-B02", "A-B03", "A-B04", "A-B05", "A-B06"):
        require(boundary in text, f"document is missing retained boundary: {boundary}")
    return fields


def parse_signing_report(text: str) -> dict[str, str]:
    fields: dict[str, str] = {}
    for line in text.splitlines():
        match = REPORT_FIELD.fullmatch(line)
        if not match:
            continue
        key, value = match.groups()
        require(key not in fields, f"duplicate signing-state field: {key}")
        fields[key] = value
    for key, expected in EXPECTED_SIGNING_REPORT.items():
        require(fields.get(key) == expected, f"signing-state mismatch: {key}")
    require(HEX40.fullmatch(fields.get("CDHASH", "")) is not None, "invalid CDHASH")
    require(
        HEX64.fullmatch(fields.get("CANDIDATE_CDHASH_FULL_SHA256", "")) is not None,
        "invalid full CodeDirectory hash",
    )
    require(HEX64.fullmatch(fields.get("BINARY_SHA256", "")) is not None, "invalid binary hash")
    return fields


def validate_document_against_signing(
    document_fields: dict[str, str], report: dict[str, str]
) -> None:
    comparisons = {
        "mach_o_signing_state": "MACH_O_SIGNING_STATE",
        "artifact_class": "ARTIFACT_CLASS",
        "lc_code_signature_count": "LC_CODE_SIGNATURE_COUNT",
        "signing_identity": "SIGNING_IDENTITY",
        "certificate_chain": "CERTIFICATE_CHAIN",
        "provisioning_profile": "PROVISIONING_PROFILE",
        "entitlements": "ENTITLEMENTS",
        "provider_execution_authorized": "PROVIDER_EXECUTION_AUTHORIZED",
        "release_sealed": "RELEASE_SEALED",
    }
    for document_key, report_key in comparisons.items():
        require(
            document_fields[document_key] == report[report_key],
            f"document/signing-state disagreement: {document_key}",
        )
    require(
        document_fields["codesign_verify_strict_verbose_2"] == "PASS"
        and report["CODESIGN_VERIFY_STRICT_VERBOSE_2_EXIT"] == "0",
        "document/signing-state disagreement: codesign strict verification",
    )


def read_tar_entries(path: Path) -> dict[str, bytes]:
    require(path.is_file(), f"archive not found: {path.name}")
    entries: dict[str, bytes] = {}
    total = 0
    try:
        with tarfile.open(path, mode="r:gz") as archive:
            for member in archive.getmembers():
                require(member.isfile(), f"non-regular tar entry: {member.name}")
                posix = PurePosixPath(member.name)
                require(
                    not posix.is_absolute() and ".." not in posix.parts,
                    f"unsafe tar entry: {member.name}",
                )
                require(member.name not in entries, f"duplicate tar entry: {member.name}")
                require(member.size <= 128 * 1024 * 1024, f"oversized tar entry: {member.name}")
                handle = archive.extractfile(member)
                require(handle is not None, f"unreadable tar entry: {member.name}")
                data = handle.read()
                require(len(data) == member.size, f"truncated tar entry: {member.name}")
                total += len(data)
                require(total <= 512 * 1024 * 1024, "archive exceeds static-inspection limit")
                entries[member.name] = data
    except (OSError, tarfile.TarError) as error:
        raise ContractError(f"invalid tar archive {path.name}: {error}") from error
    return entries


def validate_release_archive(
    archive_path: Path,
    source_document: bytes,
    document_fields: dict[str, str],
    signing_report: dict[str, str],
) -> tuple[dict[str, bytes], str]:
    entries = read_tar_entries(archive_path)
    require(
        set(entries) == {"mactop-psx-telemetry", "LICENSE", "LICENSE_SUPPLY_CHAIN_REVIEW.md"},
        "release archive entry set differs from the exact three-file contract",
    )
    require(
        entries["LICENSE_SUPPLY_CHAIN_REVIEW.md"] == source_document,
        "release archive review document bytes differ from source",
    )
    archived_fields = validate_document_bytes(entries["LICENSE_SUPPLY_CHAIN_REVIEW.md"])
    require(archived_fields == document_fields, "archive document fields differ from source")
    validate_document_against_signing(archived_fields, signing_report)
    require(b"MIT License" in entries["LICENSE"], "release archive root MIT license is missing")
    binary_hash = sha256_bytes(entries["mactop-psx-telemetry"])
    require(binary_hash == signing_report["BINARY_SHA256"], "archive binary/signing hash mismatch")
    return entries, binary_hash


def require_object(value: Any, label: str) -> dict[str, Any]:
    require(isinstance(value, dict), f"{label} must be an object")
    return value


def validate_build_manifest(
    manifest: dict[str, Any],
    *,
    commit: str,
    tree: str,
    version: str,
    binary_hash: str,
    archive_hash: str,
    signature_metadata_hash: str,
    cdhash_full: str,
    document_fields: dict[str, str],
) -> None:
    require(manifest.get("schema_version") == "psx349.source-build-manifest.v4", "stale build-manifest schema")
    source = require_object(manifest.get("source"), "build source")
    require(source.get("commit") == commit, "build manifest source commit mismatch")
    require(source.get("tree") == tree, "build manifest source tree mismatch")
    require(source.get("rollback_parent") == ROLLBACK_ANCESTOR, "build manifest rollback mismatch")
    require(source.get("correction_base") == CORRECTION_BASE, "build manifest correction base mismatch")
    version_data = require_object(manifest.get("version"), "build version")
    require(version_data.get("value") == version, "build manifest version mismatch")
    require(version_data.get("rule") == document_fields["version_rule"], "build/document version-rule mismatch")
    require(version_data.get("embedded_source_commit") == commit, "embedded source commit mismatch")
    require(version_data.get("embedded_source_tree") == tree, "embedded source tree mismatch")

    artifacts = require_object(manifest.get("artifacts"), "build artifacts")
    require(require_object(artifacts.get("binary"), "binary artifact").get("sha256") == binary_hash, "build binary digest mismatch")
    require(require_object(artifacts.get("archive"), "archive artifact").get("sha256") == archive_hash, "build archive digest mismatch")
    signing = require_object(manifest.get("signing"), "build signing")
    expected_signing: dict[str, Any] = {
        "policy": "AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED",
        "mach_o_state": document_fields["mach_o_signing_state"],
        "lc_code_signature_count": 1,
        "codesign_verify_strict_verbose_2": True,
        "identity": document_fields["signing_identity"],
        "certificate_chain": document_fields["certificate_chain"],
        "provisioning_profile": document_fields["provisioning_profile"],
        "entitlements": document_fields["entitlements"],
        "candidate_cdhash_full_sha256": cdhash_full,
        "signature_metadata_sha256": signature_metadata_hash,
        "post_sign_binary_mutation": "NONE",
        "artifact_class": document_fields["artifact_class"],
        "platform_launch_sealed": True,
        "release_sealed": False,
        "provider_execution_authorized": False,
    }
    require(signing == expected_signing, "build-manifest signing classification disagrees with document/signature report")


def validate_evidence(
    evidence: Path,
    *,
    bundle: Path,
    release_archive: Path,
    source_document: bytes,
    document_fields: dict[str, str],
    signing_report: dict[str, str],
    archive_entries: dict[str, bytes],
    commit: str,
    tree: str,
    version: str,
) -> dict[str, str]:
    require(evidence.is_dir(), "evidence directory is missing")
    required = {
        "artifacts/mactop-psx-telemetry",
        f"artifacts/mactop-psx-telemetry_{version}_darwin_arm64.tar.gz",
        "license_supply_chain_review.md",
        "codesign_metadata.txt",
        "signing_state.txt",
        "provider_identity.json",
        "source_and_build_manifest.json",
        "sbom.spdx.json",
        "build_attestation.intoto.json",
        "evidence_manifest.json",
        "evidence_manifest.sha256",
    }
    actual_files = {
        str(path.relative_to(evidence)) for path in evidence.rglob("*") if path.is_file()
    }
    require(required <= actual_files, "evidence bundle is missing required contract files")

    evidence_document = (evidence / "license_supply_chain_review.md").read_bytes()
    require(evidence_document == source_document, "evidence review document bytes differ from source")
    require(validate_document_bytes(evidence_document) == document_fields, "evidence document fields differ")
    validate_document_against_signing(document_fields, signing_report)

    artifact_binary = evidence / "artifacts/mactop-psx-telemetry"
    artifact_archive = evidence / f"artifacts/mactop-psx-telemetry_{version}_darwin_arm64.tar.gz"
    binary_hash = sha256(artifact_binary)
    archive_hash = sha256(artifact_archive)
    require(artifact_binary.read_bytes() == archive_entries["mactop-psx-telemetry"], "evidence/archive binary bytes mismatch")
    require(artifact_archive.read_bytes() == release_archive.read_bytes(), "evidence release archive bytes mismatch")
    require(binary_hash == signing_report["BINARY_SHA256"], "evidence binary/signing hash mismatch")

    evidence_report = parse_signing_report((evidence / "signing_state.txt").read_text(encoding="utf-8"))
    require(evidence_report == signing_report, "evidence signing-state report differs from validated input")
    codesign_data = (evidence / "codesign_metadata.txt").read_bytes()
    codesign_text = codesign_data.decode("utf-8")
    require("Format=Mach-O thin (arm64)" in codesign_text, "codesign metadata is not thin arm64")
    require("Signature=adhoc" in codesign_text, "codesign metadata is not ad-hoc")
    require("Authority=" not in codesign_text, "codesign metadata contains an identity/certificate authority")
    require("TeamIdentifier=not set" in codesign_text, "codesign metadata contains a team identity")
    cdhash_full = signing_report["CANDIDATE_CDHASH_FULL_SHA256"]
    require(f"CandidateCDHashFull sha256={cdhash_full}" in codesign_text, "CodeDirectory digest edge mismatch")
    signature_metadata_hash = sha256_bytes(codesign_data)

    identity = require_object(load_json(evidence / "provider_identity.json"), "provider identity")
    require(identity.get("schema_version") == "psx349.provider-identity.v4", "stale provider-identity schema")
    for key, expected in {
        "issue": ISSUE,
        "version": version,
        "source_commit": commit,
        "source_tree": tree,
        "rollback_parent": ROLLBACK_ANCESTOR,
        "correction_base": CORRECTION_BASE,
        "review_result": REVIEW_RESULT,
        "runtime_authorized": False,
        "gate_b_authorized": False,
        "r3_promoted": False,
    }.items():
        require(identity.get(key) == expected, f"provider identity mismatch: {key}")
    launch = require_object(identity.get("platform_launch_seal"), "platform launch seal")
    expected_launch: dict[str, Any] = {
        "classification": "AD_HOC",
        "lc_code_signature_count": 1,
        "codesign_verify_strict": True,
        "identity": "ABSENT",
        "certificate_chain": "ABSENT",
        "provisioning_profile": "ABSENT",
        "entitlements": "ABSENT",
        "candidate_cdhash_full_sha256": cdhash_full,
        "signature_metadata_sha256": signature_metadata_hash,
        "provider_execution_authorized": False,
    }
    require(launch == expected_launch, "provider-identity signing classification disagrees")

    build = require_object(load_json(evidence / "source_and_build_manifest.json"), "build manifest")
    validate_build_manifest(
        build,
        commit=commit,
        tree=tree,
        version=version,
        binary_hash=binary_hash,
        archive_hash=archive_hash,
        signature_metadata_hash=signature_metadata_hash,
        cdhash_full=cdhash_full,
        document_fields=document_fields,
    )

    sbom_path = evidence / "sbom.spdx.json"
    sbom = require_object(load_json(sbom_path), "SBOM")
    require(sbom.get("spdxVersion") == "SPDX-2.3", "unexpected SPDX version")
    packages = sbom.get("packages")
    require(isinstance(packages, list), "SBOM packages must be a list")
    roots = [item for item in packages if isinstance(item, dict) and item.get("name") == "mactop-psx-telemetry"]
    require(len(roots) == 1, "SBOM must describe exactly one provider package")
    require(roots[0].get("versionInfo") == version, "SBOM version mismatch")
    checksums = roots[0].get("checksums")
    require(
        isinstance(checksums, list)
        and {item.get("checksumValue") for item in checksums if isinstance(item, dict) and item.get("algorithm") == "SHA256"} == {binary_hash},
        "SBOM binary digest mismatch",
    )
    sbom_hash = sha256(sbom_path)

    attestation_path = evidence / "build_attestation.intoto.json"
    attestation = require_object(load_json(attestation_path), "attestation")
    subjects = attestation.get("subject")
    require(isinstance(subjects, list), "attestation subjects must be a list")
    subject_edges: dict[str, str] = {}
    for item in subjects:
        require(isinstance(item, dict), "attestation subject must be an object")
        name = item.get("name")
        digest = require_object(item.get("digest"), "attestation subject digest").get("sha256")
        require(isinstance(name, str) and name not in subject_edges, "duplicate or invalid attestation subject")
        require(isinstance(digest, str), "attestation subject lacks sha256")
        subject_edges[name] = digest
    expected_edges = {
        "mactop-psx-telemetry": binary_hash,
        artifact_archive.name: archive_hash,
        "sbom.spdx.json": sbom_hash,
        "codesign_metadata.txt": signature_metadata_hash,
        "license_supply_chain_review.md": sha256_bytes(source_document),
    }
    require(subject_edges == expected_edges, "attestation subject/digest graph mismatch")
    predicate = require_object(attestation.get("predicate"), "attestation predicate")
    definition = require_object(predicate.get("buildDefinition"), "attestation build definition")
    require(
        definition.get("buildType") == "https://multica.ai/buildtypes/psx349-mactop-arm64-adhoc-launch-seal/v3",
        "stale attestation build type",
    )
    external = require_object(definition.get("externalParameters"), "attestation external parameters")
    for key, expected in {
        "version": version,
        "sourceCommit": commit,
        "sourceTree": tree,
        "machOSigningPolicy": "AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED",
        "lcCodeSignatureCount": 1,
        "candidateCDHashFullSha256": cdhash_full,
        "archiveContractRevision": "R1.2",
        "archiveContractDocumentSha256": sha256_bytes(source_document),
    }.items():
        require(external.get(key) == expected, f"attestation parameter mismatch: {key}")

    manifest_path = evidence / "evidence_manifest.json"
    manifest = require_object(load_json(manifest_path), "evidence manifest")
    for key, expected in {
        "schema_version": "psx349.evidence-manifest.v4",
        "issue_id": ISSUE_ID,
        "source_commit": commit,
        "source_tree": tree,
        "rollback_parent": ROLLBACK_ANCESTOR,
        "correction_base": CORRECTION_BASE,
        "review_result": REVIEW_RESULT,
    }.items():
        require(manifest.get(key) == expected, f"evidence manifest mismatch: {key}")
    require(ISSUE in str(manifest.get("manifest_binding", "")), "evidence manifest names a stale issue")
    entries = manifest.get("entries")
    require(isinstance(entries, list), "evidence manifest entries must be a list")
    manifest_edges: dict[str, str] = {}
    for item in entries:
        require(isinstance(item, dict), "evidence manifest entry must be an object")
        name, digest = item.get("filename"), item.get("sha256")
        require(isinstance(name, str) and name not in manifest_edges, "duplicate or invalid evidence manifest entry")
        require(isinstance(digest, str) and HEX64.fullmatch(digest) is not None, "invalid evidence manifest digest")
        require(item.get("review_result") == REVIEW_RESULT, "stale evidence-entry review result")
        require(ISSUE in str(item.get("attachment_or_comment_id", "")), "evidence entry names a stale issue")
        manifest_edges[name] = digest
    unmanifested = actual_files - {"evidence_manifest.json", "evidence_manifest.sha256"}
    require(set(manifest_edges) == unmanifested, "evidence manifest filename graph mismatch")
    for name, digest in manifest_edges.items():
        require(sha256(evidence / name) == digest, f"evidence manifest digest mismatch: {name}")
    manifest_hash = sha256(manifest_path)
    require(
        (evidence / "evidence_manifest.sha256").read_text(encoding="utf-8")
        == f"{manifest_hash}  evidence_manifest.json\n",
        "evidence-manifest self-binding mismatch",
    )

    bundle_entries = read_tar_entries(bundle)
    expected_bundle_entries = {
        f"{BUNDLE_PREFIX}/{name}": (evidence / name).read_bytes() for name in actual_files
    }
    require(set(bundle_entries) == set(expected_bundle_entries), "evidence bundle entry graph mismatch")
    for name, data in expected_bundle_entries.items():
        require(bundle_entries[name] == data, f"evidence bundle bytes mismatch: {name}")

    return {
        "binary_sha256": binary_hash,
        "archive_sha256": archive_hash,
        "document_sha256": sha256_bytes(source_document),
        "codedirectory_sha256": cdhash_full,
        "signature_metadata_sha256": signature_metadata_hash,
        "sbom_sha256": sbom_hash,
        "attestation_sha256": sha256(attestation_path),
        "evidence_manifest_sha256": manifest_hash,
        "evidence_bundle_sha256": sha256(bundle),
    }


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-document", type=Path, required=True)
    parser.add_argument("--document-only", action="store_true")
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--signing-state", type=Path)
    parser.add_argument("--evidence-dir", type=Path)
    parser.add_argument("--evidence-bundle", type=Path)
    parser.add_argument("--commit")
    parser.add_argument("--tree")
    parser.add_argument("--version")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    try:
        source_document = args.source_document.read_bytes()
        document_fields = validate_document_bytes(source_document)
        if args.document_only:
            require(
                all(
                    value is None
                    for value in (
                        args.archive,
                        args.signing_state,
                        args.evidence_dir,
                        args.evidence_bundle,
                        args.commit,
                        args.tree,
                        args.version,
                    )
                ),
                "--document-only cannot be combined with release inputs",
            )
            print("RESULT=PASS")
            print("DOCUMENT_REVISION=R1.2")
            print(f"DOCUMENT_SHA256={sha256_bytes(source_document)}")
            print("SIGNATURE_CONTRACT=AD_HOC_VALID_LC_CODE_SIGNATURE_1")
            print("UNDETERMINED=0")
            return 0

        require(args.archive is not None, "--archive is required")
        require(args.signing_state is not None, "--signing-state is required")
        require(args.evidence_dir is not None, "--evidence-dir is required")
        require(args.evidence_bundle is not None, "--evidence-bundle is required")
        require(isinstance(args.commit, str) and HEX40.fullmatch(args.commit) is not None, "invalid source commit")
        require(isinstance(args.tree, str) and HEX40.fullmatch(args.tree) is not None, "invalid source tree")
        expected_version = f"psx349-r1.2+{args.commit[:12]}"
        require(args.version == expected_version, "version does not bind the source commit")

        signing_report = parse_signing_report(args.signing_state.read_text(encoding="utf-8"))
        validate_document_against_signing(document_fields, signing_report)
        archive_entries, _ = validate_release_archive(
            args.archive, source_document, document_fields, signing_report
        )
        hashes = validate_evidence(
            args.evidence_dir,
            bundle=args.evidence_bundle,
            release_archive=args.archive,
            source_document=source_document,
            document_fields=document_fields,
            signing_report=signing_report,
            archive_entries=archive_entries,
            commit=args.commit,
            tree=args.tree,
            version=args.version,
        )
        print("RESULT=PASS")
        print("DOCUMENT_REVISION=R1.2")
        print("ARCHIVE_DOCUMENT_BYTES=MATCH")
        print("MANIFEST_SIGNATURE_CLASSIFICATION=RECONCILED")
        print("ATTESTATION_SUBJECT_DIGEST_EDGES=RECONCILED")
        for key, value in hashes.items():
            print(f"{key.upper()}={value}")
        print("UNDETERMINED=0")
        return 0
    except (ContractError, OSError, UnicodeDecodeError) as error:
        print("RESULT=FAIL")
        print(f"ERROR={error}")
        print("UNDETERMINED=0")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
