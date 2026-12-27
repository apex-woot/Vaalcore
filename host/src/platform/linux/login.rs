//! What starts at login, and whether the game runs.

use std::path::PathBuf;
use std::process::Command;
use std::{env, fs, io};

use x11rb::protocol::xproto::{AtomEnum, ConnectionExt as _};

use super::Server;
use crate::autostart::WATCH;

fn entry() -> PathBuf {
    let settings = env::var_os("XDG_CONFIG_HOME").map(PathBuf::from);
    let home = || PathBuf::from(env::var_os("HOME").unwrap_or_default()).join(".config");
    settings.unwrap_or_else(home).join("autostart/vaalcore.desktop")
}

/// Makes the desktop start the watcher of a program at login, or no longer.
pub fn set_login_entry(program: Option<&str>) -> io::Result<()> {
    let entry = entry();
    let Some(program) = program else {
        return if entry.exists() { fs::remove_file(entry) } else { Ok(()) };
    };
    // The format has its own meaning for these characters, even in quotes
    let program = program.replace('%', "%%").replace('\\', r"\\\\").replace('"', r#"\\""#);
    let program = program.replace('$', r"\\$").replace('`', r"\\`");
    fs::create_dir_all(entry.with_file_name(""))?;
    fs::write(
        entry,
        format!("[Desktop Entry]\nType=Application\nName=Vaalcore\nExec=\"{program}\" {WATCH}\n"),
    )
}

pub fn has_login_entry() -> bool {
    entry().exists()
}

pub fn app_command() -> Command {
    Command::new(env::current_exe().unwrap_or_default())
}

// ponytail: the usual title, not one that the user changed in the settings
pub fn is_game_running() -> bool {
    // A new connection each time, since the X server can start after the watcher
    let Ok(server) = Server::connect() else { return false };
    let windows = || {
        let list = server.connection.intern_atom(false, b"_NET_CLIENT_LIST").ok()?.reply().ok()?;
        let kind = AtomEnum::WINDOW;
        let request =
            server.connection.get_property(false, server.root, list.atom, kind, 0, 4096).ok()?;
        Some(request.reply().ok()?.value32()?.collect::<Vec<_>>())
    };
    let titles =
        windows().unwrap_or_default().into_iter().filter_map(|window| server.title(window));
    titles.into_iter().any(|title| title == "Path of Exile 2")
}
