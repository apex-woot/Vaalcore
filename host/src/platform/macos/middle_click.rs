//! Takes middle clicks with modifiers from the game. The system has hotkeys only for keys.

use std::ffi::c_void;
use std::ptr::NonNull;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering::SeqCst};

use objc2_core_foundation::{CFMachPort, CFRetained, CFRunLoop, kCFRunLoopCommonModes};
use objc2_core_graphics::{
    CGEvent, CGEventField, CGEventFlags, CGEventTapLocation, CGEventTapOptions,
    CGEventTapPlacement, CGEventTapProxy, CGEventType,
};
use objc2_foundation::{NSQualityOfService, NSThread};

use crate::keys::Mods;

const MIDDLE_BUTTON: i64 = 2;

/// The connection through which the system asks about each click.
struct Tap(CFRetained<CFMachPort>);

// SAFETY: the system lets any thread turn a tap on and off, and nothing else uses it after its start
unsafe impl Send for Tap {}
// SAFETY: as above
unsafe impl Sync for Tap {}

/// What the tap compares each click with. Every middle click waits for it, so it has no lock.
struct Clicks {
    /// A bit for each set of modifiers whose clicks are hotkeys.
    wanted: AtomicU8,
    /// Whether the game did not get the last press, so it must not get its release.
    has_taken: AtomicBool,
    tap: OnceLock<Tap>,
    on_press: Box<dyn Fn(Mods) + Send + Sync>,
}

impl Clicks {
    fn new(on_press: impl Fn(Mods) + Send + Sync + 'static) -> Self {
        Clicks {
            wanted: AtomicU8::new(0),
            has_taken: AtomicBool::new(false),
            tap: OnceLock::new(),
            on_press: Box::new(on_press),
        }
    }

    /// Returns whether to keep a mouse event from the game.
    fn takes(&self, kind: CGEventType, event: &CGEvent) -> bool {
        let button =
            CGEvent::integer_value_field(Some(event), CGEventField::MouseEventButtonNumber);
        if button != MIDDLE_BUTTON {
            return false;
        }
        match kind {
            CGEventType::OtherMouseDown => {
                let mods = hotkey_mods(CGEvent::flags(Some(event)));
                let taken = mods.filter(|mods| self.wanted.load(SeqCst) & bit(*mods) != 0);
                self.has_taken.store(taken.is_some(), SeqCst);
                if let Some(mods) = taken {
                    (self.on_press)(mods);
                }
                taken.is_some()
            }
            CGEventType::OtherMouseUp => self.has_taken.swap(false, SeqCst),
            _ => false,
        }
    }

    /// Whether the tap must run. After the hotkeys end it still waits for the release of a press that it took.
    fn is_needed(&self) -> bool {
        self.wanted.load(SeqCst) != 0 || self.has_taken.load(SeqCst)
    }

    fn enable_tap(&self, is_on: bool) {
        if let Some(Tap(tap)) = self.tap.get() {
            CGEvent::tap_enable(tap, is_on);
        }
    }

    fn stop_tap_if_idle(&self) {
        if !self.is_needed() {
            self.enable_tap(false);
            // The other thread can want it again since the look above
            if self.is_needed() {
                self.enable_tap(true);
            }
        }
    }
}

fn bit(mods: Mods) -> u8 {
    1 << (u8::from(mods.ctrl) | u8::from(mods.shift) << 1 | u8::from(mods.alt) << 2)
}

/// Returns none when Command is down, which no hotkey has.
fn hotkey_mods(flags: CGEventFlags) -> Option<Mods> {
    let mods = Mods {
        ctrl: flags.contains(CGEventFlags::MaskControl),
        shift: flags.contains(CGEventFlags::MaskShift),
        alt: flags.contains(CGEventFlags::MaskAlternate),
    };
    (!flags.contains(CGEventFlags::MaskCommand)).then_some(mods)
}

/// Returns null for an event that no other program gets.
unsafe extern "C-unwind" fn on_event(
    _proxy: CGEventTapProxy,
    kind: CGEventType,
    event: NonNull<CGEvent>,
    clicks: *mut c_void,
) -> *mut CGEvent {
    // SAFETY: `start` gives the tap a `Clicks` that lives as long as the program
    let clicks = unsafe { &*clicks.cast::<Clicks>() };
    if matches!(kind, CGEventType::TapDisabledByTimeout | CGEventType::TapDisabledByUserInput) {
        // It also comes after this program turned the tap off itself
        if clicks.is_needed() {
            clicks.enable_tap(true);
        }
        return event.as_ptr();
    }
    // SAFETY: the system keeps the event for the time of the call
    let is_taken = clicks.takes(kind, unsafe { event.as_ref() });
    clicks.stop_tap_if_idle();
    if is_taken { std::ptr::null_mut() } else { event.as_ptr() }
}

/// The middle clicks that are hotkeys.
pub struct MiddleClick(&'static Clicks);

impl MiddleClick {
    pub const IS_SUPPORTED: bool = true;

    /// `on_press` runs on another thread and delays the click, so it may only pass the news on.
    pub fn new(on_press: impl Fn(Mods) + Send + Sync + 'static) -> Self {
        MiddleClick(Box::leak(Box::new(Clicks::new(on_press))))
    }

    /// Takes the clicks with these modifiers and no others. Returns false without the Accessibility permission.
    pub fn take(&self, wanted: &[Mods]) -> bool {
        let clicks = self.0;
        clicks.wanted.store(wanted.iter().fold(0, |bits, mods| bits | bit(*mods)), SeqCst);
        if wanted.is_empty() {
            clicks.stop_tap_if_idle();
            return true;
        }
        if clicks.tap.get().is_none() && !start(clicks) {
            return false;
        }
        clicks.enable_tap(true);
        clicks.tap.get().is_some_and(|Tap(tap)| CGEvent::tap_is_enabled(tap))
    }
}

/// Starts the tap on its own thread, so a click does not wait while the main thread is busy.
fn start(clicks: &'static Clicks) -> bool {
    let kinds = [CGEventType::OtherMouseDown, CGEventType::OtherMouseUp];
    // SAFETY: `on_event` is a tap callback, and `clicks` lives as long as the program
    let tap = unsafe {
        CGEvent::tap_create(
            CGEventTapLocation::SessionEventTap,
            CGEventTapPlacement::HeadInsertEventTap,
            CGEventTapOptions::Default,
            kinds.iter().fold(0, |mask, kind| mask | 1 << kind.0),
            Some(on_event),
            std::ptr::from_ref(clicks).cast_mut().cast(),
        )
    };
    let Some(tap) = tap else { return false };
    let _ = clicks.tap.set(Tap(tap));
    std::thread::spawn(|| {
        // The game keeps the processor busy, and each middle click waits for this thread
        NSThread::currentThread().setQualityOfService(NSQualityOfService::UserInteractive);
        if let Some(Tap(tap)) = clicks.tap.get()
            && let Some(source) = CFMachPort::new_run_loop_source(None, Some(tap), 0)
            && let Some(run_loop) = CFRunLoop::current()
        {
            // SAFETY: a constant of the system
            run_loop.add_source(Some(&source), unsafe { kCFRunLoopCommonModes });
            CFRunLoop::run();
        }
    });
    true
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use objc2_core_foundation::CGPoint;
    use objc2_core_graphics::CGMouseButton;

    use super::*;

    const CTRL: CGEventFlags = CGEventFlags::MaskControl;
    const CTRL_MODS: Mods = Mods { ctrl: true, shift: false, alt: false };

    /// Sends made-up events to the callback. No test posts one to the system.
    struct Mouse {
        clicks: Clicks,
        pressed: Arc<Mutex<Vec<Mods>>>,
    }

    impl Mouse {
        fn new(wanted: &[Mods]) -> Self {
            let pressed = Arc::new(Mutex::new(Vec::new()));
            let log = pressed.clone();
            let clicks = Clicks::new(move |mods| log.lock().unwrap().push(mods));
            clicks.wanted.store(wanted.iter().fold(0, |bits, mods| bits | bit(*mods)), SeqCst);
            Mouse { clicks, pressed }
        }

        /// Returns whether the game gets the event as it was.
        fn reaches_game(&self, kind: CGEventType, button: u32, flags: CGEventFlags) -> bool {
            let place = CGPoint::new(10.0, 10.0);
            let event = CGEvent::new_mouse_event(None, kind, place, CGMouseButton(button)).unwrap();
            CGEvent::set_flags(Some(&event), flags);
            let clicks = std::ptr::from_ref(&self.clicks).cast_mut().cast();
            // SAFETY: the callback does not use its proxy, and the rest lives longer than the call
            let given =
                unsafe { on_event(std::ptr::null_mut(), kind, NonNull::from(&*event), clicks) };
            assert!(given.is_null() || std::ptr::eq(given, &*event));
            !given.is_null()
        }

        fn click(&self, flags: CGEventFlags) -> [bool; 2] {
            [CGEventType::OtherMouseDown, CGEventType::OtherMouseUp]
                .map(|kind| self.reaches_game(kind, 2, flags))
        }

        fn pressed(&self) -> Vec<Mods> {
            self.pressed.lock().unwrap().clone()
        }
    }

    #[test]
    fn takes_only_clicks_with_the_exact_modifiers() {
        let ctrl_alt = Mods { ctrl: true, shift: false, alt: true };
        let mouse = Mouse::new(&[CTRL_MODS, ctrl_alt]);
        assert_eq!(mouse.click(CTRL), [false, false]);
        assert_eq!(mouse.click(CTRL | CGEventFlags::MaskAlphaShift), [false, false]);
        assert_eq!(mouse.click(CTRL | CGEventFlags::MaskAlternate), [false, false]);
        assert_eq!(mouse.pressed(), [CTRL_MODS, CTRL_MODS, ctrl_alt]);
        for flags in [
            CGEventFlags::empty(),
            CGEventFlags::MaskAlternate,
            CTRL | CGEventFlags::MaskShift,
            CTRL | CGEventFlags::MaskCommand,
        ] {
            assert_eq!(mouse.click(flags), [true, true], "{flags:?}");
        }
        assert_eq!(mouse.pressed().len(), 3);
    }

    #[test]
    fn leaves_other_buttons_to_the_game() {
        let mouse = Mouse::new(&[CTRL_MODS]);
        for kind in [CGEventType::OtherMouseDown, CGEventType::OtherMouseUp] {
            assert!(mouse.reaches_game(kind, 3, CTRL));
        }
        assert_eq!(mouse.pressed(), []);
    }

    #[test]
    fn takes_the_release_of_each_press_that_it_took() {
        let (down, up) = (CGEventType::OtherMouseDown, CGEventType::OtherMouseUp);
        let mouse = Mouse::new(&[CTRL_MODS]);
        assert!(!mouse.reaches_game(down, 2, CTRL));
        // The item opens the overlay, which ends the hotkeys, and the user lets go of Ctrl first
        mouse.clicks.wanted.store(0, SeqCst);
        assert!(mouse.clicks.is_needed());
        assert!(!mouse.reaches_game(up, 2, CGEventFlags::empty()));
        assert!(!mouse.clicks.is_needed());

        mouse.clicks.wanted.store(bit(CTRL_MODS), SeqCst);
        assert!(mouse.reaches_game(down, 2, CGEventFlags::empty()));
        assert!(mouse.reaches_game(up, 2, CTRL));
    }
}
