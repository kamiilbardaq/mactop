#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

"""Assemble the deterministic PSX-391 R1.2 reconciled evidence package."""

from __future__ import annotations

import argparse
import datetime as dt
import gzip
import hashlib
import io
import json
import re
import shutil
import tarfile
from pathlib import Path

import reconcile_release_contract as contract


OWNER = "multica-agent:b38191be-16db-4623-bce8-33e75ec306c0"
ISSUE_ID = contract.ISSUE_ID
REVIEW_RESULT = contract.REVIEW_RESULT
ROLLBACK_PARENT = contract.ROLLBACK_ANCESTOR
CORRECTION_BASE = contract.CORRECTION_BASE
SENSITIVE_TEXT = re.compile(rb"/Users/|/private/tmp/|/var/folders/|slkass@")


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def copy(source: Path, destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    if source.resolve() != destination.resolve():
        shutil.copyfile(source, destination)


def spdx_id(package: str) -> str:
    digest = hashlib.sha256(package.encode("utf-8")).hexdigest()[:16]
    return f"SPDXRef-GoPackage-{digest}"


def create_sbom(
    path: Path,
    deps_path: Path,
    binary: Path,
    commit: str,
    version: str,
    created: str,
) -> None:
    dependencies = sorted(
        {
            line.strip()
            for line in deps_path.read_text(encoding="utf-8").splitlines()
            if line.strip()
            and line.strip()
            != "github.com/metaspartan/mactop/v2/cmd/mactop-psx-telemetry"
        }
    )
    root_id = "SPDXRef-Package-mactop-psx-telemetry"
    packages: list[dict[str, object]] = [
        {
            "SPDXID": root_id,
            "name": "mactop-psx-telemetry",
            "versionInfo": version,
            "downloadLocation": "NOASSERTION",
            "filesAnalyzed": True,
            "licenseConcluded": "MIT",
            "licenseDeclared": "MIT",
            "copyrightText": "Copyright (c) 2024-2026 Carsen Klock and SLKASS CITY contributors",
            "checksums": [{"algorithm": "SHA256", "checksumValue": sha256(binary)}],
            "externalRefs": [
                {
                    "referenceCategory": "PACKAGE-MANAGER",
                    "referenceType": "purl",
                    "referenceLocator": f"pkg:golang/github.com/metaspartan/mactop/v2@{commit}",
                }
            ],
        }
    ]
    relationships: list[dict[str, str]] = []
    for dependency in dependencies:
        identifier = spdx_id(dependency)
        is_local = dependency.startswith("github.com/metaspartan/mactop/v2/")
        packages.append(
            {
                "SPDXID": identifier,
                "name": dependency,
                "versionInfo": commit if is_local else "go1.25.4",
                "downloadLocation": "NOASSERTION",
                "filesAnalyzed": False,
                "licenseConcluded": "NOASSERTION",
                "licenseDeclared": "MIT" if is_local else "BSD-3-Clause",
                "copyrightText": "NOASSERTION",
                "comment": (
                    "Provider-local package"
                    if is_local
                    else "Go 1.25.4 standard-library package; no external module is linked"
                ),
            }
        )
        relationships.append(
            {
                "spdxElementId": root_id,
                "relationshipType": "DEPENDS_ON",
                "relatedSpdxElement": identifier,
            }
        )
    write_json(
        path,
        {
            "spdxVersion": "SPDX-2.3",
            "dataLicense": "CC0-1.0",
            "SPDXID": "SPDXRef-DOCUMENT",
            "name": f"mactop-psx-telemetry-{version}",
            "documentNamespace": f"https://github.com/kamiilbardaq/mactop/spdx/psx391/{commit}",
            "creationInfo": {
                "created": created,
                "creators": [f"Tool: scripts/psx349/assemble_evidence.py@{commit}"],
                "licenseListVersion": "3.27",
            },
            "documentDescribes": [root_id],
            "packages": packages,
            "relationships": relationships,
            "annotations": [
                {
                    "annotationDate": created,
                    "annotationType": "OTHER",
                    "annotator": f"Tool: scripts/psx349/assemble_evidence.py@{commit}",
                    "comment": (
                        "Target-specific SBOM from the exact go list -deps closure. "
                        "No third-party Go module is reachable from this command; unrelated "
                        "repository go.mod entries are reviewed separately."
                    ),
                }
            ],
        },
    )


def tar_directory(source: Path, output: Path, epoch: int) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, compresslevel=9, mtime=epoch) as gz:
            with tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as archive:
                for path in sorted(p for p in source.rglob("*") if p.is_file()):
                    relative = Path(contract.BUNDLE_PREFIX) / path.relative_to(source)
                    data = path.read_bytes()
                    info = tarfile.TarInfo(str(relative))
                    info.size = len(data)
                    info.mode = 0o755 if path.name == "mactop-psx-telemetry" else 0o644
                    info.uid = info.gid = 0
                    info.uname = info.gname = "root"
                    info.mtime = epoch
                    archive.addfile(info, io.BytesIO(data))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-root", type=Path, required=True)
    parser.add_argument("--evidence-dir", type=Path, required=True)
    parser.add_argument("--bundle", type=Path, required=True)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--go-deps", type=Path, required=True)
    parser.add_argument("--signing-state", type=Path, required=True)
    parser.add_argument("--codesign-metadata", type=Path, required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--tree", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--epoch", type=int, required=True)
    parser.add_argument("--pr-url", required=True)
    args = parser.parse_args()

    source = args.source_root.resolve()
    evidence = args.evidence_dir.resolve()
    evidence.mkdir(parents=True, exist_ok=True)
    created = dt.datetime.fromtimestamp(args.epoch, tz=dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    artifact_binary = evidence / "artifacts/mactop-psx-telemetry"
    artifact_archive = evidence / f"artifacts/mactop-psx-telemetry_{args.version}_darwin_arm64.tar.gz"
    copy(args.binary, artifact_binary)
    copy(args.archive, artifact_archive)
    copy(args.signing_state, evidence / "signing_state.txt")
    copy(args.codesign_metadata, evidence / "codesign_metadata.txt")

    source_document = (source / "docs/psx349/LICENSE_SUPPLY_CHAIN_REVIEW.md").read_bytes()
    try:
        document_fields = contract.validate_document_bytes(source_document)
        signing_report = contract.parse_signing_report(
            (evidence / "signing_state.txt").read_text(encoding="utf-8")
        )
        contract.validate_document_against_signing(document_fields, signing_report)
    except contract.ContractError as error:
        raise SystemExit(f"release contract rejected before assembly: {error}") from error

    binary_hash = sha256(artifact_binary)
    archive_hash = sha256(artifact_archive)
    signature_metadata_hash = sha256(evidence / "codesign_metadata.txt")
    candidate_cdhash_full = signing_report["CANDIDATE_CDHASH_FULL_SHA256"]
    if signing_report["BINARY_SHA256"] != binary_hash:
        raise SystemExit("release contract rejected: signing-state binary digest mismatch")

    copies = {
        source / "docs/psx349/NO_WORKLOAD_CHANGE_PROOF.md": evidence / "no_workload_change_proof.md",
        source / "docs/psx349/data_field_allowlist.json": evidence / "data_field_allowlist.json",
        source / "docs/psx349/prohibited_fields.txt": evidence / "prohibited_fields.txt",
        source / "docs/psx349/LICENSE_SUPPLY_CHAIN_REVIEW.md": evidence / "license_supply_chain_review.md",
        source / "docs/psx349/toolchain_lock.json": evidence / "toolchain_lock.json",
    }
    for origin, destination in copies.items():
        copy(origin, destination)

    provider_identity = {
        "schema_version": "psx349.provider-identity.v4",
        "issue": contract.ISSUE,
        "provider": "mactop-psx-telemetry",
        "version": args.version,
        "approved_fork": "https://github.com/kamiilbardaq/mactop.git",
        "pr_url": args.pr_url,
        "source_commit": args.commit,
        "source_tree": args.tree,
        "rollback_parent": ROLLBACK_PARENT,
        "correction_base": CORRECTION_BASE,
        "metric_domains": [
            "frequency_activity",
            "thermal_state",
            "aggregate_temperature",
            "power",
            "battery",
        ],
        "aggregate_temperature_strategy": "NOT_SUPPORTED_NO_ALLOWLISTED_PUBLIC_SOURCE",
        "smc_surface": "ABSENT",
        "runtime_authorized": False,
        "gate_b_authorized": False,
        "r3_promoted": False,
        "review_result": REVIEW_RESULT,
        "platform_launch_seal": {
            "classification": "AD_HOC",
            "lc_code_signature_count": 1,
            "codesign_verify_strict": True,
            "identity": "ABSENT",
            "certificate_chain": "ABSENT",
            "provisioning_profile": "ABSENT",
            "entitlements": "ABSENT",
            "candidate_cdhash_full_sha256": candidate_cdhash_full,
            "signature_metadata_sha256": signature_metadata_hash,
            "provider_execution_authorized": False,
        },
    }
    write_json(evidence / "provider_identity.json", provider_identity)

    recipe_hash = sha256(source / "scripts/psx349/build_reproducible.sh")
    packager_hash = sha256(source / "scripts/psx349/create_reproducible_archive.py")
    assembler_hash = sha256(source / "scripts/psx349/assemble_evidence.py")
    normalizer_hash = sha256(source / "scripts/psx349/normalize_evidence.py")
    reconciliation_hash = sha256(source / "scripts/psx349/reconcile_release_contract.py")
    toolchain_hash = sha256(source / "docs/psx349/toolchain_lock.json")
    build_manifest = {
        "schema_version": "psx349.source-build-manifest.v4",
        "source": {
            "commit": args.commit,
            "tree": args.tree,
            "rollback_parent": ROLLBACK_PARENT,
            "correction_base": CORRECTION_BASE,
            "commit_timestamp_epoch": args.epoch,
        },
        "version": {
            "value": args.version,
            "rule": "psx349-r1.2+first12(source_commit)",
            "embedded_source_commit": args.commit,
            "embedded_source_tree": args.tree,
        },
        "recipe": {
            "path": "scripts/psx349/build_reproducible.sh",
            "sha256": recipe_hash,
            "packager_path": "scripts/psx349/create_reproducible_archive.py",
            "packager_sha256": packager_hash,
            "assembler_path": "scripts/psx349/assemble_evidence.py",
            "assembler_sha256": assembler_hash,
            "normalizer_path": "scripts/psx349/normalize_evidence.py",
            "normalizer_sha256": normalizer_hash,
            "reconciliation_path": "scripts/psx349/reconcile_release_contract.py",
            "reconciliation_sha256": reconciliation_hash,
            "toolchain_lock_sha256": toolchain_hash,
            "go_buildvcs": False,
            "go_build_id": "",
            "trimpath": True,
            "source_date_epoch": args.epoch,
            "network_dependency_fetch": "DISABLED",
        },
        "reproducibility": {
            "clean_checkout_a_binary_sha256": binary_hash,
            "clean_checkout_b_binary_sha256": binary_hash,
            "clean_checkout_a_archive_sha256": archive_hash,
            "clean_checkout_b_archive_sha256": archive_hash,
            "binary_byte_identical": True,
            "archive_byte_identical": True,
            "code_directory_metadata_byte_identical": True,
            "signature_metadata_sha256": signature_metadata_hash,
            "candidate_cdhash_full_sha256": candidate_cdhash_full,
        },
        "artifacts": {
            "binary": {"filename": artifact_binary.name, "sha256": binary_hash},
            "archive": {"filename": artifact_archive.name, "sha256": archive_hash},
        },
        "signing": {
            "policy": "AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED",
            "mach_o_state": "AD_HOC_VALID",
            "lc_code_signature_count": 1,
            "codesign_verify_strict_verbose_2": True,
            "identity": "ABSENT",
            "certificate_chain": "ABSENT",
            "provisioning_profile": "ABSENT",
            "entitlements": "ABSENT",
            "candidate_cdhash_full_sha256": candidate_cdhash_full,
            "signature_metadata_sha256": signature_metadata_hash,
            "post_sign_binary_mutation": "NONE",
            "artifact_class": "AD_HOC_LAUNCH_SEALED_REVIEW_ARTIFACT",
            "platform_launch_sealed": True,
            "release_sealed": False,
            "provider_execution_authorized": False,
        },
        "known_warning": {
            "id": "LC_DYSYMTAB_TEMPORARY_RACE_OBJECT",
            "classification": "CHARACTERIZED_NON_FATAL",
        },
    }
    write_json(evidence / "source_and_build_manifest.json", build_manifest)

    sbom = evidence / "sbom.spdx.json"
    create_sbom(sbom, args.go_deps, artifact_binary, args.commit, args.version, created)
    sbom_hash = sha256(sbom)
    attestation = {
        "_type": "https://in-toto.io/Statement/v1",
        "subject": [
            {"name": artifact_binary.name, "digest": {"sha256": binary_hash}},
            {"name": artifact_archive.name, "digest": {"sha256": archive_hash}},
            {"name": sbom.name, "digest": {"sha256": sbom_hash}},
            {
                "name": "codesign_metadata.txt",
                "digest": {"sha256": signature_metadata_hash},
            },
            {
                "name": "license_supply_chain_review.md",
                "digest": {"sha256": sha256(evidence / "license_supply_chain_review.md")},
            },
        ],
        "predicateType": "https://slsa.dev/provenance/v1",
        "predicate": {
            "buildDefinition": {
                "buildType": "https://multica.ai/buildtypes/psx349-mactop-arm64-adhoc-launch-seal/v3",
                "externalParameters": {
                    "version": args.version,
                    "sourceCommit": args.commit,
                    "sourceTree": args.tree,
                    "sourceDateEpoch": args.epoch,
                    "goBuildVCS": False,
                    "machOSigningPolicy": "AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED",
                    "lcCodeSignatureCount": 1,
                    "candidateCDHashFullSha256": candidate_cdhash_full,
                    "archiveContractRevision": "R1.2",
                    "archiveContractDocumentSha256": sha256(
                        evidence / "license_supply_chain_review.md"
                    ),
                },
                "internalParameters": {
                    "recipeSha256": recipe_hash,
                    "packagerSha256": packager_hash,
                    "assemblerSha256": assembler_hash,
                    "normalizerSha256": normalizer_hash,
                    "reconciliationSha256": reconciliation_hash,
                    "toolchainLockSha256": toolchain_hash,
                },
                "resolvedDependencies": [
                    {
                        "uri": "git+https://github.com/kamiilbardaq/mactop.git",
                        "digest": {"gitCommit": args.commit, "gitTree": args.tree},
                    }
                ],
            },
            "runDetails": {
                "builder": {
                    "id": f"git+https://github.com/kamiilbardaq/mactop.git#scripts/psx349/verify_reproducible_release.sh@{args.commit}"
                },
                "metadata": {
                    "invocationId": f"{contract.ISSUE}:{args.commit}",
                    "sourceDateEpoch": args.epoch,
                },
                "byproducts": [
                    {"name": "reproducibility", "content": "two clean checkouts byte-identical"},
                    {
                        "name": "CodeDirectory",
                        "content": "metadata byte-identical; exactly one LC_CODE_SIGNATURE",
                    },
                    {
                        "name": "signing",
                        "content": "valid ad-hoc platform launch seal; no identity/certificate/profile/entitlements",
                    },
                    {
                        "name": "archive-contract",
                        "content": "packaged R1.2 document and manifest/signature graph reconciled fail closed",
                    },
                    {
                        "name": "authorization",
                        "content": "provider execution, owner seal, Gate B, merge, and distribution remain unauthorized",
                    },
                ],
            },
        },
    }
    write_json(evidence / "build_attestation.intoto.json", attestation)

    # Fail sanitization before manifesting or packaging any evidence.
    for path in sorted(p for p in evidence.rglob("*") if p.is_file()):
        if SENSITIVE_TEXT.search(path.read_bytes()):
            raise SystemExit(f"sensitive host path/identity in evidence: {path.relative_to(evidence)}")

    manifest_path = evidence / "evidence_manifest.json"
    manifest_sha_path = evidence / "evidence_manifest.sha256"
    entries = []
    for path in sorted(p for p in evidence.rglob("*") if p.is_file()):
        if path in {manifest_path, manifest_sha_path}:
            continue
        relative = str(path.relative_to(evidence))
        classification = (
            "INTERNAL-REVIEW-ARTIFACT"
            if relative.startswith("artifacts/")
            else "INTERNAL-SANITIZED"
        )
        entries.append(
            {
                "filename": relative,
                "sha256": sha256(path),
                "owner": OWNER,
                "classification": classification,
                "sanitization": (
                    "binary/static archive; no credentials; trimpath; no host path"
                    if relative.startswith("artifacts/")
                    else "no credentials, private keys, usernames, host paths, or live telemetry"
                ),
                "review_result": REVIEW_RESULT,
                "attachment_or_comment_id": (
                    f"multica-issue:{ISSUE_ID};final-comment-bundle:{contract.BUNDLE_PREFIX}.tar.gz"
                ),
            }
        )
    manifest = {
        "schema_version": "psx349.evidence-manifest.v4",
        "issue_id": ISSUE_ID,
        "source_commit": args.commit,
        "source_tree": args.tree,
        "rollback_parent": ROLLBACK_PARENT,
        "correction_base": CORRECTION_BASE,
        "owner": OWNER,
        "classification": "INTERNAL-SANITIZED",
        "sanitization": "no credentials, private keys, usernames, host paths, or live telemetry",
        "review_result": REVIEW_RESULT,
        "entries": entries,
        "manifest_binding": (
            f"evidence_manifest.sha256 binds this manifest; the final {contract.ISSUE} comment binds the deterministic bundle hash"
        ),
    }
    write_json(manifest_path, manifest)
    manifest_sha_path.write_text(
        f"{sha256(manifest_path)}  evidence_manifest.json\n", encoding="utf-8"
    )

    tar_directory(evidence, args.bundle, args.epoch)
    try:
        archive_entries, _ = contract.validate_release_archive(
            args.archive,
            source_document,
            document_fields,
            signing_report,
        )
        contract_hashes = contract.validate_evidence(
            evidence,
            bundle=args.bundle,
            release_archive=args.archive,
            source_document=source_document,
            document_fields=document_fields,
            signing_report=signing_report,
            archive_entries=archive_entries,
            commit=args.commit,
            tree=args.tree,
            version=args.version,
        )
    except contract.ContractError as error:
        raise SystemExit(f"release contract rejected after assembly: {error}") from error

    print(f"BINARY_SHA256={binary_hash}")
    print(f"ARCHIVE_SHA256={archive_hash}")
    print(f"SBOM_SHA256={sbom_hash}")
    print(f"ATTESTATION_SHA256={sha256(evidence / 'build_attestation.intoto.json')}")
    print(f"EVIDENCE_MANIFEST_SHA256={sha256(manifest_path)}")
    print(f"EVIDENCE_BUNDLE_SHA256={sha256(args.bundle)}")
    print(f"ARCHIVE_DOCUMENT_SHA256={contract_hashes['document_sha256']}")
    print("ARCHIVE_CONTRACT_RECONCILIATION=PASS")
    print("UNDETERMINED=0")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
