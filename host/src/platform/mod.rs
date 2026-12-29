//! What each system does in its own way: windows, pressed keys, and which program is active. Every module here has the
//! same functions and types.

#[cfg(target_os = "linux")]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(windows)]
mod windows;

#[cfg(target_os = "linux")]
pub use linux::*;
#[cfg(target_os = "macos")]
pub use macos::*;
#[cfg(windows)]
pub use windows::*;

/// The program that has the keyboard.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Front {
    Game(Game),
    /// Vaalcore itself, such as its open overlay on Windows and Linux, or a dialog on a Mac.
    Own,
    Other,
}

/// Only a Mac takes middle clicks from the game. `keys::parse_hotkey` accepts none on the other systems.
#[cfg(not(target_os = "macos"))]
pub struct MiddleClick;

#[cfg(not(target_os = "macos"))]
impl MiddleClick {
    pub const IS_SUPPORTED: bool = false;

    pub fn new(_on_press: impl Fn(crate::keys::Mods) + Send + Sync + 'static) -> Self {
        MiddleClick
    }

    pub fn take(&self, wanted: &[crate::keys::Mods]) -> bool {
        wanted.is_empty()
    }
}
