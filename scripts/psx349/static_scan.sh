#!/bin/sh
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"

source_paths="cmd/mactop-psx-telemetry internal/psxtelemetry"

fail_matches() {
  label=$1
  pattern=$2
  shift 2
  if grep -ERin --exclude='*_test.go' -- "$pattern" "$@"; then
    echo "FAIL: forbidden $label surface found" >&2
    exit 1
  fi
}

fail_matches "calibration/kperf/workload" \
  'calibrat|kperf|kpep|kpc_|pthread_create|256[[:space:]]*\*[[:space:]]*1024[[:space:]]*\*[[:space:]]*1024|bgCalibration|busy[-_ ]loop|stress[-_ ]loop' \
  $source_paths
fail_matches "filesystem write" \
  'os\.(Mkdir|MkdirAll|Create|OpenFile|WriteFile|Rename|Remove|RemoveAll|Chmod|Chown|CreateTemp)|ioutil\.(WriteFile|TempFile|TempDir)' \
  $source_paths
fail_matches "screen capture/TCC" \
  'CGDisplayStream|CGPreflightScreenCaptureAccess|CGRequestScreenCaptureAccess|Screen Recording' \
  $source_paths
fail_matches "subprocess/shell" \
  'os/exec|exec\.Command|/bin/(sh|bash|zsh)|(^|[^[:alnum:]_])ioreg([^[:alnum:]_]|$)|ifconfig|networksetup|rdma_ctl|ibv_devinfo|system_profiler' \
  $source_paths
fail_matches "network" \
  '"net"|"net/http"|ListenAndServe|net\.Dial|http\.(Get|Post|NewRequest)' \
  $source_paths
fail_matches "write/control native" \
  'SMCWrite|SMCSet|SMC_CMD_WRITE|IOConnectCallScalarMethod|CGDisplay|IOHIDEventSystemClient|notify_register|NVMeSMART|CoreWLAN|PMP|AMC Stats|DRAM BW' \
  $source_paths
fail_matches "broad SMC enumeration/private connection" \
  'psx_smc_|AppleSMC|IOConnectCallStructMethod|PSX_SMC_READ_INDEX|#KEY|READ_INDEX' \
  $source_paths

if grep -ERn --exclude='*_test.go' -- 'github.com/metaspartan/mactop/v2/internal/app' $source_paths; then
  echo "FAIL: derivative imports internal/app" >&2
  exit 1
fi

for required in \
  BeginFrequencyActivityPower FinishFrequencyActivityPower \
  ReadThermalState ReadAggregateTemperatures ReadBattery; do
  if ! grep -F -- "$required" internal/psxtelemetry/collector.go >/dev/null; then
    echo "FAIL: missing allowlisted metric-domain seam: $required" >&2
    exit 1
  fi
done

echo "PASS: forbidden source surfaces absent"
