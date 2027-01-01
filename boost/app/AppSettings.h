// Boost's on/off settings: settings.json in the install folder (read by the library when the game starts, see
// src/settings.h), and the app's Settings window that switches them.
#import <AppKit/AppKit.h>

// The keys, in the window's order: enabled, concurrent_compute, notch, small_passes, merge_passes,
// trim_memory.
NSArray<NSString *> *PBSettingKeys(void);
NSString *PBSettingsPath(void);  // <install folder>/settings.json
// Each key: on unless the file holds the JSON value false for it (as the library reads it).
NSDictionary<NSString *, NSNumber *> *PBSettingsRead(void);
// Writes all six keys (missing ones on) atomically; creates the folder if needed. NO with a reason on failure. Other keys
// in the file stay: layer_scaling is set only there.
BOOL PBSettingsWrite(NSDictionary<NSString *, NSNumber *> *values, NSString **why);

// The app's palette: a charcoal tile and boost's blue.
NSColor *PBAccent(void);
NSColor *PBTile(void);

// The settings inside the main window: one row per setting, each with an ⓘ that explains it (hover for a tooltip,
// click for the full text). Each change is written at once.
@interface PBSettingsView : NSView
- (void)load;  // re-read settings.json into the switches
@end
