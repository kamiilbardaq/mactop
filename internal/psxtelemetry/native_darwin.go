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

func (session *nativeSession) Begin() error {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if session.closed {
		return errors.New("native session closed")
	}
	if C.psx_native_begin() != 0 {
		return errors.New("native sample start failed")
	}
	return nil
}

func (session *nativeSession) Finish() (RawMetrics, error) {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if session.closed {
		return RawMetrics{}, errors.New("native session closed")
	}
	var result C.psx_native_result_t
	if C.psx_native_finish(&result) != 0 {
		return RawMetrics{}, errors.New("native sample finish failed")
	}
	return rawMetricsFromNative(result), nil
}

func (session *nativeSession) Abort() {
	session.mutex.Lock()
	defer session.mutex.Unlock()
	if !session.closed {
		C.psx_native_abort()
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

func rawMetricsFromNative(result C.psx_native_result_t) RawMetrics {
	ioReason := reasonFromNativeStatus(result.ioreport_status)
	smcReason := reasonFromNativeStatus(result.smc_status)
	thermalReason := reasonFromNativeStatus(result.thermal_status)
	batteryReason := reasonFromNativeStatus(result.battery_status)

	raw := UnavailableMetrics(ReasonReadFailed)
	raw.EClusterFreqMHz = nativeFloat(result.e_cluster_freq_valid, result.e_cluster_freq_mhz, ioReason)
	raw.EClusterActivePct = nativeFloat(result.e_cluster_active_valid, result.e_cluster_active_pct, ioReason)
	raw.PClusterFreqMHz = nativeFloat(result.p_cluster_freq_valid, result.p_cluster_freq_mhz, ioReason)
	raw.PClusterActivePct = nativeFloat(result.p_cluster_active_valid, result.p_cluster_active_pct, ioReason)
	raw.SClusterFreqMHz = nativeFloat(result.s_cluster_freq_valid, result.s_cluster_freq_mhz, ioReason)
	raw.SClusterActivePct = nativeFloat(result.s_cluster_active_valid, result.s_cluster_active_pct, ioReason)
	raw.GPUFreqMHz = nativeFloat(result.gpu_freq_valid, result.gpu_freq_mhz, ioReason)
	raw.GPUActivePct = nativeFloat(result.gpu_active_valid, result.gpu_active_pct, ioReason)
	raw.CPUPowerW = nativeFloat(result.cpu_power_valid, result.cpu_power_w, ioReason)
	raw.GPUPowerW = nativeFloat(result.gpu_power_valid, result.gpu_power_w, ioReason)
	raw.SystemPowerW = FloatReading{Reason: ReasonNotSupported}
	raw.TotalPowerW = nativeFloat(result.total_power_valid, result.total_power_w, smcReason)
	raw.CPUTempC = nativeFloat(result.cpu_temp_valid, result.cpu_temp_c, smcReason)
	raw.GPUTempC = nativeFloat(result.gpu_temp_valid, result.gpu_temp_c, smcReason)
	raw.SoCTempC = nativeFloat(result.soc_temp_valid, result.soc_temp_c, smcReason)
	raw.ThermalState = thermalStateReading(result.thermal_state_valid, result.thermal_state, thermalReason)
	raw.BatteryPresent = nativeBool(result.battery_present_valid, result.battery_present, batteryReason)
	raw.BatteryPercent = nativeInt(result.battery_percent_valid, result.battery_percent, batteryReason)
	raw.BatterySource = batterySourceReading(result.battery_source_valid, result.battery_source, batteryReason)
	if raw.BatteryPresent.Known && !raw.BatteryPresent.Value && raw.BatteryPercent.Value == nil {
		raw.BatteryPercent.Reason = ReasonNotPresent
	}
	return raw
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
