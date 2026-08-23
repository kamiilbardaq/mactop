# PSX-389 R1.2 retained no-workload-change and collection-domain proof

This record covers pure/mock and static inspection only. It does not authorize or record live native telemetry execution.

## Narrow allowlisted collection seams

`NativeSession` exposes only these typed operations:

1. begin/finish the combined frequency-activity and CPU/GPU power IOReport window;
2. read documented thermal state;
3. read aggregate CPU/GPU/SoC temperature;
4. read aggregate battery and power-source state;
5. abort/close lifecycle operations.

Each result type can carry only fields in `psx.telemetry.v1`. Raw sensor names/keys, process, memory, disk, network, volume, display, Thunderbolt/RDMA, identifier, and fan data cannot cross the interface. `TestCollectorCallsOnlyAllowlistedNativeDomains` asserts the exact call ledger and proves an adversarial broad `ReadProcesses` method is unreachable. Begin/finish and per-domain failures remain null with stable reasons and never activate a fallback.

The aggregate-temperature method deliberately returns `NOT_SUPPORTED`: broad AppleSMC enumeration and its key-count/index commands were removed. System and total power are likewise `NOT_SUPPORTED`; CPU/GPU power remains read-only IOReport delta data. This is allowlist-first collection, not broad-read-then-filter.

## No workload or control capability

- The derivative imports `internal/psxtelemetry`, never `internal/app`.
- No AMC, PMP, DRAM-bandwidth, PMU, calibration, synthetic-load, warm-up, stress, traffic-generator, application worker, or fallback path exists.
- Sampling uses a synchronous allowlisted begin, a Go context/timer wait, synchronous allowlisted finish/read calls, then JSON serialization.
- No SMC connection/write/read-index path, fan control, screen capture/TCC, subprocess, shell, listener, or network client is compiled.
- Missing data stays `null` with a stable reason; availability cannot widen APIs or create load.

`scripts/psx349/static_scan.sh`, `binary_scan.sh`, `dependency_scan.sh`, the multi-surface inventory, and pure/mock/race tests enforce these claims. Go/cgo runtime `pthread_create` and the retained Darwin `execve` runtime stub have no provider-owned caller and remain explicitly inventoried risks rather than provider features.
