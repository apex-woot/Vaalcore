//! Connects the page, the overlay, the hotkeys and the game.

use std::collections::VecDeque;
use std::error::Error;
use std::path::PathBuf;
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde::Deserialize;
use serde_json::{Value, json};
use tao::event_loop::{EventLoopProxy, EventLoopWindowTarget};

use crate::client_log::LogFollower;
use crate::game_input::CopyOptions;
use crate::hotkeys::{Hotkeys, Pressed};
use crate::keys::{self, Key, Mods, Unregistered};
use crate::menu::{self, TrayMenu};
use crate::messages::{Action, HostConfig, Point, Rect, Shortcut};
use crate::overlay::Overlay;
use crate::page::{Need, Page};
use crate::platform::{self, Panel, Wheel};
use crate::tracker::{Step, Tracker};
use crate::views::{BrowserEvent, PageMessage, Views};
use crate::worker::Worker;
use crate::{autostart, files, game_input, proxy};

/// How often the host looks at the active program and the Alt key.
const LOOK_TIME: Duration = Duration::from_millis(100);
/// How often it looks for the game while another program is active.
const IDLE_LOOK_TIME: Duration = Duration::from_millis(300);
/// How often it looks at the mouse while the price check window is shown.
const TRACK_TIME: Duration = Duration::from_millis(16);
const LOG_TIME: Duration = Duration::from_millis(300);
const PERMISSION_TIME: Duration = Duration::from_secs(1);
const MAX_HISTORY: usize = 1000;

pub enum HostEvent {
    Page(String),
    Browser(BrowserEvent),
    Need(Need),
    Hotkey(Pressed),
    Menu(String),
    Wheel(f64),
    Item(Copied),
}

/// What the game's copy keys gave.
pub struct Copied {
    target: String,
    opens: bool,
    place: Point,
    text: Option<String>,
}

/// Whether a time has come, which it then moves on.
fn is_due(next: &mut Instant, now: Instant, pause: Duration) -> bool {
    let is_due = *next <= now;
    if is_due {
        *next = now + pause;
    }
    is_due
}

pub struct App {
    overlay: Overlay,
    page: Arc<Page>,
    proxy: EventLoopProxy<HostEvent>,
    menu: TrayMenu,
    hotkeys: Hotkeys,
    wheel: Wheel,
    worker: Worker,
    tracker: Option<Tracker>,
    config: Option<HostConfig>,
    show_mods: Mods,
    /// Whether the hotkeys and the mouse wheel are taken from the game.
    takes_keys: bool,
    client_log: LogFollower,
    history: VecDeque<String>,
    has_attached: bool,
    needs_permission: bool,
    has_quit: bool,
    next_look: Instant,
    next_log: Instant,
    next_permission: Instant,
}

impl App {
    pub fn new(
        target: &EventLoopWindowTarget<HostEvent>,
        proxy: EventLoopProxy<HostEvent>,
    ) -> Result<Self, Box<dyn Error>> {
        // The proxy may not be shared between threads, only sent to one
        let shared = Arc::new(Mutex::new(proxy.clone()));
        let sender = move || {
            let shared = shared.clone();
            move |event| {
                let _ = shared.lock().map(|proxy| proxy.send_event(event));
            }
        };
        let (ask, press, choose, turn) = (sender(), sender(), sender(), sender());
        let page = Page::new(files::page_folder(), &files::data_folder(), move |need| {
            ask(HostEvent::Need(need));
        });
        let page = Arc::new(page);
        let menu = TrayMenu::new(move |id| choose(HostEvent::Menu(id)))?;
        let hotkeys = Hotkeys::new(move |pressed| press(HostEvent::Hotkey(pressed)))?;
        let panel = Panel::new(target);
        let views = Views::new(&panel, page.clone(), proxy.clone())?;
        let now = Instant::now();
        let mut app = App {
            overlay: Overlay::new(panel, views),
            page,
            proxy,
            menu,
            hotkeys,
            wheel: Wheel::new(move |turn_by| turn(HostEvent::Wheel(turn_by))),
            worker: Worker::new(),
            tracker: None,
            config: None,
            show_mods: Mods::ALT,
            takes_keys: false,
            client_log: LogFollower::default(),
            history: VecDeque::new(),
            has_attached: false,
            needs_permission: !platform::can_press_keys(true),
            has_quit: false,
            next_look: now,
            next_log: now,
            next_permission: now,
        };
        let system = format!("{} {}", std::env::consts::OS, std::env::consts::ARCH);
        app.log(&format!("info {system} / v{}", env!("CARGO_PKG_VERSION")));
        if app.needs_permission {
            app.menu.set_needs_permission(true);
            app.log("warn [App] Vaalcore cannot copy items until it is on in System Settings, Privacy & Security, Accessibility");
        }
        if platform::is_paste_guarded() {
            app.log("warn [App] macOS asks before each paste. Allow Vaalcore in System Settings, Privacy & Security, Paste from Other Apps");
        }
        Ok(app)
    }

    pub fn has_quit(&self) -> bool {
        self.has_quit
    }

    /// Ends what does not end with this program.
    pub fn end(&self) {
        self.page.close_assistant();
    }

    /// Does what is due and returns when to call again.
    pub fn tick(&mut self, now: Instant) -> Instant {
        if self.tracker.is_some() {
            self.follow_mouse();
        }
        let look_time = if self.overlay.is_game_active() { LOOK_TIME } else { IDLE_LOOK_TIME };
        if is_due(&mut self.next_look, now, look_time) {
            if self.overlay.look() {
                self.announce_game();
            }
            self.overlay.views.check_load();
        }
        if is_due(&mut self.next_log, now, LOG_TIME) {
            let (area, lines) = self.client_log.read();
            if let Some(line) = area {
                self.send("MAIN->CLIENT::last-area", json!({ "line": line }));
            }
            if !lines.is_empty() {
                self.send("MAIN->CLIENT::game-log", json!({ "lines": lines }));
            }
        }
        if self.needs_permission && is_due(&mut self.next_permission, now, PERMISSION_TIME) {
            self.needs_permission = !platform::can_press_keys(false);
            if !self.needs_permission {
                self.menu.set_needs_permission(false);
                self.log("info [App] Accessibility is on");
            }
        }
        self.update_input();
        let next = self.next_look.min(self.next_log);
        if self.tracker.is_some() { next.min(now + TRACK_TIME) } else { next }
    }

    pub fn handle(&mut self, event: HostEvent) {
        match event {
            HostEvent::Page(text) => match serde_json::from_str(&text) {
                Ok(message) => self.page_message(message),
                Err(error) => self.log(&format!("warn [Page] Ignored a message: {error}")),
            },
            HostEvent::Browser(BrowserEvent::Close) => self.overlay.close(),
            HostEvent::Browser(event) => {
                self.overlay.views.browser_event(&self.overlay.panel, event);
            }
            HostEvent::Need(Need::Log(message)) => self.log(&message),
            HostEvent::Need(Need::Cookies { url, reply }) => {
                let _ = reply.send(self.overlay.views.cookies(&url));
            }
            HostEvent::Need(Need::StoreCookies { host, lines }) => {
                self.overlay.views.store_cookies(&host, &lines);
            }
            HostEvent::Hotkey(pressed) => {
                if let Some(shortcut) = self.hotkeys.get(pressed) {
                    self.run(shortcut.clone());
                }
            }
            HostEvent::Menu(id) => self.choose(&id),
            HostEvent::Wheel(turn) => self.scroll_stash(turn),
            HostEvent::Item(copied) => self.item_copied(copied),
        }
    }

    fn choose(&mut self, id: &str) {
        match id {
            menu::OPEN => self.overlay.open(),
            menu::SETTINGS => {
                self.overlay.open();
                self.send("MAIN->OVERLAY::open-settings", Value::Null);
            }
            menu::BOOST => match Command::new(files::boost_launcher()).spawn() {
                // It shows its own errors. Without the wait it stays as a zombie.
                Ok(mut launcher) => drop(std::thread::spawn(move || launcher.wait())),
                Err(error) => self.log(&format!("error [App] Boost did not start: {error}")),
            },
            menu::COPY_LOG => {
                game_input::write_clipboard(&self.log_text()).unwrap_or_else(self.log_failure());
            }
            menu::FOLDER => {
                let folder = files::data_folder();
                let _ = std::fs::create_dir_all(&folder); // the system then says that it is missing
                platform::open(&folder.to_string_lossy());
            }
            menu::PERMISSION => platform::open(platform::PERMISSION_PAGE),
            menu::QUIT => self.has_quit = true,
            _ => {}
        }
    }

    fn send(&self, name: &str, payload: Value) {
        self.overlay.views.send(name, payload);
    }

    fn log(&mut self, message: &str) {
        let entry = format!("[{}] {message}\n", platform::clock());
        eprint!("{entry}");
        self.send("MAIN->CLIENT::log-entry", json!({ "message": entry }));
        self.history.push_back(entry);
        if self.history.len() > MAX_HISTORY {
            self.history.pop_front();
        }
    }

    /// Tells the page once that it is over the game, after both have started.
    fn announce_game(&mut self) {
        if !self.has_attached && self.config.is_some() && self.overlay.is_game_active() {
            self.has_attached = true;
            self.overlay.show_notice();
            self.send("MAIN->OVERLAY::overlay-attached", Value::Null);
        }
    }

    /// Takes hotkeys and the mouse wheel only while the game has the input.
    fn update_input(&mut self) {
        let takes_keys = self.overlay.game_has_input();
        self.worker.allow(takes_keys);
        if takes_keys == self.takes_keys {
            return;
        }
        if !takes_keys {
            return self.stop_input();
        }
        self.takes_keys = true;
        if let Some(refused) = self.hotkeys.register() {
            refused.iter().for_each(|entry| self.log_unregistered(entry));
            self.send_unregistered();
        }
        self.wheel.watch(self.config.as_ref().is_some_and(|config| config.stash_scroll));
    }

    fn stop_input(&mut self) {
        if std::mem::take(&mut self.takes_keys) {
            self.hotkeys.unregister();
            self.wheel.watch(false);
        }
    }

    fn log_unregistered(&mut self, entry: &Unregistered) {
        let Unregistered { shortcut, reason } = entry;
        self.log(&format!("error [Hotkeys] {shortcut} is not registered: {reason}"));
    }

    fn send_unregistered(&self) {
        let all: Vec<_> = self.hotkeys.unregistered().collect();
        self.send("MAIN->CLIENT::unregistered-hotkeys", json!({ "hotkeys": all }));
    }

    /// The mouse in CSS pixels of the screen, as the page counts.
    fn cursor(&self) -> Point {
        let scale = self.overlay.panel.scale();
        let place = platform::cursor();
        Point { x: place.x / scale, y: place.y / scale }
    }

    fn follow_mouse(&mut self) {
        let place = self.cursor();
        let (mods, is_pressed) = (platform::mods(), platform::is_mouse_pressed());
        let is_open = self.overlay.is_open();
        let Some(tracker) = &mut self.tracker else { return };
        let step = tracker.look(place, mods, is_pressed, is_open);
        if matches!(step, Step::Hide | Step::Pin | Step::Close) {
            self.tracker = None;
        }
        match step {
            Step::Nothing => {}
            Step::Hide => self.send("MAIN->OVERLAY::hide-exclusive-widget", Value::Null),
            Step::Open | Step::Pin => self.overlay.open(),
            Step::Close => self.overlay.close(),
        }
    }

    fn log_text(&self) -> String {
        self.history.iter().map(String::as_str).collect()
    }

    fn page_message(&mut self, message: PageMessage) {
        match message {
            PageMessage::Open => {
                self.overlay.views.connect();
                let history = self.log_text();
                self.send("MAIN->CLIENT::log-entry", json!({ "message": history }));
                self.overlay.send_focus();
            }
            PageMessage::Event { text } => {
                let event: Value = serde_json::from_str(&text).unwrap_or_default();
                let name = event["name"].as_str().unwrap_or_default().to_owned();
                if let Err(error) = self.page_event(&name, &event["payload"]) {
                    self.log(&format!("error [App] Cannot read {name}: {error}"));
                }
            }
            PageMessage::BrowserOpen { url } if proxy::is_trade_site(&url) => {
                let overlay = &mut self.overlay;
                if let Err(error) = overlay.views.open_in_browser(&overlay.panel, &url) {
                    self.log(&format!(
                        "error [Browser] The built-in browser did not open: {error}"
                    ));
                }
            }
            PageMessage::BrowserOpen { .. } => {
                self.log(
                    "warn [Page] Blocked a web view that opens an address outside the trade sites",
                );
            }
            PageMessage::BrowserPlace { place } => self.overlay.views.place_browser(place),
            PageMessage::BrowserClose => self.overlay.views.close_browser(),
            PageMessage::Close => self.overlay.close(),
        }
    }

    fn page_event(&mut self, name: &str, payload: &Value) -> serde_json::Result<()> {
        let text = |key: &str| payload[key].as_str().unwrap_or_default();
        match name {
            "CLIENT->MAIN::save-config" => {
                let contents = text("contents");
                let saved = self.page.store.lock().unwrap().save(contents);
                if let Err(error) = saved {
                    self.log(&format!("error [Config] config.json is not saved: {error}"));
                }
                self.send("MAIN->CLIENT::config-changed", json!({ "contents": contents }));
            }
            "CLIENT->MAIN::update-host-config" => self.apply(HostConfig::deserialize(payload)?),
            "CLIENT->MAIN::user-action" => match text("action") {
                "quit" => self.has_quit = true,
                "stash-search" => self.search_stash(text("text").to_owned()),
                _ => {}
            },
            "CLIENT->MAIN::log-entry" => {
                let line: String =
                    text("message").lines().next().unwrap_or_default().chars().take(500).collect();
                let level = payload["level"].as_str().unwrap_or("warn");
                self.log(&format!("{level} [renderer] {line}"));
            }
            "OVERLAY->MAIN::render-state" => {
                self.overlay.has_content = payload["shouldShow"] == true;
                self.overlay.update();
            }
            "OVERLAY->MAIN::focus-game" => self.overlay.close(),
            "OVERLAY->MAIN::focus-overlay" => self.overlay.open(),
            "OVERLAY->MAIN::track-area" => {
                self.tracker = Some(Tracker::new(Deserialize::deserialize(payload)?));
            }
            "OVERLAY->MAIN::controller-press" => {
                let buttons: Vec<u32> = Deserialize::deserialize(&payload["buttons"])?;
                self.press_controller(&buttons);
            }
            "CLIENT->MAIN::write-data" if payload["start"] == true => {
                self.log("warn [App] Item data collection is not part of this app");
                let answer = json!({ "sessionName": text("name"), "result": "failed" });
                self.send("MAIN->CLIENT::library-session", answer);
            }
            _ => {}
        }
        Ok(())
    }

    fn press_controller(&mut self, buttons: &[u32]) {
        let actions = self.config.iter().flat_map(|config| &config.controller_actions);
        let mut matching = actions.filter(|entry| entry.buttons == buttons);
        let (Some(entry), None) = (matching.next(), matching.next()) else { return };
        let action = entry.action.clone();
        let closes = self.overlay.is_open() && action == Action::ToggleOverlay;
        if self.overlay.game_has_input() || closes {
            self.perform(action, Mods::default(), true);
        }
    }

    fn apply(&mut self, new: HostConfig) {
        let given = |path: &Option<String>| path.clone().filter(|path| !path.is_empty());
        self.show_mods = self.read_show_mods(given(&new.game_config).map(PathBuf::from));
        self.overlay.title.clone_from(&new.window_title);
        self.overlay.stays_visible = new.always_show_overlay;
        self.overlay.views.set_overlay_key(&new.overlay_key);
        self.menu.set_overlay_key(&new.overlay_key);
        let log = given(&new.client_log).map(PathBuf::from).or_else(files::client_log);
        self.client_log.follow(log.filter(|_| new.read_client_log));

        if let Err(error) = autostart::set(new.start_with_game) {
            self.log(&format!("error [App] Cannot change the start with the game: {error}"));
        }

        self.stop_input();
        self.hotkeys.set(&new.shortcuts, self.show_mods);
        for entry in self.hotkeys.unregistered().cloned().collect::<Vec<_>>() {
            self.log_unregistered(&entry);
        }
        self.config = Some(new);
        self.send_unregistered();
        self.overlay.update();
        self.update_input();
        self.announce_game();
    }

    fn read_show_mods(&mut self, custom: Option<PathBuf>) -> Mods {
        let text = custom
            .or_else(files::game_config)
            .and_then(|file| std::fs::read(file).ok())
            .map(|bytes| String::from_utf8_lossy(&bytes).into_owned());
        let Some(text) = text else {
            self.log("warn [App] Cannot read the game's config, so Alt shows the mods of an item");
            return Mods::ALT;
        };
        files::ini_value(&text, "ACTION_KEYS", "show_advanced_item_descriptions")
            .and_then(keys::game_key_mods)
            .unwrap_or(Mods::ALT)
    }

    /// Returns a function that logs, on any thread, why the clipboard failed an action.
    fn log_failure(&self) -> impl Fn(arboard::Error) + Send + 'static {
        let events = self.proxy.clone();
        move |error| {
            let message = format!("error [Clipboard] {error}");
            let _ = events.send_event(HostEvent::Need(Need::Log(message)));
        }
    }

    fn run(&mut self, entry: Shortcut) {
        self.overlay.hotkey_pressed();
        platform::release_hotkey();
        let mut held =
            keys::parse_hotkey(&entry.shortcut).map_or(Mods::default(), |(mods, _)| mods);
        if !entry.keep_mod_keys {
            // A modifier that stays down would change the keys that the action presses
            game_input::release(&held.keys());
            held = Mods::default();
        }
        self.perform(entry.action, held, false);
    }

    fn perform(&mut self, action: Action, held: Mods, by_controller: bool) {
        match action {
            Action::ToggleOverlay => {
                self.tracker = None;
                self.overlay.toggle();
            }
            Action::CopyItem { target, focus_overlay: opens } => {
                let place = self.cursor();
                let config = self.config.as_ref();
                let options = CopyOptions {
                    show_mods: self.show_mods,
                    held,
                    restores: config.is_some_and(|config| config.restore_clipboard),
                    first_delay: config.map_or(Duration::ZERO, HostConfig::first_delay),
                };
                let (events, log) = (self.proxy.clone(), self.log_failure());
                // One can wait, for the next item while the game has not copied the last one
                self.worker.run(2, move || match game_input::copy_item(&options) {
                    Ok(text) => {
                        let item = Copied { target, opens, place, text };
                        let _ = events.send_event(HostEvent::Item(item));
                    }
                    Err(error) => log(error),
                });
            }
            Action::TriggerEvent { target } => {
                let payload = json!({ "target": target, "byController": by_controller });
                self.send("MAIN->CLIENT::widget-action", payload);
            }
            Action::PasteInChat { text, send } => {
                let log = self.log_failure();
                self.worker.run(1, move || {
                    game_input::type_in_chat(&text, send).unwrap_or_else(log);
                });
            }
            Action::StashSearch { text } => self.search_stash(text),
        }
    }

    fn item_copied(&mut self, copied: Copied) {
        let Some(text) = copied.text else {
            return self.log("warn [Clipboard] The game copied no item");
        };
        self.tracker = None;
        let item = json!({
            "target": copied.target, "clipboard": text, "position": copied.place,
            "focusOverlay": copied.opens,
        });
        self.send("MAIN->CLIENT::item-text", item);
        if copied.opens {
            self.overlay.open();
        }
    }

    fn search_stash(&mut self, text: String) {
        self.overlay.close();
        if self.overlay.is_game_active() {
            // The input went back to the game just now
            self.update_input();
            let log = self.log_failure();
            self.worker.run(1, move || game_input::search_stash(&text).unwrap_or_else(log));
        } else {
            self.log("warn [App] No stash search, because the game is not active");
        }
    }

    /// Turns Ctrl and the wheel outside the stash into the arrow keys that change the stash tab.
    fn scroll_stash(&self, turn: f64) {
        if turn == 0.0 || !self.takes_keys || !platform::mods().ctrl {
            return;
        }
        let Some(game) = self.overlay.game_bounds() else { return };
        if !stash_area(game).contains(platform::cursor()) {
            let key = if turn < 0.0 { Key::Right } else { Key::Left };
            self.worker.run(3, move || game_input::tap_key(key));
        }
    }
}

/// Where the game draws the stash, in which the wheel already changes the tab.
fn stash_area(game: Rect) -> Rect {
    let height = game.height;
    Rect {
        x: game.x,
        y: game.y + height * 154.0 / 1600.0,
        width: height * 370.0 / 600.0,
        height: height * 1038.0 / 1600.0,
    }
}
