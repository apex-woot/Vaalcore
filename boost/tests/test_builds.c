// Game builds: a file's SHA-256 against the table; unlisted is named by its hash prefix, unreadable is "unknown".
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "builds.h"

static int failures;
#define CHECK(c) do { if (!(c)) { printf("  FAIL %s:%d %s\n", __FILE__, __LINE__, #c); failures++; } } while (0)

static char path[256];
static void put(const char *text) {
    snprintf(path, sizeof path, "/tmp/test_builds.%d", getpid());
    FILE *f = fopen(path, "wb");
    fwrite(text, 1, strlen(text), f);
    fclose(f);
}

static void known_hash_matches(void) {
    put("abc");  // SHA-256 of "abc"; the table holds it in upper case: compared case-insensitively
    const boost_build_t table[] = {
        {.sha256 = "0000000000000000000000000000000000000000000000000000000000000000", .label = "1"},
        {.sha256 = "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD", .label = "42"},
        {.sha256 = NULL}};
    char label[32] = "";
    CHECK(boost_build_find(table, path, label) == &table[1]);
    CHECK(!strcmp(label, "42"));
    CHECK(!boost_build_find(boost_builds, path, label));
    printf("  ok   known_hash_matches\n");
}
static void unlisted_or_unnamed_file_labels_hash_prefix(void) {
    put("abd");
    boost_build_t table[] = {{.sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", .label = "42"}, {.sha256 = NULL}};
    char label[32] = "";
    CHECK(!boost_build_find(table, path, label));
    CHECK(!strcmp(label, "a52d159f262b"));
    put("abc");
    table[0].label = NULL;
    CHECK(boost_build_find(table, path, label) == table);
    CHECK(!strcmp(label, "ba7816bf8f01"));
    printf("  ok   unlisted_or_unnamed_file_labels_hash_prefix\n");
}
static void missing_file_is_unknown(void) {
    unlink(path);
    char label[32] = "x";
    CHECK(!boost_build_find(boost_builds, path, label));
    CHECK(!strcmp(label, "unknown"));
    CHECK(!boost_build_find(boost_builds, NULL, label));
    printf("  ok   missing_file_is_unknown\n");
}
// How many of a group's addresses are missing.
static int missing(const uintptr_t *at, size_t size) {
    int n = 0;
    for (size_t i = 0; i < size / sizeof *at; i++) n += !at[i];
    return n;
}
// Each part goes by one address of its group, so a group with a hole would be used.
static void shipped_rows_are_whole(void) {
    int tested = 0, pools = 0, notches = 0;
    for (const boost_build_t *b = boost_builds; b->sha256; b++) {
        CHECK(strlen(b->sha256) == 64 && (!b->tested || b->label));
        tested += b->tested;
        const int pool = missing(&b->pool.renderer, sizeof b->pool), notch = missing(&b->notch.slot, offsetof(__typeof__(b->notch), config_off));
        CHECK(!pool || pool == sizeof b->pool / sizeof(uintptr_t));
        CHECK(!notch || notch == 8);
        pools += !pool, notches += !notch;
        CHECK(!notch == !!b->notch.config_off);
        for (int i = 0; i < 4; i++) for (int k = 0; k < 8; k++) CHECK(!notch == !!b->notch.code[i][k]);
    }
    CHECK(tested >= 1 && pools >= 1 && notches >= 1);
    printf("  ok   shipped_rows_are_whole\n");
}

int main(void) {
    known_hash_matches();
    unlisted_or_unnamed_file_labels_hash_prefix();
    missing_file_is_unknown();
    shipped_rows_are_whole();
    unlink(path);
    return failures ? 1 : 0;
}
