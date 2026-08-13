# PSX-354 R1 API inventory notes

`api_inventory.csv` is generated from every undefined symbol in the R1 Mach-O. The generator fails if a symbol lacks a classification, mapping, failure mode, policy state, or reachability class. Current result: `SYMBOLS=130`, `UNDETERMINED=0`.

## Direct telemetry source ranges

- IOReport declarations and selected-channel filter: `internal/psxtelemetry/ioreport_readonly_darwin.m:22-173`
- Exact device-property frequency reads: `internal/psxtelemetry/ioreport_readonly_darwin.m:183-288`
- SMC temperature-key filtering before value reads: `internal/psxtelemetry/ioreport_readonly_darwin.m:291-343`
- Public thermal and battery dispatch: `internal/psxtelemetry/ioreport_readonly_darwin.m:345-374`
- IOReport delta decoder and exact field assignments: `internal/psxtelemetry/ioreport_readonly_darwin.m:515-648`
- Session lifecycle: `internal/psxtelemetry/ioreport_readonly_darwin.m:650-748`
- Read-only AppleSMC protocol: `internal/psxtelemetry/smc_readonly_darwin.c:1-185`
- Public IOPS battery reader: `internal/psxtelemetry/battery_public_darwin.c:1-88`
- Documented `NSProcessInfo.thermalState`: `internal/psxtelemetry/thermal_public_darwin.m:1-30`
- cgo framework allowlist: `internal/psxtelemetry/native_darwin.go:8-11`

## Policy boundary

IOReport and the AppleSMC protocol are classified `PRIVATE`. Public APIs and runtime imports are also inventoried rather than omitted. Every row is `PENDING_R3_GATE_A`: R1 technical implementation and R2 static review do not grant policy approval. `notify_is_valid_token` and `xpc_date_create_from_current` are private framework-runtime dependencies with no provider-source caller and are explicitly retained as R3 review risks.

`IOConnectCallStructMethod` is a public IOKit function used with a private AppleSMC protocol; the inventory therefore classifies the effective surface as `PRIVATE`. Only read commands 5, 8, and 9 exist in the isolated translation unit. No write command or fan/control function exists.
