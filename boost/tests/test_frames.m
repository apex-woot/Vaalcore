// Frame times, slow frames, render sizes and the Metal layer in the log (src/diag.m): presents at times set here, no GPU.
#include <time.h>
static unsigned long long clock_ns, tick;  // tick: added at each reading
#define clock_gettime_nsec_np(c) (clock_ns += tick)
#include "../src/diag.m"
#undef clock_gettime_nsec_np
#include <stdarg.h>
#include <sys/mman.h>
#include <stdio.h>

static int failures;
#define CHECK(c) do { if (!(c)) { printf("  FAIL %s:%d %s\n       %s\n", __FILE__, __LINE__, #c, line); failures++; } } while (0)

static char line[1200], all[8192];  // the last line, and all since all was emptied
static _Atomic int logging, overlaps, logged;  // calls of boost_log going on, those that began during another, and all
static bool slow_log;
void boost_log(const char *fmt, ...) {
    if (atomic_fetch_add(&logging, 1)) overlaps++;
    if (slow_log) usleep(2000);
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    strlcat(all, line, sizeof all);
    logging--, logged++;
}
void passes_kept(unsigned long *t, unsigned long *v, unsigned long long *b) { *t = *v = 0, *b = 0; }
void pool_made(size_t length, size_t options) { (void)length; (void)options; }
void pool_log(void) {}
static void *held;  // a page that boost holds for the game, with the reference the game is to get
void *pool_take(size_t length, size_t options, const void *caller) {
    void *const page = length == 16 << 20 && !options && caller ? held : NULL;
    if (page) held = NULL;
    return page;
}
static unsigned long long allocated;  // by the game's own count; 0: another build
bool pool_allocated(unsigned long long *bytes) { return allocated && (*bytes = allocated, true); }
static void no_present(id d, SEL s) { (void)d; (void)s; }
static void frames(int n, double ms) {
    for (int i = 0; i < n; i++) {
        clock_ns += (unsigned long long)(ms * 1e6);
        h_present(NSApp, @selector(present));
    }
}
// The line's four figures; the times are kept to within 1%.
static bool says(double median, double p99, double worst, unsigned long hitches) {
    double m, p, w;
    unsigned long h;
    const char *f = strstr(all, "frame time median ");
    const bool ok = f && sscanf(f, "frame time median %lf / 99%% %lf / worst %lf ms, %lu hitches", &m, &p, &w, &h) == 4 &&
           fabs(m - median) < 0.02 * median && fabs(p - p99) < 0.02 * p99 && fabs(w - worst) < 0.02 * worst && h == hitches;
    all[0] = 0;
    return ok;
}

// A command buffer that is only its times. Another thread may use it once it is committed, so after that boost may only in its handler.
@interface Sent : NSObject {
@public
    double from, to;
    bool committed;
    void (^handler)(id);
}
@end
static int touched;  // uses that weren't allowed
static bool in_handler;
static void use(Sent *c) { touched += c->committed && !in_handler; }
@implementation Sent
- (MTLCommandBufferStatus)status { use(self); return MTLCommandBufferStatusCompleted; }
- (CFTimeInterval)GPUStartTime { use(self); return from; }
- (CFTimeInterval)GPUEndTime { use(self); return to; }
@end
static double now(void) { return clock_ns / 1e9; }
static void add_done(Sent *c, SEL s, void (^block)(id)) { (void)s; use(c); c->handler = block; }
static void commit(Sent *c, SEL s) { (void)s; use(c); c->committed = true; }
static Sent *sent_from(double from, double to) {  // ms from now
    Sent *c = [Sent new];
    c->from = now() + from / 1000, c->to = now() + to / 1000;
    h_commit(c, @selector(commit));
    return c;
}
static void finish(Sent *c) {
    in_handler = true;
    c->handler(c);
    in_handler = false;
}
// A drawable that is shown when the test says: at once, or later.
@interface Shown : NSObject
@property CFTimeInterval presentedTime;
@property NSMutableArray *later;  // the blocks, for the test to call
@end
@implementation Shown
- (void)addPresentedHandler:(void (^)(id))block {
    if (self.later) [self.later addObject:block];
    else block(self);
}
@end
static double waiting;  // ms in nextDrawable
static id no_drawable(id l, SEL s) { (void)l; (void)s; clock_ns += (unsigned long long)(waiting * 1e6); return nil; }
static void wait_for_drawable(double ms) {
    waiting = ms;
    (void)h_next_drawable(nil, @selector(nextDrawable));
}
// A call that makes a pipeline and takes this long, on this thread or another.
static bool present_first;  // a frame is presented 1 ms into it
BOOST_RETAINED static id new_pipeline(id d, SEL s, id p, NSError **e) {
    (void)d; (void)s; (void)e;
    if (present_first) frames(1, 1);
    clock_ns += (unsigned long long)([p doubleValue] * 1e6);
    return [NSObject new];
}
static void *make_render(void *ms) { (void)h_render_pipeline(nil, NULL, (id)@(*(double *)ms), NULL); return NULL; }
static void *make_compute(void *ms) { (void)h_compute_pipeline(nil, NULL, (id)@(*(double *)ms), NULL); return NULL; }
static void elsewhere(void *(*make)(void *), double ms) {
    pthread_t t;
    pthread_create(&t, NULL, make, &ms);
    pthread_join(t, NULL);
}
static void period(snap_t a) {  // of 10 s, up to now
    snap_t b = snap();
    b.t = a.t + 10;
    all[0] = 0;
    log_late(&a, &b);
}

// A colour target that is only a size.
@interface Tex : NSObject
@property NSUInteger width, height;
@end
@implementation Tex
@end
@interface Sized : NSObject
@property NSUInteger allocatedSize;
@end
@implementation Sized
@end
// A page of a GPU that the game lost.
@interface Lost : NSObject
@property id device;
@end
@implementation Lost
@end
static bool no_memory;
BOOST_RETAINED static id new_sized(id d, SEL s, NSUInteger n, MTLResourceOptions o) {
    (void)d; (void)s; (void)o;
    Sized *b = no_memory ? nil : [Sized new];
    b.allocatedSize = n;
    return b;
}
__attribute__((noinline)) static void large(int count, NSUInteger mb, NSUInteger step, MTLResourceOptions o) {
#pragma clang loop unroll(disable)
    for (int i = 0; i < count; i++) h_buffer(nil, NULL, (mb + i * step) << 20, o);  // one place
}
__attribute__((noinline)) static void small(int count, NSUInteger length, MTLResourceOptions o) {
#pragma clang loop unroll(disable)
    for (int i = 0; i < count; i++) h_buffer(nil, NULL, length, o);  // another
}
static void sized_pass(NSUInteger w, NSUInteger h, NSUInteger level) {
    Tex *t = [Tex new];
    t.width = w, t.height = h;
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor renderPassDescriptor];
    d.colorAttachments[0].texture = (id)t;
    d.colorAttachments[0].level = level;
    diag_pass(d);
}
// Objects made at one place, on a thread with a name.
typedef struct { __unsafe_unretained NSMutableArray *to; int n; diag_kind_t kind; bool used; } making_t;
__attribute__((noinline)) static void make(making_t m) {
    for (int i = 0; i < m.n; i++) @autoreleasepool {
        id o = [NSObject new];
        diag_made(o, m.kind, __builtin_return_address(0));
        if (m.used) diag_used(o);
        [m.to addObject:o];
    }
}
static void *make_on_thread(void *m) {
    pthread_setname_np("Uploads");
    make(*(making_t *)m);
    return NULL;
}
static double tagged(const char *tag) {  // GB, in the line of the walk
    const char *s = strstr(strstr(all, "by tag: ") ?: "", tag);
    return s ? atof(s + strlen(tag)) : 0;
}
static void app(NSNotificationName n) { [NSNotificationCenter.defaultCenter postNotificationName:n object:nil]; }

int main(void) {
    @autoreleasepool {
        o_present = (IMP)no_present;
        clock_ns = 5000000000ull;
        const snap_t a = start_snap = snap();
        frames(101, 14);
        frames(2, 27);    // under twice the median
        frames(2, 40);
        frames(1, 60);
        frames(1, 5000);  // a gap: the game wasn't presenting
        frames(10, 14);
        const snap_t b = snap();
        log_health("health", a, b, 0, 0, 0, 0);
        CHECK(says(14, 40, 60, 3));
        printf("  ok   frame_times_of_a_period\n");

        frames(1, 1500);
        frames(300, 10);
        frames(1, 24);  // over twice the median, under 25 ms
        frames(1, 26);
        log_health("health", b, snap(), 0, 0, 0, 0);
        CHECK(says(10, 10, 26, 1));
        printf("  ok   a_new_period_starts_over\n");

        session_summary();
        CHECK(!strncmp(all, "boost: session", 14) && says(10, 27, 60, 6));  // its median is 10: the 27 ms count too
        printf("  ok   session_covers_every_period\n");

        watch_active();
        const snap_t c = snap();
        frames(100, 10);
        app(NSApplicationDidResignActiveNotification);
        frames(200, 33);
        app(NSApplicationDidBecomeActiveNotification);
        frames(1, 33);  // began in the background
        frames(100, 10);
        log_health("health", c, snap(), 0, 0, 0, 0);
        CHECK(says(10, 10, 10, 0) && strstr(line, "0 hitches (without 200 frames in the background)"));
        const snap_t d = snap();
        app(NSApplicationDidResignActiveNotification);
        frames(10, 33);
        app(NSApplicationDidBecomeActiveNotification);
        log_health("health", d, snap(), 0, 0, 0, 0);
        CHECK(strstr(line, "no frame times (without 10 frames in the background)"));
        frames(1, 10);
        printf("  ok   background_frames_apart\n");

        // Splits, and the most passes: a health line's since the one before, a session line's of them all.
        const snap_t s0 = snap();
        frames(10, 10);
        diag_splits += 15, diag_most_passes = 90;
        const snap_t s1 = snap();
        log_health("health", s0, s1, 0, 0, 0, 0);
        CHECK(strstr(line, " per frame, splits 15 (1.5 per frame), at most 90 render passes in a command buffer,"));
        frames(100, 10);
        diag_splits++;
        if (diag_most_passes < 20) diag_most_passes = 20;  // as passes.m does
        log_health("health", s1, snap(), 0, 0, 0, 0);
        CHECK(strstr(line, " per frame, splits 1 (0.0 per frame), at most 20 render passes in a command buffer,"));
        log_health("session", s0, snap(), 0, 0, 0, 0);
        CHECK(strstr(line, " per frame, splits 16 (0.1 per frame), at most 90 render passes in a command buffer,"));
        printf("  ok   splits_and_most_passes\n");

        const snap_t e = snap();
        frames(3, 49);
        made_pipelines += 5;  // in a frame that isn't slow
        frames(1, 40);
        all[0] = 0;
        log_health("health", e, snap(), 0, 0, 0, 0);
        CHECK(!strstr(all, "over 50 ms"));
        made_pipelines += 7;
        made_textures += 2;
        frames(1, 80);
        made_textures += 3;
        frames(1, 60);
        frames(1, 55);
        made_pipelines++;
        app(NSApplicationDidResignActiveNotification);
        frames(1, 90);
        app(NSApplicationDidBecomeActiveNotification);
        made_pipelines++;
        frames(1, 90);
        frames(1, 1200);
        log_health("health", e, snap(), 0, 0, 0, 0);
        unsigned long n = 0, fp = 0, p = 0, ft = 0, t = 0;
        const char *l = strstr(all, "boost: 3 frames over 50 ms");
        CHECK(l && sscanf(l, "boost: %lu frames over 50 ms: %lu made pipelines (%lu), %lu made textures (%lu)", &n, &fp, &p, &ft, &t) == 5);
        CHECK(fp == 1 && p == 7 && ft == 2 && t == 5);
        printf("  ok   slow_frames_by_cause\n");

        // The same for frames of 25 to 50 ms, on a line of their own.
        const snap_t m = snap();
        o_buffer = (IMP)new_sized;
        made_pipelines += 3;
        h_buffer(nil, NULL, 1 << 20, 0);
        frames(1, 25);  // not over it
        made_textures += 4;
        for (int i = 0; i < 6; i++) h_buffer(nil, NULL, 64 << 10, 0);
        h_buffer(nil, NULL, 16 << 20, 0), h_buffer(nil, NULL, 1 << 10, 0), h_buffer(nil, NULL, 1 << 20, MTLResourceStorageModePrivate);  // none is small
        frames(1, 30);
        h_buffer(nil, NULL, 1 << 20, 0), h_buffer(nil, NULL, 1 << 20, 0);
        made_pipelines++;
        frames(1, 80);
        frames(2, 49);
        const snap_t m1 = snap();
        all[0] = 0;
        log_waits(&m, &m1);
        CHECK(!strcmp(all, "boost: 3 frames of 25 to 50 ms: 0 made pipelines (0), 1 made textures (4), 0 read from disk (0 pages), 0 decompressed memory (0 pages), "
                           "2 none of these; small buffers made: 6 in these, 2 in those over 50 ms, 9 in all; 0.0 ms in calls that made a pipeline, 0.0 of it on the thread that takes the drawables"));
        all[0] = 0;
        log_health("health", m, m1, 0, 0, 0, 0);
        CHECK(strstr(all, "boost: 1 frames over 50 ms: 1 made pipelines (1), 0 made textures (0),"));
        all[0] = 0;
        log_waits(&m1, &m1);
        CHECK(!all[0]);
        h_buffer(nil, NULL, 1 << 20, 0);
        no_memory = true;
        h_buffer(nil, NULL, 1 << 20, 0);  // not made
        no_memory = false;
        frames(1, 80);  // no frame of 25 to 50 ms, but its buffers count
        const snap_t m2 = snap();
        log_waits(&m1, &m2);
        CHECK(strstr(all, "boost: 0 frames of 25 to 50 ms: 0 made pipelines (0),") == all && strstr(all, "small buffers made: 0 in these, 1 in those over 50 ms, 1 in all"));
        printf("  ok   late_frames_by_cause\n");

        // What late frames waited for.
        o_add_done = (IMP)add_done, o_commit = (IMP)commit, o_next_drawable = (IMP)no_drawable;
        frames(1, 10);
        const snap_t w = snap();
        Sent *c1 = sent_from(0, 20), *c2 = sent_from(10, 70);  // busy for 70 ms: a frame of 40 and most of one of 30
        frames(1, 40);
        frames(1, 30);
        frames(10, 10);
        wait_for_drawable(30);  // a frame of 35
        frames(1, 5);
        wait_for_drawable(10);  // a frame of 45, the CPU's
        frames(1, 35);
        made_textures++;
        Sent *c3 = sent_from(0, 20), *c4 = sent_from(10, 20);  // both at once: 20 ms
        frames(1, 60);
        frames(4, 10);
        finish(c1), finish(c2), finish(c3), finish(c4);
        period(w);
        CHECK(!strncmp(all, "boost: 5 frames over 25 ms in 10 s: 1.9 fps, worst 60.0 ms at ", 62));
        CHECK(strstr(all, " (GPU busy 20.0, in nextDrawable 0.0); waited for: CPU 2, GPU 2, drawable 1, unknown 0; 0 made pipelines, 1 made textures, 0 read from disk, 0 decompressed memory"));
        const snap_t w1 = snap();
        all[0] = 0;
        log_waits(&w, &w1);
        CHECK(strstr(all, "boost: 5 frames over 25 ms waited for: CPU 2, GPU 2, drawable 1, unknown 0"));
        frames(4, 30);
        period(w1);
        const snap_t w2 = snap();
        CHECK(!all[0] && w2.waits[ON_CPU] - w1.waits[ON_CPU] == 4);  // too few for a line, but counted
        printf("  ok   what_late_frames_waited_for\n");

        // Time in the calls that make a pipeline.
        o_render_pipeline = o_compute_pipeline = (IMP)new_pipeline;
        all[0] = 0;
        log_making();
        CHECK(!all[0]);  // none made
        const snap_t p0 = snap();
        make_render(&(double){4});
        frames(1, 6);  // not late: only counted for the longest and those over 5 ms
        make_render(&(double){20}), make_compute(&(double){6});
        elsewhere(make_render, 3);
        frames(1, 6);  // 35 ms
        make_compute(&(double){1});
        elsewhere(make_compute, 60.5);
        frames(1, 2);  // 63.5 ms
        frames(1, 30);
        const snap_t p1 = snap();
        all[0] = 0;
        log_waits(&p0, &p1);
        CHECK(strstr(all, "boost: 2 frames of 25 to 50 ms: 1 made pipelines (3),") == all);
        CHECK(strstr(all, " in all; 29.0 ms in calls that made a pipeline, 26.0 of it on the thread that takes the drawables"));
        all[0] = 0;
        log_slow(&p0, &p1);
        CHECK(strstr(all, "boost: 1 frames over 50 ms: 1 made pipelines (2),") == all);
        CHECK(strstr(all, " none of these; 61.5 ms in calls that made a pipeline, 1.0 of it on the thread that takes the drawables"));
        all[0] = 0;
        log_making();
        CHECK(!strcmp(all, "boost: calls that made a pipeline since the last line: 3 over 5 ms, the longest 60.5 ms"));
        all[0] = 0;
        log_making();
        CHECK(!all[0]);  // it started over
        present_first = true;
        make_render(&(double){40});
        frames(1, 0);
        const snap_t p2 = snap();
        log_waits(&p1, &p2);  // it made the frame late that it ends in, not the one it began in
        CHECK(strstr(all, "boost: 1 frames of 25 to 50 ms: 1 made pipelines (1),") == all && strstr(all, " in all; 41.0 ms in calls that made a pipeline, 41.0 of it"));
        printf("  ok   time_making_pipelines\n");

        // A wait in nextDrawable during a present counts in both frames.
        const snap_t v = snap();
        const double began = now();
        frames(1, 40);
        clock_ns += 10000000;
        mark(in_next, began + 0.01, now());
        frames(1, 20);
        late_t f[LATE];
        const snap_t v1 = snap();
#define NEAR(x, ms) (fabs((x) * 1000 - (ms)) < 0.11)
        CHECK(late_frames(f, &v, &v1) == 2 && NEAR(f[0].wait, 30) && NEAR(f[1].wait, 10));
        // Two threads that wait at the same time: 12 ms of 40, not 24.
        mark(in_next, now(), now() + 0.012), mark(in_next, now(), now() + 0.012);
        frames(1, 40);
        const snap_t v2 = snap();
        CHECK(late_frames(f, &v1, &v2) == 1 && NEAR(f[0].wait, 12) && waited_for(&f[0]) == ON_CPU);
        // The GPU runs and finishes the second one first: busy all the time.
        c1 = sent_from(20, 40), c2 = sent_from(0, 20);
        finish(c1), finish(c2);
        frames(1, 40);
        const snap_t v3 = snap();
        CHECK(late_frames(f, &v2, &v3) == 1 && NEAR(f[0].gpu, 40) && waited_for(&f[0]) == ON_GPU);
        // The GPU stalls, and the game commits nothing after it: not known until it has finished.
        c1 = sent_from(0, 700);
        frames(1, 700);
        const snap_t v4 = snap();
        CHECK(late_frames(f, &v3, &v4) == 1 && waited_for(&f[0]) == UNKNOWN);
        finish(c1);
        CHECK(late_frames(f, &v3, &v4) == 1 && NEAR(f[0].gpu, 700) && waited_for(&f[0]) == ON_GPU);
        CHECK(!touched);
        printf("  ok   times_of_late_frames\n");

        // Data that is overwritten when the report runs. Not by the 10.5 s until then, at 300 fps with 10 command buffers each.
        c1 = sent_from(0, 40);
        finish(c1);
        frames(1, 40);
        const snap_t v5 = snap();
        for (int i = 0; i < 3150; i++) {
            for (int k = 0; k < 10; k++) @autoreleasepool { finish(sent_from(k * 0.3, k * 0.3 + 0.3)); }
            frames(1, 1000 / 300.0);
        }
        CHECK(late_frames(f, &v4, &v5) == 1 && NEAR(f[0].gpu, 40) && waited_for(&f[0]) == ON_GPU);
        mark(gpu_on, now(), now() + 20);  // 30 s after it: what the GPU did then
        CHECK(late_frames(f, &v4, &v5) == 1 && waited_for(&f[0]) == UNKNOWN);
        clock_ns += 30000000000;
        frames(1, 10);
        const snap_t v6 = snap();
        frames(3, 30);
        frames(2, 60);
        const snap_t v7 = snap();
        frames(LATE - 2, 30);  // and the first 3 frames themselves
        all[0] = 0;
        log_late(&v6, &v7);
        CHECK(strstr(all, "boost: 5 frames over 25 ms in ") == all && strstr(all, "worst 60.0 ms") && strstr(all, "waited for: CPU 2, GPU 0, drawable 0, unknown 3;"));
        printf("  ok   lost_data_is_unknown\n");

        // Reports that fall due together run one after the other.
        slow_log = true;
        const int before = logged;
        overlaps = 0;
        for (int i = 0; i < 20; i++) {
            const snap_t p = snap();
            frames(5, 30);
            report_late(p, snap(), 0);
        }
        for (int i = 0; i < 500 && logged < before + 20; i++) usleep(10000);
        CHECK(logged == before + 20 && !overlaps);
        slow_log = false;
        printf("  ok   reports_one_at_a_time\n");

        // An hour of late frames: 60 lines, then one for every 3 periods. Before it, quiet periods gave all lines back.
        for (int i = 0; i < 70; i++) period(snap());
        int late_lines = 0;
        for (int i = 0; i < 360; i++) {
            const snap_t p = snap();
            frames(5, 30);
            period(p);
            late_lines += all[0] != 0;
            if (i == 59) CHECK(late_lines == 60 && !strstr(all, "left out"));
            if (i == 61) CHECK(late_lines == 60);
        }
        CHECK(late_lines == 60 + 100 && strstr(line, " decompressed memory; 2 lines like this left out before"));
        printf("  ok   lines_of_late_frames_are_limited\n");

        // From present to screen: 1 to 200 ms, and 3 never shown.
        Shown *shows = [Shown new];
        frames(1, 10);
        while (n_frames % 64 == 0) frames(1, 10);  // that one asks the drawable its texture
        for (int i = 0; i < 206; i++) {
            diag_sampling = i < 3 ? 0 : shown_sample;
            shows.presentedTime = i < 6 ? 0 : now() + 0.01 + (206 - i) / 1000.0;
            clock_ns += 10000000;
            h_present(shows, @selector(present));
        }
        diag_sampling = 0;
        all[0] = 0;
        log_shown();
        CHECK(!strcmp(all, "boost: from present to screen: median 101.0 / 99% 199.0 ms (200 frames, 3 never shown)"));
        all[0] = 0;
        log_shown();
        CHECK(!all[0]);  // it started over
        // Shown after its sample was logged: in none.
        shows.later = [NSMutableArray array];
        const unsigned old = diag_sampling = shown_sample;
        for (int i = 0; i < 3; i++) clock_ns += 10000000, h_present(shows, @selector(present));
        shows.presentedTime = now() + 0.5;
        ((void (^)(id))shows.later[0])(shows);
        log_shown();
        CHECK(strstr(all, " (1 frames, 0 never shown)"));
        ((void (^)(id))shows.later[1])(shows);
        shows.presentedTime = 0;
        ((void (^)(id))shows.later[2])(shows);
        time_to_screen((id)shows, old);  // a present that began in that sample, held up until the next
        diag_sampling = shown_sample;
        shows.later = nil, shows.presentedTime = now() + 0.02;
        clock_ns += 10000000;
        h_present(shows, @selector(present));
        diag_sampling = 0;
        all[0] = 0;
        log_shown();
        CHECK(!strcmp(all, "boost: from present to screen: median 10.0 / 99% 10.0 ms (1 frames, 0 never shown)"));
        printf("  ok   from_present_to_screen\n");

        // A mapped file whose pages are thrown away and read again: 8 MB, then 160 KB, too little to count.
        const size_t size = 8 << 20;
        FILE *file = tmpfile();
        CHECK(file && !ftruncate(fileno(file), size));
        char *mem = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fileno(file), 0);
        CHECK(mem != MAP_FAILED);
        memset(mem, 1, size);
        frames(1, 10);
        const snap_t g = snap();
        for (int part = 0; part < 2; part++) {
            const size_t some = part ? 160 << 10 : size;
            CHECK(!msync(mem, size, MS_SYNC | MS_INVALIDATE));
            madvise(mem, size, MADV_RANDOM);  // no reading ahead
            for (size_t i = 0; i < some; i += 16384) ((volatile char *)mem)[i];
            frames(1, 80);
        }
        all[0] = 0;
        log_health("health", g, snap(), 0, 0, 0, 0);
        unsigned long pages = 0;
        l = strstr(all, "0 made textures (0), ");
        CHECK(l && sscanf(l, "0 made textures (0), 1 read from disk (%lu pages)", &pages) == 1 && pages >= 500 && pages < 600);
        CHECK(strstr(all, "pages), 1 none of these"));
        munmap(mem, size);
        fclose(file);
        printf("  ok   pages_read_in_a_slow_frame\n");

        // Four threads present, and now and then make a texture: no frame counts one that another did.
        const snap_t th = snap();
        const unsigned long made = made_textures;
        tick = 60000000;
        dispatch_apply(4, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t k) {
            (void)k;
            for (int i = 0; i < 20000; i++) {
                if (i % 50 == 0) diag_count(&made_textures);
                h_present(nil, @selector(present));
            }
        });
        tick = 0;
        const snap_t done_th = snap();
        CHECK(done_th.slow.frames - th.slow.frames == 80000);
        CHECK(done_th.slow.with[MADE_TEXTURES] - th.slow.with[MADE_TEXTURES] <= made_textures - made);  // at least one made in each
        printf("  ok   presents_on_several_threads\n");

        sized_pass(100, 100, 0);  // outside a sample
        diag_sampling = true;
        last_w = 4000, last_h = 2000;
        for (int i = 0; i < 20; i++) sized_pass(64, 64, 0);
        for (int i = 0; i < 30; i++) sized_pass(4000, 2000, 1);
        for (NSUInteger i = 1; i <= 8; i++) sized_pass(10 * i, 10, 0);
        all[0] = 0;
        log_sizes(10, 5, 20);
        CHECK(strstr(line, "per frame: 2000x1000 x3.0, 64x64 x2.0, 80x10 x0.1, 70x10 x0.1, 60x10 x0.1, 50x10 x0.1, 40x10 x0.1, 30x10 x0.1, "
                           "2 smaller sizes x0.2; drawable 4000x2000; merges prevented by a debug group 0.5, by a residency set 2.0"));
        for (NSUInteger i = 1; i <= SIZES + 6; i++) sized_pass(10, i, 0);  // more than there is room for
        log_sizes(1, 0, 0);
        CHECK(strstr(line, ": 10x64 x1.0,") && strstr(line, "56+ smaller sizes x62.0"));
        all[0] = 0;
        log_sizes(1, 0, 0);
        CHECK(!all[0]);  // it started over
        printf("  ok   render_sizes_of_a_sample\n");

        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.opaque = YES;
        log_layer(nil, true);
        log_layer(layer, false);
        CHECK(!all[0]);
        log_layer(layer, true);
        CHECK(!strcmp(line, "boost: Metal layer (fullscreen): opaque yes, framebufferOnly yes, maximumDrawableCount 3, displaySyncEnabled yes, "
                            "pixelFormat 80, presentsWithTransaction no, contentsGravity resize"));
        all[0] = 0;
        log_layer(layer, true);
        CHECK(!all[0]);
        layer.displaySyncEnabled = NO;
        log_layer(layer, false);
        CHECK(strstr(line, "(windowed)") && strstr(line, "displaySyncEnabled no"));
        printf("  ok   layer_in_fullscreen_and_on_change\n");

        // What the game's objects leave behind: 12 command buffers used before the sample and 30 in it, 20 never used, 5 drawables.
        NSMutableArray *kept = [NSMutableArray array], *extra = [NSMutableArray array], *few = [NSMutableArray array];
        making_t mk = {kept, 12, MADE_CB, true};
        pthread_t th1;
        pthread_create(&th1, NULL, make_on_thread, &mk);
        pthread_join(th1, NULL);
        make((making_t){few, 5, MADE_DRAWABLE, true});
        make((making_t){extra, 20, MADE_CB, false});
        make((making_t){nil, 50, MADE_BLIT, true});  // these went away
        stay_begin();
        make((making_t){extra, 30, MADE_CB, true});
        id again = kept[3];
        all[0] = 0;
        log_stay();
        CHECK(strstr(all, "boost: 12 command buffers still there 10 s or more after use, made on thread Uploads ("));
        CHECK(strstr(all, ") at test_frames+0x") && strstr(all, " < "));
        CHECK(!strstr(all, "blit") && !strstr(all, "drawable") && strstr(all, "boost: ") == all && !strstr(all + 1, "boost: "));
        CHECK(alive(MADE_CB) == 62 && alive(MADE_BLIT) == 0 && alive(MADE_DRAWABLE) == 5);
        diag_states = 7;
        log_memory();
        CHECK(strstr(line, "command buffers: 62 alive, 7 with boost's state,"));
        diag_used(again);  // counts once
        stay_begin();
        all[0] = 0;
        log_stay();
        CHECK(strstr(all, "boost: 30 command buffers") == all && strstr(all, "thread main (") && strstr(all, "boost: 12 command buffers"));
        again = nil;
        [kept removeAllObjects], [extra removeAllObjects];
        all[0] = 0;
        log_stay();
        CHECK(!all[0] && alive(MADE_CB) == 0);
        printf("  ok   objects_that_stay\n");

        // Boost's own encoders: counted in a sample only.
        for (int i = 0; i < 24; i++) @autoreleasepool {
            id o = [NSObject new];
            diag_sampling = i < 12 ? 0 : shown_sample;
            diag_own(o);
            [extra addObject:o];
        }
        diag_sampling = 0;
        CHECK(alive(MADE_OWN) == 12);
        stay_begin();
        all[0] = 0;
        log_stay();
        CHECK(strstr(all, "boost: 12 encoders of boost's own still there 10 s or more after use, made on thread main (") == all);
        [extra removeAllObjects];
        CHECK(alive(MADE_OWN) == 0);
        printf("  ok   encoders_of_boosts_own\n");

        // More places than there is room for: the rest together.
        for (uintptr_t i = 1; i <= PLACES + 20; i++) {
            id o = [NSObject new];
            diag_made(o, MADE_CB, (void *)i);
            diag_used(o);
            [extra addObject:o];
        }
        stay_begin();
        all[0] = 0;
        log_stay();
        CHECK(strstr(all, "command buffers still there") && strstr(all, " at other places"));
        CHECK(alive(MADE_CB) == PLACES + 20);
        printf("  ok   objects_made_at_many_places\n");

        // The game's GPU memory: 3 textures of one size and 2 of another, 5 buffers and a heap; then what changes.
        NSMutableArray *res = [NSMutableArray array];
        void (^gpu_add)(int, gpu_kind_t, long long, unsigned, unsigned) = ^(int count, gpu_kind_t kind, long long mb, unsigned w, unsigned f) {
            for (int i = 0; i < count; i++) @autoreleasepool {
                id o = [NSObject new];
                gpu_made(o, kind, mb << 20, w, w, f);
                [res addObject:o];
            }
        };
        gpu_add(3, GPU_TEXTURE, 100, 2048, 70);
        gpu_add(2, GPU_TEXTURE, 40, 1024, 70);
        gpu_add(1, GPU_TEXTURE, 50, 1024, 80);
        gpu_add(5, GPU_BUFFER, 3, 0, 0);
        gpu_add(1, GPU_HEAP, 512, 0, 0);
        NSMutableArray *inside = [NSMutableArray array];
        for (int i = 0; i < 3; i++) @autoreleasepool {
            id o = [NSObject new];
            gpu_used(o, res.lastObject, 100 << 20);
            [inside addObject:o];
        }
        all[0] = 0;
        log_gpu();
        CHECK(strstr(all, "1 heaps 0.50 GB (+0.50, 0.0 min), 0.29 GB of it used by 3 buffers and textures"));
        CHECK(strstr(all, "6 textures 0.42 GB (+0.42, 0.0 min), 5 buffers 0.01 GB (+0.01, 0.0 min), 1 heaps 0.50 GB (+0.50, 0.0 min)"));
        CHECK(strstr(all, "boost: the largest: heaps up to 512 MB x1 512 MB (+512, 0.0 min old, 300 MB used), 2048x2048 format 70 x3 300 MB (+300, 0.0 min old), "
                          "1024x1024 format 70 x2 80 MB (+80, 0.0 min old), 1024x1024 format 80 x1 50 MB (+50, 0.0 min old), buffers up to 4 MB x5 15 MB (+15,"));
        [res removeObjectsInRange:NSMakeRange(1, 2)];  // 2 of 2048x2048
        gpu_add(3, GPU_TEXTURE, 40, 1024, 70);
        [inside removeObjectAtIndex:0];  // the heap stays
        all[0] = 0;
        log_gpu();
        CHECK(strstr(all, "1 heaps 0.50 GB (+0.00, 0.0 min), 0.20 GB of it used by 2 buffers and textures"));
        [inside removeAllObjects];
        CHECK(strstr(all, "7 textures 0.34 GB (-0.08, 0.0 min)"));
        CHECK(strstr(all, "boost: grew the most: 1024x1024 format 70 x5 200 MB (+120, 0.0 min old)boost:") || !strcmp(line, "boost: grew the most: 1024x1024 format 70 x5 200 MB (+120, 0.0 min old)"));
        os_unfair_lock_lock(&gpu_lk);
        group_for(GPU_TEXTURE, 2048, 2048, 70)->born -= 600;  // as if made 10 minutes ago
        os_unfair_lock_unlock(&gpu_lk);
        all[0] = 0;
        log_gpu();
        CHECK(strstr(all, "2048x2048 format 70 x1 100 MB (+0, 10.0 min old)") && !strstr(all, "grew the most"));
        for (unsigned i = 0; i < GROUPS + 50; i++) gpu_add(1, GPU_TEXTURE, 1, 5000 + i, 1);  // more than there is room for
        all[0] = 0;
        log_gpu();
        CHECK(strstr(all, "0.00 GB of it used by 0 buffers and textures"));
        CHECK(strstr(all, "569 textures") && strstr(all, "other textures x60 60 MB"));
        os_unfair_lock_lock(&gpu_lk);
        group_for(GPU_TEXTURE, 2048, 2048, 70)->born += 600;
        os_unfair_lock_unlock(&gpu_lk);
        [res removeAllObjects];
        log_gpu();
        CHECK(strstr(line, ": 0 textures 0.00 GB (-0.89, 0.0 min), 0 buffers 0.00 GB (-0.01, 0.0 min), 0 heaps 0.00 GB (-0.50, 0.0 min)"));
        printf("  ok   gpu_memory_by_size\n");

        // Big shared buffers by who made them, and what a texture over one uses.
        @autoreleasepool {
            id<MTLDevice> d = MTLCreateSystemDefaultDevice();
            count_making(d);
            all[0] = 0;
            log_gpu();
            CHECK(!strstr(all, "shared buffers"));
            NSMutableArray *made = [NSMutableArray array];
            [made addObject:[d newBufferWithLength:16 << 20 options:0]];
            [made addObject:[d newBufferWithLength:15 << 20 options:0]];
            [made addObject:[d newBufferWithLength:16 << 20 options:MTLResourceStorageModePrivate]];
            static const boost_build_t row = {.pool = {.page_made = 0x7000000, .cpu_texture_made = 0x7100000}}, empty;
            for (uintptr_t from = 0x7000000; from <= 0x7100000; from += 0x100000) {
                id o = [NSObject new];
                gpu_made(o, GPU_BUFFER, 20 << 20, 0, 0, 0);
                note_big(o, from);
                [made addObject:o];
            }
            for (int i = 0; i < 2; i++)
                for (NSUInteger k = 2 >> i; k; k--) {  // the second texture over a buffer replaces the first in the figures
                    MTLTextureDescriptor *t = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:k << 18 resourceOptions:0 usage:MTLTextureUsageShaderRead];
                    CHECK([made[i] newTextureWithDescriptor:t offset:0 bytesPerRow:k << 20] != nil);
                }
            for (int i = 0; i < 2; i++) {  // the build isn't known yet, or has no addresses
                diag_build = i ? &empty : NULL;
                all[0] = 0;
                log_gpu();
                CHECK(strstr(all, "boost: shared buffers of 16 MB or more: 3 56 MB, and boost doesn't know who makes them in this game build; "
                                  "1 with a texture over them 16 MB, 1 MB of it in the texture"));
            }
            diag_build = &row;
            all[0] = 0;
            log_gpu();
            CHECK(strstr(all, "boost: shared buffers of 16 MB or more: 1 from the game's pool 20 MB, 1 for textures the CPU reads 20 MB, 1 others 16 MB; "
                              "1 with a texture over them 16 MB, 1 MB of it in the texture"));
            // That buffer a second time: the same one, still counted once, and with no texture over it until the next is made.
            held = (void *)CFBridgingRetain(made[0]);
            const int own = ((BoostSized *)objc_getAssociatedObject(made[0], K_SIZED))->from;
            CHECK([d newBufferWithLength:(16 << 20) - 1 options:0] != made[0] && held);
            id<MTLBuffer> page = [d newBufferWithLength:16 << 20 options:0];
            CHECK(page == made[0] && !held && !viewed.n && !viewed.bytes && !in_view && big[own].n == 1);
            MTLTextureDescriptor *over = [MTLTextureDescriptor textureBufferDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:1 << 18 resourceOptions:0 usage:MTLTextureUsageShaderRead];
            CHECK([page newTextureWithDescriptor:over offset:0 bytesPerRow:1 << 20] != nil);
            CHECK(viewed.n == 1 && viewed.bytes == 16 << 20 && in_view == 1 << 20);
            page = nil;
            // One of another GPU is let go of, and the game gets a new one of its own.
            __weak Lost *lost;
            @autoreleasepool {
                Lost *l = [Lost new];
                l.device = [NSObject new];
                lost = l, held = (void *)CFBridgingRetain(l);
            }
            page = [d newBufferWithLength:16 << 20 options:0];
            CHECK(!held && !lost && page.device == d && page.length == 16 << 20);
            page = nil;
            // More callers than there is room for: the rest count as others.
            for (uintptr_t from = 1; from <= BIG_MAKERS + 2; from++) {
                id o = [NSObject new];
                gpu_made(o, GPU_BUFFER, 20 << 20, 0, 0, 0);
                note_big(o, from == BIG_MAKERS + 2 ? 0x7000000 : from);
                [made addObject:o];
            }
            CHECK(big[BIG_MAKERS].n && !big[BIG_MAKERS].from);
            all[0] = 0;
            log_gpu();
            CHECK(strstr(all, "more: 2 from the game's pool 40 MB, 1 for textures the CPU reads 20 MB, 18 others 356 MB; "));
            [made removeAllObjects];
        }
        all[0] = 0;
        log_gpu();
        CHECK(!strstr(all, "shared buffers") && !viewed.n && !viewed.bytes && !in_view);
        for (int i = 0; i <= BIG_MAKERS; i++) CHECK(!big[i].n && !big[i].bytes);
        @autoreleasepool {  // the places of callers whose buffers are gone are free again
            id o = [NSObject new];
            gpu_made(o, GPU_BUFFER, 20 << 20, 0, 0, 0);
            note_big(o, 0x7100000 + 1);
            CHECK(!big[BIG_MAKERS].n);
        }
        printf("  ok   big_shared_buffers\n");

        // Buffers over 64 MB: once for each size, options and place, at most 8.
        o_buffer = (IMP)new_sized;
        all[0] = 0;
        large(3, 72, 0, 0);
        large(1, 64, 0, 0);
        CHECK(strstr(all, "boost: a buffer of 75497472 bytes, options 0x0, made at test_frames+0x") == all && strstr(all, " < ") && !strstr(all + 1, "boost: "));
        large(1, 72, 0, 32);
        CHECK(strstr(line, "options 0x20, made at"));
        all[0] = 0;
        large(20, 100, 1, 0);
        int lines = 0;
        for (const char *l = all; (l = strstr(l, "boost: ")); l++) lines++;
        CHECK(lines == 6);
        printf("  ok   large_buffers\n");

        // Small buffers by caller: 64 KB up to 16 MB, and under 64 KB. Private ones, large ones and those not made don't count.
        log_makers();
        small(3, 1 << 20, 0), small(5, 32 << 10, 0), small(2, 64 << 10, 0);
        large(4, 2, 0, 0);
        small(9, 1 << 20, MTLResourceStorageModePrivate), small(9, 16 << 20, 0);
        no_memory = true;
        small(9, 1 << 20, 0);
        no_memory = false;
        all[0] = 0;
        log_makers();
        unsigned long at[3] = {0};
        CHECK(sscanf(all, "boost: small buffers made since the last line, by caller: test_frames+0x%lx x5 3.1 MB, test_frames+0x%lx x4 8.0 MB; "
                          "under 64 KB: test_frames+0x%lx x5 0.2 MB", &at[0], &at[1], &at[2]) == 3 && at[0] == at[2] && at[0] != at[1]);
        CHECK(strstr(all, "x4 8.0 MB; under") && strstr(all, "x5 0.2 MB") && !strstr(all, "full"));
        for (uintptr_t i = 1; i <= MAKERS + 3; i++)
            for (uintptr_t k = 0; k < i; k++) note_small(1 << 20, (void *)i);
        all[0] = 0;
        log_makers();  // the 4 with the most, and 33 + 34 + 35 past the table
        CHECK(!strcmp(all, "boost: small buffers made since the last line, by caller: 0x20 x32 32.0 MB, 0x1f x31 31.0 MB, 0x1e x30 30.0 MB, 0x1d x29 29.0 MB, "
                           "table full: x102 102.0 MB from other callers; under 64 KB: none"));
        all[0] = 0;
        log_makers();
        CHECK(!all[0]);  // it started over
        printf("  ok   small_buffers_by_caller\n");

        // The walk over all memory: the first time, in the background, and every 30 minutes.
        bool (^walks)(double) = ^bool(double minutes) {
            clock_ns += (unsigned long long)(minutes * 60e9);
            all[0] = 0;
            log_footprint_if_due();
            return strstr(all, "boost: footprint by use: ") == all;
        };
        atomic_store(&active, true);
        CHECK(walks(0.5));
        for (int i = 0; i < 5; i++) CHECK(!walks(5));
        CHECK(walks(4.98));  // the timer was early
        CHECK(!walks(5));
        atomic_store(&active, false);
        CHECK(walks(5) && walks(5));
        atomic_store(&active, true);
        for (int i = 0; i < 5; i++) CHECK(!walks(5));  // since the one in the background
        CHECK(walks(5));
        printf("  ok   footprint_when_due\n");

        // 256 MB from malloc, in small and large blocks; 512 MB with a tag; 256 MB with none; and 1 GB never written.
        double ms = 0;
        unsigned long regions = 0;
        all[0] = 0;
        log_footprint();
        const double tag0 = tagged("tag 240 "), none0 = tagged("no tag "), heap0 = tagged("malloc ");
        static void *volatile blocks[1];
        for (int i = 0; i < 128; i++) blocks[0] = memset(malloc(1 << 20), 1, 1 << 20);
        for (int i = 0; i < 128 * 256; i++) blocks[0] = memset(malloc(4096), 1, 4096);
        char *own = mmap(NULL, 512 << 20, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, VM_MAKE_TAG(240), 0);
        char *plain = mmap(NULL, 256 << 20, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        char *untouched = mmap(NULL, 1 << 30, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, VM_MAKE_TAG(241), 0);
        CHECK(own != MAP_FAILED && plain != MAP_FAILED && untouched != MAP_FAILED);
        memset(own, 1, 512 << 20), memset(plain, 1, 256 << 20);
        all[0] = 0;
        frames(100, 10);
        log_footprint();
        printf("       %s\n", all);
        CHECK(fabs(tagged("tag 240 ") - tag0 - 0.5) < 0.02 && fabs(tagged("no tag ") - none0 - 0.25) < 0.02 && !strstr(all, "tag 241"));
        CHECK(fabs(tagged("malloc ") - heap0 - 0.25) < 0.04 && strstr(all, "by tag: tag 240"));
        CHECK(sscanf(strstr(all, " (") ?: "", " (%lu regions in %lf ms", &regions, &ms) == 2 && regions > 100);
        double more = 0, per_frame = 0;
        const char *used = strstr(line, " held, ");
        CHECK(strstr(line, "boost: malloc, with the change since the last line: ") == line && used);
        CHECK(sscanf(used ?: "", " held, %*f GB (%lf MB, %lf bytes per frame) of it in use by ", &more, &per_frame) == 2 && fabs(more - 256) < 20);
        CHECK(fabs(per_frame - more * 1048576 / 100) < 600);  // 100 frames, and the MB are rounded
        printf("  ok   footprint_by_use\n");

        // The game's own count, and by how much it grew.
#define COUNT "boost: the game's own count of what it has allocated, with the change since the last line: "
        all[0] = 0;
        log_allocated();
        CHECK(!all[0]);  // another build
        allocated = 3ull << 30;
        log_allocated();
        CHECK(!strcmp(line, COUNT "3.00 GB"));
        frames(100, 10), allocated += 50 << 20;
        log_allocated();
        CHECK(!strcmp(line, COUNT "3.05 GB (+50.0 MB, +524288 bytes per frame)"));
        frames(100, 10), allocated -= 100 << 20;
        log_allocated();
        CHECK(!strcmp(line, COUNT "2.95 GB (-100.0 MB, -1048576 bytes per frame)"));
        printf("  ok   the_games_own_count\n");
    }
    return failures ? 1 : 0;
}
