#pragma once

#include <AP_HAL/AP_HAL_Boards.h>

#ifndef AP_FRSKY_TELEM_ENABLED
#define AP_FRSKY_TELEM_ENABLED 1
#endif

#ifndef AP_FRSKY_D_TELEM_ENABLED
#define AP_FRSKY_D_TELEM_ENABLED AP_FRSKY_TELEM_ENABLED
#endif

#ifndef AP_FRSKY_SPORT_TELEM_ENABLED
#define AP_FRSKY_SPORT_TELEM_ENABLED AP_FRSKY_TELEM_ENABLED
#endif

#ifndef AP_FRSKY_SPORT_PASSTHROUGH_ENABLED
#define AP_FRSKY_SPORT_PASSTHROUGH_ENABLED AP_FRSKY_SPORT_TELEM_ENABLED
#endif

#ifndef HAL_WITH_FRSKY_TELEM_BIDIRECTIONAL
#define HAL_WITH_FRSKY_TELEM_BIDIRECTIONAL AP_FRSKY_SPORT_PASSTHROUGH_ENABLED

/*
  FrSky telemetry may remain enabled in production, but bidirectional
  MAVLite parameter reads and writes must not bypass the external
  parameter exposure policy.
 */
#ifndef AP_EXTERNAL_PARAM_POLICY_ENABLED
#define AP_EXTERNAL_PARAM_POLICY_ENABLED 0
#endif

#ifndef AP_FRSKY_MAVLITE_PARAM_ENABLED
#if AP_EXTERNAL_PARAM_POLICY_ENABLED
#define AP_FRSKY_MAVLITE_PARAM_ENABLED 0
#else
#define AP_FRSKY_MAVLITE_PARAM_ENABLED \
    HAL_WITH_FRSKY_TELEM_BIDIRECTIONAL
#endif
#endif

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && \
    AP_FRSKY_MAVLITE_PARAM_ENABLED
#error "External parameter policy forbids FrSky MAVLite PARAM access"
#endif
#endif

/*
  Bidirectional FrSky MAVLite COMMAND_LONG can change vehicle mode,
  fence state, sensor calibration and reboot the vehicle. Zero-trust
  operator firmware disables this command surface while retaining
  normal FrSky flight telemetry.
 */
#ifndef AP_FRSKY_MAVLITE_COMMAND_ENABLED
#if AP_EXTERNAL_PARAM_POLICY_ENABLED
#define AP_FRSKY_MAVLITE_COMMAND_ENABLED 0
#else
#define AP_FRSKY_MAVLITE_COMMAND_ENABLED \
    HAL_WITH_FRSKY_TELEM_BIDIRECTIONAL
#endif
#endif

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && \
    AP_FRSKY_MAVLITE_COMMAND_ENABLED
#error "External parameter policy forbids FrSky MAVLite commands"
#endif
