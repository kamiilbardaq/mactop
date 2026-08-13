# PSX-354 R1 no-workload-change proof

This record covers the R1 source and review build only. It does not authorize or record live native telemetry execution.

## Construction

- The only command is `cmd/mactop-psx-telemetry`; it imports `internal/psxtelemetry`, never `internal/app`.
- The native subscription is narrowed before sampling to CPU/GPU performance-state and CPU/GPU energy channels.
- No AMC, PMP, DRAM-bandwidth, PMU, calibration, synthetic-load, warm-up, stress, worker, or traffic-generator path is present.
- Sampling is split into a synchronous begin/read, a Go timer wait, and a synchronous finish/read. Interruption aborts the in-flight window.
- Missing fields remain JSON `null` and receive a stable entry in `unavailable`; there is no availability-driven workload or API fallback.
- `pthread_create` in the Mach-O is owned by the Go/cgo runtime. `go tool nm` shows no provider-owned worker and source scanning shows no `pthread_create` call. This is the runtime/control-thread exception frozen in `PSX-349-REMEDIATION-v1`.

## Enforced scans

`scripts/psx349/static_scan.sh` rejects source matches for calibration, kperf/kpep/kpc, background workloads, filesystem mutation, screen capture/TCC, subprocess/shell, network, write/control native APIs, PMP/AMC/DRAM bandwidth, and `internal/app` imports.

`scripts/psx349/binary_scan.sh` combines `go tool nm`, `nm -u`, `strings`, `otool -L`, and `otool -Iv`; it rejects forbidden workload, screen-capture, write/control, subprocess, network, filesystem-mutation, unapproved framework, and private-framework surfaces. It also requires the exact dynamic-library allowlist:

- CoreFoundation
- Foundation
- IOKit
- libIOReport
- libobjc
- libSystem

The external linker uses `-Wl,-dead_strip_dylibs`, which removes cgo's otherwise-unused `libresolv` dependency. The final Mach-O has no socket/connect/listen/send/receive/getaddrinfo import.

The Go toolchain retains a Darwin `syscall.execve` initialization stub whenever the standard `syscall` package is linked. Static Go symbols show no `syscall.Exec`, `os.StartProcess`, `forkExec`, or `os/exec` caller; dependency scanning separately rejects `os/exec`. The stub is classified as runtime-only in `api_inventory.csv` and remains a review risk for R2/R3 rather than being represented as a provider capability.

## R1 result

The source, dependency, build, symbol, string, and library scans pass. `A-B03`, `A-B01`, `A-B02`, `A-B05`, and `A-B06` are technically closed for the R1 review object. Policy approval is not implied; R2 independent review and R3 Gate A remain mandatory.
