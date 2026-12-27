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
    /// Kalandra itself, such as its open overlay on Windows and Linux, or a dialog on a Mac.
    Own,
    Other,
}
