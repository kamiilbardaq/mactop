// Copyright (c) 2024-2026 Carsen Klock
// SPDX-License-Identifier: MIT

#ifndef PSX_TELEMETRY_NATIVE_READONLY_DARWIN_H
#define PSX_TELEMETRY_NATIVE_READONLY_DARWIN_H

enum {
  PSX_SOURCE_OK = 0,
  PSX_SOURCE_UNAVAILABLE = 1,
  PSX_SOURCE_READ_FAILED = 2,
  PSX_SOURCE_NO_DATA = 3,
  PSX_SOURCE_NOT_SUPPORTED = 4
};

typedef struct {
  int ioreport_status;
  int thermal_status;
  int battery_status;

  int e_cluster_freq_valid;
  double e_cluster_freq_mhz;
  int e_cluster_active_valid;
  double e_cluster_active_pct;
  int p_cluster_freq_valid;
  double p_cluster_freq_mhz;
  int p_cluster_active_valid;
  double p_cluster_active_pct;
  int s_cluster_freq_valid;
  double s_cluster_freq_mhz;
  int s_cluster_active_valid;
  double s_cluster_active_pct;

  int gpu_freq_valid;
  double gpu_freq_mhz;
  int gpu_active_valid;
  double gpu_active_pct;

  int cpu_power_valid;
  double cpu_power_w;
  int gpu_power_valid;
  double gpu_power_w;

  int thermal_state_valid;
  int thermal_state;

  int battery_present_valid;
  int battery_present;
  int battery_percent_valid;
  int battery_percent;
  int battery_source_valid;
  int battery_source;
} psx_native_result_t;

int psx_native_open(void);
int psx_native_begin_frequency_activity_power(void);
int psx_native_finish_frequency_activity_power(psx_native_result_t *result);
int psx_native_read_thermal_state(psx_native_result_t *result);
int psx_native_read_battery(psx_native_result_t *result);
void psx_native_abort_frequency_activity_power(void);
void psx_native_close(void);

int psx_public_thermal_state(int *state);
int psx_public_battery(int *present, int *percent_valid, int *percent,
                       int *source_valid, int *source);

#endif
