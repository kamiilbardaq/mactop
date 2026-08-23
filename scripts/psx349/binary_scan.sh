#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu

if [ "$#" -ne 1 ]; then
  echo "usage: $0 /path/to/mactop-psx-telemetry" >&2
  exit 2
fi

binary=$1
test -f "$binary"

tmp=${PSX349_SCAN_TMPDIR:-${TMPDIR:-/tmp}}/psx349-binary-scan.$$
trap 'rm -f "$tmp" "$tmp.strings" "$tmp.libs" "$tmp.indirect" "$tmp.go"' EXIT HUP INT TERM

nm -u "$binary" >"$tmp"
strings "$binary" >"$tmp.strings"
otool -L "$binary" >"$tmp.libs"
otool -Iv "$binary" >"$tmp.indirect"
go tool nm "$binary" >"$tmp.go"

pattern='calibrat|kperf|kpep|kpc_|calibThread|bgCalibration|CGDisplayStream|CGPreflightScreenCaptureAccess|CGRequestScreenCaptureAccess|Screen Recording|SMCWrite|SMCSet|AppleSMC|IOConnectCallStructMethod|#KEY|/bin/(sh|bash|zsh)|(^|[^[:alnum:]_])ioreg([^[:alnum:]_]|$)|ifconfig|networksetup|rdma_ctl|ibv_devinfo|system_profiler|PrivateFrameworks|internal/app'
if grep -Ei -- "$pattern" "$tmp" "$tmp.strings" "$tmp.libs" "$tmp.indirect"; then
  echo "FAIL: forbidden binary surface found" >&2
  exit 1
fi

# Go's cgo runtime necessarily imports pthread_create for runtime/control
# threads. A-B03 forbids application-created workload workers, so reject
# provider-owned pthread references while explicitly allowing runtime/cgo.
if grep -Ei -- 'psxtelemetry.*pthread_create|mactop-psx-telemetry.*pthread_create' "$tmp" "$tmp.strings"; then
  echo "FAIL: provider-owned pthread worker found" >&2
  exit 1
fi

if grep -E -- 'os/exec|syscall\.Exec([^a-z]|$)|os\.StartProcess([^a-z]|$)|forkExec' "$tmp.go"; then
  echo "FAIL: reachable subprocess entry point found" >&2
  exit 1
fi

if grep -E -- 'os\.(Create|OpenFile|WriteFile|Mkdir|MkdirAll|Rename|Remove|Chmod|Chown)|syscall\.(Unlink|Rename|Mkdir|Chmod|Chown|Openat)' "$tmp.go" || \
   grep -Ei -- '_(unlink|rename|mkdir|chmod|chown|truncate|mkstemp|tempnam)$' "$tmp"; then
  echo "FAIL: reachable filesystem mutation entry point found" >&2
  exit 1
fi

if grep -Ei -- '_(socket|connect|listen|accept|send|sendto|recv|recvfrom|bind|getaddrinfo)$' "$tmp" || \
   grep -E -- 'net/http|net\.Dial|syscall\.Socket' "$tmp.go"; then
  echo "FAIL: network entry point found" >&2
  exit 1
fi

if grep -Ei -- 'IOHID|CoreWLAN|CoreGraphics|Network\.framework|Security\.framework' "$tmp" "$tmp.strings" "$tmp.libs" "$tmp.indirect"; then
  echo "FAIL: unapproved framework/symbol found" >&2
  exit 1
fi

unexpected_libraries=$(awk 'NR > 1 {print $1}' "$tmp.libs" | grep -Ev \
  '^(/System/Library/Frameworks/(CoreFoundation|Foundation|IOKit)\.framework/|/usr/lib/(libIOReport\.dylib|libobjc\.A\.dylib|libSystem\.B\.dylib))' || true)
if [ -n "$unexpected_libraries" ]; then
  printf '%s\n' "$unexpected_libraries" >&2
  echo "FAIL: library outside the frozen allowlist" >&2
  exit 1
fi

if codesign -dvv "$binary" >/dev/null 2>&1; then
  echo "FAIL: static-review artifact is signed; ad-hoc signing is forbidden" >&2
  exit 1
fi
if otool -l "$binary" | grep -q 'LC_CODE_SIGNATURE'; then
  echo "FAIL: unsigned artifact retains LC_CODE_SIGNATURE" >&2
  exit 1
fi

echo "PASS: forbidden binary surfaces absent; signing=UNSIGNED; LC_CODE_SIGNATURE=ABSENT"
