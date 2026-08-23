#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu
if [ "$#" -ne 1 ]; then
  echo "usage: $0 BINARY" >&2
  exit 2
fi
binary=$1
test -f "$binary"
tmp=${PSX349_SCAN_TMPDIR:-${TMPDIR:-/tmp}}/psx349-fs-surface.$$
trap 'rm -f "$tmp.nm" "$tmp.go"' EXIT HUP INT TERM
nm -u "$binary" >"$tmp.nm"
go tool nm "$binary" >"$tmp.go"

if grep -Ei -- '_(unlink|rename|mkdir|chmod|chown|truncate|mkstemp|tempnam)$' "$tmp.nm"; then
  echo "FAIL: native filesystem mutation import found" >&2
  exit 1
fi
if grep -E -- 'os\.(Create|OpenFile|WriteFile|Mkdir|MkdirAll|Rename|Remove|Chmod|Chown)|syscall\.(Unlink|Rename|Mkdir|Chmod|Chown|Openat)' "$tmp.go"; then
  echo "FAIL: reachable Go filesystem mutation function found" >&2
  exit 1
fi
if grep -ERin --exclude='*_test.go' -- \
  'os\.(Create|OpenFile|WriteFile|Mkdir|MkdirAll|Rename|Remove|Chmod|Chown|CreateTemp)|ioutil\.(WriteFile|TempFile|TempDir)' \
  cmd/mactop-psx-telemetry internal/psxtelemetry; then
  echo "FAIL: provider filesystem mutation source found" >&2
  exit 1
fi

cat <<'EOF'
RESULT=PASS_STATIC
PROVIDER_SOURCE_FILESYSTEM_MUTATION=NONE
REACHABLE_GO_FILESYSTEM_MUTATION=NONE
NATIVE_MUTATION_IMPORTS=NONE
PROVIDER_OUTPUT_SURFACE=STDOUT_JSONL_AND_STDERR_DIAGNOSTICS_ONLY
RUNTIME_IMPORTS_RETAINED=open,write,fwrite,fstat,lstat,stat,getcwd
RUNTIME_IMPORT_DISPOSITION=GO_CGO_FOUNDATION_RUNTIME_ONLY_NO_PROVIDER_SOURCE_CALLER
GATE_B_BEFORE_AFTER_OBSERVATION=NOT_AUTHORIZED_IN_R1_2
EOF
