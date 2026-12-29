// The game's pixel shaders that src/passes.m runs as compute kernels (src/p2c_kernels.metal), by fragment shader id
// (hash of the metallib the game loaded, src/shaderid.m). Each kernel was validated bit-exact against the game's pass.
#pragma once
#include <stdint.h>

enum { P2C_KINDS = 7 };
static const struct { uint64_t fs; const char *kernel; } p2c_kinds[P2C_KINDS] = {
    {0x1fd2ce2adaef389cull, "apply_blur"},
    {0xeab274e9fbc91889ull, "resample"},
    {0xf2aff0544d18ecd6ull, "depth_minmax"},
    {0x409e20de87b664fdull, "blur_depth"},
    {0x07b773cd23867c4aull, "resample_tap"},
    {0x138c9393837ec07aull, "resample_scaled"},
    {0xc2984d262afc1ee5ull, "depth_upsample"},
};
