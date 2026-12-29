// Finds the Metal device and the concrete command buffer class, then installs the parts that need them.
#pragma once
#include "settings.h"

// Call from the library's constructor, only when settings.enabled: the device-level hooks that must see the game's
// first textures and pipelines. Logs "boost: pipeline hooks on" when they are in.
void boost_metal_early(boost_settings_t s);
// Call on the main queue after launch, only when settings.enabled: command-buffer hooks.
void boost_metal_start(boost_settings_t s);
