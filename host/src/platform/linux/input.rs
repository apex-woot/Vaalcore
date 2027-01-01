//! The keys, the mouse and the clipboard.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use x11rb::connection::Connection;
use x11rb::protocol::Event;
use x11rb::protocol::xinput::{self, ConnectionExt as _, XIEventMask};
use x11rb::protocol::xproto::{ConnectionExt as _, KeyButMask};

use super::{XResult, with_server};
use crate::keys::{Key, Mods};
use crate::messages::Point;

/// The X symbol of a key, from X11's keysymdef.h.
fn symbol(key: Key) -> u32 {
    match key {
        Key::Ctrl => 0xFFE3,
        Key::Shift => 0xFFE1,
        Key::Alt => 0xFFE9,
        Key::Cmd => 0xFFEB,
        Key::A => 0x61,
        Key::C => 0x63,
        Key::F => 0x66,
        Key::V => 0x76,
        Key::Enter => 0xFF0D,
        Key::Escape => 0xFF1B,
        Key::Home => 0xFF50,
        Key::Delete => 0xFFFF,
        Key::Up => 0xFF52,
        Key::Left => 0xFF51,
        Key::Right => 0xFF53,
    }
}

/// Presses or releases one key. The X server itself knows which others are held.
pub fn send_key(key: Key, is_down: bool, _held: &[Key]) {
    with_server(|server| server.press(symbol(key), is_down).ok());
}

/// Releases the key of a hotkey that the user still holds, since the X server sends every key to Vaalcore until then.
pub fn release_hotkey() {
    with_server(|server| server.release_held().ok());
}

fn pointer() -> (Point, KeyButMask) {
    let answer =
        with_server(|server| server.connection.query_pointer(server.root).ok()?.reply().ok());
    answer.map_or((Point::default(), KeyButMask::default()), |answer| {
        (Point { x: answer.root_x.into(), y: answer.root_y.into() }, answer.mask)
    })
}

pub fn mods() -> Mods {
    let (_, held) = pointer();
    Mods {
        ctrl: held.contains(KeyButMask::CONTROL),
        shift: held.contains(KeyButMask::SHIFT),
        alt: held.contains(KeyButMask::MOD1),
    }
}

pub fn is_mouse_pressed() -> bool {
    let (_, held) = pointer();
    held.contains(KeyButMask::BUTTON1) || held.contains(KeyButMask::BUTTON3)
}

/// The mouse in pixels of the X screen.
pub fn cursor() -> Point {
    pointer().0
}

pub fn move_mouse(place: Point) {
    with_server(|server| {
        let (x, y) = (place.x as i16, place.y as i16);
        let connection = &server.connection;
        connection.warp_pointer(0u32, server.root, 0, 0, 0, 0, x, y).ok()?.check().ok()
    });
}

/// X11 does not count copies.
pub fn clipboard_count() -> Option<i64> {
    None
}

/// Calls back for each turn of the mouse wheel, with a positive number for up.
pub struct Wheel(Arc<AtomicBool>);

impl Wheel {
    pub fn new(on_turn: impl Fn(f64) + Send + 'static) -> Self {
        let is_on = Arc::new(AtomicBool::new(false));
        let is_watching = is_on.clone();
        std::thread::spawn(move || {
            // Without it only the stash scroll is missing
            let _ = follow_wheel(|turn| {
                if is_watching.load(Ordering::Relaxed) {
                    on_turn(turn);
                }
            });
        });
        Wheel(is_on)
    }

    pub fn watch(&mut self, is_on: bool) {
        self.0.store(is_on, Ordering::Relaxed);
    }
}

fn follow_wheel(on_turn: impl Fn(f64)) -> XResult<()> {
    let (connection, screen) = x11rb::connect(None)?;
    let root = connection.setup().roots[screen].root;
    connection.xinput_xi_query_version(2, 0)?.reply()?;
    let mask = xinput::EventMask {
        deviceid: xinput::Device::ALL_MASTER.into(),
        mask: vec![XIEventMask::RAW_BUTTON_PRESS],
    };
    connection.xinput_xi_select_events(root, &[mask])?.check()?;
    loop {
        if let Event::XinputRawButtonPress(event) = connection.wait_for_event()? {
            // X11 has a button for each direction of the wheel
            match event.detail {
                4 => on_turn(1.0),
                5 => on_turn(-1.0),
                _ => {}
            }
        }
    }
}
