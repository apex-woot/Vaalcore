// Memory trim: the game keeps every upload page and dynamic buffer it ever made, for as long as it runs. This lets go of those
// it hasn't needed for a while. It works on the game's own list of free pages, so only in the one build of the game it was read in.
#pragma once
#include <objc/runtime.h>
#include <stddef.h>

// Hooks commit on the concrete command buffer class, after every other hook of it: the trim runs in the commits of the game's
// present method, about 0.1 us each. The game uses its renderer right after them, so it is there, and with it the pool.
void pool_install(Class commandBufferClass);
// Call after pool_install. Hashes the game's executable at exe: slow, so not on the main thread. Starts the trim if it is that
// build, else logs that it stays off.
void pool_start(const char *exe);
// Call for each buffer the device makes: counts those like the ones that go, for the log.
void pool_made(size_t length, size_t options);
// Logs what the pool holds, if the trim has looked at it since the last call. Any thread.
void pool_log(void);
