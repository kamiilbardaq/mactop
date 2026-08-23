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
base=1bee20a79e4bec587a38a220afe551d22ddee6c8
issue_id=01a02e90-576e-7c8f-b07a-d39dfa32555b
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
[ "$(git merge-base "$base" "$commit")" = "$base" ] || fail "candidate is not descended from the rejected BASE_SHA"
[ -z "$(git status --porcelain --untracked-files=no)" ] || fail "tracked checkout is dirty"
if [ -e "$output" ] && [ -n "$(find "$output" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
  fail "OUTPUT_DIR must not exist or must be empty"
fi
mkdir -p "$output"
output=$(CDPATH= cd -- "$output" && pwd)
work=$output/.work
logs=$work/logs
mkdir -p "$work" "$logs"

export PATH="$(dirname -- "$go_bin"):$PATH"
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
run_logged shell_syntax "$work/checkout-a" sh -n \
  scripts/psx349/build_reproducible.sh \
  scripts/psx349/build_static_review.sh \
  scripts/psx349/signing_state.sh \
  scripts/psx349/test_signing_state.sh \
  scripts/psx349/verify_reproducible_release.sh
run_logged static_scan "$work/checkout-a" scripts/psx349/static_scan.sh
run_logged dependency_scan "$work/checkout-a" env PSX349_GO="$go_bin" scripts/psx349/dependency_scan.sh
run_logged diff_check "$work/checkout-a" git diff --check "$base..$commit"

changed_log=$logs/changed_path_audit.log
(
  echo "COMMAND=git diff --name-only $base..$commit with PSX-386 allowlist"
  echo "WORKDIR=<CLEAN_CHECKOUT_A>"
  result=0
  git -C "$work/checkout-a" diff --name-only "$base..$commit" | while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
      scripts/psx349/build_reproducible.sh|scripts/psx349/build_static_review.sh|scripts/psx349/signing_state.sh|scripts/psx349/verify_reproducible_release.sh|scripts/psx349/test_signing_state.sh|docs/psx349/*|.goreleaser-psx349.yaml)
        echo "ALLOWED $path"
        ;;
      *)
        echo "FORBIDDEN $path"
        exit 91
        ;;
    esac
  done || result=$?
  if ! git -C "$work/checkout-a" diff --quiet "$base..$commit" -- cmd internal go.mod go.sum; then
    echo "FAIL: read-only source/dependency path changed"
    result=92
  fi
  echo "EXIT=$result"
  exit "$result"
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
  scripts/psx349/generate_api_inventory.py "$work/mactop-a" "$work/api-a.csv" "$work/api-a.json" --source-root "$work/checkout-a"
run_logged api_inventory_b "$work/checkout-b" env PATH="$PATH" \
  scripts/psx349/generate_api_inventory.py "$work/mactop-b" "$work/api-b.csv" "$work/api-b.json" --source-root "$work/checkout-b"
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
  "$logs/shell_syntax.log" "$logs/diff_check.log" "$logs/changed_path_audit.log" \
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
  sed \
    -e "s|$work|<WORK_ROOT>|g" \
    -e "s|$root|<SOURCE_ROOT>|g" \
    -e 's|/private/tmp/[^ )]*|<SYSTEM_TMP>|g' \
    -e 's|/var/folders/[^ )]*|<SYSTEM_TMP>|g' \
    -e 's|/Users/[^ :)]*|<HOME_PATH>|g' \
    -e 's|slkass@[^ >]*|<LOCAL_IDENTITY>|g' \
    "$input" >"$destination"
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
  --bundle "$work/legacy-a.tar.gz" --binary "$work/mactop-a" \
  --archive "$work/archive-a.tar.gz" --go-deps "$work/go-deps-a.txt" \
  --commit "$commit" --tree "$tree" --version "$version" --epoch "$epoch" --pr-url "$pr_url"
run_logged assemble_evidence_b "$work/checkout-b" env TZ=UTC LC_ALL=C \
  "$python_bin" scripts/psx349/assemble_evidence.py \
  --source-root "$work/checkout-b" --evidence-dir "$work/evidence-b" \
  --bundle "$work/legacy-b.tar.gz" --binary "$work/mactop-b" \
  --archive "$work/archive-b.tar.gz" --go-deps "$work/go-deps-b.txt" \
  --commit "$commit" --tree "$tree" --version "$version" --epoch "$epoch" --pr-url "$pr_url"

normalize_evidence() {
  evidence=$1
  bundle=$2
  "$python_bin" - "$evidence" "$bundle" "$epoch" "$commit" "$tree" "$pr_url" \
    "$signature_metadata_sha256" "$candidate_cdhash_full" "$issue_id" <<'PY'
import datetime as dt
import gzip
import hashlib
import io
import json
import sys
import tarfile
from pathlib import Path

evidence = Path(sys.argv[1])
bundle = Path(sys.argv[2])
epoch = int(sys.argv[3])
commit, tree, pr_url = sys.argv[4:7]
signature_metadata_sha256, candidate_cdhash_full, issue_id = sys.argv[7:10]
base = "1bee20a79e4bec587a38a220afe551d22ddee6c8"
owner = "multica-agent:b38191be-16db-4623-bce8-33e75ec306c0"
review_result = "R1_2_AD_HOC_LAUNCH_SEALED_AWAITING_HUMAN_OWNER_TAG_AND_FRESH_R2"

def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()

def load(name: str):
    return json.loads((evidence / name).read_text(encoding="utf-8"))

def write(name: str, value) -> None:
    (evidence / name).write_text(
        json.dumps(value, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )

identity = load("provider_identity.json")
identity.update(
    schema_version="psx349.provider-identity.v3",
    issue="PSX-386",
    pr_url=pr_url,
    rollback_parent=base,
    review_result=review_result,
    runtime_authorized=False,
    gate_b_authorized=False,
    r3_promoted=False,
)
identity["platform_launch_seal"] = {
    "classification": "AD_HOC",
    "lc_code_signature_count": 1,
    "codesign_verify_strict": True,
    "identity": "ABSENT",
    "provisioning_profile": "ABSENT",
    "entitlements": "ABSENT",
    "candidate_cdhash_full_sha256": candidate_cdhash_full,
    "signature_metadata_sha256": signature_metadata_sha256,
    "provider_execution_authorized": False,
}
write("provider_identity.json", identity)

build = load("source_and_build_manifest.json")
build["schema_version"] = "psx349.source-build-manifest.v3"
build["source"]["rollback_parent"] = base
build["version"]["rule"] = "psx349-r1.2+first12(source_commit)"
build["signing"] = {
    "policy": "AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED",
    "mach_o_state": "AD_HOC_VALID",
    "lc_code_signature_count": 1,
    "codesign_verify_strict_verbose_2": True,
    "identity": "ABSENT",
    "certificate_chain": "ABSENT",
    "provisioning_profile": "ABSENT",
    "entitlements": "ABSENT",
    "candidate_cdhash_full_sha256": candidate_cdhash_full,
    "signature_metadata_sha256": signature_metadata_sha256,
    "post_sign_binary_mutation": "NONE",
    "artifact_class": "AD_HOC_LAUNCH_SEALED_REVIEW_ARTIFACT",
    "platform_launch_sealed": True,
    "release_sealed": False,
    "provider_execution_authorized": False,
}
build["reproducibility"].update(
    code_directory_metadata_byte_identical=True,
    signature_metadata_sha256=signature_metadata_sha256,
    candidate_cdhash_full_sha256=candidate_cdhash_full,
)
write("source_and_build_manifest.json", build)

sbom = load("sbom.spdx.json")
sbom["documentNamespace"] = f"https://github.com/kamiilbardaq/mactop/spdx/psx386/{commit}"
write("sbom.spdx.json", sbom)
sbom_sha256 = sha256(evidence / "sbom.spdx.json")

attestation = load("build_attestation.intoto.json")
subjects = attestation["subject"]
for subject in subjects:
    if subject["name"] == "sbom.spdx.json":
        subject["digest"]["sha256"] = sbom_sha256
subjects.append(
    {"name": "codesign_metadata.txt", "digest": {"sha256": signature_metadata_sha256}}
)
external = attestation["predicate"]["buildDefinition"]["externalParameters"]
attestation["predicate"]["buildDefinition"]["buildType"] = (
    "https://multica.ai/buildtypes/psx349-mactop-arm64-adhoc-launch-seal/v2"
)
external["machOSigningPolicy"] = "AD_HOC_LOCAL_EXECUTION_LAUNCH_SEAL_REQUIRED"
external["lcCodeSignatureCount"] = 1
external["candidateCDHashFullSha256"] = candidate_cdhash_full
metadata = attestation["predicate"]["runDetails"]["metadata"]
metadata["invocationId"] = f"PSX-386:{commit}"
attestation["predicate"]["runDetails"]["byproducts"] = [
    {"name": "reproducibility", "content": "two clean checkouts byte-identical"},
    {"name": "CodeDirectory", "content": "metadata byte-identical; exactly one LC_CODE_SIGNATURE"},
    {"name": "signing", "content": "valid ad-hoc platform launch seal; no identity/profile/entitlements"},
    {"name": "authorization", "content": "provider execution, Gate B, merge, and distribution remain unauthorized"},
]
write("build_attestation.intoto.json", attestation)

manifest_path = evidence / "evidence_manifest.json"
manifest_sha_path = evidence / "evidence_manifest.sha256"
entries = []
for path in sorted(p for p in evidence.rglob("*") if p.is_file()):
    if path in {manifest_path, manifest_sha_path}:
        continue
    relative = str(path.relative_to(evidence))
    entries.append(
        {
            "filename": relative,
            "sha256": sha256(path),
            "owner": owner,
            "classification": "INTERNAL-REVIEW-ARTIFACT" if relative.startswith("artifacts/") else "INTERNAL-SANITIZED",
            "sanitization": "binary/static archive; no credentials; trimpath; no host path" if relative.startswith("artifacts/") else "no credentials, private keys, usernames, host paths, or live telemetry",
            "review_result": review_result,
            "attachment_or_comment_id": f"multica-issue:{issue_id};final-comment-bundle:PSX-386_R1_2_EVIDENCE.tar.gz",
        }
    )
manifest = {
    "schema_version": "psx349.evidence-manifest.v3",
    "issue_id": issue_id,
    "source_commit": commit,
    "source_tree": tree,
    "rollback_parent": base,
    "owner": owner,
    "classification": "INTERNAL-SANITIZED",
    "sanitization": "no credentials, private keys, usernames, host paths, or live telemetry",
    "review_result": review_result,
    "entries": entries,
    "manifest_binding": "evidence_manifest.sha256 binds this manifest; the final PSX-386 comment binds the deterministic bundle hash",
}
write("evidence_manifest.json", manifest)
manifest_sha256 = sha256(manifest_path)
manifest_sha_path.write_text(
    f"{manifest_sha256}  evidence_manifest.json\n", encoding="utf-8"
)

prefix = Path("PSX-386_R1_2_EVIDENCE")
with bundle.open("wb") as raw:
    with gzip.GzipFile(filename="", mode="wb", fileobj=raw, compresslevel=9, mtime=epoch) as compressed:
        with tarfile.open(fileobj=compressed, mode="w", format=tarfile.USTAR_FORMAT) as archive:
            for path in sorted(p for p in evidence.rglob("*") if p.is_file()):
                data = path.read_bytes()
                info = tarfile.TarInfo(str(prefix / path.relative_to(evidence)))
                info.size = len(data)
                info.mode = 0o755 if path.name == "mactop-psx-telemetry" else 0o644
                info.uid = info.gid = 0
                info.uname = info.gname = "root"
                info.mtime = epoch
                archive.addfile(info, io.BytesIO(data))

artifact_binary = evidence / "artifacts/mactop-psx-telemetry"
artifact_archive = next((evidence / "artifacts").glob("*.tar.gz"))
print(f"BINARY_SHA256={sha256(artifact_binary)}")
print(f"ARCHIVE_SHA256={sha256(artifact_archive)}")
print(f"CODEDIRECTORY_SHA256={candidate_cdhash_full}")
print(f"SIGNATURE_METADATA_SHA256={signature_metadata_sha256}")
print(f"SBOM_SHA256={sbom_sha256}")
print(f"ATTESTATION_SHA256={sha256(evidence / 'build_attestation.intoto.json')}")
print(f"EVIDENCE_MANIFEST_SHA256={manifest_sha256}")
print(f"EVIDENCE_BUNDLE_SHA256={sha256(bundle)}")
PY
}

normalize_evidence "$work/evidence-a" "$work/PSX-386_R1_2_EVIDENCE-a.tar.gz" >"$logs/normalize_a.log"
normalize_evidence "$work/evidence-b" "$work/PSX-386_R1_2_EVIDENCE-b.tar.gz" >"$logs/normalize_b.log"
printf 'EXIT=0\n' >>"$logs/normalize_a.log"
printf 'EXIT=0\n' >>"$logs/normalize_b.log"

evidence_repro_log=$logs/evidence_reproducibility.log
{
  echo "COMMAND=cmp clean-root A/B SPDX SBOM, attestation, manifest, signature metadata, and evidence bundle"
  for path in \
    codesign_metadata.txt sbom.spdx.json build_attestation.intoto.json \
    source_and_build_manifest.json evidence_manifest.json evidence_manifest.sha256; do
    cmp "$work/evidence-a/$path" "$work/evidence-b/$path"
    printf '%s_BYTE_IDENTICAL=YES\n' "$(printf '%s' "$path" | tr '[:lower:].' '[:upper:]_')"
    shasum -a 256 "$work/evidence-a/$path" "$work/evidence-b/$path"
  done
  cmp "$work/PSX-386_R1_2_EVIDENCE-a.tar.gz" "$work/PSX-386_R1_2_EVIDENCE-b.tar.gz"
  echo "EVIDENCE_BUNDLE_BYTE_IDENTICAL=YES"
  shasum -a 256 "$work/PSX-386_R1_2_EVIDENCE-a.tar.gz" "$work/PSX-386_R1_2_EVIDENCE-b.tar.gz"
  echo "EXIT=0"
} >"$evidence_repro_log" 2>&1

cp -R "$work/evidence-a" "$output/evidence"
cp "$work/PSX-386_R1_2_EVIDENCE-a.tar.gz" "$output/PSX-386_R1_2_EVIDENCE.tar.gz"
cp "$logs/normalize_a.log" "$output/assembly_result.txt"
sanitize "$evidence_repro_log" "$output/evidence_reproducibility.txt"
printf 'EVIDENCE_REPRODUCIBILITY_EXIT=0\n' >>"$output/assembly_result.txt"
printf 'EVIDENCE_REPRODUCIBILITY_REPORT_SHA256=%s\n' \
  "$(shasum -a 256 "$output/evidence_reproducibility.txt" | awk '{print $1}')" \
  >>"$output/assembly_result.txt"

printf 'SOURCE_COMMIT=%s\nSOURCE_TREE=%s\nVERSION=%s\nROLLBACK_ANCESTOR=%s\n' "$commit" "$tree" "$version" "$base"
cat "$output/assembly_result.txt"
shasum -a 256 "$output/PSX-386_R1_2_EVIDENCE.tar.gz"
echo "PASS: two-clean-root ad-hoc launch-sealed build and deterministic evidence package"

# Remove disposable clones, caches, unsigned analysis copies, and raw logs.
"$python_bin" - "$work" <<'PY'
import pathlib
import shutil
import sys
shutil.rmtree(pathlib.Path(sys.argv[1]))
PY
