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

set +e
display=$(codesign -dvv "$binary" 2>&1)
status=$?
set -e
if [ "$status" -eq 0 ]; then
  printf '%s\n' "$display" >&2
  echo "FAIL: candidate is signed; ad-hoc signing is forbidden" >&2
  exit 1
fi
if ! printf '%s\n' "$display" | grep -q 'code object is not signed at all'; then
  printf '%s\n' "$display" >&2
  echo "FAIL: unexpected codesign state" >&2
  exit 1
fi
if otool -l "$binary" | grep -q 'LC_CODE_SIGNATURE'; then
  echo "FAIL: LC_CODE_SIGNATURE is present" >&2
  exit 1
fi

cat <<EOF
RESULT=PASS
MACH_O_SIGNING_STATE=UNSIGNED
AD_HOC_SIGNATURE=ABSENT
LC_CODE_SIGNATURE=ABSENT
CODESIGN_DISPLAY_EXIT=$status
POLICY=NO_AD_HOC
ARTIFACT_CLASS=UNSIGNED_STATIC_REVIEW_ARTIFACT
EXECUTION_AUTHORIZED=NO
RELEASE_SEALED=NO
NEXT_ACTION=HUMAN_OWNER_SSH_SIGNED_ANNOTATED_GIT_TAG_THEN_FRESH_R2
EOF
