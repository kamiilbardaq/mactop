#!/usr/bin/env python3
# Copyright (c) 2026 SLKASS CITY contributors
# SPDX-License-Identifier: MIT

"""Generate a strict multi-surface API inventory for the PSX provider.

Every accepted symbol is named explicitly below. There are no prefix rules.
The generator reconciles nm, otool, native declarations, cgo flags, linked
libraries, strings, exact source ranges, and provider call guards. Any new,
removed, or differently surfaced item fails closed before writing evidence.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import re
import shlex
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable


@dataclass(frozen=True)
class Decision:
    classification: str
    access: str
    purpose: str
    field_mapping: str
    failure_mode: str
    technical_disposition: str
    policy_decision: str
    reachability: str
    linked_library: str
    source_token: str | None = None
    source_required: bool = False


COREFOUNDATION_READ = {
    "CFArrayGetCount",
    "CFArrayGetValueAtIndex",
    "CFDataGetBytePtr",
    "CFDataGetLength",
    "CFDataGetTypeID",
    "CFDictionaryGetValue",
    "CFGetTypeID",
    "CFNumberGetValue",
    "CFRelease",
    "CFStringCompare",
    "CFStringCreateWithCString",
    "CFStringGetCString",
}

COREFOUNDATION_LOCAL_MUTATION = {
    "CFArrayAppendValue",
    "CFArrayCreateMutable",
    "CFDictionaryCreateMutable",
    "CFDictionarySetValue",
}

COREFOUNDATION_RUNTIME = {
    "__CFConstantStringClassReference",
    "kCFAllocatorDefault",
    "kCFTypeArrayCallBacks",
    "kCFTypeDictionaryKeyCallBacks",
    "kCFTypeDictionaryValueCallBacks",
}

IOREPORT_PRIVATE_READS = {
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

IOPS_PUBLIC_READS = {
    "IOPSCopyPowerSourcesInfo",
    "IOPSCopyPowerSourcesList",
    "IOPSGetPowerSourceDescription",
    "IOPSGetProvidingPowerSourceType",
}

IOREGISTRY_PUBLIC_READS = {
    "IOIteratorNext",
    "IOObjectRelease",
    "IORegistryEntryCreateCFProperty",
    "IORegistryEntryGetName",
    "IOServiceGetMatchingServices",
    "IOServiceMatching",
    "kIOMainPortDefault",
}

FOUNDATION_PUBLIC = {"OBJC_CLASS_$_NSProcessInfo"}
OBJC_PUBLIC_RUNTIME = {
    "objc_autoreleasePoolPop",
    "objc_autoreleasePoolPush",
    "objc_msgSend",
}

# These exact libc/mach imports have provider source calls used only to decode
# already-allowlisted samples or measure the sample interval.
DIRECT_LOCAL_HELPERS = {
    "atoi",
    "mach_absolute_time",
    "mach_timebase_info",
    "sscanf",
    "strchr",
    "strstr",
}

# Exact Go/cgo/Foundation runtime inventory for the pinned Go/Xcode toolchain.
# New imports fail; no CF*/ObjC* or other prefix is implicitly accepted.
PUBLIC_RUNTIME = {
    "__error",
    "__stack_chk_fail",
    "__stack_chk_guard",
    "__stderrp",
    "abort",
    "arc4random_buf",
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
    "madvise",
    "malloc",
    "mlock",
    "mmap",
    "munmap",
    "nanosleep",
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
    "stat",
    "strerror",
    "sysctl",
    "sysctlbyname",
    "unsetenv",
    "usleep",
    "write",
}

PRIVATE_RUNTIME = {
    "notify_is_valid_token",
    "xpc_date_create_from_current",
}

EXPECTED_CGO_LDFLAGS = [
    "-framework",
    "CoreFoundation",
    "-framework",
    "Foundation",
    "-framework",
    "IOKit",
    "-lIOReport",
]

EXPECTED_LIBRARIES = {
    "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
    "/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation",
    "/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit",
    "/usr/lib/libIOReport.dylib",
    "/usr/lib/libobjc.A.dylib",
    "/usr/lib/libSystem.B.dylib",
}

# otool -Iv omits these two non-stub runtime references on the pinned linker;
# nm -u and the exact policy still inventory both. Any different delta fails.
EXPECTED_NM_ONLY_FROM_NON_STUB_REFERENCES = {
    "OBJC_CLASS_$_NSProcessInfo",
    "__CFConstantStringClassReference",
}

FORBIDDEN_STRING_PATTERNS = {
    "cf_preferences_write": r"CFPreferencesSet|CFPreferencesSynchronize",
    "fabricated_cf_private_write": r"CF[A-Za-z0-9_]*Private[A-Za-z0-9_]*Write",
    "fabricated_objc_private_write": r"objc_[A-Za-z0-9_]*Private[A-Za-z0-9_]*Write",
    "smc_or_iokit_write": r"SMCWrite|SMCSet|IOConnectCall(?:Scalar|Struct)Method|#KEY|READ_INDEX",
    "screen_capture": r"CGDisplayStream|CGPreflightScreenCaptureAccess|CGRequestScreenCaptureAccess|Screen Recording",
    "workload_or_pmu": r"kperf|kpep|kpc_|calibrat|bgCalibration|DRAM BW",
    "subprocess_helpers": r"/bin/(?:sh|bash|zsh)|ioreg|ifconfig|networksetup|system_profiler|rdma_ctl|ibv_devinfo",
}

SOURCE_SUFFIXES = {".go", ".c", ".h", ".m"}
SOURCE_ROOTS = ("cmd/mactop-psx-telemetry", "internal/psxtelemetry")


def _decision_table() -> dict[str, Decision]:
    table: dict[str, Decision] = {}

    def add(symbols: Iterable[str], decision: Decision) -> None:
        for symbol in symbols:
            if symbol in table:
                raise RuntimeError(f"duplicate policy symbol: {symbol}")
            table[symbol] = decision

    add(
        COREFOUNDATION_READ,
        Decision(
            "PUBLIC",
            "READ_OR_OWNERSHIP",
            "Decode or release only allowlisted native values",
            "ALLOWLISTED_NATIVE_FIELDS_ONLY",
            "Owning allowlisted domain returns null plus a stable reason",
            "TECHNICALLY_ALLOWED_EXPLICIT_PUBLIC_HELPER",
            "NO_R3_EXCEPTION_REQUIRED",
            "DIRECT_PROVIDER_CALL",
            "CoreFoundation",
            source_required=True,
        ),
    )
    add(
        COREFOUNDATION_LOCAL_MUTATION,
        Decision(
            "PUBLIC",
            "LOCAL_MEMORY_WRITE",
            "Construct an ephemeral in-process IOReport channel filter",
            "frequency_activity;power_w.cpu;power_w.gpu",
            "Initialization fails closed; no host state is written",
            "TECHNICALLY_ALLOWED_EPHEMERAL_FILTER_ONLY",
            "NO_R3_EXCEPTION_REQUIRED",
            "DIRECT_PROVIDER_CALL_NO_EXTERNAL_WRITE",
            "CoreFoundation",
            source_required=True,
        ),
    )
    add(
        COREFOUNDATION_RUNTIME,
        Decision(
            "PUBLIC",
            "RUNTIME_CONSTANT",
            "CoreFoundation constant/runtime support",
            "NONE",
            "Framework/runtime initialization failure only",
            "RUNTIME_ONLY_EXPLICITLY_ALLOWLISTED",
            "NO_R3_EXCEPTION_REQUIRED",
            "FRAMEWORK_RUNTIME",
            "CoreFoundation",
        ),
    )
    add(
        IOREPORT_PRIVATE_READS,
        Decision(
            "PRIVATE",
            "READ",
            "Minimal IOReport channel selection, delta sampling, and decoding",
            "cpu.*;gpu.*;power_w.cpu;power_w.gpu",
            "Affected fields are null with SOURCE_UNAVAILABLE, READ_FAILED, or NO_DATA",
            "TECHNICALLY_ISOLATED_READ_ONLY_PRIVATE_API",
            "REQUIRES_R3_POLICY",
            "DIRECT_PROVIDER_CALL",
            "libIOReport",
            source_required=True,
        ),
    )
    add(
        IOPS_PUBLIC_READS,
        Decision(
            "PUBLIC",
            "READ",
            "Read aggregate battery presence, percentage, and power-source type",
            "battery.present;battery.percent;battery.source",
            "Battery fields are null/unavailable with stable reasons",
            "TECHNICALLY_ALLOWED_EXPLICIT_PUBLIC_READ",
            "NO_R3_EXCEPTION_REQUIRED",
            "DIRECT_PROVIDER_CALL",
            "IOKit",
            source_required=True,
        ),
    )
    add(
        IOREGISTRY_PUBLIC_READS,
        Decision(
            "PUBLIC",
            "READ_OR_OWNERSHIP",
            "Read exact frequency-table properties and release iterator objects",
            "cpu.*_freq_mhz;gpu.freq_mhz",
            "Frequency remains null with SOURCE_UNAVAILABLE or NO_DATA",
            "TECHNICALLY_ALLOWED_EXPLICIT_PUBLIC_READ",
            "NO_R3_EXCEPTION_REQUIRED",
            "DIRECT_PROVIDER_CALL",
            "IOKit",
            source_required=True,
        ),
    )
    add(
        FOUNDATION_PUBLIC,
        Decision(
            "PUBLIC",
            "READ",
            "Documented NSProcessInfo thermalState read",
            "thermal.state",
            "thermal.state is unavailable with READ_FAILED",
            "TECHNICALLY_ALLOWED_DOCUMENTED_PUBLIC_READ",
            "NO_R3_EXCEPTION_REQUIRED",
            "DIRECT_PROVIDER_CALL",
            "Foundation",
            source_token="NSProcessInfo",
            source_required=True,
        ),
    )
    add(
        OBJC_PUBLIC_RUNTIME,
        Decision(
            "PUBLIC",
            "RUNTIME",
            "Objective-C dispatch/autorelease support for documented thermalState",
            "thermal.state",
            "Owning public read fails closed",
            "RUNTIME_ONLY_EXPLICITLY_ALLOWLISTED",
            "NO_R3_EXCEPTION_REQUIRED",
            "FRAMEWORK_RUNTIME",
            "Foundation;libobjc",
        ),
    )
    add(
        DIRECT_LOCAL_HELPERS,
        Decision(
            "PUBLIC",
            "LOCAL_COMPUTE",
            "Decode allowlisted state names/units or measure the sample interval",
            "cpu.*;gpu.*;power_w.cpu;power_w.gpu",
            "Invalid input yields null/NO_DATA without fallback",
            "TECHNICALLY_ALLOWED_LOCAL_COMPUTE",
            "NO_R3_EXCEPTION_REQUIRED",
            "DIRECT_PROVIDER_CALL",
            "libSystem",
            source_required=True,
        ),
    )
    add(
        PUBLIC_RUNTIME,
        Decision(
            "PUBLIC",
            "RUNTIME",
            "Pinned Go/cgo/Foundation runtime support; no provider-source caller",
            "NONE",
            "Process/runtime failure only; never enables a metric fallback",
            "RUNTIME_ONLY_NO_PROVIDER_CALLER",
            "NO_R3_EXCEPTION_REQUIRED",
            "RUNTIME_ONLY_NOT_PROVIDER_CALL_GRAPH",
            "libSystem;Foundation",
        ),
    )
    add(
        PRIVATE_RUNTIME,
        Decision(
            "PRIVATE",
            "RUNTIME",
            "Unavoidable pinned Foundation runtime dependency; no provider-source caller",
            "NONE",
            "Framework/runtime failure only; never enables a metric fallback",
            "RUNTIME_PRIVATE_DEPENDENCY_ISOLATED",
            "REQUIRES_R3_POLICY",
            "RUNTIME_ONLY_NOT_PROVIDER_CALL_GRAPH",
            "Foundation",
        ),
    )
    return table


DECISIONS = _decision_table()


def normalize_symbol(raw: str) -> str:
    raw = raw.strip()
    return raw[1:] if raw.startswith("_") else raw


def command_output(args: list[str]) -> str:
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)


def undefined_symbols(binary: Path) -> tuple[set[str], str]:
    output = command_output(["nm", "-u", str(binary)])
    symbols = {
        normalize_symbol(line.split()[-1])
        for line in output.splitlines()
        if line.strip()
    }
    return symbols, output


def indirect_symbols(binary: Path) -> tuple[set[str], str]:
    output = command_output(["otool", "-Iv", str(binary)])
    symbols: set[str] = set()
    for line in output.splitlines():
        match = re.search(r"\s\d+\s+(_\S+)\s*$", line)
        if match:
            symbols.add(normalize_symbol(match.group(1)))
    return symbols, output


def linked_libraries(binary: Path) -> tuple[set[str], str]:
    output = command_output(["otool", "-L", str(binary)])
    libraries = {
        line.strip().split(" ", 1)[0]
        for line in output.splitlines()[1:]
        if line.startswith(("\t", " ")) and line.strip()
    }
    return libraries, output


def binary_strings(binary: Path) -> tuple[list[str], str]:
    output = command_output(["strings", "-a", str(binary)])
    return output.splitlines(), output


def go_symbol_table(binary: Path) -> str:
    go = str(Path(sys.executable).parent / "go") if False else "go"
    return command_output([go, "tool", "nm", str(binary)])


def source_files(root: Path) -> list[Path]:
    files: list[Path] = []
    for relative in SOURCE_ROOTS:
        base = root / relative
        files.extend(
            path
            for path in base.rglob("*")
            if path.is_file() and path.suffix in SOURCE_SUFFIXES
        )
    return sorted(files)


def source_ranges(root: Path, token: str) -> list[str]:
    pattern = re.compile(rf"(?<![A-Za-z0-9_]){re.escape(token)}(?![A-Za-z0-9_])")
    ranges: list[str] = []
    for path in source_files(root):
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if pattern.search(line):
                ranges.append(f"{path.relative_to(root)}:{number}")
    return ranges


def cgo_ldflags(root: Path) -> tuple[list[str], list[str]]:
    locations: list[str] = []
    tokens: list[str] = []
    for path in source_files(root):
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            match = re.match(r"\s*#cgo\s+LDFLAGS:\s*(.+)$", line)
            if match:
                locations.append(f"{path.relative_to(root)}:{number}")
                tokens.extend(shlex.split(match.group(1)))
    return tokens, locations


def declared_private_symbols(root: Path) -> tuple[set[str], dict[str, list[str]]]:
    symbols: set[str] = set()
    locations: dict[str, list[str]] = {}
    for path in source_files(root):
        lines = path.read_text(encoding="utf-8").splitlines()
        for number, line in enumerate(lines, 1):
            if "extern" not in line:
                continue
            # Declarations may wrap; inspect the declaration and two continuations.
            window = " ".join(lines[number - 1 : min(number + 2, len(lines))])
            for symbol in re.findall(r"\b(IOReport[A-Za-z0-9_]+)\s*\(", window):
                symbols.add(symbol)
                locations.setdefault(symbol, []).append(
                    f"{path.relative_to(root)}:{number}"
                )
    return symbols, locations


def sha256_text(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def canonical_surface_output(value: str, binary: Path) -> str:
    """Remove the caller-chosen artifact path before hashing tool output."""
    return value.replace(str(binary), "<BINARY>")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def classify_symbol(symbol: str) -> Decision | None:
    """Exact lookup used by production and adversarial tests."""
    return DECISIONS.get(symbol)


def audit_symbol_set(symbols: set[str]) -> tuple[set[str], set[str]]:
    allowed = set(DECISIONS)
    return symbols - allowed, allowed - symbols


def validate_runtime_call_guards(go_nm: str) -> dict[str, str]:
    guards = {
        "subprocess": r"(?:os/exec|syscall\.Exec(?:[^a-z]|$)|os\.StartProcess|forkExec)",
        "filesystem_mutation": r"os\.(?:Create|OpenFile|WriteFile|Mkdir|MkdirAll|Rename|Remove|Chmod|Chown)",
        "network": r"(?:net/http|net\.Dial|syscall\.Socket)",
        "provider_worker": r"psxtelemetry.*pthread_create|mactop-psx-telemetry.*pthread_create",
    }
    results: dict[str, str] = {}
    for name, pattern in guards.items():
        if re.search(pattern, go_nm, re.IGNORECASE | re.MULTILINE):
            raise ValueError(f"reachable forbidden Go call guard failed: {name}")
        results[name] = "ABSENT"
    return results


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("output_csv", type=Path)
    parser.add_argument("surfaces_json", type=Path)
    parser.add_argument("--source-root", type=Path, default=Path.cwd())
    args = parser.parse_args()

    binary = args.binary.resolve()
    root = args.source_root.resolve()
    if not binary.is_file():
        print(f"binary not found: {binary}", file=sys.stderr)
        return 2

    try:
        nm_symbols, nm_output = undefined_symbols(binary)
        otool_symbols, indirect_output = indirect_symbols(binary)
        libraries, library_output = linked_libraries(binary)
        strings_lines, strings_output = binary_strings(binary)
        go_nm_output = go_symbol_table(binary)
        flags, flag_locations = cgo_ldflags(root)
        declarations, declaration_locations = declared_private_symbols(root)

        unknown, missing = audit_symbol_set(nm_symbols)
        if unknown or missing:
            raise ValueError(
                f"explicit symbol allowlist mismatch: UNDETERMINED={len(unknown)} "
                f"unknown={sorted(unknown)} missing={sorted(missing)}"
            )
        nm_only = nm_symbols - otool_symbols
        otool_only = otool_symbols - nm_symbols
        if nm_only != EXPECTED_NM_ONLY_FROM_NON_STUB_REFERENCES or otool_only:
            raise ValueError(
                "nm/otool inventory mismatch: "
                f"nm_only={sorted(nm_only)} "
                f"otool_only={sorted(otool_only)}"
            )
        if declarations != IOREPORT_PRIVATE_READS:
            raise ValueError(
                "private declaration mismatch: "
                f"unknown={sorted(declarations - IOREPORT_PRIVATE_READS)} "
                f"missing={sorted(IOREPORT_PRIVATE_READS - declarations)}"
            )
        if flags != EXPECTED_CGO_LDFLAGS:
            raise ValueError(f"cgo LDFLAGS mismatch: {flags!r}")
        if libraries != EXPECTED_LIBRARIES:
            raise ValueError(
                "linked-library mismatch: "
                f"unknown={sorted(libraries - EXPECTED_LIBRARIES)} "
                f"missing={sorted(EXPECTED_LIBRARIES - libraries)}"
            )

        string_hits: dict[str, list[str]] = {}
        strings_blob = "\n".join(strings_lines)
        for name, pattern in FORBIDDEN_STRING_PATTERNS.items():
            hits = sorted({line for line in strings_lines if re.search(pattern, line, re.IGNORECASE)})
            string_hits[name] = hits
            if hits:
                raise ValueError(f"forbidden binary string surface {name}: {hits[:5]}")

        call_guards = validate_runtime_call_guards(go_nm_output)
        rows: list[dict[str, object]] = []
        for symbol in sorted(nm_symbols):
            decision = DECISIONS[symbol]
            token = decision.source_token or symbol
            locations = source_ranges(root, token) if decision.source_required else []
            if decision.source_required and not locations:
                raise ValueError(f"missing exact source range for {symbol} (token {token})")
            in_strings = any(symbol in line or f"_{symbol}" in line for line in strings_lines)
            rows.append(
                {
                    "symbol": symbol,
                    "observed_nm_u": "YES",
                    "observed_otool_iv": "YES" if symbol in otool_symbols else "NON_STUB_NM_ONLY",
                    "observed_declaration": "YES" if symbol in declarations else "NO",
                    "observed_strings": "YES" if in_strings else "NO",
                    "classification": decision.classification,
                    "access": decision.access,
                    "purpose": decision.purpose,
                    "field_mapping": decision.field_mapping,
                    "source_ranges": ";".join(locations) if locations else "NONE",
                    "linked_library": decision.linked_library,
                    "failure_mode": decision.failure_mode,
                    "technical_disposition": decision.technical_disposition,
                    "policy_decision": decision.policy_decision,
                    "reachability": decision.reachability,
                    "call_evidence": (
                        "EXACT_SOURCE_RANGE_AND_BINARY_IMPORT"
                        if decision.source_required
                        else "BINARY_IMPORT_ONLY_WITH_GO_CALL_GUARDS"
                    ),
                }
            )

        args.output_csv.parent.mkdir(parents=True, exist_ok=True)
        columns = list(rows[0])
        with args.output_csv.open("w", encoding="utf-8", newline="") as handle:
            writer = csv.DictWriter(handle, fieldnames=columns, lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)

        private_policy = sorted(
            symbol
            for symbol, decision in DECISIONS.items()
            if decision.policy_decision == "REQUIRES_R3_POLICY"
        )
        surfaces = {
            "schema_version": "psx349.api-surfaces.v2",
            "binary": {
                "sha256": sha256_file(binary),
                "nm_u_count": len(nm_symbols),
                "otool_iv_count": len(otool_symbols),
            },
            "reconciliation": {
                "explicit_policy_symbols": len(DECISIONS),
                "undetermined": 0,
                "nm_otool_reconciled": True,
                "nm_only_expected_non_stub_references": sorted(nm_only),
                "declarations_equal_private_direct_allowlist": True,
                "cgo_flags_exact": True,
                "linked_libraries_exact": True,
                "forbidden_string_hits": 0,
                "go_call_guards": call_guards,
            },
            "declarations": {
                "symbols": sorted(declarations),
                "locations": declaration_locations,
            },
            "cgo_ldflags": {"tokens": flags, "locations": flag_locations},
            "linked_libraries": sorted(libraries),
            "strings_scan": {
                "line_count": len(strings_lines),
                "forbidden_patterns": FORBIDDEN_STRING_PATTERNS,
                "hits": string_hits,
            },
            "required_policy_review": private_policy,
            "raw_surface_sha256": {
                "nm_u": sha256_text(canonical_surface_output(nm_output, binary)),
                "otool_Iv": sha256_text(canonical_surface_output(indirect_output, binary)),
                "otool_L": sha256_text(canonical_surface_output(library_output, binary)),
                "strings": sha256_text(canonical_surface_output(strings_output, binary)),
                "go_tool_nm": sha256_text(canonical_surface_output(go_nm_output, binary)),
            },
            "technical_disposition": (
                "STATIC_RECONCILED_UNDETERMINED_0; "
                "PRIVATE_IOREPORT_AND_PRIVATE_FOUNDATION_RUNTIME_REMAIN_REQUIRES_R3_POLICY"
            ),
        }
        args.surfaces_json.parent.mkdir(parents=True, exist_ok=True)
        args.surfaces_json.write_text(
            json.dumps(surfaces, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1

    print(f"SYMBOLS={len(rows)}")
    print("SURFACES=declarations,cgo_ldflags,nm_u,otool_Iv,otool_L,strings,source_ranges,go_call_guards")
    print("UNDETERMINED=0")
    print(f"REQUIRES_R3_POLICY={len(private_policy)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
