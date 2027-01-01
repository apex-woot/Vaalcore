//! The keys, the mouse and the clipboard.

use std::ptr::{null, null_mut};
use std::sync::Mutex;

use windows_sys::Win32::Foundation::{LPARAM, LRESULT, POINT, WPARAM};
use windows_sys::Win32::System::DataExchange::GetClipboardSequenceNumber;
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetAsyncKeyState, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_EXTENDEDKEY,
    KEYEVENTF_KEYUP, MAPVK_VK_TO_VSC, MapVirtualKeyW, SendInput, VK_CONTROL, VK_DELETE, VK_ESCAPE,
    VK_HOME, VK_LBUTTON, VK_LEFT, VK_LWIN, VK_MENU, VK_RBUTTON, VK_RETURN, VK_RIGHT, VK_SHIFT,
    VK_UP,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CallNextHookEx, GetCursorPos, HC_ACTION, HHOOK, MSLLHOOKSTRUCT, SetCursorPos,
    SetWindowsHookExW, UnhookWindowsHookEx, WH_MOUSE_LL, WHEEL_DELTA, WM_MOUSEWHEEL,
};

use crate::keys::{Key, Mods};
use crate::messages::Point;

/// Returns the virtual key, and whether it is one of the keys that Windows calls extended.
fn key_code(key: Key) -> (u16, bool) {
    match key {
        Key::Ctrl => (VK_CONTROL, false),
        Key::Shift => (VK_SHIFT, false),
        Key::Alt => (VK_MENU, false),
        Key::Cmd => (VK_LWIN, true),
        Key::A => (b'A'.into(), false),
        Key::C => (b'C'.into(), false),
        Key::F => (b'F'.into(), false),
        Key::V => (b'V'.into(), false),
        Key::Enter => (VK_RETURN, false),
        Key::Escape => (VK_ESCAPE, false),
        Key::Home => (VK_HOME, true),
        Key::Delete => (VK_DELETE, true),
        Key::Up => (VK_UP, true),
        Key::Left => (VK_LEFT, true),
        Key::Right => (VK_RIGHT, true),
    }
}

/// Presses or releases one key. Windows itself knows which others are held.
pub fn send_key(key: Key, is_down: bool, _held: &[Key]) {
    let (code, is_extended) = key_code(key);
    let mut flags = if is_down { 0 } else { KEYEVENTF_KEYUP };
    if is_extended {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    // SAFETY: the call reads one input of the given size
    unsafe {
        let scan = MapVirtualKeyW(code.into(), MAPVK_VK_TO_VSC) as u16;
        let ki = KEYBDINPUT { wVk: code, wScan: scan, dwFlags: flags, time: 0, dwExtraInfo: 0 };
        let input = INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki } };
        SendInput(1, &input, size_of::<INPUT>() as i32);
    }
}

fn is_down(key: u16) -> bool {
    // SAFETY: the call takes any key. The highest bit tells that it is down now.
    unsafe { GetAsyncKeyState(key.into()) < 0 }
}

/// Only X11 needs it.
pub fn release_hotkey() {}

pub fn mods() -> Mods {
    Mods { ctrl: is_down(VK_CONTROL), shift: is_down(VK_SHIFT), alt: is_down(VK_MENU) }
}

pub fn is_mouse_pressed() -> bool {
    is_down(VK_LBUTTON) || is_down(VK_RBUTTON)
}

/// The mouse in pixels of the whole desktop.
pub fn cursor() -> Point {
    let mut place = POINT { x: 0, y: 0 };
    // SAFETY: the call writes to this local
    unsafe { GetCursorPos(&mut place) };
    Point { x: place.x.into(), y: place.y.into() }
}

pub fn move_mouse(place: Point) {
    // SAFETY: the call takes only numbers
    unsafe { SetCursorPos(place.x as i32, place.y as i32) };
}

/// A number that grows with each copy, so a copy of the same text shows too.
pub fn clipboard_count() -> Option<i64> {
    // SAFETY: the call has no arguments. It returns 0 without access to the clipboard.
    let count = unsafe { GetClipboardSequenceNumber() };
    (count != 0).then_some(count.into())
}

type OnTurn = Box<dyn Fn(f64) + Send>;

/// Windows calls a plain function for each turn, which finds here what to do.
static ON_TURN: Mutex<Option<OnTurn>> = Mutex::new(None);

/// Calls back for each turn of the mouse wheel, with a positive number for up.
pub struct Wheel(HHOOK);

impl Wheel {
    pub fn new(on_turn: impl Fn(f64) + Send + 'static) -> Self {
        *ON_TURN.lock().unwrap() = Some(Box::new(on_turn));
        Wheel(null_mut())
    }

    pub fn watch(&mut self, is_on: bool) {
        // SAFETY: the hook is a function of this program, and it is removed once
        unsafe {
            if is_on && self.0.is_null() {
                let program = GetModuleHandleW(null());
                self.0 = SetWindowsHookExW(WH_MOUSE_LL, Some(mouse_hook), program, 0);
            } else if !is_on && !self.0.is_null() {
                UnhookWindowsHookEx(self.0);
                self.0 = null_mut();
            }
        }
    }
}

unsafe extern "system" fn mouse_hook(code: i32, message: WPARAM, details: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 && message == WM_MOUSEWHEEL as usize {
        // SAFETY: with this code and message, Windows passes this struct
        let data = unsafe { (*(details as *const MSLLHOOKSTRUCT)).mouseData };
        let turn = f64::from((data >> 16) as i16) / f64::from(WHEEL_DELTA);
        if let Ok(on_turn) = ON_TURN.lock()
            && let Some(on_turn) = on_turn.as_ref()
        {
            on_turn(turn);
        }
    }
    // SAFETY: these are the arguments of this call
    unsafe { CallNextHookEx(null_mut(), code, message, details) }
}
