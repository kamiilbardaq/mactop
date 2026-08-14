// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package psxtelemetry

import (
	"context"
	"errors"
	"time"
)

type NativeSession interface {
	BeginFrequencyActivityPower() error
	FinishFrequencyActivityPower() (FrequencyActivityMetrics, PowerMetrics, error)
	ReadThermalState() (StringReading, error)
	ReadAggregateTemperatures() (AggregateTemperatureMetrics, error)
	ReadBattery() (BatteryMetrics, error)
	AbortFrequencyActivityPower()
	Close() error
}

// FrequencyActivityMetrics is the complete native seam for the allowlisted
// CPU/GPU frequency and activity domain. It cannot carry host, process, disk,
// network, display, or raw-sensor data.
type FrequencyActivityMetrics struct {
	EClusterFreqMHz   FloatReading
	EClusterActivePct FloatReading
	PClusterFreqMHz   FloatReading
	PClusterActivePct FloatReading
	SClusterFreqMHz   FloatReading
	SClusterActivePct FloatReading
	GPUFreqMHz        FloatReading
	GPUActivePct      FloatReading
}

// PowerMetrics is limited to the four fields in psx.telemetry.v1.
type PowerMetrics struct {
	CPU    FloatReading
	GPU    FloatReading
	System FloatReading
	Total  FloatReading
}

// AggregateTemperatureMetrics deliberately exposes aggregate values only;
// raw native keys and sensor names cannot cross this seam.
type AggregateTemperatureMetrics struct {
	CPU FloatReading
	GPU FloatReading
	SoC FloatReading
}

// BatteryMetrics is the complete allowlisted power-source seam.
type BatteryMetrics struct {
	Present BoolReading
	Percent IntReading
	Source  StringReading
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

	beginErr := collector.session.BeginFrequencyActivityPower()
	if err := collector.waiter.Wait(ctx, interval); err != nil {
		collector.session.AbortFrequencyActivityPower()
		return RawMetrics{}, err
	}

	raw := UnavailableMetrics(ReasonNotSupported)
	if beginErr != nil {
		collector.session.AbortFrequencyActivityPower()
		assignFrequencyActivity(&raw, unavailableFrequencyActivity(ReasonReadFailed))
		assignPower(&raw, unavailablePower(ReasonReadFailed))
	} else {
		frequency, power, err := collector.session.FinishFrequencyActivityPower()
		if err != nil {
			frequency = unavailableFrequencyActivity(ReasonReadFailed)
			power = unavailablePower(ReasonReadFailed)
		}
		assignFrequencyActivity(&raw, frequency)
		assignPower(&raw, power)
	}

	thermal, err := collector.session.ReadThermalState()
	if err != nil {
		thermal = StringReading{Reason: ReasonReadFailed}
	}
	raw.ThermalState = thermal

	temperatures, err := collector.session.ReadAggregateTemperatures()
	if err != nil {
		temperatures = unavailableAggregateTemperatures(ReasonReadFailed)
	}
	raw.CPUTempC = temperatures.CPU
	raw.GPUTempC = temperatures.GPU
	raw.SoCTempC = temperatures.SoC

	battery, err := collector.session.ReadBattery()
	if err != nil {
		battery = unavailableBattery(ReasonReadFailed)
	}
	raw.BatteryPresent = battery.Present
	raw.BatteryPercent = battery.Percent
	raw.BatterySource = battery.Source
	return raw, nil
}

func (collector *Collector) Close() error {
	return collector.session.Close()
}

func unavailableFrequencyActivity(reason ReasonCode) FrequencyActivityMetrics {
	return FrequencyActivityMetrics{
		EClusterFreqMHz: FloatReading{Reason: reason}, EClusterActivePct: FloatReading{Reason: reason},
		PClusterFreqMHz: FloatReading{Reason: reason}, PClusterActivePct: FloatReading{Reason: reason},
		SClusterFreqMHz: FloatReading{Reason: reason}, SClusterActivePct: FloatReading{Reason: reason},
		GPUFreqMHz: FloatReading{Reason: reason}, GPUActivePct: FloatReading{Reason: reason},
	}
}

func unavailablePower(reason ReasonCode) PowerMetrics {
	return PowerMetrics{
		CPU: FloatReading{Reason: reason}, GPU: FloatReading{Reason: reason},
		System: FloatReading{Reason: reason}, Total: FloatReading{Reason: reason},
	}
}

func unavailableAggregateTemperatures(reason ReasonCode) AggregateTemperatureMetrics {
	return AggregateTemperatureMetrics{
		CPU: FloatReading{Reason: reason}, GPU: FloatReading{Reason: reason}, SoC: FloatReading{Reason: reason},
	}
}

func unavailableBattery(reason ReasonCode) BatteryMetrics {
	return BatteryMetrics{
		Present: BoolReading{Reason: reason}, Percent: IntReading{Reason: reason}, Source: StringReading{Reason: reason},
	}
}

func assignFrequencyActivity(raw *RawMetrics, metrics FrequencyActivityMetrics) {
	raw.EClusterFreqMHz = metrics.EClusterFreqMHz
	raw.EClusterActivePct = metrics.EClusterActivePct
	raw.PClusterFreqMHz = metrics.PClusterFreqMHz
	raw.PClusterActivePct = metrics.PClusterActivePct
	raw.SClusterFreqMHz = metrics.SClusterFreqMHz
	raw.SClusterActivePct = metrics.SClusterActivePct
	raw.GPUFreqMHz = metrics.GPUFreqMHz
	raw.GPUActivePct = metrics.GPUActivePct
}

func assignPower(raw *RawMetrics, metrics PowerMetrics) {
	raw.CPUPowerW = metrics.CPU
	raw.GPUPowerW = metrics.GPU
	raw.SystemPowerW = metrics.System
	raw.TotalPowerW = metrics.Total
}
