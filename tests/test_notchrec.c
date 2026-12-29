// notch.json record and undo: only our own value is put back, and nothing else in the config changes.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "notchrec.h"

static int failures;
#define CHECK(c) do { if (!(c)) { printf("  FAIL %s:%d %s\n", __FILE__, __LINE__, #c); failures++; } } while (0)

static char dir[256];
static void put(const char *name, const char *text, char *path) {
    snprintf(path, 512, "%s/%s", dir, name);
    FILE *f = fopen(path, "wb");
    fwrite(text, 1, strlen(text), f);
    fclose(f);
}
static char *get(const char *path) {
    static char buf[4096];
    FILE *f = fopen(path, "rb");
    size_t n = f ? fread(buf, 1, sizeof buf - 1, f) : 0;
    if (f) fclose(f);
    buf[n] = 0;
    return buf;
}
static const char *ini(int w, int h, const char *eol) {
    static char b[512];
    snprintf(b, sizeof b, "[DISPLAY]%sresolution_width=%d%sresolution_height=%d%sfullscreen=true%s", eol, w, eol, h, eol, eol);
    return b;
}

static void undo_restores_our_value(void) {
    char rec[512], cfg[512];
    put("n1.json", "{\"2992x1934\": {\"original\": 1934, \"written\": 1878}}", rec);
    put("c1.ini", ini(2992, 1878, "\n"), cfg);
    CHECK(notchrec_undo(rec, cfg) == 1);
    CHECK(!strcmp(get(cfg), ini(2992, 1934, "\n")));
    CHECK(!strstr(get(rec), "2992x1934"));
    CHECK(notchrec_undo(rec, cfg) == 0);
    printf("  ok   undo_restores_our_value\n");
}
static void undo_leaves_user_change(void) {
    char rec[512], cfg[512];
    put("n2.json", "{\"2992x1934\":{\"original\":1934,\"written\":1878}}", rec);
    put("c2.ini", ini(2992, 1600, "\n"), cfg);
    CHECK(notchrec_undo(rec, cfg) == 0);
    CHECK(!strcmp(get(cfg), ini(2992, 1600, "\n")));
    printf("  ok   undo_leaves_user_change\n");
}
static void undo_other_size_untouched(void) {
    char rec[512], cfg[512];
    put("n3.json", "{\"2992x1934\":{\"original\":1934,\"written\":1878}}", rec);
    put("c3.ini", ini(3456, 2160, "\n"), cfg);
    CHECK(notchrec_undo(rec, cfg) == 0);
    CHECK(!strcmp(get(cfg), ini(3456, 2160, "\n")));
    // the width must match too, even when the height equals a written value
    put("c3b.ini", ini(3000, 1878, "\n"), cfg);
    CHECK(notchrec_undo(rec, cfg) == 0);
    CHECK(!strcmp(get(cfg), ini(3000, 1878, "\n")));
    printf("  ok   undo_other_size_untouched\n");
}
static void save_keeps_first_original(void) {
    char rec[512], cfg[512];
    snprintf(rec, sizeof rec, "%s/n4.json", dir);
    unlink(rec);
    CHECK(notchrec_save(rec, 2992, 1934, 1934, 1878));
    CHECK(notchrec_save(rec, 2992, 1934, 1878, 1878));
    CHECK(notchrec_save(rec, 3456, 2234, 2234, 2160));
    put("c4.ini", ini(2992, 1878, "\n"), cfg);
    CHECK(notchrec_undo(rec, cfg) == 1);
    CHECK(!strcmp(get(cfg), ini(2992, 1934, "\n")));
    CHECK(strstr(get(rec), "3456x2234") != NULL);
    // a malformed record starts afresh, and undo on it does nothing
    put("n5.json", "{\"2992x1934\": {\"orig", rec);
    put("c5.ini", ini(2992, 1878, "\n"), cfg);
    CHECK(notchrec_undo(rec, cfg) == 0);
    CHECK(notchrec_save(rec, 2992, 1934, 1934, 1878));
    CHECK(notchrec_undo(rec, cfg) == 1);
    printf("  ok   save_keeps_first_original\n");
}
static void ini_other_lines_unchanged(void) {
    char rec[512], cfg[512];
    const char *eols[] = {"\n", "\r\n"};
    for (int i = 0; i < 2; i++) {
        const char *e = eols[i];
        char before[1024], after[1024];
        snprintf(before, sizeof before, "; keep\t me%s[DISPLAY]%s  resolution_width=2992%s  resolution_height=1878  %sfullscreen=true%svsync = 1%s%s[X]%sa=b",
                 e, e, e, e, e, e, e, e);
        snprintf(after, sizeof after, "; keep\t me%s[DISPLAY]%s  resolution_width=2992%s  resolution_height=1934  %sfullscreen=true%svsync = 1%s%s[X]%sa=b",
                 e, e, e, e, e, e, e, e);
        put("n6.json", "{ \"2992x1934\" : { \"written\" : 1878 , \"original\" : 1934 } }", rec);
        put("c6.ini", before, cfg);
        CHECK(notchrec_undo(rec, cfg) == 1);
        CHECK(!strcmp(get(cfg), after));
    }
    printf("  ok   ini_other_lines_unchanged\n");
}

int main(void) {
    snprintf(dir, sizeof dir, "/tmp/notchrec-test-%d", getpid());
    char cmd[300];
    snprintf(cmd, sizeof cmd, "rm -rf %s; mkdir -p %s", dir, dir);
    if (system(cmd)) return 1;
    undo_restores_our_value();
    undo_leaves_user_change();
    undo_other_size_untouched();
    save_keeps_first_original();
    ini_other_lines_unchanged();
    snprintf(cmd, sizeof cmd, "rm -rf %s", dir);
    if (system(cmd)) return 1;
    return failures ? 1 : 0;
}
