#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <limits.h>
#include "settings.h"

static bool bool_key(NSDictionary *d, NSString *key, bool missing) {  // missing: also for a value that is no JSON boolean
    id v = d[key];
    if (![v isKindOfClass:[NSNumber class]] || CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID()) return missing;
    return [v boolValue];
}

boost_settings_t boost_settings_read(const char *path) {
    boost_settings_t s = {true, true, true, true, true, true, false};
    if (!path) return s;
    @autoreleasepool {
        NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path]];
        if (!data) return s;
        id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![root isKindOfClass:[NSDictionary class]]) return s;
        s.enabled = bool_key(root, @"enabled", true);
        s.concurrent_compute = bool_key(root, @"concurrent_compute", true);
        s.notch = bool_key(root, @"notch", true);
        s.small_passes = bool_key(root, @"small_passes", true);
        s.merge_passes = bool_key(root, @"merge_passes", true);
        s.trim_memory = bool_key(root, @"trim_memory", true);
        s.layer_scaling = bool_key(root, @"layer_scaling", false);
    }
    return s;
}

const char *boost_folder(void) {
    static char path[PATH_MAX];
    const char *home = getenv("HOME");
    if (!home || !*home) return NULL;
    snprintf(path, sizeof path, "%s/Library/Application Support/poe2-mac-boost", home);
    return path;
}

const char *boost_settings_path(void) {
    static char path[PATH_MAX];
    const char *dir = boost_folder();
    if (!dir) return NULL;
    snprintf(path, sizeof path, "%s/settings.json", dir);
    return path;
}
