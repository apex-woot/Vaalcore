// Validated game builds: a file's SHA-256 against the table; unlisted is named by its hash prefix, unreadable is "unknown".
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
        {"0000000000000000000000000000000000000000000000000000000000000000", "1"},
        {"BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD", "42"},
        {NULL, NULL}};
    char label[32] = "";
    CHECK(boost_build_known_in(table, path, label));
    CHECK(!strcmp(label, "42"));
    CHECK(!boost_build_known(path, label));  // not in the built-in list
    printf("  ok   known_hash_matches\n");
}
static void unlisted_file_labels_hash_prefix(void) {
    put("abd");
    const boost_build_t table[] = {{"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "42"}, {NULL, NULL}};
    char label[32] = "";
    CHECK(!boost_build_known_in(table, path, label));
    CHECK(!strcmp(label, "a52d159f262b"));
    printf("  ok   unlisted_file_labels_hash_prefix\n");
}
static void missing_file_is_unknown(void) {
    unlink(path);
    char label[32] = "x";
    CHECK(!boost_build_known(path, label));
    CHECK(!strcmp(label, "unknown"));
    CHECK(!boost_build_known(NULL, label));
    size_t n = 0;  // the shipped list: at least one build, every fingerprint a full SHA-256, every label set
    for (const boost_build_t *b = boost_builds; b->sha256; b++, n++) CHECK(strlen(b->sha256) == 64 && b->label);
    CHECK(n >= 1);
    printf("  ok   missing_file_is_unknown\n");
}

int main(void) {
    known_hash_matches();
    unlisted_file_labels_hash_prefix();
    missing_file_is_unknown();
    unlink(path);
    return failures ? 1 : 0;
}
