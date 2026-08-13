#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

"""Generate a fail-closed inventory for every undefined Mach-O symbol."""

from __future__ import annotations

import csv
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Mapping:
    classification: str
    access: str
    purpose: str
    fields: str
    source: str
    failure: str
    policy: str
    reachability: str


IOREPORT = {
    "IOReportChannelGetChannelName",
    "IOReportChannelGetGroup",
    "IOReportChannelGetSubGroup",
    "IOReportChannelGetUnitLabel",
    "IOReportCopyChannelsInGroup",
    "IOReportCreateSamples",
    "IOReportCreateSamplesDelta",
    "IOReportCreateSubscription",
    "IOReportSimpleGetIntegerValue",
    "IOReportStateGetCount",
    "IOReportStateGetNameForIndex",
    "IOReportStateGetResidency",
}

IOPS = {
    "IOPSCopyPowerSourcesInfo",
    "IOPSCopyPowerSourcesList",
    "IOPSGetPowerSourceDescription",
    "IOPSGetProvidingPowerSourceType",
}

IOREGISTRY = {
    "IORegistryEntryCreateCFProperty",
    "IORegistryEntryGetName",
}

IOSERVICE = {
    "IOIteratorNext",
    "IOObjectRelease",
    "IOServiceClose",
    "IOServiceGetMatchingServices",
    "IOServiceMatching",
    "IOServiceOpen",
    "kIOMainPortDefault",
}

COREFOUNDATION_PREFIXES = ("CF", "kCF", "__CF")
OBJC_RUNTIME_PREFIXES = ("objc_", "OBJC_CLASS_$")

# These are linked by the Go/cgo/Foundation runtime, not referenced by the
# derivative's native telemetry translation units. Keeping this list explicit
# makes a new symbol fail the inventory with UNDETERMINED > 0.
RUNTIME_SYMBOLS = {
    "__error",
    "__stack_chk_fail",
    "__stack_chk_guard",
    "__stderrp",
    "abort",
    "arc4random_buf",
    "atoi",
    "clock_gettime",
    "close",
    "closedir",
    "dup",
    "dup2",
    "execve",
    "exit",
    "fcntl",
    "fdopendir",
    "fprintf",
    "free",
    "fstat",
    "fwrite",
    "getcwd",
    "getpid",
    "getrlimit",
    "issetugid",
    "kevent",
    "kill",
    "kqueue",
    "lseek",
    "lstat",
    "mach_absolute_time",
    "mach_task_self_",
    "mach_timebase_info",
    "madvise",
    "malloc",
    "mlock",
    "mmap",
    "munmap",
    "nanosleep",
    "notify_is_valid_token",
    "open",
    "pipe",
    "pthread_attr_getstacksize",
    "pthread_attr_init",
    "pthread_attr_setdetachstate",
    "pthread_attr_setstacksize",
    "pthread_cond_broadcast",
    "pthread_cond_init",
    "pthread_cond_signal",
    "pthread_cond_timedwait_relative_np",
    "pthread_cond_wait",
    "pthread_create",
    "pthread_get_stackaddr_np",
    "pthread_get_stacksize_np",
    "pthread_key_create",
    "pthread_kill",
    "pthread_mutex_init",
    "pthread_mutex_lock",
    "pthread_mutex_unlock",
    "pthread_self",
    "pthread_setspecific",
    "pthread_sigmask",
    "raise",
    "read",
    "readdir_r",
    "setenv",
    "setrlimit",
    "sigaction",
    "sigaltstack",
    "sscanf",
    "stat",
    "strchr",
    "strerror",
    "strstr",
    "sysctl",
    "sysctlbyname",
    "unsetenv",
    "usleep",
    "write",
    "xpc_date_create_from_current",
}


def mapping(symbol: str) -> Mapping | None:
    if symbol in IOREPORT:
        return Mapping(
            "PRIVATE",
            "READ",
            "Minimal IOReport subscription and delta decoding",
            "cpu.*;gpu.*;power_w.cpu;power_w.gpu",
            "internal/psxtelemetry/ioreport_readonly_darwin.m",
            "Null field plus SOURCE_UNAVAILABLE, READ_FAILED, or NO_DATA",
            "PENDING_R3_GATE_A",
            "DIRECT_TELEMETRY",
        )
    if symbol == "IOConnectCallStructMethod":
        return Mapping(
            "PRIVATE",
            "READ",
            "Read-only AppleSMC protocol commands 5, 8, and 9",
            "thermal.cpu_temp_c;thermal.gpu_temp_c;thermal.soc_temp_c;power_w.total",
            "internal/psxtelemetry/smc_readonly_darwin.c",
            "Null field plus SOURCE_UNAVAILABLE, READ_FAILED, or NO_DATA",
            "PENDING_R3_GATE_A",
            "DIRECT_TELEMETRY",
        )
    if symbol in IOPS:
        return Mapping(
            "PUBLIC",
            "READ",
            "IOKit power-source aggregate read",
            "battery.present;battery.percent;battery.source",
            "internal/psxtelemetry/battery_public_darwin.c",
            "Null field plus SOURCE_UNAVAILABLE or READ_FAILED",
            "PENDING_R3_GATE_A",
            "DIRECT_TELEMETRY",
        )
    if symbol in IOREGISTRY:
        return Mapping(
            "PUBLIC",
            "READ",
            "Read device-tree frequency tables without identifiers",
            "cpu.*_freq_mhz;gpu.freq_mhz",
            "internal/psxtelemetry/ioreport_readonly_darwin.m",
            "Frequency remains null plus NO_DATA",
            "PENDING_R3_GATE_A",
            "DIRECT_TELEMETRY",
        )
    if symbol in IOSERVICE:
        return Mapping(
            "PUBLIC",
            "READ",
            "Open/release read-only registry and AppleSMC connections",
            "cpu.*_freq_mhz;gpu.freq_mhz;thermal.*_temp_c;power_w.total",
            "internal/psxtelemetry/ioreport_readonly_darwin.m;internal/psxtelemetry/smc_readonly_darwin.c",
            "Affected field remains null plus SOURCE_UNAVAILABLE",
            "PENDING_R3_GATE_A",
            "DIRECT_TELEMETRY",
        )
    if symbol == "OBJC_CLASS_$_NSProcessInfo":
        return Mapping(
            "PUBLIC",
            "READ",
            "Documented NSProcessInfo.thermalState read",
            "thermal.state",
            "internal/psxtelemetry/thermal_public_darwin.m",
            "unavailable plus READ_FAILED",
            "PENDING_R3_GATE_A",
            "DIRECT_TELEMETRY",
        )
    if symbol.startswith(COREFOUNDATION_PREFIXES):
        return Mapping(
            "PUBLIC",
            "READ",
            "Framework object ownership and allowlisted value decoding",
            "ALLOWLISTED_NATIVE_FIELDS_ONLY",
            "internal/psxtelemetry/*_darwin.[cmh]",
            "Owning native read fails closed",
            "PENDING_R3_GATE_A",
            "DIRECT_HELPER_OR_FRAMEWORK_RUNTIME",
        )
    if symbol.startswith(OBJC_RUNTIME_PREFIXES):
        return Mapping(
            "PUBLIC",
            "RUNTIME",
            "Objective-C runtime dispatch/autorelease support",
            "thermal.state",
            "internal/psxtelemetry/thermal_public_darwin.m;Foundation runtime",
            "Owning native read fails closed",
            "PENDING_R3_GATE_A",
            "FRAMEWORK_RUNTIME",
        )
    if symbol in RUNTIME_SYMBOLS:
        note = "Go/cgo/Foundation runtime support; no provider source call"
        if symbol == "write":
            note = "Go runtime stdout/stderr write used by the closed CLI"
        elif symbol == "pthread_create":
            note = "Go/cgo runtime control threads; no provider workload worker"
        elif symbol == "execve":
            note = "Go syscall init stub; no syscall.Exec, os.StartProcess, forkExec, or os/exec caller"
        classification = "PRIVATE" if symbol in {
            "notify_is_valid_token",
            "xpc_date_create_from_current",
        } else "PUBLIC"
        return Mapping(
            classification,
            "RUNTIME",
            note,
            "NONE",
            "Go 1.25.4 runtime/cgo or Foundation runtime",
            "Process/runtime failure only; never enables a metric fallback",
            "PENDING_R3_GATE_A",
            "RUNTIME_ONLY_NOT_PROVIDER_CALL_GRAPH",
        )
    return None


def undefined_symbols(binary: Path) -> list[str]:
    output = subprocess.check_output(["nm", "-u", str(binary)], text=True)
    return sorted({line.strip().removeprefix("_") for line in output.splitlines() if line.strip()})


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: generate_api_inventory.py BINARY OUTPUT.csv", file=sys.stderr)
        return 2
    binary = Path(sys.argv[1])
    output = Path(sys.argv[2])
    rows = []
    unknown = []
    for symbol in undefined_symbols(binary):
        resolved = mapping(symbol)
        if resolved is None:
            unknown.append(symbol)
            continue
        rows.append((symbol, resolved))

    if unknown:
        print("UNDETERMINED=%d" % len(unknown), file=sys.stderr)
        for symbol in unknown:
            print(symbol, file=sys.stderr)
        return 1

    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle, lineterminator="\n")
        writer.writerow(
            [
                "symbol",
                "classification",
                "access",
                "purpose",
                "field_mapping",
                "source_mapping",
                "failure_mode",
                "policy_decision",
                "reachability",
            ]
        )
        for symbol, resolved in rows:
            writer.writerow([symbol, *resolved.__dict__.values()])
    print(f"SYMBOLS={len(rows)}")
    print("UNDETERMINED=0")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
