#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu

if [ "$#" -ne 5 ]; then
  echo "usage: $0 OUTPUT VERSION SOURCE_COMMIT SOURCE_TREE SOURCE_DATE_EPOCH" >&2
  exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
output=$1
version=$2
source_commit=$3
source_tree=$4
source_date_epoch=$5
go_bin=${PSX349_GO:-$(command -v go || true)}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[ -n "$go_bin" ] && [ -x "$go_bin" ] || fail "PSX349_GO/go executable not found"
[ "$("$go_bin" version)" = "go version go1.25.4 darwin/arm64" ] || fail "unapproved Go version"
[ "$(shasum -a 256 "$go_bin" | awk '{print $1}')" = "640890fc06f592fee320b1f3413d94b3324744cc63bcd7efb267a2cc560729b4" ] || fail "unapproved Go executable"
[ "$(xcodebuild -version | sed -n '1p')" = "Xcode 26.6" ] || fail "unapproved Xcode version"
[ "$(xcodebuild -version | sed -n '2p')" = "Build version 17F113" ] || fail "unapproved Xcode build"
[ "$(xcrun --sdk macosx --show-sdk-version)" = "26.5" ] || fail "unapproved macOS SDK version"
[ "$(xcrun --sdk macosx --show-sdk-build-version)" = "25F70" ] || fail "unapproved macOS SDK build"
[ "$(clang --version | sed -n '1p')" = "Apple clang version 21.0.0 (clang-2100.1.1.101)" ] || fail "unapproved clang"

case "$source_commit" in
  *[!0-9a-f]*|'') fail "SOURCE_COMMIT must be lowercase hexadecimal" ;;
esac
case "$source_tree" in
  *[!0-9a-f]*|'') fail "SOURCE_TREE must be lowercase hexadecimal" ;;
esac
[ "${#source_commit}" -eq 40 ] || fail "SOURCE_COMMIT must be 40 hex characters"
[ "${#source_tree}" -eq 40 ] || fail "SOURCE_TREE must be 40 hex characters"
case "$source_date_epoch" in
  *[!0-9]*|'') fail "SOURCE_DATE_EPOCH must be an integer" ;;
esac
expected_version="psx349-r1.2+$(printf '%s' "$source_commit" | cut -c1-12)"
[ "$version" = "$expected_version" ] || fail "VERSION must be $expected_version"

cd "$root"
[ "$(git rev-parse HEAD)" = "$source_commit" ] || fail "checkout HEAD does not equal SOURCE_COMMIT"
[ "$(git show -s --format=%T HEAD)" = "$source_tree" ] || fail "checkout tree does not equal SOURCE_TREE"
[ "$(git show -s --format=%ct HEAD)" = "$source_date_epoch" ] || fail "SOURCE_DATE_EPOCH does not equal commit timestamp"
[ -z "$(git status --porcelain --untracked-files=no)" ] || fail "tracked checkout is dirty"

: "${SDKROOT:=$(xcrun --sdk macosx --show-sdk-path)}"
: "${MACOSX_DEPLOYMENT_TARGET:=12.0}"
: "${GOCACHE:?GOCACHE must point to an isolated writable directory}"
: "${GOTMPDIR:?GOTMPDIR must point to an isolated writable directory}"
: "${GOMODCACHE:?GOMODCACHE must point to an isolated writable directory}"
mkdir -p "$GOCACHE" "$GOTMPDIR" "$GOMODCACHE" "$(dirname -- "$output")"

export SDKROOT MACOSX_DEPLOYMENT_TARGET
export CGO_ENABLED=1 GOOS=darwin GOARCH=arm64
export GOTOOLCHAIN=local GOPROXY=off GOSUMDB=off GOENV=off
export SOURCE_DATE_EPOCH TZ=UTC LC_ALL=C LANG=C ZERO_AR_DATE=1
export CGO_CFLAGS="-O2 -g0 -fdebug-prefix-map=$root=/src -fmacro-prefix-map=$root=/src"
export CGO_CPPFLAGS="-fdebug-prefix-map=$root=/src -fmacro-prefix-map=$root=/src"
umask 022

"$go_bin" build -buildvcs=false -trimpath -mod=readonly \
  -ldflags "-buildid= -linkmode=external -extldflags=-Wl,-dead_strip_dylibs,-no_uuid -X github.com/metaspartan/mactop/v2/internal/psxtelemetry.Version=$version -X github.com/metaspartan/mactop/v2/internal/psxtelemetry.SourceCommit=$source_commit -X github.com/metaspartan/mactop/v2/internal/psxtelemetry.SourceTree=$source_tree" \
  -o "$output" ./cmd/mactop-psx-telemetry

chmod 0755 "$output"

# ld64 linker-signs arm64 output ad hoc. Preserve that deterministic platform
# launch seal. A genuinely unsigned linker output is the only state eligible
# for one deterministic local normalization; malformed, invalid, or duplicate
# signing states stop instead of being rewritten.
lc_count=$(otool -l "$output" | awk '$1 == "cmd" && $2 == "LC_CODE_SIGNATURE" {count++} END {print count+0}')
signing_origin=LINKER_GENERATED_AD_HOC
if [ "$lc_count" -eq 0 ]; then
  set +e
  unsigned_display=$(codesign -dvv "$output" 2>&1)
  unsigned_status=$?
  set -e
  if [ "$unsigned_status" -eq 0 ] || ! printf '%s\n' "$unsigned_display" | grep -q 'code object is not signed at all'; then
    printf '%s\n' "$unsigned_display" >&2
    fail "zero-signature linker output has an unexpected codesign state"
  fi
  codesign --force --sign - --timestamp=none --identifier a.out "$output"
  signing_origin=DETERMINISTIC_LOCAL_AD_HOC_NORMALIZATION
elif [ "$lc_count" -ne 1 ]; then
  fail "linker output must contain zero or one LC_CODE_SIGNATURE, found $lc_count"
fi

sealed_sha256=$(shasum -a 256 "$output" | awk '{print $1}')
"$root/scripts/psx349/signing_state.sh" \
  "$output" "$version" "$source_commit" "$source_tree"
verified_sha256=$(shasum -a 256 "$output" | awk '{print $1}')
[ "$sealed_sha256" = "$verified_sha256" ] || fail "binary changed after ad-hoc signing"

echo "PASS: deterministic arm64 ad-hoc launch-sealed build"
echo "VERSION=$version"
echo "SOURCE_COMMIT=$source_commit"
echo "SOURCE_TREE=$source_tree"
echo "EMBEDDED_PROVENANCE_BINDINGS=VERIFIED"
echo "SIGNING_ORIGIN=$signing_origin"
echo "POST_SIGN_BINARY_MUTATION=NONE"
shasum -a 256 "$output"
