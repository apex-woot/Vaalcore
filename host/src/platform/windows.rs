mod input;
mod login;

use std::os::windows::ffi::OsStrExt;
use std::ptr::{null, null_mut};

use tao::event_loop::EventLoopWindowTarget;
use tao::platform::windows::{WindowBuilderExtWindows, WindowExtWindows};
use tao::window::{Window, WindowBuilder};
use windows_sys::Win32::Foundation::{HWND, POINT, RECT, SYSTEMTIME};
use windows_sys::Win32::Graphics::Gdi::ClientToScreen;
use windows_sys::Win32::System::SystemInformation::GetLocalTime;
use windows_sys::Win32::UI::Shell::ShellExecuteW;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GWL_EXSTYLE, GetClientRect, GetForegroundWindow, GetWindowLongPtrW, GetWindowTextW,
    GetWindowThreadProcessId, HWND_TOPMOST, IsIconic, IsWindow, SW_HIDE, SW_SHOWNOACTIVATE,
    SW_SHOWNORMAL, SWP_NOACTIVATE, SetForegroundWindow, SetWindowLongPtrW, SetWindowPos,
    ShowWindow, WS_EX_LAYERED, WS_EX_TRANSPARENT,
};
use wry::{WebView, WebViewBuilder};

use super::Front;
use crate::keys::Key;
use crate::messages::Rect;

pub use input::*;
pub use login::*;

pub const PERMISSION_PAGE: &str = "";

pub fn prepare() {}

/// Windows needs no permission to press keys, unless the game runs as administrator and Vaalcore does not.
pub fn can_press_keys(_asks: bool) -> bool {
    true
}

pub fn is_paste_guarded() -> bool {
    false
}

pub fn clock() -> String {
    // SAFETY: SYSTEMTIME is only numbers, which the call fills in
    let now = unsafe {
        let mut now: SYSTEMTIME = std::mem::zeroed();
        GetLocalTime(&mut now);
        now
    };
    format!("{:02}:{:02}:{:02}", now.wHour, now.wMinute, now.wSecond)
}

/// Opens a web address or a folder in the program that the user has for it.
pub fn open(target: &str) {
    let wide =
        |text: &str| -> Vec<u16> { std::ffi::OsStr::new(text).encode_wide().chain([0]).collect() };
    let (verb, target) = (wide("open"), wide(target));
    // SAFETY: both texts end with a zero and live through the call
    unsafe {
        ShellExecuteW(null_mut(), verb.as_ptr(), target.as_ptr(), null(), null(), SW_SHOWNORMAL);
    }
}

/// The transparent window over the game.
pub struct Panel(Window);

impl Panel {
    pub fn new<T>(target: &EventLoopWindowTarget<T>) -> Self {
        let window = WindowBuilder::new()
            .with_title("Vaalcore")
            .with_transparent(true)
            .with_decorations(false)
            .with_undecorated_shadow(false)
            .with_resizable(false)
            .with_always_on_top(true)
            .with_skip_taskbar(true)
            .with_visible(false)
            .with_focused(false)
            .build(target)
            .expect("Windows gives the program a window");
        let _ = window.set_ignore_cursor_events(true);
        Panel(window)
    }

    pub fn page_view(&self, builder: WebViewBuilder) -> wry::Result<WebView> {
        builder.build(&self.0)
    }

    pub fn child_view(&self, builder: WebViewBuilder) -> wry::Result<WebView> {
        builder.build_as_child(&self.0)
    }

    /// How many screen units a CSS pixel has.
    pub fn scale(&self) -> f64 {
        self.0.scale_factor()
    }

    fn id(&self) -> HWND {
        self.0.hwnd() as HWND
    }

    /// Covers the game, or the main display when the game has no window.
    pub fn cover(&self, area: Option<Rect>) {
        let whole = || {
            let size = self.0.primary_monitor()?.size();
            Some(Rect { x: 0.0, y: 0.0, width: size.width.into(), height: size.height.into() })
        };
        let Some(area) = area.or_else(whole) else { return };
        let (x, y) = (area.x as i32, area.y as i32);
        let (width, height) = (area.width as i32, area.height as i32);
        // SAFETY: the window lives as long as `self`
        unsafe { SetWindowPos(self.id(), HWND_TOPMOST, x, y, width, height, SWP_NOACTIVATE) };
    }

    // From here on tao must not change the window: it cannot show one without activating it, and each of its other
    // changes hides a window that it did not show itself

    pub fn show(&self) {
        // SAFETY: the window lives as long as `self`
        unsafe { ShowWindow(self.id(), SW_SHOWNOACTIVATE) };
    }

    pub fn hide(&self) {
        // SAFETY: the window lives as long as `self`
        unsafe { ShowWindow(self.id(), SW_HIDE) };
    }

    fn let_mouse_through(&self, is_on: bool) {
        let flags = (WS_EX_TRANSPARENT | WS_EX_LAYERED) as isize;
        // SAFETY: the window lives as long as `self`, and these flags have no pointers
        unsafe {
            let style = GetWindowLongPtrW(self.id(), GWL_EXSTYLE);
            let style = if is_on { style | flags } else { style & !flags };
            SetWindowLongPtrW(self.id(), GWL_EXSTYLE, style);
        }
    }

    pub fn take_input(&self) {
        self.let_mouse_through(false);
        activate(self.id());
    }

    /// Lets the mouse through again. With a game, that game also gets the keyboard back.
    pub fn give_up_input(&self, game: Option<Game>) {
        self.let_mouse_through(true);
        if let Some(Game(window)) = game {
            activate(window as HWND);
        }
        self.hide();
    }

    pub fn raise_dialogs(&self) {}
}

/// Gives a window the keyboard.
fn activate(window: HWND) {
    // SAFETY: a window that is gone only makes the call fail
    let is_active = || unsafe { SetForegroundWindow(window) != 0 };
    if !is_active() {
        // Windows allows it only to the program that got the last key press
        send_key(Key::Alt, true, &[]);
        send_key(Key::Alt, false, &[]);
        is_active();
    }
}

/// The game's window. It is a number here, since a pointer cannot go to another thread.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Game(isize);

impl Game {
    /// The inside of the game's window in pixels.
    pub fn bounds(self) -> Option<Rect> {
        let window = self.0 as HWND;
        // SAFETY: the calls write to these two locals, and fail for a window that is gone
        unsafe {
            let mut inside: RECT = std::mem::zeroed();
            let mut corner: POINT = std::mem::zeroed();
            let is_there = IsWindow(window) != 0
                && IsIconic(window) == 0
                && GetClientRect(window, &mut inside) != 0
                && ClientToScreen(window, &mut corner) != 0;
            is_there.then(|| Rect {
                x: corner.x.into(),
                y: corner.y.into(),
                width: inside.right.into(),
                height: inside.bottom.into(),
            })
        }
    }
}

/// Finds out whether the game is the active program.
#[derive(Default)]
pub struct Finder {}

impl Finder {
    pub fn front(&mut self, title: &str) -> Front {
        let mut text = [0; 256];
        let mut process = 0;
        // SAFETY: the calls write to these locals, whose size they get
        let (window, length) = unsafe {
            let window = GetForegroundWindow();
            GetWindowThreadProcessId(window, &mut process);
            // Of a window of another program this reads a copy that Windows keeps, so it cannot hang
            (window, GetWindowTextW(window, text.as_mut_ptr(), text.len() as i32))
        };
        if process == std::process::id() {
            Front::Own
        } else if String::from_utf16_lossy(&text[..length.max(0) as usize]) == title {
            Front::Game(Game(window as isize))
        } else {
            Front::Other
        }
    }
}
