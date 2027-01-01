#pragma once
#include <stdint.h>

int hd_display_profile_available(const char *path);
// Read-only, full ColorSync validation for a selected file, not for menu enumeration.
int hd_display_profile_verified(const char *path);
// On success, free both returned strings. A null selection means system default.
int hd_read_color_profile(uint32_t displayID, char **factoryPath, char **selection);
// Synchronous guard runs after full ICC verification and immediately before commit.
int hd_apply_color_profile(uint32_t displayID, const char *path, int (^ready)(void));
int hd_prevent_sleep(int enable);
int hd_sleep_prevented(void);
int hd_activation_available(void);
int hd_set_temporary_connection(uint32_t id, int enabled);
