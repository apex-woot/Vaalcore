//! Gets text into and out of the game through the clipboard and pressed keys.

use std::sync::{LazyLock, Mutex, PoisonError};
use std::thread::sleep;
use std::time::{Duration, Instant};

use arboard::Clipboard;

use crate::keys::{Key, Mods};
use crate::platform;

/// The key of the system's shortcuts, such as paste.
const COMMAND: Key = if cfg!(target_os = "macos") { Key::Cmd } else { Key::Ctrl };

/// How long the game gets to copy an item.
const COPY_TIME: Duration = Duration::from_millis(500);
/// The game disconnects a player for too many actions, so a second one waits this long.
const PAUSE: Duration = Duration::from_millis(120);

// Literals, not game data: they also match languages that have no game data (ADR-0007)
const ITEM_STARTS: [&str; 20] = [
    "Item Class: ",
    "Rarity: ",
    "Класс предмета: ",
    "Редкость: ",
    "Classe d'objet: ",
    "Rareté: ",
    "Gegenstandsklasse: ",
    "Seltenheit: ",
    "Classe do Item: ",
    "Raridade: ",
    "Clase de objeto: ",
    "Rareza: ",
    "ชนิดไอเทม: ",
    "아이템 종류: ",
    "아이템 희귀도: ",
    "物品種類: ",
    "稀有度: ",
    "物品类别: ",
    "アイテムクラス: ",
    "レアリティ: ",
];

fn is_item_text(text: &str) -> bool {
    ITEM_STARTS.iter().any(|start| text.starts_with(start))
}

// On Linux the program that copied a text serves it to the others, so this stays open
static CLIPBOARD: LazyLock<Mutex<Option<Clipboard>>> =
    LazyLock::new(|| Mutex::new(Clipboard::new().ok()));

fn with_clipboard<T>(
    act: impl FnOnce(&mut Clipboard) -> Result<T, arboard::Error>,
) -> Result<T, arboard::Error> {
    let mut clipboard = CLIPBOARD.lock().unwrap_or_else(PoisonError::into_inner);
    act(clipboard.as_mut().ok_or(arboard::Error::ClipboardNotSupported)?)
}

fn read_clipboard() -> Result<String, arboard::Error> {
    with_clipboard(Clipboard::get_text)
}

pub fn write_clipboard(text: &str) -> Result<(), arboard::Error> {
    with_clipboard(|clipboard| clipboard.set_text(text))
}

fn press(keys: &[Key]) {
    for (index, key) in keys.iter().enumerate() {
        platform::send_key(*key, true, &keys[..=index]);
    }
}

pub fn release(keys: &[Key]) {
    release_after(0, keys);
}

/// Releases the keys after the first `kept`, which stay down.
fn release_after(kept: usize, keys: &[Key]) {
    for (index, key) in keys.iter().enumerate().skip(kept).rev() {
        platform::send_key(*key, false, &keys[..index]);
    }
}

fn tap(key: Key, held: &[Key]) {
    press(held);
    platform::send_key(key, true, held);
    platform::send_key(key, false, held);
    release(held);
}

/// Presses one key without modifiers.
pub fn tap_key(key: Key) {
    tap(key, &[]);
}

/// Returns the keys to press for a copy, and how many at their start the user holds, so they must stay down.
fn copy_keys(show_mods: Mods, held: &[Key]) -> (Vec<Key>, usize) {
    let keys = show_mods.with_ctrl().keys();
    let (mut keys, others): (Vec<_>, Vec<_>) = keys.into_iter().partition(|key| held.contains(key));
    if !cfg!(target_os = "macos") {
        // A Mac needs these pressed again for the mods to show
        keys.clear();
    }
    let kept = keys.len();
    keys.extend(others);
    (keys, kept)
}

/// How to copy an item, from the config and the hotkey.
pub struct CopyOptions {
    /// The keys that show the mods of an item in the game.
    pub show_mods: Mods,
    /// The keys of the hotkey that the user still holds.
    pub held: Mods,
    pub restores: bool,
    pub first_delay: Duration,
}

/// Presses the game's copy keys and returns the item under the cursor. Blocks for up to half a second.
pub fn copy_item(options: &CopyOptions) -> Result<Option<String>, arboard::Error> {
    let mut count = platform::clipboard_count();
    // Without a count, only another text shows that the game has copied
    let needs_marker = count.is_none();
    let before = if options.restores || needs_marker { read_clipboard().ok() } else { None };
    if needs_marker {
        write_clipboard("Vaalcore waits for the game")?;
    }
    let mut held = options.held.keys();
    if cfg!(target_os = "macos") {
        // The user can let go while the copy waits. A key pressed after that would stay down.
        let down = platform::mods().keys();
        held.retain(|key| down.contains(key));
    }
    let (keys, kept) = copy_keys(options.show_mods, &held);
    press(&keys);
    platform::send_key(Key::C, true, &keys);
    platform::send_key(Key::C, false, &keys);
    // The game drops key releases sent right after the copy key
    sleep(Duration::from_millis(10));
    // Without a release of the keys that the user holds, macOS still has them in the next click
    let down = platform::mods().keys();
    let stays_down = keys[..kept].iter().all(|key| down.contains(key));
    release_after(if stays_down { kept } else { 0 }, &keys);

    let start = Instant::now();
    if needs_marker {
        sleep(options.first_delay);
    }
    let pause = Duration::from_millis(if needs_marker { 48 } else { 8 });
    let mut item = None;
    while item.is_none() && start.elapsed() < COPY_TIME {
        sleep(pause);
        let now = platform::clipboard_count();
        if (now.is_none() || now != count)
            && let Ok(text) = read_clipboard()
        {
            count = now;
            item = Some(text).filter(|text| is_item_text(text));
        }
    }
    if let Some(before) = before.filter(|_| options.restores || item.is_none()) {
        write_clipboard(&before)?;
    }
    Ok(item)
}

/// Types a chat message or command. `@last` stands for the last player who whispered.
pub fn type_in_chat(message: &str, sends: bool) -> Result<(), arboard::Error> {
    const LAST: &str = "@last";
    if message == LAST || message.starts_with("@last ") {
        write_clipboard(message[LAST.len()..].trim_start_matches(' '))?;
        tap(Key::Enter, &[COMMAND]);
    } else if let Some(start) = message.strip_suffix(LAST) {
        write_clipboard(start)?;
        tap(Key::Enter, &[COMMAND]);
        tap_key(Key::Home);
        tap_key(Key::Home); // a controller needs the second press to focus the input
        tap_key(Key::Delete);
    } else {
        write_clipboard(message)?;
        tap_key(Key::Enter);
        // The game clears the input itself when the text starts with a channel or command character
        if !message.starts_with(['#', '%', '@', '$', '&', '/']) {
            tap(Key::A, &[COMMAND]);
        }
    }
    tap(Key::V, &[COMMAND]);
    if sends {
        for key in [Key::Enter, Key::Enter, Key::Up, Key::Up, Key::Escape] {
            tap_key(key);
        }
    }
    sleep(PAUSE);
    Ok(())
}

pub fn search_stash(text: &str) -> Result<(), arboard::Error> {
    write_clipboard(text)?;
    tap(Key::F, &[Key::Ctrl]);
    tap(Key::V, &[COMMAND]);
    tap_key(Key::Enter);
    sleep(PAUSE);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn leaves_the_keys_that_the_user_holds_down() {
        let copy = |held| copy_keys(Mods::ALT, held);
        assert_eq!(copy(&[]), (vec![Key::Ctrl, Key::Alt], 0));
        let (ctrl, alt) = (copy(&[Key::Ctrl]), copy(&[Key::Alt]));
        if cfg!(target_os = "macos") {
            // The key that stays down comes first, so the release of the other one still names it
            assert_eq!(ctrl, (vec![Key::Ctrl, Key::Alt], 1));
            assert_eq!(alt, (vec![Key::Alt, Key::Ctrl], 1));
        } else {
            assert_eq!(ctrl, (vec![Key::Alt], 0));
            assert_eq!(alt, (vec![Key::Ctrl], 0));
        }
    }

    #[test]
    fn knows_item_text() {
        assert!(is_item_text("Item Class: Rings\nRarity: Rare"));
        assert!(!is_item_text("hello"));
    }
}
