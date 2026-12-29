// Fullscreen render size fix for Macs with a camera notch (notch.m).
#pragma once
#include <stdbool.h>

// Call from the library constructor, before the game reads its config.
// on: the fix (config height below the notch, learned heights, fullscreen re-entry hook), each change recorded in
//     notch.json. off: puts back what the fix wrote (notchrec_undo on the game's config), installs nothing.
void notch_start(bool on);
#ifdef BOOST_DEV
#include <stddef.h>
void notch_dev_state(char *out, size_t n);  // the game's resolution setting and the mode switch state (dev build)
#endif
