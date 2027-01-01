// settings.json: Boost's on/off settings, written by the app's Settings window.
#pragma once
#include <stdbool.h>

typedef struct { bool enabled, concurrent_compute, notch, small_passes, merge_passes, trim_memory, layer_scaling; } boost_settings_t;

// Reads the file at path. All settings default to on but layer_scaling, which makes the picture a little softer. A key
// counts only if its JSON value is a boolean.
// A missing, unreadable or malformed file (or one that is not a JSON object) gives the defaults.
boost_settings_t boost_settings_read(const char *path);

// $HOME/Library/Application Support/poe2-mac-boost (NULL if HOME is not set).
const char *boost_folder(void);

// <folder>/settings.json (NULL if HOME is not set).
const char *boost_settings_path(void);
