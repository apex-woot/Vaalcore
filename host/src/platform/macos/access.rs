//! What macOS lets this app do, and what the app asks of macOS.

use std::ffi::c_void;
use std::process::Command;
use std::ptr::NonNull;

use objc2::rc::Retained;
use objc2::runtime::{AnyObject, NSObjectProtocol};
use objc2_app_kit::{NSPasteboard, NSPasteboardAccessBehavior};
use objc2_core_foundation::{CFRetained, CFType};
use objc2_foundation::{NSDate, NSDateFormatter, NSDictionary, NSNumber, NSString};

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXIsProcessTrustedWithOptions(options: *const c_void) -> u8;
    fn AXUIElementCreateApplication(pid: i32) -> Option<NonNull<CFType>>;
    fn AXUIElementSetMessagingTimeout(element: &CFType, seconds: f32) -> i32;
    fn AXUIElementCopyAttributeValue(
        element: &CFType,
        attribute: &NSString,
        value: *mut Option<NonNull<CFType>>,
    ) -> i32;
}

fn attribute(element: &CFType, name: &str) -> Option<CFRetained<CFType>> {
    let mut value = None;
    // SAFETY: NSString is a CFString, and a value that the function returns belongs to the caller
    unsafe {
        AXUIElementCopyAttributeValue(element, &NSString::from_str(name), &mut value);
        value.map(|value| CFRetained::from_raw(value))
    }
}

pub(super) fn focused_window_title(pid: i32) -> Option<String> {
    // SAFETY: a function with Create in its name gives its result to the caller
    let app = unsafe {
        let app = CFRetained::from_raw(AXUIElementCreateApplication(pid)?);
        // A program that hangs must not hang this one
        AXUIElementSetMessagingTimeout(&app, 0.2);
        app
    };
    let title = attribute(&*attribute(&app, "AXFocusedWindow")?, "AXTitle")?;
    // SAFETY: every CFType is an object, whose class `downcast` checks
    let title: Retained<AnyObject> =
        unsafe { Retained::from_raw(CFRetained::into_raw(title).as_ptr().cast())? };
    title.downcast::<NSString>().ok().map(|title| title.to_string())
}

/// Whether macOS lets this app press keys. The first look can show the system's question.
pub fn can_press_keys(asks: bool) -> bool {
    let key = NSString::from_str("AXTrustedCheckOptionPrompt");
    let options = NSDictionary::from_slices(&[&*key], &[&*NSNumber::new_bool(asks)]);
    // SAFETY: an NSDictionary is a CFDictionary
    unsafe { AXIsProcessTrustedWithOptions(Retained::as_ptr(&options).cast()) != 0 }
}

/// The time of day, for the log.
pub fn clock() -> String {
    let format = NSDateFormatter::new();
    format.setDateFormat(Some(&NSString::from_str("HH:mm:ss")));
    format.stringFromDate(&NSDate::now()).to_string()
}

/// Whether macOS asks the user, or refuses, each time this app reads what the game copied.
pub fn is_paste_guarded() -> bool {
    let board = NSPasteboard::generalPasteboard();
    // Only macOS 15.4 and later have it
    board.respondsToSelector(objc2::sel!(accessBehavior))
        && matches!(
            board.accessBehavior(),
            NSPasteboardAccessBehavior::Ask | NSPasteboardAccessBehavior::AlwaysDeny
        )
}

pub const PERMISSION_PAGE: &str =
    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";

/// Opens a web address or a folder in the program that the user has for it.
pub fn open(target: &str) {
    let child = Command::new("/usr/bin/open").arg(target).spawn(); // if it fails, the user sees that nothing opens
    std::thread::spawn(move || child.map(|mut child| child.wait())); // or it stays as a zombie
}

#[cfg(test)]
mod tests {
    use std::process::Command;
    use std::time::Duration;

    fn has_zombie() -> bool {
        let list = Command::new("/bin/ps").args(["-axo", "ppid=,stat="]).output().unwrap();
        let parent = std::process::id().to_string();
        String::from_utf8_lossy(&list.stdout).lines().any(|line| {
            let mut columns = line.split_whitespace();
            columns.next() == Some(&parent) && columns.next().unwrap().starts_with('Z')
        })
    }

    #[test]
    fn leaves_no_zombie() {
        super::open("/no/such/folder"); // opens nothing
        std::thread::sleep(Duration::from_secs(1));
        // Another test can have one for a moment
        assert!((0..20).any(|_| {
            std::thread::sleep(Duration::from_millis(50));
            !has_zombie()
        }));
    }
}
