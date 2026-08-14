# PSX-355 R1.1 license and supply-chain review

## Provenance and license

- Upstream: `metaspartan/mactop`, baseline tag `v2.1.5`, rollback commit `c9e1f945013be6ba5706d4c62fe6a81e5d33ddcf`.
- Approved fork: `kamiilbardaq/mactop`.
- Root license: MIT, copyright 2024–2026 Carsen Klock.
- Adapted IOReport and battery translation units retain Carsen Klock's notice and SPDX MIT identifier. Newly authored Go orchestration, tests, evidence tooling, and public thermal wrapper retain the SLKASS CITY contributor notice and MIT identifier.
- Removed AppleSMC translation units are not packaged or linked.

## Dependency closure

No module was added and `go.mod`/`go.sum` remain unchanged. The exact target-specific `go list -deps` closure contains only Go 1.25.4 standard-library packages and the two provider-local packages. Unrelated modules declared for existing upstream commands are not reachable from `mactop-psx-telemetry`; the SPDX 2.3 SBOM is generated from the exact clean-checkout closure and bound to the binary.

The canonical packager is the repository-owned `scripts/psx349/create_reproducible_archive.py`, executed with the Python version pinned in `toolchain_lock.json`. GoReleaser is not part of this candidate recipe; the unpinned `.goreleaser-psx349.yaml` path was removed. The archive contains only the unsigned provider binary, root MIT `LICENSE`, and this review.

## Secret and signing boundary

No credential, token, key, certificate password, signing identity, or clone credential is stored in source, tests, configuration, evidence, SBOM, or attestation. ld64's linker-generated ad-hoc signature is removed and `LC_CODE_SIGNATURE` must be absent. The resulting object is accurately classified `UNSIGNED_STATIC_REVIEW_ARTIFACT`, not sealed and not authorized for execution. A later exact-hash human-owner SSH-signed annotated Git tag and independent R2 verification are mandatory.
