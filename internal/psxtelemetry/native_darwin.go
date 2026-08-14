// Copyright (c) 2024-2026 Carsen Klock
// SPDX-License-Identifier: MIT

//go:build darwin && cgo

package psxtelemetry

/*
#cgo CFLAGS: -Werror -Wall -Wextra -Wno-unused-variable
#cgo LDFLAGS: -framework CoreFoundation -framework Foundation -framework IOKit -lIOReport
#include "native_readonly_darwin.h"
*/
import "C"

import (
	"errors"
	"sync"
)

type nativeSession struct {
	mutex  sync.Mutex
	closed bool
}

func NewNativeSession() (NativeSession, error) {
	if C.psx_native_open() != 0 {
		return nil, errors.New("native source initialization failed")
	}
	return &nativeSession{}, nil
}

func (session *nativeSession) BeginFrequencyActivityPower() error {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if session.closed {
		return errors.New("native session closed")
	}
	if C.psx_native_begin_frequency_activity_power() != 0 {
		return errors.New("native sample start failed")
	}
	return nil
}

func (session *nativeSession) FinishFrequencyActivityPower() (FrequencyActivityMetrics, PowerMetrics, error) {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if session.closed {
		return FrequencyActivityMetrics{}, PowerMetrics{}, errors.New("native session closed")
	}
	var result C.psx_native_result_t
	if C.psx_native_finish_frequency_activity_power(&result) != 0 {
		return FrequencyActivityMetrics{}, PowerMetrics{}, errors.New("native sample finish failed")
	}
	return frequencyActivityFromNative(result), powerFromNative(result), nil
}

func (session *nativeSession) ReadThermalState() (StringReading, error) {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if session.closed {
		return StringReading{}, errors.New("native session closed")
	}
	var result C.psx_native_result_t
	if C.psx_native_read_thermal_state(&result) != 0 {
		return StringReading{}, errors.New("native thermal read failed")
	}
	reason := reasonFromNativeStatus(result.thermal_status)
	return thermalStateReading(result.thermal_state_valid, result.thermal_state, reason), nil
}

func (session *nativeSession) ReadAggregateTemperatures() (AggregateTemperatureMetrics, error) {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if session.closed {
		return AggregateTemperatureMetrics{}, errors.New("native session closed")
	}
	// No public aggregate-temperature source is available in the frozen R1.1
	// policy. Returning NOT_SUPPORTED is safer than broad native-key enumeration.
	return unavailableAggregateTemperatures(ReasonNotSupported), nil
}

func (session *nativeSession) ReadBattery() (BatteryMetrics, error) {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if session.closed {
		return BatteryMetrics{}, errors.New("native session closed")
	}
	var result C.psx_native_result_t
	if C.psx_native_read_battery(&result) != 0 {
		return BatteryMetrics{}, errors.New("native battery read failed")
	}
	reason := reasonFromNativeStatus(result.battery_status)
	battery := BatteryMetrics{
		Present: nativeBool(result.battery_present_valid, result.battery_present, reason),
		Percent: nativeInt(result.battery_percent_valid, result.battery_percent, reason),
		Source:  batterySourceReading(result.battery_source_valid, result.battery_source, reason),
	}
	if battery.Present.Known && !battery.Present.Value && battery.Percent.Value == nil {
		battery.Percent.Reason = ReasonNotPresent
	}
	return battery, nil
}

func (session *nativeSession) AbortFrequencyActivityPower() {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if !session.closed {
		C.psx_native_abort_frequency_activity_power()
	}
}

func (session *nativeSession) Close() error {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if !session.closed {
		C.psx_native_close()
		session.closed = true
	}
	return nil
}

func frequencyActivityFromNative(result C.psx_native_result_t) FrequencyActivityMetrics {
	ioReason := reasonFromNativeStatus(result.ioreport_status)
	return FrequencyActivityMetrics{
		EClusterFreqMHz:   nativeFloat(result.e_cluster_freq_valid, result.e_cluster_freq_mhz, ioReason),
		EClusterActivePct: nativeFloat(result.e_cluster_active_valid, result.e_cluster_active_pct, ioReason),
		PClusterFreqMHz:   nativeFloat(result.p_cluster_freq_valid, result.p_cluster_freq_mhz, ioReason),
		PClusterActivePct: nativeFloat(result.p_cluster_active_valid, result.p_cluster_active_pct, ioReason),
		SClusterFreqMHz:   nativeFloat(result.s_cluster_freq_valid, result.s_cluster_freq_mhz, ioReason),
		SClusterActivePct: nativeFloat(result.s_cluster_active_valid, result.s_cluster_active_pct, ioReason),
		GPUFreqMHz:        nativeFloat(result.gpu_freq_valid, result.gpu_freq_mhz, ioReason),
		GPUActivePct:      nativeFloat(result.gpu_active_valid, result.gpu_active_pct, ioReason),
	}
}

func powerFromNative(result C.psx_native_result_t) PowerMetrics {
	ioReason := reasonFromNativeStatus(result.ioreport_status)
	return PowerMetrics{
		CPU:    nativeFloat(result.cpu_power_valid, result.cpu_power_w, ioReason),
		GPU:    nativeFloat(result.gpu_power_valid, result.gpu_power_w, ioReason),
		System: FloatReading{Reason: ReasonNotSupported},
		Total:  FloatReading{Reason: ReasonNotSupported},
	}
}

func reasonFromNativeStatus(status C.int) ReasonCode {
	switch status {
	case C.PSX_SOURCE_OK:
		return ReasonNoData
	case C.PSX_SOURCE_UNAVAILABLE:
		return ReasonSourceUnavailable
	case C.PSX_SOURCE_NO_DATA:
		return ReasonNoData
	case C.PSX_SOURCE_NOT_SUPPORTED:
		return ReasonNotSupported
	default:
		return ReasonReadFailed
	}
}

func nativeFloat(valid C.int, value C.double, reason ReasonCode) FloatReading {
	if valid == 0 {
		return FloatReading{Reason: reason}
	}
	converted := float64(value)
	return FloatReading{Value: &converted}
}

func nativeInt(valid C.int, value C.int, reason ReasonCode) IntReading {
	if valid == 0 {
		return IntReading{Reason: reason}
	}
	converted := int(value)
	return IntReading{Value: &converted}
}

func nativeBool(valid C.int, value C.int, reason ReasonCode) BoolReading {
	if valid == 0 {
		return BoolReading{Reason: reason}
	}
	return BoolReading{Value: value != 0, Known: true}
}

func thermalStateReading(valid C.int, state C.int, reason ReasonCode) StringReading {
	if valid == 0 {
		return StringReading{Reason: reason}
	}
	states := []string{"nominal", "fair", "serious", "critical"}
	index := int(state)
	if index < 0 || index >= len(states) {
		return StringReading{Reason: ReasonReadFailed}
	}
	value := states[index]
	return StringReading{Value: &value}
}

func batterySourceReading(valid C.int, source C.int, reason ReasonCode) StringReading {
	if valid == 0 {
		return StringReading{Reason: reason}
	}
	sources := map[int]string{1: "ac", 2: "battery", 3: "ups"}
	value, ok := sources[int(source)]
	if !ok {
		return StringReading{Reason: ReasonReadFailed}
	}
	return StringReading{Value: &value}
}
