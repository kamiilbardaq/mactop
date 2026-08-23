#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu

if [ "$#" -ne 3 ]; then
  echo "usage: $0 SOURCE_COMMIT OUTPUT_DIR PR_URL" >&2
  exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
commit=$1
output=$2
pr_url=$3
rollback_ancestor=1bee20a79e4bec587a38a220afe551d22ddee6c8
correction_base=688d9f193d2f100a58fa110090e903ed6855508d
go_bin=${PSX349_GO:-$(command -v go || true)}
python_bin=${PSX349_PYTHON:-$(command -v python3 || true)}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[ -n "$go_bin" ] && [ -x "$go_bin" ] || fail "PSX349_GO/go executable not found"
[ -n "$python_bin" ] && [ -x "$python_bin" ] || fail "PSX349_PYTHON/python3 executable not found"
[ "$("$python_bin" --version 2>&1)" = "Python 3.10.20" ] || fail "unapproved Python packager version"
go_dir=$(CDPATH= cd -- "$(dirname -- "$go_bin")" && pwd -P)
python_dir=$(CDPATH= cd -- "$(dirname -- "$python_bin")" && pwd -P)
PATH="$go_dir:$python_dir:/usr/bin:/bin:/usr/sbin:/sbin"
export PATH
export TZ=UTC LC_ALL=C LANG=C PYTHONHASHSEED=0
umask 022
case "$commit" in *[!0-9a-f]*|'') fail "SOURCE_COMMIT must be lowercase hexadecimal" ;; esac
[ "${#commit}" -eq 40 ] || fail "SOURCE_COMMIT must be 40 characters"
case "$pr_url" in https://github.com/kamiilbardaq/mactop/pull/*) : ;; *) fail "unexpected PR URL" ;; esac

cd "$root"
[ "$(git rev-parse HEAD)" = "$commit" ] || fail "current HEAD is not SOURCE_COMMIT"
[ "$(git rev-parse "$commit^")" = "$correction_base" ] || fail "candidate parent is not the frozen correction BASE_SHA"
[ "$(git merge-base "$rollback_ancestor" "$commit")" = "$rollback_ancestor" ] || fail "candidate is not descended from rollback ancestor"
[ -z "$(git status --porcelain --untracked-files=no)" ] || fail "tracked checkout is dirty"
if [ -e "$output" ] && [ -n "$(find "$output" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
  fail "OUTPUT_DIR must not exist or must be empty"
fi
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd -P)
work=$output/.work
logs=$work/logs
mkdir -p "$work" "$logs"

tree=$(git show -s --format=%T "$commit")
epoch=$(git show -s --format=%ct "$commit")
version="psx349-r1.2+$(printf '%s' "$commit" | cut -c1-12)"

run_logged() {
  label=$1
  directory=$2
  shift 2
  log=$logs/$label.log
  {
    printf 'COMMAND='
    printf '%s ' "$@"
    printf '\nWORKDIR=%s\n' "$directory"
  } >"$log"
  set +e
  (cd "$directory" && "$@") >>"$log" 2>&1
  result=$?
  set -e
  printf 'EXIT=%s\n' "$result" >>"$log"
  if [ "$result" -ne 0 ]; then
    cat "$log" >&2
    return "$result"
  fi
}

# Two standalone clean clones eliminate outer-worktree VCS leakage.
git clone --quiet --no-hardlinks --no-tags "$root" "$work/checkout-a"
git clone --quiet --no-hardlinks --no-tags "$root" "$work/checkout-b"
for checkout in "$work/checkout-a" "$work/checkout-b"; do
  git -C "$checkout" checkout --quiet --detach "$commit"
  [ "$(git -C "$checkout" rev-parse HEAD)" = "$commit" ] || fail "clone commit mismatch"
  [ "$(git -C "$checkout" show -s --format=%T HEAD)" = "$tree" ] || fail "clone tree mismatch"
  [ -z "$(git -C "$checkout" status --porcelain)" ] || fail "clone is not clean"
done

readonly_home=$work/readonly-home
mkdir -p "$readonly_home"
chmod 0555 "$readonly_home"
find "$readonly_home" -mindepth 1 -print | LC_ALL=C sort >"$work/home.before"
mkdir -p "$work/test-cache" "$work/test-tmp" "$work/test-modcache"
common_test_env="HOME=$readonly_home XDG_CONFIG_HOME=$readonly_home/xdg-config XDG_STATE_HOME=$readonly_home/xdg-state GOCACHE=$work/test-cache GOTMPDIR=$work/test-tmp GOMODCACHE=$work/test-modcache GOTOOLCHAIN=local GOPROXY=off GOSUMDB=off GOENV=off"

# Pure/mock checks; none invokes the provider executable.
# shellcheck disable=SC2086
run_logged unit_mock_tests "$work/checkout-a" env $common_test_env "$go_bin" test -count=1 ./internal/psxtelemetry ./cmd/mactop-psx-telemetry
# shellcheck disable=SC2086
run_logged race_tests "$work/checkout-a" env $common_test_env "$go_bin" test -race -count=1 ./internal/psxtelemetry
# shellcheck disable=SC2086
run_logged vet "$work/checkout-a" env $common_test_env "$go_bin" vet ./internal/psxtelemetry ./cmd/mactop-psx-telemetry
run_logged adversarial_inventory_tests "$work/checkout-a" "$python_bin" -m unittest scripts/psx349/test_generate_api_inventory.py
run_logged adversarial_signing_tests "$work/checkout-a" scripts/psx349/test_signing_state.sh
run_logged adversarial_archive_contract_tests "$work/checkout-a" "$python_bin" -m unittest scripts/psx349/test_reconcile_release_contract.py
run_logged adversarial_evidence_determinism_tests "$work/checkout-a" "$python_bin" -m unittest scripts/psx349/test_evidence_determinism.py
run_logged python_syntax "$work/checkout-a" "$python_bin" -m py_compile \
  scripts/psx349/assemble_evidence.py \
  scripts/psx349/create_reproducible_archive.py \
  scripts/psx349/normalize_evidence.py \
  scripts/psx349/reconcile_release_contract.py \
  scripts/psx349/test_evidence_determinism.py \
  scripts/psx349/test_reconcile_release_contract.py
run_logged shell_syntax "$work/checkout-a" sh -n \
  scripts/psx349/build_reproducible.sh \
  scripts/psx349/build_static_review.sh \
  scripts/psx349/signing_state.sh \
  scripts/psx349/test_signing_state.sh \
  scripts/psx349/verify_reproducible_release.sh
run_logged static_scan "$work/checkout-a" scripts/psx349/static_scan.sh
run_logged dependency_scan "$work/checkout-a" env PSX349_GO="$go_bin" scripts/psx349/dependency_scan.sh
run_logged diff_check_rollback "$work/checkout-a" git diff --check "$rollback_ancestor..$commit"
run_logged diff_check_correction "$work/checkout-a" git diff --check "$correction_base..$commit"

changed_log=$logs/changed_path_audit.log
(
  echo "COMMAND=git diff --name-only $rollback_ancestor..$commit with prior-candidates-plus-PSX-391 allowlist"
  echo "WORKDIR=<CLEAN_CHECKOUT_A>"
  result=0
  git -C "$work/checkout-a" diff --name-only "$rollback_ancestor..$commit" | while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
      scripts/psx349/build_reproducible.sh|scripts/psx349/build_static_review.sh|scripts/psx349/signing_state.sh|scripts/psx349/verify_reproducible_release.sh|scripts/psx349/test_signing_state.sh|scripts/psx349/assemble_evidence.py|scripts/psx349/create_reproducible_archive.py|scripts/psx349/filesystem_write_surface.sh|scripts/psx349/normalize_evidence.py|scripts/psx349/reconcile_release_contract.py|scripts/psx349/test_evidence_determinism.py|scripts/psx349/test_reconcile_release_contract.py|docs/psx349/*|.goreleaser-psx349.yaml)
        echo "ALLOWED $path"
        ;;
      *)
        echo "FORBIDDEN $path"
        exit 91
        ;;
    esac
  done || result=$?
  if ! git -C "$work/checkout-a" diff --quiet "$rollback_ancestor..$commit" -- cmd internal go.mod go.sum; then
    echo "FAIL: read-only source/dependency path changed"
    result=92
  fi
  echo "EXIT=$result"
  exit "$result"
) >"$changed_log" 2>&1 || {
  cat "$changed_log" >&2
  exit 1
}

correction_changed_log=$logs/correction_changed_path_audit.log
(
  echo "COMMAND=git diff --name-only $correction_base..$commit with PSX-391 correction allowlist"
  echo "WORKDIR=<CLEAN_CHECKOUT_A>"
  result=0
  git -C "$work/checkout-a" diff --name-only "$correction_base..$commit" | while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
      docs/psx349/*|scripts/psx349/*)
        echo "ALLOWED $path"
        ;;
      *)
        echo "FORBIDDEN $path"
        exit 93
        ;;
    esac
  done || result=$?
  if ! git -C "$work/checkout-a" diff --quiet "$correction_base..$commit" -- cmd internal go.mod go.sum .goreleaser-psx349.yaml; then
    echo "FAIL: correction changed a read-only path"
    result=94
  fi
  echo "EXIT=$result"
  exit "$result"
) >"$correction_changed_log" 2>&1 || {
  cat "$correction_changed_log" >&2
  exit 1
}

find "$readonly_home" -mindepth 1 -print | LC_ALL=C sort >"$work/home.after"
cmp "$work/home.before" "$work/home.after" || fail "pure/mock tests wrote under read-only HOME/XDG"

mkdir -p "$work/cache-a" "$work/tmp-a" "$work/mod-a" "$work/cache-b" "$work/tmp-b" "$work/mod-b"
run_logged build_a "$work/checkout-a" env \
  PSX349_GO="$go_bin" GOCACHE="$work/cache-a" GOTMPDIR="$work/tmp-a" GOMODCACHE="$work/mod-a" \
  scripts/psx349/build_reproducible.sh "$work/mactop-a" "$version" "$commit" "$tree" "$epoch"
run_logged build_b "$work/checkout-b" env \
  PSX349_GO="$go_bin" GOCACHE="$work/cache-b" GOTMPDIR="$work/tmp-b" GOMODCACHE="$work/mod-b" \
  scripts/psx349/build_reproducible.sh "$work/mactop-b" "$version" "$commit" "$tree" "$epoch"

run_logged signing_state_a "$work/checkout-a" scripts/psx349/signing_state.sh "$work/mactop-a" "$version" "$commit" "$tree"
run_logged signing_state_b "$work/checkout-b" scripts/psx349/signing_state.sh "$work/mactop-b" "$version" "$commit" "$tree"

# Compare normalized CodeDirectory/signature metadata as well as Mach-O bytes.
codesign -dvvv "$work/mactop-a" 2>&1 | sed '/^Executable=/d' >"$work/codesign-a.txt"
codesign -dvvv "$work/mactop-b" 2>&1 | sed '/^Executable=/d' >"$work/codesign-b.txt"
cmp "$work/codesign-a.txt" "$work/codesign-b.txt" || fail "CodeDirectory/signature metadata differs"
signature_metadata_sha256=$(shasum -a 256 "$work/codesign-a.txt" | awk '{print $1}')
candidate_cdhash_full=$(sed -n 's/^CandidateCDHashFull sha256=//p' "$work/codesign-a.txt")
[ "$(printf '%s\n' "$candidate_cdhash_full" | grep -Ec '^[0-9a-f]{64}$' || true)" -eq 1 ] || fail "missing or ambiguous full CodeDirectory hash"

run_logged archive_a "$work/checkout-a" env TZ=UTC LC_ALL=C \
  "$python_bin" scripts/psx349/create_reproducible_archive.py "$work/mactop-a" "$work/archive-a.tar.gz" "$epoch" --source-root "$work/checkout-a"
run_logged archive_b "$work/checkout-b" env TZ=UTC LC_ALL=C \
  "$python_bin" scripts/psx349/create_reproducible_archive.py "$work/mactop-b" "$work/archive-b.tar.gz" "$epoch" --source-root "$work/checkout-b"

repro_log=$logs/reproducibility.log
{
  echo "COMMAND=cmp clean-checkout-a clean-checkout-b binary, CodeDirectory metadata, and archive"
  cmp "$work/mactop-a" "$work/mactop-b"
  echo "BINARY_BYTE_IDENTICAL=YES"
  shasum -a 256 "$work/mactop-a" "$work/mactop-b"
  cmp "$work/codesign-a.txt" "$work/codesign-b.txt"
  echo "CODEDIRECTORY_METADATA_BYTE_IDENTICAL=YES"
  echo "SIGNATURE_METADATA_SHA256=$signature_metadata_sha256"
  echo "CANDIDATE_CDHASH_FULL_SHA256=$candidate_cdhash_full"
  cmp "$work/archive-a.tar.gz" "$work/archive-b.tar.gz"
  echo "ARCHIVE_BYTE_IDENTICAL=YES"
  shasum -a 256 "$work/archive-a.tar.gz" "$work/archive-b.tar.gz"
  echo "EXIT=0"
} >"$repro_log" 2>&1

# The legacy surface scanner embeds the rejected unsigned policy. Run it only
# on disposable unsigned analysis copies; signed candidate bytes remain intact
# and are independently bound before and after every static inspection.
candidate_a_before=$(shasum -a 256 "$work/mactop-a" | awk '{print $1}')
candidate_b_before=$(shasum -a 256 "$work/mactop-b" | awk '{print $1}')
cp "$work/mactop-a" "$work/mactop-a-static-analysis"
cp "$work/mactop-b" "$work/mactop-b-static-analysis"
codesign --remove-signature "$work/mactop-a-static-analysis"
codesign --remove-signature "$work/mactop-b-static-analysis"
run_logged binary_scan_a "$work/checkout-a" env PATH="$PATH" scripts/psx349/binary_scan.sh "$work/mactop-a-static-analysis"
run_logged binary_scan_b "$work/checkout-b" env PATH="$PATH" scripts/psx349/binary_scan.sh "$work/mactop-b-static-analysis"
run_logged api_inventory_a "$work/checkout-a" env PATH="$PATH" \
  "$python_bin" scripts/psx349/generate_api_inventory.py "$work/mactop-a" "$work/api-a.csv" "$work/api-a.json" --source-root "$work/checkout-a"
run_logged api_inventory_b "$work/checkout-b" env PATH="$PATH" \
  "$python_bin" scripts/psx349/generate_api_inventory.py "$work/mactop-b" "$work/api-b.csv" "$work/api-b.json" --source-root "$work/checkout-b"
cmp "$work/api-a.csv" "$work/api-b.csv" || fail "API CSV differs between clean checkouts"
cmp "$work/api-a.json" "$work/api-b.json" || fail "API surfaces differ between clean checkouts"
run_logged filesystem_surface "$work/checkout-a" env PATH="$PATH" PSX349_SCAN_TMPDIR="$work" \
  scripts/psx349/filesystem_write_surface.sh "$work/mactop-a"
run_logged binary_build_info "$work/checkout-a" "$go_bin" version -m "$work/mactop-a"
[ "$(shasum -a 256 "$work/mactop-a" | awk '{print $1}')" = "$candidate_a_before" ] || fail "candidate A mutated after signing"
[ "$(shasum -a 256 "$work/mactop-b" | awk '{print $1}')" = "$candidate_b_before" ] || fail "candidate B mutated after signing"

(cd "$work/checkout-a" && CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 GOTOOLCHAIN=local GOPROXY=off GOSUMDB=off GOENV=off \
  "$go_bin" list -deps ./cmd/mactop-psx-telemetry) >"$work/go-deps-a.txt"
(cd "$work/checkout-b" && CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 GOTOOLCHAIN=local GOPROXY=off GOSUMDB=off GOENV=off \
  "$go_bin" list -deps ./cmd/mactop-psx-telemetry) >"$work/go-deps-b.txt"
cmp "$work/go-deps-a.txt" "$work/go-deps-b.txt" || fail "dependency closure differs between clean checkouts"

cat \
  "$logs/unit_mock_tests.log" "$logs/race_tests.log" "$logs/vet.log" \
  "$logs/adversarial_inventory_tests.log" "$logs/adversarial_signing_tests.log" \
  "$logs/adversarial_archive_contract_tests.log" "$logs/adversarial_evidence_determinism_tests.log" \
  "$logs/python_syntax.log" \
  "$logs/shell_syntax.log" "$logs/diff_check_rollback.log" "$logs/diff_check_correction.log" \
  "$logs/changed_path_audit.log" "$logs/correction_changed_path_audit.log" \
  "$logs/reproducibility.log" >"$work/unit-report.raw"
cat \
  "$logs/static_scan.log" "$logs/dependency_scan.log" \
  "$logs/binary_scan_a.log" "$logs/binary_scan_b.log" \
  "$logs/api_inventory_a.log" "$logs/api_inventory_b.log" \
  "$logs/filesystem_surface.log" "$logs/signing_state_a.log" \
  "$logs/signing_state_b.log" "$logs/binary_build_info.log" >"$work/dependency-symbol.raw"

sanitize() {
  input=$1
  destination=$2
  "$python_bin" "$root/scripts/psx349/normalize_evidence.py" \
    --input "$input" --output "$destination" \
    --work-root "$work" --source-root "$root" \
    --path-alias "$go_bin" '<GO_1_25_4>' \
    --path-alias "$python_bin" '<PYTHON_3_10_20>'
}

# Seed both evidence roots with exactly the same sanitized validation records.
for evidence in "$work/evidence-a" "$work/evidence-b"; do
  mkdir -p "$evidence"
  cp "$work/api-a.csv" "$evidence/api_inventory.csv"
  cp "$work/api-a.json" "$evidence/api_inventory_surfaces.json"
  cp "$work/go-deps-a.txt" "$evidence/go_dependency_closure.txt"
  cp "$work/codesign-a.txt" "$evidence/codesign_metadata.txt"
  sanitize "$work/unit-report.raw" "$evidence/unit_mock_test_report.txt"
  sanitize "$work/dependency-symbol.raw" "$evidence/dependency_and_symbol_scan.txt"
  sanitize "$logs/filesystem_surface.log" "$evidence/filesystem_write_surface.txt"
  sanitize "$logs/signing_state_a.log" "$evidence/signing_state.txt"
  sanitize "$logs/build_a.log" "$evidence/clean_checkout_build_a.txt"
  sanitize "$logs/build_b.log" "$evidence/clean_checkout_build_b.txt"
  sanitize "$logs/reproducibility.log" "$evidence/reproducibility_report.txt"
done

run_logged assemble_evidence_a "$work/checkout-a" env TZ=UTC LC_ALL=C \
  "$python_bin" scripts/psx349/assemble_evidence.py \
  --source-root "$work/checkout-a" --evidence-dir "$work/evidence-a" \
  --bundle "$work/PSX-391_R1_2_EVIDENCE-a.tar.gz" --binary "$work/mactop-a" \
  --archive "$work/archive-a.tar.gz" --go-deps "$work/go-deps-a.txt" \
  --signing-state "$work/evidence-a/signing_state.txt" \
  --codesign-metadata "$work/evidence-a/codesign_metadata.txt" \
  --commit "$commit" --tree "$tree" --version "$version" --epoch "$epoch" --pr-url "$pr_url"
run_logged assemble_evidence_b "$work/checkout-b" env TZ=UTC LC_ALL=C \
  "$python_bin" scripts/psx349/assemble_evidence.py \
  --source-root "$work/checkout-b" --evidence-dir "$work/evidence-b" \
  --bundle "$work/PSX-391_R1_2_EVIDENCE-b.tar.gz" --binary "$work/mactop-b" \
  --archive "$work/archive-b.tar.gz" --go-deps "$work/go-deps-b.txt" \
  --signing-state "$work/evidence-b/signing_state.txt" \
  --codesign-metadata "$work/evidence-b/codesign_metadata.txt" \
  --commit "$commit" --tree "$tree" --version "$version" --epoch "$epoch" --pr-url "$pr_url"

run_logged reconcile_evidence_a "$work/checkout-a" \
  "$python_bin" scripts/psx349/reconcile_release_contract.py \
  --source-document "$work/checkout-a/docs/psx349/LICENSE_SUPPLY_CHAIN_REVIEW.md" \
  --archive "$work/archive-a.tar.gz" \
  --signing-state "$work/evidence-a/signing_state.txt" \
  --evidence-dir "$work/evidence-a" \
  --evidence-bundle "$work/PSX-391_R1_2_EVIDENCE-a.tar.gz" \
  --commit "$commit" --tree "$tree" --version "$version"
run_logged reconcile_evidence_b "$work/checkout-b" \
  "$python_bin" scripts/psx349/reconcile_release_contract.py \
  --source-document "$work/checkout-b/docs/psx349/LICENSE_SUPPLY_CHAIN_REVIEW.md" \
  --archive "$work/archive-b.tar.gz" \
  --signing-state "$work/evidence-b/signing_state.txt" \
  --evidence-dir "$work/evidence-b" \
  --evidence-bundle "$work/PSX-391_R1_2_EVIDENCE-b.tar.gz" \
  --commit "$commit" --tree "$tree" --version "$version"

evidence_repro_log=$logs/evidence_reproducibility.log
{
  echo "COMMAND=cmp clean-root A/B review document, SPDX SBOM, attestation, manifest, signature metadata, and evidence bundle"
  for path in \
    license_supply_chain_review.md codesign_metadata.txt sbom.spdx.json build_attestation.intoto.json \
    source_and_build_manifest.json evidence_manifest.json evidence_manifest.sha256; do
    cmp "$work/evidence-a/$path" "$work/evidence-b/$path"
    printf '%s_BYTE_IDENTICAL=YES\n' "$(printf '%s' "$path" | tr '[:lower:].' '[:upper:]_')"
    shasum -a 256 "$work/evidence-a/$path" "$work/evidence-b/$path"
  done
  cmp "$work/PSX-391_R1_2_EVIDENCE-a.tar.gz" "$work/PSX-391_R1_2_EVIDENCE-b.tar.gz"
  echo "EVIDENCE_BUNDLE_BYTE_IDENTICAL=YES"
  shasum -a 256 "$work/PSX-391_R1_2_EVIDENCE-a.tar.gz" "$work/PSX-391_R1_2_EVIDENCE-b.tar.gz"
  echo "EXIT=0"
} >"$evidence_repro_log" 2>&1

cp -R "$work/evidence-a" "$output/evidence"
cp "$work/PSX-391_R1_2_EVIDENCE-a.tar.gz" "$output/PSX-391_R1_2_EVIDENCE.tar.gz"
sanitize "$logs/assemble_evidence_a.log" "$output/assembly_result.txt"
sanitize "$logs/reconcile_evidence_a.log" "$output/archive_contract_reconciliation.txt"
sanitize "$evidence_repro_log" "$output/evidence_reproducibility.txt"
printf 'EVIDENCE_REPRODUCIBILITY_EXIT=0\n' >>"$output/assembly_result.txt"
printf 'EVIDENCE_REPRODUCIBILITY_REPORT_SHA256=%s\n' \
  "$(shasum -a 256 "$output/evidence_reproducibility.txt" | awk '{print $1}')" \
  >>"$output/assembly_result.txt"

printf 'SOURCE_COMMIT=%s\nSOURCE_TREE=%s\nVERSION=%s\nCORRECTION_BASE=%s\nROLLBACK_ANCESTOR=%s\n' \
  "$commit" "$tree" "$version" "$correction_base" "$rollback_ancestor"
cat "$output/assembly_result.txt"
cat "$output/archive_contract_reconciliation.txt"
shasum -a 256 "$output/PSX-391_R1_2_EVIDENCE.tar.gz"
echo "PASS: two-clean-root ad-hoc launch-sealed build and deterministic PSX-391 reconciled evidence package"

# Remove disposable clones, caches, unsigned analysis copies, and raw logs.
"$python_bin" - "$work" <<'PY'
import pathlib
import shutil
import sys
shutil.rmtree(pathlib.Path(sys.argv[1]))
PY
