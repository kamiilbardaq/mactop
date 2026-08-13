// Copyright (c) 2024-2026 Carsen Klock
// SPDX-License-Identifier: MIT
// Adapted for the PSX telemetry derivative as a read-only translation unit.

#include "smc_readonly_darwin.h"

#include <mach/mach.h>
#include <stdint.h>
#include <string.h>

enum {
  PSX_SMC_USER_CLIENT_INDEX = 2,
  PSX_SMC_READ_BYTES = 5,
  PSX_SMC_READ_INDEX = 8,
  PSX_SMC_READ_KEY_INFO = 9
};

typedef struct {
  uint32_t data_size;
  uint32_t data_type;
  uint8_t attributes;
} psx_smc_key_info_t;

typedef struct {
  uint8_t major;
  uint8_t minor;
  uint8_t build;
  uint8_t reserved;
  uint16_t release;
} psx_smc_version_t;

typedef struct {
  uint16_t version;
  uint16_t length;
  uint32_t cpu_limit;
  uint32_t gpu_limit;
  uint32_t memory_limit;
} psx_smc_limit_t;

typedef struct {
  uint32_t key;
  psx_smc_version_t version;
  psx_smc_limit_t limit;
  psx_smc_key_info_t key_info;
  uint8_t result;
  uint8_t status;
  uint8_t command;
  uint32_t index;
  uint8_t bytes[32];
} psx_smc_data_t;

static uint32_t psx_fourcc(const char value[4]) {
  return ((uint32_t)(uint8_t)value[0] << 24) |
         ((uint32_t)(uint8_t)value[1] << 16) |
         ((uint32_t)(uint8_t)value[2] << 8) | (uint32_t)(uint8_t)value[3];
}

static int psx_smc_call(io_connect_t connection, psx_smc_data_t *input,
                        psx_smc_data_t *output) {
  size_t output_size = sizeof(*output);
  kern_return_t status = IOConnectCallStructMethod(
      connection, PSX_SMC_USER_CLIENT_INDEX, input, sizeof(*input), output,
      &output_size);
  return status == kIOReturnSuccess && output->result == 0 ? 0 : -1;
}

static int psx_smc_key_info(io_connect_t connection, const char key[5],
                            psx_smc_key_info_t *key_info) {
  psx_smc_data_t input;
  psx_smc_data_t output;
  memset(&input, 0, sizeof(input));
  memset(&output, 0, sizeof(output));

  input.key = psx_fourcc(key);
  input.command = PSX_SMC_READ_KEY_INFO;
  if (psx_smc_call(connection, &input, &output) != 0) {
    return -1;
  }
  *key_info = output.key_info;
  return 0;
}

static int psx_smc_read(io_connect_t connection, const char key[5],
                        psx_smc_data_t *value) {
  psx_smc_data_t input;
  psx_smc_data_t output;
  memset(&input, 0, sizeof(input));
  memset(&output, 0, sizeof(output));
  memset(value, 0, sizeof(*value));

  if (psx_smc_key_info(connection, key, &value->key_info) != 0) {
    return -1;
  }
  input.key = psx_fourcc(key);
  input.key_info.data_size = value->key_info.data_size;
  input.command = PSX_SMC_READ_BYTES;
  if (psx_smc_call(connection, &input, &output) != 0) {
    return -1;
  }

  memcpy(value->bytes, output.bytes, sizeof(value->bytes));
  return 0;
}

io_connect_t psx_smc_open(void) {
  CFMutableDictionaryRef match = IOServiceMatching("AppleSMC");
  io_iterator_t iterator = IO_OBJECT_NULL;
  if (match == NULL ||
      IOServiceGetMatchingServices(kIOMainPortDefault, match, &iterator) !=
          kIOReturnSuccess) {
    return IO_OBJECT_NULL;
  }

  io_object_t service = IOIteratorNext(iterator);
  IOObjectRelease(iterator);
  if (service == IO_OBJECT_NULL) {
    return IO_OBJECT_NULL;
  }

  io_connect_t connection = IO_OBJECT_NULL;
  kern_return_t status =
      IOServiceOpen(service, mach_task_self(), 0, &connection);
  IOObjectRelease(service);
  return status == kIOReturnSuccess ? connection : IO_OBJECT_NULL;
}

void psx_smc_close(io_connect_t connection) {
  if (connection != IO_OBJECT_NULL) {
    IOServiceClose(connection);
  }
}

int psx_smc_key_count(io_connect_t connection, int *count) {
  psx_smc_data_t value;
  const char key[5] = "#KEY";
  if (count == NULL || psx_smc_read(connection, key, &value) != 0) {
    return -1;
  }
  *count = ((int)value.bytes[0] << 24) | ((int)value.bytes[1] << 16) |
           ((int)value.bytes[2] << 8) | (int)value.bytes[3];
  return *count >= 0 ? 0 : -1;
}

int psx_smc_key_at(io_connect_t connection, int index, char key[5]) {
  psx_smc_data_t input;
  psx_smc_data_t output;
  if (key == NULL || index < 0) {
    return -1;
  }
  memset(&input, 0, sizeof(input));
  memset(&output, 0, sizeof(output));
  input.command = PSX_SMC_READ_INDEX;
  input.index = (uint32_t)index;
  if (psx_smc_call(connection, &input, &output) != 0) {
    return -1;
  }
  key[0] = (char)((output.key >> 24) & 0xff);
  key[1] = (char)((output.key >> 16) & 0xff);
  key[2] = (char)((output.key >> 8) & 0xff);
  key[3] = (char)(output.key & 0xff);
  key[4] = '\0';
  return 0;
}

int psx_smc_is_float_key(io_connect_t connection, const char key[5]) {
  psx_smc_key_info_t key_info;
  if (psx_smc_key_info(connection, key, &key_info) != 0) {
    return 0;
  }
  return key_info.data_type == psx_fourcc("flt ") &&
         key_info.data_size >= sizeof(float);
}

int psx_smc_float(io_connect_t connection, const char key[5], double *value) {
  psx_smc_data_t data;
  if (value == NULL || psx_smc_read(connection, key, &data) != 0 ||
      data.key_info.data_type != psx_fourcc("flt ") ||
      data.key_info.data_size < sizeof(float)) {
    return -1;
  }
  float decoded = 0;
  memcpy(&decoded, data.bytes, sizeof(decoded));
  *value = (double)decoded;
  return 0;
}
