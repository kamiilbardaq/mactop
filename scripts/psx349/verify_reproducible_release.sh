#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu

if [ "$#" -ne 3 ]; then
  echo "usage: $0 SOURCE_COMMIT OUTPUT_DIR PR_URL" >&2
  exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
commit=$1
output=$2
pr_url=$3
parent=c9e1f945013be6ba5706d4c62fe6a81e5d33ddcf
go_bin=${PSX349_GO:-$(command -v go || true)}
python_bin=${PSX349_PYTHON:-$(command -v python3 || true)}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

[ -n "$go_bin" ] && [ -x "$go_bin" ] || fail "PSX349_GO/go executable not found"
[ -n "$python_bin" ] && [ -x "$python_bin" ] || fail "PSX349_PYTHON/python3 executable not found"
[ "$("$python_bin" --version 2>&1)" = "Python 3.10.20" ] || fail "unapproved Python packager version"
case "$commit" in *[!0-9a-f]*|'') fail "SOURCE_COMMIT must be lowercase hexadecimal" ;; esac
[ "${#commit}" -eq 40 ] || fail "SOURCE_COMMIT must be 40 characters"
case "$pr_url" in https://github.com/kamiilbardaq/mactop/pull/*) : ;; *) fail "unexpected PR URL" ;; esac

cd "$root"
[ "$(git rev-parse HEAD)" = "$commit" ] || fail "current HEAD is not SOURCE_COMMIT"
[ -z "$(git status --porcelain --untracked-files=no)" ] || fail "tracked checkout is dirty"
if [ -e "$output" ] && [ -n "$(find "$output" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
  fail "OUTPUT_DIR must not exist or must be empty"
fi
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
work=$output/.work
logs=$work/logs
evidence=$output/evidence
mkdir -p "$work" "$logs" "$evidence"

export PATH="$(dirname -- "$go_bin"):$PATH"
tree=$(git show -s --format=%T "$commit")
epoch=$(git show -s --format=%ct "$commit")
version="psx355-r1.1+$(printf '%s' "$commit" | cut -c1-12)"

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
  status=$?
  set -e
  printf 'EXIT=%s\n' "$status" >>"$log"
  if [ "$status" -ne 0 ]; then
    cat "$log" >&2
    return "$status"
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

# shellcheck disable=SC2086
run_logged unit_mock_tests "$work/checkout-a" env $common_test_env "$go_bin" test -count=1 ./internal/psxtelemetry ./cmd/mactop-psx-telemetry
# shellcheck disable=SC2086
run_logged race_tests "$work/checkout-a" env $common_test_env "$go_bin" test -race -count=1 ./internal/psxtelemetry
# shellcheck disable=SC2086
run_logged vet "$work/checkout-a" env $common_test_env "$go_bin" vet ./internal/psxtelemetry ./cmd/mactop-psx-telemetry
run_logged adversarial_inventory_tests "$work/checkout-a" "$python_bin" -m unittest scripts/psx349/test_generate_api_inventory.py
run_logged static_scan "$work/checkout-a" scripts/psx349/static_scan.sh
run_logged dependency_scan "$work/checkout-a" env PSX349_GO="$go_bin" scripts/psx349/dependency_scan.sh
run_logged diff_check "$work/checkout-a" git diff --check "$parent..$commit"

changed_log=$logs/changed_path_audit.log
(
  echo "COMMAND=git diff --name-only $parent..$commit with PSX-355 allowlist"
  echo "WORKDIR=<CLEAN_CHECKOUT_A>"
  status=0
  git -C "$work/checkout-a" diff --name-only "$parent..$commit" | while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
      cmd/mactop-psx-telemetry/*|internal/psxtelemetry/*|docs/psx349/*|scripts/psx349/*|.goreleaser-psx349.yaml|go.mod|go.sum)
        echo "ALLOWED $path"
        ;;
      *)
        echo "FORBIDDEN $path"
        exit 91
        ;;
    esac
  done || status=$?
  if ! git -C "$work/checkout-a" diff --quiet "$parent..$commit" -- go.mod go.sum; then
    echo "FAIL: go.mod/go.sum changed without independent justification"
    status=92
  fi
  if git -C "$work/checkout-a" diff --name-only "$parent..$commit" -- internal/app | grep .; then
    echo "FAIL: internal/app changed"
    status=93
  fi
  echo "EXIT=$status"
  exit "$status"
) >"$changed_log" 2>&1 || {
  cat "$changed_log" >&2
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
run_logged archive_a "$work/checkout-a" env TZ=UTC LC_ALL=C \
  "$python_bin" scripts/psx349/create_reproducible_archive.py "$work/mactop-a" "$work/archive-a.tar.gz" "$epoch" --source-root "$work/checkout-a"
run_logged archive_b "$work/checkout-b" env TZ=UTC LC_ALL=C \
  "$python_bin" scripts/psx349/create_reproducible_archive.py "$work/mactop-b" "$work/archive-b.tar.gz" "$epoch" --source-root "$work/checkout-b"

repro_log=$logs/reproducibility.log
{
  echo "COMMAND=cmp clean-checkout-a clean-checkout-b binary and archive"
  cmp "$work/mactop-a" "$work/mactop-b"
  echo "BINARY_BYTE_IDENTICAL=YES"
  shasum -a 256 "$work/mactop-a" "$work/mactop-b"
  cmp "$work/archive-a.tar.gz" "$work/archive-b.tar.gz"
  echo "ARCHIVE_BYTE_IDENTICAL=YES"
  shasum -a 256 "$work/archive-a.tar.gz" "$work/archive-b.tar.gz"
  echo "EXIT=0"
} >"$repro_log" 2>&1

run_logged binary_scan_a "$work/checkout-a" env PATH="$PATH" scripts/psx349/binary_scan.sh "$work/mactop-a"
run_logged binary_scan_b "$work/checkout-b" env PATH="$PATH" scripts/psx349/binary_scan.sh "$work/mactop-b"
run_logged api_inventory_a "$work/checkout-a" env PATH="$PATH" \
  scripts/psx349/generate_api_inventory.py "$work/mactop-a" "$work/api-a.csv" "$work/api-a.json" --source-root "$work/checkout-a"
run_logged api_inventory_b "$work/checkout-b" env PATH="$PATH" \
  scripts/psx349/generate_api_inventory.py "$work/mactop-b" "$work/api-b.csv" "$work/api-b.json" --source-root "$work/checkout-b"
cmp "$work/api-a.csv" "$work/api-b.csv" || fail "API CSV differs between clean checkouts"
cmp "$work/api-a.json" "$work/api-b.json" || fail "API surfaces differ between clean checkouts"
run_logged filesystem_surface "$work/checkout-a" env PATH="$PATH" PSX349_SCAN_TMPDIR="$work" \
  scripts/psx349/filesystem_write_surface.sh "$work/mactop-a"
run_logged signing_state "$work/checkout-a" scripts/psx349/signing_state.sh "$work/mactop-a"
run_logged binary_build_info "$work/checkout-a" "$go_bin" version -m "$work/mactop-a"

(cd "$work/checkout-a" && CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 GOTOOLCHAIN=local GOPROXY=off GOSUMDB=off GOENV=off \
  "$go_bin" list -deps ./cmd/mactop-psx-telemetry) >"$work/go-deps.txt"

cp "$work/api-a.csv" "$evidence/api_inventory.csv"
cp "$work/api-a.json" "$evidence/api_inventory_surfaces.json"
cp "$work/go-deps.txt" "$evidence/go_dependency_closure.txt"

cat \
  "$logs/unit_mock_tests.log" "$logs/race_tests.log" "$logs/vet.log" \
  "$logs/adversarial_inventory_tests.log" "$logs/diff_check.log" \
  "$logs/changed_path_audit.log" "$logs/reproducibility.log" \
  >"$work/unit-report.raw"
cat \
  "$logs/static_scan.log" "$logs/dependency_scan.log" \
  "$logs/binary_scan_a.log" "$logs/binary_scan_b.log" \
  "$logs/api_inventory_a.log" "$logs/api_inventory_b.log" \
  "$logs/filesystem_surface.log" "$logs/signing_state.log" \
  "$logs/binary_build_info.log" >"$work/dependency-symbol.raw"

sanitize() {
  input=$1
  destination=$2
  sed \
    -e "s|$work|<WORK_ROOT>|g" \
    -e "s|$root|<SOURCE_ROOT>|g" \
    -e 's|/private/tmp/[^ )]*|<SYSTEM_TMP>|g' \
    -e 's|/var/folders/[^ )]*|<SYSTEM_TMP>|g' \
    -e 's|/Users/[^ :)]*|<HOME_PATH>|g' \
    -e 's|slkass@[^ >]*|<LOCAL_IDENTITY>|g' \
    "$input" >"$destination"
}

sanitize "$work/unit-report.raw" "$evidence/unit_mock_test_report.txt"
sanitize "$work/dependency-symbol.raw" "$evidence/dependency_and_symbol_scan.txt"
sanitize "$logs/filesystem_surface.log" "$evidence/filesystem_write_surface.txt"
sanitize "$logs/signing_state.log" "$evidence/signing_state.txt"
sanitize "$logs/build_a.log" "$evidence/clean_checkout_build_a.txt"
sanitize "$logs/build_b.log" "$evidence/clean_checkout_build_b.txt"
sanitize "$logs/reproducibility.log" "$evidence/reproducibility_report.txt"

run_logged assemble_evidence "$work/checkout-a" env TZ=UTC LC_ALL=C \
  "$python_bin" scripts/psx349/assemble_evidence.py \
  --source-root "$work/checkout-a" \
  --evidence-dir "$evidence" \
  --bundle "$output/PSX-355_R1_1_EVIDENCE.tar.gz" \
  --binary "$work/mactop-a" \
  --archive "$work/archive-a.tar.gz" \
  --go-deps "$work/go-deps.txt" \
  --commit "$commit" --tree "$tree" --version "$version" --epoch "$epoch" \
  --pr-url "$pr_url"
cp "$logs/assemble_evidence.log" "$output/assembly_result.txt"
sed -i '' \
  -e "s|$work|<WORK_ROOT>|g" \
  -e "s|$root|<SOURCE_ROOT>|g" \
  -e 's|/Users/[^ :)]*|<HOME_PATH>|g' \
  "$output/assembly_result.txt"

# Remove disposable clones, caches, raw logs, and intermediate binaries.
"$python_bin" - "$work" <<'PY'
import pathlib
import shutil
import sys
shutil.rmtree(pathlib.Path(sys.argv[1]))
PY

printf 'SOURCE_COMMIT=%s\nSOURCE_TREE=%s\nVERSION=%s\n' "$commit" "$tree" "$version"
cat "$output/assembly_result.txt"
shasum -a 256 "$output/PSX-355_R1_1_EVIDENCE.tar.gz"
echo "PASS: clean-checkout double rebuild and complete evidence package"
