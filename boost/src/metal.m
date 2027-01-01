#import <Metal/Metal.h>
#include <mach-o/dyld.h>
#include <objc/runtime.h>
#include <string.h>
#include "compute.h"
#include "diag.h"
#include "log.h"
#include "metal.h"
#include "passes.h"
#include "pool.h"

void boost_metal_early(boost_settings_t s) {
    if (!s.small_passes) return;  // the only part with device-level hooks
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) return;  // boost_metal_start logs it
    if (passes_install_early(dev, s.small_passes, s.merge_passes)) boost_log("boost: pipeline hooks on");
}

// The game has MetalFX encode on threads without an autorelease pool, so all that MetalFX leaves to the caller's pool stays:
// its encoders, and what they refer to. -encodeToCommandBuffer: returns nothing, so none of it is the game's: it runs in a
// pool here. For every class of MetalFX that has the method, because which one a scaler is depends on the Mac.
static void pool_metalfx(void) {
    const char *image = NULL;
    for (uint32_t i = 0; i < _dyld_image_count() && !image; i++) {
        const char *name = _dyld_get_image_name(i);
        if (strstr(name, "/MetalFX.framework/")) image = name;
    }
    if (!image) return;
    const SEL s = @selector(encodeToCommandBuffer:);
    unsigned n = 0, pooled = 0;
    const char **names = objc_copyClassNamesForImage(image, &n);
    for (unsigned i = 0; i < n; i++) {
        Class c = objc_getClass(names[i]);
        Method m = class_getInstanceMethod(c, s);
        if (!m || m == class_getInstanceMethod(class_getSuperclass(c), s)) continue;
        void (*encode)(id, SEL, id) = (void (*)(id, SEL, id))method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^(id scaler, id cb) {
            @autoreleasepool { encode(scaler, s, cb); }
        }));
        pooled++;
    }
    free(names);
    boost_log("boost: MetalFX encodes in a pool (%u classes)", pooled);
}

void boost_metal_start(boost_settings_t s) {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) { boost_log("boost: no Metal device"); return; }
    id<MTLCommandBuffer> cb = [[dev newCommandQueue] commandBuffer];  // throwaway: only its class is wanted
    if (!cb) { boost_log("boost: no command buffer"); return; }
    Class cls = [(id)cb class];
    compute_find_game();
    diag_install(cls, dev, s.layer_scaling);  // first: every other command-buffer hook wraps its counting
    pool_metalfx();
    passes_install(dev, cls, s.small_passes, s.merge_passes);
    if (s.concurrent_compute) compute_install(cls);  // after passes: it looks at where the game calls from
    if (s.trim_memory) pool_install(cls);  // after passes, for the same reason
}
