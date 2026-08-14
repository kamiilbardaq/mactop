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
expected_version="psx355-r1.1+$(printf '%s' "$source_commit" | cut -c1-12)"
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

# ld64 linker-signs arm64 output ad hoc. The frozen policy forbids that state,
# so normalize to a genuinely unsigned static-review artifact and prove the
# load command is absent. This artifact is not authorized for execution.
if codesign -dvv "$output" 2>&1 | grep -q 'Signature=adhoc'; then
  codesign --remove-signature "$output"
fi
if codesign -dvv "$output" >/dev/null 2>&1; then
  fail "candidate remained signed after normalization"
fi
if otool -l "$output" | grep -q 'LC_CODE_SIGNATURE'; then
  fail "candidate retains LC_CODE_SIGNATURE"
fi
for binding in "$version" "$source_commit" "$source_tree"; do
  if ! strings -a "$output" | grep -Fx -- "$binding" >/dev/null; then
    fail "binary is missing exact embedded provenance binding: $binding"
  fi
done

chmod 0755 "$output"
echo "PASS: deterministic unsigned build"
echo "VERSION=$version"
echo "SOURCE_COMMIT=$source_commit"
echo "SOURCE_TREE=$source_tree"
echo "EMBEDDED_PROVENANCE_BINDINGS=VERIFIED"
shasum -a 256 "$output"
