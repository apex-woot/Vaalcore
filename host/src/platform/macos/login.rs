//! What starts at login, and whether the game runs.

use std::path::{Path, PathBuf};
use std::process::Command;
use std::{env, fs, io};

use objc2::rc::autoreleasepool;
use objc2_app_kit::NSRunningApplication;
use objc2_foundation::NSString;

use super::GAME_BUNDLE;
use crate::autostart::WATCH;

const NAME: &str = "io.github.apex-woot.vaalcore";

fn entry() -> PathBuf {
    let home = PathBuf::from(env::var_os("HOME").unwrap_or_default());
    home.join("Library/LaunchAgents").join(format!("{NAME}.plist"))
}

/// Makes macOS start the watcher of a program at login, or no longer.
pub fn set_login_entry(program: Option<&str>) -> io::Result<()> {
    let entry = entry();
    let Some(program) = program else {
        return if entry.exists() { fs::remove_file(entry) } else { Ok(()) };
    };
    let program = program.replace('&', "&amp;").replace('<', "&lt;");
    let text = format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>{NAME}</string>
  <key>AssociatedBundleIdentifiers</key><string>{NAME}</string>
  <key>ProgramArguments</key><array><string>{program}</string><string>{WATCH}</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
"#
    );
    // macOS tells the user about each change of the file
    if fs::read_to_string(&entry).is_ok_and(|old| old == text) {
        return Ok(());
    }
    fs::create_dir_all(entry.with_file_name(""))?;
    fs::write(entry, text)
}

pub fn has_login_entry() -> bool {
    entry().exists()
}

/// Starts the app as the user does, so that its permissions are its own. `-g` leaves the game in front.
pub fn app_command() -> Command {
    let program = env::current_exe().unwrap_or_default();
    match program.ancestors().find(|place| place.extension() == Some("app".as_ref())) {
        Some(bundle) => {
            let mut command = Command::new("/usr/bin/open");
            // Without `-n`, macOS takes the watcher for the app
            command.args([Path::new("-n"), Path::new("-g"), bundle]);
            command
        }
        None => Command::new(program),
    }
}

// ponytail: only the Mac client, since a compatibility layer gives the Windows game another name
pub fn is_game_running() -> bool {
    autoreleasepool(|_| {
        let game = NSString::from_str(GAME_BUNDLE);
        !NSRunningApplication::runningApplicationsWithBundleIdentifier(&game).is_empty()
    })
}
