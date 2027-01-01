// Memory trim: the game keeps every upload page and dynamic buffer it ever made, for as long as it runs. This lets go of those
// it hasn't needed for a while, and keeps the upload pages away from small buffers that would take a whole one. It works on the game's
// own list of free pages, so only in a build of the game whose row in builds.c has its addresses.
#pragma once
#include <objc/runtime.h>
#include <stdbool.h>
#include <stddef.h>
#include "builds.h"

// Hooks commit on the concrete command buffer class, after every other hook of it: the trim runs in the game's own commits, about
// 10 a frame. The game uses its renderer right after them, so it is there, and with it the pool.
void pool_install(Class commandBufferClass);
// Call after pool_install, with the row of the game's build, or NULL. Starts the trim if the row has the pool's addresses, else logs that
// it stays off in the build called label.
void pool_start(const boost_build_t *build, const char *label);
// Call before the device makes a buffer, with the address the call returns to. If the game's pool asks for an upload page and boost
// holds one, returns it, for the caller to own, and no buffer is to be made. Else NULL. Any thread, never waits.
void *pool_take(size_t length, size_t options, const void *caller);
// The bytes the game has allocated by its own count, once pool_start got a row with its address. Else false.
bool pool_allocated(unsigned long long *bytes);
// Call for each buffer the device makes: counts those like the ones that go, for the log.
void pool_made(size_t length, size_t options);
// Logs what the pool holds, if the trim has looked at it since the last call. Any thread.
void pool_log(void);
