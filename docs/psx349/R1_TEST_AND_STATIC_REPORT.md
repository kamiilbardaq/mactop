# PSX-354 R1 test and static report

## Scope

Pure/mock tests and static source/dependency/build inspection only. No command that enters `NewNativeSession` sampling was executed. The built binary was inspected but not used for live telemetry.

## Toolchain

- Go: 1.25.4 darwin/arm64, official archive SHA-256 `c1b04e74251fe1dfbc5382e73d0c6d96f49642d8aebb7ee10a7ecd4cae36ebd2`
- Apple clang: 21.0.0 (`clang-2100.1.1.101`)
- Xcode: 26.6 (`17F113`); macOS SDK 26.5
- Build target: `GOOS=darwin GOARCH=arm64 CGO_ENABLED=1`
- Deployment target: macOS 12.0; `SDKROOT` resolved by `xcrun --sdk macosx --show-sdk-path`

## Executed commands and exits

Every command below exited `0`. The regular and race test runs used read-only `HOME`, `XDG_CONFIG_HOME`, and `XDG_STATE_HOME` roots, with separate writable Go cache/build-temp roots owned by the test harness.

```sh
go test ./internal/psxtelemetry ./cmd/mactop-psx-telemetry
go test -race -count=1 ./internal/psxtelemetry
go vet ./internal/psxtelemetry ./cmd/mactop-psx-telemetry
scripts/psx349/static_scan.sh
scripts/psx349/dependency_scan.sh
scripts/psx349/build_static_review.sh \
  build/psx349/mactop-psx-telemetry psx354-r1
scripts/psx349/binary_scan.sh build/psx349/mactop-psx-telemetry
scripts/psx349/generate_api_inventory.py \
  build/psx349/mactop-psx-telemetry docs/psx349/api_inventory.csv
ruby -e 'require "yaml"; YAML.load_file(".goreleaser-psx349.yaml")'
git diff --check
```

Tests cover the exact flag allowlist, unknown/unsafe flag rejection, bounded values, exact count, JSONL encoding, exact recursive schema, prohibited fields, null/stable-reason behavior, interruption/exit 130, native begin/finish failure, and absence of a fallback invocation.

The review build is an arm64 Mach-O. Its local R1 hash is evidence for static inspection only and will be reported in the ticket handoff; R2 must rebuild and bind its own immutable source/archive/binary hashes before signing.

The race build emitted one Apple linker `LC_DYSYMTAB` warning for a temporary cgo object; the test executable linked and the race run passed. This is retained as an R2 toolchain-review note rather than suppressed.
