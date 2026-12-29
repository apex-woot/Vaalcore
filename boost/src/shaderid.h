// Shader identity: every Metal library the game loads from data is named by a hash of its metallib bytes, so a render
// pipeline the game makes can be matched to the pixel shader it runs, across runs (src/passes.m: p2c_kinds.h).
#pragma once
#import <Metal/Metal.h>
#include <stdbool.h>
#include <stdint.h>

// Hooks newLibraryWithData:error: and both synchronous newRenderPipelineStateWithDescriptor: methods on the device's
// class (and, at the first library, its newFunction… methods). All or nothing: false, and nothing hooked, if one is
// missing.
bool shaderid_install(id<MTLDevice> device);
// The fragment shader id of a render pipeline the game made, if it writes all channels of one colour target without
// blending; else 0.
uint64_t shaderid_plain_fs(id pipeline);
