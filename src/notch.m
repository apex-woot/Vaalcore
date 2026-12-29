// Fullscreen render size fix for Macs with a camera notch.
//
// macOS shows a fullscreen window only below the notch (2992x1878 on a 16-inch MacBook Pro at its default scaling),
// but PoE2's fullscreen resolution defaults to the whole panel (2992x1934). The game then renders, upscales and
// post-processes rows nobody can see, and squeezes the result into the visible area with an extra Catmull-Rom pass
// every frame: about 1 ms of GPU time, 8% of the frame rate on an M3 Max, and a 3% vertical squash.
//
// At launch: if the config asks for fullscreen (or borderless) at a display's width and a height a little off what a
// fullscreen window gets there (the whole panel, notch included: the game's default), set the height to the visible
// height before the game reads it. The game keeps the value.
// The size limit (game 1.0.1 and later): before it opens its window the game caps its resolution at the space a titled
// window would get inside the screen's usable area: +[NSWindow contentRectForFrameRect:[screen visibleFrame]
// styleMask:(window style without fullscreen)]. For fullscreen that is wrong on every Mac: it takes off a title bar
// (28 pt), the menu bar and a visible Dock, so a 2992x1878 config became 2992x1822, stretched to the screen and saved on
// exit. For the game's own calls, while the config asks for fullscreen or borderless, the answer is the area a
// fullscreen window really gets on that screen: the whole screen below the notch (all of it where there is no notch).
// After launch: once the game is fullscreen, compare the configured size with the window it really got. If the height
// is slightly off (another model, another scaling, a rounding difference), remember the real height and write it to
// the config, so the next launch is exact. Nothing else in the config is touched; every change is logged.
#import "notch.h"
#include <unistd.h>
#include <dlfcn.h>
#include <wchar.h>
#include <stdatomic.h>
#include <sys/mman.h>
#include <mach-o/getsect.h>
#include <mach-o/dyld.h>

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

#import "hooks.h"
#import "log.h"
#import "notchrec.h"
#import "settings.h"

static NSString *support_dir(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/poe2-mac-boost"];
}
static NSString *record_path(void) { return [support_dir() stringByAppendingPathComponent:@"notch.json"]; }

// <install>/Preferences/poe2_production_Config.ini, next to the .app (any Steam library or install location).
static NSString *config_path(void) {
    NSString *app = NSBundle.mainBundle.bundlePath;
    NSString *p = [[app.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Preferences"]
                   stringByAppendingPathComponent:@"poe2_production_Config.ini"];
    if ([NSFileManager.defaultManager fileExistsAtPath:p]) return p;
    p = [NSHomeDirectory() stringByAppendingPathComponent:
         @"Library/Application Support/Steam/steamapps/common/Path of Exile 2/Preferences/poe2_production_Config.ini"];
    return [NSFileManager.defaultManager fileExistsAtPath:p] ? p : nil;
}

typedef struct { NSMutableArray<NSString *> *lines; long w, h; NSUInteger h_line; bool fullscreen, borderless; } config_t;

static bool read_config(NSString *path, config_t *c) {
    NSString *ini = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
    if (!ini) return false;
    *c = (config_t){[[ini componentsSeparatedByString:@"\n"] mutableCopy], -1, -1, NSNotFound, false, false};
    for (NSUInteger i = 0; i < c->lines.count; i++) {
        NSString *l = [c->lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([l hasPrefix:@"resolution_width="]) c->w = [[l substringFromIndex:17] integerValue];
        else if ([l hasPrefix:@"resolution_height="]) { c->h = [[l substringFromIndex:18] integerValue]; c->h_line = i; }
        else if ([l isEqualToString:@"fullscreen=true"]) c->fullscreen = true;
        else if ([l isEqualToString:@"borderless_windowed_fullscreen=true"]) c->borderless = true;
    }
    return c->w > 0 && c->h > 0 && c->h_line != NSNotFound;
}

// Rewrites only the number on the resolution_height line (keeps its line ending), and records the change for the
// display size pw x ph in notch.json (the first write per size keeps the original, so turning the fix off can undo it).
static bool write_height(NSString *path, config_t *c, long h, long pw, long ph, long original) {
    c->lines[c->h_line] = [c->lines[c->h_line] stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"=%ld", c->h]
                                                                         withString:[NSString stringWithFormat:@"=%ld", h]];
    NSError *err = nil;
    if (![[c->lines componentsJoinedByString:@"\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
        boost_log("boost: notch could not write %s: %s", path.UTF8String, err.localizedDescription.UTF8String);
        return false;
    }
    [NSFileManager.defaultManager createDirectoryAtPath:support_dir() withIntermediateDirectories:YES attributes:nil error:nil];
    if (!notchrec_save(record_path().fileSystemRepresentation, (int)pw, (int)ph, (int)original, (int)h))
        boost_log("boost: notch could not record the change in %s", record_path().UTF8String);
    return true;
}

// Learned visible heights: one line per display, "panel_w panel_h visible_h".
static NSString *learned_path(void) { return [support_dir() stringByAppendingPathComponent:@"notch-heights"]; }
static long learned_height(long pw, long ph) {
    NSString *s = [NSString stringWithContentsOfFile:learned_path() encoding:NSUTF8StringEncoding error:nil];
    for (NSString *l in [s componentsSeparatedByString:@"\n"]) {
        long a, b, v;
        if (sscanf(l.UTF8String, "%ld %ld %ld", &a, &b, &v) == 3 && a == pw && b == ph && v > ph / 2 && v < ph) return v;
    }
    return 0;
}
static void learn_height(long pw, long ph, long v) {
    NSMutableArray<NSString *> *keep = [NSMutableArray array];
    NSString *s = [NSString stringWithContentsOfFile:learned_path() encoding:NSUTF8StringEncoding error:nil];
    for (NSString *l in [s componentsSeparatedByString:@"\n"]) {
        long a, b, x;
        if (sscanf(l.UTF8String, "%ld %ld %ld", &a, &b, &x) == 3 && !(a == pw && b == ph)) [keep addObject:l];
    }
    [keep addObject:[NSString stringWithFormat:@"%ld %ld %ld", pw, ph, v]];
    [NSFileManager.defaultManager createDirectoryAtPath:support_dir() withIntermediateDirectories:YES attributes:nil error:nil];
    [[[keep componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] writeToFile:learned_path() atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

typedef struct { long pw, ph, vh; } notch_t;  // a display: full size and the height a fullscreen window gets

// Every display: full size and the height a fullscreen window really gets (below the notch; learned where measured).
static int all_displays(notch_t *out, int max) {
    int n = 0;
    for (NSScreen *s in NSScreen.screens) {
        if (n >= max) break;
        const CGFloat scale = s.backingScaleFactor, inset = [s respondsToSelector:@selector(safeAreaInsets)] ? s.safeAreaInsets.top : 0;
        const long pw = lround(s.frame.size.width * scale), ph = lround(s.frame.size.height * scale);
        long vh = inset > 0 ? learned_height(pw, ph) : 0;
        if (!vh) vh = lround(floor(s.frame.size.height - inset) * scale);  // a fullscreen window gets whole points
        out[n++] = (notch_t){pw, ph, vh};
    }
    return n;
}

// A fullscreen config with a display's width and a height a little off its fullscreen height (the full panel on a
// notched Mac, the game's own default; or the title-bar-short height game 1.0.1 saves after a fullscreen toggle) is set
// to that height. Further off is a choice (a lower resolution on purpose) and is left alone.
static void apply(void) {
    NSString *path = config_path();
    config_t c;
    if (!read_config(path, &c)) { boost_log("boost: notch: no readable config (%s)", path ? path.UTF8String : "not found"); return; }
    if (!c.fullscreen && !c.borderless) { boost_log("boost: notch windowed mode, nothing to do"); return; }
    notch_t d[8]; const int n = all_displays(d, 8);
    for (int i = 0; i < n; i++) {
        if (c.w != d[i].pw || c.h > d[i].ph || c.h < d[i].ph - d[i].ph / 12) continue;  // notch + a title bar fit in 1/12
        if (c.h == d[i].vh) { boost_log("boost: notch fullscreen %ldx%ld is the display's fullscreen size, nothing to do", c.w, c.h); return; }
        const long was = c.h;
        if (write_height(path, &c, d[i].vh, d[i].pw, d[i].ph, d[i].ph))
            boost_log("boost: notch fullscreen %ldx%ld is not what the display shows; set height %ld (the visible area)", c.w, was, d[i].vh);
        return;
    }
    boost_log("boost: notch config %ldx%ld is not near a display's fullscreen size (%d display%s), nothing to do", c.w, c.h, n, n == 1 ? "" : "s");
}

// The game's fullscreen window size in pixels, or 0x0.
static void game_fullscreen_size(long *w, long *h, long *pw, long *ph) {
    *w = *h = *pw = *ph = 0;
    for (NSWindow *win in NSApp.windows) {
        if (!(win.styleMask & NSWindowStyleMaskFullScreen) || ![win.contentView.layer isKindOfClass:[CAMetalLayer class]]) {
            // the game's view may be a subview; look one level down
            bool metal = false;
            for (NSView *v in win.contentView.subviews) if ([v.layer isKindOfClass:[CAMetalLayer class]]) metal = true;
            if (!(win.styleMask & NSWindowStyleMaskFullScreen) || !metal) continue;
        }
        const CGFloat scale = win.backingScaleFactor;
        *w = lround(win.contentView.bounds.size.width * scale);
        *h = lround(win.contentView.bounds.size.height * scale);
        *pw = lround(win.screen.frame.size.width * scale);
        *ph = lround(win.screen.frame.size.height * scale);
        return;
    }
}

static void verify(int tries_left) {
    long w, h, pw, ph;
    game_fullscreen_size(&w, &h, &pw, &ph);
    if (!w) {  // not fullscreen (yet): look again later, for a few minutes
        if (tries_left > 0)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ verify(tries_left - 1); });
        return;
    }
    NSString *path = config_path();
    config_t c;
    if (!read_config(path, &c)) return;
    if (c.w == w && c.h == h) { boost_log("boost: notch check: fullscreen window %ldx%ld matches the config", w, h); return; }
    // Only the case this fix is about: same width, a slightly shorter window on a notched panel.
    if (c.w != w || h >= ph || h < ph - ph / 20 || (c.h != ph && labs(c.h - h) > ph / 20)) {
        boost_log("boost: notch check: fullscreen window %ldx%ld, config %ldx%ld, panel %ldx%ld: not a notch mismatch, left alone", w, h, c.w, c.h, pw, ph);
        return;
    }
    learn_height(pw, ph, h);
    // The height found here may be one the game itself wrote (a capped or rounded one), so it is no original to put
    // back: if nothing is recorded yet, the record keeps the full panel height, the game's own default.
    if (write_height(path, &c, h, pw, ph, ph))
        boost_log("boost: notch check: config height %ld but the fullscreen window is %ld high; set %ld for the next launch", c.h, h, h);
}

// Display modes. The game builds its resolution list from the display's modes and, whenever it enters fullscreen, takes
// its size from the mode (2992x1934 on a 16" MacBook Pro: the whole panel, notch included), so it drew rows nobody sees
// and macOS shrank the picture, leaving black bars. It asks each mode's height with CGDisplayModeGetPixelHeight: for
// every mode of a notched display the game is told the height a fullscreen window really gets at that mode, so every
// size in its list (not only the default) renders at exactly the shape the screen shows. Widths are unchanged.
typedef struct { long pw, ph, pth, vh; } mode_fit_t;
static mode_fit_t fits[256];
static int n_fits;
static size_t (*real_pixel_height)(CGDisplayModeRef);
static size_t my_pixel_height(CGDisplayModeRef m) {
    const size_t h = real_pixel_height(m), w = CGDisplayModeGetPixelWidth(m), pth = CGDisplayModeGetHeight(m);
    for (int i = 0; i < n_fits; i++)
        if ((long)w == fits[i].pw && (long)h == fits[i].ph && (long)pth == fits[i].pth) return (size_t)fits[i].vh;
    return h;
}
// The notch is a fixed share of the panel's height, so a mode with H points shows floor(H - H * inset/frame) points of
// fullscreen window (whole points), times the mode's pixels per point. The current mode uses the measured height.
static void build_mode_fits(void) {
    n_fits = 0;
    for (NSScreen *s in NSScreen.screens) {
        if (![s respondsToSelector:@selector(safeAreaInsets)] || s.safeAreaInsets.top <= 0) continue;
        const CGDirectDisplayID did = [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
        const double share = s.safeAreaInsets.top / s.frame.size.height;
        const CGFloat scale = s.backingScaleFactor;
        const long cur_pw = lround(s.frame.size.width * scale), cur_ph = lround(s.frame.size.height * scale);
        long cur_vh = learned_height(cur_pw, cur_ph);
        if (!cur_vh) cur_vh = lround(floor(s.frame.size.height - s.safeAreaInsets.top) * scale);
        CFArrayRef modes = CGDisplayCopyAllDisplayModes(did, (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES});
        for (CFIndex k = 0; modes && k < CFArrayGetCount(modes) && n_fits < 256; k++) {
            CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, k);
            const long pw = (long)CGDisplayModeGetPixelWidth(m), ph = (long)CGDisplayModeGetPixelHeight(m), pth = (long)CGDisplayModeGetHeight(m);
            if (pw <= 0 || ph <= 0 || pth <= 0) continue;
            long vh = lround(floor(pth - pth * share) * ((double)ph / pth));
            if (pw == cur_pw && ph == cur_ph && pth == lround(s.frame.size.height)) vh = cur_vh;
            if (vh <= 0 || vh >= ph) continue;
            fits[n_fits++] = (mode_fit_t){pw, ph, pth, vh};
        }
        if (modes) CFRelease(modes);
        boost_log("boost: notch display modes of %ldx%ld fitted below the notch (%d modes; current %ldx%ld -> %ldx%ld)",
                  cur_pw, cur_ph, n_fits, cur_pw, cur_ph, cur_pw, cur_vh);
    }
}
static int rebind_main(void *old, void *repl) {  // the game's GOT cells that hold `old`
    const struct mach_header_64 *mh = NULL;
    for (uint32_t i = 0; i < _dyld_image_count(); i++)
        if (_dyld_get_image_header(i)->filetype == MH_EXECUTE) { mh = (const struct mach_header_64 *)_dyld_get_image_header(i); break; }
    if (!mh || !old) return 0;
    int n = 0;
    static const char *const sects[][2] = {{"__DATA_CONST", "__got"}, {"__DATA", "__got"}, {"__DATA", "__la_symbol_ptr"}};
    for (size_t k = 0; k < 3; k++) {
        unsigned long size = 0;
        uint8_t *sec = getsectiondata(mh, sects[k][0], sects[k][1], &size);
        for (unsigned long o = 0; sec && o + 8 <= size; o += 8) {
            void **cell = (void **)(sec + o);
            if (*cell != old) continue;
            const uintptr_t pg = (uintptr_t)cell & ~(uintptr_t)(getpagesize() - 1);
            if (mprotect((void *)pg, (size_t)getpagesize(), PROT_READ | PROT_WRITE)) continue;
            *cell = repl; n++;
        }
    }
    return n;
}
static void hook_display_modes(void) {
    build_mode_fits();
    if (!n_fits) return;
    real_pixel_height = CGDisplayModeGetPixelHeight;
    const int n = rebind_main((void *)real_pixel_height, (void *)my_pixel_height);
    boost_log("boost: notch display mode heights %s", n ? "hooked (every size in the game's list fits below the notch)" : "not hooked");
}

// The area a fullscreen window gets on screen s, in points: the whole screen below the notch.
static NSRect fullscreen_area(NSScreen *s) {
    NSRect f = s.frame;
    const CGFloat inset = [s respondsToSelector:@selector(safeAreaInsets)] ? s.safeAreaInsets.top : 0;
    if (inset > 0) f.size.height = floor(f.size.height - inset);  // a fullscreen window gets whole points
    return f;
}

// The game's display mode as boost last saw it switch (see "Switching to fullscreen" below), and the size a fullscreen
// window gets on the game's screen, in pixels.
enum { MODE_UNKNOWN = -1, MODE_WINDOWED = 0, MODE_FULLSCREEN = 1 };
static _Atomic int game_mode = MODE_UNKNOWN;
static _Atomic long screen_full_w, screen_full_h;
static const struct mach_header *game_header;
static bool from_game(const void *ret) {
    Dl_info di;
    return game_header && dladdr(ret, &di) && di.dli_fbase == game_header;
}
static bool config_wants_fullscreen(void) {
    config_t c;
    return read_config(config_path(), &c) && (c.fullscreen || c.borderless);
}
typedef NSRect (*content_rect_fn)(id, SEL, NSRect, NSWindowStyleMask);
static _Atomic(content_rect_fn) real_content_rect;
static NSRect my_content_rect(id cls, SEL sel, NSRect frame, NSWindowStyleMask style) {
    const content_rect_fn real = atomic_load_explicit(&real_content_rect, memory_order_acquire);
    const NSRect r = real(cls, sel, frame, style);
    if (!from_game(__builtin_return_address(0)) || !NSThread.isMainThread) return r;
    // A rect that is most of a screen (its usable area, or the area below its notch: the game asks with both) means
    // "how big may the game be on this screen". Smaller rects are ordinary window sizes and keep the real answer.
    const NSPoint mid = NSMakePoint(NSMidX(frame), NSMidY(frame));
    for (NSScreen *s in NSScreen.screens) {
        const NSRect sf = s.frame;
        if (!NSPointInRect(mid, sf) || !NSContainsRect(NSInsetRect(sf, -1, -1), frame)) continue;
        if (frame.size.width * frame.size.height < 0.8 * sf.size.width * sf.size.height) return r;
        const NSRect full = fullscreen_area(s);
        const CGFloat scale = s.backingScaleFactor;
        atomic_store(&screen_full_w, lround(full.size.width * scale));  // for the mode switch below
        atomic_store(&screen_full_h, lround(full.size.height * scale));
#ifdef BOOST_DEV
        static _Atomic int calls;
        if (atomic_fetch_add(&calls, 1) < 200)
            boost_log("dev: size limit asked frame %.1fx%.1f style %lx -> %.1fx%.1f; game mode %d config fullscreen %d",
                      frame.size.width, frame.size.height, (unsigned long)style, r.size.width, r.size.height, atomic_load(&game_mode), config_wants_fullscreen());
#endif
        const int mode = atomic_load(&game_mode);
        if (mode == MODE_WINDOWED || (mode == MODE_UNKNOWN && !config_wants_fullscreen())) return r;
        if (NSEqualSizes(full.size, r.size)) return r;
        static _Atomic bool said;
        if (!atomic_exchange(&said, true))
            boost_log("boost: notch fullscreen size limit %.0fx%.0f raised to the screen's fullscreen area %.0fx%.0f",
                      r.size.width * scale, r.size.height * scale, full.size.width * scale, full.size.height * scale);
        return full;
    }
    return r;
}
static void hook_size_limit(void) {  // see "The size limit" at the top
    for (uint32_t i = 0; i < _dyld_image_count(); i++)
        if (_dyld_get_image_header(i)->filetype == MH_EXECUTE) { game_header = _dyld_get_image_header(i); break; }
    IMP orig = NULL;
    if (boost_swap(object_getClass([NSWindow class]), @selector(contentRectForFrameRect:styleMask:), (IMP)my_content_rect, &orig))
        atomic_store_explicit(&real_content_rect, (content_rect_fn)orig, memory_order_release);
    boost_log("boost: notch fullscreen size limit %s", orig ? "hooked (fullscreen uses the whole screen below the notch)" : "not hooked");
}

// Switching to fullscreen during a session. While windowed, the game keeps its resolution setting at the window's size
// (2992x1822 on a 16" MacBook Pro: the title bar takes 56 rows). When it then goes fullscreen it keeps that setting, so
// the session renders 1822 rows and macOS stretches them to the 1878-row screen: softer and about 4% slower. The game
// switches modes through one entry of a table of function pointers ("set display mode", which loads the settings,
// sets the mode, applies them and saves). That table is data, so boost can take over the entry: when the game leaves
// fullscreen boost remembers the resolution it had, and when it goes back boost puts that resolution in the settings
// first, or the size of the whole screen below the notch if the game started windowed. The addresses below belong to
// one game build; boost checks every one of them before taking over the entry and does nothing on any other build.
typedef struct {
    const char *label;
    uintptr_t slot, set_mode, owner, get_int, set_int, s_display, s_width, s_height;  // addresses as linked (base 0x100000000)
    uint32_t config_off;                                                              // owner -> settings store
    uint32_t code[4][8];                                                              // first words of set_mode, owner, get_int, set_int
} game_layout_t;
static const game_layout_t layouts[] = {
    {"27643583", 0x10498dd30, 0x100857b18, 0x1020733c8, 0x1020703d8, 0x102070e90, 0x1040e2d0c, 0x1040e310c, 0x1040e3150, 0x4d0,
     {{0xd10543ff, 0xa9134ff4, 0xa9147bfd, 0x910503fd, 0xaa0103f3, 0x94b62ec3, 0xb4000240, 0x94606e25},
      {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xb0017428, 0x91192108, 0x38bfc108, 0x360000c8, 0xb0017420},
      {0xd10583ff, 0xa9125ff8, 0xa91357f6, 0xa9144ff4, 0xa9157bfd, 0x910543fd, 0xaa0503f3, 0xaa0403f5},
      {0xd106c3ff, 0xa9156ffc, 0xa91667fa, 0xa9175ff8, 0xa91857f6, 0xa9194ff4, 0xa91a7bfd, 0x910683fd}}},
};
typedef int (*set_mode_fn)(void *, int);
typedef void *(*owner_fn)(void);
typedef int (*get_int_fn)(void *, const wchar_t *, int, const wchar_t *, int, int *);
typedef void (*set_int_fn)(void *, const wchar_t *, int, const wchar_t *, int, int, int);
static set_mode_fn real_set_mode;
static owner_fn game_owner;
static get_int_fn game_get_int;
static set_int_fn game_set_int;
static const wchar_t *k_display, *k_width, *k_height;
static uint32_t config_off;
static bool launched_windowed;
static long fs_w, fs_h;  // the fullscreen resolution before the game last left fullscreen (0: none this session)

static void *settings_store(void) { void *o = game_owner(); return o ? *(void **)((char *)o + config_off) : NULL; }
static void read_resolution(void *store, int *w, int *h) {
    *w = *h = 0;
    game_get_int(store, k_display, 7, k_width, 16, w);
    game_get_int(store, k_display, 7, k_height, 17, h);
}
static int my_set_mode(void *self, int mode) {
    const int before = atomic_load(&game_mode);
    void *store = settings_store();
    if (store) {
        int w, h;
        read_resolution(store, &w, &h);
#ifdef BOOST_DEV
        boost_log("dev: set display mode %d (was %d) resolution %dx%d %s", mode, before, w, h, NSThread.isMainThread ? "main" : "other thread");
#endif
        const bool was_windowed = before == MODE_WINDOWED || (before == MODE_UNKNOWN && launched_windowed);
        if (mode == MODE_FULLSCREEN && was_windowed) {
            long tw = fs_w, th = fs_h;
            if (!tw || !th) { tw = atomic_load(&screen_full_w); th = atomic_load(&screen_full_h); }
            if (tw >= 800 && th >= 600 && (w != tw || h != th)) {
                game_set_int(store, k_display, 7, k_width, 16, (int)tw, 0);
                game_set_int(store, k_display, 7, k_height, 17, (int)th, 0);
                boost_log("boost: notch going fullscreen at %dx%d (the window's size); set %ldx%ld (%s)", w, h, tw, th,
                          fs_w ? "the fullscreen resolution before" : "the screen below the notch");
            }
        } else if (mode != MODE_FULLSCREEN && !was_windowed && w >= 800 && h >= 600) {
            fs_w = w; fs_h = h;  // leaving fullscreen: the settings still hold the fullscreen resolution
        }
    }
    atomic_store(&game_mode, mode == MODE_FULLSCREEN ? MODE_FULLSCREEN : MODE_WINDOWED);
    return real_set_mode(self, mode);
}
#ifdef BOOST_DEV
void notch_dev_state(char *out, size_t n) {  // main thread
    int w = 0, h = 0;
    void *store = game_owner ? settings_store() : NULL;
    if (store) read_resolution(store, &w, &h);
    snprintf(out, n, "setting %dx%d mode %d remembered %ldx%ld screen %ldx%ld hooked %d", w, h, atomic_load(&game_mode), fs_w, fs_h,
             atomic_load(&screen_full_w), atomic_load(&screen_full_h), real_set_mode != NULL);
}
#endif
static bool code_matches(uintptr_t at, const uint32_t want[8]) { return !memcmp((const void *)at, want, 8 * sizeof(uint32_t)); }
static bool wide_is(uintptr_t at, const wchar_t *want) { return !wcscmp((const wchar_t *)at, want); }
static void hook_mode_switch(void) {
    if (!game_header) return;
    const intptr_t slide = (intptr_t)game_header - 0x100000000;
    for (size_t i = 0; i < sizeof layouts / sizeof *layouts; i++) {
        const game_layout_t *L = &layouts[i];
        void **slot = (void **)(L->slot + slide);
        if (*slot != (void *)(L->set_mode + slide)) continue;
        if (!code_matches(L->set_mode + slide, L->code[0]) || !code_matches(L->owner + slide, L->code[1]) ||
            !code_matches(L->get_int + slide, L->code[2]) || !code_matches(L->set_int + slide, L->code[3])) continue;
        if (!wide_is(L->s_display + slide, L"DISPLAY") || !wide_is(L->s_width + slide, L"resolution_width") ||
            !wide_is(L->s_height + slide, L"resolution_height")) continue;
        game_owner = (owner_fn)(L->owner + slide);
        game_get_int = (get_int_fn)(L->get_int + slide);
        game_set_int = (set_int_fn)(L->set_int + slide);
        k_display = (const wchar_t *)(L->s_display + slide);
        k_width = (const wchar_t *)(L->s_width + slide);
        k_height = (const wchar_t *)(L->s_height + slide);
        config_off = L->config_off;
        real_set_mode = (set_mode_fn)*slot;
        const uintptr_t pg = (uintptr_t)slot & ~(uintptr_t)(getpagesize() - 1);
        if (mprotect((void *)pg, (size_t)getpagesize(), PROT_READ | PROT_WRITE)) { boost_log("boost: notch mode switch not hooked (memory)"); return; }
        *slot = (void *)my_set_mode;
        boost_log("boost: notch mode switch hooked (game build %s): going fullscreen mid-session keeps the fullscreen size", L->label);
        return;
    }
    boost_log("boost: notch mode switch not hooked: this game build isn't one boost knows the layout of");
}

void notch_start(bool on) {
    @autoreleasepool {
        if (!on) {  // turned off (or Boost as a whole is): put back what the fix wrote
            NSString *path = config_path();
            const int n = path ? notchrec_undo(record_path().fileSystemRepresentation, path.fileSystemRepresentation) : 0;
            if (n) boost_log("boost: notch off: put the config's fullscreen height back (%d size%s)", n, n == 1 ? "" : "s");
            return;
        }
        apply();
        config_t c;
        launched_windowed = read_config(config_path(), &c) && !c.fullscreen && !c.borderless;
        hook_display_modes();
        hook_size_limit();
        hook_mode_switch();
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ @autoreleasepool { verify(20); } });
}
