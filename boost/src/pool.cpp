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
#include <new>
#include <vector>
extern "C" {
#include "builds.h"
#include "hooks.h"
#include "log.h"
#include "pool.h"
void *objc_autoreleasePoolPush(void);  // of the Objective-C runtime
void objc_autoreleasePoolPop(void *);
void *objc_retain(void *);
}

// ---- The game's buffer pool, as read in this build ---------------------------------------------------------------------

static boost_build_t pool_builds[] = {
    {"69f7f335c0bac97f7e1de98d1feeb8f3708d2ce8d1e4e80691bd2a68d09009ac", ""},
    {NULL, NULL},
};
// From the start of its executable:
#define RENDERER_AT 0x4f18170  // the game's pointer to its renderer
#define PAGE_VTABLE_AT 0x4d60928  // the vtable of a page's reference count, whose last release only releases the MTLBuffer
#define PAGE_MADE_AT 0x35fc8d0  // where its one call that makes a buffer for the pool returns to
#define ALLOCATED_AT 0x4f123a0  // the bytes it has asked for with its own allocator and not freed
// Where its seven calls of commit return to: of uploads, of a frame's command lists (two) and in the present method (four). Each
// runs inside a method of the renderer, which reads the renderer afterwards.
static const uintptr_t commit_at[] = {0x3633c0c, 0x35f5074, 0x35f50ec, 0x35f58f8, 0x35f5cd4, 0x35f5dc8, 0x35f5e04};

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

#define WINDOW_NS 10000000000ull  // how often the idle ones are looked for
#define IDLE_NS 60000000000ull    // a buffer that nobody took for this long goes
#ifndef HOLD_NS                   // the test sets it
#define HOLD_NS 10000000000ll     // and is released this much later: whatever the GPU still did with it is over by then
#endif
#ifndef MATCH_NS
#define MATCH_NS 60000000000ll
#endif
// The game goes through 3 generations of upload pages, and a page made again costs 1.1 ms (M4 Pro, with the first write to all of
// it): boost holds up to 8 for it, 128 MB. At most 8 buffers go in one look.
enum { HELD = 8, AT_ONCE = 8, KINDS = 4, MOST = 4096 };
static const size_t PAGE = 16 << 20;
// Of the buffers with options 0, the idle ones up to a page go down to this much free memory. The smallest aren't worth it.
static const size_t RESERVE = 64 << 20, SMALLEST = 64 << 10;
// At most this much waits for its release, unless one buffer alone is larger. What waits is of no use to the game, which makes new
// ones meanwhile. While it loads, that would be every page boost can't hold.
static const size_t WAITING = 256 << 20;

struct kind_t { size_t options, n, size, used, low, empty, empty_size, most_empty; };  // low: less than a quarter used
struct gone_t { std::shared_ptr<void> buffers[AT_ONCE]; size_t n = 0, size = 0; };
struct figures_t {
    bool fresh;
    size_t free[3], free_size[3];  // with options 0: of 16 MB or more, smaller ones; those with other options
    size_t held, gone, gone_size, arenas[2];
    bool blocks;
    kind_t kinds[KINDS];
};
static std::atomic<bool> on, known;  // known: it is the build above
static char *game;  // the start of its executable
static renderer_t **renderer;
static uintptr_t page_vtable;
static std::atomic<size_t> made[2];  // buffers with options 0 since the last line: of 16 MB or more, smaller ones
static std::atomic<size_t> given;    // and the pages boost held that went back to the game
static std::atomic<bool> matched, leaving;  // one of the commits was seen; the game exits
static os_unfair_lock seen_lk = OS_UNFAIR_LOCK_INIT;
static figures_t seen;  // gone: since the last line

// Below, only tries to take a lock: none of this makes the game wait. look_lk comes before the game's locks, and those before held_lk.
static os_unfair_lock look_lk = OS_UNFAIR_LOCK_INIT;  // one look at a time. All that is static here is its, but held
static os_unfair_lock held_lk = OS_UNFAIR_LOCK_INIT;
// The pages boost holds for the game, with held_lk. The one that came last goes first, so those it doesn't need stay at the start.
// Never destroyed: that would release them while the game takes itself apart.
struct held_t { std::shared_ptr<void> page; uint64_t since; };
[[clang::no_destroy]] static held_t held[HELD];
static int n_held;

static std::atomic<size_t> waiting;  // bytes that were let go and aren't released yet
static gone_t *going;                // what this look lets go of
static size_t went, went_size;       // in this window
static bool let_go(std::shared_ptr<void> &buffer, size_t length) {  // false: not now, and it stays where it is
    const size_t w = waiting;
    if (w && w + length > WAITING) return false;
    if (!going) {
        // Not from a plain new: in the game that may be its own, with a header its delete reads.
        void *const at = malloc(sizeof(gone_t));
        if (!at) return false;
        going = new (at) gone_t;
    }
    if (going->n == AT_ONCE) return false;
    going->buffers[going->n++] = std::move(buffer);
    going->size += length, waiting += length;
    went++, went_size += length;
    return true;
}
static void release_later(void) {
    if (!going) return;
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, HOLD_NS), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), going, [](void *v) {
        if (leaving) return;
        gone_t *const gone = (gone_t *)v;
        const size_t size = gone->size;
        void *const pool = objc_autoreleasePoolPush();
        gone->~gone_t();
        objc_autoreleasePoolPop(pool);
        free(gone);
        waiting -= size;
    });
    going = NULL;
}
static void let_go_held(uint64_t t, uint64_t idle) {  // those that came at least idle before t
    if (!os_unfair_lock_trylock(&held_lk)) return;
    int n = 0;
    while (n < n_held && t - held[n].since >= idle && let_go(held[n].page, PAGE)) n++;
    if (n) std::move(held + n, held + n_held, held), n_held -= n;
    os_unfair_lock_unlock(&held_lk);
}

static void stop(const char *what) {
    on = false;
    boost_log("boost: memory trim off until the game restarts: %s isn't as expected", what);
    let_go_held(0, 0);  // all. What can't go now is still there for the game to ask for
    release_later();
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
static bool is_page(const page_t &p) { return p.options == 0 && p.length >= PAGE; }  // larger: made for one large upload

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
static void take_off(std::vector<page_t> &v, size_t at) {  // once its buffer is moved out
    v.erase(v.begin() + at);  // moves the rest down, as the game does when it takes one
    std::copy(stayed + at + 1, stayed + n_stayed, stayed + at), n_stayed--;
}
// An upload page on the list goes to the first that asks for a buffer with options 0, however small, which keeps it as long as its
// mesh is loaded. So none stays there: boost holds those of the usual size, and pool_take gives them to who asks for a whole page. The
// larger ones go.
static void take_pages(std::vector<page_t> &v, uint64_t t) {
    size_t i = std::find_if(v.begin(), v.end(), is_page) - v.begin();
    if (i == v.size() || !os_unfair_lock_trylock(&held_lk)) return;  // the game takes one right now: at the next look
    while (i < v.size()) {
        page_t &x = v[i];
        if (!is_page(x)) { i++; continue; }
        if (x.length == PAGE && n_held < HELD) held[n_held++] = {std::move(x.buffer), t};
        else if (!let_go(x.buffer, x.length)) { i++; continue; }  // at a later look
        take_off(v, i);
    }
    os_unfair_lock_unlock(&held_lk);
}
// bytes: free with options 0. Nothing in the game takes a buffer with other options from the list but a new arena for uniforms, and that
// only if its private copies are on. The blocks are made without a look at the list, and one that came too late ends up there.
static bool may_go(const page_t &x, uint64_t stayed_ns, size_t bytes) {
    return stayed_ns >= IDLE_NS && x.length >= SMALLEST && (x.options || bytes >= RESERVE + x.length);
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

static uint64_t window_end;
static void look(void) {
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
    const int e = pthread_mutex_trylock(&p->free_lock);
    if (e == EBUSY) return;
    if (e) return stop("the lock of the free list");
    if (!good(p->free)) {
        pthread_mutex_unlock(&p->free_lock);
        return stop("the free list");
    }
    const uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    static const pool_t *last;
    if (p != last) {  // a new one, after the game lost its GPU: the pages of the old one are not for it
        last = p, n_stayed = 0, window_end = t + WINDOW_NS;
        let_go_held(0, 0);
    }
    const bool due = t >= window_end;
    for (const page_t &x : p->free)
        if ((due || is_page(x)) && !only_here(x)) {
            pthread_mutex_unlock(&p->free_lock);
            return stop("a free buffer");
        }
    note_stayed(p->free, t);
    take_pages(p->free, t);
    figures_t now = {};
    if (due) {
        let_go_held(t, IDLE_NS);
        size_t bytes = 0;
        for (const page_t &x : p->free) if (!x.options) bytes += x.length;
        for (;;) {  // the largest first
            size_t best = p->free.size(), most = 0;
            for (size_t i = 0; i < p->free.size(); i++) {
                const page_t &x = p->free[i];
                if (x.length > most && may_go(x, t - stayed[i].since, bytes)) best = i, most = x.length;
            }
            if (!most || !let_go(p->free[best].buffer, most)) break;
            if (!p->free[best].options) bytes -= most;
            take_off(p->free, best);
        }
        for (const page_t &x : p->free) {
            const int k = x.options ? 2 : x.length < PAGE;
            now.free[k]++, now.free_size[k] += x.length;
        }
    }
    pthread_mutex_unlock(&p->free_lock);
    release_later();
    if (!due) {
        kind_t kinds[KINDS] = {};
        look_at_blocks(p, kinds, false);
        return;
    }
    window_end = t + WINDOW_NS;
    now.gone = went, now.gone_size = went_size, went = went_size = 0;
    if (os_unfair_lock_trylock(&held_lk)) now.held = n_held, os_unfair_lock_unlock(&held_lk);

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
static void tick(void) {
    if (!on.load(std::memory_order_acquire) || !os_unfair_lock_trylock(&look_lk)) return;
    look();
    os_unfair_lock_unlock(&look_lk);
}

#define ORIG(o) __atomic_load_n(&(o), __ATOMIC_ACQUIRE)
static IMP o_commit;
static void h_commit(id cb, SEL s) {
    const uintptr_t to = (uintptr_t)__builtin_return_address(0);
    ((void (*)(id, SEL))ORIG(o_commit))(cb, s);
    for (uintptr_t at : commit_at)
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

void *pool_take(size_t length, size_t options, const void *caller) {
    if (length != PAGE || options || (uintptr_t)caller - (uintptr_t)game != PAGE_MADE_AT || !os_unfair_lock_trylock(&held_lk)) return NULL;
    std::shared_ptr<void> page;
    if (n_held) page = std::move(held[--n_held].page);
    os_unfair_lock_unlock(&held_lk);
    if (!page) return NULL;
    given.fetch_add(1, std::memory_order_relaxed);
    return objc_retain(page.get());  // for the caller. The reference the game had goes with page
}

bool pool_allocated(unsigned long long *bytes) {
    const char *const at = game + ALLOCATED_AT;
    if (!known.load(std::memory_order_acquire) || !good(at)) return false;
    *bytes = __atomic_load_n((const unsigned long long *)at, __ATOMIC_RELAXED);
    return true;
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
              "boost holds %zu pages %.0f MB; since the last line %zu pages given back to the game, %zu buffers %.0f MB let go, %zu made of 16 MB or more, %zu smaller; blocks: %s; arenas: %zu for uniforms, %zu for arguments",
              f.free[0], f.free_size[0] / 1048576.0, f.free[1], f.free_size[1] / 1048576.0, f.free[2], f.free_size[2] / 1048576.0,
              f.held, f.held * PAGE / 1048576.0, given.exchange(0), f.gone, f.gone_size / 1048576.0, again[0], again[1], !f.blocks ? "not read" : blocks[0] ? blocks : "none", f.arenas[0], f.arenas[1]);
}

void pool_start(const char *exe) {
    char build[32];
    if (!boost_build_known_in(pool_builds, exe, build)) {
        boost_log("boost: memory trim off: it isn't made for game build %s", build);
        return;
    }
    if (!renderer) return;
    known.store(true, std::memory_order_release);
    boost_log("boost: memory trim on");
    on.store(true, std::memory_order_release);
    atexit([] { leaving = true; });  // the release would run while the game takes itself apart
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, MATCH_NS), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), NULL, [](void *) {
        if (!matched && !leaving) boost_log("boost: memory trim: no frame of the game matched in the first minute, so it does nothing");
    });
}
