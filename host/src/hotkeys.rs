//! Registers the config's hotkeys with the system, which keeps them from the game.

use std::collections::HashMap;
use std::sync::Arc;

use global_hotkey::hotkey::HotKey;
use global_hotkey::{GlobalHotKeyEvent, GlobalHotKeyManager, HotKeyState};

use crate::keys::{self, Mods, Trigger, Unregistered};
use crate::messages::Shortcut;
use crate::platform::MiddleClick;

/// A hotkey that was pressed.
pub enum Pressed {
    /// The id that the system gives its events.
    Key(u32),
    MiddleClick(Mods),
}

pub struct Hotkeys {
    manager: GlobalHotKeyManager,
    /// The hotkeys to register, by the id of their events.
    entries: HashMap<u32, (HotKey, Shortcut)>,
    middle_click: MiddleClick,
    clicks: Vec<(Mods, Shortcut)>,
    left: Vec<Unregistered>,
    taken: Vec<Unregistered>,
}

impl Hotkeys {
    pub fn new(on_press: impl Fn(Pressed) + Send + Sync + 'static) -> global_hotkey::Result<Self> {
        let on_press = Arc::new(on_press);
        let on_click = on_press.clone();
        let middle_click = MiddleClick::new(move |mods| on_click(Pressed::MiddleClick(mods)));
        GlobalHotKeyEvent::set_event_handler(Some(move |event: GlobalHotKeyEvent| {
            if event.state == HotKeyState::Pressed {
                on_press(Pressed::Key(event.id));
            }
        }));
        let manager = GlobalHotKeyManager::new()?;
        Ok(Hotkeys {
            manager,
            entries: HashMap::new(),
            middle_click,
            clicks: Vec::new(),
            left: Vec::new(),
            taken: Vec::new(),
        })
    }

    pub fn get(&self, pressed: Pressed) -> Option<&Shortcut> {
        match pressed {
            Pressed::Key(id) => self.entries.get(&id).map(|(_, shortcut)| shortcut),
            Pressed::MiddleClick(mods) => {
                self.clicks.iter().find(|click| click.0 == mods).map(|(_, shortcut)| shortcut)
            }
        }
    }

    /// Replaces the hotkeys, none of which may be registered at the time.
    pub fn set(&mut self, shortcuts: &[Shortcut], show_mods: Mods) {
        let (kept, left) = keys::registrable(shortcuts, show_mods);
        self.entries.clear();
        self.clicks.clear();
        for shortcut in kept {
            match keys::parse_hotkey(&shortcut.shortcut) {
                Some((mods, Trigger::Key(code))) => {
                    let hotkey = keys::system_hotkey(mods, code);
                    self.entries.insert(hotkey.id(), (hotkey, shortcut));
                }
                Some((mods, Trigger::MiddleClick)) => self.clicks.push((mods, shortcut)),
                None => {}
            }
        }
        self.left = left;
        self.taken.clear();
    }

    pub fn unregistered(&self) -> impl Iterator<Item = &Unregistered> {
        self.left.iter().chain(&self.taken)
    }

    /// Returns the hotkeys that the system refused, when they are not the same as the last time.
    pub fn register(&mut self) -> Option<Vec<Unregistered>> {
        let mut taken = self.held_by_others();
        let mods: Vec<_> = self.clicks.iter().map(|(mods, _)| *mods).collect();
        if !self.middle_click.take(&mods) {
            taken.extend(self.clicks.iter().map(|(_, entry)| refused(entry, "no-permission")));
        }
        taken.sort_by(|a, b| a.shortcut.cmp(&b.shortcut));
        (taken != self.taken).then(|| {
            self.taken.clone_from(&taken);
            taken
        })
    }

    #[cfg(not(target_os = "linux"))]
    fn held_by_others(&self) -> Vec<Unregistered> {
        let entries = self.entries.values();
        entries
            .filter(|(hotkey, _)| self.manager.register(*hotkey).is_err())
            .map(|(_, entry)| refused(entry, "taken"))
            .collect()
    }

    // ponytail: each call waits 50 ms here, so one call registers all, and it names only the first that failed
    #[cfg(target_os = "linux")]
    fn held_by_others(&self) -> Vec<Unregistered> {
        match self.manager.register_all(&self.hotkeys()) {
            Err(global_hotkey::Error::AlreadyRegistered(hotkey)) => {
                let entry = self.get(Pressed::Key(hotkey.id()));
                entry.map(|entry| refused(entry, "taken")).into_iter().collect()
            }
            _ => Vec::new(),
        }
    }

    #[cfg(target_os = "linux")]
    fn hotkeys(&self) -> Vec<HotKey> {
        self.entries.values().map(|(hotkey, _)| *hotkey).collect()
    }

    // An error is no problem here, since it can be a hotkey that another program holds
    pub fn unregister(&self) {
        self.middle_click.take(&[]);
        #[cfg(target_os = "linux")]
        let _ = self.manager.unregister_all(&self.hotkeys());
        #[cfg(not(target_os = "linux"))]
        for (hotkey, _) in self.entries.values() {
            let _ = self.manager.unregister(*hotkey);
        }
    }
}

fn refused(entry: &Shortcut, reason: &'static str) -> Unregistered {
    Unregistered { shortcut: entry.shortcut.clone(), reason }
}
