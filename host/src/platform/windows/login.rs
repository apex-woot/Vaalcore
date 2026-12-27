//! What starts at login, and whether the game runs.

use std::process::Command;
use std::ptr::{null, null_mut};
use std::{env, io};

use windows_sys::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_SUCCESS};
use windows_sys::Win32::System::Registry::{
    HKEY_CURRENT_USER, REG_SZ, RRF_RT_REG_SZ, RegDeleteKeyValueW, RegGetValueW, RegSetKeyValueW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::FindWindowW;
use windows_sys::w;

use crate::autostart::WATCH;

const KEY: *const u16 = w!(r"Software\Microsoft\Windows\CurrentVersion\Run");
const NAME: *const u16 = w!("Vaalcore");

/// Makes Windows start the watcher of a program at login, or no longer.
pub fn set_login_entry(program: Option<&str>) -> io::Result<()> {
    let result = if let Some(program) = program {
        let line: Vec<u16> = format!("\"{program}\" {WATCH}").encode_utf16().chain([0]).collect();
        let size = size_of_val(&*line) as u32;
        // SAFETY: the texts end with a zero and live through the call, which gets the size of the value in bytes
        unsafe { RegSetKeyValueW(HKEY_CURRENT_USER, KEY, NAME, REG_SZ, line.as_ptr().cast(), size) }
    } else {
        // SAFETY: both texts end with a zero
        unsafe { RegDeleteKeyValueW(HKEY_CURRENT_USER, KEY, NAME) }
    };
    match result {
        ERROR_SUCCESS => Ok(()),
        ERROR_FILE_NOT_FOUND if program.is_none() => Ok(()),
        error => Err(io::Error::from_raw_os_error(error as i32)),
    }
}

pub fn has_login_entry() -> bool {
    // SAFETY: both texts end with a zero, and the call writes nothing to an empty address
    let result = unsafe {
        let (kind, value, size) = (null_mut(), null_mut(), null_mut());
        RegGetValueW(HKEY_CURRENT_USER, KEY, NAME, RRF_RT_REG_SZ, kind, value, size)
    };
    result == ERROR_SUCCESS
}

pub fn app_command() -> Command {
    Command::new(env::current_exe().unwrap_or_default())
}

// ponytail: the usual title, not one that the user changed in the settings
pub fn is_game_running() -> bool {
    // SAFETY: the title ends with a zero
    unsafe { !FindWindowW(null(), w!("Path of Exile 2")).is_null() }
}
