// Diagnostics for bug reports: see diag.h. Everything here is logged by boost_log; the hooks only count.
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <execinfo.h>
#include <mach-o/dyld.h>
#include <malloc/malloc.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <math.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <pthread.h>
#include <string.h>
#include <sys/sysctl.h>
#include <time.h>
#import "diag.h"
#import "hooks.h"
#import "log.h"
#import "passes.h"
#import "pool.h"

_Atomic unsigned long diag_small_passes, diag_merged_passes, diag_concurrent_encoders, diag_cut_debug, diag_cut_residency,
    diag_splits, diag_most_passes;
_Atomic long diag_states, diag_cbs_open, diag_proxies;
_Atomic unsigned diag_sampling;
const boost_build_t *_Atomic diag_build;

#ifdef BOOST_DEV
#define HEALTH_EVERY 30.0  // dev build: often, to see it work
#define SAMPLE_SECS 5.0
#else
#define HEALTH_EVERY 300.0  // a health line every 5 minutes
#ifndef SAMPLE_SECS         // the tests set these two
#define SAMPLE_SECS 10.0    // GPU time and errors measured for the 10 seconds before it
#endif
#endif
#ifndef FIRST_SAMPLE
#define FIRST_SAMPLE 20.0  // seconds after launch
#endif

// ---- The Mac, the GPU, the displays ------------------------------------------------------------------------------

static NSString *sysctl_string(const char *name) {
    char buf[256];
    size_t n = sizeof buf;
    return sysctlbyname(name, buf, &n, NULL, 0) ? @"?" : [NSString stringWithUTF8String:buf];
}
static long long sysctl_number(const char *name) {
    long long v = 0;
    size_t n = sizeof v;
    if (sysctlbyname(name, &v, &n, NULL, 0)) return -1;
    return n == sizeof(int) ? *(int *)&v : v;
}

// The GPU's core count, from the accelerator's registry entry (-1 if not found).
static long gpu_cores(void) {
    io_iterator_t it;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"), &it) != KERN_SUCCESS) return -1;
    long cores = -1;
    for (io_object_t e; (e = IOIteratorNext(it)); IOObjectRelease(e)) {
        CFTypeRef v = IORegistryEntryCreateCFProperty(e, CFSTR("gpu-core-count"), kCFAllocatorDefault, 0);
        if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue(v, kCFNumberLongType, &cores);
        if (v) CFRelease(v);
    }
    IOObjectRelease(it);
    return cores;
}

static const char *thermal_name(NSProcessInfoThermalState t) {
    switch (t) {
        case NSProcessInfoThermalStateNominal: return "nominal";
        case NSProcessInfoThermalStateFair: return "fair";
        case NSProcessInfoThermalStateSerious: return "serious";
        case NSProcessInfoThermalStateCritical: return "critical";
    }
    return "?";
}

static void log_mac(void) {
    NSProcessInfo *pi = NSProcessInfo.processInfo;
    boost_log("boost: mac %s, %s (%lld performance + %lld efficiency cores), %.0f GB memory, macOS %s",
              sysctl_string("hw.model").UTF8String, sysctl_string("machdep.cpu.brand_string").UTF8String,
              sysctl_number("hw.perflevel0.physicalcpu"), sysctl_number("hw.perflevel1.physicalcpu"),
              sysctl_number("hw.memsize") / 1073741824.0, pi.operatingSystemVersionString.UTF8String);
    boost_log("boost: power: Low Power Mode %s, thermal state %s", pi.lowPowerModeEnabled ? "on" : "off",
              thermal_name(pi.thermalState));
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) { boost_log("boost: gpu: no Metal device"); return; }
    int family = 0;
    for (int f = 1012; f >= 1001 && !family; f--)
        if ([dev supportsFamily:(MTLGPUFamily)f]) family = f - 1000;
    boost_log("boost: gpu %s, %ld cores, Apple GPU family %d%s, working set %.0f GB", dev.name.UTF8String, gpu_cores(), family,
              [dev supportsFamily:MTLGPUFamilyMetal3] ? ", Metal 3" : "", dev.recommendedMaxWorkingSetSize / 1073741824.0);
}

static NSString *last_displays;
static void log_displays(const char *why) {  // main thread; only when something changed (the game posts the change often)
    NSArray<NSScreen *> *screens = NSScreen.screens;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    int i = 0;
    for (NSScreen *s in screens) {
        const CGDirectDisplayID did = [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
        CGDisplayModeRef m = CGDisplayCopyDisplayMode(did);
        const size_t pw = m ? CGDisplayModeGetPixelWidth(m) : 0, ph = m ? CGDisplayModeGetPixelHeight(m) : 0;
        if (m) CGDisplayModeRelease(m);
        [lines addObject:[NSString stringWithFormat:@"display %d%s%s \"%@\": %.0fx%.0f points, scale %.0f, %zux%zu pixels, notch %.1f points, up to %ld Hz", ++i,
                  CGDisplayIsBuiltin(did) ? " built-in" : "", s == NSScreen.mainScreen ? " main" : "", s.localizedName,
                  s.frame.size.width, s.frame.size.height, s.backingScaleFactor, pw, ph, s.safeAreaInsets.top,
                  (long)s.maximumFramesPerSecond]];
    }
    NSString *all = [lines componentsJoinedByString:@"\n"];
    if ([all isEqualToString:last_displays]) return;
    last_displays = all;
    boost_log("boost: displays (%s): %lu", why, (unsigned long)screens.count);
    for (NSString *l in lines) boost_log("boost: %s", l.UTF8String);
}

// The other libraries from these projects loaded into the game (by file name only).
static void log_libraries(void) {
    NSMutableArray *names = [NSMutableArray array];
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *p = _dyld_get_image_name(i), *b = p ? strrchr(p, '/') : NULL;
        b = b ? b + 1 : p;
        if (b && !strncmp(b, "libpoe2", 7)) [names addObject:@(b)];
    }
    boost_log("boost: loaded: %s", [names componentsJoinedByString:@", "].UTF8String);
}

static void log_game(boost_settings_t s) {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    boost_log("boost: game version %s (%s)", [info[@"CFBundleShortVersionString"] description].UTF8String,
              [info[@"CFBundleVersion"] description].UTF8String);
    boost_log("boost: settings: boost %s, concurrent compute %s, notch fullscreen size %s, small passes as compute %s, pass merging %s, memory trim %s, layer scaling %s",
              s.enabled ? "on" : "off", s.concurrent_compute ? "on" : "off", s.notch ? "on" : "off",
              s.small_passes ? "on" : "off", s.merge_passes ? "on" : "off", s.trim_memory ? "on" : "off",
              s.layer_scaling ? "on" : "off");
}

// ---- The game's graphics settings: the [DISPLAY] section of its config -------------------------------------------

static NSString *config_path(void) {  // as notch.m finds it
    NSString *p = [[NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Preferences"]
                   stringByAppendingPathComponent:@"poe2_production_Config.ini"];
    if ([NSFileManager.defaultManager fileExistsAtPath:p]) return p;
    p = [NSHomeDirectory() stringByAppendingPathComponent:
         @"Library/Application Support/Steam/steamapps/common/Path of Exile 2/Preferences/poe2_production_Config.ini"];
    return [NSFileManager.defaultManager fileExistsAtPath:p] ? p : nil;
}
// key=value pairs of [DISPLAY], in file order. No other section: [LOGIN] holds account details.
static NSArray<NSArray<NSString *> *> *display_settings(void) {
    NSString *path = config_path();
    NSString *text = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] : nil;
    if (!text) return nil;
    NSMutableArray *out = [NSMutableArray array];
    bool in_display = false;
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *l = [raw stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\r\uFEFF"]];
        if ([l hasPrefix:@"["]) { in_display = [l isEqualToString:@"[DISPLAY]"]; continue; }
        const NSRange eq = [l rangeOfString:@"="];
        if (in_display && eq.location != NSNotFound && eq.location > 0)
            [out addObject:@[[l substringToIndex:eq.location], [l substringFromIndex:eq.location + 1]]];
    }
    return out;
}
static NSArray<NSArray<NSString *> *> *last_settings;
static void log_settings_changes(void) {
    NSArray *now = display_settings();
    if (!now) return;
    if (!last_settings) {
        NSMutableArray *kv = [NSMutableArray array];
        for (NSArray *p in now) [kv addObject:[NSString stringWithFormat:@"%@=%@", p[0], p[1]]];
        boost_log("boost: game graphics settings: %s", [kv componentsJoinedByString:@" "].UTF8String);
    } else if (![now isEqualToArray:last_settings]) {
        NSMutableDictionary *before = [NSMutableDictionary dictionary];
        for (NSArray *p in last_settings) before[p[0]] = p[1];
        NSMutableArray *ch = [NSMutableArray array];
        for (NSArray *p in now)
            if (![before[p[0]] isEqualToString:p[1]]) [ch addObject:[NSString stringWithFormat:@"%@ %@ -> %@", p[0], before[p[0]] ?: @"(none)", p[1]]];
        if (ch.count) boost_log("boost: game graphics settings changed: %s", [ch componentsJoinedByString:@", "].UTF8String);
    }
    last_settings = now;
}

// ---- How the game runs: frames, GPU time, GPU errors --------------------------------------------------------------
// Frames, GPU time and GPU errors are counted all the time. A frame takes one lock and two kernel calls: 3 to
// 5 us in a loop, about 25 us once every 5 ms (cold caches). GPU time and errors take a completion handler on each command buffer,
// because no other thread may ask one for its times: about 0.3 us each on the game's thread, and 0.8 us on Metal's.
// What costs more is sampled: for SAMPLE_SECS every HEALTH_EVERY seconds, and once soon after launch.

static os_unfair_lock lk = OS_UNFAIR_LOCK_INIT;
static unsigned long n_frames, n_cbs, n_errors;  // n_cbs: command buffers completed
static _Atomic unsigned long n_sent;             // and committed
static _Atomic bool active = true;               // the game is the app in front; behind another it limits itself to 30 fps
static unsigned long n_background;               // frames presented while it wasn't
static _Atomic unsigned long made_pipelines, made_textures;  // the game's calls that make one, on any thread
enum { FT_BINS = 346 };  // frame times from 1 ms to 1 s in steps of 2%: bin = 50 ln(ms)
static uint32_t ft_hist[FT_BINS];
static uint64_t last_present;
static double gpu_busy, gpu_last_end;  // seconds of GPU time (overlaps counted once), end of the latest command buffer
static _Atomic unsigned long last_w, last_h;  // a recent presented drawable's size
static __weak CAMetalLayer *game_layer;       // and its layer
// Frames over SLOW_MS, by what happened in them, so that a stall can be told apart. PAGES (1 MB) or more read from disk or
// decompressed count: a few are normal.
#define SLOW_MS 50
enum { PAGES = 64, MADE_PIPELINES = 0, MADE_TEXTURES, READ_PAGES, DECOMPRESSED, CAUSES };
typedef struct { unsigned long frames, none, with[CAUSES], n[CAUSES], buffers; double making, making_here; } slow_t;  // buffers: small ones made
static slow_t slow, mid;                    // mid: over LATE_MS, up to SLOW_MS
static _Atomic unsigned long made_buffers;  // small ones, as pool_made counts them
// Seconds in the calls that make a pipeline: on any thread, and on the one that takes the drawables, where they hold up the frame.
// The thread in -present is no use for that: presentDrawable: calls it on a thread of Metal's.
static double making, making_here, making_longest;  // the longest call since the last line
static unsigned long making_slow;                   // and those over MAKING_SLOW_MS
static pthread_t drawable_thread;
#define MAKING_SLOW_MS 5
// Late frames, over LATE_MS, one by one. What the GPU did in one can become known after it.
#define LATE_MS 25
enum { LATE = 512, WORDS = 4096 };  // both more than fit in LATE_SECS: WORDS are 26 s
typedef struct {
    double from, to, gpu, wait;  // seconds; gpu, wait: of it, the GPU was busy and a thread was in nextDrawable (late_frames)
    unsigned long sent;          // n_sent at its end
    unsigned work;               // a bit for each cause
    bool known;                  // gpu and wait are all there is
} late_t;
static late_t late[LATE];
static unsigned long n_late;
// The time in steps of 0.1 ms, a bit for each, set while something went on: in any order, and overlaps count once.
typedef struct { long at; uint64_t bits; } word_t;  // at: which 64 steps
static word_t gpu_on[WORDS], in_next[WORDS];
enum { ON_CPU, ON_GPU, ON_DRAWABLE, UNKNOWN, WAITS };
static unsigned long waits[WAITS];  // late frames by what they waited for, once log_late has seen them
static IMP o_commit, o_add_done, o_present, o_present_t, o_present_d;
static _Thread_local bool in_present;  // -present may call -presentAfterMinimumDuration: count the frame once

static void note_error(id<MTLCommandBuffer> cb, unsigned long n) {
    if (n > 10 && n % 100) return;  // the first 10, then every 100th
    NSError *e = cb.error;
    boost_log("boost: GPU error %lu: %s (%s %ld)%s%s", n, e.localizedDescription.UTF8String ?: "?", e.domain.UTF8String ?: "?",
              (long)e.code, cb.label.length ? ", command buffer " : "", cb.label.UTF8String ?: "");
}
static double seconds(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }  // the clock of GPUStartTime too
static uint64_t bits_in(long i, long a, long b) {  // those of word i from step a up to b
    const long lo = MAX(a - i * 64, 0), hi = MIN(b - i * 64, 64);
    return hi > lo ? ~0ull >> (64 - (hi - lo)) << lo : 0;
}
static void mark(word_t *words, double from, double to) {  // with lk
    const long b = lround(to * 1e4), a = MAX(lround(from * 1e4), b - 64l * (WORDS - 1));
    for (long i = a / 64; i * 64 < b; i++) {
        word_t *w = &words[i % WORDS];
        if (w->at < i) *w = (word_t){i, 0};
        if (w->at == i) w->bits |= bits_in(i, a, b);
    }
}
static bool marked(const word_t *words, const late_t *f, double *secs) {  // with lk; false: some of it is overwritten
    const long a = lround(f->from * 1e4), b = lround(f->to * 1e4);
    long n = 0;
    for (long i = a / 64; i * 64 < b; i++) {
        const word_t w = words[i % WORDS];
        if (w.at > i) return false;
        if (w.at == i) n += __builtin_popcountll(w.bits & bits_in(i, a, b));
    }
    *secs = n / 1e4;
    return true;
}
// Global block (captures nothing).
static void (^done)(id<MTLCommandBuffer>) = ^(id<MTLCommandBuffer> cb) {
    const CFTimeInterval a = cb.GPUStartTime, b = cb.GPUEndTime;
    const bool err = cb.status == MTLCommandBufferStatusError;
    unsigned long ne = 0;
    os_unfair_lock_lock(&lk);
    n_cbs++;
    if (err) ne = ++n_errors;
    if (a > 0 && b > a) {
        const double s = a > gpu_last_end ? a : gpu_last_end;
        if (b > s) gpu_busy += b - s;
        if (b > gpu_last_end) gpu_last_end = b;
        mark(gpu_on, a, b);
    }
    os_unfair_lock_unlock(&lk);
    if (err) note_error(cb, ne);
};
static void h_commit(id cb, SEL s) {
    atomic_fetch_add_explicit(&n_sent, 1, memory_order_relaxed);
    ((void (*)(id, SEL, id))o_add_done)(cb, @selector(addCompletedHandler:), done);  // the real one, never another hook
    ((void (*)(id, SEL))o_commit)(cb, s);
}
static bool task_figures(task_vm_info_data_t *vi, task_events_info_data_t *ev) {  // about 0.4 us each; ev NULL: not wanted
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT, k = TASK_EVENTS_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)vi, &n) == KERN_SUCCESS &&
           (!ev || task_info(mach_task_self(), TASK_EVENTS_INFO, (task_info_t)ev, &k) == KERN_SUCCESS);
}
// What this process has done so far, by cause.
static void causes(unsigned long c[CAUSES]) {
    task_vm_info_data_t vi = {0};
    task_events_info_data_t ev = {0};
    task_figures(&vi, &ev);
    c[MADE_PIPELINES] = atomic_load(&made_pipelines), c[MADE_TEXTURES] = atomic_load(&made_textures);
    c[READ_PAGES] = (unsigned)ev.pageins, c[DECOMPRESSED] = (unsigned)vi.decompressions;
}
// From a frame's present to when it is on the screen, in samples.
enum { SHOWN = 4096 };
static float shown[SHOWN];  // ms
static int n_shown, n_dropped;
static unsigned shown_sample = 1;  // the sample they are of; goes up when it is logged, and what is shown after that counts in none
static void time_to_screen(id<CAMetalDrawable> drawable, unsigned sample) {
    const double from = seconds();
    [drawable addPresentedHandler:^(id<MTLDrawable> d) {
        const double at = d.presentedTime;  // 0: it never was
        os_unfair_lock_lock(&lk);
        if (sample != shown_sample) {}
        else if (at <= 0) n_dropped++;
        else if (n_shown < SHOWN) shown[n_shown++] = (at - from) * 1000;
        os_unfair_lock_unlock(&lk);
    }];
}
static void count_frame(id drawable) {
    unsigned long c[CAUSES];
    static unsigned long last_c[CAUSES], last_buffers;
    static double last_making, last_making_here;
    os_unfair_lock_lock(&lk);
    causes(c);  // under the lock: read before it, two threads presenting could store theirs in the wrong order
    const unsigned long buffers = atomic_load(&made_buffers);
    static bool was_active;
    const unsigned long n = n_frames++;
    const uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const double ms = (now - last_present) / 1e6;
    const bool front = atomic_load_explicit(&active, memory_order_relaxed);
    if (!front) n_background++;
    else if (last_present && was_active && ms <= 1000) {  // longer: the game wasn't presenting
        ft_hist[ms > 1 ? (int)(50 * log(ms)) : 0]++;
        if (ms > LATE_MS) {
            slow_t *const s = ms > SLOW_MS ? &slow : &mid;
            late_t frame = {.from = last_present / 1e9, .to = now / 1e9, .sent = atomic_load(&n_sent)};
            for (int i = 0; i < CAUSES; i++) {
                const unsigned long k = c[i] - last_c[i];
                if (k < (i < READ_PAGES ? 1 : PAGES)) continue;
                frame.work |= 1u << i, s->with[i]++, s->n[i] += k;
            }
            s->frames++, s->none += !frame.work, s->buffers += buffers - last_buffers;
            s->making += making - last_making, s->making_here += making_here - last_making_here;
            late[n_late++ % LATE] = frame;
        }
    }
    was_active = front, last_present = now, last_buffers = buffers, last_making = making, last_making_here = making_here;
    memcpy(last_c, c, sizeof c);
    os_unfair_lock_unlock(&lk);
    const unsigned sample = atomic_load(&diag_sampling);
    if (sample) time_to_screen(drawable, sample);
    if (n % 64 == 0 && [drawable respondsToSelector:@selector(texture)]) {  // the size, now and then
        id<MTLTexture> t = [(id<CAMetalDrawable>)drawable texture];
        game_layer = [(id<CAMetalDrawable>)drawable layer];
        atomic_store_explicit(&last_w, t.width, memory_order_relaxed);
        atomic_store_explicit(&last_h, t.height, memory_order_relaxed);
    }
    if (!n) boost_log("boost: first frame presented, %lux%lu", atomic_load(&last_w), atomic_load(&last_h));
}
// A frame is a drawable presented: -[CAMetalDrawable present...], which is also what -[MTLCommandBuffer presentDrawable:] does.
static void h_present(id d, SEL s) {
    count_frame(d);
    in_present = true;
    ((void (*)(id, SEL))o_present)(d, s);
    in_present = false;
}
static void h_present_t(id d, SEL s, CFTimeInterval t) {
    if (!in_present) count_frame(d);
    ((void (*)(id, SEL, CFTimeInterval))o_present_t)(d, s, t);
}
static void h_present_d(id d, SEL s, CFTimeInterval t) {
    if (!in_present) count_frame(d);
    ((void (*)(id, SEL, CFTimeInterval))o_present_d)(d, s, t);
}

// The calls that make a pipeline or a texture, counted. Of the many Metal has, these are the ones the game's code makes.
typedef id (*pipeline_fn)(id, SEL, id, NSError **) BOOST_RETAINED;
typedef id (*texture_fn)(id, SEL, MTLTextureDescriptor *) BOOST_RETAINED;
static IMP o_render_pipeline, o_compute_pipeline, o_texture, o_heap_texture, o_buffer, o_heap, o_heap_buffer, o_heap_buffer_at, o_view;
#define ORIG(o) __atomic_load_n(&(o), __ATOMIC_ACQUIRE)

// Where a call came from: caller and the calls above it, newest first.
enum { CALLS = 4 };
static void calls_from(void *caller, void *calls[CALLS]) {
    void *stack[CALLS + 4];  // boost's own calls come first
    memset(calls, 0, CALLS * sizeof *calls);
    calls[0] = caller;
    const int n = backtrace(stack, CALLS + 4);
    for (int i = 0; i < n; i++)
        if (stack[i] == caller) {
            for (int k = 0; k < CALLS && i + k < n; k++) calls[k] = stack[i + k];
            break;
        }
}
static void name_calls(void *const calls[CALLS], char *from, size_t size) {  // as offsets in their files
    from[0] = 0;
    for (int k = 0; k < CALLS && calls[k]; k++) {
        Dl_info di;
        const size_t at = strlen(from);
        if (dladdr(calls[k], &di) && di.dli_fname) {
            const char *s = strrchr(di.dli_fname, '/');
            snprintf(from + at, size - at, "%s%s+0x%lx", k ? " < " : "", s ? s + 1 : di.dli_fname, (char *)calls[k] - (char *)di.dli_fbase);
        } else snprintf(from + at, size - at, "%s%p", k ? " < " : "", calls[k]);
    }
}

// ---- The game's GPU memory by what it is ------------------------------------------------------------------------------

// Textures by size and format, buffers and heaps by their size up to a power of two. Counted as they are made and as they
// go. What is made in a heap is part of the heap, and counts as what is used of it.
typedef enum { GPU_TEXTURE, GPU_BUFFER, GPU_HEAP, GPU_KINDS } gpu_kind_t;
enum { GROUPS = 512, GROUPS_SHOWN = 6 };
typedef struct {
    gpu_kind_t kind;
    unsigned w, h, format;  // a buffer or heap: w its size in KB, up to a power of two
    long n;
    long long bytes, last_bytes;  // last_bytes: at the last line
    double born;                  // the times they were made, added up
    long used_n;                  // heaps: what was made in them
    long long used;
    bool taken;
} group_t;
static os_unfair_lock gpu_lk = OS_UNFAIR_LOCK_INIT;
static group_t groups[GPU_KINDS + GROUPS];  // the first GPU_KINDS: sizes that don't fit in the others
static int n_groups;
// Shared buffers of 16 MB or more, by where the call that made them returns to, from the start of its file, and those with a texture over
// them: how much of a buffer its texture uses. The first ones are made before the game's build is known, so the log names the callers.
enum { BIG_MAKERS = 16, BIG = 16 << 20 };
static struct { uintptr_t from; long n; long long bytes; } big[BIG_MAKERS + 1], viewed;  // the last: those from callers that don't fit
static long long in_view;

@interface BoostSized : NSObject {
@public
    group_t *group;
    long long bytes;
    double born;
    bool in_heap;  // group is its heap's
    bool is_big;
    int from;  // in big
    long long view;  // bytes of the last texture made over it
}
@end
@implementation BoostSized
- (void)dealloc {
    os_unfair_lock_lock(&gpu_lk);
    if (in_heap) group->used_n--, group->used -= bytes;
    else group->n--, group->bytes -= bytes, group->born -= born;
    if (is_big) big[from].n--, big[from].bytes -= bytes;
    if (view) viewed.n--, viewed.bytes -= bytes, in_view -= view;
    os_unfair_lock_unlock(&gpu_lk);
}
@end
static group_t *group_for(gpu_kind_t kind, unsigned w, unsigned h, unsigned format) {  // with gpu_lk
    for (unsigned i = ((w * 31 + h) * 31 + format) * 31 + kind;; i++) {
        group_t *g = &groups[GPU_KINDS + i % GROUPS];
        if (!g->taken) {
            if (n_groups == GROUPS - 1) g = &groups[kind], g->kind = kind;  // one stays free, for this loop to end
            else n_groups++, *g = (group_t){.kind = kind, .w = w, .h = h, .format = format, .taken = true};
            return g;
        }
        if (g->kind == kind && g->w == w && g->h == h && g->format == format) return g;
    }
}
static const void *K_SIZED = &K_SIZED;
static void gpu_made(id made, gpu_kind_t kind, long long bytes, unsigned w, unsigned h, unsigned format) {
    if (!made) return;
    BoostSized *s = [BoostSized new];
    s->bytes = bytes, s->born = CACurrentMediaTime();
    if (kind != GPU_TEXTURE)
        for (w = 1; (long long)w << 10 < bytes && w < 1u << 31; w *= 2) {}
    os_unfair_lock_lock(&gpu_lk);
    s->group = group_for(kind, w, h, format);
    s->group->n++, s->group->bytes += bytes, s->group->born += s->born;
    os_unfair_lock_unlock(&gpu_lk);
    objc_setAssociatedObject(made, K_SIZED, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);  // reading an atomic one would autorelease it
}
static void gpu_used(id made, id heap, long long bytes) {
    __unsafe_unretained BoostSized *of = objc_getAssociatedObject(heap, K_SIZED);
    if (!made || !of) return;
    BoostSized *s = [BoostSized new];
    s->group = of->group, s->bytes = bytes, s->in_heap = true;
    os_unfair_lock_lock(&gpu_lk);
    s->group->used_n++, s->group->used += bytes;
    os_unfair_lock_unlock(&gpu_lk);
    objc_setAssociatedObject(made, K_SIZED, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static int by_bytes(const void *a, const void *b) {
    const long long x = ((const group_t *)a)->bytes, y = ((const group_t *)b)->bytes;
    return x < y ? 1 : x > y ? -1 : 0;
}
static int by_growth(const void *a, const void *b) {
    const group_t *x = a, *y = b;
    const long long p = x->bytes - x->last_bytes, q = y->bytes - y->last_bytes;
    return p < q ? 1 : p > q ? -1 : 0;
}
static void log_groups(const char *what, const group_t *g, int n, bool grown, double now) {
    char out[900] = "";
    for (int i = 0; i < n && i < GROUPS_SHOWN; i++) {
        const long long more = g[i].bytes - g[i].last_bytes;
        if ((grown ? more : g[i].bytes) < 8 << 20) break;
        char name[64], used[32] = "";
        if (!g[i].w) strlcpy(name, g[i].kind == GPU_TEXTURE ? "other textures" : "others", sizeof name);
        else if (g[i].kind == GPU_TEXTURE) snprintf(name, sizeof name, "%ux%u format %u", g[i].w, g[i].h, g[i].format);
        else snprintf(name, sizeof name, "%s up to %u %s", g[i].kind == GPU_BUFFER ? "buffers" : "heaps", g[i].w < 1024 ? g[i].w : g[i].w / 1024, g[i].w < 1024 ? "KB" : "MB");
        if (g[i].kind == GPU_HEAP) snprintf(used, sizeof used, ", %.0f MB used", g[i].used / 1048576.0);
        const size_t at = strlen(out);
        snprintf(out + at, sizeof out - at, "%s%s x%ld %.0f MB (%+.0f, %.1f min old%s)", i ? ", " : "", name, g[i].n, g[i].bytes / 1048576.0,
                 more / 1048576.0, g[i].n ? (now - g[i].born / g[i].n) / 60 : 0, used);
    }
    if (out[0]) boost_log("boost: %s: %s", what, out);
}
static void log_gpu(void) {
    static group_t now[GPU_KINDS + GROUPS];  // one thread at a time: the health timer's
    os_unfair_lock_lock(&gpu_lk);
    memcpy(now, groups, sizeof now);
    for (int i = 0; i < GPU_KINDS + GROUPS; i++) groups[i].last_bytes = groups[i].bytes;
    os_unfair_lock_unlock(&gpu_lk);
    const double t = CACurrentMediaTime();
    struct { long n; double bytes, last, born; } sum[GPU_KINDS] = {0};
    long used_n = 0;
    double used = 0;
    for (int i = 0; i < GPU_KINDS + GROUPS; i++) {
        const group_t *g = &now[i];
        sum[g->kind].n += g->n, sum[g->kind].bytes += g->bytes, sum[g->kind].last += g->last_bytes, sum[g->kind].born += g->born;
        used_n += g->used_n, used += g->used;
    }
#define SUM(k) sum[k].n, sum[k].bytes / 1073741824, (sum[k].bytes - sum[k].last) / 1073741824, sum[k].n ? (t - sum[k].born / sum[k].n) / 60 : 0
    boost_log("boost: the game's GPU memory, with the change since the last line and the mean age: %ld textures %.2f GB (%+.2f, %.1f min), "
              "%ld buffers %.2f GB (%+.2f, %.1f min), %ld heaps %.2f GB (%+.2f, %.1f min), %.2f GB of it used by %ld buffers and textures",
              SUM(GPU_TEXTURE), SUM(GPU_BUFFER), SUM(GPU_HEAP), used / 1073741824, used_n);
#undef SUM
    os_unfair_lock_lock(&gpu_lk);
    __typeof__(big[0]) b[BIG_MAKERS + 1], v = viewed;
    memcpy(b, big, sizeof b);
    const long long w = in_view;
    os_unfair_lock_unlock(&gpu_lk);
    const boost_build_t *const build = diag_build;
    const bool named = build && build->pool.page_made;
    enum { OTHERS, POOL, CPU_TEXTURE, FROMS };
    __typeof__(big[0]) by[FROMS] = {0};
    for (int i = 0; i <= BIG_MAKERS; i++) {
        const int k = !named || !b[i].from ? OTHERS : b[i].from == build->pool.page_made ? POOL : b[i].from == build->pool.cpu_texture_made ? CPU_TEXTURE : OTHERS;
        by[k].n += b[i].n, by[k].bytes += b[i].bytes;
    }
    char who[200];
    if (named) snprintf(who, sizeof who, "%ld from the game's pool %.0f MB, %ld for textures the CPU reads %.0f MB, %ld others %.0f MB", by[POOL].n,
                        by[POOL].bytes / 1048576.0, by[CPU_TEXTURE].n, by[CPU_TEXTURE].bytes / 1048576.0, by[OTHERS].n, by[OTHERS].bytes / 1048576.0);
    else snprintf(who, sizeof who, "%ld %.0f MB, and boost doesn't know who makes them in this game build", by[OTHERS].n, by[OTHERS].bytes / 1048576.0);
    if (by[OTHERS].n + by[POOL].n + by[CPU_TEXTURE].n)
        boost_log("boost: shared buffers of 16 MB or more: %s; %ld with a texture over them %.0f MB, %.0f MB of it in the texture", who, v.n,
                  v.bytes / 1048576.0, w / 1048576.0);
    qsort(now, GPU_KINDS + GROUPS, sizeof *now, by_bytes);
    log_groups("the largest", now, GPU_KINDS + GROUPS, false, t);
    qsort(now, GPU_KINDS + GROUPS, sizeof *now, by_growth);
    log_groups("grew the most", now, GPU_KINDS + GROUPS, true, t);
}

// With layer_scaling, the game's request for the pipeline that scales its picture up to the screen fails. The game then draws
// into a drawable of its own resolution and macOS scales that (how-it-works.md). It asks once for each swap chain.
static bool no_scale_pass;
static bool scales_to_screen(MTLRenderPipelineDescriptor *p) {
    @autoreleasepool {
        return [p.vertexFunction.name isEqual:@"BackBufferScaleVS"] && [p.fragmentFunction.name isEqual:@"BackBufferCatmullRomPS"];
    }
}
// Counts a call that made a pipeline, at its end: the frame it ends in is the one it made late.
static void pipeline_made(double from) {
    const double secs = seconds() - from;
    os_unfair_lock_lock(&lk);
    diag_count(&made_pipelines);
    making += secs;
    if (pthread_self() == drawable_thread) making_here += secs;
    making_slow += secs * 1000 > MAKING_SLOW_MS, making_longest = MAX(making_longest, secs);
    os_unfair_lock_unlock(&lk);
}
static void log_making(void) {  // and starts over
    os_unfair_lock_lock(&lk);
    const unsigned long n = making_slow;
    const double longest = making_longest;
    making_slow = 0, making_longest = 0;
    os_unfair_lock_unlock(&lk);
    if (longest) boost_log("boost: calls that made a pipeline since the last line: %lu over %d ms, the longest %.1f ms", n, MAKING_SLOW_MS, longest * 1000);
}
BOOST_RETAINED static id h_render_pipeline(id d, SEL s, MTLRenderPipelineDescriptor *p, NSError **e) {
    if (no_scale_pass && scales_to_screen(p)) {
        boost_log("boost: layer scaling: the game's last fullscreen pass is off, macOS scales the picture");
        if (e) *e = [NSError errorWithDomain:@"poe2-mac-boost" code:1 userInfo:@{NSLocalizedDescriptionKey: @"layer_scaling is on in boost's settings.json"}];
        return nil;
    }
    const double from = seconds();
    id x = ((pipeline_fn)ORIG(o_render_pipeline))(d, s, p, e);
    pipeline_made(from);
    return x;
}
BOOST_RETAINED static id h_compute_pipeline(id d, SEL s, id<MTLFunction> f, NSError **e) {
    const double from = seconds();
    id x = ((pipeline_fn)ORIG(o_compute_pipeline))(d, s, f, e);
    pipeline_made(from);
    return x;
}
BOOST_RETAINED static id h_texture(id d, SEL s, MTLTextureDescriptor *t) {
    diag_count(&made_textures);
    id<MTLTexture> x = ((texture_fn)ORIG(o_texture))(d, s, t);
    gpu_made(x, GPU_TEXTURE, x.allocatedSize, (unsigned)t.width, (unsigned)t.height, (unsigned)t.pixelFormat);
    return x;
}
// Buffers over 64 MB: who makes them. Once for each size, options and calls.
static void note_large(NSUInteger length, MTLResourceOptions options, void *caller) {
    enum { LARGE_SHOWN = 8 };
    typedef struct { NSUInteger length, options; void *calls[CALLS]; } large_t;
    static large_t shown[LARGE_SHOWN];
    static int n_shown;
    large_t b = {length, options, {0}};
    calls_from(caller, b.calls);
    os_unfair_lock_lock(&gpu_lk);
    bool new = n_shown < LARGE_SHOWN;
    for (int i = 0; i < n_shown; i++) new = new && memcmp(&shown[i], &b, sizeof b);
    if (new) shown[n_shown++] = b;
    os_unfair_lock_unlock(&gpu_lk);
    if (!new) return;
    char from[400];
    name_calls(b.calls, from, sizeof from);
    boost_log("boost: a buffer of %lu bytes, options 0x%lx, made at %s", length, options, from);
}
static void note_big(id made, uintptr_t from) {
    __unsafe_unretained BoostSized *s = objc_getAssociatedObject(made, K_SIZED);
    if (!s) return;
    os_unfair_lock_lock(&gpu_lk);
    int i = 0;
    while (i < BIG_MAKERS && big[i].n && big[i].from != from) i++;  // one whose buffers are all gone is free again
    if (i < BIG_MAKERS) big[i].from = from;
    s->is_big = true, s->from = i;
    big[i].n++, big[i].bytes += s->bytes;
    os_unfair_lock_unlock(&gpu_lk);
}
typedef id (*view_fn)(id, SEL, MTLTextureDescriptor *, NSUInteger, NSUInteger) BOOST_RETAINED;
BOOST_RETAINED static id h_view(id b, SEL s, MTLTextureDescriptor *t, NSUInteger offset, NSUInteger row) {
    id<MTLTexture> x = ((view_fn)ORIG(o_view))(b, s, t, offset, row);
    __unsafe_unretained BoostSized *of = x && [b length] >= BIG ? objc_getAssociatedObject(b, K_SIZED) : nil;
    if (!of || !of->is_big) return x;
    os_unfair_lock_lock(&gpu_lk);
    if (!of->view) viewed.n++, viewed.bytes += of->bytes;
    in_view += (long long)(row * t.height) - of->view, of->view = row * t.height;
    os_unfair_lock_unlock(&gpu_lk);
    return x;
}
// Small shared buffers by where the call that made them returns to, since the last line: those made_buffers counts, and those under
// 64 KB. With gpu_lk.
enum { MAKERS = 32, MAKERS_SHOWN = 4 };
typedef struct { void *from; unsigned long n; unsigned long long bytes; } maker_t;
static maker_t makers[2][MAKERS + 1];  // [1]: under 64 KB; the last of each: those from callers that don't fit
static void note_small(NSUInteger length, void *from) {
    maker_t *const m = makers[length < 64 << 10];
    int i = 0;
    os_unfair_lock_lock(&gpu_lk);
    while (i < MAKERS && m[i].n && m[i].from != from) i++;
    m[i].from = from, m[i].n++, m[i].bytes += length;
    os_unfair_lock_unlock(&gpu_lk);
}
static int by_count(const void *a, const void *b) {
    const unsigned long x = ((const maker_t *)a)->n, y = ((const maker_t *)b)->n;
    return (x < y) - (x > y);
}
static void log_makers(void) {  // and starts over
    maker_t now[2][MAKERS + 1];
    os_unfair_lock_lock(&gpu_lk);
    memcpy(now, makers, sizeof now);
    memset(makers, 0, sizeof makers);
    os_unfair_lock_unlock(&gpu_lk);
    char out[2][700] = {"none", "none"};
    for (int k = 0; k < 2; k++) {
        const maker_t rest = now[k][MAKERS];
        qsort(now[k], MAKERS, sizeof(maker_t), by_count);
        for (int i = 0; i < MAKERS_SHOWN && now[k][i].n; i++) {
            char from[120];
            name_calls((void *[CALLS]){now[k][i].from}, from, sizeof from);
            const size_t at = i ? strlen(out[k]) : 0;
            snprintf(out[k] + at, sizeof out[k] - at, "%s%s x%lu %.1f MB", i ? ", " : "", from, now[k][i].n, now[k][i].bytes / 1048576.0);
        }
        const size_t at = strlen(out[k]);
        if (rest.n) snprintf(out[k] + at, sizeof out[k] - at, ", table full: x%lu %.1f MB from other callers", rest.n, rest.bytes / 1048576.0);
    }
    if (now[0][0].n + now[1][0].n) boost_log("boost: small buffers made since the last line, by caller: %s; under 64 KB: %s", out[0], out[1]);
}
typedef id (*buffer_fn)(id, SEL, NSUInteger, MTLResourceOptions) BOOST_RETAINED;
typedef id (*heap_fn)(id, SEL, MTLHeapDescriptor *) BOOST_RETAINED;
// A page that boost held for the game, or nil. To the counts it is the buffer it was, but without the texture it had over it.
BOOST_RETAINED static id held_page(id d, NSUInteger n, MTLResourceOptions o, const void *caller) {
    id<MTLBuffer> x = (__bridge_transfer id)pool_take(n, o, caller);
    if (!x || x.device != d) return nil;  // of a GPU that the game lost
    __unsafe_unretained BoostSized *of = objc_getAssociatedObject(x, K_SIZED);
    if (!of) return x;
    os_unfair_lock_lock(&gpu_lk);
    if (of->view) viewed.n--, viewed.bytes -= of->bytes, in_view -= of->view, of->view = 0;
    os_unfair_lock_unlock(&gpu_lk);
    return x;
}
BOOST_RETAINED static id h_buffer(id d, SEL s, NSUInteger n, MTLResourceOptions o) {
    void *const caller = __builtin_return_address(0);
    id page = held_page(d, n, o, caller);
    if (page) return page;
    id<MTLBuffer> x = ((buffer_fn)ORIG(o_buffer))(d, s, n, o);
    gpu_made(x, GPU_BUFFER, x.allocatedSize, 0, 0, 0);
    if (x) pool_made(n, o);
    if (x && !o && n >= 64 << 10 && n < BIG) diag_count(&made_buffers);
    Dl_info di;
    if (x && !o && n < BIG) note_small(n, caller);
    if (n >= BIG && !(o & MTLResourceStorageModeMask) && dladdr(caller, &di)) note_big(x, (uintptr_t)caller - (uintptr_t)di.dli_fbase);
    if (n > 64 << 20) note_large(n, o, caller);
    return x;
}
BOOST_RETAINED static id h_heap(id d, SEL s, MTLHeapDescriptor *p) {
    id<MTLHeap> x = ((heap_fn)ORIG(o_heap))(d, s, p);
    gpu_made(x, GPU_HEAP, x.size, 0, 0, 0);
    return x;
}
BOOST_RETAINED static id h_heap_texture(id h, SEL s, MTLTextureDescriptor *t) {
    diag_count(&made_textures);
    id<MTLTexture> x = ((texture_fn)ORIG(o_heap_texture))(h, s, t);
    gpu_used(x, h, x.allocatedSize);
    return x;
}
typedef id (*buffer_at_fn)(id, SEL, NSUInteger, MTLResourceOptions, NSUInteger) BOOST_RETAINED;
BOOST_RETAINED static id h_heap_buffer(id h, SEL s, NSUInteger n, MTLResourceOptions o) {
    id<MTLBuffer> x = ((buffer_fn)ORIG(o_heap_buffer))(h, s, n, o);
    gpu_used(x, h, x.allocatedSize);
    return x;
}
BOOST_RETAINED static id h_heap_buffer_at(id h, SEL s, NSUInteger n, MTLResourceOptions o, NSUInteger at) {
    id<MTLBuffer> x = ((buffer_at_fn)ORIG(o_heap_buffer_at))(h, s, n, o, at);
    gpu_used(x, h, x.allocatedSize);
    return x;
}
static void count_making(id<MTLDevice> dev) {
    Class c = [(id)dev class];
    boost_swap(c, @selector(newRenderPipelineStateWithDescriptor:error:), (IMP)h_render_pipeline, &o_render_pipeline);
    boost_swap(c, @selector(newComputePipelineStateWithFunction:error:), (IMP)h_compute_pipeline, &o_compute_pipeline);
    boost_swap(c, @selector(newTextureWithDescriptor:), (IMP)h_texture, &o_texture);
    MTLHeapDescriptor *hd = [MTLHeapDescriptor new];  // a throwaway heap, for its class
    hd.size = 16384;
    hd.storageMode = MTLStorageModePrivate;
    Class hc = [(id)[dev newHeapWithDescriptor:hd] class];
    boost_swap(hc, @selector(newTextureWithDescriptor:), (IMP)h_heap_texture, &o_heap_texture);
    boost_swap(hc, @selector(newBufferWithLength:options:), (IMP)h_heap_buffer, &o_heap_buffer);
    boost_swap(hc, @selector(newBufferWithLength:options:offset:), (IMP)h_heap_buffer_at, &o_heap_buffer_at);
    boost_swap(c, @selector(newBufferWithLength:options:), (IMP)h_buffer, &o_buffer);
    boost_swap(c, @selector(newHeapWithDescriptor:), (IMP)h_heap, &o_heap);
    Class bc = [(id)[dev newBufferWithLength:16 options:0] class];
    boost_swap(bc, @selector(newTextureWithDescriptor:offset:bytesPerRow:), (IMP)h_view, &o_view);
}

// ---- The game's Metal objects that stay -----------------------------------------------------------------------------

// Counted by kind, thread and the calls that made them. Those used before a sample began and still there at its end stay.
enum { PLACES = 64, PLACES_SHOWN = 8, STAY_LOGGED = 10 };  // the layer keeps up to 3 drawables: under 10 isn't logged
typedef struct {
    void *calls[CALLS];
    uint64_t tid;
    char thread[32];
    diag_kind_t kind;
    long alive, used, recent;  // recent: of used, those since the last sample began
} place_t;
static os_unfair_lock made_lk = OS_UNFAIR_LOCK_INIT;
static place_t places[PLACES];  // the first MADE_KINDS: all that don't fit in the others
static int n_places = MADE_KINDS;
static unsigned samples;

@interface BoostMade : NSObject {  // on the object, so it goes when the object does
@public
    place_t *place;
    bool used;
    unsigned sample;  // when it was used
}
@end
@implementation BoostMade
- (void)dealloc {
    os_unfair_lock_lock(&made_lk);
    place->alive--;
    if (used) {
        place->used--;
        if (sample == samples) place->recent--;
    }
    os_unfair_lock_unlock(&made_lk);
}
@end
static const void *K_MADE = &K_MADE;

static place_t *place_for(diag_kind_t kind, void *const calls[CALLS], uint64_t tid) {  // with made_lk
    for (int i = MADE_KINDS; i < n_places; i++)
        if (places[i].kind == kind && places[i].tid == tid && !memcmp(places[i].calls, calls, sizeof places[i].calls)) return &places[i];
    if (n_places == PLACES) {
        places[kind].kind = kind;
        return &places[kind];
    }
    place_t *p = &places[n_places++];
    p->kind = kind, p->tid = tid;
    memcpy(p->calls, calls, sizeof p->calls);
    if (pthread_main_np()) strlcpy(p->thread, "main", sizeof p->thread);
    else pthread_getname_np(pthread_self(), p->thread, sizeof p->thread);
    return p;
}
void diag_made(id made, diag_kind_t kind, void *caller) {
    if (!made) return;
    void *calls[CALLS];
    calls_from(caller, calls);
    uint64_t tid = 0;
    pthread_threadid_np(NULL, &tid);
    BoostMade *m = [BoostMade new];
    os_unfair_lock_lock(&made_lk);
    m->place = place_for(kind, calls, tid);
    m->place->alive++;
    os_unfair_lock_unlock(&made_lk);
    objc_setAssociatedObject(made, K_MADE, m, OBJC_ASSOCIATION_RETAIN);
}
void diag_used(id made) {
    __attribute__((objc_precise_lifetime)) BoostMade *m = objc_getAssociatedObject(made, K_MADE);  // let go of after the lock
    if (!m) return;
    os_unfair_lock_lock(&made_lk);
    if (!m->used) {
        m->used = true, m->sample = samples;
        m->place->used++, m->place->recent++;
    }
    os_unfair_lock_unlock(&made_lk);
}
static long alive(diag_kind_t kind) {
    long n = 0;
    os_unfair_lock_lock(&made_lk);
    for (int i = 0; i < n_places; i++)
        if (places[i].kind == kind) n += places[i].alive;
    os_unfair_lock_unlock(&made_lk);
    return n;
}
static void stay_begin(void) {  // a sample begins
    os_unfair_lock_lock(&made_lk);
    samples++;
    for (int i = 0; i < n_places; i++) places[i].recent = 0;
    os_unfair_lock_unlock(&made_lk);
}
static int most_first(const void *a, const void *b) {
    const place_t *x = a, *y = b;
    const long n = x->used - x->recent, k = y->used - y->recent;
    return n < k ? 1 : n > k ? -1 : 0;
}
static void log_stay(void) {
    static const char *const names[MADE_KINDS] = {"command buffers", "blit encoders", "drawables", "encoders of boost's own"};
    place_t now[PLACES];
    os_unfair_lock_lock(&made_lk);
    const int n = n_places;
    memcpy(now, places, sizeof now);
    os_unfair_lock_unlock(&made_lk);
    qsort(now, n, sizeof *now, most_first);
    for (int i = 0; i < n && i < PLACES_SHOWN; i++) {
        const place_t *p = &now[i];
        if (p->used - p->recent < STAY_LOGGED) return;
        char from[400];
        name_calls(p->calls, from, sizeof from);
        boost_log("boost: %ld %s still there %.0f s or more after use, made on thread %s (%llu) at %s", p->used - p->recent,
                  names[p->kind], SAMPLE_SECS, p->thread[0] ? p->thread : "without a name", p->tid, from[0] ? from : "other places");
    }
}
static IMP o_next_drawable;
static id h_next_drawable(id l, SEL s) {
    const double from = seconds();
    id d = ((id (*)(id, SEL))ORIG(o_next_drawable))(l, s);
    const double to = seconds();
    os_unfair_lock_lock(&lk);
    mark(in_next, from, to);
    drawable_thread = pthread_self();
    os_unfair_lock_unlock(&lk);
    diag_made(d, MADE_DRAWABLE, __builtin_return_address(0));
    if (d) diag_used(d);
    return d;
}

static id<MTLDevice> gpu;
void diag_install(Class c, id<MTLDevice> dev, bool layer_scaling) {
    gpu = dev;
    no_scale_pass = layer_scaling;
    count_making(dev);
    Method m = class_getInstanceMethod(c, @selector(addCompletedHandler:));
    o_add_done = m ? method_getImplementation(m) : NULL;
    if (!o_add_done || !boost_swap(c, @selector(commit), (IMP)h_commit, &o_commit))
        boost_log("boost: diagnostics: GPU time and errors not measured (Metal methods missing)");
    // A throwaway drawable, only for its class. Released at once: kept alive, it slows every later command buffer by ~1.4 µs.
    Class dc = Nil;
    @autoreleasepool {
        CAMetalLayer *l = [CAMetalLayer layer];
        l.device = dev;
        l.drawableSize = CGSizeMake(16, 16);
        dc = [(id)[l nextDrawable] class];
    }
    [CATransaction flush];
    boost_swap([CAMetalLayer class], @selector(nextDrawable), (IMP)h_next_drawable, &o_next_drawable);
    const bool p = dc && boost_swap(dc, @selector(present), (IMP)h_present, &o_present) != NULL;
    if (p) {
        boost_swap(dc, @selector(presentAtTime:), (IMP)h_present_t, &o_present_t);
        boost_swap(dc, @selector(presentAfterMinimumDuration:), (IMP)h_present_d, &o_present_d);
    } else boost_log("boost: diagnostics: frames not counted (no drawable class)");
}

static double footprint_gb(void) {
    task_vm_info_data_t vi;
    return task_figures(&vi, NULL) ? vi.phys_footprint / 1073741824.0 : -1;
}

// ---- The sizes the game renders at -------------------------------------------------------------------------------

enum { SIZES = 64, SIZES_SHOWN = 8 };
typedef struct { unsigned long w, h, n; } size_count_t;
static size_count_t sizes[SIZES];  // in this sample; n 0: free
static unsigned long sizes_rest;   // passes of sizes past those
void diag_pass_size(MTLRenderPassDescriptor *d) {
    for (int i = 0; i < 8; i++) {
        MTLRenderPassColorAttachmentDescriptor *a = d.colorAttachments[i];
        id<MTLTexture> t = a.texture;
        if (!t) continue;
        const unsigned long w = MAX(t.width >> a.level, 1u), h = MAX(t.height >> a.level, 1u);
        os_unfair_lock_lock(&lk);
        int k = 0;
        while (k < SIZES && sizes[k].n && (sizes[k].w != w || sizes[k].h != h)) k++;
        if (k < SIZES) sizes[k] = (size_count_t){w, h, sizes[k].n + 1};
        else sizes_rest++;
        os_unfair_lock_unlock(&lk);
        return;  // all attachments of a pass have one size, or it renders at the smallest
    }
}
static int by_area(const void *a, const void *b) {
    const size_count_t *x = a, *y = b;
    const unsigned long p = x->w * x->h, q = y->w * y->h;
    return (p < q) - (p > q);
}
// The sample's sizes, largest first, and starts over. cut_debug, cut_residency: in the sample too.
static void log_sizes(unsigned long frames, unsigned long cut_debug, unsigned long cut_residency) {
    size_count_t s[SIZES];
    os_unfair_lock_lock(&lk);
    memcpy(s, sizes, sizeof s);
    unsigned long rest = sizes_rest, more = 0;
    memset(sizes, 0, sizeof sizes);
    sizes_rest = 0;
    os_unfair_lock_unlock(&lk);
    if (!frames || !s[0].n) return;
    int n = 0;
    while (n < SIZES && s[n].n) n++;
    qsort(s, n, sizeof *s, by_area);
    char out[512] = "";
    for (int i = 0; i < n; i++) {
        const size_t at = strlen(out);
        if (i < SIZES_SHOWN) snprintf(out + at, sizeof out - at, "%s%lux%lu x%.1f", i ? ", " : "", s[i].w, s[i].h, (double)s[i].n / frames);
        else more++, rest += s[i].n;
    }
    if (rest) snprintf(out + strlen(out), sizeof out - strlen(out), ", %lu%s smaller sizes x%.1f", more, n == SIZES ? "+" : "", (double)rest / frames);
    boost_log("boost: render passes per frame: %s; drawable %lux%lu; merges prevented by a debug group %.1f, by a residency set %.1f",
              out, atomic_load(&last_w), atomic_load(&last_h), (double)cut_debug / frames, (double)cut_residency / frames);
}

typedef struct { double t, busy; unsigned long frames, background, cbs, errors, small, merged, conc, splits, cut_debug, cut_residency, late, waits[WAITS], buffers; slow_t slow, mid; uint32_t ft[FT_BINS]; } snap_t;
static snap_t snap(void) {
    snap_t s;
    s.t = CACurrentMediaTime();
    os_unfair_lock_lock(&lk);
    s.busy = gpu_busy, s.frames = n_frames, s.background = n_background, s.cbs = n_cbs, s.errors = n_errors, s.slow = slow, s.mid = mid, s.late = n_late;
    memcpy(s.waits, waits, sizeof waits);
    memcpy(s.ft, ft_hist, sizeof s.ft);
    os_unfair_lock_unlock(&lk);
    s.small = atomic_load(&diag_small_passes), s.merged = atomic_load(&diag_merged_passes), s.conc = atomic_load(&diag_concurrent_encoders);
    s.splits = atomic_load(&diag_splits), s.buffers = atomic_load(&made_buffers);
    s.cut_debug = atomic_load(&diag_cut_debug), s.cut_residency = atomic_load(&diag_cut_residency);
    return s;
}
// The settings of the layer the game presents on that decide how macOS shows it: once it is fullscreen, and when they change.
static void log_layer(CAMetalLayer *l, bool fullscreen) {
    static NSString *last;
    if (!l || (!last && !fullscreen)) return;
    NSString *now = [NSString stringWithFormat:@"opaque %s, framebufferOnly %s, maximumDrawableCount %lu, displaySyncEnabled %s, pixelFormat %lu, presentsWithTransaction %s, contentsGravity %@",
                     l.opaque ? "yes" : "no", l.framebufferOnly ? "yes" : "no", (unsigned long)l.maximumDrawableCount, l.displaySyncEnabled ? "yes" : "no",
                     (unsigned long)l.pixelFormat, l.presentsWithTransaction ? "yes" : "no", l.contentsGravity];
    if ([now isEqualToString:last]) return;
    last = now;
    boost_log("boost: Metal layer (%s): %s", fullscreen ? "fullscreen" : "windowed", now.UTF8String);
}
static NSWindow *game_window(void) {  // main thread
    for (NSWindow *w in NSApp.windows)
        if (w.isVisible && w.contentView.frame.size.width >= 200) return w;
    return nil;
}
static bool is_fullscreen(NSWindow *w) { return (w.styleMask & NSWindowStyleMaskFullScreen) != 0; }
static void log_window(void) {  // main thread
    NSWindow *w = game_window();
    if (!w) return;
    NSScreen *sc = w.screen;
    const NSUInteger i = sc ? [NSScreen.screens indexOfObject:sc] : NSNotFound;
    boost_log("boost: window %.0fx%.0f points, %s, on display %ld; drawable %lux%lu", w.contentView.frame.size.width,
              w.contentView.frame.size.height, is_fullscreen(w) ? "fullscreen" : "windowed",
              i == NSNotFound ? 0L : (long)i + 1, atomic_load(&last_w), atomic_load(&last_h));
}
// Frame times between two snapshots, each to within 1%. A hitch is a frame over twice the median and over 25 ms.
static void frame_times(char *out, size_t size, const snap_t *a, const snap_t *b) {
    unsigned long total = 0, seen = 0, hitches = 0;
    double median = 0, p99 = 0, worst = 0;
    for (int i = 0; i < FT_BINS; i++) total += b->ft[i] - a->ft[i];
    for (int i = 0; i < FT_BINS; i++) {
        const uint32_t n = b->ft[i] - a->ft[i];
        if (!n) continue;
        const double ms = exp((i + 0.5) / 50);
        seen += n;
        if (!median && seen * 2 >= total) median = ms;
        if (!p99 && seen * 100 >= total * 99) p99 = ms;
        if (median && ms > 2 * median && ms > 25) hitches += n;
        worst = ms;
    }
    if (!total) snprintf(out, size, "no frame times");
    else snprintf(out, size, "frame time median %.1f / 99%% %.1f / worst %.1f ms, %lu hitches", median, p99, worst, hitches);
    const unsigned long bg = b->background - a->background;
    if (bg) snprintf(out + strlen(out), size - strlen(out), " (without %lu frames in the background)", bg);
}
static void name_causes(char *out, size_t size, const slow_t *x, const slow_t *y) {
#define SLOW(i) y->with[i] - x->with[i], y->n[i] - x->n[i]
    snprintf(out, size, "%lu made pipelines (%lu), %lu made textures (%lu), %lu read from disk (%lu pages), "
             "%lu decompressed memory (%lu pages), %lu none of these",
             SLOW(MADE_PIPELINES), SLOW(MADE_TEXTURES), SLOW(READ_PAGES), SLOW(DECOMPRESSED), y->none - x->none);
#undef SLOW
}
#define MAKING "; %.1f ms in calls that made a pipeline, %.1f of it on the thread that takes the drawables"
#define MAKING_IN(k) (b->k.making - a->k.making) * 1000, (b->k.making_here - a->k.making_here) * 1000
static void log_slow(const snap_t *a, const snap_t *b) {
    if (b->slow.frames == a->slow.frames) return;
    char by[300];
    name_causes(by, sizeof by, &a->slow, &b->slow);
    boost_log("boost: %lu frames over %d ms: %s" MAKING, b->slow.frames - a->slow.frames, SLOW_MS, by, MAKING_IN(slow));
}
// The late frames of a health or session line's period: the causes of those log_slow leaves out, and what all waited for.
static void log_waits(const snap_t *a, const snap_t *b) {
    if (b->mid.frames != a->mid.frames || b->slow.frames != a->slow.frames) {
        char by[300];
        name_causes(by, sizeof by, &a->mid, &b->mid);
        boost_log("boost: %lu frames of %d to %d ms: %s; small buffers made: %lu in these, %lu in those over %d ms, %lu in all" MAKING,
                  b->mid.frames - a->mid.frames, LATE_MS, SLOW_MS, by, b->mid.buffers - a->mid.buffers, b->slow.buffers - a->slow.buffers,
                  SLOW_MS, b->buffers - a->buffers, MAKING_IN(mid));
    }
    unsigned long n[WAITS], sum = 0;
    for (int i = 0; i < WAITS; i++) sum += n[i] = b->waits[i] - a->waits[i];
    if (sum) boost_log("boost: %lu frames over %d ms waited for: CPU %lu, GPU %lu, drawable %lu, unknown %lu", sum, LATE_MS, n[ON_CPU], n[ON_GPU], n[ON_DRAWABLE], n[UNKNOWN]);
}
// What a late frame waited for. The GPU, busy nearly all the time: the game then often waits in nextDrawable too, for the GPU.
static int waited_for(const late_t *f) {
    const double t = f->to - f->from;
    return !f->known ? UNKNOWN : f->gpu > 0.9 * t ? ON_GPU : f->wait > 0.5 * t ? ON_DRAWABLE : ON_CPU;
}
// The late frames between two snapshots, with their gpu and wait. Not known: some is overwritten, because this runs too late, or
// the GPU hasn't finished as many command buffers as were committed by the frame's end. Leaves out frames that are overwritten.
static int late_frames(late_t f[LATE], const snap_t *a, const snap_t *b) {
    int n = 0;
    for (unsigned long i = a->late; i < b->late; i++) {
        os_unfair_lock_lock(&lk);  // for each frame, so that no thread of the game waits long
        if (n_late - i <= LATE) {
            late_t *x = &f[n++];
            *x = late[i % LATE];
            x->known = marked(gpu_on, x, &x->gpu) && marked(in_next, x, &x->wait) && n_cbs >= x->sent;
        }
        os_unfair_lock_unlock(&lk);
    }
    return n;
}
// Counts the late frames between two snapshots LATE_SECS apart, and logs a line when there are LATE_LOGGED or more. At most
// LATE_LINES lines in a row, and then one for every 3 periods. A period with fewer late frames gives one line back.
#define LATE_SECS 10.0
enum { LATE_LOGGED = 5, LATE_LINES = 60 };
static void log_late(const snap_t *a, const snap_t *b) {
    static int lines = LATE_LINES, left_out;  // one thread at a time: report_late's
    late_t f[LATE], worst = {.from = b->t, .to = b->t};
    const int n = (int)(b->late - a->late), kept = late_frames(f, a, b);
    int by[WAITS] = {[UNKNOWN] = n - kept}, with[CAUSES] = {0};
    for (int i = 0; i < kept; i++) by[waited_for(&f[i])]++;
    os_unfair_lock_lock(&lk);
    for (int i = 0; i < WAITS; i++) waits[i] += by[i];
    os_unfair_lock_unlock(&lk);
    if (n < LATE_LOGGED) { lines = MIN(lines + 1, LATE_LINES); return; }
    if (lines) lines--;
    else if (left_out < 2) { left_out++; return; }
    for (int i = 0; i < kept; i++) {
        if (f[i].to - f[i].from > worst.to - worst.from) worst = f[i];
        for (int k = 0; k < CAUSES; k++) with[k] += f[i].work >> k & 1;
    }
    const time_t at = time(NULL) - (time_t)(seconds() - worst.to);
    struct tm tm;
    char clock[16], more[48] = "";
    strftime(clock, sizeof clock, "%H:%M:%S", localtime_r(&at, &tm));
    if (left_out) snprintf(more, sizeof more, "; %d lines like this left out before", left_out);
    left_out = 0;
    boost_log("boost: %d frames over %d ms in %.0f s: %.1f fps, worst %.1f ms at %s (GPU busy %.1f, in nextDrawable %.1f); waited for: CPU %d, GPU %d, "
              "drawable %d, unknown %d; %d made pipelines, %d made textures, %d read from disk, %d decompressed memory%s", n, LATE_MS, b->t - a->t,
              (b->frames - a->frames) / (b->t - a->t), (worst.to - worst.from) * 1000, clock, worst.gpu * 1000, worst.wait * 1000, by[ON_CPU], by[ON_GPU],
              by[ON_DRAWABLE], by[UNKNOWN], with[MADE_PIPELINES], with[MADE_TEXTURES], with[READ_PAGES], with[DECOMPRESSED], more);
}
// Logs them some frames after b, when the GPU has finished them, one report at a time however late they run.
static void report_late(snap_t a, snap_t b, double secs) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("boost.late", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0)); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(secs * NSEC_PER_SEC)), q, ^{ log_late(&a, &b); });
}
static int by_value(const void *a, const void *b) {
    const float x = *(const float *)a, y = *(const float *)b;
    return (x > y) - (x < y);
}
static void log_shown(void) {  // the sample's, and starts over
    static float ms[SHOWN];    // one thread at a time: the health timer's
    os_unfair_lock_lock(&lk);
    const int n = n_shown, dropped = n_dropped;
    memcpy(ms, shown, n * sizeof *ms);
    n_shown = n_dropped = 0, shown_sample++;
    os_unfair_lock_unlock(&lk);
    if (!n) return;
    qsort(ms, n, sizeof *ms, by_value);
    boost_log("boost: from present to screen: median %.1f / 99%% %.1f ms (%d frames, %d never shown)", ms[n / 2], ms[n * 99 / 100], n, dropped);
}
// Memory by what it is for, as `vmmap` shows it: dirty and compressed pages, by the tag of their region.
enum { TAGS = 256, TAGS_SHOWN = 6 };
static const char *tag_name(int tag) {
    switch (tag) {
        case 0: return "no tag";
        case VM_MEMORY_MALLOC: return "malloc";
        case VM_MEMORY_STACK: return "stacks";
        case VM_MEMORY_DYLIB: return "libraries";
        case VM_MEMORY_IOKIT: return "IOKit";
        case VM_MEMORY_IOSURFACE: return "IOSurface";
        case VM_MEMORY_IOACCELERATOR: return "IOAccelerator";
        case VM_MEMORY_COREGRAPHICS: return "CoreGraphics";
        case VM_MEMORY_LAYERKIT: return "CoreAnimation";
        case VM_MEMORY_AUDIO: return "audio";
        default: return NULL;
    }
}
static unsigned long tag_bytes(unsigned long long bytes[TAGS]) {  // returns the number of regions
    unsigned long regions = 0;
    mach_vm_address_t at = 0;
    natural_t depth = 0;
    for (;;) {
        mach_vm_size_t size = 0;
        vm_region_submap_info_data_64_t r;
        mach_msg_type_number_t n = VM_REGION_SUBMAP_INFO_COUNT_64;
        if (mach_vm_region_recurse(mach_task_self(), &at, &size, &depth, (vm_region_recurse_info_t)&r, &n) != KERN_SUCCESS) return regions;
        if (r.is_submap) { depth++; continue; }
        const unsigned tag = r.user_tag;
        const bool heap = tag && tag <= VM_MEMORY_MALLOC_PROB_GUARD && tag != VM_MEMORY_ANALYSIS_TOOL;  // malloc has a tag per size class
        if (tag < TAGS) bytes[heap ? VM_MEMORY_MALLOC : tag] += (unsigned long long)(r.pages_dirtied + r.pages_swapped_out) * vm_page_size;
        regions++;
        at += size;
    }
}
// An amount of memory, with how much it grew since the last time, in all and for each frame.
typedef struct { double bytes; unsigned long frames; } amount_t;  // at the last time. frames 0: there was none
static void name_growth(char *out, size_t size, double bytes, amount_t *last) {
    os_unfair_lock_lock(&lk);
    const unsigned long frames = n_frames;
    os_unfair_lock_unlock(&lk);
    const double more = bytes - last->bytes;
    if (!last->frames) snprintf(out, size, "%.2f GB", bytes / 1073741824);
    else snprintf(out, size, "%.2f GB (%+.1f MB, %+.0f bytes per frame)", bytes / 1073741824, more / 1048576, more / MAX(frames - last->frames, 1ul));
    *last = (amount_t){bytes, frames};
}
static void log_allocated(void) {
    static amount_t last;  // one thread at a time: the health timer's
    unsigned long long bytes;
    char now[80];
    if (!pool_allocated(&bytes)) return;
    name_growth(now, sizeof now, bytes, &last);
    boost_log("boost: the game's own count of what it has allocated, with the change since the last line: %s", now);
}
// Not on the game's threads: it takes tens of ms. malloc_zone_statistics makes every thread's malloc wait, 2.6 ms measured with
// 5 GB in use, so it is only for here.
static void log_footprint(void) {
    const uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    unsigned long long bytes[TAGS] = {0};
    const unsigned long regions = tag_bytes(bytes);
    const uint64_t t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const double held = bytes[VM_MEMORY_MALLOC];
    task_vm_info_data_t vi = {0};
    task_figures(&vi, NULL);
    char tags[300] = "";
    for (int i = 0; i < TAGS_SHOWN; i++) {
        int top = 0;
        for (int k = 1; k < TAGS; k++)
            if (bytes[k] > bytes[top]) top = k;
        if (bytes[top] < 5 << 20) break;  // it would say 0.00
        char other[16];
        snprintf(other, sizeof other, "tag %d", top);
        const size_t at = strlen(tags);
        snprintf(tags + at, sizeof tags - at, "%s%s %.2f GB", i ? ", " : "", tag_name(top) ?: other, bytes[top] / 1073741824.0);
        bytes[top] = 0;
    }
    boost_log("boost: footprint by use: graphics %.2f GB; dirty and compressed by tag: %s (%lu regions in %.1f ms)",
              (vi.ledger_tag_graphics_footprint + vi.ledger_tag_graphics_footprint_compressed) / 1073741824.0, tags, regions, (t1 - t0) / 1e6);
    static amount_t last_held, last_used;
    char h[80], u[80];
    malloc_statistics_t s = {0};
    const uint64_t t2 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    malloc_zone_statistics(NULL, &s);
    const uint64_t t3 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    name_growth(h, sizeof h, held, &last_held), name_growth(u, sizeof u, s.size_in_use, &last_used);
    boost_log("boost: malloc, with the change since the last line: %s held, %s of it in use by %u blocks (counted in %.1f ms)", h, u, s.blocks_in_use, (t3 - t2) / 1e6);
}
// The walk can hold up page faults of the game's threads. So the first time, and then only while the game is in the background or
// 30 minutes after the last one, less a minute because the health timer isn't exact.
static void log_footprint_if_due(void) {
    static double last;  // one thread at a time: the health timer's
    const double t = seconds();
    if (last && atomic_load(&active) && t - last < 29 * 60) return;
    last = t;
    log_footprint();
}
static void log_memory(void) {
    task_vm_info_data_t vi = {0};
    task_figures(&vi, NULL);
    unsigned long textures, views, cbs;
    unsigned long long bytes;
    passes_kept(&textures, &views, &bytes);
    os_unfair_lock_lock(&lk);
    cbs = n_cbs;
    os_unfair_lock_unlock(&lk);
    boost_log("boost: memory: footprint %.2f GB, compressed %.2f GB, Metal %.2f GB; boost keeps %lu textures (%.1f MB) for %lu views, "
              "command buffers: %ld alive, %ld with boost's state, %ld not committed, %ld on the GPU, small passes: %ld alive",
              vi.phys_footprint / 1073741824.0, vi.compressed / 1073741824.0, gpu.currentAllocatedSize / 1073741824.0, textures,
              bytes / 1048576.0, views, alive(MADE_CB), atomic_load(&diag_states), atomic_load(&diag_cbs_open), (long)(atomic_load(&n_sent) - cbs), atomic_load(&diag_proxies));
}
// what: "health" (since the last health line) or "session". a..b: the whole period (fps, the parts); g: frames and seconds the GPU was sampled.
static void log_health(const char *what, snap_t a, snap_t b, double g_secs, unsigned long g_frames, double g_busy, unsigned long g_cbs) {
    const double secs = b.t - a.t;
    const unsigned long f = b.frames - a.frames;
    if (secs <= 0) return;
    NSProcessInfo *pi = NSProcessInfo.processInfo;
    char gpu[160] = "GPU not sampled";
    if (g_secs > 0 && g_frames)
        snprintf(gpu, sizeof gpu, "GPU %.0f%% busy (%.2f ms per frame, %.1f command buffers per frame, over %.0f s sampled)",
                 100 * g_busy / g_secs, 1000 * g_busy / g_frames, (double)g_cbs / g_frames, g_secs);
    if (!f) {
        boost_log("boost: %s (%.1f min): no frames presented, GPU errors %lu, memory %.1f GB", what, secs / 60, b.errors, footprint_gb());
        return;
    }
    static unsigned long session_most;
    unsigned long most = atomic_exchange(&diag_most_passes, 0);
    session_most = MAX(session_most, most);
    if (!strcmp(what, "session")) most = session_most;
    char ft[200];
    frame_times(ft, sizeof ft, &a, &b);
    boost_log("boost: %s (%.1f min): %.1f fps, %s, %s, small passes %.1f / merged %.1f / concurrent compute %.1f per frame, "
              "splits %lu (%.1f per frame), at most %lu render passes in a command buffer, GPU errors %lu, memory %.1f GB, thermal %s, Low Power Mode %s",
              what, secs / 60, f / secs, ft, gpu, (double)(b.small - a.small) / f, (double)(b.merged - a.merged) / f,
              (double)(b.conc - a.conc) / f, b.splits - a.splits, (double)(b.splits - a.splits) / f, most, b.errors, footprint_gb(), thermal_name(pi.thermalState), pi.lowPowerModeEnabled ? "on" : "off");
    log_slow(&a, &b);
}

static snap_t start_snap, prev_snap;
static double tot_g_secs, tot_g_busy;  // all samples, for the session line
static unsigned long tot_g_frames, tot_g_cbs;
static dispatch_source_t cfg_timer, health_timer, late_timer;  // kept for the life of the game
static void session_summary(void) {
    static atomic_bool once;
    if (atomic_exchange(&once, true) || !start_snap.t) return;
    const snap_t now = snap();
    log_health("session", start_snap, now, tot_g_secs, tot_g_frames, tot_g_busy, tot_g_cbs);
    log_waits(&start_snap, &now);
}
// Main queue: samples the GPU for SAMPLE_SECS, then logs the health line for the period since the last one.
static void sample_and_log(void) {
    const snap_t s0 = snap();
    stay_begin();
    os_unfair_lock_lock(&lk);
    const unsigned sample = shown_sample;
    os_unfair_lock_unlock(&lk);
    atomic_store(&diag_sampling, sample);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SAMPLE_SECS * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        atomic_store(&diag_sampling, 0);
        const snap_t s1 = snap();
        const double gs = s1.t - s0.t, gb = s1.busy - s0.busy;
        const unsigned long gf = s1.frames - s0.frames, gc = s1.cbs - s0.cbs;
        tot_g_secs += gs, tot_g_busy += gb, tot_g_frames += gf, tot_g_cbs += gc;
        const snap_t before = prev_snap;
        log_health("health", before, s1, gs, gf, gb, gc);
        log_sizes(gf, s1.cut_debug - s0.cut_debug, s1.cut_residency - s0.cut_residency);
        log_memory();
        log_window();
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            log_waits(&before, &s1);
            log_making();
            log_shown();
            log_makers();
            log_allocated();
            log_footprint_if_due();
            log_gpu();
            pool_log();
            log_stay();
        });
        prev_snap = s1;
    });
}

static void watch_active(void) {
    atomic_store(&active, !NSApp || NSApp.isActive);
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil
                usingBlock:^(NSNotification *n) { (void)n; atomic_store(&active, true); }];
    [nc addObserverForName:NSApplicationDidResignActiveNotification object:nil queue:nil
                usingBlock:^(NSNotification *n) { (void)n; atomic_store(&active, false); }];
}

void diag_start(boost_settings_t s, bool on) {
    log_mac();
    log_displays("at launch");
    log_libraries();
    log_game(s);
    log_settings_changes();
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        (void)n;
        boost_log("boost: thermal state %s", thermal_name(NSProcessInfo.processInfo.thermalState));
    }];
    [nc addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        (void)n;
        boost_log("boost: Low Power Mode %s", NSProcessInfo.processInfo.lowPowerModeEnabled ? "on" : "off");
    }];
    [nc addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *n) { (void)n; log_displays("changed"); }];
    // The game's graphics settings, every 30 seconds (it writes them when they change and when it quits), and its layer's.
    dispatch_source_t cfg = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(cfg, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), 30 * NSEC_PER_SEC, 5 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(cfg, ^{
        log_settings_changes();
        dispatch_async(dispatch_get_main_queue(), ^{ log_layer(game_layer, is_fullscreen(game_window())); });
    });
    dispatch_resume(cfg);
    cfg_timer = cfg;
    if (!on) return;
    watch_active();
    start_snap = prev_snap = snap();
    // The first sample soon after launch (GPU errors show at once), then every HEALTH_EVERY seconds.
    dispatch_source_t h = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(h, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(FIRST_SAMPLE * NSEC_PER_SEC)),
                              (uint64_t)(HEALTH_EVERY * NSEC_PER_SEC), NSEC_PER_SEC);
    dispatch_source_set_event_handler(h, ^{ sample_and_log(); });
    dispatch_resume(h);
    health_timer = h;
    dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(LATE_SECS * NSEC_PER_SEC)), (uint64_t)(LATE_SECS * NSEC_PER_SEC), NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(t, ^{
        static snap_t last;
        const snap_t a = last.t ? last : start_snap, b = last = snap();
        report_late(a, b, 0.5);
    });
    dispatch_resume(t);
    late_timer = t;
    atexit(session_summary);
    [nc addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil
                usingBlock:^(NSNotification *n) { (void)n; session_summary(); }];
}

#ifdef DIAG_BENCH
void diag_bench_sampling(bool on) { atomic_store(&diag_sampling, on); }
#endif
