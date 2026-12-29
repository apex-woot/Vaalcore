// Concurrent compute: the game's own compute encoders open with MTLDispatchTypeConcurrent.
#pragma once
#import <objc/runtime.h>

// Hooks computeCommandEncoder and …WithDispatchType: on the concrete command buffer class.
void compute_install(Class commandBufferClass);
// Set by hooks layered above (passes.m) to the game's return address before they call these hooks; when non-NULL
// it replaces __builtin_return_address(0) in the check for the game's code.
extern __thread const void *compute_caller;
