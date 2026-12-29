// The notch fix's record, and undoing it. Plain C: also compiled into the app.
// <boost folder>/notch.json: {"<W>x<H>": {"original": <int>, "written": <int>}} keyed by the display's full size.
#pragma once
#include <stdbool.h>

// Records that the config's resolution_height for the display size WxH went from `original` to `written`.
// First write per size only: if the size is already recorded, its original is kept and only `written` is updated.
// A malformed record starts afresh. The file is written atomically. Returns false if it could not be written.
bool notchrec_save(const char *record, int w, int h, int original, int written);

// For every recorded size whose "written" equals the config's resolution_height and whose width is the config's
// resolution_width, puts "original" back in the config (only that line's number changes) and drops the entry.
// Other values are left alone. A missing or malformed record, or config, restores nothing. Returns entries restored.
int notchrec_undo(const char *record, const char *config_ini);
