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
    },
    {
        // External alias used only to verify that the public name may
        // differ from the internal AP_Param name.
        "TELEM_DELAY",
        "MAV_TELEM_DELAY",
        AP_ExternalParamPolicy::Access::ReadWrite,
    },
};

#endif

uint16_t AP_ExternalParamPolicy::count()
{
#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    return sizeof(exposed_entries) / sizeof(exposed_entries[0]);
#else
    return 0;
#endif
}

const AP_ExternalParamPolicy::Entry *
AP_ExternalParamPolicy::entry_by_index(uint16_t index)
{
#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    if (index < count()) {
        return &exposed_entries[index];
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
    for (uint16_t i = 0; i < count(); i++) {
        if (entry == &exposed_entries[i]) {
            return int16_t(i);
        }
    }
#endif

    return -1;
}

const AP_ExternalParamPolicy::Entry *
AP_ExternalParamPolicy::find_by_external_name(const char *name)
{
    if (name == nullptr) {
        return nullptr;
    }

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    for (uint16_t i = 0; i < count(); i++) {
        if (strcmp(name, exposed_entries[i].external_name) == 0) {
            return &exposed_entries[i];
        }
    }
#endif

    return nullptr;
}

const AP_ExternalParamPolicy::Entry *
AP_ExternalParamPolicy::find_by_internal_name(const char *name)
{
    if (name == nullptr) {
        return nullptr;
    }

#if AP_EXTERNAL_PARAM_POLICY_ENABLED && AP_EXTERNAL_PARAM_POLICY_TEST_ENTRIES
    for (uint16_t i = 0; i < count(); i++) {
        if (strcmp(name, exposed_entries[i].internal_name) == 0) {
            return &exposed_entries[i];
        }
    }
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
