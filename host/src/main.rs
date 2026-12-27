//! The host of Kalandra's page: a small native program instead of Electron.

// Windows otherwise opens a console beside the program
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod app;
mod client_log;
mod files;
mod game_input;
mod hotkeys;
mod keys;
mod menu;
mod messages;
mod overlay;
mod page;
mod platform;
mod proxy;
mod tracker;
mod views;
mod worker;

use std::fs::{File, TryLockError};
use std::time::Instant;

use tao::event::{Event, StartCause};
use tao::event_loop::{ControlFlow, EventLoopBuilder};

fn main() {
    let _ = std::fs::create_dir_all(files::data_folder());
    // Two programs would write over each other's settings
    let lock = File::create(files::data_folder().join("host.lock"));
    if let Ok(Err(TryLockError::WouldBlock)) = lock.as_ref().map(File::try_lock) {
        eprintln!("Kalandra already runs");
        return;
    }
    platform::prepare();
    #[allow(unused_mut, reason = "only a Mac sets the policy")]
    let mut events = EventLoopBuilder::<app::HostEvent>::with_user_event().build();
    #[cfg(target_os = "macos")]
    {
        use tao::platform::macos::{ActivationPolicy, EventLoopExtMacOS};
        events.set_activation_policy(ActivationPolicy::Accessory);
        // A start during the game must not take it off the screen
        events.set_activate_ignoring_other_apps(false);
        platform::add_edit_menu();
    }
    let proxy = events.create_proxy();
    let mut app = None;
    events.run(move |event, target, flow| {
        let _ = &lock; // held until the program ends
        match event {
            Event::NewEvents(StartCause::Init) => match app::App::new(target, proxy.clone()) {
                Ok(started) => app = Some(started),
                Err(error) => {
                    eprintln!("Kalandra cannot start: {error}");
                    *flow = ControlFlow::ExitWithCode(1);
                    return;
                }
            },
            Event::UserEvent(event) => {
                if let Some(app) = &mut app {
                    app.handle(event);
                }
            }
            _ => {}
        }
        let Some(app) = &mut app else { return };
        *flow = if app.has_quit() {
            ControlFlow::Exit
        } else {
            ControlFlow::WaitUntil(app.tick(Instant::now()))
        };
    });
}
