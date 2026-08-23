# PSX-391 R1.2 test, static, archive-contract, and provenance report

## Scope and disposition

This correction retains the prior A-B02/A-B04/provenance remediation and the reconciled R1.2 platform ad-hoc launch seal, then canonicalizes host-local command environments and test-runner elapsed fields before evidence hashing. The technical result is `R1_2_EVIDENCE_DETERMINISM_CORRECTED_AWAITING_INDEPENDENT_REVIEW`; it is not Gate A approval, a human-owner seal, R2/R3 promotion, or runtime authorization.

## Enforced validation

The canonical verifier runs, with exact exit codes captured in the generated evidence package:

```sh
go test -count=1 ./internal/psxtelemetry ./cmd/mactop-psx-telemetry
go test -race -count=1 ./internal/psxtelemetry
go vet ./internal/psxtelemetry ./cmd/mactop-psx-telemetry
python3 -m unittest scripts/psx349/test_generate_api_inventory.py
python3 -m unittest scripts/psx349/test_reconcile_release_contract.py
python3 -m unittest scripts/psx349/test_evidence_determinism.py
scripts/psx349/static_scan.sh
scripts/psx349/dependency_scan.sh
scripts/psx349/binary_scan.sh <unsigned-binary>
scripts/psx349/generate_api_inventory.py <binary> <csv> <surfaces-json>
scripts/psx349/filesystem_write_surface.sh <binary>
scripts/psx349/signing_state.sh <binary> <version> <commit> <tree>
scripts/psx349/reconcile_release_contract.py <archive/evidence inputs>
git diff --check c9e1f945013be6ba5706d4c62fe6a81e5d33ddcf..<candidate>
```

It also audits every changed path, proves `go.mod`, `go.sum`, and `internal/app/**` unchanged, checks read-only HOME/XDG roots before/after pure/mock tests, performs two independent clean-checkout builds and archives with separate caches/temp roots, and requires byte identity for binaries, archives, inventories, and surface records. The evidence-determinism suite repeats assembly with deliberately reordered/duplicated PATH entries, inserted wrapper directories, alternate home/workspace spellings, and different Go/Python elapsed strings; the three affected reports, manifest, manifest binding, and final bundle must remain byte-identical while test counts, commands, result classes, and exit statuses remain visible.

Tests cover the exact CLI/schema, stable null reasons, interruption, per-domain failures, the exact allowlisted native-call ledger, an unreachable adversarial broad collector, and fabricated CF/ObjC/private-write inventory probes. Static and binary scans reject workload, SMC enumeration/control, screen capture/TCC, filesystem mutation, subprocess, network, private frameworks, unknown libraries, ad-hoc signing, and code-signature load commands.

## Toolchain and artifacts

The toolchain and VCS/version rules are frozen in `toolchain_lock.json`; the complete recipe is `REPRODUCIBLE_BUILD_AND_SEAL.md`. The final generated evidence—not this tracked narrative—binds the immutable commit/tree and reproducible binary/archive, SPDX SBOM, provenance attestation, inventory, and manifest hashes.

The previously characterized temporary-object `LC_DYSYMTAB` race-link warning remains non-fatal if emitted and is preserved in raw command evidence; it is never suppressed or treated as a PASS by itself. Any new/fatal linker finding fails the verifier.
