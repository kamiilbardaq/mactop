// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package psxtelemetry

import (
	"context"
	"errors"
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
	if session.beginCalls != 1 || session.abortCalls != 1 || session.finishCalls != 0 {
		t.Fatalf("calls begin=%d abort=%d finish=%d", session.beginCalls, session.abortCalls, session.finishCalls)
	}
}

func TestCollectorNativeReadFailureReturnsNullReasons(t *testing.T) {
	session := &mockNativeSession{finishErr: errors.New("native failed")}
	collector := NewCollector(session, &mockWaiter{})
	raw, err := collector.Collect(context.Background(), time.Second)
	if err != nil {
		t.Fatalf("Collect failed: %v", err)
	}
	sample := NewTelemetrySample(1, time.Unix(0, 0), time.Second, raw)
	if sample.CPU.PClusterFreqMHz != nil || sample.GPU.ActivePct != nil || sample.PowerW.Total != nil || sample.Battery.Present != nil {
		t.Fatal("native failure must not zero-fill fields")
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

func TestCollectorBeginFailureDoesNotInvokeFallback(t *testing.T) {
	session := &mockNativeSession{beginErr: errors.New("source missing")}
	collector := NewCollector(session, &mockWaiter{})
	raw, err := collector.Collect(context.Background(), time.Second)
	if err != nil {
		t.Fatalf("Collect failed: %v", err)
	}
	if session.finishCalls != 0 || session.abortCalls != 1 {
		t.Fatalf("finish=%d abort=%d", session.finishCalls, session.abortCalls)
	}
	if raw.CPUPowerW.Value != nil || raw.CPUPowerW.Reason != ReasonReadFailed {
		t.Fatalf("unexpected raw reading: %#v", raw.CPUPowerW)
	}
}

type mockNativeSession struct {
	beginErr    error
	finishErr   error
	metrics     RawMetrics
	beginCalls  int
	finishCalls int
	abortCalls  int
	closeCalls  int
}

func (session *mockNativeSession) Begin() error {
	session.beginCalls++
	return session.beginErr
}

func (session *mockNativeSession) Finish() (RawMetrics, error) {
	session.finishCalls++
	return session.metrics, session.finishErr
}

func (session *mockNativeSession) Abort() { session.abortCalls++ }
func (session *mockNativeSession) Close() error {
	session.closeCalls++
	return nil
}

type mockWaiter struct{ err error }

func (waiter *mockWaiter) Wait(context.Context, time.Duration) error { return waiter.err }
