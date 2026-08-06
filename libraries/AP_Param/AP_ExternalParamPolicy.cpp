/*
   External AP_Param exposure policy implementation.
 */

#include "AP_ExternalParamPolicy.h"

#include <string.h>

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES

/*
  Temporary entries used only by the later SITL policy test.

  Production firmware must not enable AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES.
 */
static const AP_ExternalParamPolicy::Entry exposed_entries[] {
    {
        "LOG_BITMASK",
        "LOG_BITMASK",
        AP_ExternalParamPolicy::Access::ReadOnly,
        false,
        0.0f,
        0.0f,
        true,
    },
    {
        /*
          Deliberately invalid entry for the C3 SITL test.

          A broken internal name must fail closed and must not affect
          the external parameter count or virtual indexes.
         */
        "INVALID_TEST",
        "NO_SUCH_PARAM",
        AP_ExternalParamPolicy::Access::ReadWrite,
        false,
        0.0f,
        0.0f,
        true,
    },
    {
        // External alias used only to verify that the public name may
        // differ from the internal AP_Param name.
        "TELEM_DELAY",
        "MAV_TELEM_DELAY",
        AP_ExternalParamPolicy::Access::ReadWrite,
        true,
        0.0f,
        30.0f,
        true,
    },
};

#endif

uint16_t AP_ExternalParamPolicy::count()
{
#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    uint16_t valid_count = 0;
    const uint16_t raw_count =
        sizeof(exposed_entries) / sizeof(exposed_entries[0]);

    for (uint16_t i = 0; i < raw_count; i++) {
        const Entry *entry = &exposed_entries[i];
        enum ap_var_type param_type;

        if (can_read(entry) && resolve(entry, &param_type) != nullptr) {
            valid_count++;
        }
    }

    return valid_count;
#else
    return 0;
#endif
}

const AP_ExternalParamPolicy::Entry *
AP_ExternalParamPolicy::entry_by_index(uint16_t index)
{
#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    uint16_t valid_index = 0;
    const uint16_t raw_count =
        sizeof(exposed_entries) / sizeof(exposed_entries[0]);

    for (uint16_t i = 0; i < raw_count; i++) {
        const Entry *entry = &exposed_entries[i];
        enum ap_var_type param_type;

        if (!can_read(entry) || resolve(entry, &param_type) == nullptr) {
            continue;
        }

        if (valid_index == index) {
            return entry;
        }

        valid_index++;
    }
#else
    (void)index;
#endif

    return nullptr;
}

int16_t AP_ExternalParamPolicy::index_of(const Entry *entry)
{
    if (entry == nullptr) {
        return -1;
    }

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    uint16_t valid_index = 0;
    const uint16_t raw_count =
        sizeof(exposed_entries) / sizeof(exposed_entries[0]);

    for (uint16_t i = 0; i < raw_count; i++) {
        const Entry *candidate = &exposed_entries[i];
        enum ap_var_type param_type;

        if (!can_read(candidate) ||
            resolve(candidate, &param_type) == nullptr) {
            continue;
        }

        if (entry == candidate) {
            return int16_t(valid_index);
        }

        valid_index++;
    }
#endif

    return -1;
}

const AP_ExternalParamPolicy::Entry *
AP_ExternalParamPolicy::find_by_external_name(
    const char *external_name)
{
    if (external_name == nullptr) {
        return nullptr;
    }

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    const uint16_t raw_count =
        sizeof(exposed_entries) / sizeof(exposed_entries[0]);

    for (uint16_t i = 0; i < raw_count; i++) {
        const Entry *entry = &exposed_entries[i];
        enum ap_var_type param_type;

        if (!can_read(entry) ||
            resolve(entry, &param_type) == nullptr) {
            continue;
        }

        if (strcmp(entry->external_name, external_name) == 0) {
            return entry;
        }
    }
#else
    (void)external_name;
#endif

    return nullptr;
}

const AP_ExternalParamPolicy::Entry *
AP_ExternalParamPolicy::find_by_internal_name(
    const char *internal_name)
{
    if (internal_name == nullptr) {
        return nullptr;
    }

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    const uint16_t raw_count =
        sizeof(exposed_entries) / sizeof(exposed_entries[0]);

    for (uint16_t i = 0; i < raw_count; i++) {
        const Entry *entry = &exposed_entries[i];
        enum ap_var_type param_type;

        if (!can_read(entry) ||
            resolve(entry, &param_type) == nullptr) {
            continue;
        }

        if (strcmp(entry->internal_name, internal_name) == 0) {
            return entry;
        }
    }
#else
    (void)internal_name;
#endif

    return nullptr;
}

bool AP_ExternalParamPolicy::can_read(const Entry *entry)
{
    return enabled() && entry != nullptr;
}

bool AP_ExternalParamPolicy::can_write(const Entry *entry)
{
    return can_read(entry) && entry->access == Access::ReadWrite;
}

AP_ExternalParamPolicy::WriteResult
AP_ExternalParamPolicy::validate_write(
    const Entry *entry,
    float value,
    bool vehicle_armed)
{
    if (!can_write(entry) || !entry->write_range_enabled) {
        return WriteResult::PermissionDenied;
    }

    if (entry->disarmed_only && vehicle_armed) {
        return WriteResult::PermissionDenied;
    }

    if (entry->write_min > entry->write_max ||
        value < entry->write_min ||
        value > entry->write_max) {
        return WriteResult::ValueOutOfRange;
    }

    return WriteResult::Allowed;
}

AP_Param *AP_ExternalParamPolicy::resolve(
    const Entry *entry,
    enum ap_var_type *ptype,
    uint16_t *flags)
{
    if (!can_read(entry) || ptype == nullptr) {
        return nullptr;
    }

    return AP_Param::find(entry->internal_name, ptype, flags);
}
