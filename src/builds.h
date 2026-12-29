// Game builds that boost has been tested with. An unlisted build only produces a warning; nothing is switched off.
#pragma once
#include <stdbool.h>
typedef struct { const char *sha256; const char *label; } boost_build_t;  // label: Steam build id
extern const boost_build_t boost_builds[];  // ends with a {NULL, NULL} sentinel
// SHA-256 of the file at game_exe against the table. label gets the build's label, or, for an unlisted build, the first 12 hex
// characters of its hash; "unknown" when the file can't be read.
bool boost_build_known_in(const boost_build_t *table, const char *game_exe, char label[32]);
bool boost_build_known(const char *game_exe, char label[32]);
