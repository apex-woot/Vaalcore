//! Gets text into and out of the game through the clipboard and pressed keys.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{LazyLock, Mutex, PoisonError};
use std::thread::sleep;
use std::time::{Duration, Instant};

use arboard::Clipboard;

use crate::keys::{Key, Mods};
use crate::messages::Point;
use crate::platform;

/// The key of the system's shortcuts, such as paste.
const COMMAND: Key = if cfg!(target_os = "macos") { Key::Cmd } else { Key::Ctrl };

/// How long the game gets to copy an item.
const COPY_TIME: Duration = Duration::from_millis(500);
/// The game disconnects a player for too many actions, so a second one waits this long.
const PAUSE: Duration = Duration::from_millis(120);

/// How long the game gets to see the mouse over an item, once it has the input.
const HOVER_TIME: Duration = Duration::from_millis(100);
/// How often the place of the mouse is read during a copy.
const LOOK_TIME: Duration = Duration::from_millis(5);
/// How far from the item, in units of the screen, the first of two moves of the mouse ends.
const NUDGE: f64 = 4.0;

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

/// Returns the keys to press with C for a copy, and how many of them the user holds, so they must stay down.
fn copy_keys(held: &[Key]) -> (&'static [Key], usize) {
    if !held.contains(&Key::Ctrl) {
        (&[Key::Ctrl], 0)
    } else if cfg!(target_os = "macos") {
        // A Mac tells the game the modifiers with each key, so Ctrl is among the keys although it is down
        (&[Key::Ctrl], 1)
    } else {
        (&[], 0)
    }
}

/// How to copy an item, from the config and the hotkey.
pub struct CopyOptions {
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
    let (keys, kept) = copy_keys(&held);
    press(keys);
    platform::send_key(Key::C, true, keys);
    platform::send_key(Key::C, false, keys);
    // The game drops key releases sent right after the copy key
    sleep(Duration::from_millis(10));
    // Without a release of the keys that the user holds, macOS still has them in the next click
    let down = platform::mods().keys();
    let stays_down = keys[..kept].iter().all(|key| down.contains(key));
    release_after(if stays_down { kept } else { 0 }, keys);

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

/// Copies the item that the user clicked in the overlay, after the game got the input back. It returns every place that
/// the mouse was at, since the text is that of another item when the mouse left the clicked one. For a controller, the
/// mouse first goes to the item. No key is pressed when the user has switched to another program meanwhile.
pub fn copy_clicked(
    options: &CopyOptions,
    at: Option<Point>,
    is_game_active: impl FnOnce() -> bool,
) -> (Result<Option<String>, arboard::Error>, Vec<Point>) {
    if let Some(Point { x, y }) = at {
        // The game has to see the mouse move on the item
        platform::move_mouse(Point { x: x - NUDGE, y: y - NUDGE });
        platform::move_mouse(Point { x, y });
    }
    let is_done = AtomicBool::new(false);
    std::thread::scope(|scope| {
        let places = scope.spawn(|| {
            let mut places = vec![platform::cursor()];
            while !is_done.load(Ordering::Relaxed) {
                sleep(LOOK_TIME);
                places.push(platform::cursor());
            }
            places
        });
        sleep(HOVER_TIME);
        let copied = if is_game_active() { copy_item(options) } else { Ok(None) };
        is_done.store(true, Ordering::Relaxed);
        (copied, places.join().unwrap_or_default())
    })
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
    fn leaves_ctrl_down_for_a_user_who_holds_it() {
        assert_eq!(copy_keys(&[]), (&[Key::Ctrl][..], 0));
        assert_eq!(copy_keys(&[Key::Alt]), (&[Key::Ctrl][..], 0));
        let held = copy_keys(&[Key::Ctrl]);
        if cfg!(target_os = "macos") {
            assert_eq!(held, (&[Key::Ctrl][..], 1));
        } else {
            assert_eq!(held, (&[][..], 0));
        }
    }

    #[test]
    fn copies_nothing_after_the_user_left_the_game() {
        let options =
            CopyOptions { held: Mods::default(), restores: false, first_delay: Duration::ZERO };
        let (copied, places) = copy_clicked(&options, None, || false);
        // Without a display, a copy that is tried is an error
        assert_eq!(copied.unwrap(), None);
        assert!(!places.is_empty());
    }

    #[test]
    fn knows_item_text() {
        assert!(is_item_text("Item Class: Rings\nRarity: Rare"));
        assert!(!is_item_text("hello"));
    }
}
