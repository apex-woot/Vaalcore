//! Hotkeys as the page writes them (`ipc/KeyToCode.ts`), and the keys that the host presses in the game.

use std::collections::BTreeMap;

use global_hotkey::hotkey::{Code, HotKey, Modifiers};

use crate::messages::{Action, Shortcut};
use crate::platform::MiddleClick;

/// The keys that the host presses. Each platform has its own code for them.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Key {
    Ctrl,
    Shift,
    Alt,
    /// The Command key of a Mac, which no other platform presses.
    Cmd,
    A,
    C,
    F,
    V,
    Enter,
    Escape,
    Home,
    Delete,
    Up,
    Left,
    Right,
}

/// Which modifiers are down, or belong to a hotkey.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
pub struct Mods {
    pub ctrl: bool,
    pub shift: bool,
    pub alt: bool,
}

impl Mods {
    pub const ALT: Mods = Mods { ctrl: false, shift: false, alt: true };

    pub fn keys(self) -> Vec<Key> {
        [(self.ctrl, Key::Ctrl), (self.shift, Key::Shift), (self.alt, Key::Alt)]
            .into_iter()
            .filter_map(|(is_on, key)| is_on.then_some(key))
            .collect()
    }

    pub fn with_ctrl(self) -> Mods {
        Mods { ctrl: true, ..self }
    }
}

/// Returns the code of a key name, or none for a modifier and an unknown name.
fn code(name: &str) -> Option<Code> {
    // The page and the W3C key codes differ only in the names of letters and digits
    let full = match name.as_bytes() {
        [b'A'..=b'Z'] => format!("Key{name}"),
        [b'0'..=b'9'] => format!("Digit{name}"),
        _ => name.to_owned(),
    };
    let is_modifier = matches!(name, "Ctrl" | "Shift" | "Alt");
    full.parse().ok().filter(|_| !is_modifier)
}

/// What a hotkey needs besides its modifiers.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Trigger {
    Key(Code),
    MiddleClick,
}

/// The name of the middle mouse button in a hotkey. `ipc/KeyToCode.ts` lacks it, so Kalandra leaves it out.
pub const MIDDLE_CLICK: &str = "MiddleClick";

/// Reads a hotkey such as `Ctrl + Alt + D`: any modifiers and exactly one other key, or a middle click on a Mac.
pub fn parse_hotkey(text: &str) -> Option<(Mods, Trigger)> {
    let mut mods = Mods::default();
    let mut key = None;
    for name in text.split(" + ") {
        match name {
            "Ctrl" => mods.ctrl = true,
            "Shift" => mods.shift = true,
            "Alt" => mods.alt = true,
            _ if key.is_some() => return None,
            MIDDLE_CLICK if MiddleClick::IS_SUPPORTED => key = Some(Trigger::MiddleClick),
            _ => key = Some(Trigger::Key(code(name)?)),
        }
    }
    Some((mods, key?))
}

pub fn system_hotkey(mods: Mods, code: Code) -> HotKey {
    let mut flags = Modifiers::empty();
    flags.set(Modifiers::CONTROL, mods.ctrl);
    flags.set(Modifiers::SHIFT, mods.shift);
    flags.set(Modifiers::ALT, mods.alt);
    HotKey::new(Some(flags), code)
}

/// The keys that the game itself uses, which a hotkey would take from it.
const GAME_KEYS: [&str; 12] = [
    MIDDLE_CLICK,
    "Ctrl + C",
    "Ctrl + V",
    "Ctrl + A",
    "Ctrl + F",
    "Ctrl + Enter",
    "Home",
    "Delete",
    "Enter",
    "ArrowUp",
    "ArrowRight",
    "ArrowLeft",
];

/// A hotkey that is not registered, and the reason as `ipc/hotkeys.ts` names it.
#[derive(Clone, Debug, PartialEq, serde::Serialize)]
pub struct Unregistered {
    pub shortcut: String,
    pub reason: &'static str,
}

/// Sorts the config's hotkeys into those to register and those left out. The overlay key wins over a duplicate.
pub fn registrable(shortcuts: &[Shortcut], show_mods: Mods) -> (Vec<Shortcut>, Vec<Unregistered>) {
    let mut reserved: Vec<_> = GAME_KEYS.iter().filter_map(|key| parse_hotkey(key)).collect();
    reserved.push((show_mods.with_ctrl(), Trigger::Key(Code::KeyC)));
    let mut left = Vec::new();
    let mut by_hotkey: BTreeMap<(Mods, Trigger), Vec<&Shortcut>> = BTreeMap::new();
    for entry in shortcuts {
        let reason = match parse_hotkey(&entry.shortcut) {
            None => "unknown-key",
            Some(hotkey) if reserved.contains(&hotkey) => "game-key",
            Some(hotkey) => {
                by_hotkey.entry(hotkey).or_default().push(entry);
                continue;
            }
        };
        left.push(Unregistered { shortcut: entry.shortcut.clone(), reason });
    }
    let kept = by_hotkey.into_values().filter_map(|entries| match entries[..] {
        [only] => Some(only.clone()),
        _ => entries.into_iter().find(|entry| entry.action == Action::ToggleOverlay).cloned(),
    });
    (kept.collect(), left)
}

/// Reads the game's key that shows the mods of an item, such as `18` for Alt or `17 1` for Ctrl + Shift.
pub fn game_key_mods(text: &str) -> Option<Mods> {
    let mut parts = text.split(' ');
    let mut mods = Mods::default();
    match parts.next()? {
        "16" => mods.shift = true,
        "17" => mods.ctrl = true,
        "18" => mods.alt = true,
        _ => return None,
    }
    match parts.next() {
        None => {}
        Some("1") => mods.shift = true,
        Some("2") => mods.ctrl = true,
        Some("3") => mods.alt = true,
        Some(_) => return None,
    }
    Some(mods)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shortcut(keys: &str, action: Action) -> Shortcut {
        Shortcut { shortcut: keys.into(), keep_mod_keys: false, action }
    }

    #[test]
    fn reads_hotkeys() {
        let ctrl_alt = Mods { ctrl: true, alt: true, shift: false };
        assert_eq!(parse_hotkey("Ctrl + Alt + D"), Some((ctrl_alt, Trigger::Key(Code::KeyD))));
        assert_eq!(parse_hotkey("F5"), Some((Mods::default(), Trigger::Key(Code::F5))));
        assert_eq!(parse_hotkey("5"), Some((Mods::default(), Trigger::Key(Code::Digit5))));
        for wrong in ["Ctrl", "A + B", "A + MiddleClick", "MiddleClick + A", "Nothing", ""] {
            assert_eq!(parse_hotkey(wrong), None, "{wrong}");
        }
    }

    #[test]
    fn knows_every_key_that_the_page_offers() {
        let source = include_str!("../../ipc/KeyToCode.ts");
        let table = source.split("KeyToCode = {").nth(1).unwrap().split('}').next().unwrap();
        let names =
            table.lines().filter_map(|line| line.trim().split_once(':')).map(|(name, _)| name);
        for name in names.filter(|name| !matches!(*name, "Ctrl" | "Shift" | "Alt")) {
            assert!(code(name).is_some(), "{name}");
        }
    }

    #[test]
    fn leaves_out_hotkeys_that_cannot_work() {
        let copy = || Action::CopyItem { target: "price-check".into(), focus_overlay: false };
        let entries = [
            shortcut("Ctrl + D", copy()),
            shortcut("Ctrl + C", copy()),
            shortcut("Ctrl + Alt + C", copy()),
            shortcut("Nothing", copy()),
            shortcut("F7", copy()),
            shortcut("F7", copy()),
            shortcut("Shift + Space", copy()),
            shortcut("Shift + Space", Action::ToggleOverlay),
        ];
        let (kept, left) = registrable(&entries, Mods::ALT);
        let mut names: Vec<_> = kept.iter().map(|entry| entry.shortcut.as_str()).collect();
        names.sort_unstable();
        assert_eq!(names, ["Ctrl + D", "Shift + Space"]);
        assert!(kept.iter().any(|entry| entry.action == Action::ToggleOverlay));
        let reasons: Vec<_> = left.iter().map(|entry| entry.reason).collect();
        assert_eq!(reasons, ["game-key", "game-key", "unknown-key"]);
    }

    #[test]
    fn knows_middle_clicks_only_on_a_mac() {
        let copy = || Action::CopyItem { target: "price-check".into(), focus_overlay: false };
        let entries = [
            shortcut("MiddleClick", copy()),
            shortcut("Ctrl + MiddleClick", copy()),
            shortcut("Shift + Ctrl + MiddleClick", copy()),
            shortcut("Ctrl + Shift + MiddleClick", copy()),
        ];
        let (kept, left) = registrable(&entries, Mods::ALT);
        let names: Vec<_> = kept.iter().map(|entry| entry.shortcut.as_str()).collect();
        let reasons: Vec<_> = left.iter().map(|entry| entry.reason).collect();
        if cfg!(target_os = "macos") {
            assert_eq!(names, ["Ctrl + MiddleClick"]);
            assert_eq!(reasons, ["game-key"]);
        } else {
            assert!(names.is_empty());
            assert_eq!(reasons, ["unknown-key"; 4]);
        }
    }

    #[test]
    fn reads_the_game_key_that_shows_mods() {
        assert_eq!(game_key_mods("18"), Some(Mods::ALT));
        assert_eq!(game_key_mods("17 1"), Some(Mods { ctrl: true, shift: true, alt: false }));
        assert_eq!(game_key_mods("65"), None);
    }
}
