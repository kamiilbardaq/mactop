#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu

if [ "$#" -ne 2 ]; then
  echo "usage: $0 OUTPUT VERSION" >&2
  exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
output=$1
version=$2

: "${SDKROOT:=$(xcrun --sdk macosx --show-sdk-path)}"
: "${MACOSX_DEPLOYMENT_TARGET:=12.0}"
export SDKROOT MACOSX_DEPLOYMENT_TARGET CGO_ENABLED=1 GOOS=darwin GOARCH=arm64

cd "$root"
go build -trimpath \
  -ldflags "-linkmode=external -extldflags=-Wl,-dead_strip_dylibs -X github.com/metaspartan/mactop/v2/internal/psxtelemetry.Version=$version" \
  -o "$output" ./cmd/mactop-psx-telemetry
