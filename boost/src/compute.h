// Concurrent compute: the game's own compute encoders open with MTLDispatchTypeConcurrent.
#pragma once
#import <objc/runtime.h>
#include <stdbool.h>

// Call before any hook goes in: finds the main executable.
void compute_find_game(void);
// Whether a hook's caller, given its __builtin_return_address(0), is code of the main executable.
bool compute_from_game(const void *ret);
// Hooks computeCommandEncoder and …WithDispatchType: on the concrete command buffer class. Call after every other hook of these two,
// so that they return to the game's code.
void compute_install(Class commandBufferClass);
