// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package psxtelemetry

import (
	"encoding/json"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"
)

func TestExactRecursiveSchema(t *testing.T) {
	raw := completeMetrics()
	raw.EClusterFreqMHz = FloatReading{Reason: ReasonNotSupported}
	sample := NewTelemetrySample(1, time.Unix(0, 0), 0, raw)
	encoded, err := json.Marshal(sample)
	if err != nil {
		t.Fatal(err)
	}
	var document any
	if err := json.Unmarshal(encoded, &document); err != nil {
		t.Fatal(err)
	}
	want := map[string]any{
		"schema_version":       nil,
		"sample_index":         nil,
		"timestamp_utc":        nil,
		"monotonic_elapsed_ms": nil,
		"cpu": map[string]any{
			"e_cluster_freq_mhz":   nil,
			"e_cluster_active_pct": nil,
			"p_cluster_freq_mhz":   nil,
			"p_cluster_active_pct": nil,
			"s_cluster_freq_mhz":   nil,
			"s_cluster_active_pct": nil,
		},
		"gpu": map[string]any{"freq_mhz": nil, "active_pct": nil},
		"thermal": map[string]any{
			"state":      nil,
			"cpu_temp_c": nil,
			"gpu_temp_c": nil,
			"soc_temp_c": nil,
		},
		"power_w":     map[string]any{"cpu": nil, "gpu": nil, "system": nil, "total": nil},
		"battery":     map[string]any{"present": nil, "percent": nil, "source": nil},
		"unavailable": []any{map[string]any{"field": nil, "reason": nil}},
	}
	assertSchemaShape(t, "$", document, want)
}

func TestDenylistedFieldsAreAbsent(t *testing.T) {
	encoded, err := json.Marshal(NewTelemetrySample(1, time.Unix(0, 0), 0, completeMetrics()))
	if err != nil {
		t.Fatal(err)
	}
	var document any
	if err := json.Unmarshal(encoded, &document); err != nil {
		t.Fatal(err)
	}
	denylist := map[string]bool{
		"process": true, "pid": true, "command": true, "argv": true,
		"volume": true, "network": true, "thunderbolt": true, "rdma": true,
		"uuid": true, "guid": true, "hostname": true, "serial": true,
		"path": true, "display_fps": true, "memory": true, "disk": true,
		"fan": true, "fans": true,
	}
	walkKeys(t, document, denylist)
}

func TestUnavailableFieldsAreNullWithStableReason(t *testing.T) {
	raw := completeMetrics()
	raw.EClusterFreqMHz = FloatReading{Reason: ReasonNotSupported}
	sample := NewTelemetrySample(1, time.Unix(0, 0), 0, raw)
	if sample.CPU.EClusterFreqMHz != nil {
		t.Fatal("unavailable field must be null")
	}
	found := false
	for _, unavailable := range sample.Unavailable {
		if unavailable.Field == "cpu.e_cluster_freq_mhz" {
			found = true
			if unavailable.Reason != ReasonNotSupported {
				t.Fatalf("reason = %s", unavailable.Reason)
			}
		}
	}
	if !found {
		t.Fatal("missing unavailable reason")
	}
}

func TestTimestampUTCAndMonotonicElapsed(t *testing.T) {
	zone := time.FixedZone("test", 8*60*60)
	timestamp := time.Date(2026, 8, 14, 12, 34, 56, 123, zone)
	sample := NewTelemetrySample(7, timestamp, 1500*time.Millisecond, completeMetrics())
	if sample.TimestampUTC != "2026-08-14T04:34:56.000000123Z" {
		t.Fatalf("timestamp = %q", sample.TimestampUTC)
	}
	if sample.MonotonicElapsedMS != 1500 {
		t.Fatalf("elapsed = %d", sample.MonotonicElapsedMS)
	}
}

func assertSchemaShape(t *testing.T, path string, actual, expected any) {
	t.Helper()
	switch want := expected.(type) {
	case map[string]any:
		got, ok := actual.(map[string]any)
		if !ok {
			t.Fatalf("%s type = %T, want object", path, actual)
		}
		if !reflect.DeepEqual(sortedKeys(got), sortedKeys(want)) {
			t.Fatalf("%s keys = %v, want %v", path, sortedKeys(got), sortedKeys(want))
		}
		for key, child := range want {
			assertSchemaShape(t, path+"."+key, got[key], child)
		}
	case []any:
		got, ok := actual.([]any)
		if !ok {
			t.Fatalf("%s type = %T, want array", path, actual)
		}
		if len(want) > 0 && len(got) > 0 {
			assertSchemaShape(t, path+"[]", got[0], want[0])
		}
	case nil:
		return
	default:
		t.Fatalf("unsupported schema fixture type %T", expected)
	}
}

func sortedKeys(values map[string]any) []string {
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}

func walkKeys(t *testing.T, value any, denylist map[string]bool) {
	t.Helper()
	switch typed := value.(type) {
	case map[string]any:
		for key, child := range typed {
			if denylist[strings.ToLower(key)] {
				t.Errorf("denylisted key %q present", key)
			}
			walkKeys(t, child, denylist)
		}
	case []any:
		for _, child := range typed {
			walkKeys(t, child, denylist)
		}
	}
}
