// The game builds boost knows: all that is tied to one build of the game is in its row. An update of the game means one new row
// (docs/how-it-works.md, "After a game update"). In a build without a row, or without the values for a part, that part stays off and
// logs it.
#pragma once
#include <stdbool.h>
#include <stdint.h>
enum { BOOST_COMMITS = 7 };
typedef struct {
    const char *sha256;  // of the game's executable
    const char *label;   // Steam build id, or NULL: named by the first 12 hex characters of its hash
    bool tested;         // boost was checked with it. Else a warning is logged, and nothing is switched off for it
    // Addresses, from the start of the executable. In each group all are set, or none.
    struct {                 // for pool.cpp, which has the layouts of what they lead to
        uintptr_t renderer;     // the game's pointer to its renderer
        uintptr_t page_vtable;  // the vtable of a page's reference count, whose last release only releases the MTLBuffer
        uintptr_t allocated;    // the bytes it has asked for with its own allocator and not freed
        uintptr_t page_made;    // where its one call that makes a buffer for the pool returns to
        // Where its seven calls of commit return to: of uploads, of a frame's command lists (two) and in the present method (four).
        // Each runs inside a method of the renderer, which reads the renderer afterwards.
        uintptr_t commits[BOOST_COMMITS];
        uintptr_t cpu_texture_made;  // where its call that makes a buffer for a texture the CPU reads returns to. For the log only
    } pool;
    struct {  // for notch.m, which checks them all in the running game
        uintptr_t slot, set_mode, owner, get_int, set_int, s_display, s_width, s_height;
        uint32_t config_off;  // owner -> settings store
        uint32_t code[4][8];  // first words of set_mode, owner, get_int, set_int
    } notch;
} boost_build_t;
extern const boost_build_t boost_builds[];  // ends with a row without a hash
// The row of the file at game_exe in the table, by its SHA-256 (slow: it reads the whole file), or NULL. label gets what to call the
// build in the log; "unknown" when the file can't be read.
const boost_build_t *boost_build_find(const boost_build_t *table, const char *game_exe, char label[32]);
