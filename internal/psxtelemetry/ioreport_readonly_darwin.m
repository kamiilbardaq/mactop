// Copyright (c) 2024-2026 Carsen Klock
// SPDX-License-Identifier: MIT
// Adapted for the PSX telemetry derivative. The subscription is limited to
// allowlisted CPU/GPU state and energy channels.

#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>

#include <mach/mach_time.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "native_readonly_darwin.h"
#include "smc_readonly_darwin.h"

typedef struct IOReportSubscriptionRef *IOReportSubscriptionRef;

extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group,
                                                    CFStringRef subgroup,
                                                    uint64_t a, uint64_t b,
                                                    uint64_t c);
extern IOReportSubscriptionRef
IOReportCreateSubscription(void *a, CFMutableDictionaryRef channels,
                           CFMutableDictionaryRef *out, uint64_t d,
                           CFTypeRef e);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef subscription,
                                             CFMutableDictionaryRef channels,
                                             CFTypeRef unused);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef first,
                                                  CFDictionaryRef second,
                                                  CFTypeRef unused);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef item, int32_t index);
extern CFStringRef IOReportChannelGetGroup(CFDictionaryRef item);
extern CFStringRef IOReportChannelGetSubGroup(CFDictionaryRef item);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef item);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef item);
extern int32_t IOReportStateGetCount(CFDictionaryRef item);
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef item,
                                                int32_t index);
extern int64_t IOReportStateGetResidency(CFDictionaryRef item, int32_t index);

static IOReportSubscriptionRef g_subscription = NULL;
static CFMutableDictionaryRef g_channels = NULL;
static CFDictionaryRef g_first_sample = NULL;
static uint64_t g_first_tick = 0;
static int g_window_status = PSX_SOURCE_UNAVAILABLE;
static mach_timebase_info_data_t g_timebase = {0, 0};

static io_connect_t g_smc_connection = IO_OBJECT_NULL;
static char g_cpu_temp_keys[64][5];
static int g_cpu_temp_key_count = 0;
static char g_gpu_temp_keys[64][5];
static int g_gpu_temp_key_count = 0;
static char g_soc_temp_keys[32][5];
static int g_soc_temp_key_count = 0;

static uint32_t g_e_frequencies[64];
static int g_e_frequency_count = 0;
static uint32_t g_p_frequencies[64];
static int g_p_frequency_count = 0;
static uint32_t g_s_frequencies[64];
static int g_s_frequency_count = 0;
static uint32_t g_gpu_frequencies[64];
static int g_gpu_frequency_count = 0;

static int copy_cf_string(CFStringRef value, char *destination, size_t size) {
  if (value == NULL || destination == NULL || size == 0) {
    return 0;
  }
  destination[0] = '\0';
  return CFStringGetCString(value, destination, (CFIndex)size,
                            kCFStringEncodingUTF8);
}

static int is_cpu_state_channel(const char *name, const char *subgroup) {
  if (name == NULL || subgroup == NULL ||
      strcmp(subgroup, "CPU Complex Performance States") != 0) {
    return 0;
  }
  return strstr(name, "ECPU") != NULL || strstr(name, "PCPU") != NULL ||
         strstr(name, "SCPU") != NULL || strstr(name, "MCPU") != NULL ||
         strcmp(name, "CPU0") == 0 || strcmp(name, "CPU1") == 0;
}

static int is_selected_channel(CFDictionaryRef channel) {
  char group[64] = {0};
  char subgroup[96] = {0};
  char name[256] = {0};
  copy_cf_string(IOReportChannelGetGroup(channel), group, sizeof(group));
  copy_cf_string(IOReportChannelGetSubGroup(channel), subgroup,
                 sizeof(subgroup));
  copy_cf_string(IOReportChannelGetChannelName(channel), name, sizeof(name));

  if (strcmp(group, "Energy Model") == 0 ||
      strcmp(group, "Energy Counters") == 0) {
    return strstr(name, "CPU Energy") != NULL ||
           strstr(name, "ECPU Energy") != NULL ||
           strstr(name, "PCPU Energy") != NULL ||
           strstr(name, "MCPU Energy") != NULL ||
           strstr(name, "eCPUs Energy") != NULL ||
           strstr(name, "pCPUs Energy") != NULL ||
           strstr(name, "mCPUs Energy") != NULL ||
           strcmp(name, "GPU Energy") == 0 || strcmp(name, "GPU") == 0;
  }
  if (strcmp(group, "GPU Stats") == 0) {
    return strcmp(subgroup, "GPU Performance States") == 0 &&
           strcmp(name, "GPUPH") == 0;
  }
  if (strcmp(group, "CPU Stats") == 0) {
    return is_cpu_state_channel(name, subgroup);
  }
  return 0;
}

static void append_group_channels(CFMutableArrayRef selected,
                                  CFStringRef group_name) {
  CFDictionaryRef group =
      IOReportCopyChannelsInGroup(group_name, NULL, 0, 0, 0);
  if (group == NULL) {
    return;
  }
  CFArrayRef channels =
      (CFArrayRef)CFDictionaryGetValue(group, CFSTR("IOReportChannels"));
  CFIndex count = channels == NULL ? 0 : CFArrayGetCount(channels);
  for (CFIndex index = 0; index < count; index++) {
    CFDictionaryRef channel =
        (CFDictionaryRef)CFArrayGetValueAtIndex(channels, index);
    if (channel != NULL && is_selected_channel(channel)) {
      CFArrayAppendValue(selected, channel);
    }
  }
  CFRelease(group);
}

static int initialize_ioreport(void) {
  if (g_subscription != NULL && g_channels != NULL) {
    return PSX_SOURCE_OK;
  }

  CFMutableArrayRef selected = CFArrayCreateMutable(
      kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
  if (selected == NULL) {
    return PSX_SOURCE_READ_FAILED;
  }
  append_group_channels(selected, CFSTR("Energy Model"));
  append_group_channels(selected, CFSTR("Energy Counters"));
  append_group_channels(selected, CFSTR("CPU Stats"));
  append_group_channels(selected, CFSTR("GPU Stats"));

  if (CFArrayGetCount(selected) == 0) {
    CFRelease(selected);
    return PSX_SOURCE_UNAVAILABLE;
  }

  g_channels = CFDictionaryCreateMutable(
      kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
      &kCFTypeDictionaryValueCallBacks);
  if (g_channels == NULL) {
    CFRelease(selected);
    return PSX_SOURCE_READ_FAILED;
  }
  CFDictionarySetValue(g_channels, CFSTR("IOReportChannels"), selected);
  CFRelease(selected);

  CFMutableDictionaryRef subsystem = NULL;
  g_subscription =
      IOReportCreateSubscription(NULL, g_channels, &subsystem, 0, NULL);
  if (subsystem != NULL) {
    CFRelease(subsystem);
  }
  if (g_subscription == NULL) {
    CFRelease(g_channels);
    g_channels = NULL;
    return PSX_SOURCE_UNAVAILABLE;
  }
  return PSX_SOURCE_OK;
}

static void parse_frequency_data(CFDataRef data, uint32_t frequencies[64],
                                 int *frequency_count) {
  if (data == NULL || frequency_count == NULL ||
      CFGetTypeID(data) != CFDataGetTypeID()) {
    return;
  }
  CFIndex length = CFDataGetLength(data);
  const UInt8 *bytes = CFDataGetBytePtr(data);
  int entries = (int)(length / 8);
  *frequency_count = 0;
  for (int index = 0; index < entries && *frequency_count < 64; index++) {
    uint32_t raw = 0;
    memcpy(&raw, bytes + (index * 8), sizeof(raw));
    uint32_t mhz = 0;
    if (raw >= 100000000) {
      mhz = raw / 1000000;
    } else if (raw >= 100000) {
      mhz = raw / 1000;
    }
    if (mhz > 0) {
      frequencies[(*frequency_count)++] = mhz;
    }
  }
}

static int load_named_frequency(io_object_t entry,
                                const char *const names[], int name_count,
                                uint32_t frequencies[64], int *count) {
  if (entry == IO_OBJECT_NULL || *count > 0) {
    return *count > 0;
  }
  for (int index = 0; index < name_count; index++) {
    CFStringRef key = CFStringCreateWithCString(
        kCFAllocatorDefault, names[index], kCFStringEncodingUTF8);
    if (key == NULL) {
      continue;
    }
    CFDataRef data = (CFDataRef)IORegistryEntryCreateCFProperty(
        entry, key, kCFAllocatorDefault, 0);
    parse_frequency_data(data, frequencies, count);
    if (data != NULL) {
      CFRelease(data);
    }
    CFRelease(key);
    if (*count > 0) {
      return 1;
    }
  }
  return 0;
}

static void load_frequency_tables(void) {
  CFMutableDictionaryRef match = IOServiceMatching("AppleARMIODevice");
  io_iterator_t iterator = IO_OBJECT_NULL;
  if (match == NULL ||
      IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) !=
          kIOReturnSuccess) {
    return;
  }

  const char *const e_names[] = {"voltage-states1-sram",
                                 "voltage-states9-sram"};
  const char *const p_names[] = {"voltage-states5-sram"};
  const char *const s_names[] = {"voltage-states22-sram",
                                 "voltage-states23-sram",
                                 "voltage-states3-sram"};
  const char *const gpu_names[] = {"voltage-states9-sram",
                                   "voltage-states9"};

  io_object_t entry = IO_OBJECT_NULL;
  while ((entry = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
    io_name_t name = {0};
    IORegistryEntryGetName(entry, name);
    if (strcmp(name, "pmgr") == 0 || strcmp(name, "clpc") == 0) {
      if (strcmp(name, "pmgr") == 0) {
        load_named_frequency(entry, e_names, 2, g_e_frequencies,
                             &g_e_frequency_count);
        load_named_frequency(entry, p_names, 1, g_p_frequencies,
                             &g_p_frequency_count);
        load_named_frequency(entry, s_names, 3, g_s_frequencies,
                             &g_s_frequency_count);
      }
      // Only accept GPU tables from the GPU controller. A same-named pmgr
      // property can describe a CPU cluster on newer SoCs; returning null is
      // safer than assigning that table to the GPU.
      if (strcmp(name, "clpc") == 0) {
        load_named_frequency(entry, gpu_names, 2, g_gpu_frequencies,
                             &g_gpu_frequency_count);
      }
    }
    IOObjectRelease(entry);
  }
  IOObjectRelease(iterator);
}

static int has_prefix(const char key[5], const char *prefix) {
  return strncmp(key, prefix, strlen(prefix)) == 0;
}

static void remember_key(char keys[][5], int *count, int maximum,
                         const char key[5]) {
  if (*count >= maximum) {
    return;
  }
  memcpy(keys[*count], key, 5);
  (*count)++;
}

static void discover_temperature_keys(void) {
  if (g_smc_connection == IO_OBJECT_NULL) {
    return;
  }
  int count = 0;
  if (psx_smc_key_count(g_smc_connection, &count) != 0 || count <= 0) {
    return;
  }
  for (int index = 0; index < count; index++) {
    char key[5] = {0};
    if (psx_smc_key_at(g_smc_connection, index, key) != 0 || key[0] != 'T') {
      continue;
    }

    int is_cpu = has_prefix(key, "TCM") || has_prefix(key, "TCD") ||
                 key[1] == 'p' || key[1] == 'e' || key[1] == 'f' ||
                 key[1] == 'C' || key[1] == 'c';
    int is_gpu = has_prefix(key, "TRD") || key[1] == 'g' || key[1] == 'R';
    int is_soc = has_prefix(key, "TPD") || has_prefix(key, "TPM") ||
                 has_prefix(key, "TPS");
    if ((!is_cpu && !is_gpu && !is_soc) ||
        !psx_smc_is_float_key(g_smc_connection, key)) {
      continue;
    }
    if (is_cpu) {
      remember_key(g_cpu_temp_keys, &g_cpu_temp_key_count, 64, key);
    }
    if (is_gpu) {
      remember_key(g_gpu_temp_keys, &g_gpu_temp_key_count, 64, key);
    }
    if (is_soc) {
      remember_key(g_soc_temp_keys, &g_soc_temp_key_count, 32, key);
    }
  }
}

static int average_temperature(char keys[][5], int count, double *average) {
  double sum = 0;
  int valid = 0;
  for (int index = 0; index < count; index++) {
    double value = 0;
    if (psx_smc_float(g_smc_connection, keys[index], &value) == 0 &&
        value > 10.0 && value < 150.0) {
      sum += value;
      valid++;
    }
  }
  if (valid == 0) {
    return 0;
  }
  *average = sum / (double)valid;
  return 1;
}

static void fill_public_sources(psx_native_result_t *result) {
  int state = 0;
  if (psx_public_thermal_state(&state) == 0) {
    result->thermal_status = PSX_SOURCE_OK;
    result->thermal_state_valid = 1;
    result->thermal_state = state;
  } else {
    result->thermal_status = PSX_SOURCE_READ_FAILED;
  }

  int present = 0;
  int percent_valid = 0;
  int percent = 0;
  int source_valid = 0;
  int source = 0;
  if (psx_public_battery(&present, &percent_valid, &percent, &source_valid,
                         &source) == 0) {
    result->battery_status = PSX_SOURCE_OK;
    result->battery_present_valid = 1;
    result->battery_present = present;
    result->battery_percent_valid = percent_valid;
    result->battery_percent = percent;
    result->battery_source_valid = source_valid;
    result->battery_source = source;
  } else {
    result->battery_status = PSX_SOURCE_READ_FAILED;
  }
}

static void fill_smc_sources(psx_native_result_t *result) {
  if (g_smc_connection == IO_OBJECT_NULL) {
    result->smc_status = PSX_SOURCE_UNAVAILABLE;
    return;
  }
  result->smc_status = PSX_SOURCE_OK;
  result->cpu_temp_valid = average_temperature(
      g_cpu_temp_keys, g_cpu_temp_key_count, &result->cpu_temp_c);
  result->gpu_temp_valid = average_temperature(
      g_gpu_temp_keys, g_gpu_temp_key_count, &result->gpu_temp_c);
  result->soc_temp_valid = average_temperature(
      g_soc_temp_keys, g_soc_temp_key_count, &result->soc_temp_c);

  double total = 0;
  if (psx_smc_float(g_smc_connection, "PSTR", &total) == 0 && total > 0.0 &&
      total < 1000.0) {
    result->total_power_valid = 1;
    result->total_power_w = total;
  }
}

static double energy_to_watts(int64_t energy, CFStringRef unit_ref,
                              double duration_ms) {
  if (duration_ms <= 0 || energy < 0 || unit_ref == NULL) {
    return -1;
  }
  double rate = (double)energy / (duration_ms / 1000.0);
  char unit[32] = {0};
  copy_cf_string(unit_ref, unit, sizeof(unit));
  char *space = strchr(unit, ' ');
  if (space != NULL) {
    *space = '\0';
  }
  if (strcmp(unit, "mJ") == 0) {
    return rate / 1e3;
  } else if (strcmp(unit, "uJ") == 0) {
    return rate / 1e6;
  }
  if (strcmp(unit, "nJ") == 0) {
    return rate / 1e9;
  }
  return -1;
}

static int state_frequency(const char *state_name, const uint32_t *table,
                           int table_count) {
  if (state_name == NULL) {
    return 0;
  }
  int table_index = -1;
  if (state_name[0] == 'V' &&
      sscanf(state_name, "V%d", &table_index) == 1 && table_index >= 0 &&
      table_index < table_count) {
    return (int)table[table_index];
  }
  for (int index = 0; state_name[index] != '\0'; index++) {
    if (state_name[index] >= '0' && state_name[index] <= '9') {
      int value = atoi(&state_name[index]);
      return value >= 100 ? value : 0;
    }
  }
  return 0;
}

typedef struct {
  int seen;
  int active_valid;
  double active_pct;
  int frequency_valid;
  double frequency_mhz;
} state_metric_t;

static state_metric_t parse_state_metric(CFDictionaryRef item,
                                         const uint32_t *frequencies,
                                         int frequency_count) {
  state_metric_t metric = {0};
  int32_t count = IOReportStateGetCount(item);
  int64_t total_time = 0;
  int64_t active_time = 0;
  double weighted_frequency = 0;
  for (int32_t index = 0; index < count; index++) {
    int64_t residency = IOReportStateGetResidency(item, index);
    if (residency < 0) {
      continue;
    }
    total_time += residency;
    char state_name[64] = {0};
    copy_cf_string(IOReportStateGetNameForIndex(item, index), state_name,
                   sizeof(state_name));
    if (strcmp(state_name, "OFF") == 0 || strcmp(state_name, "IDLE") == 0 ||
        strcmp(state_name, "DOWN") == 0) {
      continue;
    }
    active_time += residency;
    int frequency =
        state_frequency(state_name, frequencies, frequency_count);
    if (frequency > 0) {
      weighted_frequency += (double)frequency * (double)residency;
    }
  }
  metric.seen = 1;
  if (total_time > 0) {
    metric.active_valid = 1;
    metric.active_pct = (double)active_time / (double)total_time * 100.0;
  }
  if (active_time > 0 && weighted_frequency > 0) {
    metric.frequency_valid = 1;
    metric.frequency_mhz = weighted_frequency / (double)active_time;
  }
  return metric;
}

static void select_max_metric(state_metric_t *destination,
                              state_metric_t candidate) {
  if (!candidate.seen) {
    return;
  }
  destination->seen = 1;
  if (candidate.active_valid &&
      (!destination->active_valid ||
       candidate.active_pct > destination->active_pct)) {
    destination->active_valid = 1;
    destination->active_pct = candidate.active_pct;
  }
  if (candidate.frequency_valid &&
      (!destination->frequency_valid ||
       candidate.frequency_mhz > destination->frequency_mhz)) {
    destination->frequency_valid = 1;
    destination->frequency_mhz = candidate.frequency_mhz;
  }
}

static void assign_metric(int *frequency_valid, double *frequency,
                          int *active_valid, double *active,
                          state_metric_t metric) {
  *frequency_valid = metric.frequency_valid;
  *frequency = metric.frequency_mhz;
  *active_valid = metric.active_valid;
  *active = metric.active_pct;
}

static void parse_ioreport_delta(CFDictionaryRef delta, double duration_ms,
                                 psx_native_result_t *result) {
  CFArrayRef channels =
      (CFArrayRef)CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
  if (channels == NULL) {
    result->ioreport_status = PSX_SOURCE_READ_FAILED;
    return;
  }

  double cpu_total = 0;
  double cpu_typed = 0;
  double gpu_named = 0;
  double gpu_alias = 0;
  int cpu_total_seen = 0;
  int cpu_typed_seen = 0;
  int gpu_named_seen = 0;
  int gpu_alias_seen = 0;
  state_metric_t e_metric = {0};
  state_metric_t p_metric = {0};
  state_metric_t s_metric = {0};
  state_metric_t m_metric = {0};
  state_metric_t gpu_metric = {0};

  CFIndex count = CFArrayGetCount(channels);
  for (CFIndex index = 0; index < count; index++) {
    CFDictionaryRef item =
        (CFDictionaryRef)CFArrayGetValueAtIndex(channels, index);
    char group[64] = {0};
    char subgroup[96] = {0};
    char name[256] = {0};
    copy_cf_string(IOReportChannelGetGroup(item), group, sizeof(group));
    copy_cf_string(IOReportChannelGetSubGroup(item), subgroup,
                   sizeof(subgroup));
    copy_cf_string(IOReportChannelGetChannelName(item), name, sizeof(name));

    if (strcmp(group, "Energy Model") == 0 ||
        strcmp(group, "Energy Counters") == 0) {
      int64_t raw = IOReportSimpleGetIntegerValue(item, 0);
      double watts = energy_to_watts(
          raw, IOReportChannelGetUnitLabel(item), duration_ms);
      if (watts < 0) {
        continue;
      }
      int typed_cpu = strstr(name, "ECPU Energy") != NULL ||
                      strstr(name, "PCPU Energy") != NULL ||
                      strstr(name, "MCPU Energy") != NULL ||
                      strstr(name, "eCPUs Energy") != NULL ||
                      strstr(name, "pCPUs Energy") != NULL ||
                      strstr(name, "mCPUs Energy") != NULL;
      if (typed_cpu) {
        cpu_typed += watts;
        cpu_typed_seen = 1;
      } else if (strstr(name, "CPU Energy") != NULL) {
        cpu_total += watts;
        cpu_total_seen = 1;
      } else if (strcmp(name, "GPU Energy") == 0) {
        gpu_named += watts;
        gpu_named_seen = 1;
      } else if (strcmp(name, "GPU") == 0) {
        gpu_alias += watts;
        gpu_alias_seen = 1;
      }
      continue;
    }

    if (strcmp(group, "GPU Stats") == 0 &&
        strcmp(subgroup, "GPU Performance States") == 0 &&
        strcmp(name, "GPUPH") == 0) {
      select_max_metric(&gpu_metric,
                        parse_state_metric(item, g_gpu_frequencies,
                                           g_gpu_frequency_count));
      continue;
    }

    if (strcmp(group, "CPU Stats") != 0 ||
        strcmp(subgroup, "CPU Complex Performance States") != 0) {
      continue;
    }
    int is_m = strstr(name, "MCPU") != NULL;
    int is_e = strstr(name, "ECPU") != NULL ||
               (!is_m && strcmp(name, "CPU0") == 0);
    int is_p = strstr(name, "PCPU") != NULL ||
               (!is_m && strcmp(name, "CPU1") == 0);
    int is_s = strstr(name, "SCPU") != NULL;
    if (is_e) {
      select_max_metric(&e_metric,
                        parse_state_metric(item, g_e_frequencies,
                                           g_e_frequency_count));
    } else if (is_m) {
      select_max_metric(&m_metric,
                        parse_state_metric(item, g_s_frequencies,
                                           g_s_frequency_count));
    } else if (is_p) {
      select_max_metric(&p_metric,
                        parse_state_metric(item, g_p_frequencies,
                                           g_p_frequency_count));
    } else if (is_s) {
      select_max_metric(&s_metric,
                        parse_state_metric(item, g_s_frequencies,
                                           g_s_frequency_count));
    }
  }

  if (m_metric.seen) {
    state_metric_t super_metric = p_metric;
    p_metric = m_metric;
    if (super_metric.seen) {
      s_metric = super_metric;
    }
  }

  assign_metric(&result->e_cluster_freq_valid, &result->e_cluster_freq_mhz,
                &result->e_cluster_active_valid,
                &result->e_cluster_active_pct, e_metric);
  assign_metric(&result->p_cluster_freq_valid, &result->p_cluster_freq_mhz,
                &result->p_cluster_active_valid,
                &result->p_cluster_active_pct, p_metric);
  assign_metric(&result->s_cluster_freq_valid, &result->s_cluster_freq_mhz,
                &result->s_cluster_active_valid,
                &result->s_cluster_active_pct, s_metric);
  assign_metric(&result->gpu_freq_valid, &result->gpu_freq_mhz,
                &result->gpu_active_valid, &result->gpu_active_pct,
                gpu_metric);

  if (cpu_total_seen || cpu_typed_seen) {
    result->cpu_power_valid = 1;
    result->cpu_power_w = cpu_total_seen ? cpu_total : cpu_typed;
  }
  if (gpu_named_seen || gpu_alias_seen) {
    result->gpu_power_valid = 1;
    result->gpu_power_w = gpu_named_seen ? gpu_named : gpu_alias;
  }
  result->ioreport_status = PSX_SOURCE_OK;
}

int psx_native_open(void) {
  @autoreleasepool {
    mach_timebase_info(&g_timebase);
    g_window_status = initialize_ioreport();
    if (g_window_status == PSX_SOURCE_OK) {
      load_frequency_tables();
    }
    g_smc_connection = psx_smc_open();
    discover_temperature_keys();
  }
  return 0;
}

int psx_native_begin(void) {
  psx_native_abort();
  if (g_subscription == NULL || g_channels == NULL) {
    g_window_status = PSX_SOURCE_UNAVAILABLE;
    return 0;
  }
  @autoreleasepool {
    g_first_sample =
        IOReportCreateSamples(g_subscription, g_channels, NULL);
    g_first_tick = mach_absolute_time();
  }
  g_window_status = g_first_sample == NULL ? PSX_SOURCE_READ_FAILED
                                           : PSX_SOURCE_OK;
  return 0;
}

int psx_native_finish(psx_native_result_t *result) {
  if (result == NULL) {
    return -1;
  }
  memset(result, 0, sizeof(*result));
  result->ioreport_status = g_window_status;
  result->smc_status = PSX_SOURCE_UNAVAILABLE;
  result->thermal_status = PSX_SOURCE_UNAVAILABLE;
  result->battery_status = PSX_SOURCE_UNAVAILABLE;

  @autoreleasepool {
    fill_public_sources(result);
    fill_smc_sources(result);

    if (g_first_sample == NULL || g_window_status != PSX_SOURCE_OK) {
      return 0;
    }
    CFDictionaryRef second =
        IOReportCreateSamples(g_subscription, g_channels, NULL);
    uint64_t second_tick = mach_absolute_time();
    if (second == NULL) {
      psx_native_abort();
      result->ioreport_status = PSX_SOURCE_READ_FAILED;
      return 0;
    }
    CFDictionaryRef delta =
        IOReportCreateSamplesDelta(g_first_sample, second, NULL);
    CFRelease(second);
    CFRelease(g_first_sample);
    g_first_sample = NULL;
    if (delta == NULL) {
      result->ioreport_status = PSX_SOURCE_READ_FAILED;
      return 0;
    }

    double duration_ms = 0;
    if (g_timebase.denom != 0) {
      duration_ms = (double)(second_tick - g_first_tick) *
                    (double)g_timebase.numer / (double)g_timebase.denom / 1e6;
    }
    parse_ioreport_delta(delta, duration_ms, result);
    CFRelease(delta);
  }
  return 0;
}

void psx_native_abort(void) {
  if (g_first_sample != NULL) {
    CFRelease(g_first_sample);
    g_first_sample = NULL;
  }
  g_first_tick = 0;
}

void psx_native_close(void) {
  psx_native_abort();
  if (g_subscription != NULL) {
    CFRelease(g_subscription);
    g_subscription = NULL;
  }
  if (g_channels != NULL) {
    CFRelease(g_channels);
    g_channels = NULL;
  }
  if (g_smc_connection != IO_OBJECT_NULL) {
    psx_smc_close(g_smc_connection);
    g_smc_connection = IO_OBJECT_NULL;
  }
  g_cpu_temp_key_count = 0;
  g_gpu_temp_key_count = 0;
  g_soc_temp_key_count = 0;
}
