//! Registers the config's hotkeys with the system, which keeps them from the game.

use std::collections::HashMap;

use global_hotkey::hotkey::HotKey;
use global_hotkey::{GlobalHotKeyEvent, GlobalHotKeyManager, HotKeyState};

use crate::keys::{self, Mods, Unregistered};
use crate::messages::Shortcut;

pub struct Hotkeys {
    manager: GlobalHotKeyManager,
    /// The hotkeys to register, by the id of their events.
    entries: HashMap<u32, (HotKey, Shortcut)>,
    left: Vec<Unregistered>,
    taken: Vec<Unregistered>,
}

impl Hotkeys {
    pub fn new(on_press: impl Fn(u32) + Send + Sync + 'static) -> global_hotkey::Result<Self> {
        GlobalHotKeyEvent::set_event_handler(Some(move |event: GlobalHotKeyEvent| {
            if event.state == HotKeyState::Pressed {
                on_press(event.id);
            }
        }));
        let manager = GlobalHotKeyManager::new()?;
        Ok(Hotkeys { manager, entries: HashMap::new(), left: Vec::new(), taken: Vec::new() })
    }

    pub fn get(&self, id: u32) -> Option<&Shortcut> {
        self.entries.get(&id).map(|(_, shortcut)| shortcut)
    }

    /// Replaces the hotkeys, none of which may be registered at the time.
    pub fn set(&mut self, shortcuts: &[Shortcut], show_mods: Mods) {
        let (kept, left) = keys::registrable(shortcuts, show_mods);
        let hotkeys = kept.into_iter().filter_map(|shortcut| {
            let hotkey = keys::system_hotkey(keys::parse_hotkey(&shortcut.shortcut)?);
            Some((hotkey.id(), (hotkey, shortcut)))
        });
        self.entries = hotkeys.collect();
        self.left = left;
        self.taken.clear();
    }

    pub fn unregistered(&self) -> impl Iterator<Item = &Unregistered> {
        self.left.iter().chain(&self.taken)
    }

    /// Returns the hotkeys that another program holds, when they are not the same as the last time.
    pub fn register(&mut self) -> Option<Vec<Unregistered>> {
        let mut taken = self.held_by_others();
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
            .map(|(_, entry)| taken(entry))
            .collect()
    }

    // ponytail: each call waits 50 ms here, so one call registers all, and it names only the first that failed
    #[cfg(target_os = "linux")]
    fn held_by_others(&self) -> Vec<Unregistered> {
        match self.manager.register_all(&self.hotkeys()) {
            Err(global_hotkey::Error::AlreadyRegistered(hotkey)) => {
                self.get(hotkey.id()).map(taken).into_iter().collect()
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
        #[cfg(target_os = "linux")]
        let _ = self.manager.unregister_all(&self.hotkeys());
        #[cfg(not(target_os = "linux"))]
        for (hotkey, _) in self.entries.values() {
            let _ = self.manager.unregister(*hotkey);
        }
    }
}

fn taken(entry: &Shortcut) -> Unregistered {
    Unregistered { shortcut: entry.shortcut.clone(), reason: "taken" }
}
