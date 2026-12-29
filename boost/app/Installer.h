// Install, check and uninstall: shared by the app's window and its command line (--install, --status, --uninstall).
// The library and launcher are copied from the app into ~/Library/Application Support/poe2-mac-boost, so the game keeps
// working wherever the app is moved; no game file is changed (the notch fix's config edit is put back on uninstall).
// Steam's launch option is shared with PoE2 Mac Controller (SharedLaunch.h); Steam Input and controller layouts are the
// controller's alone and never touched here.
#import <Foundation/Foundation.h>

#import "SharedLaunch.h"

typedef NS_ENUM(NSInteger, PBInstallResult) {
    PBInstalled,        // files and launch option done
    PBNeedsSteamClosed, // files done; Steam must be closed to set the launch option
    PBFailed,
};

@interface PBStatus : NSObject
@property(nonatomic) BOOL gameFound, buildTested, installed, upToDate, steamFound, steamRunning, gameRunning;
@property(nonatomic) SLHost host;                      // whose launcher Steam's launch option holds
@property(nonatomic) BOOL peerInstalled, peerTooOld;   // PoE2 Mac Controller: installed / installed but too old (see SLGate)
@property(nonatomic, readonly) BOOL launcherSet;       // the launch option loads boost: its launcher or the controller's
@property(nonatomic, copy) NSString *gamePath, *buildLabel, *lastSession;  // buildLabel: Steam build id, or hash prefix (for the log, not shown)
@property(nonatomic, readonly) BOOL ready;  // everything set: start the game from Steam
@end

extern NSString *const PBSupportedBuild;  // "This game version is supported"
extern NSString *const PBUntestedBuild;   // "This game version might be supported (Untested)"

@interface PBInstaller : NSObject
+ (NSString *)dataDir;
+ (NSString *)logPath;
+ (PBStatus *)status;
+ (PBInstallResult)install:(NSString **)message;
+ (BOOL)applySteamSettings:(NSString **)message;  // Steam closed: the launch option
+ (BOOL)uninstall:(NSString **)message;
+ (BOOL)quitSteamWaiting:(NSTimeInterval)seconds;  // asks Steam to quit, as Steam > Quit Steam does
@end
