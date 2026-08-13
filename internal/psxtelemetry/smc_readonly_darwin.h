// Copyright (c) 2024-2026 Carsen Klock
// SPDX-License-Identifier: MIT

#ifndef PSX_TELEMETRY_SMC_READONLY_DARWIN_H
#define PSX_TELEMETRY_SMC_READONLY_DARWIN_H

#include <IOKit/IOKitLib.h>

io_connect_t psx_smc_open(void);
void psx_smc_close(io_connect_t connection);
int psx_smc_key_count(io_connect_t connection, int *count);
int psx_smc_key_at(io_connect_t connection, int index, char key[5]);
int psx_smc_float(io_connect_t connection, const char key[5], double *value);
int psx_smc_is_float_key(io_connect_t connection, const char key[5]);

#endif
