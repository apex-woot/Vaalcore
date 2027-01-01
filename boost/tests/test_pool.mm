// Memory trim (src/pool.cpp) on a pool of the game's layout, handled as the game's code does. No game; the last test uses the GPU.
#import <Metal/Metal.h>
#include <time.h>
#include <atomic>
static std::atomic<unsigned long long> clock_ns{1000000000};
#define clock_gettime_nsec_np(c) (clock_ns.load())
#define objc_retain buffer_retain
#define HOLD_NS 100000000ll
#define MATCH_NS 50000000ll
#include "../src/pool.cpp"
#undef clock_gettime_nsec_np
#undef objc_retain
#include <stdarg.h>
#include <stdlib.h>
#include <unistd.h>
#include <thread>

static int failures;
static char line[1200];
static std::atomic<int> lines;
static std::shared_ptr<pool_t> *watch;  // owners: how many it had when the last line was logged
static long owners;
#define CHECK(c) do { if (!(c)) { printf("  FAIL %s:%d %s\n       %s\n", __FILE__, __LINE__, #c, line); failures++; } } while (0)
void boost_log(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    lines++;
    if (watch) owners = watch->use_count();
}

static const size_t MB = 1 << 20;
static const boost_build_t *const row = [] {  // the first with the pool's addresses
    const boost_build_t *b = boost_builds;
    while (b->sha256 && !b->pool.renderer) b++;
    return b;
}();
static std::atomic<long> live;  // buffers that exist
struct buffer_t { std::atomic<int> refs{1}; std::atomic<bool> in_use{false}, dead{false}; };
static std::atomic<bool> of_metal;  // the buffers are Metal's
extern "C" void *buffer_retain(void *b) {
    if (of_metal) return (void *)[(id)b retain];
    ((buffer_t *)b)->refs++;
    return b;
}
static page_t wrap(buffer_t *b, size_t length, size_t options) {  // as CreateBuffer, 0x1035fc870: what holds b's reference lets go of it at its end
    return {std::shared_ptr<void>(b, [](buffer_t *x) { if (!--x->refs) x->dead = true, live--; }), NULL, length, options};  // b leaks: read after it is dead
}
static page_t make(size_t length, size_t options) {
    live++;
    return wrap(new buffer_t, length, options);
}
static void *ask(size_t length, size_t options = 0) { return pool_take(length, options, game + row->pool.page_made); }
template <class T> static uintptr_t *words(T &v) { return (uintptr_t *)(void *)&v; }
// The renderer, its pool and arenas.
struct game_t {
    std::shared_ptr<pool_t> pool{(pool_t *)calloc(1, sizeof(pool_t)), [](pool_t *) {}};
    pool_t *at = pool.get();
    renderer_t *r = (renderer_t *)calloc(1, sizeof(renderer_t)), *global = r;
    uintptr_t elements[2 * ARENA_ELEMENT / 8];
    arena_t arena = {{0}, (uintptr_t)elements, (uintptr_t)elements + 2 * ARENA_ELEMENT};
    game_t() {
        pthread_mutex_init(&at->free_lock, NULL), pthread_mutex_init(&at->blocks_lock, NULL);
        at->self = at, at->count = (void *)words(pool)[1], at->renderer = r;
        page_t one = make(1, 0);
        page_vtable = *(uintptr_t *)words(one.buffer)[1];
        r->pool = &pool, r->arenas[0] = &arena;
        build = row, renderer = &global, on = true;
        lines = 0, line[0] = 0, given = 0;
    }
    ~game_t() {
        on = false;
        at->free.clear(), at->blocks.clear();
        while (n_held) held[--n_held].page.reset();
        settle(0), released();
    }
    void released() { for (int i = 0; i < 400 && waiting; i++) usleep(5000); }
    void settle(long want) { for (int i = 0; i < 400 && live != want; i++) usleep(5000); }  // the release comes later, on another thread
    void add(int n, size_t length = 16 * MB, size_t options = 0) { while (n--) at->free.push_back(make(length, options)); }
    page_t take(size_t length, size_t options = 0) {  // 0x1035fbf84: the first that fits, else a new one
        page_t got = {};
        pthread_mutex_lock(&at->free_lock);
        for (auto x = at->free.begin(); x != at->free.end(); ++x)
            if (x->options == options && x->length >= length) { got = std::move(*x); at->free.erase(x); break; }
        pthread_mutex_unlock(&at->free_lock);
        if (got.buffer) return got;
        void *const b = ask(length, options);
        return b ? wrap((buffer_t *)b, length, options) : make(length, options);
    }
    void put_back(page_t p) {  // 0x1035fcd7c: at the end
        pthread_mutex_lock(&at->free_lock);
        at->free.push_back(std::move(p));
        pthread_mutex_unlock(&at->free_lock);
    }
    void window() { for (int i = 0; i < 11; i++) clock_ns += 1000000000, tick(); }
};
static void fresh_window() { clock_ns += 2 * WINDOW_NS; }
static void pass(int seconds) { clock_ns += seconds * 1000000000ull; }

// No upload page stays on the list: boost holds 8 of the usual size, and lets go of the rest and of larger ones.
static void pages_leave_the_list() {
    game_t g;
    g.add(1, 1 * MB), g.add(14), g.add(1, 72 * MB), g.add(2, 16 * MB, 32);  // 15 upload pages and 3 other buffers
    std::weak_ptr<void> eighth = g.at->free[8].buffer, ninth = g.at->free[9].buffer, large = g.at->free[15].buffer;
    tick();
    CHECK(g.at->free.size() == 3 && n_held == 8 && g.at->free[0].length == 1 * MB && g.at->free[2].options == 32);
    usleep(10000);
    CHECK(live == 18 && waiting == 168 * MB);  // not yet: the GPU may still use them
    g.settle(11), g.released();
    CHECK(live == 11 && !waiting && !eighth.expired() && ninth.expired() && large.expired());
    pool_made(16 * MB, 0), pool_made(40 * MB, 0), pool_made(1 * MB, 0), pool_made(1024, 0), pool_made(16 * MB, 32);
    g.window();
    CHECK(g.at->free.size() == 3 && n_held == 8 && on);
    pool_log();
    CHECK(strstr(line, "free: 0 of 16 MB or more 0 MB, 1 smaller 1 MB, 2 with other options 32 MB; boost holds 8 pages 128 MB; since the last line 0 pages given back to the game, "
                       "7 buffers 168 MB let go, 2 made of 16 MB or more, 1 smaller; blocks: none; arenas: 2 for uniforms, 0 for arguments"));
    lines = 0;
    pool_log();
    CHECK(!lines);  // not looked at since
    page_t p = wrap((buffer_t *)ask(16 * MB), 16 * MB, 0);
    g.window(), pool_log();
    CHECK(strstr(line, "boost holds 7 pages 112 MB; since the last line 1 pages given back to the game, 0 buffers 0 MB let go, 0 made of 16 MB or more, 0 smaller"));
    printf("  ok   pages_leave_the_list\n");
}
// A held page goes only to the call that makes a buffer for the pool, for a whole page with options 0, and has one owner then.
static void only_a_whole_page_is_given() {
    game_t g;
    g.add(3);
    buffer_t *const last = (buffer_t *)g.at->free[2].buffer.get();
    tick();
    CHECK(n_held == 3 && g.at->free.empty());
    CHECK(!ask(16 * MB - 1) && !ask(16 * MB + 1) && !ask(200 << 10) && !ask(32 * MB) && !ask(0));
    CHECK(!ask(16 * MB, 32) && !ask(16 * MB, 1));
    CHECK(!pool_take(16 * MB, 0, game + row->pool.cpu_texture_made) && !pool_take(16 * MB, 0, NULL));  // the textures the CPU reads may count on zeros
    CHECK(n_held == 3 && live == 3);
    page_t small = g.take(200 << 10);
    CHECK(small.length == 200 << 10 && n_held == 3 && live == 4);  // a mesh gets its own small buffer, and no page
    g.add(1, 65 * MB), tick();
    small = g.take(200 << 10);
    CHECK(small.length == 200 << 10 && g.at->free.empty() && n_held == 3);  // nor a larger one
    g.settle(4), g.released();
    page_t p = g.take(16 * MB);
    CHECK(p.buffer.get() == last && last->refs == 1 && p.buffer.use_count() == 1 && n_held == 2 && live == 4);
    g.put_back(std::move(p));
    tick();
    CHECK(n_held == 3 && g.at->free.empty() && !last->dead);
    page_t all[3];
    for (page_t &x : all) x = g.take(16 * MB);
    CHECK(!n_held && live == 4 && all[0].buffer != all[1].buffer && all[1].buffer != all[2].buffer && all[0].buffer != all[2].buffer);
    CHECK(!ask(16 * MB));
    printf("  ok   only_a_whole_page_is_given\n");
}
static void waiting_bytes_have_a_limit() {
    game_t g;
    g.add(40);
    for (int i = 0; i < 10; i++) {
        const size_t before = g.at->free.size();
        tick();
        CHECK(before - g.at->free.size() <= (i ? AT_ONCE : AT_ONCE + HELD) && waiting <= WAITING);
    }
    CHECK(g.at->free.size() == 16 && n_held == 8 && waiting == 256 * MB && live == 40);  // these wait on the list, where the game still finds them
    page_t p = g.take(16 * MB);
    CHECK(live == 40 && n_held == 8);
    g.put_back(std::move(p));
    g.settle(24), g.released();
    tick(), tick(), tick();
    CHECK(g.at->free.empty() && waiting == 256 * MB);
    g.settle(8), g.released();
    CHECK(live == 8);
    g.add(1, 300 * MB);  // more than the limit, so it goes alone
    tick();
    CHECK(g.at->free.empty() && n_held == 8 && waiting == 300 * MB);
    g.add(1), g.add(1, 300 * MB), g.add(1, 8 * MB);
    tick(), tick();
    CHECK(g.at->free.size() == 3);
    g.released(), tick();
    CHECK(g.at->free.size() == 2 && waiting == 16 * MB);  // the large one waits for its turn, and holds up no other
    g.released(), tick();
    CHECK(g.at->free.size() == 1 && g.at->free[0].length == 8 * MB && waiting == 300 * MB);
    printf("  ok   waiting_bytes_have_a_limit\n");
}
static void used_pages_stay() {
    game_t g;
    g.add(6);
    for (int i = 0; i < 100; i++) {  // now and then the game needs all 6
        page_t p[6];
        if (i % 5 == 0) for (page_t &x : p) x = g.take(16 * MB);
        tick();
        if (i % 5 == 0) for (page_t &x : p) g.put_back(std::move(x));
        pass(1), tick();
    }
    CHECK(n_held == 6 && live == 6 && given == 114);
    printf("  ok   used_pages_stay\n");
}
// The one that came last goes first, so the others stay unused when the game needs one at a time.
static void unused_held_pages_go() {
    game_t g;
    g.add(4);
    auto play = [&](int seconds) {
        for (int i = 0; i < seconds; i++) {
            page_t p = g.take(16 * MB);
            pass(1), tick();
            g.put_back(std::move(p)), tick();
        }
    };
    tick(), play(59);
    CHECK(n_held == 4);
    play(12);
    CHECK(n_held == 1 && waiting == 48 * MB);
    g.settle(1);
    play(120);
    CHECK(n_held == 1 && live == 1);
    for (int i = 0; i < 7; i++) g.window();
    g.settle(0);
    CHECK(!n_held && !live && on);
    printf("  ok   unused_held_pages_go\n");
}
// None of these waits: a wait would stop this test for good.
static void never_waits_for_a_lock() {
    game_t g;
    g.add(3);
    pthread_mutex_lock(&g.at->free_lock);
    tick();
    pthread_mutex_unlock(&g.at->free_lock);
    CHECK(g.at->free.size() == 3 && !n_held);
    os_unfair_lock_lock(&look_lk);  // another thread looks
    tick();
    os_unfair_lock_unlock(&look_lk);
    CHECK(g.at->free.size() == 3 && !n_held);
    os_unfair_lock_lock(&held_lk);  // another thread takes one
    tick(), fresh_window(), tick();
    os_unfair_lock_unlock(&held_lk);
    CHECK(g.at->free.size() == 3 && !n_held);
    tick();
    CHECK(g.at->free.empty() && n_held == 3);
    os_unfair_lock_lock(&held_lk);
    CHECK(!ask(16 * MB));
    os_unfair_lock_unlock(&held_lk);
    pthread_mutex_lock(&g.at->free_lock);  // the page is given whatever the list does
    page_t p = wrap((buffer_t *)ask(16 * MB), 16 * MB, 0);
    pthread_mutex_unlock(&g.at->free_lock);
    CHECK(p.buffer && n_held == 2 && on && !lines);
    printf("  ok   never_waits_for_a_lock\n");
}
// The game makes a new pool after it lost its GPU.
static void new_pool_gets_no_old_pages() {
    game_t g;
    g.add(3);
    tick();
    CHECK(n_held == 3);
    game_t h;
    tick();
    CHECK(!n_held && waiting == 48 * MB);
    g.settle(0);
    CHECK(!live);
    printf("  ok   new_pool_gets_no_old_pages\n");
}
// By how long each itself stayed: the largest first, never one in use or a tiny one.
static void idle_buffers_go() {
    game_t g;
    g.window(), pass(3);
    g.add(5, 2 * MB), g.add(3, 12 * MB), g.add(1, 15 * MB), g.add(45, 2 * MB), g.add(5, 32 << 10), g.add(1, 48 * MB, 32);
    std::weak_ptr<void> used = g.at->free[8].buffer;
    auto play = [&](int seconds) {  // the game uses the one of 15 MB all the time
        for (int i = 0; i < seconds; i++) {
            page_t p = g.take(15 * MB);
            tick();
            g.put_back(std::move(p));
            clock_ns += 1000000000, tick();
        }
    };
    play(59);
    CHECK(g.at->free.size() == 60);
    play(11);
    CHECK(g.at->free.size() == 52);
    for (const page_t &x : g.at->free) CHECK(x.length != 12 * MB && !x.options);
    play(60);
    CHECK(g.at->free.size() == 31 && !used.expired());  // that one, the tiny ones, and 25 of 2 MB as the reserve
    g.settle(31);
    CHECK(on && live == 31);
    printf("  ok   idle_buffers_go\n");
}
// 64 MB stay of those up to a page with options 0. Others don't count, and go though that is all there is.
static void reserve_stays() {
    game_t g;
    g.add(50, 2 * MB), g.add(1, 79 * MB), g.add(4, 32 * MB, 32), g.add(1, 1 * MB, 32), g.add(1, 32 << 10, 32);
    for (int i = 0; i < 20; i++) g.window(), g.released();
    CHECK(g.at->free.size() == 33 && g.at->free[32].length == 32 << 10);
    for (const page_t &x : g.at->free) CHECK(x.length <= 2 * MB && (!x.options || x.length < SMALLEST));
    printf("  ok   reserve_stays\n");
}
// Taken and put back between two looks: seen by the order of the list.
static void quick_use_counts() {
    game_t g;
    g.add(6, 15 * MB);
    for (int i = 0; i < 120; i++) g.put_back(g.take(15 * MB)), clock_ns += 1000000000, tick();
    CHECK(g.at->free.size() == 6);
    printf("  ok   quick_use_counts\n");
}
static void nothing_released_at_exit(const char *self) {
    game_t g;
    g.add(20);
    leaving = true;
    g.window(), g.window(), g.window();
    usleep(HOLD_NS / 500);
    CHECK(g.at->free.empty() && n_held == 8 && live == 20);
    leaving = false;
    live = n_held, waiting = 0;  // the others stay for good
    char run[1100];
    snprintf(run, sizeof run, "'%s' exit", self);
    CHECK(system(run) == 0);
    printf("  ok   nothing_released_at_exit\n");
}
static void other_owner_keeps_its_page() {
    game_t g;
    g.add(2);
    tick();
    CHECK(n_held == 2);
    g.add(20);
    std::shared_ptr<void> mine = g.at->free[15].buffer;  // a free page has no other owner: this isn't the list boost knows
    tick();
    CHECK(!on && lines == 1 && strstr(line, "a free buffer isn't as expected") && g.at->free.size() == 20);
    CHECK(!n_held && waiting == 32 * MB);  // it holds none any more either
    g.released(), g.window();
    CHECK(mine.use_count() == 2 && live == 20 && g.at->free.size() == 20);
    {
        game_t h;
        h.add(3, 2 * MB);
        std::shared_ptr<void> other = h.at->free[1].buffer;  // one that is no page: seen when the idle ones are looked for
        h.window();
        CHECK(!on && lines == 1 && strstr(line, "a free buffer isn't as expected") && h.at->free.size() == 3);
    }
    printf("  ok   other_owner_keeps_its_page\n");
}
// Boost is an owner of the pool while it looks at it, and not afterwards.
static void pool_held_while_looked_at() {
    game_t g;
    g.add(20);
    watch = &g.pool;
    memset(&g.at->free_lock, 0x55, sizeof g.at->free_lock);
    tick();
    watch = NULL;
    CHECK(lines == 1 && owners == 2 && g.pool.use_count() == 1);
    pthread_mutex_init(&g.at->free_lock, NULL);
    printf("  ok   pool_held_while_looked_at\n");
}
static void blocks_in_the_log() {
    game_t g;
    for (size_t i = 0; i < 5; i++) {
        page_t p = make(32 * MB, i < 3 ? 32 : 0);
        g.at->blocks.push_back({p.buffer, NULL, p.length, p.options, {}, 0});
    }
    auto use = [&](int i, size_t a, size_t b) {  // two used parts, and free ones between and after them
        block_t &x = g.at->blocks[i];
        x.used = a + b, x.ranges = {{a, 1 * MB}, {a + 1 * MB + b, 31 * MB - a - b}};
    };
    for (int i = 0; i < 5; i++) use(i, 0, 0);
    use(1, 6 * MB, 1 * MB), use(3, 6 * MB, 2 * MB);  // just under a quarter, and a quarter
    g.window(), pool_log();
    use(1, 0, 0), tick(), use(1, 6 * MB, 1 * MB);  // for one frame all 3 are empty
    g.window(), g.window(), pool_log();
    CHECK(strstr(line, "blocks: 3 private (options 0x20) 96 MB, 7 MB of it used, 3 less than a quarter used, 2 empty 64 MB, at most 3 empty at once; "
                       "2 shared (options 0x0) 64 MB, 8 MB of it used, 1 less than a quarter used, 1 empty 32 MB, at most 1 empty at once; arenas"));
    g.window(), g.window(), pool_log();
    CHECK(strstr(line, "2 empty 64 MB, at most 2 empty at once; 2 shared"));
    CHECK(g.at->blocks.size() == 5 && live == 5 && blocks_on);

    // Parts that don't add up: the blocks go from the log, the trim stays on.
    g.add(12);
    g.at->blocks[4].ranges[1].size -= 0x100;
    lines = 0;
    g.window(), g.window();
    CHECK(lines == 1 && !blocks_on && on && strstr(line, "blocks left out of the log"));
    pool_log();
    CHECK(strstr(line, "blocks: not read; arenas") && g.at->free.empty() && n_held == 8);
    blocks_on = true;
    *(uintptr_t *)(void *)&g.at->blocks[4].ranges -= 8;  // no whole entries: not read, and doesn't add up
    g.window(), g.window();
    CHECK(!blocks_on && on);
    *(uintptr_t *)(void *)&g.at->blocks[4].ranges += 8;
    blocks_on = true;
    printf("  ok   blocks_in_the_log\n");
}
// Each breaks one thing: the trim logs it once, touches nothing and stays off when all is well again.
template <class F> static void broken(const char *name, F spoil) {
    game_t g;
    g.add(20);
    char list[sizeof g.at->free], pool[sizeof(pool_t)], rend[sizeof(renderer_t)];
    memcpy(list, (void *)&g.at->free, sizeof list), memcpy(pool, (void *)g.at, sizeof pool), memcpy(rend, (void *)g.r, sizeof rend);
    renderer_t *const global = g.global;
    uintptr_t at[2] = {words(g.pool)[0], words(g.pool)[1]}, vtable = page_vtable;
    void *entry[5];
    memcpy(entry, (void *)&g.at->free[3], sizeof entry);
    spoil(g);
    tick(), fresh_window(), tick(), tick();
    const bool off = !on;
    g.global = global, page_vtable = vtable;
    memcpy((void *)&g.pool, at, sizeof at);
    memcpy((void *)g.at, pool, sizeof pool), memcpy((void *)g.r, rend, sizeof rend);
    memcpy((void *)&g.at->free[3], entry, sizeof entry);
    fresh_window(), tick(), fresh_window(), tick();
    if (!off || lines != 1 || !strstr(line, "memory trim off until the game restarts") || g.at->free.size() != 20 || live != 20) {
        printf("  FAIL stops_when_something_is_off: %s (off %d, %d lines, %s)\n", name, off, lines.load(), line);
        failures++;
    }
}
static void stops_when_something_is_off() {
    broken("renderer pointer", [](game_t &g) { g.global = (renderer_t *)0x1234; });
    broken("pool pointer", [](game_t &g) { words(g.pool)[0] = 0x1230; });
    broken("pool's reference count pointer", [](game_t &g) { words(g.pool)[1] = 0x1230; });
    broken("pool's pointer to its reference count", [](game_t &g) { g.at->count = g.r; });
    broken("kind of a page's reference count", [](game_t &) { page_vtable += 8; });
    broken("pool's pointer to itself", [](game_t &g) { g.at->self = NULL; });
    broken("pool's renderer", [](game_t &g) { g.at->renderer = NULL; });
    broken("lock", [](game_t &g) { memset(&g.at->free_lock, 0x55, sizeof g.at->free_lock); });
    broken("end before begin", [](game_t &g) { words(g.at->free)[1] = words(g.at->free)[0] - sizeof(page_t); });
    broken("end past the space", [](game_t &g) { words(g.at->free)[2] = words(g.at->free)[1] - sizeof(page_t); });
    broken("no whole entries", [](game_t &g) { words(g.at->free)[1] -= 8; });
    broken("space for no whole entries", [](game_t &g) { words(g.at->free)[2] += 8; });
    broken("too many entries", [](game_t &g) { words(g.at->free)[1] = words(g.at->free)[2] = words(g.at->free)[0] + 5000 * sizeof(page_t); });
    broken("begin", [](game_t &g) { words(g.at->free)[0] = 0x1000, words(g.at->free)[1] = words(g.at->free)[2] = 0x1000 + sizeof(page_t); });
    broken("buffer pointer", [](game_t &g) { *(uintptr_t *)(void *)&g.at->free[3] = 0x77; });
    broken("reference count pointer", [](game_t &g) { ((uintptr_t *)(void *)&g.at->free[3])[1] = 0; });
    broken("length", [](game_t &g) { g.at->free[3].length = 0; });
    printf("  ok   stops_when_something_is_off\n");
}
static void waits_for_the_pool() {
    game_t g;
    g.add(20);
    std::shared_ptr<pool_t> *const pool = g.r->pool;
    g.r->pool = NULL;  // the renderer lets go of its pool
    g.window(), g.window();
    g.global = NULL;
    g.window(), g.window();
    CHECK(on && !lines && g.at->free.size() == 20);
    g.global = g.r, g.r->pool = pool;
    g.window(), g.window();
    CHECK(g.at->free.size() < 20);
    printf("  ok   waits_for_the_pool\n");
}
static void other_build_stays_off() {
    game_t g;
    build = NULL, on = false;
    g.add(20);
    static const boost_build_t other = {"ba7816bf8f01", "42", true, {}, {}};  // a row without the pool's addresses
    pool_start(&other, "42");
    CHECK(!on && lines == 1 && !strcmp(line, "boost: memory trim off: it isn't made for game build 42"));
    lines = 0;
    pool_start(NULL, "ba7816bf8f01");  // no row
    CHECK(!on && lines == 1 && !strcmp(line, "boost: memory trim off: it isn't made for game build ba7816bf8f01"));
    g.window(), g.window();
    CHECK(g.at->free.size() == 20 && lines == 1 && !n_held && !ask(16 * MB));
    static unsigned long long counted = 123456789;  // the game's own count
    char *const real = game;
    game = (char *)&counted - row->pool.allocated;
    unsigned long long bytes = 7;
    CHECK(!pool_allocated(&bytes) && bytes == 7);
    lines = 0;
    pool_start(row, "");
    CHECK((char *)renderer == game + row->pool.renderer && page_vtable == (uintptr_t)game + row->pool.page_vtable);
    CHECK(on && lines == 1 && !strcmp(line, "boost: memory trim on"));
    CHECK(pool_allocated(&bytes) && bytes == 123456789);
    game = real;
    for (int i = 0; i < 400 && lines < 2; i++) usleep(5000);
    CHECK(lines == 2 && strstr(line, "no frame of the game matched in the first minute"));
    lines = 0, matched = true;
    game = (char *)&counted - row->pool.allocated;
    pool_start(row, "");
    game = real;
    usleep(MATCH_NS / 500);
    CHECK(lines == 1);
    printf("  ok   other_build_stays_off\n");
}
// Calls h_commit as the game does, and names the place it returns to.
extern "C" void commit_from(id cb, SEL s, IMP hook);
extern "C" char commit_returns[];
asm(".globl _commit_from\n.globl _commit_returns\n.p2align 2\n_commit_from: stp x29, x30, [sp, #-16]!\n mov x29, sp\n blr x2\n"
    "_commit_returns: ldp x29, x30, [sp], #16\n ret\n");
static int commits;
static void real_commit(id cb, SEL s) { (void)cb, (void)s; commits++; }
static void runs_in_the_games_commits_only() {
    char *const real = game;
    o_commit = (IMP)real_commit;
    commits = 0;
    uintptr_t at[BOOST_COMMITS + 3] = {};  // the last three are other places
    std::copy(row->pool.commits, row->pool.commits + BOOST_COMMITS, at);
    at[BOOST_COMMITS] = at[3] - 4, at[BOOST_COMMITS + 1] = 0x36298f8;
    for (int i = 0; i < 10; i++) {
        game_t g;
        game = commit_returns - at[i];
        g.at->self = NULL;  // a look at the pool turns the trim off
        matched = false;
        commit_from(nil, NULL, (IMP)h_commit);
        CHECK(on == (i > 6) && matched == (i < 7) && commits == i + 1);
    }
    {
        game_t g;
        on = false, g.at->self = NULL;
        game = commit_returns - at[0];
        commit_from(nil, NULL, (IMP)h_commit);
        CHECK(!lines && commits == 11);
        on = true, build = NULL, matched = false;  // the game's build isn't known yet, or has no addresses
        commit_from(nil, NULL, (IMP)h_commit);
        CHECK(!lines && !matched && commits == 12);
    }
    game = real;
    printf("  ok   runs_in_the_games_commits_only\n");
}
// Metal's own buffers: work that doesn't retain them still finds all of them, and the memory is free afterwards.
static void real_buffers() {
    @autoreleasepool {
        enum { N = 16, TIMES = 10 };
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> q = [d newCommandQueue];
        id<MTLBuffer> to = [d newBufferWithLength:N * 16 * MB options:MTLResourceStorageModePrivate];
        id<MTLBuffer> back = [d newBufferWithLength:N options:0];
        id<MTLCommandBuffer> cb = [q commandBufferWithUnretainedReferences], check = [q commandBuffer];
        id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
        game_t g;
        static std::atomic<int> gone;
        gone = 0;
        const size_t before = d.currentAllocatedSize;
        for (int i = 0; i < N; i++) {
            id<MTLBuffer> b = [d newBufferWithLength:16 * MB options:0];
            memset(b.contents, i + 1, 16 * MB);
            g.at->free.push_back({std::shared_ptr<void>((void *)b, [](void *p) { gone++; [(id)p release]; }), b.contents, 16 * MB, 0});
        }
        page_vtable = *(uintptr_t *)words(g.at->free[0].buffer)[1];
        for (int k = 0; k < TIMES; k++)
            for (int i = 0; i < N; i++)
                [e copyFromBuffer:(id<MTLBuffer>)g.at->free[i].buffer.get() sourceOffset:0 toBuffer:to destinationOffset:i * 16 * MB size:16 * MB];
        [e endEncoding];
        const size_t full = d.currentAllocatedSize;
        void *const eighth = g.at->free[7].buffer.get();
        [cb commit];
        tick();  // 8 go and boost holds 8 while the GPU reads them
        const bool busy = cb.status < MTLCommandBufferStatusCompleted;
        CHECK(busy && g.at->free.empty() && n_held == 8);
        [cb waitUntilCompleted];
        CHECK(gone == 0 && cb.status == MTLCommandBufferStatusCompleted && !cb.error);
        for (int i = 0; i < 400 && gone < 8; i++) usleep(5000);
        usleep(20000);
        const size_t after = d.currentAllocatedSize;
        CHECK(gone == 8 && full - before >= N * 16 * MB && full - after >= 8 * 16 * MB);
        e = [check blitCommandEncoder];
        for (int i = 0; i < N; i++) [e copyFromBuffer:to sourceOffset:(i + 1) * 16 * MB - 1 toBuffer:back destinationOffset:i size:1];
        [e endEncoding];
        [check commit], [check waitUntilCompleted];
        for (int i = 0; i < N; i++) CHECK(((char *)back.contents)[i] == i + 1);
        // One goes back to the game: the same buffer, with its one reference the caller's.
        of_metal = true;
        id<MTLBuffer> again = (id<MTLBuffer>)ask(16 * MB);
        of_metal = false;
        CHECK((void *)again == eighth && again.length == 16 * MB && again.device == d && ((char *)again.contents)[16 * MB - 1] == 8);
        const size_t holding = d.currentAllocatedSize;
        [again release];
        CHECK(holding - d.currentAllocatedSize >= 16 * MB && n_held == 7);
        [to release], [back release], [q release];
        printf("  ok   real_buffers (GPU %.0f ms; %.0f MB, then %.0f MB)\n", (cb.GPUEndTime - cb.GPUStartTime) * 1e3, (full - before) / 1048576.0, (after - before) / 1048576.0);
    }
}
// Two threads take pages, use them and put them back, while the trim runs all the time.
static void game_threads_at_the_same_time() {
    game_t g;
    g.add(40);
    std::atomic<bool> done{false};
    std::atomic<long> wrong{0}, taken{0};
    auto work = [&](unsigned seed) {
        while (!done) {
            page_t p[24];
            const int n = 1 + rand_r(&seed) % 24;
            tick();  // another look at the same time as the one below
            for (int i = 0; i < n; i++) {
                p[i] = g.take(i % 4 ? 16 * MB : 200 << 10);
                buffer_t *b = (buffer_t *)p[i].buffer.get();
                if (b->in_use.exchange(true) || b->dead || b->refs != 1) wrong++;  // handed out twice, or released
            }
            taken += n;
            for (int i = 0; i < n; i++) {
                buffer_t *b = (buffer_t *)p[i].buffer.get();
                if (b->dead || p[i].buffer.use_count() != 1) wrong++;
                b->in_use = false;
                g.put_back(std::move(p[i]));
            }
        }
    };
    std::thread a(work, 1), b(work, 2);
    for (int i = 0; i < 300000; i++) {
        clock_ns += WINDOW_NS / 3, tick();
        if (i % 1000 == 0) usleep(100);
        if (waiting > WAITING) wrong++;
    }
    done = true;
    a.join(), b.join();
    tick(), fresh_window(), tick();
    pool_log();
    unsigned long again = 0, gone = 0;
    CHECK(sscanf(strstr(line, "last line ") ?: "", "last line %lu pages given back to the game, %lu buffers", &again, &gone) == 2 && gone > 0 && again > 0);
    g.settle((long)g.at->free.size() + n_held);
    CHECK(!wrong && on && taken > 1000 && live == (long)g.at->free.size() + n_held);
    for (const page_t &x : g.at->free) CHECK(x.buffer.use_count() == 1 && !((buffer_t *)x.buffer.get())->dead);
    printf("  ok   game_threads_at_the_same_time (%ld taken, %lu given back, %lu let go)\n", taken.load(), again, gone);
}
#ifdef BENCH
static void bench() {
    game_t g;
    g.add(300, 1 * MB), g.add(600, 2 * MB);
    for (int i = 0; i < 63; i++) {  // as many blocks as the game had, each with 100 free parts
        page_t p = make(32 * MB, 32);
        g.at->blocks.push_back({p.buffer, NULL, p.length, p.options, std::vector<range_t>(100, {0, 1024}), 32 * MB - 100 * 1024});
    }
    const unsigned long long t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 1000000; i++) tick();
    const unsigned long long t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    unsigned long long worst = 0, sum = 0;
    for (int i = 0; i < 1000; i++) {
        g.add(8);
        fresh_window();
        const unsigned long long a = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        tick();
        const unsigned long long d = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - a;
        sum += d, worst = std::max(worst, d);
    }
    printf("  900 free buffers, 63 blocks: %.0f ns a tick; at a window's end %.1f us, worst %.1f us\n", (t1 - t0) / 1e6, sum / 1e6, worst / 1e3);
}
#endif

int main(int argc, char **argv) {
    if (argc > 1) {  // for nothing_released_at_exit: whether pool_start's handler runs, before those from before it
        game_t g;
        atexit([] { _exit(leaving ? 0 : 1); });
        game = (char *)g.at;
        pool_start(row, "");
        exit(2);
    }
    pages_leave_the_list();
    only_a_whole_page_is_given();
    waiting_bytes_have_a_limit();
    used_pages_stay();
    unused_held_pages_go();
    never_waits_for_a_lock();
    new_pool_gets_no_old_pages();
    idle_buffers_go();
    reserve_stays();
    quick_use_counts();
    nothing_released_at_exit(argv[0]);
    other_owner_keeps_its_page();
    pool_held_while_looked_at();
    blocks_in_the_log();
    stops_when_something_is_off();
    waits_for_the_pool();
    other_build_stays_off();
    game_threads_at_the_same_time();
    runs_in_the_games_commits_only();
    real_buffers();
#ifdef BENCH
    bench();
#endif
    return failures ? 1 : 0;
}
