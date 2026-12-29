// Memory trim: see pool.h. In C++ because the game's list is a std::vector of std::shared_ptr from the same libc++.
#include <dispatch/dispatch.h>
#include <errno.h>
#include <mach-o/dyld.h>
#include <os/lock.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <algorithm>
#include <atomic>
#include <memory>
#include <vector>
extern "C" {
#include "builds.h"
#include "hooks.h"
#include "log.h"
#include "pool.h"
void *objc_autoreleasePoolPush(void);  // of the Objective-C runtime
void objc_autoreleasePoolPop(void *);
}

// ---- The game's buffer pool, as read in this build ---------------------------------------------------------------------

static boost_build_t pool_builds[] = {
    {"69f7f335c0bac97f7e1de98d1feeb8f3708d2ce8d1e4e80691bd2a68d09009ac", ""},
    {NULL, NULL},
};
// From the start of its executable:
#define RENDERER_AT 0x4f18170  // the game's pointer to its renderer
#define PAGE_VTABLE_AT 0x4d60928  // the vtable of a page's reference count, whose last release only releases the MTLBuffer
// Where the four calls of commit in the renderer's present method return to. The next instruction there reads the renderer.
static const uintptr_t present_at[] = {0x35f58f8, 0x35f5cd4, 0x35f5dc8, 0x35f5e04};

struct page_t {  // a free buffer
    std::shared_ptr<void> buffer;
    void *contents;
    size_t length, options;
};
struct range_t { size_t offset, size; };
struct block_t {  // a buffer that is handed out in parts
    std::shared_ptr<void> buffer;
    void *contents;
    size_t length, options;
    std::vector<range_t> ranges;  // the free parts: with the used ones they make up its length
    size_t used;
};
struct renderer_t;
struct pool_t {
    pool_t *self;  // its weak pointer to itself
    void *count;
    renderer_t *renderer;
    std::vector<page_t> free;  // the game takes the first that is large enough, and puts back at the end
    std::vector<block_t> blocks;
    pthread_mutex_t free_lock, blocks_lock;  // std::mutex. The game takes no other lock inside free_lock
};
struct arena_t {
    char before[0x28];
    uintptr_t begin, end;
};
struct renderer_t {
    char before[0x2a0];
    std::shared_ptr<pool_t> *pool;  // set in its constructor, cleared in its destructor only
    void *heaps;
    arena_t *arenas[2];  // for uniforms, for arguments
};
enum { ARENA_ELEMENT = 0x98 };
static_assert(sizeof(page_t) == 0x28 && sizeof(block_t) == 0x48 && sizeof(pool_t) == 0xc8 && sizeof(pthread_mutex_t) == 0x40 &&
              sizeof(arena_t) == 0x38 && sizeof(renderer_t) == 0x2c0, "not the game's layout");

// ---- The trim ----------------------------------------------------------------------------------------------------------

#define WINDOW_NS 10000000000ull  // pages the game didn't need in this time go, whichever they are
#define IDLE_NS 60000000000ull    // a buffer that itself stayed on the list this long goes
#ifndef HOLD_NS                   // the test sets it
#define HOLD_NS 10000000000ll     // and are released this much later: whatever the GPU still did with one is over by then
#endif
#ifndef MATCH_NS
#define MATCH_NS 60000000000ll
#endif
// The game goes through 3 generations of upload pages, and a page made again costs 1.1 ms (M4 Pro, with the first write to all of
// it): 8 stay, 128 MB. At most 8 go in a window.
enum { KEPT = 8, AT_ONCE = 8, KINDS = 4, MOST = 4096 };
static const size_t PAGE = 16 << 20;
// Of the buffers with options 0, the idle ones go down to this much free memory, the largest first. The smallest aren't worth it.
static const size_t RESERVE = 64 << 20, SMALLEST = 64 << 10;

struct kind_t { size_t options, n, size, used, low, empty, empty_size, most_empty; };  // low: less than a quarter used
struct gone_t { std::shared_ptr<void> buffers[AT_ONCE]; };
struct figures_t {
    bool fresh;
    size_t free[3], free_size[3];  // with options 0: of 16 MB or more, smaller ones; those with other options
    size_t gone, gone_size, arenas[2];
    bool blocks;
    kind_t kinds[KINDS];
};
static std::atomic<bool> on;
static char *game;  // the start of its executable
static renderer_t **renderer;
static uintptr_t page_vtable;
static std::atomic<size_t> made[2];  // buffers with options 0 since the last line: of 16 MB or more, smaller ones
static std::atomic<bool> matched, leaving;  // a commit of the present method was seen; the game exits
static os_unfair_lock seen_lk = OS_UNFAIR_LOCK_INIT;
static figures_t seen;  // gone: since the last line

static void stop(const char *what) {
    on = false;
    boost_log("boost: memory trim off until the game restarts: %s isn't as expected", what);
}
static bool good(const void *p) { return (uintptr_t)p >> 32 && !((uintptr_t)p >> 47) && !((uintptr_t)p & 7); }
template <class T> static bool good_list(const std::vector<T> &v, size_t most) {
    uintptr_t p[3];  // begin, end, end of the space
    static_assert(sizeof p == sizeof v, "not the game's layout");
    memcpy(p, (const void *)&v, sizeof p);
    if (!p[0] && !p[1] && !p[2]) return true;
    if (!good((void *)p[0]) || p[2] < p[1] || (p[1] - p[0]) % sizeof(T) || (p[2] - p[0]) % sizeof(T) ||
        (p[1] - p[0]) / sizeof(T) > most) return false;  // an end before the begin is too many as well
    return true;
}
template <class T> static bool good(const std::vector<T> &v) {
    if (!good_list(v, MOST)) return false;
    for (const T &x : v) {
        const void *q[2];  // the buffer, and its reference count
        memcpy(q, (const void *)&x.buffer, sizeof q);
        if (!good(q[0]) || !good(q[1]) || !x.length) return false;
    }
    return true;
}
// Whether p's reference count is the kind the game makes for its pages, and the list is the only owner.
static bool only_here(const page_t &p) {
    const uintptr_t *count;
    memcpy(&count, (const char *)&p.buffer + sizeof(void *), sizeof count);
    return *count == page_vtable && p.buffer.use_count() == 1;
}
static bool is_page(const page_t &p) { return p.options == 0 && p.length == PAGE; }  // one is as good as another

// Since when each free buffer is on the list, in the order of the list. The game takes one out and puts it back at the end, so
// those that stayed come first, in the same order.
// shortcut: the last one, taken and put back between two looks, counts as stayed. It would have to happen at every look.
static struct { const void *buffer; uint64_t since; } stayed[MOST];
static size_t n_stayed;
static void note_stayed(const std::vector<page_t> &v, uint64_t t) {
    size_t was = 0;
    for (size_t i = 0; i < v.size(); i++) {
        const void *const b = v[i].buffer.get();
        while (was < n_stayed && stayed[was].buffer != b) was++;
        const uint64_t since = was < n_stayed ? stayed[was++].since : t;
        stayed[i] = {b, since};
    }
    n_stayed = v.size();
}

static bool blocks_on = true;
static size_t most_empty[KINDS];  // in this window
static bool look_at_blocks(pool_t *p, kind_t kinds[KINDS], bool ranges) {
    if (!blocks_on) return true;
    if (pthread_mutex_trylock(&p->blocks_lock)) return false;
    const bool ok = good(p->blocks);
    if (ok)
        for (const block_t &b : p->blocks) {
            int k = 0;
            while (k < KINDS - 1 && kinds[k].n && kinds[k].options != b.options) k++;
            kinds[k].options = b.options, kinds[k].n++, kinds[k].size += b.length, kinds[k].used += b.used;
            kinds[k].low += b.used < b.length / 4;
            if (!b.used) kinds[k].empty++, kinds[k].empty_size += b.length;
            if (!ranges) continue;
            size_t sum = b.used;
            if (good_list(b.ranges, b.length / 0x100)) for (const range_t &x : b.ranges) sum += x.size;  // parts are multiples of 0x100
            blocks_on &= sum == b.length;
        }
    pthread_mutex_unlock(&p->blocks_lock);
    if (!ok) stop("its list of blocks");
    else if (!blocks_on) boost_log("boost: blocks left out of the log until the game restarts: the parts of one don't add up");
    for (int k = 0; k < KINDS; k++) most_empty[k] = std::max(most_empty[k], kinds[k].empty);
    return ok;
}

static void tick(void) {
    if (!on.load(std::memory_order_acquire)) return;
    renderer_t *r = *renderer;
    if (!r) return;  // not there yet
    if (!good(r)) return stop("the renderer");
    if (!r->pool) return;
    if (!good(r->pool)) return stop("the pool");
    void *at[2];  // the pool, and its reference count
    memcpy(at, (const void *)r->pool, sizeof at);
    if (!good(at[0]) || !good(at[1])) return stop("the pool");
    const std::shared_ptr<pool_t> hold = *r->pool;  // until the end of this look, after the unlock
    pool_t *const p = hold.get();
    if (p->self != p || p->count != at[1] || p->renderer != r) return stop("the pool");
    const int e = pthread_mutex_trylock(&p->free_lock);  // never makes the game's frame wait
    if (e == EBUSY) return;
    if (e) return stop("the lock of the free list");
    if (!good(p->free)) {
        pthread_mutex_unlock(&p->free_lock);
        return stop("the free list");
    }
    const uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    note_stayed(p->free, t);
    // While the game loads, it goes through its free pages in turn, so none of them stays unused. What it doesn't need is the
    // least number that was free at any time in the window.
    static size_t least = SIZE_MAX;
    static uint64_t window_end;
    figures_t now = {};
    size_t pages = 0;
    for (const page_t &x : p->free) pages += is_page(x);
    least = std::min(least, pages);
    if (!window_end) window_end = t + WINDOW_NS;
    if (t < window_end) {
        pthread_mutex_unlock(&p->free_lock);
        kind_t kinds[KINDS] = {};
        look_at_blocks(p, kinds, false);
        return;
    }
    size_t bytes = 0;  // free, with options 0
    for (const page_t &x : p->free) {
        if (!only_here(x)) {
            pthread_mutex_unlock(&p->free_lock);
            return stop("a free buffer");
        }
        if (!x.options) bytes += x.length;
    }
    // Not from new: in the game that may be its own, with a header its delete reads.
    gone_t *gone = (gone_t *)calloc(1, sizeof *gone);  // all zero: empty pointers
    while (gone && now.gone < AT_ONCE) {
        size_t at = p->free.size(), most = 0;
        for (size_t i = 0; i < p->free.size(); i++) {  // the largest idle one
            const page_t &x = p->free[i];
            if (!x.options && x.length >= SMALLEST && x.length > most && t - stayed[i].since >= IDLE_NS && bytes >= RESERVE + x.length) at = i, most = x.length;
        }
        if (!most && least > KEPT) at = std::find_if(p->free.begin(), p->free.end(), is_page) - p->free.begin();  // else the page free the longest
        if (at == p->free.size()) break;
        page_t &x = p->free[at];
        if (is_page(x) && least) least--;
        bytes -= x.length, now.gone_size += x.length;
        gone->buffers[now.gone++] = std::move(x.buffer);
        p->free.erase(p->free.begin() + at);  // moves the rest down, as the game does when it takes one
        std::copy(stayed + at + 1, stayed + n_stayed, stayed + at), n_stayed--;
    }
    for (const page_t &x : p->free) {
        const int k = x.options ? 2 : x.length < PAGE;
        now.free[k]++, now.free_size[k] += x.length;
    }
    pthread_mutex_unlock(&p->free_lock);
    least = SIZE_MAX, window_end = t + WINDOW_NS;
    if (gone)
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, HOLD_NS), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), gone,
                         [](void *v) {
                             if (leaving) return;
                             void *const pool = objc_autoreleasePoolPush();
                             for (std::shared_ptr<void> &b : ((gone_t *)v)->buffers) b.reset();
                             objc_autoreleasePoolPop(pool);
                             free(v);
                         });

    now.fresh = look_at_blocks(p, now.kinds, true), now.blocks = blocks_on;
    for (int i = 0; i < 2; i++) {  // without the arena's lock: a count that is wrong now and then does no harm
        const arena_t *a = r->arenas[i];
        if (good(a) && a->end >= a->begin) now.arenas[i] = (a->end - a->begin) / ARENA_ELEMENT;
    }
    os_unfair_lock_lock(&seen_lk);
    now.gone += seen.gone, now.gone_size += seen.gone_size;
    for (int k = 0; k < KINDS; k++) now.kinds[k].most_empty = std::max(most_empty[k], seen.kinds[k].most_empty), most_empty[k] = 0;
    seen = now;
    os_unfair_lock_unlock(&seen_lk);
}

#define ORIG(o) __atomic_load_n(&(o), __ATOMIC_ACQUIRE)
static IMP o_commit;
static void h_commit(id cb, SEL s) {
    const uintptr_t to = (uintptr_t)__builtin_return_address(0);
    ((void (*)(id, SEL))ORIG(o_commit))(cb, s);
    for (uintptr_t at : present_at)
        if (to - (uintptr_t)game == at) return matched.store(true, std::memory_order_relaxed), tick();
}
void pool_install(Class c) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++)
        if (_dyld_get_image_header(i)->filetype == MH_EXECUTE) { game = (char *)_dyld_get_image_header(i); break; }
    if (!game) return;
    renderer = (renderer_t **)(game + RENDERER_AT), page_vtable = (uintptr_t)game + PAGE_VTABLE_AT;
    boost_swap(c, sel_registerName("commit"), (IMP)h_commit, &o_commit);
}

void pool_made(size_t length, size_t options) {
    if (options == 0 && length >= SMALLEST) made[length < PAGE].fetch_add(1, std::memory_order_relaxed);
}

void pool_log(void) {
    os_unfair_lock_lock(&seen_lk);
    const figures_t f = seen;
    if (f.fresh) seen = {};
    os_unfair_lock_unlock(&seen_lk);
    if (!f.fresh) return;
    const size_t again[2] = {made[0].exchange(0), made[1].exchange(0)};
    char blocks[700] = "";
    for (const kind_t &k : f.kinds) {
        const size_t at = strlen(blocks);
        if (k.n) snprintf(blocks + at, sizeof blocks - at, "%s%zu %s (options 0x%zx) %.0f MB, %.0f MB of it used, %zu less than a quarter used, "
                          "%zu empty %.0f MB, at most %zu empty at once", at ? "; " : "", k.n, k.options == 0x20 ? "private" : k.options ? "other" : "shared",
                          k.options, k.size / 1048576.0, k.used / 1048576.0, k.low, k.empty, k.empty_size / 1048576.0, k.most_empty);
    }
    boost_log("boost: the game's buffer pool: free: %zu of 16 MB or more %.0f MB, %zu smaller %.0f MB, %zu with other options %.0f MB; "
              "since the last line %zu buffers %.0f MB let go, %zu made of 16 MB or more, %zu smaller; blocks: %s; arenas: %zu for uniforms, %zu for arguments",
              f.free[0], f.free_size[0] / 1048576.0, f.free[1], f.free_size[1] / 1048576.0, f.free[2], f.free_size[2] / 1048576.0,
              f.gone, f.gone_size / 1048576.0, again[0], again[1], !f.blocks ? "not read" : blocks[0] ? blocks : "none", f.arenas[0], f.arenas[1]);
}

void pool_start(const char *exe) {
    char build[32];
    if (!boost_build_known_in(pool_builds, exe, build)) {
        boost_log("boost: memory trim off: it isn't made for game build %s", build);
        return;
    }
    if (!renderer) return;
    boost_log("boost: memory trim on");
    on.store(true, std::memory_order_release);
    atexit([] { leaving = true; });  // the release would run while the game takes itself apart
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, MATCH_NS), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), NULL, [](void *) {
        if (!matched && !leaving) boost_log("boost: memory trim: no frame of the game matched in the first minute, so it does nothing");
    });
}
