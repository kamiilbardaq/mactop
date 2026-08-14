// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package psxtelemetry

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"
)

func TestCollectorInterruptionAbortsWindow(t *testing.T) {
	session := &mockNativeSession{}
	waiter := &mockWaiter{err: context.Canceled}
	collector := NewCollector(session, waiter)
	_, err := collector.Collect(context.Background(), time.Second)
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("error = %v, want context.Canceled", err)
	}
	want := []string{"frequency_activity_power.begin", "frequency_activity_power.abort"}
	if !reflect.DeepEqual(session.ledger, want) {
		t.Fatalf("call ledger = %v, want %v", session.ledger, want)
	}
}

func TestCollectorDomainFailuresReturnNullReasons(t *testing.T) {
	session := &mockNativeSession{
		finishErr:      errors.New("window failed"),
		thermalErr:     errors.New("thermal failed"),
		temperatureErr: errors.New("temperature failed"),
		batteryErr:     errors.New("battery failed"),
	}
	collector := NewCollector(session, &mockWaiter{})
	raw, err := collector.Collect(context.Background(), time.Second)
	if err != nil {
		t.Fatalf("Collect failed: %v", err)
	}
	sample := NewTelemetrySample(1, time.Unix(0, 0), time.Second, raw)
	if sample.CPU.PClusterFreqMHz != nil || sample.GPU.ActivePct != nil || sample.PowerW.Total != nil || sample.Battery.Present != nil {
		t.Fatal("domain failure must not zero-fill fields")
	}
	if len(sample.Unavailable) != 19 {
		t.Fatalf("unavailable entries = %d, want 19", len(sample.Unavailable))
	}
	for _, unavailable := range sample.Unavailable {
		if unavailable.Reason != ReasonReadFailed {
			t.Errorf("%s reason = %s", unavailable.Field, unavailable.Reason)
		}
	}
}

func TestCollectorBeginFailureDoesNotInvokeFinishOrFallback(t *testing.T) {
	session := completeMockNativeSession()
	session.beginErr = errors.New("source missing")
	collector := NewCollector(session, &mockWaiter{})
	raw, err := collector.Collect(context.Background(), time.Second)
	if err != nil {
		t.Fatalf("Collect failed: %v", err)
	}
	want := []string{
		"frequency_activity_power.begin",
		"frequency_activity_power.abort",
		"thermal.read",
		"aggregate_temperature.read",
		"battery.read",
	}
	if !reflect.DeepEqual(session.ledger, want) {
		t.Fatalf("call ledger = %v, want %v", session.ledger, want)
	}
	if raw.CPUPowerW.Value != nil || raw.CPUPowerW.Reason != ReasonReadFailed {
		t.Fatalf("unexpected power reading: %#v", raw.CPUPowerW)
	}
	if raw.ThermalState.Value == nil || raw.BatteryPercent.Value == nil {
		t.Fatal("independent allowlisted domains must remain readable")
	}
}

func TestCollectorCallsOnlyAllowlistedNativeDomains(t *testing.T) {
	session := completeMockNativeSession()
	collector := NewCollector(session, &mockWaiter{})
	if _, err := collector.Collect(context.Background(), time.Second); err != nil {
		t.Fatalf("Collect failed: %v", err)
	}

	want := []string{
		"frequency_activity_power.begin",
		"frequency_activity_power.finish",
		"thermal.read",
		"aggregate_temperature.read",
		"battery.read",
	}
	if !reflect.DeepEqual(session.ledger, want) {
		t.Fatalf("call ledger = %v, want %v", session.ledger, want)
	}
	if session.adversarialCalls != 0 {
		t.Fatalf("non-allowlisted collector calls = %d, want 0", session.adversarialCalls)
	}

	// The interface itself is the fail-closed seam. A fabricated broad method on
	// the mock is not part of NativeSession and therefore cannot be called by the
	// collector.
	wantMethods := []string{
		"AbortFrequencyActivityPower",
		"BeginFrequencyActivityPower",
		"Close",
		"FinishFrequencyActivityPower",
		"ReadAggregateTemperatures",
		"ReadBattery",
		"ReadThermalState",
	}
	typeOfInterface := reflect.TypeOf((*NativeSession)(nil)).Elem()
	gotMethods := make([]string, 0, typeOfInterface.NumMethod())
	for index := 0; index < typeOfInterface.NumMethod(); index++ {
		gotMethods = append(gotMethods, typeOfInterface.Method(index).Name)
	}
	if !reflect.DeepEqual(gotMethods, wantMethods) {
		t.Fatalf("NativeSession methods = %v, want %v", gotMethods, wantMethods)
	}
}

type mockNativeSession struct {
	beginErr         error
	finishErr        error
	thermalErr       error
	temperatureErr   error
	batteryErr       error
	frequency        FrequencyActivityMetrics
	power            PowerMetrics
	thermal          StringReading
	temperatures     AggregateTemperatureMetrics
	battery          BatteryMetrics
	ledger           []string
	abortCalls       int
	closeCalls       int
	adversarialCalls int
}

func (session *mockNativeSession) record(call string) { session.ledger = append(session.ledger, call) }

func (session *mockNativeSession) BeginFrequencyActivityPower() error {
	session.record("frequency_activity_power.begin")
	return session.beginErr
}

func (session *mockNativeSession) FinishFrequencyActivityPower() (FrequencyActivityMetrics, PowerMetrics, error) {
	session.record("frequency_activity_power.finish")
	return session.frequency, session.power, session.finishErr
}

func (session *mockNativeSession) ReadThermalState() (StringReading, error) {
	session.record("thermal.read")
	return session.thermal, session.thermalErr
}

func (session *mockNativeSession) ReadAggregateTemperatures() (AggregateTemperatureMetrics, error) {
	session.record("aggregate_temperature.read")
	return session.temperatures, session.temperatureErr
}

func (session *mockNativeSession) ReadBattery() (BatteryMetrics, error) {
	session.record("battery.read")
	return session.battery, session.batteryErr
}

func (session *mockNativeSession) AbortFrequencyActivityPower() {
	session.record("frequency_activity_power.abort")
	session.abortCalls++
}

func (session *mockNativeSession) Close() error {
	session.record("session.close")
	session.closeCalls++
	return nil
}

// ReadProcesses is an adversarial broad collector surface. It deliberately is
// not part of NativeSession; the ledger test proves orchestration never calls it.
func (session *mockNativeSession) ReadProcesses() {
	session.adversarialCalls++
}

func completeMockNativeSession() *mockNativeSession {
	raw := completeMetrics()
	return &mockNativeSession{
		frequency: FrequencyActivityMetrics{
			EClusterFreqMHz: raw.EClusterFreqMHz, EClusterActivePct: raw.EClusterActivePct,
			PClusterFreqMHz: raw.PClusterFreqMHz, PClusterActivePct: raw.PClusterActivePct,
			SClusterFreqMHz: raw.SClusterFreqMHz, SClusterActivePct: raw.SClusterActivePct,
			GPUFreqMHz: raw.GPUFreqMHz, GPUActivePct: raw.GPUActivePct,
		},
		power: PowerMetrics{
			CPU: raw.CPUPowerW, GPU: raw.GPUPowerW, System: raw.SystemPowerW, Total: raw.TotalPowerW,
		},
		thermal:      raw.ThermalState,
		temperatures: AggregateTemperatureMetrics{CPU: raw.CPUTempC, GPU: raw.GPUTempC, SoC: raw.SoCTempC},
		battery:      BatteryMetrics{Present: raw.BatteryPresent, Percent: raw.BatteryPercent, Source: raw.BatterySource},
	}
}

type mockWaiter struct{ err error }

func (waiter *mockWaiter) Wait(context.Context, time.Duration) error { return waiter.err }
