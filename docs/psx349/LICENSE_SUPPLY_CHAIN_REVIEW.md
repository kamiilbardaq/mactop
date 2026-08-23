# PSX-389 R1.2 license and supply-chain review

## Immutable candidate contract

The release archive carries one exact thin arm64 review candidate. Its Mach-O has a valid platform ad-hoc launch seal, exactly one `LC_CODE_SIGNATURE`, and a successful `codesign --verify --strict --verbose=2` result. The platform seal has no signing identity, certificate chain, provisioning profile, or entitlements.

The archive contract is machine-readable and must reconcile byte-for-byte with the source/build manifest, signing-state report, SPDX SBOM, in-toto attestation, evidence manifest, and evidence bundle:

- revision: `R1.2`
- version_rule: `psx349-r1.2+first12(source_commit)`
- architecture: `THIN_ARM64`
- mach_o_signing_state: `AD_HOC_VALID`
- artifact_class: `AD_HOC_LAUNCH_SEALED_REVIEW_ARTIFACT`
- lc_code_signature_count: `1`
- codesign_verify_strict_verbose_2: `PASS`
- signing_identity: `ABSENT`
- certificate_chain: `ABSENT`
- provisioning_profile: `ABSENT`
- entitlements: `ABSENT`
- platform_launch_seal: `PRESENT`
- human_owner_ssh_tag_seal: `ABSENT`
- provider_execution_authorized: `NO`
- release_sealed: `NO`

The exact source commit, source tree, version value, binary digest, CodeDirectory digest, archive digest, and evidence-edge digests are generated from the immutable candidate and recorded in its manifests; the tracked review cannot embed its own future commit hash without creating a circular source hash.

## Provenance and MIT license

- Upstream: `metaspartan/mactop`, baseline tag `v2.1.5`, upstream rollback commit `c9e1f945013be6ba5706d4c62fe6a81e5d33ddcf`.
- Approved fork: `kamiilbardaq/mactop`.
- Correction base: `155eae14616599e4baea252ab6b414c5103f7aa7`; rollback ancestor: `1bee20a79e4bec587a38a220afe551d22ddee6c8`.
- Root license: MIT, copyright 2024–2026 Carsen Klock.
- Adapted IOReport and battery translation units retain Carsen Klock's notice and SPDX MIT identifier. Newly authored Go orchestration, tests, evidence tooling, and public thermal wrapper retain the SLKASS CITY contributor notice and MIT identifier.
- Removed AppleSMC translation units are neither packaged nor linked.

No module was added, and `go.mod` plus `go.sum` remain unchanged. The target-specific dependency closure contains Go 1.25.4 standard-library packages and the two provider-local packages. The SPDX 2.3 SBOM binds that exact closure and candidate binary. The canonical repository packager preserves the candidate bytes and adds the root MIT `LICENSE` plus this review.

## Platform launch seal versus human-owner seal

The platform ad-hoc launch seal is the technical seal required for the arm64 Mach-O to retain valid on-disk code-signature structure. It does not identify or authenticate a human owner, establish a certificate trust chain, authorize provider execution, authorize distribution or installation, bypass notarization, authorize merge or product integration, permit live telemetry, satisfy Gate B, or promote R2/R3.

A separate human-owner SSH-signed annotated Git tag over the frozen tuple remains a later serial gate. The absent owner tag is not replaced by, and must never be inferred from, the present platform ad-hoc launch seal. A fresh independent read-only review must pass before any owner-seal ticket may be created.

## A-B01–A-B06 retained boundaries

- A-B01 retains the exact schema and data-field allowlist.
- A-B02 retains the narrow, read-only collection-domain boundary and rejects broad/private collection.
- A-B03 retains the no-workload, no-calibration, no-stress, and no provider-owned worker boundary.
- A-B04 retains deterministic provenance plus fail-closed API, dependency, and binary inventory reconciliation.
- A-B05 retains the no filesystem mutation, subprocess, network, screen-capture, control, or secret surface boundary.
- A-B06 retains the execution, distribution, installation, Gate B, and promotion authorization boundary.

Any stale revision, contradictory signing statement, digest mismatch, duplicate or missing archive entry, or disagreement among this document and the generated signature/manifests makes the release archive and evidence bundle invalid.
