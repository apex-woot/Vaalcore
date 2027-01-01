// Diagnostics for bug reports (diag.m): what Mac, GPU, displays, game version and settings boost ran with, how the
// game ran (fps, GPU time, GPU errors, how often each part acted), and changes that matter (thermal state, Low Power
// Mode, displays, the game's graphics settings). All of it goes to the log; nothing leaves the Mac.
#pragma once
#include <stdatomic.h>
#include <stdbool.h>
#include "builds.h"
#include "settings.h"
#import <Metal/Metal.h>

// How often each part acted, for the health lines. Incremented by the parts, relaxed.
extern _Atomic unsigned long diag_small_passes;         // small passes run as compute (passes.m)
extern _Atomic unsigned long diag_merged_passes;        // render passes continued instead of started (passes.m)
extern _Atomic unsigned long diag_concurrent_encoders;  // the game's compute encoders made concurrent (compute.m)
extern _Atomic unsigned long diag_splits;               // command buffers split (passes.m)
extern _Atomic unsigned long diag_most_passes;          // most real render passes in one of the game's command buffers, all
                                                        // its parts together, since the last line (passes.m)
// Render passes that could have continued the one before, had the game not called one of these in between (passes.m).
extern _Atomic unsigned long diag_cut_debug, diag_cut_residency;  // a debug group's push or pop; useResidencySet(s)
static inline void diag_count(_Atomic unsigned long *c) { atomic_fetch_add_explicit(c, 1, memory_order_relaxed); }

// What passes.m keeps, for the memory line: its states on the game's command buffers, those of them never committed, and
// small passes' encoders.
extern _Atomic long diag_states, diag_cbs_open, diag_proxies;
static inline void diag_add(_Atomic long *c, long n) { atomic_fetch_add_explicit(c, n, memory_order_relaxed); }

// Call when a real render pass opens: during a sample its colour size is counted, else nothing.
extern _Atomic unsigned diag_sampling;  // the sample's number, 0 outside one
void diag_pass_size(MTLRenderPassDescriptor *d);
static inline void diag_pass(MTLRenderPassDescriptor *d) {
    if (atomic_load_explicit(&diag_sampling, memory_order_relaxed)) diag_pass_size(d);
}

// The game's Metal objects that should go away soon after use. Call diag_made when the game gets one, with the address it
// called from, and diag_used when it is done with (a command buffer: committed). Those that stay are logged by where they
// were made. About 1 us each.
typedef enum { MADE_CB, MADE_BLIT, MADE_DRAWABLE, MADE_OWN, MADE_KINDS } diag_kind_t;
void diag_made(id made, diag_kind_t kind, void *caller);
void diag_used(id made);
// Call when boost makes an encoder for itself: only during a sample, because it makes many.
static inline void diag_own(id made) {
    if (!atomic_load_explicit(&diag_sampling, memory_order_relaxed)) return;
    diag_made(made, MADE_OWN, __builtin_return_address(0));
    diag_used(made);
}

// The row of the game's build (builds.c), or NULL: for naming the callers in the log. Set once the executable is hashed.
extern const boost_build_t *_Atomic diag_build;

// Call on the main queue after launch, enabled or not: logs the Mac, GPU, displays, game version and settings, and
// boost's switches, and starts watching for changes. With on (boost enabled), also logs a health line every 5 minutes
// and a session summary at exit; the counts come from diag_install's hooks.
void diag_start(boost_settings_t s, bool on);

// Call from boost_metal_start before any other command-buffer hook, so the others wrap these: counts GPU time and GPU
// errors per command buffer, and frames (drawables presented). With layer_scaling, the game doesn't get the pipeline that
// scales its picture up to the screen.
void diag_install(Class cb_class, id<MTLDevice> dev, bool layer_scaling);
