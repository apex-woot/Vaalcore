//! The setting that starts the app with the game. At login the system starts this program as a watcher, which has no
//! window and no page, and starts the app itself each time the game starts.

use std::io;
use std::process::{Child, Command, Stdio};
use std::thread::sleep;
use std::time::Duration;

use crate::{files, platform};

pub const WATCH: &str = "--wait-for-game";
const LOOK_TIME: Duration = Duration::from_secs(3);

/// Turns the start with the game on or off. The entry of the system gets the current path of the program each time, for
/// a user who moved it.
pub fn set(is_on: bool) -> io::Result<()> {
    let program = std::env::current_exe()?;
    platform::set_login_entry(is_on.then_some(&*program.to_string_lossy()))?;
    // The watcher of this login: one that runs holds the lock, and ends by itself when the entry is gone
    if is_on && files::lock("watch.lock").is_some() {
        start(Command::new(program).arg(WATCH))?;
    }
    Ok(())
}

pub fn watch() {
    let Some(_lock) = files::lock("watch.lock") else { return };
    let mut was_running = false;
    let mut app: Option<Child> = None;
    while platform::has_login_entry() {
        let is_running = platform::is_game_running();
        if is_running && !was_running {
            // An app that already runs makes the new one end at once
            app = start(&mut platform::app_command()).ok();
        }
        was_running = is_running;
        let _ = app.as_mut().map(Child::try_wait); // lets the system forget a program that ended
        sleep(LOOK_TIME);
    }
}

fn start(command: &mut Command) -> io::Result<Child> {
    command.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn()
}
