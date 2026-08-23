// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

package psxtelemetry

import "time"

const SchemaVersion = "psx.telemetry.v1"

// ReasonCode is a stable, machine-readable explanation for an unavailable
// field. The provider never substitutes zero for a missing measurement.
type ReasonCode string

const (
	ReasonNotSupported          ReasonCode = "NOT_SUPPORTED"
	ReasonSourceUnavailable     ReasonCode = "SOURCE_UNAVAILABLE"
	ReasonReadFailed            ReasonCode = "READ_FAILED"
	ReasonNoData                ReasonCode = "NO_DATA"
	ReasonNotPresent            ReasonCode = "NOT_PRESENT"
	ReasonDependencyUnavailable ReasonCode = "DEPENDENCY_UNAVAILABLE"
)

type UnavailableField struct {
	Field  string     `json:"field"`
	Reason ReasonCode `json:"reason"`
}

type CPUValues struct {
	EClusterFreqMHz   *float64 `json:"e_cluster_freq_mhz"`
	EClusterActivePct *float64 `json:"e_cluster_active_pct"`
	PClusterFreqMHz   *float64 `json:"p_cluster_freq_mhz"`
	PClusterActivePct *float64 `json:"p_cluster_active_pct"`
	SClusterFreqMHz   *float64 `json:"s_cluster_freq_mhz"`
	SClusterActivePct *float64 `json:"s_cluster_active_pct"`
}

type GPUValues struct {
	FreqMHz   *float64 `json:"freq_mhz"`
	ActivePct *float64 `json:"active_pct"`
}

type ThermalValues struct {
	State    string   `json:"state"`
	CPUTempC *float64 `json:"cpu_temp_c"`
	GPUTempC *float64 `json:"gpu_temp_c"`
	SoCTempC *float64 `json:"soc_temp_c"`
}

type PowerValues struct {
	CPU    *float64 `json:"cpu"`
	GPU    *float64 `json:"gpu"`
	System *float64 `json:"system"`
	Total  *float64 `json:"total"`
}

type BatteryValues struct {
	Present *bool  `json:"present"`
	Percent *int   `json:"percent"`
	Source  string `json:"source"`
}

// TelemetrySample is deliberately closed: every serialized field is part of
// the PSX allowlist, and no general-purpose host or process DTO is embedded.
type TelemetrySample struct {
	SchemaVersion      string             `json:"schema_version"`
	SampleIndex        int                `json:"sample_index"`
	TimestampUTC       string             `json:"timestamp_utc"`
	MonotonicElapsedMS int64              `json:"monotonic_elapsed_ms"`
	CPU                CPUValues          `json:"cpu"`
	GPU                GPUValues          `json:"gpu"`
	Thermal            ThermalValues      `json:"thermal"`
	PowerW             PowerValues        `json:"power_w"`
	Battery            BatteryValues      `json:"battery"`
	Unavailable        []UnavailableField `json:"unavailable"`
}

type FloatReading struct {
	Value  *float64
	Reason ReasonCode
}

type IntReading struct {
	Value  *int
	Reason ReasonCode
}

type StringReading struct {
	Value  *string
	Reason ReasonCode
}

type BoolReading struct {
	Value  bool
	Known  bool
	Reason ReasonCode
}

// RawMetrics is the narrow contract implemented by native and mock readers.
type RawMetrics struct {
	EClusterFreqMHz   FloatReading
	EClusterActivePct FloatReading
	PClusterFreqMHz   FloatReading
	PClusterActivePct FloatReading
	SClusterFreqMHz   FloatReading
	SClusterActivePct FloatReading
	GPUFreqMHz        FloatReading
	GPUActivePct      FloatReading
	ThermalState      StringReading
	CPUTempC          FloatReading
	GPUTempC          FloatReading
	SoCTempC          FloatReading
	CPUPowerW         FloatReading
	GPUPowerW         FloatReading
	SystemPowerW      FloatReading
	TotalPowerW       FloatReading
	BatteryPresent    BoolReading
	BatteryPercent    IntReading
	BatterySource     StringReading
}

func NewTelemetrySample(index int, timestamp time.Time, elapsed time.Duration, raw RawMetrics) TelemetrySample {
	sample := TelemetrySample{
		SchemaVersion:      SchemaVersion,
		SampleIndex:        index,
		TimestampUTC:       timestamp.UTC().Format("2006-01-02T15:04:05.000000000Z"),
		MonotonicElapsedMS: elapsed.Milliseconds(),
		CPU: CPUValues{
			EClusterFreqMHz:   raw.EClusterFreqMHz.Value,
			EClusterActivePct: raw.EClusterActivePct.Value,
			PClusterFreqMHz:   raw.PClusterFreqMHz.Value,
			PClusterActivePct: raw.PClusterActivePct.Value,
			SClusterFreqMHz:   raw.SClusterFreqMHz.Value,
			SClusterActivePct: raw.SClusterActivePct.Value,
		},
		GPU: GPUValues{
			FreqMHz:   raw.GPUFreqMHz.Value,
			ActivePct: raw.GPUActivePct.Value,
		},
		Thermal: ThermalValues{
			State:    stringValue(raw.ThermalState, "unavailable"),
			CPUTempC: raw.CPUTempC.Value,
			GPUTempC: raw.GPUTempC.Value,
			SoCTempC: raw.SoCTempC.Value,
		},
		PowerW: PowerValues{
			CPU:    raw.CPUPowerW.Value,
			GPU:    raw.GPUPowerW.Value,
			System: raw.SystemPowerW.Value,
			Total:  raw.TotalPowerW.Value,
		},
		Battery: BatteryValues{
			Present: boolPointer(raw.BatteryPresent),
			Percent: raw.BatteryPercent.Value,
			Source:  stringValue(raw.BatterySource, "unavailable"),
		},
		Unavailable: make([]UnavailableField, 0, 19),
	}

	appendFloatUnavailable(&sample.Unavailable, "cpu.e_cluster_freq_mhz", raw.EClusterFreqMHz)
	appendFloatUnavailable(&sample.Unavailable, "cpu.e_cluster_active_pct", raw.EClusterActivePct)
	appendFloatUnavailable(&sample.Unavailable, "cpu.p_cluster_freq_mhz", raw.PClusterFreqMHz)
	appendFloatUnavailable(&sample.Unavailable, "cpu.p_cluster_active_pct", raw.PClusterActivePct)
	appendFloatUnavailable(&sample.Unavailable, "cpu.s_cluster_freq_mhz", raw.SClusterFreqMHz)
	appendFloatUnavailable(&sample.Unavailable, "cpu.s_cluster_active_pct", raw.SClusterActivePct)
	appendFloatUnavailable(&sample.Unavailable, "gpu.freq_mhz", raw.GPUFreqMHz)
	appendFloatUnavailable(&sample.Unavailable, "gpu.active_pct", raw.GPUActivePct)
	appendStringUnavailable(&sample.Unavailable, "thermal.state", raw.ThermalState)
	appendFloatUnavailable(&sample.Unavailable, "thermal.cpu_temp_c", raw.CPUTempC)
	appendFloatUnavailable(&sample.Unavailable, "thermal.gpu_temp_c", raw.GPUTempC)
	appendFloatUnavailable(&sample.Unavailable, "thermal.soc_temp_c", raw.SoCTempC)
	appendFloatUnavailable(&sample.Unavailable, "power_w.cpu", raw.CPUPowerW)
	appendFloatUnavailable(&sample.Unavailable, "power_w.gpu", raw.GPUPowerW)
	appendFloatUnavailable(&sample.Unavailable, "power_w.system", raw.SystemPowerW)
	appendFloatUnavailable(&sample.Unavailable, "power_w.total", raw.TotalPowerW)
	if !raw.BatteryPresent.Known {
		appendUnavailable(&sample.Unavailable, "battery.present", raw.BatteryPresent.Reason)
	}
	appendIntUnavailable(&sample.Unavailable, "battery.percent", raw.BatteryPercent)
	appendStringUnavailable(&sample.Unavailable, "battery.source", raw.BatterySource)

	return sample
}

func UnavailableMetrics(reason ReasonCode) RawMetrics {
	if reason == "" {
		reason = ReasonReadFailed
	}
	return RawMetrics{
		EClusterFreqMHz:   FloatReading{Reason: reason},
		EClusterActivePct: FloatReading{Reason: reason},
		PClusterFreqMHz:   FloatReading{Reason: reason},
		PClusterActivePct: FloatReading{Reason: reason},
		SClusterFreqMHz:   FloatReading{Reason: reason},
		SClusterActivePct: FloatReading{Reason: reason},
		GPUFreqMHz:        FloatReading{Reason: reason},
		GPUActivePct:      FloatReading{Reason: reason},
		ThermalState:      StringReading{Reason: reason},
		CPUTempC:          FloatReading{Reason: reason},
		GPUTempC:          FloatReading{Reason: reason},
		SoCTempC:          FloatReading{Reason: reason},
		CPUPowerW:         FloatReading{Reason: reason},
		GPUPowerW:         FloatReading{Reason: reason},
		SystemPowerW:      FloatReading{Reason: reason},
		TotalPowerW:       FloatReading{Reason: reason},
		BatteryPresent:    BoolReading{Reason: reason},
		BatteryPercent:    IntReading{Reason: reason},
		BatterySource:     StringReading{Reason: reason},
	}
}

func stringValue(reading StringReading, fallback string) string {
	if reading.Value == nil {
		return fallback
	}
	return *reading.Value
}

func boolPointer(reading BoolReading) *bool {
	if !reading.Known {
		return nil
	}
	value := reading.Value
	return &value
}

func appendFloatUnavailable(dst *[]UnavailableField, field string, reading FloatReading) {
	if reading.Value == nil {
		appendUnavailable(dst, field, reading.Reason)
	}
}

func appendIntUnavailable(dst *[]UnavailableField, field string, reading IntReading) {
	if reading.Value == nil {
		appendUnavailable(dst, field, reading.Reason)
	}
}

func appendStringUnavailable(dst *[]UnavailableField, field string, reading StringReading) {
	if reading.Value == nil {
		appendUnavailable(dst, field, reading.Reason)
	}
}

func appendUnavailable(dst *[]UnavailableField, field string, reason ReasonCode) {
	if reason == "" {
		reason = ReasonReadFailed
	}
	*dst = append(*dst, UnavailableField{Field: field, Reason: reason})
}
