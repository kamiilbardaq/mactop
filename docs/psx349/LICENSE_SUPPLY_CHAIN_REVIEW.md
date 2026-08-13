# PSX-354 R1 license and supply-chain review

## Upstream provenance

- Upstream project: `metaspartan/mactop`
- Approved fork: `kamiilbardaq/mactop`
- Baseline tag: `v2.1.5`
- Baseline commit and rollback parent: `c9e1f945013be6ba5706d4c62fe6a81e5d33ddcf`
- Baseline license: MIT, root `LICENSE`, copyright 2024–2026 Carsen Klock

## Treatment

- Adapted IOReport, SMC, and battery translation units retain Carsen Klock's copyright and SPDX MIT marker.
- Newly authored Go orchestration, closed schema, CLI, tests, scripts, and public thermal wrapper carry an MIT SPDX marker and the SLKASS CITY contributor notice.
- The root MIT `LICENSE` is unchanged. `.goreleaser-psx349.yaml` includes it in the derivative archive.
- No third-party Go module was added and `go.mod`/`go.sum` are unchanged.
- The derivative does not copy or compile `internal/app`; it uses a separate command and isolated internal package.

## Secret and signing boundary

No credential, token, key, certificate password, notary secret, signing identity, or clone credential is stored in source, configuration, documentation, tests, or scripts. R1 does not tag, sign, notarize, merge, or publish a release. Signed-tag and artifact policy remain fail-closed for R2/R3.
