#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"
go_bin=${PSX349_GO:-$(command -v go || true)}
[ -n "$go_bin" ] && [ -x "$go_bin" ] || {
  echo "FAIL: PSX349_GO/go executable not found" >&2
  exit 1
}

portable_deps=$(CGO_ENABLED=0 GOOS=linux GOARCH=arm64 "$go_bin" list -deps ./cmd/mactop-psx-telemetry)
target_deps=$(CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 "$go_bin" list -deps ./cmd/mactop-psx-telemetry)
deps=$(printf '%s\n%s\n' "$portable_deps" "$target_deps" | sort -u)
printf '%s\n' "$deps"

for forbidden in github.com/metaspartan/mactop/v2/internal/app os/exec net net/http; do
  if printf '%s\n' "$deps" | grep -Fx -- "$forbidden" >/dev/null; then
    echo "FAIL: forbidden dependency: $forbidden" >&2
    exit 1
  fi
done

echo "PASS: forbidden dependencies absent"
