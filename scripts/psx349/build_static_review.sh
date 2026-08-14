#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

# Compatibility entry point. The environment-dependent two-argument recipe is
# intentionally rejected; all callers must bind exact source and timestamp.
set -eu
if [ "$#" -ne 5 ]; then
  echo "FAIL: deprecated two-argument build removed" >&2
  echo "usage: $0 OUTPUT VERSION SOURCE_COMMIT SOURCE_TREE SOURCE_DATE_EPOCH" >&2
  exit 2
fi
exec "$(dirname -- "$0")/build_reproducible.sh" "$@"
