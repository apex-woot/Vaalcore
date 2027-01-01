// settings.json and the Settings window: see AppSettings.h.
#import "AppSettings.h"

#import "Installer.h"
#import "SharedLaunch.h"

NSArray<NSString *> *PBSettingKeys(void) { return @[@"enabled", @"concurrent_compute", @"notch", @"small_passes", @"merge_passes", @"trim_memory"]; }
NSString *PBSettingsPath(void) { return [SLFolder(SLBoost) stringByAppendingPathComponent:@"settings.json"]; }

static BOOL isBool(id v) { return [v isKindOfClass:[NSNumber class]] && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID(); }

static NSDictionary *inFile(void) {
    NSData *d = [NSData dataWithContentsOfFile:PBSettingsPath()];
    id root = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
    return [root isKindOfClass:[NSDictionary class]] ? root : @{};
}

NSDictionary<NSString *, NSNumber *> *PBSettingsRead(void) {
    NSDictionary *file = inFile();
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSString *k in PBSettingKeys()) out[k] = @(isBool(file[k]) ? [file[k] boolValue] : YES);
    return out;
}

BOOL PBSettingsWrite(NSDictionary<NSString *, NSNumber *> *values, NSString **why) {
    NSMutableDictionary *all = [inFile() mutableCopy];
    for (NSString *k in PBSettingKeys()) all[k] = values[k] ? @([values[k] boolValue]) : @YES;
    NSError *e = nil;
    NSData *d = [NSJSONSerialization dataWithJSONObject:all options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:&e];
    if (d && [NSFileManager.defaultManager createDirectoryAtPath:PBSettingsPath().stringByDeletingLastPathComponent
                                     withIntermediateDirectories:YES attributes:nil error:&e] &&
        [d writeToFile:PBSettingsPath() options:NSDataWritingAtomic error:&e]) return YES;
    if (why) *why = e.localizedDescription ?: @"can't write the settings";
    return NO;
}

NSColor *PBAccent(void) { return [NSColor colorWithSRGBRed:0.400 green:0.710 blue:0.957 alpha:1]; }
NSColor *PBTile(void) { return [NSColor colorWithSRGBRed:0.157 green:0.157 blue:0.161 alpha:1]; }

// ---------- The window ----------

static NSString *Title(NSString *key) {
    return @{@"enabled": @"Boost", @"concurrent_compute": @"Concurrent compute", @"notch": @"Notch fullscreen size",
             @"small_passes": @"Small passes as compute", @"merge_passes": @"Pass merging", @"trim_memory": @"Memory trim"}[key];
}

static NSString *Tip(NSString *key) {
    return @{
        @"enabled": @"Turns all of PoE2 Mac Boost on or off. Off: the game runs as it ships, and any fullscreen height "
                    @"boost changed is put back.",
        @"concurrent_compute": @"Lets the game's compute work run side by side on the GPU instead of one job at a time. "
                               @"The biggest gain: about +47% fps in town on an M3 Max.",
        @"notch": @"On a MacBook with a notch, renders fullscreen only in the area below the notch, so the game doesn't "
                  @"draw rows you can't see and squeeze the picture. Off puts the original height back.",
        @"small_passes": @"Runs the game's many tiny post-processing passes (blur, resample, depth upsample) as quicker "
                         @"compute work. Saves about 1.5 ms of GPU time per frame.",
        @"merge_passes": @"Merges render passes that draw to the same targets, and starts the GPU on long frames sooner. "
                         @"A small gain.",
        @"trim_memory": @"Frees upload memory the game keeps but no longer uses. Acts only on the game build it was made for.",
    }[key];
}

static NSTextField *Label(NSString *s, CGFloat size, BOOL bold) {
    NSTextField *t = [NSTextField wrappingLabelWithString:s];
    t.font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    t.selectable = NO;
    return t;
}

@implementation PBSettingsView {
    NSDictionary<NSString *, NSSwitch *> *_switches;
    NSDictionary<NSString *, NSTextField *> *_labels;
    NSTextField *_footer;
    NSPopover *_popover;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.06].CGColor;
    self.layer.cornerRadius = 10;

    NSMutableArray *views = [NSMutableArray array];
    NSMutableDictionary *switches = [NSMutableDictionary dictionary], *labels = [NSMutableDictionary dictionary];
    NSString *master = PBSettingKeys().firstObject;  // the heading: everything else only applies while it's on
    for (NSString *k in PBSettingKeys()) {
        NSSwitch *s = [NSSwitch new];
        s.controlSize = NSControlSizeSmall;
        s.target = self;
        s.action = @selector(changed:);
        s.identifier = k;
        switches[k] = s;
        NSTextField *l = [k isEqual:master] ? Label(Title(k), 14, YES) : Label(Title(k), 13, NO);
        labels[k] = l;
        [l setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSButton *info = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"info.circle" accessibilityDescription:@"About this setting"]
                                            target:self action:@selector(explain:)];
        info.bordered = NO;
        info.contentTintColor = NSColor.secondaryLabelColor;
        info.identifier = k;
        info.toolTip = Tip(k);
        NSStackView *row = [NSStackView new];
        row.spacing = 6;
        row.alignment = NSLayoutAttributeCenterY;
        [row addView:l inGravity:NSStackViewGravityLeading];
        [row addView:info inGravity:NSStackViewGravityLeading];
        [row addView:s inGravity:NSStackViewGravityTrailing];
        [views addObject:row];
        if ([k isEqual:master]) {
            NSBox *line = [NSBox new];
            line.boxType = NSBoxSeparator;
            [views addObject:line];
        }
    }
    _switches = switches;
    _labels = labels;
    _footer = Label(@"Changes apply the next time the game starts.", 11, NO);
    _footer.textColor = NSColor.secondaryLabelColor;
    [views addObject:_footer];

    NSStackView *all = [NSStackView stackViewWithViews:views];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeLeading;
    all.spacing = 10;
    all.edgeInsets = NSEdgeInsetsMake(14, 16, 12, 16);
    [all setCustomSpacing:14 afterView:views[views.count - 2]];
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:all];
    NSMutableArray *c = [NSMutableArray arrayWithArray:@[
        [all.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [all.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [all.topAnchor constraintEqualToAnchor:self.topAnchor],
        [all.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    for (NSView *v in views) [c addObject:[v.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-32]];
    [NSLayoutConstraint activateConstraints:c];
    [self load];
    return self;
}

- (void)load {
    NSDictionary *v = PBSettingsRead();
    for (NSString *k in PBSettingKeys()) _switches[k].state = [v[k] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
    _footer.stringValue = @"Changes apply the next time the game starts.";
    _footer.textColor = NSColor.secondaryLabelColor;
    [self updateDependents];
}

// While the heading's switch is off, the others keep their values but are greyed out: they don't apply.
- (void)updateDependents {
    NSString *master = PBSettingKeys().firstObject;
    const BOOL on = _switches[master].state == NSControlStateValueOn;
    for (NSString *k in PBSettingKeys()) {
        if ([k isEqual:master]) continue;
        _switches[k].enabled = on;
        _labels[k].textColor = on ? NSColor.labelColor : NSColor.tertiaryLabelColor;
    }
}

// The ⓘ: the setting's explanation in a popover next to it.
- (void)explain:(NSButton *)sender {
    BOOL same = _popover.shown && [_popover.contentViewController.representedObject isEqual:sender.identifier];
    [_popover close];
    if (same) return;
    NSTextField *t = [NSTextField wrappingLabelWithString:Tip(sender.identifier)];
    t.font = [NSFont systemFontOfSize:12];
    t.selectable = NO;
    t.translatesAutoresizingMaskIntoConstraints = NO;
    NSViewController *vc = [NSViewController new];
    vc.representedObject = sender.identifier;
    vc.view = [NSView new];
    [vc.view addSubview:t];
    [NSLayoutConstraint activateConstraints:@[
        [t.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor constant:12],
        [t.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor constant:-12],
        [t.topAnchor constraintEqualToAnchor:vc.view.topAnchor constant:10],
        [t.bottomAnchor constraintEqualToAnchor:vc.view.bottomAnchor constant:-10],
        [t.widthAnchor constraintEqualToConstant:260],
    ]];
    _popover = [NSPopover new];
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.contentViewController = vc;
    [_popover showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMaxY];
}

- (void)changed:(NSSwitch *)sender {
    NSMutableDictionary *v = [PBSettingsRead() mutableCopy];
    v[sender.identifier] = @(sender.state == NSControlStateValueOn);
    NSString *why = nil;
    if (PBSettingsWrite(v, &why)) { [self updateDependents]; return; }
    _footer.stringValue = [NSString stringWithFormat:@"Couldn't save the settings: %@", why];
    _footer.textColor = NSColor.systemRedColor;
    sender.state = sender.state == NSControlStateValueOn ? NSControlStateValueOff : NSControlStateValueOn;
}

@end
