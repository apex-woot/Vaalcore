// The notch fix's record (notch.json) and undo. Plain C, no Foundation: also compiled into the app.
#include "notchrec.h"
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define MAX_ENTRIES 32
typedef struct { int w, h, original, written; } entry_t;
typedef struct { entry_t e[MAX_ENTRIES]; int n; } rec_t;

static char *read_file(const char *path, size_t *len) {
    FILE *f = path ? fopen(path, "rb") : NULL;
    if (!f) return NULL;
    size_t cap = 4096, n = 0;
    char *b = malloc(cap + 1);
    while (b) {
        size_t r = fread(b + n, 1, cap - n, f);
        n += r;
        if (n < cap) break;
        cap *= 2;
        b = realloc(b, cap + 1);
    }
    fclose(f);
    if (!b) return NULL;
    b[n] = 0;
    *len = n;
    return b;
}

// Writes through a temporary file in the same folder, then renames it over the target.
static bool write_atomic(const char *path, const char *data, size_t len, mode_t mode) {
    char tmp[1100];
    if (snprintf(tmp, sizeof tmp, "%s.tmp%d", path, (int)getpid()) >= (int)sizeof tmp) return false;
    FILE *f = fopen(tmp, "wb");
    if (!f) return false;
    bool ok = fwrite(data, 1, len, f) == len;
    ok = fclose(f) == 0 && ok;
    if (ok) chmod(tmp, mode);
    if (!ok || rename(tmp, path)) { unlink(tmp); return false; }
    return true;
}

// ---------- the record: {"WxH": {"original": N, "written": N}, ...} ----------
static const char *ws(const char *p) { while (*p && isspace((unsigned char)*p)) p++; return p; }
static const char *str(const char *p, char *out, size_t max) {  // "text" without escapes
    if (*p != '"') return NULL;
    size_t n = 0;
    for (p++; *p && *p != '"'; p++) {
        if (*p == '\\' || n + 1 >= max) return NULL;
        out[n++] = *p;
    }
    if (*p != '"') return NULL;
    out[n] = 0;
    return p + 1;
}
static const char *num(const char *p, int *v) {
    char *end;
    long x = strtol(p, &end, 10);
    if (end == p || x < 0 || x > 1000000) return NULL;
    *v = (int)x;
    return end;
}
static bool parse(const char *p, rec_t *r) {
    r->n = 0;
    p = ws(p);
    if (*p++ != '{') return false;
    p = ws(p);
    if (*p == '}') return *ws(p + 1) == 0;
    for (;;) {
        char key[64];
        entry_t e = {0, 0, -1, -1};
        p = str(ws(p), key, sizeof key);
        if (!p || sscanf(key, "%dx%d", &e.w, &e.h) != 2 || e.w <= 0 || e.h <= 0) return false;
        p = ws(p);
        if (*p++ != ':') return false;
        p = ws(p);
        if (*p++ != '{') return false;
        for (;;) {
            char k[64];
            int v;
            p = str(ws(p), k, sizeof k);
            if (!p) return false;
            p = ws(p);
            if (*p++ != ':') return false;
            p = num(ws(p), &v);
            if (!p) return false;
            if (!strcmp(k, "original")) e.original = v;
            else if (!strcmp(k, "written")) e.written = v;
            p = ws(p);
            if (*p == ',') { p++; continue; }
            if (*p++ == '}') break;
            return false;
        }
        if (e.original < 0 || e.written < 0 || r->n >= MAX_ENTRIES) return false;
        r->e[r->n++] = e;
        p = ws(p);
        if (*p == ',') { p++; continue; }
        if (*p++ == '}') break;
        return false;
    }
    return *ws(p) == 0;
}
static bool load(const char *path, rec_t *r) {  // false: missing or malformed (r is empty)
    size_t len;
    char *t = read_file(path, &len);
    bool ok = t && parse(t, r);
    if (!ok) r->n = 0;
    free(t);
    return ok;
}
static bool store(const char *path, const rec_t *r) {
    char out[MAX_ENTRIES * 80 + 8], *o = out;
    o += sprintf(o, "{");
    for (int i = 0; i < r->n; i++)
        o += sprintf(o, "%s\n  \"%dx%d\": {\"original\": %d, \"written\": %d}", i ? "," : "", r->e[i].w, r->e[i].h,
                     r->e[i].original, r->e[i].written);
    o += sprintf(o, "%s}\n", r->n ? "\n" : "");
    return write_atomic(path, out, (size_t)(o - out), 0644);
}

bool notchrec_save(const char *record, int w, int h, int original, int written) {
    if (!record || w <= 0 || h <= 0 || original < 0 || written < 0) return false;
    rec_t r;
    load(record, &r);
    for (int i = 0; i < r.n; i++)
        if (r.e[i].w == w && r.e[i].h == h) { r.e[i].written = written; return store(record, &r); }
    if (r.n >= MAX_ENTRIES) return false;
    r.e[r.n++] = (entry_t){w, h, original, written};
    return store(record, &r);
}

// ---------- the config: resolution_width= / resolution_height= lines ----------
// The line starting (after blanks) with `key`: returns the start of its number, or NULL. *end is the end of the digits.
static char *find_value(char *text, const char *key, char **end) {
    size_t kl = strlen(key);
    for (char *l = text; l && *l; l = strchr(l, '\n') ? strchr(l, '\n') + 1 : NULL) {
        char *p = l;
        while (*p == ' ' || *p == '\t') p++;
        if (strncmp(p, key, kl)) continue;
        p += kl;
        while (*p == ' ' || *p == '\t') p++;
        if (!isdigit((unsigned char)*p)) continue;
        char *e = p;
        while (isdigit((unsigned char)*e)) e++;
        *end = e;
        return p;
    }
    return NULL;
}

int notchrec_undo(const char *record, const char *config_ini) {
    rec_t r;
    if (!record || !config_ini || !load(record, &r) || !r.n) return 0;
    size_t len;
    char *cfg = read_file(config_ini, &len);
    if (!cfg) return 0;
    char *we, *he;
    char *wp = find_value(cfg, "resolution_width=", &we), *hp = find_value(cfg, "resolution_height=", &he);
    int restored = 0, orig = 0;
    if (wp && hp) {
        const int cw = atoi(wp), ch = atoi(hp);
        for (int i = 0; i < r.n; i++) {
            if (r.e[i].w != cw || r.e[i].written != ch) continue;
            orig = r.e[i].original;
            memmove(&r.e[i], &r.e[i + 1], (size_t)(r.n - i - 1) * sizeof r.e[0]);
            r.n--;
            restored = 1;
            break;  // one config, one height line
        }
    }
    if (restored) {
        char num_s[16];
        int nl = snprintf(num_s, sizeof num_s, "%d", orig);
        size_t head = (size_t)(hp - cfg), tail = len - (size_t)(he - cfg);
        char *out = malloc(head + (size_t)nl + tail + 1);
        struct stat st;
        mode_t mode = stat(config_ini, &st) ? 0644 : (st.st_mode & 0777);
        bool ok = out != NULL;
        if (ok) {
            memcpy(out, cfg, head);
            memcpy(out + head, num_s, (size_t)nl);
            memcpy(out + head + nl, he, tail);
            ok = write_atomic(config_ini, out, head + (size_t)nl + tail, mode);
        }
        free(out);
        if (ok) store(record, &r);
        else restored = 0;
    }
    free(cfg);
    return restored;
}
