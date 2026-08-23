// Copyright (c) 2026 SLKASS CITY contributors
// SPDX-License-Identifier: MIT

#import <Foundation/Foundation.h>

#include "native_readonly_darwin.h"

int psx_public_thermal_state(int *state) {
  if (state == NULL) {
    return -1;
  }
  @autoreleasepool {
    switch ([[NSProcessInfo processInfo] thermalState]) {
    case NSProcessInfoThermalStateNominal:
      *state = 0;
      return 0;
    case NSProcessInfoThermalStateFair:
      *state = 1;
      return 0;
    case NSProcessInfoThermalStateSerious:
      *state = 2;
      return 0;
    case NSProcessInfoThermalStateCritical:
      *state = 3;
      return 0;
    default:
      return -1;
    }
  }
}
