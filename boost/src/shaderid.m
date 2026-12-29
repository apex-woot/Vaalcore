#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include "hooks.h"
#include "log.h"
#include "shaderid.h"

static const void *K_LIB = &K_LIB, *K_FN = &K_FN, *K_PSO = &K_PSO;  // library hash on libraries, functions, pipelines
// Metal's new… methods return +1: hooks and the typedefs of their originals say so (BOOST_RETAINED), else ARC would
// autorelease every result on the game's threads, whose pools never drain.
typedef id (*newlib_fn)(id, SEL, dispatch_data_t, NSError **) BOOST_RETAINED;
typedef id (*newfn_fn)(id, SEL, NSString *) BOOST_RETAINED;
typedef id (*newfn_c_fn)(id, SEL, NSString *, MTLFunctionConstantValues *, NSError **) BOOST_RETAINED;
typedef id (*newfn_d_fn)(id, SEL, MTLFunctionDescriptor *, NSError **) BOOST_RETAINED;
typedef id (*rps_fn)(id, SEL, MTLRenderPipelineDescriptor *, NSError **) BOOST_RETAINED;
typedef id (*rps_o_fn)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, id *, NSError **) BOOST_RETAINED;
static IMP o_newlib, o_newfn, o_newfn_c, o_newfn_d, o_rps, o_rps_o;

static uint64_t data_hash(dispatch_data_t d) {  // FNV-1a over the metallib bytes
    __block uint64_t h = 1469598103934665603ull;
    dispatch_data_apply(d, ^bool(dispatch_data_t r, size_t off, const void *buf, size_t sz) {
        (void)r; (void)off;
        const uint8_t *b = buf;
        for (size_t i = 0; i < sz; i++) { h ^= b[i]; h *= 1099511628211ull; }
        return true;
    });
    return h;
}
static void name_fn(id lib, id fn) {
    NSNumber *h = fn ? objc_getAssociatedObject(lib, K_LIB) : nil;
    if (h) objc_setAssociatedObject(fn, K_FN, h, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
BOOST_RETAINED static id h_newfn(id lib, SEL s, NSString *name) {
    id f = ((newfn_fn)__atomic_load_n(&o_newfn, __ATOMIC_ACQUIRE))(lib, s, name);
    name_fn(lib, f);
    return f;
}
BOOST_RETAINED static id h_newfn_c(id lib, SEL s, NSString *name, MTLFunctionConstantValues *cv, NSError **e) {
    id f = ((newfn_c_fn)__atomic_load_n(&o_newfn_c, __ATOMIC_ACQUIRE))(lib, s, name, cv, e);
    name_fn(lib, f);
    return f;
}
BOOST_RETAINED static id h_newfn_d(id lib, SEL s, MTLFunctionDescriptor *d, NSError **e) {
    id f = ((newfn_d_fn)__atomic_load_n(&o_newfn_d, __ATOMIC_ACQUIRE))(lib, s, d, e);
    name_fn(lib, f);
    return f;
}
BOOST_RETAINED static id h_newlib(id dv, SEL s, dispatch_data_t data, NSError **e) {
    id lib = ((newlib_fn)__atomic_load_n(&o_newlib, __ATOMIC_ACQUIRE))(dv, s, data, e);
    if (!lib) return lib;
    objc_setAssociatedObject(lib, K_LIB, @(data_hash(data)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    static dispatch_once_t once;  // the library class is known only now; its three newFunction… methods, or none
    dispatch_once(&once, ^{
        Class c = [lib class];
        if (!boost_has(c, @selector(newFunctionWithName:)) || !boost_has(c, @selector(newFunctionWithName:constantValues:error:)) ||
            !boost_has(c, @selector(newFunctionWithDescriptor:error:))) return;
        boost_swap(c, @selector(newFunctionWithName:), (IMP)h_newfn, &o_newfn);
        boost_swap(c, @selector(newFunctionWithName:constantValues:error:), (IMP)h_newfn_c, &o_newfn_c);
        boost_swap(c, @selector(newFunctionWithDescriptor:error:), (IMP)h_newfn_d, &o_newfn_d);
    });
    return lib;
}

static void note_pso(id pso, MTLRenderPipelineDescriptor *d) {
    if (!pso || !d.fragmentFunction) return;
    NSNumber *h = objc_getAssociatedObject(d.fragmentFunction, K_FN);
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    if (h && !c.blendingEnabled && c.writeMask == MTLColorWriteMaskAll && !d.colorAttachments[1].pixelFormat)
        objc_setAssociatedObject(pso, K_PSO, h, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
BOOST_RETAINED static id h_rps(id dv, SEL s, MTLRenderPipelineDescriptor *d, NSError **e) {
    id p = ((rps_fn)__atomic_load_n(&o_rps, __ATOMIC_ACQUIRE))(dv, s, d, e);
    note_pso(p, d);
    return p;
}
BOOST_RETAINED static id h_rps_o(id dv, SEL s, MTLRenderPipelineDescriptor *d, MTLPipelineOption o, id *r, NSError **e) {
    id p = ((rps_o_fn)__atomic_load_n(&o_rps_o, __ATOMIC_ACQUIRE))(dv, s, d, o, r, e);
    note_pso(p, d);
    return p;
}

bool shaderid_install(id<MTLDevice> dev) {
    Class c = [(id)dev class];
    const SEL lib = @selector(newLibraryWithData:error:), rps = @selector(newRenderPipelineStateWithDescriptor:error:),
              rps_o = @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:);
    if (!boost_has(c, lib) || !boost_has(c, rps) || !boost_has(c, rps_o)) return false;
    // Pipelines first: a library hooked before them could name functions whose pipelines go unnoted (harmless either way).
    boost_swap(c, rps, (IMP)h_rps, &o_rps);
    boost_swap(c, rps_o, (IMP)h_rps_o, &o_rps_o);
    boost_swap(c, lib, (IMP)h_newlib, &o_newlib);
    return true;
}

uint64_t shaderid_plain_fs(id pso) {
    NSNumber *h = pso ? objc_getAssociatedObject(pso, K_PSO) : nil;
    return h ? h.unsignedLongLongValue : 0;
}
