#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu
if [ "$#" -ne 4 ]; then
  echo "usage: $0 BINARY VERSION SOURCE_COMMIT SOURCE_TREE" >&2
  exit 2
fi

binary=$1
version=$2
source_commit=$3
source_tree=$4
codesign_bin=${PSX349_CODESIGN:-codesign}
otool_bin=${PSX349_OTOOL:-otool}
strings_bin=${PSX349_STRINGS:-strings}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[ -f "$binary" ] || fail "binary not found"
case "$source_commit" in *[!0-9a-f]*|'') fail "SOURCE_COMMIT must be lowercase hexadecimal" ;; esac
case "$source_tree" in *[!0-9a-f]*|'') fail "SOURCE_TREE must be lowercase hexadecimal" ;; esac
[ "${#source_commit}" -eq 40 ] || fail "SOURCE_COMMIT must be 40 hex characters"
[ "${#source_tree}" -eq 40 ] || fail "SOURCE_TREE must be 40 hex characters"
expected_version="psx349-r1.2+$(printf '%s' "$source_commit" | cut -c1-12)"
[ "$version" = "$expected_version" ] || fail "VERSION must be $expected_version"

header=$($otool_bin -hv "$binary" 2>&1) || {
  printf '%s\n' "$header" >&2
  fail "malformed or unreadable Mach-O header"
}
printf '%s\n' "$header" | grep -Eq 'ARM64.*EXECUTE' || fail "candidate is not a thin arm64 executable"

load_commands=$($otool_bin -l "$binary" 2>&1) || {
  printf '%s\n' "$load_commands" >&2
  fail "malformed Mach-O load commands"
}
lc_count=$(printf '%s\n' "$load_commands" | awk '$1 == "cmd" && $2 == "LC_CODE_SIGNATURE" {count++} END {print count+0}')
[ "$lc_count" -eq 1 ] || fail "expected exactly one LC_CODE_SIGNATURE, found $lc_count"

set +e
display=$($codesign_bin -dvvv "$binary" 2>&1)
display_status=$?
set -e
[ "$display_status" -eq 0 ] || {
  printf '%s\n' "$display" >&2
  fail "malformed or unreadable code signature"
}
[ "$(printf '%s\n' "$display" | grep -Fxc 'Signature=adhoc' || true)" -eq 1 ] || fail "signature is not exactly one ad-hoc signature"
[ "$(printf '%s\n' "$display" | grep -Fxc 'Identifier=a.out' || true)" -eq 1 ] || fail "unexpected ad-hoc identifier"
[ "$(printf '%s\n' "$display" | grep -Fxc 'Format=Mach-O thin (arm64)' || true)" -eq 1 ] || fail "codesign format is not thin arm64"
[ "$(printf '%s\n' "$display" | grep -Fxc 'TeamIdentifier=not set' || true)" -eq 1 ] || fail "team identifier is present or ambiguous"
if printf '%s\n' "$display" | grep -q '^Authority='; then
  fail "signing identity/certificate authority is present"
fi

set +e
verify=$($codesign_bin --verify --strict --verbose=2 "$binary" 2>&1)
verify_status=$?
set -e
[ "$verify_status" -eq 0 ] || {
  printf '%s\n' "$verify" >&2
  fail "codesign strict verification failed"
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/psx349-signing-state.XXXXXX")
trap 'rm -R "$tmp"' EXIT HUP INT TERM
set +e
$codesign_bin -d --entitlements - "$binary" >"$tmp/entitlements" 2>"$tmp/entitlements.err"
entitlements_status=$?
set -e
[ "$entitlements_status" -eq 0 ] || {
  cat "$tmp/entitlements.err" >&2
  fail "unable to inspect entitlements"
}
[ ! -s "$tmp/entitlements" ] || {
  cat "$tmp/entitlements" >&2
  fail "entitlements are present"
}

set +e
$codesign_bin -d --extract-certificates="$tmp/certificate" "$binary" >"$tmp/certificates.out" 2>"$tmp/certificates.err"
certificates_status=$?
set -e
[ "$certificates_status" -eq 0 ] || {
  cat "$tmp/certificates.err" >&2
  fail "unable to inspect certificate chain"
}
if find "$tmp" -maxdepth 1 -type f -name 'certificate[0-9]*' -print -quit | grep -q .; then
  fail "signing identity/certificate chain is present"
fi

all_strings=$($strings_bin -a "$binary") || fail "unable to inspect binary strings"
if printf '%s\n' "$all_strings" | grep -Eiq 'embedded[._ -]?mobileprovision|ProvisionedDevices|ProvisionsAllDevices'; then
  fail "provisioning profile marker is present"
fi
for binding in "$version" "$source_commit" "$source_tree"; do
  if ! printf '%s\n' "$all_strings" | grep -Fx -- "$binding" >/dev/null; then
    fail "binary is missing exact embedded provenance binding: $binding"
  fi
done

cdhash=$(printf '%s\n' "$display" | sed -n 's/^CDHash=//p')
candidate_cdhash_full=$(printf '%s\n' "$display" | sed -n 's/^CandidateCDHashFull sha256=//p')
[ "$(printf '%s\n' "$cdhash" | grep -Ec '^[0-9a-f]{40}$' || true)" -eq 1 ] || fail "missing or ambiguous CDHash"
[ "$(printf '%s\n' "$candidate_cdhash_full" | grep -Ec '^[0-9a-f]{64}$' || true)" -eq 1 ] || fail "missing or ambiguous full CodeDirectory hash"
binary_sha256=$(shasum -a 256 "$binary" | awk '{print $1}')

cat <<EOF
RESULT=PASS
MACH_O_SIGNING_STATE=AD_HOC_VALID
SIGNATURE_CLASSIFICATION=AD_HOC_PLATFORM_LAUNCH_SEAL
LOCAL_EXECUTION_LAUNCH_SEAL=REQUIRED_AND_VALID
LC_CODE_SIGNATURE_COUNT=$lc_count
CODESIGN_DISPLAY_EXIT=$display_status
CODESIGN_VERIFY_STRICT_VERBOSE_2_EXIT=$verify_status
SIGNING_IDENTITY=ABSENT
CERTIFICATE_CHAIN=ABSENT
PROVISIONING_PROFILE=ABSENT
ENTITLEMENTS=ABSENT
CDHASH=$cdhash
CANDIDATE_CDHASH_FULL_SHA256=$candidate_cdhash_full
BINARY_SHA256=$binary_sha256
VERSION_BINDING=VERIFIED
SOURCE_COMMIT_BINDING=VERIFIED
SOURCE_TREE_BINDING=VERIFIED
POLICY=AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED
ARTIFACT_CLASS=AD_HOC_LAUNCH_SEALED_REVIEW_ARTIFACT
PROVIDER_EXECUTION_AUTHORIZED=NO
RELEASE_SEALED=NO
NEXT_ACTION=FRESH_INDEPENDENT_PR_CONTRACT_REVIEW_THEN_HUMAN_OWNER_SEAL_AND_FRESH_R2
EOF
