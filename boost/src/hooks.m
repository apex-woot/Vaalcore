#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include "hooks.h"
#include "log.h"

static void log_missing(Class c, SEL sel) { boost_log("boost: no %s on %s", sel_getName(sel), c ? class_getName(c) : "(null)"); }

bool boost_has(Class c, SEL sel) {
    if (c && class_getInstanceMethod(c, sel)) return true;
    log_missing(c, sel);
    return false;
}

IMP boost_swap(Class c, SEL sel, IMP replacement, IMP *orig) {
    Method m = c ? class_getInstanceMethod(c, sel) : NULL;
    if (!m) {
        log_missing(c, sel);
        return NULL;
    }
    IMP old = method_getImplementation(m);
    if (orig) __atomic_store_n(orig, old, __ATOMIC_RELEASE);  // before the hook can be called
    method_setImplementation(m, replacement);
    return old;
}
