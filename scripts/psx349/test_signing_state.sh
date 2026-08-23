#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
policy=$root/scripts/psx349/signing_state.sh
tmp=$(mktemp -d "${TMPDIR:-/tmp}/psx349-signing-tests.XXXXXX")
trap 'rm -R "$tmp"' EXIT HUP INT TERM
mkdir -p "$tmp/bin"

commit=0123456789abcdef0123456789abcdef01234567
tree=89abcdef0123456789abcdef0123456789abcdef
version=psx349-r1.2+0123456789ab
fixture_binary=$tmp/candidate
printf 'static fixture; never executable\n' >"$fixture_binary"

cat >"$tmp/bin/otool" <<'EOF'
#!/bin/sh
set -eu
case "${PSX349_FIXTURE:?}" in
  malformed)
    echo "otool: malformed load command" >&2
    exit 1
    ;;
esac
case "$1" in
  -hv)
    cat <<'OUT'
Mach header
      magic  cputype cpusubtype  caps    filetype ncmds sizeofcmds      flags
MH_MAGIC_64    ARM64          E USR00     EXECUTE    20       1712   NOUNDEFS DYLDLINK TWOLEVEL PIE
OUT
    ;;
  -l)
    case "$PSX349_FIXTURE" in
      missing_lc) count=0 ;;
      duplicate_lc) count=2 ;;
      *) count=1 ;;
    esac
    i=0
    while [ "$i" -lt "$count" ]; do
      echo "      cmd LC_CODE_SIGNATURE"
      i=$((i + 1))
    done
    ;;
  *) exit 2 ;;
esac
EOF

cat >"$tmp/bin/codesign" <<'EOF'
#!/bin/sh
set -eu
fixture=${PSX349_FIXTURE:?}
case " $* " in
  *" --verify "*)
    if [ "$fixture" = modified_after_signing ]; then
      echo "candidate: code or signature modified" >&2
      exit 1
    fi
    echo "candidate: valid on disk" >&2
    echo "candidate: satisfies its Designated Requirement" >&2
    ;;
  *" --entitlements "*)
    echo "Executable=candidate" >&2
    if [ "$fixture" = entitlement_bearing ]; then
      printf '[Dict]\n\t[Key] com.apple.security.get-task-allow\n\t[Bool] true\n'
    fi
    ;;
  *" --extract-certificates="*)
    echo "Executable=candidate" >&2
    ;;
  *" -dvvv "*)
    if [ "$fixture" = unsigned ]; then
      echo "candidate: code object is not signed at all" >&2
      exit 1
    fi
    cat <<'OUT'
Executable=candidate
Identifier=a.out
Format=Mach-O thin (arm64)
CodeDirectory v=20400 size=256 flags=0x20002(adhoc,linker-signed) hashes=4+0 location=embedded
Hash type=sha256 size=32
CandidateCDHash sha256=0123456789abcdef0123456789abcdef01234567
CandidateCDHashFull sha256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
Hash choices=sha256
CMSDigest=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
CMSDigestType=2
CDHash=0123456789abcdef0123456789abcdef01234567
Signature=adhoc
Info.plist=not bound
TeamIdentifier=not set
Sealed Resources=none
Internal requirements=none
OUT
    if [ "$fixture" = identity_signed ]; then
      echo "Authority=PSX349 Adversarial Test Identity"
    fi
    ;;
  *) exit 2 ;;
esac
EOF

cat >"$tmp/bin/strings" <<EOF
#!/bin/sh
set -eu
printf '%s\n' '$version' '$commit'
if [ "\${PSX349_FIXTURE:?}" != mismatched_provenance ]; then
  printf '%s\n' '$tree'
fi
if [ "\$PSX349_FIXTURE" = provisioning_profile ]; then
  echo embedded.mobileprovision
fi
EOF
chmod 0755 "$tmp/bin/otool" "$tmp/bin/codesign" "$tmp/bin/strings"

run_case() {
  fixture=$1
  expectation=$2
  expected_text=$3
  log=$tmp/$fixture.log
  set +e
  PATH="$tmp/bin:$PATH" PSX349_FIXTURE="$fixture" \
    "$policy" "$fixture_binary" "$version" "$commit" "$tree" >"$log" 2>&1
  actual=$?
  set -e
  if [ "$expectation" = pass ]; then
    [ "$actual" -eq 0 ] || { cat "$log" >&2; exit 1; }
  else
    [ "$actual" -ne 0 ] || { cat "$log" >&2; echo "FAIL: $fixture unexpectedly passed" >&2; exit 1; }
  fi
  grep -F -- "$expected_text" "$log" >/dev/null || { cat "$log" >&2; exit 1; }
  printf 'PASS fixture=%s expected=%s exit=%s matched=%s\n' "$fixture" "$expectation" "$actual" "$expected_text"
}

run_case valid pass RESULT=PASS
run_case unsigned reject 'malformed or unreadable code signature'
run_case modified_after_signing reject 'codesign strict verification failed'
run_case identity_signed reject 'signing identity/certificate authority is present'
run_case malformed reject 'malformed or unreadable Mach-O header'
run_case duplicate_lc reject 'expected exactly one LC_CODE_SIGNATURE, found 2'
run_case missing_lc reject 'expected exactly one LC_CODE_SIGNATURE, found 0'
run_case entitlement_bearing reject 'entitlements are present'
run_case provisioning_profile reject 'provisioning profile marker is present'
run_case mismatched_provenance reject 'missing exact embedded provenance binding'

echo 'PASS: signing-state policy rejects every adversarial fixture fail closed'
