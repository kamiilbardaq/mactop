// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package psxtelemetry

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestParseCLIAllowlist(t *testing.T) {
	config, err := ParseCLI([]string{"--count", "901", "--interval-ms=1000", "--format", "jsonl"})
	if err != nil {
		t.Fatalf("ParseCLI failed: %v", err)
	}
	want := CLIConfig{Count: 901, IntervalMS: 1000, Format: "jsonl"}
	if !reflect.DeepEqual(config, want) {
		t.Fatalf("config = %#v, want %#v", config, want)
	}

	version, err := ParseCLI([]string{"--version"})
	if err != nil || !version.Version {
		t.Fatalf("version parse = %#v, %v", version, err)
	}
}

func TestParseCLIRejectsUnknownOrUnsafeSurface(t *testing.T) {
	cases := [][]string{
		{"--headless"},
		{"--output", "result.json"},
		{"--config", "config.toml"},
		{"--debug"},
		{"--listen", ":9090"},
		{"--count", "1", "--interval-ms", "100", "--format", "jsonl", "path"},
		{"--count", "1", "--count", "2", "--interval-ms", "100", "--format", "jsonl"},
		{"--count", "0", "--interval-ms", "100", "--format", "jsonl"},
		{"--count", "10001", "--interval-ms", "100", "--format", "jsonl"},
		{"--count", "1", "--interval-ms", "0", "--format", "jsonl"},
		{"--count", "1", "--interval-ms", "60001", "--format", "jsonl"},
		{"--count", "1", "--interval-ms", "100", "--format", "json"},
		{"--version", "--count", "1"},
	}
	for _, args := range cases {
		if _, err := ParseCLI(args); err == nil {
			t.Errorf("ParseCLI(%q) unexpectedly succeeded", args)
		}
	}
}

func TestStreamExactCountAndJSONL(t *testing.T) {
	sampler := &sequenceSampler{metrics: []RawMetrics{
		completeMetrics(),
		UnavailableMetrics(ReasonReadFailed),
		completeMetrics(),
	}}
	clock := &sequenceClock{times: []time.Time{
		time.Unix(100, 100_000_000),
		time.Unix(100, 200_000_000),
		time.Unix(100, 300_000_000),
	}}
	var output bytes.Buffer
	config := CLIConfig{Count: 3, IntervalMS: 100, Format: "jsonl"}
	if err := Stream(context.Background(), config, &output, sampler, clock); err != nil {
		t.Fatalf("Stream failed: %v", err)
	}

	lines := strings.Split(strings.TrimSuffix(output.String(), "\n"), "\n")
	if len(lines) != config.Count {
		t.Fatalf("line count = %d, want %d", len(lines), config.Count)
	}
	for index, line := range lines {
		var sample TelemetrySample
		decoder := json.NewDecoder(strings.NewReader(line))
		decoder.DisallowUnknownFields()
		if err := decoder.Decode(&sample); err != nil {
			t.Fatalf("line %d is not exact JSON: %v", index+1, err)
		}
		if sample.SampleIndex != index+1 {
			t.Errorf("sample index = %d, want %d", sample.SampleIndex, index+1)
		}
	}
}

func TestMainVersionDoesNotOpenNativeSession(t *testing.T) {
	var stdout, stderr bytes.Buffer
	called := false
	exit := Main(context.Background(), []string{"--version"}, &stdout, &stderr, func() (NativeSession, error) {
		called = true
		return nil, errors.New("must not be called")
	})
	if exit != ExitOK || called || stderr.Len() != 0 {
		t.Fatalf("exit=%d called=%v stderr=%q", exit, called, stderr.String())
	}
	if !strings.HasPrefix(stdout.String(), "mactop-psx-telemetry ") {
		t.Fatalf("unexpected version output: %q", stdout.String())
	}
}

func TestMainUnknownFlagFailsBeforeNativeSession(t *testing.T) {
	var stdout, stderr bytes.Buffer
	called := false
	exit := Main(context.Background(), []string{"--output", "result.json"}, &stdout, &stderr, func() (NativeSession, error) {
		called = true
		return nil, errors.New("must not be called")
	})
	if exit != ExitUsage || called || stdout.Len() != 0 {
		t.Fatalf("exit=%d called=%v stdout=%q", exit, called, stdout.String())
	}
	if !strings.Contains(stderr.String(), "unknown flag") {
		t.Fatalf("stderr = %q", stderr.String())
	}
}

func TestMainNativeInitializationFailureIsSanitized(t *testing.T) {
	var stdout, stderr bytes.Buffer
	exit := Main(context.Background(), []string{"--count", "1", "--interval-ms", "100", "--format", "jsonl"}, &stdout, &stderr, func() (NativeSession, error) {
		return nil, errors.New("sensitive native implementation detail")
	})
	if exit != ExitRuntime || stdout.Len() != 0 {
		t.Fatalf("exit=%d stdout=%q", exit, stdout.String())
	}
	if stderr.String() != "error: native source initialization failed\n" {
		t.Fatalf("stderr = %q", stderr.String())
	}
}

func TestMainInterruptionReturnsStableExit(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	session := &mockNativeSession{}
	var stdout, stderr bytes.Buffer
	exit := Main(ctx, []string{"--count", "1", "--interval-ms", "100", "--format", "jsonl"}, &stdout, &stderr, func() (NativeSession, error) {
		return session, nil
	})
	if exit != ExitInterrupted {
		t.Fatalf("exit = %d, want %d", exit, ExitInterrupted)
	}
	if stdout.Len() != 0 || !strings.Contains(stderr.String(), "interrupted") {
		t.Fatalf("stdout=%q stderr=%q", stdout.String(), stderr.String())
	}
	if session.abortCalls != 1 || session.closeCalls != 1 {
		t.Fatalf("abort=%d close=%d", session.abortCalls, session.closeCalls)
	}
}

type sequenceSampler struct {
	metrics []RawMetrics
	index   int
}

func (sampler *sequenceSampler) Collect(context.Context, time.Duration) (RawMetrics, error) {
	if sampler.index >= len(sampler.metrics) {
		return RawMetrics{}, errors.New("unexpected collection")
	}
	metric := sampler.metrics[sampler.index]
	sampler.index++
	return metric, nil
}

type sequenceClock struct {
	times []time.Time
	index int
}

func (clock *sequenceClock) Now() time.Time {
	value := clock.times[clock.index]
	clock.index++
	return value
}

func floatPointer(value float64) *float64 { return &value }
func intPointer(value int) *int           { return &value }
func stringPointer(value string) *string  { return &value }

func completeMetrics() RawMetrics {
	return RawMetrics{
		EClusterFreqMHz:   FloatReading{Value: floatPointer(900)},
		EClusterActivePct: FloatReading{Value: floatPointer(10)},
		PClusterFreqMHz:   FloatReading{Value: floatPointer(3200)},
		PClusterActivePct: FloatReading{Value: floatPointer(20)},
		SClusterFreqMHz:   FloatReading{Value: floatPointer(4100)},
		SClusterActivePct: FloatReading{Value: floatPointer(30)},
		GPUFreqMHz:        FloatReading{Value: floatPointer(1200)},
		GPUActivePct:      FloatReading{Value: floatPointer(40)},
		ThermalState:      StringReading{Value: stringPointer("nominal")},
		CPUTempC:          FloatReading{Value: floatPointer(50)},
		GPUTempC:          FloatReading{Value: floatPointer(51)},
		SoCTempC:          FloatReading{Value: floatPointer(52)},
		CPUPowerW:         FloatReading{Value: floatPointer(5)},
		GPUPowerW:         FloatReading{Value: floatPointer(3)},
		SystemPowerW:      FloatReading{Value: floatPointer(2)},
		TotalPowerW:       FloatReading{Value: floatPointer(10)},
		BatteryPresent:    BoolReading{Value: true, Known: true},
		BatteryPercent:    IntReading{Value: intPointer(75)},
		BatterySource:     StringReading{Value: stringPointer("battery")},
	}
}
