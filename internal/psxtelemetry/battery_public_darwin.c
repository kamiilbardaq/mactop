// Copyright (c) 2024-2026 Carsen Klock
// SPDX-License-Identifier: MIT
// Adapted for the PSX telemetry derivative without device identifiers.

#include "native_readonly_darwin.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>

int psx_public_battery(int *present, int *percent_valid, int *percent,
                       int *source_valid, int *source) {
  if (present == NULL || percent_valid == NULL || percent == NULL ||
      source_valid == NULL || source == NULL) {
    return -1;
  }
  *present = 0;
  *percent_valid = 0;
  *percent = 0;
  *source_valid = 0;
  *source = 0;

  CFTypeRef info = IOPSCopyPowerSourcesInfo();
  if (info == NULL) {
    return -1;
  }

  CFStringRef providing = IOPSGetProvidingPowerSourceType(info);
  if (providing != NULL) {
    if (CFStringCompare(providing, CFSTR(kIOPSACPowerValue), 0) ==
        kCFCompareEqualTo) {
      *source = 1;
      *source_valid = 1;
    } else if (CFStringCompare(providing, CFSTR(kIOPSBatteryPowerValue), 0) ==
               kCFCompareEqualTo) {
      *source = 2;
      *source_valid = 1;
    } else if (CFStringCompare(providing, CFSTR("UPS Power"), 0) ==
               kCFCompareEqualTo) {
      *source = 3;
      *source_valid = 1;
    }
  }

  CFArrayRef list = IOPSCopyPowerSourcesList(info);
  if (list == NULL) {
    CFRelease(info);
    return -1;
  }

  CFIndex count = CFArrayGetCount(list);
  for (CFIndex index = 0; index < count; index++) {
    CFDictionaryRef description =
        IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, index));
    if (description == NULL) {
      continue;
    }
    CFStringRef type = CFDictionaryGetValue(description, CFSTR(kIOPSTypeKey));
    if (type == NULL ||
        CFStringCompare(type, CFSTR(kIOPSInternalBatteryType), 0) !=
            kCFCompareEqualTo) {
      continue;
    }

    *present = 1;
    CFNumberRef current =
        CFDictionaryGetValue(description, CFSTR(kIOPSCurrentCapacityKey));
    CFNumberRef maximum =
        CFDictionaryGetValue(description, CFSTR(kIOPSMaxCapacityKey));
    int current_value = 0;
    int maximum_value = 0;
    if (current != NULL && maximum != NULL &&
        CFNumberGetValue(current, kCFNumberIntType, &current_value) &&
        CFNumberGetValue(maximum, kCFNumberIntType, &maximum_value) &&
        maximum_value > 0) {
      int calculated = (current_value * 100) / maximum_value;
      if (calculated >= 0 && calculated <= 100) {
        *percent = calculated;
        *percent_valid = 1;
      }
    }
    break;
  }

  CFRelease(list);
  CFRelease(info);
  return 0;
}
