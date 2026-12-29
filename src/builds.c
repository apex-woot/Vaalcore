#include "builds.h"
#include <CommonCrypto/CommonDigest.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>

const boost_build_t boost_builds[] = {
    {"8fff9c9d857fdc6e8cf6221573c3f411ee5e28da15ddb700c1ea7076b57fb63d", "27491293"},
    {"070c9433a14afdf6a26d4a66e3aa7f586052edf7414ce86cb1faa53cf3a673c3", "27643583"},  // 1.0.1, 25 Dec 2026
    {NULL, NULL},
};

bool boost_build_known_in(const boost_build_t *table, const char *game_exe, char label[32]) {
    strlcpy(label, "unknown", 32);
    FILE *f = game_exe ? fopen(game_exe, "rb") : NULL;
    if (!f) return false;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    unsigned char buf[65536];
    size_t n;
    while ((n = fread(buf, 1, sizeof buf, f)) > 0) CC_SHA256_Update(&ctx, buf, (CC_LONG)n);
    int bad = ferror(f);
    fclose(f);
    if (bad) return false;
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(d, &ctx);
    char hex[2 * CC_SHA256_DIGEST_LENGTH + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(hex + 2 * i, 3, "%02x", d[i]);
    for (const boost_build_t *b = table; b->sha256; b++)
        if (!strcasecmp(b->sha256, hex)) {
            strlcpy(label, b->label ? b->label : "unknown", 32);
            return true;
        }
    memcpy(label, hex, 12);  // unlisted: name the build by the start of its hash
    label[12] = 0;
    return false;
}

bool boost_build_known(const char *game_exe, char label[32]) { return boost_build_known_in(boost_builds, game_exe, label); }
