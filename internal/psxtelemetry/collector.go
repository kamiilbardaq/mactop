// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package psxtelemetry

import (
	"context"
	"errors"
	"time"
)

type NativeSession interface {
	Begin() error
	Finish() (RawMetrics, error)
	Abort()
	Close() error
}

type IntervalWaiter interface {
	Wait(context.Context, time.Duration) error
}

type TimerWaiter struct{}

func (TimerWaiter) Wait(ctx context.Context, interval time.Duration) error {
	timer := time.NewTimer(interval)
	defer timer.Stop()
	select {
	case <-timer.C:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

type Collector struct {
	session NativeSession
	waiter  IntervalWaiter
}

func NewCollector(session NativeSession, waiter IntervalWaiter) *Collector {
	if waiter == nil {
		waiter = TimerWaiter{}
	}
	return &Collector{session: session, waiter: waiter}
}

func (collector *Collector) Collect(ctx context.Context, interval time.Duration) (RawMetrics, error) {
	if interval <= 0 {
		return RawMetrics{}, errors.New("interval must be positive")
	}

	beginErr := collector.session.Begin()
	if err := collector.waiter.Wait(ctx, interval); err != nil {
		collector.session.Abort()
		return RawMetrics{}, err
	}
	if beginErr != nil {
		collector.session.Abort()
		return UnavailableMetrics(ReasonReadFailed), nil
	}

	raw, err := collector.session.Finish()
	if err != nil {
		return UnavailableMetrics(ReasonReadFailed), nil
	}
	return raw, nil
}

func (collector *Collector) Close() error {
	return collector.session.Close()
}
