#include "builds.h"
#include <CommonCrypto/CommonDigest.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>

const boost_build_t boost_builds[] = {
    {.sha256 = "8fff9c9d857fdc6e8cf6221573c3f411ee5e28da15ddb700c1ea7076b57fb63d", .label = "27491293", .tested = true},
    {.sha256 = "070c9433a14afdf6a26d4a66e3aa7f586052edf7414ce86cb1faa53cf3a673c3", .label = "27643583", .tested = true,  // 1.0.1, 25 Dec 2026
     .notch = {.slot = 0x498dd30, .set_mode = 0x857b18, .owner = 0x20733c8, .get_int = 0x20703d8, .set_int = 0x2070e90,
               .s_display = 0x40e2d0c, .s_width = 0x40e310c, .s_height = 0x40e3150, .config_off = 0x4d0,
               .code = {{0xd10543ff, 0xa9134ff4, 0xa9147bfd, 0x910503fd, 0xaa0103f3, 0x94b62ec3, 0xb4000240, 0x94606e25},
                        {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xb0017428, 0x91192108, 0x38bfc108, 0x360000c8, 0xb0017420},
                        {0xd10583ff, 0xa9125ff8, 0xa91357f6, 0xa9144ff4, 0xa9157bfd, 0x910543fd, 0xaa0503f3, 0xaa0403f5},
                        {0xd106c3ff, 0xa9156ffc, 0xa91667fa, 0xa9175ff8, 0xa91857f6, 0xa9194ff4, 0xa91a7bfd, 0x910683fd}}}},
    // No .notch: its values are known but nobody tried them in the game (docs/how-it-works.md, "Game builds").
    {.sha256 = "69f7f335c0bac97f7e1de98d1feeb8f3708d2ce8d1e4e80691bd2a68d09009ac",
     .pool = {.renderer = 0x4f18170, .page_vtable = 0x4d60928, .allocated = 0x4f123a0, .page_made = 0x35fc8d0,
              .commits = {0x3633c0c, 0x35f5074, 0x35f50ec, 0x35f58f8, 0x35f5cd4, 0x35f5dc8, 0x35f5e04},
              .cpu_texture_made = 0x3630e50}},
    {.sha256 = NULL},
};

const boost_build_t *boost_build_find(const boost_build_t *table, const char *game_exe, char label[32]) {
    strlcpy(label, "unknown", 32);
    FILE *f = game_exe ? fopen(game_exe, "rb") : NULL;
    if (!f) return NULL;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    unsigned char buf[65536];
    size_t n;
    while ((n = fread(buf, 1, sizeof buf, f)) > 0) CC_SHA256_Update(&ctx, buf, (CC_LONG)n);
    int bad = ferror(f);
    fclose(f);
    if (bad) return NULL;
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(d, &ctx);
    char hex[2 * CC_SHA256_DIGEST_LENGTH + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(hex + 2 * i, 3, "%02x", d[i]);
    const boost_build_t *b = table;
    while (b->sha256 && strcasecmp(b->sha256, hex)) b++;
    snprintf(label, 32, "%.*s", b->label ? 31 : 12, b->label ? b->label : hex);
    return b->sha256 ? b : NULL;
}
