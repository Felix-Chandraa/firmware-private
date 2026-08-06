/*
   External AP_Param exposure policy.

   Parameters are hidden by default. Only entries explicitly present in
   this policy may be enumerated, read or written through external
   parameter protocols.
 */

#pragma once

#include <stdint.h>

#include "AP_Param.h"

#ifndef AP_EXTERNAL_PARAM_POLICY_ENABLED
#define AP_EXTERNAL_PARAM_POLICY_ENABLED 0
#endif

#ifndef AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
#define AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES 0
#endif

class AP_ExternalParamPolicy {
public:
    enum class Access : uint8_t {
        ReadOnly,
        ReadWrite,
    };

    enum class WriteResult : uint8_t {
        Allowed,
        PermissionDenied,
        ValueOutOfRange,
    };

    struct Entry {
        const char *external_name;
        const char *internal_name;
        Access access;

        /*
          ReadWrite entries fail closed unless an explicit write
          range is enabled.
         */
        bool write_range_enabled;
        float write_min;
        float write_max;
        bool disarmed_only;
    };

    static constexpr bool enabled()
    {
        return AP_EXTERNAL_PARAM_POLICY_ENABLED != 0;
    }

    static uint16_t count();

    static const Entry *entry_by_index(uint16_t index);
    static const Entry *find_by_external_name(const char *name);
    static const Entry *find_by_internal_name(const char *name);
    static int16_t index_of(const Entry *entry);

    static bool can_read(const Entry *entry);
    static bool can_write(const Entry *entry);

    static WriteResult validate_write(
        const Entry *entry,
        float value,
        bool vehicle_armed);

    static AP_Param *resolve(
        const Entry *entry,
        enum ap_var_type *ptype,
        uint16_t *flags = nullptr);
};
