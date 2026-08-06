#pragma once

#include <AP_HAL/AP_HAL_Boards.h>
#include <AP_SerialManager/AP_SerialManager_config.h>
#include <AP_Vehicle/AP_Vehicle_config.h>

/*
  Production external-parameter policy is intended for zero-trust
  operator firmware. Lua scripting is compiled out by default because
  its Parameter API has direct AP_Param access and does not pass through
  the GCS external exposure policy.

  A future manufacturer-only build may explicitly opt in after adding
  authenticated script loading and equivalent parameter enforcement.
 */
#ifndef AP_EXTERNAL_PARAM_POLICY_ENABLED
#define AP_EXTERNAL_PARAM_POLICY_ENABLED 0
#endif

#ifndef AP_EXTERNAL_PARAM_POLICY_ALLOW_SCRIPTING
#define AP_EXTERNAL_PARAM_POLICY_ALLOW_SCRIPTING 0
#endif

#ifndef AP_SCRIPTING_ENABLED
#if AP_EXTERNAL_PARAM_POLICY_ENABLED
#define AP_SCRIPTING_ENABLED 0
#else
#define AP_SCRIPTING_ENABLED (HAL_PROGRAM_SIZE_LIMIT_KB > 1024)
#endif
#endif

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && \
    AP_SCRIPTING_ENABLED && \
    !AP_EXTERNAL_PARAM_POLICY_ALLOW_SCRIPTING
#error "External parameter policy requires scripting disabled"
#endif

#if AP_SCRIPTING_ENABLED
    #include <AP_Filesystem/AP_Filesystem_config.h>
    // enumerate all of the possible places we can read a script from.
    #if !AP_FILESYSTEM_POSIX_ENABLED && !AP_FILESYSTEM_FATFS_ENABLED && !AP_FILESYSTEM_ESP32_ENABLED && !AP_FILESYSTEM_ROMFS_ENABLED && !AP_FILESYSTEM_LITTLEFS_ENABLED
        #error "Scripting requires a filesystem"
    #endif
#endif

#ifndef AP_SCRIPTING_SERIALDEVICE_ENABLED
#define AP_SCRIPTING_SERIALDEVICE_ENABLED AP_SERIALMANAGER_REGISTER_ENABLED && (HAL_PROGRAM_SIZE_LIMIT_KB>1024)
#endif

// bindings configuration
#ifndef AP_SCRIPTING_BINDING_MOTORS_ENABLED
#define AP_SCRIPTING_BINDING_MOTORS_ENABLED (AP_SCRIPTING_ENABLED && AP_VEHICLE_ENABLED)
#endif

#ifndef AP_SCRIPTING_BINDING_VEHICLE_ENABLED
#define AP_SCRIPTING_BINDING_VEHICLE_ENABLED 1
#endif  // AP_SCRIPTING_BINDING_VEHICLE_ENABLED
