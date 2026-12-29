// PoE2 Mac Boost: a window to install, check and uninstall, and the same from the command line:
//   "PoE2 Mac Boost.app/Contents/MacOS/PoE2 Mac Boost" --install | --status | --uninstall | --settings |
//   --set <setting>=on|off
#import <AppKit/AppKit.h>

#import "AppSettings.h"
#import "Installer.h"

// The Steam launch option, as both the window and the command line say it.
static NSString *launchOption(PBStatus *s) {
    return s.host == SLHostSelf ? @"set"
         : s.host == SLHostPeer ? [NSString stringWithFormat:@"set through %@", SLName(SLController)]
         : s.host == SLHostMissing ? @"points to a launcher that no longer exists"
         : @"not set";
}
static BOOL needsSteamClosed(PBStatus *s) { return !s.launcherSet && s.steamRunning; }

// ---------- Command line ----------

static void print_line(NSString *s) { printf("%s\n", s.UTF8String); }
static NSString *mark(BOOL ok) { return ok ? @"ok " : @"-- "; }

static void printStatus(PBStatus *s) {
    print_line([NSString stringWithFormat:@"%@ Path of Exile 2 %@", mark(s.gameFound), s.gameFound ? s.gamePath : @"not found"]);
    if (s.gameFound)
        print_line([NSString stringWithFormat:@"%@ %@", s.buildTested ? mark(YES) : @"~  ", s.buildTested ? PBSupportedBuild : PBUntestedBuild]);
    print_line([NSString stringWithFormat:@"%@ installed%@", mark(s.installed && s.upToDate), !s.installed ? @": no" : s.upToDate ? @"" : @": older version (install again)"]);
    print_line([NSString stringWithFormat:@"%@ Steam launch option: %@", mark(s.launcherSet), launchOption(s)]);
    if (s.peerTooOld) print_line([NSString stringWithFormat:@"%@ %@", mark(NO), SLGate(SLBoost)]);
    if (needsSteamClosed(s)) print_line([NSString stringWithFormat:@"%@ Steam is open: quit it to set the launch option", mark(NO)]);
    if (s.lastSession.length) print_line([@"\nlast session:\n" stringByAppendingString:s.lastSession]);
}

static int setSetting(NSString *arg) {  // name=on|off
    NSArray *kv = [arg componentsSeparatedByString:@"="];
    if (kv.count != 2 || ![PBSettingKeys() containsObject:kv[0]] || !([kv[1] isEqual:@"on"] || [kv[1] isEqual:@"off"])) {
        print_line([NSString stringWithFormat:@"usage: --set <%@>=on|off", [PBSettingKeys() componentsJoinedByString:@"|"]]);
        return 64;
    }
    NSMutableDictionary *v = [PBSettingsRead() mutableCopy];
    v[kv[0]] = @([kv[1] isEqual:@"on"]);
    NSString *why = nil;
    if (!PBSettingsWrite(v, &why)) { print_line([NSString stringWithFormat:@"Couldn't save the settings: %@", why]); return 1; }
    return 0;
}

static int commandLine(NSString *cmd, NSString *arg) {
    NSString *msg = nil;
    if ([cmd isEqual:@"--status"]) { printStatus([PBInstaller status]); return 0; }
    if ([cmd isEqual:@"--settings"]) {
        NSDictionary *v = PBSettingsRead();
        for (NSString *k in PBSettingKeys()) print_line([NSString stringWithFormat:@"%@ %@", k, [v[k] boolValue] ? @"on" : @"off"]);
        return 0;
    }
    if ([cmd isEqual:@"--set"]) return setSetting(arg ?: @"");
    if ([cmd isEqual:@"--uninstall"]) { BOOL ok = [PBInstaller uninstall:&msg]; print_line(msg); return ok ? 0 : 1; }
    if ([cmd isEqual:@"--install"]) {
        PBInstallResult r = [PBInstaller install:&msg];
        print_line(msg);
        if (r == PBNeedsSteamClosed) print_line(@"Quit Steam (Steam > Quit Steam) and run --install again.");
        if (r != PBFailed) { print_line(@""); printStatus([PBInstaller status]); }
        return r == PBInstalled ? 0 : r == PBNeedsSteamClosed ? 2 : 1;
    }
    print_line(@"usage: PoE2 Mac Boost [--install | --status | --uninstall | --settings | --set <setting>=on|off]");
    return 64;
}

// ---------- Window ----------

@interface AppDelegate : NSObject <NSApplicationDelegate>
@property NSWindow *window;
@property NSStackView *rows;
@property NSTextField *message;
@property NSButton *installButton, *uninstallButton;
@property PBSettingsView *settingsView;
@property NSButton *settingsButton;
@property NSStackView *content;  // everything in the window but the version
@end

@implementation AppDelegate

- (NSTextField *)label:(NSString *)s size:(CGFloat)size bold:(BOOL)bold {
    NSTextField *t = [NSTextField wrappingLabelWithString:s];
    t.font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    t.selectable = NO;
    return t;
}

- (NSView *)row:(BOOL)ok text:(NSString *)text {
    return [self row:ok ? @"checkmark.circle.fill" : @"circle" tint:ok ? PBAccent() : NSColor.tertiaryLabelColor
                 what:ok ? @"done" : @"not done" text:text];
}

// A game build boost hasn't been tested with: an open tick in orange, short of the filled one.
- (NSView *)untestedRow:(NSString *)text {
    return [self row:@"checkmark.circle" tint:NSColor.systemOrangeColor what:@"untested" text:text];
}

- (NSView *)row:(NSString *)symbol tint:(NSColor *)tint what:(NSString *)what text:(NSString *)text {
    NSImageView *icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:what]];
    icon.contentTintColor = tint;
    NSStackView *r = [NSStackView stackViewWithViews:@[icon, [self label:text size:13 bold:NO]]];
    r.alignment = NSLayoutAttributeFirstBaseline;
    return r;
}

- (void)refresh {
    [self refreshContent];
    [self fitWindow:self.window.visible];
}

- (void)refreshContent {
    PBStatus *s = [PBInstaller status];
    for (NSView *v in self.rows.arrangedSubviews.copy) [self.rows removeView:v];
    [self.rows addArrangedSubview:[self row:s.gameFound text:s.gameFound ? @"Path of Exile 2 found" : @"Path of Exile 2 not found in Steam"]];
    if (s.gameFound)
        [self.rows addArrangedSubview:s.buildTested ? [self row:YES text:PBSupportedBuild] : [self untestedRow:PBUntestedBuild]];
    [self.rows addArrangedSubview:[self row:s.installed && s.upToDate text:!s.installed ? @"Not installed" : s.upToDate ? @"Installed" : @"An older version is installed"]];
    [self.rows addArrangedSubview:[self row:s.launcherSet text:[@"Steam launch option " stringByAppendingString:launchOption(s)]]];
    if (s.peerTooOld) [self.rows addArrangedSubview:[self row:NO text:SLGate(SLBoost)]];
    if (needsSteamClosed(s)) [self.rows addArrangedSubview:[self row:NO text:@"Steam is open: quit it to set the launch option"]];
    self.installButton.title = s.installed && !s.upToDate ? @"Update" : s.ready ? @"Reinstall" : @"Install";
    self.installButton.enabled = s.gameFound;
    self.uninstallButton.enabled = s.installed || s.host == SLHostSelf || s.host == SLHostMissing;
    if (!self.message.stringValue.length || s.ready)
        self.message.stringValue = s.ready ? @"Ready. Start Path of Exile 2 from Steam." : @"Click Install to set it up.";
}

- (void)install:(id)sender {
    (void)sender;
    NSString *msg = nil;
    PBInstallResult r = [PBInstaller install:&msg];
    if (r == PBNeedsSteamClosed) {
        NSAlert *a = [NSAlert new];
        a.messageText = @"Quit Steam to finish?";
        a.informativeText = @"Steam keeps its settings while it's open. To set Path of Exile 2's launch option, "
                            @"Steam needs to quit once. You can open it again right after.";
        [a addButtonWithTitle:@"Quit Steam and Finish"];
        [a addButtonWithTitle:@"Cancel"];
        if ([a runModal] == NSAlertFirstButtonReturn) {
            if ([PBInstaller quitSteamWaiting:30]) [PBInstaller applySteamSettings:&msg];
            else msg = @"Steam didn't quit. Quit it yourself (Steam > Quit Steam), then click Install again.";
        } else {
            msg = @"Not finished: Steam's launch option still needs to be set. Click Install again when Steam can quit.";
        }
    }
    self.message.stringValue = msg ?: @"";
    [self refresh];
}

- (void)uninstall:(id)sender {
    (void)sender;
    NSString *msg = nil;
    if (![PBInstaller uninstall:&msg] && [msg containsString:@"Steam must be closed"]) {
        NSAlert *a = [NSAlert new];
        a.messageText = @"Quit Steam to uninstall?";
        a.informativeText = @"Steam needs to quit once to put Path of Exile 2's launch option back.";
        [a addButtonWithTitle:@"Quit Steam and Uninstall"];
        [a addButtonWithTitle:@"Cancel"];
        if ([a runModal] == NSAlertFirstButtonReturn) {
            if ([PBInstaller quitSteamWaiting:30]) [PBInstaller uninstall:&msg];
            else msg = @"Steam didn't quit. Quit it yourself, then click Uninstall again.";
        } else {
            msg = @"";
        }
    }
    self.message.stringValue = msg ?: @"";
    [self refresh];
}

// The window always fits its content: the top edge stays put and the bottom moves, kept on screen.
- (void)fitWindow:(BOOL)animated {
    [self.content layoutSubtreeIfNeeded];
    const NSSize fit = self.content.fittingSize;
    const NSRect f = self.window.frame;
    NSRect want = [self.window frameRectForContentRect:NSMakeRect(0, 0, fit.width, fit.height)];
    want.origin.x = f.origin.x;
    want.origin.y = NSMaxY(f) - want.size.height;
    const NSRect screen = (self.window.screen ?: NSScreen.mainScreen).visibleFrame;
    if (NSMinY(want) < NSMinY(screen)) want.origin.y = NSMinY(screen);
    if (NSMaxY(want) > NSMaxY(screen)) want.origin.y = NSMaxY(screen) - want.size.height;
    if (NSEqualRects(NSIntegralRect(want), NSIntegralRect(f))) return;
    if (!animated) { [self.window setFrame:want display:YES]; return; }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.2;
        [self.window.animator setFrame:want display:YES];
    }];
}

// The settings open and close in place under the status: the window grows or shrinks to fit, and the section fades.
- (void)setSettingsOpen:(BOOL)open animated:(BOOL)animated {
    if (open == !self.settingsView.hidden) return;
    [NSUserDefaults.standardUserDefaults setBool:open forKey:@"SettingsOpen"];  // stays as left, next time too
    self.settingsButton.image = [NSImage imageWithSystemSymbolName:open ? @"chevron.up" : @"chevron.down" accessibilityDescription:nil];
    if (open) [self.settingsView load];
    if (!animated) { self.settingsView.hidden = !open; [self fitWindow:NO]; return; }
    if (open) {
        self.settingsView.alphaValue = 0;
        self.settingsView.hidden = NO;
        [self fitWindow:YES];
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 0.25; self.settingsView.animator.alphaValue = 1; }];
    } else {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 0.12; self.settingsView.animator.alphaValue = 0; }
            completionHandler:^{
                self.settingsView.hidden = YES;
                self.settingsView.alphaValue = 1;
                [self fitWindow:YES];
            }];
    }
}

- (void)showSettings:(id)sender {
    (void)sender;
    [self setSettingsOpen:self.settingsView.hidden animated:YES];
}

- (void)showLog:(id)sender {
    (void)sender;
    NSURL *log = [NSURL fileURLWithPath:PBInstaller.logPath];
    if ([NSFileManager.defaultManager fileExistsAtPath:log.path]) [NSWorkspace.sharedWorkspace openURL:log];
    else self.message.stringValue = @"No log yet: the game hasn't run with it.";
}

- (NSButton *)link:(NSString *)title action:(SEL)action {
    NSButton *b = [NSButton buttonWithTitle:title target:self action:action];
    b.bordered = NO;
    b.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{
        NSFontAttributeName: [NSFont systemFontOfSize:12], NSForegroundColorAttributeName: NSColor.secondaryLabelColor}];
    return b;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    (void)n;
    NSMenu *bar = [NSMenu new], *appMenu = [NSMenu new];
    NSMenuItem *item = [NSMenuItem new];
    item.submenu = appMenu;
    [bar addItem:item];
    [appMenu addItemWithTitle:@"Settings" action:@selector(showSettings:) keyEquivalent:@","].target = self;
    [appMenu addItem:NSMenuItem.separatorItem];
    [appMenu addItemWithTitle:@"Quit PoE2 Mac Boost" action:@selector(terminate:) keyEquivalent:@"q"];
    NSApp.mainMenu = bar;

    // One dark, centred column: mark, name, status, one main button, quiet links, the note.
    self.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 420, 500)
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                                        NSWindowStyleMaskFullSizeContentView
                                                backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"PoE2 Mac Boost";
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarAppearsTransparent = YES;
    self.window.movableByWindowBackground = YES;
    self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.window.backgroundColor = PBTile();

    NSImageView *logo = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    [logo.widthAnchor constraintEqualToConstant:112].active = YES;
    [logo.heightAnchor constraintEqualToConstant:112].active = YES;
    NSTextField *title = [self label:@"PoE2 Mac Boost" size:22 bold:YES];
    NSTextField *sub = [self label:@"Boost FPS for Path of Exile 2 on Mac,\nloaded through Steam's launch option." size:12 bold:NO];
    sub.textColor = NSColor.secondaryLabelColor;
    sub.alignment = NSTextAlignmentCenter;
    self.rows = [NSStackView new];
    self.rows.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.rows.alignment = NSLayoutAttributeLeading;
    self.rows.spacing = 8;
    NSButton *settings = [NSButton buttonWithTitle:@"Settings" target:self action:@selector(showSettings:)];
    settings.controlSize = NSControlSizeSmall;
    settings.image = [NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:nil];
    settings.imagePosition = NSImageTrailing;
    self.settingsButton = settings;
    self.settingsView = [PBSettingsView new];
    self.settingsView.hidden = YES;
    self.message = [self label:@"" size:12 bold:NO];
    self.message.alignment = NSTextAlignmentCenter;
    self.message.textColor = NSColor.secondaryLabelColor;
    self.installButton = [NSButton buttonWithTitle:@"Install" target:self action:@selector(install:)];
    self.installButton.keyEquivalent = @"\r";
    self.installButton.bezelColor = PBAccent();
    self.installButton.controlSize = NSControlSizeLarge;
    [self.installButton.widthAnchor constraintEqualToConstant:220].active = YES;
    self.uninstallButton = [self link:@"Uninstall" action:@selector(uninstall:)];
    NSTextField *dot = [self label:@"·" size:12 bold:NO];
    dot.textColor = NSColor.tertiaryLabelColor;
    NSStackView *links = [NSStackView stackViewWithViews:@[[self link:@"Show Log" action:@selector(showLog:)], dot, self.uninstallButton]];
    links.spacing = 6;
    NSTextField *note = [self label:@"Unofficial, not affiliated with Grinding Gear Games. Their terms forbid modifying the game client: "
                                    @"use it at your own risk." size:10 bold:NO];
    note.textColor = NSColor.tertiaryLabelColor;
    note.alignment = NSTextAlignmentCenter;

    NSStackView *all = [NSStackView stackViewWithViews:@[logo, title, sub, self.rows, settings, self.settingsView, self.message, self.installButton, links, note]];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeCenterX;
    all.spacing = 14;
    all.edgeInsets = NSEdgeInsetsMake(44, 32, 34, 32);  // room below for the version
    [all setCustomSpacing:10 afterView:logo];
    [all setCustomSpacing:4 afterView:title];
    [all setCustomSpacing:24 afterView:sub];
    [all setCustomSpacing:12 afterView:self.rows];
    [all setCustomSpacing:12 afterView:settings];
    [all setCustomSpacing:20 afterView:self.settingsView];
    [all setCustomSpacing:8 afterView:self.installButton];
    [all setCustomSpacing:18 afterView:links];
    all.translatesAutoresizingMaskIntoConstraints = NO;
    self.content = all;
    [self.window.contentView addSubview:all];
    // The app's version, small, in the bottom-right corner.
    NSString *ver = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSTextField *version = [self label:[@"Version " stringByAppendingString:ver ?: @"?"] size:10 bold:NO];
    version.textColor = NSColor.tertiaryLabelColor;
    version.translatesAutoresizingMaskIntoConstraints = NO;
    [self.window.contentView addSubview:version];
    [NSLayoutConstraint activateConstraints:@[
        [version.trailingAnchor constraintEqualToAnchor:self.window.contentView.trailingAnchor constant:-12],
        [version.bottomAnchor constraintEqualToAnchor:self.window.contentView.bottomAnchor constant:-8],
    ]];
    [NSLayoutConstraint activateConstraints:@[
        [all.leadingAnchor constraintEqualToAnchor:self.window.contentView.leadingAnchor],
        [all.trailingAnchor constraintEqualToAnchor:self.window.contentView.trailingAnchor],
        [all.topAnchor constraintEqualToAnchor:self.window.contentView.topAnchor],
        [all.bottomAnchor constraintLessThanOrEqualToAnchor:self.window.contentView.bottomAnchor],  // fitWindow sizes the window
        [all.widthAnchor constraintEqualToConstant:440],
        [self.message.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-64],
        [note.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-64],
        [self.settingsView.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-64],
        [self.rows.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-64],  // a fixed left edge: rows don't shift with their text
    ]];
    [self refreshContent];
    [self setSettingsOpen:[NSUserDefaults.standardUserDefaults boolForKey:@"SettingsOpen"] animated:NO];
    [self fitWindow:NO];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { (void)a; return YES; }
- (void)applicationDidBecomeActive:(NSNotification *)n { (void)n; if (self.window) [self refresh]; }

@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc > 1 && argv[1][0] == '-' && argv[1][1] == '-') return commandLine(@(argv[1]), argc > 2 ? @(argv[2]) : nil);
        NSApplication *app = NSApplication.sharedApplication;
        AppDelegate *d = [AppDelegate new];
        app.delegate = d;
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        [app run];
    }
    return 0;
}
