mod access;
mod input;
mod login;
mod middle_click;

use std::ptr::NonNull;
use std::time::{Duration, Instant};

use objc2::rc::Retained;
use objc2::runtime::{AnyObject, NSObjectProtocol};
use objc2::{ClassType, MainThreadMarker, MainThreadOnly, define_class, msg_send};
use objc2_app_kit::{
    NSApplication, NSApplicationActivationOptions, NSBackingStoreType, NSColor, NSEvent,
    NSEventModifierFlags, NSEventType, NSOpenPanel, NSPanel, NSRunningApplication, NSScreen,
    NSWindowAnimationBehavior, NSWindowCollectionBehavior, NSWindowStyleMask, NSWorkspace,
};
use objc2_core_foundation::CFRetained;
use objc2_core_graphics::{CGShieldingWindowLevel, CGWindowListCopyWindowInfo, CGWindowListOption};
use objc2_foundation::{NSArray, NSDictionary, NSNumber, NSPoint, NSRect, NSSize, NSString};
use tao::event_loop::EventLoopWindowTarget;
use wry::raw_window_handle::{
    AppKitWindowHandle, HandleError, HasWindowHandle, RawWindowHandle, WindowHandle,
};
use wry::{WebView, WebViewBuilder};

use super::Front;
use crate::messages::Rect;

pub use access::*;
pub use input::*;
pub use login::*;
pub use middle_click::*;

const GAME_BUNDLE: &str = "com.GGG.PathOfExile2";

pub fn prepare() {}

/// Gives the text fields of the page Cmd + C, V, X, A and Z. They come only from a menu, although this app shows none.
pub fn add_edit_menu() {
    use tray_icon::menu::{Menu, PredefinedMenuItem, Submenu};
    let edit = Submenu::with_items(
        "Edit",
        true,
        &[
            &PredefinedMenuItem::undo(None),
            &PredefinedMenuItem::cut(None),
            &PredefinedMenuItem::copy(None),
            &PredefinedMenuItem::paste(None),
            &PredefinedMenuItem::select_all(None),
        ],
    );
    if let Ok(menu) = edit.and_then(|edit| Menu::with_items(&[&edit])) {
        menu.init_for_nsapp();
        std::mem::forget(menu); // it lives as long as the program
    }
}

fn main_thread() -> MainThreadMarker {
    MainThreadMarker::new().expect("windows belong to the main thread")
}

define_class!(
    // SAFETY: NSPanel has no rules for a subclass that this one breaks, and it has no Drop.
    #[unsafe(super(NSPanel))]
    #[thread_kind = MainThreadOnly]
    #[name = "VaalcoreOverlay"]
    struct OverlayPanel;

    impl OverlayPanel {
        #[unsafe(method(canBecomeKeyWindow))]
        fn can_become_key_window(&self) -> bool {
            true
        }

        /// macOS otherwise moves a window below the menu bar.
        #[unsafe(method(constrainFrameRect:toScreen:))]
        fn constrain(&self, frame: NSRect, _screen: Option<&NSScreen>) -> NSRect {
            frame
        }

        #[unsafe(method(sendEvent:))]
        fn send_event(&self, event: &NSEvent) {
            let plain = without_ctrl(event);
            // SAFETY: NSWindow has this method with these types
            let _: () = unsafe { msg_send![super(self), sendEvent: plain.as_deref().unwrap_or(event)] };
        }
    }
);

/// Returns a click with Ctrl as a plain click. A Mac takes it for a right click, and Ctrl is the key that the user holds
/// to keep the prices open.
fn without_ctrl(event: &NSEvent) -> Option<Retained<NSEvent>> {
    let (kind, flags) = (event.r#type(), event.modifierFlags());
    let is_left = matches!(
        kind,
        NSEventType::LeftMouseDown | NSEventType::LeftMouseUp | NSEventType::LeftMouseDragged
    );
    if !is_left || !flags.contains(NSEventModifierFlags::Control) {
        return None;
    }
    NSEvent::mouseEventWithType_location_modifierFlags_timestamp_windowNumber_context_eventNumber_clickCount_pressure(
        kind,
        event.locationInWindow(),
        flags.difference(NSEventModifierFlags::Control),
        event.timestamp(),
        event.windowNumber(),
        None,
        event.eventNumber(),
        event.clickCount(),
        event.pressure(),
    )
}

/// Above a game that captures the display.
fn top_level() -> isize {
    CGShieldingWindowLevel() as isize + 1
}

/// The transparent window over the game. It takes the keyboard without making this app active, so a full screen game
/// stays on the screen.
pub struct Panel(Retained<OverlayPanel>);

impl HasWindowHandle for Panel {
    fn window_handle(&self) -> Result<WindowHandle<'_>, HandleError> {
        let view = self.0.contentView().ok_or(HandleError::Unavailable)?;
        let handle = AppKitWindowHandle::new(NonNull::from(&*view).cast());
        // SAFETY: the panel keeps its content view as long as `self` lives
        Ok(unsafe { WindowHandle::borrow_raw(RawWindowHandle::AppKit(handle)) })
    }
}

impl Panel {
    pub fn new<T>(_: &EventLoopWindowTarget<T>) -> Self {
        let panel = OverlayPanel::alloc(main_thread());
        let frame = NSRect::new(NSPoint::ZERO, NSSize::new(800.0, 600.0));
        let style = NSWindowStyleMask::Borderless | NSWindowStyleMask::NonactivatingPanel;
        // SAFETY: this is NSWindow's designated initializer with its own argument types
        let panel: Retained<OverlayPanel> = unsafe {
            msg_send![panel, initWithContentRect: frame, styleMask: style,
                backing: NSBackingStoreType::Buffered, defer: false]
        };
        // SAFETY: `Retained` owns the panel, so closing it must not release it once more
        unsafe { panel.setReleasedWhenClosed(false) };
        panel.setLevel(top_level());
        panel.setCollectionBehavior(
            NSWindowCollectionBehavior::CanJoinAllSpaces
                | NSWindowCollectionBehavior::FullScreenAuxiliary
                | NSWindowCollectionBehavior::Stationary
                | NSWindowCollectionBehavior::IgnoresCycle,
        );
        panel.setBackgroundColor(Some(&NSColor::clearColor()));
        panel.setOpaque(false);
        panel.setHasShadow(false);
        panel.setHidesOnDeactivate(false);
        panel.setIgnoresMouseEvents(true);
        panel.setAnimationBehavior(NSWindowAnimationBehavior::None);
        Panel(panel)
    }

    pub fn page_view(&self, builder: WebViewBuilder) -> wry::Result<WebView> {
        builder.build(self)
    }

    pub fn child_view(&self, builder: WebViewBuilder) -> wry::Result<WebView> {
        builder.build_as_child(self)
    }

    /// How many screen units a CSS pixel has.
    pub fn scale(&self) -> f64 {
        1.0
    }

    /// Covers the game, or the main display when the game has no window.
    pub fn cover(&self, area: Option<Rect>) {
        let screens = NSScreen::screens(main_thread());
        let Some(main) = screens.firstObject().map(|screen| screen.frame().size) else { return };
        let whole = Rect { x: 0.0, y: 0.0, width: main.width, height: main.height };
        let area = area.unwrap_or(whole);
        // AppKit counts from the bottom of the main display
        let origin = NSPoint::new(area.x, main.height - area.y - area.height);
        let frame = NSRect::new(origin, NSSize::new(area.width, area.height));
        if self.0.frame() != frame {
            self.0.setFrame_display(frame, true);
        }
    }

    pub fn show(&self) {
        self.0.orderFrontRegardless();
    }

    pub fn hide(&self) {
        self.0.orderOut(None);
    }

    pub fn take_input(&self) {
        self.0.setIgnoresMouseEvents(false);
        self.0.makeKeyAndOrderFront(None);
    }

    /// Lets the mouse through again. With a game, that game also gets the keyboard back.
    pub fn give_up_input(&self, game: Option<Game>) {
        self.0.setIgnoresMouseEvents(true);
        // The game's window becomes key again only when the panel leaves the screen
        self.0.orderOut(None);
        if let Some(app) = game.and_then(Game::app)
            && NSApplication::sharedApplication(main_thread()).isActive()
        {
            app.activateWithOptions(NSApplicationActivationOptions::empty());
        }
    }

    /// Puts a file dialog of the page over the overlay, which it otherwise opens under.
    pub fn raise_dialogs(&self) {
        for window in NSApplication::sharedApplication(main_thread()).windows() {
            if window.isKindOfClass(NSOpenPanel::class()) && window.level() <= top_level() {
                window.setLevel(top_level() + 1);
            }
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Game(i32);

impl Game {
    fn app(self) -> Option<Retained<NSRunningApplication>> {
        NSRunningApplication::runningApplicationWithProcessIdentifier(self.0)
    }

    /// The largest window of the game in points from the top left of the main display.
    pub fn bounds(self) -> Option<Rect> {
        let options =
            CGWindowListOption::OptionOnScreenOnly | CGWindowListOption::ExcludeDesktopElements;
        let list = CGWindowListCopyWindowInfo(options, 0)?;
        // SAFETY: a CFArray of CFDictionary is an NSArray of NSDictionary, and the keys are strings
        let list: Retained<NSArray<NSDictionary<NSString, AnyObject>>> =
            unsafe { Retained::from_raw(CFRetained::into_raw(list).as_ptr().cast())? };
        let number = |value: Retained<AnyObject>| value.downcast::<NSNumber>().ok();
        let windows = list.iter().filter_map(|window| {
            let owner = number(window.objectForKey(&NSString::from_str("kCGWindowOwnerPID"))?)?;
            if owner.as_i32() != self.0 {
                return None;
            }
            let bounds = window.objectForKey(&NSString::from_str("kCGWindowBounds"))?;
            let bounds = bounds.downcast::<NSDictionary>().ok()?;
            let side = |name: &str| {
                let key = NSString::from_str(name);
                bounds.objectForKey(&key).and_then(number).map(|side| side.as_f64())
            };
            let (x, y) = (side("X")?, side("Y")?);
            Some(Rect { x, y, width: side("Width")?, height: side("Height")? })
        });
        windows.max_by(|a, b| (a.width * a.height).total_cmp(&(b.width * b.height)))
    }
}

/// Finds out whether the game is the active program.
#[derive(Default)]
pub struct Finder {
    /// The last program that another way than its name had to tell, and what the answer was.
    asked: Option<(i32, Instant, bool)>,
}

impl Finder {
    pub fn front(&mut self, title: &str) -> Front {
        let Some(app) = NSWorkspace::sharedWorkspace().frontmostApplication() else {
            return Front::Other;
        };
        let pid = app.processIdentifier();
        if pid == std::process::id() as i32 {
            return Front::Own;
        }
        let is_named = |name: Option<Retained<NSString>>, wanted: &str| {
            name.is_some_and(|name| name.to_string() == wanted)
        };
        let is_game = is_named(app.bundleIdentifier(), GAME_BUNDLE)
            || is_named(app.localizedName(), title)
            || self.has_window(pid, title);
        if is_game { Front::Game(Game(pid)) } else { Front::Other }
    }

    /// Finds the Windows game in a compatibility layer, whose program has another name than its window.
    fn has_window(&mut self, pid: i32, title: &str) -> bool {
        if let Some((asked, time, answer)) = self.asked
            && asked == pid
            && time.elapsed() < Duration::from_secs(3)
        {
            return answer;
        }
        let answer = focused_window_title(pid).is_some_and(|name| name == title);
        self.asked = Some((pid, Instant::now(), answer));
        answer
    }
}
