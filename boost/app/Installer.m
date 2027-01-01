// Install logic: see Installer.h.
#import "Installer.h"

#import <AppKit/AppKit.h>
#include <sys/xattr.h>

#import "SteamVDF.h"
#include "builds.h"
#include "notchrec.h"

static NSString *const kGameAppId = @"2694490";
static NSString *const kGameBundleId = @"com.GGG.PathOfExile2";
NSString *const PBSupportedBuild = @"This game version is supported";
NSString *const PBUntestedBuild = @"This game version might be supported (Untested)";

// The test hooks below count only with a stand-in Steam (POE2_STEAM_DIR): a stray variable can't change a real install.
static BOOL testing(void) { return [NSProcessInfo.processInfo.environment[@"POE2_STEAM_DIR"] length] > 0; }

// With a stand-in Steam the game counts as running only if POE2_TEST_GAME_RUNNING=1.
static BOOL gameRunning(void) {
    if (testing()) return [NSProcessInfo.processInfo.environment[@"POE2_TEST_GAME_RUNNING"] isEqual:@"1"];
    return [NSRunningApplication runningApplicationsWithBundleIdentifier:kGameBundleId].count > 0;
}

@implementation PBStatus
- (BOOL)launcherSet { return self.host == SLHostSelf || self.host == SLHostPeer; }
- (BOOL)ready { return self.gameFound && self.installed && self.upToDate && self.launcherSet; }
@end

@implementation PBInstaller

+ (NSString *)dataDir { return SLFolder(SLBoost); }
+ (NSString *)launcher { return SLLauncher(SLBoost); }
// What launch.sh (an Apple Silicon program, scripts/launch.c) runs: the launcher script itself.
+ (NSString *)launcherScript { return [self.dataDir stringByAppendingPathComponent:@"launch.zsh"]; }
+ (NSString *)library { return SLLibrary(SLBoost); }
+ (NSString *)notchRecord { return [self.dataDir stringByAppendingPathComponent:@"notch.json"]; }
+ (NSString *)logPath { return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/poe2-mac-boost.log"]; }
+ (NSString *)resource:(NSString *)name {
    NSString *dir = testing() ? NSProcessInfo.processInfo.environment[@"POE2_BOOST_RESOURCES"] : nil;  // tests: the app's files without the .app
    return [(dir.length ? dir : NSBundle.mainBundle.resourcePath) stringByAppendingPathComponent:name];
}

// The game in whichever Steam library holds it (steamapps/libraryfolders.vdf), else Steam's default library.
+ (NSString *)gameApp {
    NSString *steam = SVSteamDir();
    NSMutableArray *roots = [NSMutableArray array];
    NSString *text = [NSString stringWithContentsOfFile:[steam stringByAppendingPathComponent:@"steamapps/libraryfolders.vdf"] encoding:NSUTF8StringEncoding error:NULL];
    NSArray *tree = text ? SCParse(text) : nil;
    for (NSArray *top in tree ?: @[]) {
        if (![top[1] isKindOfClass:[NSArray class]]) continue;
        for (NSArray *lib in top[1]) {
            if (![lib[1] isKindOfClass:[NSArray class]]) continue;
            NSString *path = nil; BOOL has = NO;
            for (NSArray *kv in lib[1]) {
                if ([kv[0] caseInsensitiveCompare:@"path"] == NSOrderedSame && [kv[1] isKindOfClass:[NSString class]]) path = [kv[1] stringByReplacingOccurrencesOfString:@"\\\\" withString:@"\\"];
                if ([kv[0] caseInsensitiveCompare:@"apps"] == NSOrderedSame && [kv[1] isKindOfClass:[NSArray class]])
                    for (NSArray *app in kv[1]) has |= [app[0] isEqual:kGameAppId];
            }
            if (path) [roots insertObject:path atIndex:has ? 0 : roots.count];
        }
    }
    [roots addObject:steam];
    for (NSString *root in roots) {
        NSString *app = [root stringByAppendingPathComponent:@"steamapps/common/Path of Exile 2/PathOfExileClient.app"];
        if ([NSFileManager.defaultManager fileExistsAtPath:app]) return app;
    }
    return nil;
}

// The game's settings file, where the notch fix sets the fullscreen height: <game folder>/Preferences/.
+ (NSString *)gameConfig:(NSString *)app {
    return [app.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Preferences/poe2_production_Config.ini"];
}

// Whether boost was tested with this game build (builds.c); the hash is kept while the file stays the same.
+ (BOOL)buildOf:(NSString *)app label:(NSString **)label {
    static NSString *lastKey, *lastLabel;
    static BOOL lastTested;
    NSString *exe = [app stringByAppendingPathComponent:@"Contents/MacOS/Path of Exile 2"];
    NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:exe error:NULL];
    NSString *key = a ? [NSString stringWithFormat:@"%@|%llu|%f", exe, a.fileSize, a.fileModificationDate.timeIntervalSinceReferenceDate] : nil;
    if (!key || ![key isEqual:lastKey]) {
        char l[32];
        const boost_build_t *b = boost_build_find(boost_builds, exe.fileSystemRepresentation, l);
        lastTested = b && b->tested;
        lastLabel = @(l);
        lastKey = key;
    }
    *label = lastLabel;
    return lastTested;
}

+ (BOOL)sameFile:(NSString *)a as:(NSString *)b {
    return [NSFileManager.defaultManager contentsEqualAtPath:a andPath:b];
}

+ (NSString *)lastSession {
    NSString *log = [NSString stringWithContentsOfFile:self.logPath encoding:NSUTF8StringEncoding error:NULL];
    if (!log) return nil;
    NSArray *lines = [log componentsSeparatedByString:@"\n"];
    NSInteger start = 0;
    for (NSInteger i = (NSInteger)lines.count - 1; i >= 0; i--) if ([lines[i] containsString:@"poe2-mac-boost"] && [lines[i] containsString:@" loaded"]) { start = i; break; }
    NSRegularExpression *keep = [NSRegularExpression regularExpressionWithPattern:
        @"loaded|boost off|game build| on( |$)|off \\(|failed|could not|no Metal device|no command buffer"
        options:0 error:NULL];
    NSMutableArray *out = [NSMutableArray array];
    for (NSInteger i = start; i < (NSInteger)lines.count && out.count < 12; i++)
        if ([keep firstMatchInString:lines[i] options:0 range:NSMakeRange(0, [lines[i] length])]) [out addObject:lines[i]];
    return [out componentsJoinedByString:@"\n"];
}

+ (PBStatus *)status {
    PBStatus *s = [PBStatus new];
    NSString *app = self.gameApp;
    s.gameFound = app != nil;
    s.gamePath = app.stringByDeletingLastPathComponent;
    if (app) {
        NSString *label = nil;
        s.buildTested = [self buildOf:app label:&label];
        s.buildLabel = label;
    }
    s.installed = [NSFileManager.defaultManager fileExistsAtPath:self.library] && [NSFileManager.defaultManager isExecutableFileAtPath:self.launcher];
    s.upToDate = s.installed && [self sameFile:self.library as:[self resource:@"libpoe2boost.dylib"]] &&
                 [self sameFile:self.launcher as:[self resource:@"launch.sh"]] &&
                 [self sameFile:self.launcherScript as:[self resource:@"launch.zsh"]] &&
                 [NSFileManager.defaultManager fileExistsAtPath:[self.dataDir stringByAppendingPathComponent:@"peer"]];
    SLState sl = SLRead(SVConfigPath(), SLBoost);
    s.steamFound = sl.found;
    s.host = sl.host;
    s.peerInstalled = sl.peerInstalled;
    s.peerTooOld = sl.peerTooOld;
    s.steamRunning = SVSteamRunning();
    s.gameRunning = gameRunning();
    s.lastSession = self.lastSession;
    return s;
}

// Copies with a new file and a rename: a running game keeps the library it loaded.
+ (BOOL)put:(NSString *)src to:(NSString *)dst error:(NSError **)e {
    NSString *tmp = [dst stringByAppendingString:@".new"];
    [NSFileManager.defaultManager removeItemAtPath:tmp error:NULL];
    if (![NSFileManager.defaultManager copyItemAtPath:src toPath:tmp error:e]) return NO;
    return rename(tmp.fileSystemRepresentation, dst.fileSystemRepresentation) == 0;
}

// A downloaded app's files carry the quarantine flag; the game would refuse a quarantined library.
+ (void)unquarantine:(NSString *)path {
    removexattr(path.fileSystemRepresentation, "com.apple.quarantine", XATTR_NOFOLLOW);
    NSDirectoryEnumerator *en = [NSFileManager.defaultManager enumeratorAtPath:path];
    for (NSString *rel in en) removexattr([path stringByAppendingPathComponent:rel].fileSystemRepresentation, "com.apple.quarantine", XATTR_NOFOLLOW);
}

+ (PBInstallResult)install:(NSString **)message {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (!self.gameApp) { if (message) *message = @"Path of Exile 2 isn't installed in Steam on this Mac."; return PBFailed; }
    NSString *gate = SLGate(SLBoost);  // PoE2 Mac Controller from before the shared launch rules: nothing is written
    if (gate) { if (message) *message = gate; return PBFailed; }
    NSError *e = nil;
    NSString *why = nil;
    if (![fm createDirectoryAtPath:self.dataDir withIntermediateDirectories:YES attributes:nil error:&e] ||
        ![self put:[self resource:@"libpoe2boost.dylib"] to:self.library error:&e] ||
        ![self put:[self resource:@"launch.zsh"] to:self.launcherScript error:&e] ||  // before launch.sh, which runs it
        ![self put:[self resource:@"launch.sh"] to:self.launcher error:&e]) {
        if (message) *message = [NSString stringWithFormat:@"Couldn't copy the files: %@", e.localizedDescription ?: @"rename failed"];
        return PBFailed;
    }
    [fm setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:self.launcher error:NULL];
    [self unquarantine:self.dataDir];
    if (!SLWritePeerFile(SLBoost, &why)) {
        if (message) *message = [NSString stringWithFormat:@"Couldn't copy the files: %@", why];
        return PBFailed;
    }
    if (SVSteamRunning()) {
        SLHost h = SLRead(SVConfigPath(), SLBoost).host;
        if (h == SLHostSelf || h == SLHostPeer) { if (message) *message = @"Installed."; return PBInstalled; }
        if (message) *message = @"Installed. Steam must be closed once to set the game's launch option.";
        return PBNeedsSteamClosed;
    }
    return [self applySteamSettings:message] ? PBInstalled : PBFailed;
}

+ (BOOL)applySteamSettings:(NSString **)message {
    NSString *why = nil;
    // Settings on the line are the controller's (from its 0.1.2): not collected, so they stay for the controller to move.
    if (!SLInstall(SVConfigPath(), SLBoost, NULL, &why)) {
        if (message) *message = [NSString stringWithFormat:@"Couldn't set Steam's launch option: %@.", why];
        return NO;
    }
    if (message) *message = @"Installed. Start Path of Exile 2 from Steam.";
    return YES;
}

+ (BOOL)uninstall:(NSString **)message {
    if (gameRunning()) {
        if (message) *message = @"Quit Path of Exile 2 first."; return NO;
    }
    NSString *cfg = SVConfigPath(), *why = nil;
    if (cfg && SVSteamRunning()) {  // before anything changes, so an uninstall is done whole or not at all
        if (message) *message = @"Steam must be closed to put its launch option back."; return NO;
    }
    // The notch fix's fullscreen height, where the config still holds what boost wrote.
    NSString *app = self.gameApp;
    int restored = app ? notchrec_undo(self.notchRecord.fileSystemRepresentation, [self gameConfig:app].fileSystemRepresentation) : 0;
    SLHost was = SLRead(cfg, SLBoost).host;
    if (!SLUninstall(cfg, SLBoost, &why)) {
        if (message) *message = [why isEqual:@"Steam is open"] ? @"Steam must be closed to put its launch option back."
                                                               : [NSString stringWithFormat:@"Couldn't restore Steam's launch option: %@.", why];
        return NO;
    }
    [NSFileManager.defaultManager removeItemAtPath:self.dataDir error:NULL];  // settings.json and notch.json included
    // From the line as it is now: the controller's launcher (handed over, or it was host already) or none of ours (restored).
    BOOL peerHost = SLRead(cfg, SLBoost).host == SLHostPeer;
    NSString *done = peerHost && was != SLHostPeer ? [NSString stringWithFormat:@"Uninstalled. The game's launch option is now %@'s.", SLName(SLController)]
                   : peerHost ? [NSString stringWithFormat:@"Uninstalled. %@ stays set up in Steam.", SLName(SLController)]
                   : @"Uninstalled. The game's launch option is back to what it was.";
    if (message) *message = restored ? [done stringByAppendingString:@" The game's fullscreen size is back to what it was."] : done;
    return YES;
}

+ (BOOL)quitSteamWaiting:(NSTimeInterval)seconds {
    for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.valvesoftware.steam"]) [a terminate];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (SVSteamRunning() && [until timeIntervalSinceNow] > 0) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
    // Steam writes its settings as it exits: give the file a moment to settle.
    if (!SVSteamRunning()) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];
    return !SVSteamRunning();
}

@end
