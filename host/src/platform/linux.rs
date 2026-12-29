//! Linux with X11, or with Wayland's X server, in which the game runs too.

mod input;
mod login;

use std::process::Command;

use gtk::prelude::*;
use tao::dpi::{PhysicalPosition, PhysicalSize};
use tao::event_loop::EventLoopWindowTarget;
use tao::platform::unix::{WindowBuilderExtUnix, WindowExtUnix};
use tao::window::{Window, WindowBuilder};
use wry::raw_window_handle::{HasWindowHandle, RawWindowHandle};
use wry::{WebView, WebViewBuilder, WebViewBuilderExtUnix};
use x11rb::connection::Connection;
use x11rb::protocol::xproto::{
    Atom, AtomEnum, ConfigureWindowAux, ConnectionExt as _, InputFocus, KEY_PRESS_EVENT,
    KEY_RELEASE_EVENT, StackMode,
};
use x11rb::protocol::xtest::ConnectionExt as _;
use x11rb::rust_connection::RustConnection;

use super::Front;
use crate::messages::Rect;

pub use input::*;
pub use login::*;

pub const PERMISSION_PAGE: &str = "";

pub fn prepare() {
    // Wayland lets no program place its window over another one, but its X server does
    // SAFETY: the program has only one thread yet
    unsafe { std::env::set_var("GDK_BACKEND", "x11") };
}

pub fn can_press_keys(_asks: bool) -> bool {
    true
}

pub fn is_paste_guarded() -> bool {
    false
}

pub fn clock() -> String {
    let now = gtk::glib::DateTime::now_local();
    now.and_then(|now| now.format("%H:%M:%S")).map(|time| time.to_string()).unwrap_or_default()
}

/// Opens a web address or a folder in the program that the user has for it.
pub fn open(target: &str) {
    let child = Command::new("xdg-open").arg(target).spawn(); // if it fails, the user sees that nothing opens
    std::thread::spawn(move || child.map(|mut child| child.wait())); // or it stays as a zombie
}

type XResult<T> = Result<T, Box<dyn std::error::Error>>;

struct Server {
    connection: RustConnection,
    root: u32,
    active_window: Atom,
    process: Atom,
    name: Atom,
    utf8: Atom,
    /// The symbols of each key, which start at the lowest key.
    symbols: Vec<u32>,
    symbols_per_key: usize,
    lowest_key: u8,
}

impl Server {
    fn connect() -> XResult<Self> {
        let (connection, screen) = x11rb::connect(None)?;
        let setup = connection.setup();
        let root = setup.roots[screen].root;
        let (lowest_key, highest_key) = (setup.min_keycode, setup.max_keycode);
        let atom = |name: &str| -> XResult<Atom> {
            Ok(connection.intern_atom(false, name.as_bytes())?.reply()?.atom)
        };
        let keys = connection.get_keyboard_mapping(lowest_key, highest_key - lowest_key + 1)?;
        let keys = keys.reply()?;
        Ok(Server {
            active_window: atom("_NET_ACTIVE_WINDOW")?,
            process: atom("_NET_WM_PID")?,
            name: atom("_NET_WM_NAME")?,
            utf8: atom("UTF8_STRING")?,
            symbols: keys.keysyms,
            symbols_per_key: keys.keysyms_per_keycode.max(1).into(),
            lowest_key,
            root,
            connection,
        })
    }

    fn number(&self, window: u32, property: Atom) -> Option<u32> {
        let request = self.connection.get_property(false, window, property, AtomEnum::ANY, 0, 1);
        request.ok()?.reply().ok()?.value32()?.next()
    }

    fn title(&self, window: u32) -> Option<String> {
        let read = |property: Atom, kind: Atom| {
            let request = self.connection.get_property(false, window, property, kind, 0, 256);
            Some(request.ok()?.reply().ok()?.value).filter(|value| !value.is_empty())
        };
        let text = read(self.name, self.utf8)
            .or_else(|| read(AtomEnum::WM_NAME.into(), AtomEnum::ANY.into()))?;
        Some(String::from_utf8_lossy(&text).into_owned())
    }

    /// Returns the code of a key. A layout without Latin letters has them in a later group.
    fn key_code(&self, symbol: u32) -> Option<u8> {
        let mut keys = self.symbols.chunks(self.symbols_per_key);
        let index = keys.position(|symbols| symbols.contains(&symbol))?;
        Some(self.lowest_key + index as u8)
    }

    fn press(&self, symbol: u32, is_down: bool) -> XResult<()> {
        let code = self.key_code(symbol).ok_or("the keyboard has no such key")?;
        let kind = if is_down { KEY_PRESS_EVENT } else { KEY_RELEASE_EVENT };
        self.connection.xtest_fake_input(kind, code, 0, self.root, 0, 0, 0)?.check()?;
        Ok(())
    }

    fn release_held(&self) -> XResult<()> {
        let held = self.connection.query_keymap()?.reply()?.keys;
        for (index, symbols) in self.symbols.chunks(self.symbols_per_key).enumerate() {
            let code = self.lowest_key + index as u8;
            let is_held = held[usize::from(code / 8)] & (1 << (code % 8)) != 0;
            // The modifiers, from Shift_L to Hyper_R in keysymdef.h, and AltGr
            let is_modifier =
                symbols.iter().any(|symbol| matches!(symbol, 0xFFE1..=0xFFEE | 0xFE03));
            if is_held && !is_modifier {
                self.connection.xtest_fake_input(KEY_RELEASE_EVENT, code, 0, self.root, 0, 0, 0)?;
            }
        }
        self.connection.flush()?;
        Ok(())
    }

    fn focus(&self, window: u32) -> XResult<()> {
        self.connection.set_input_focus(InputFocus::PARENT, window, 0u32)?.check()?;
        Ok(())
    }

    fn raise(&self, window: u32) -> XResult<()> {
        let above = ConfigureWindowAux::new().stack_mode(StackMode::ABOVE);
        self.connection.configure_window(window, &above)?.check()?;
        Ok(())
    }

    fn bounds(&self, window: u32) -> XResult<Rect> {
        let size = self.connection.get_geometry(window)?.reply()?;
        let place = self.connection.translate_coordinates(window, self.root, 0, 0)?.reply()?;
        Ok(Rect {
            x: place.dst_x.into(),
            y: place.dst_y.into(),
            width: size.width.into(),
            height: size.height.into(),
        })
    }
}

thread_local! {
    /// The connection of each thread, or none without an X server.
    static SERVER: Option<Server> = Server::connect().ok();
}

fn with_server<T>(ask: impl FnOnce(&Server) -> Option<T>) -> Option<T> {
    SERVER.with(|server| server.as_ref().and_then(ask))
}

/// The transparent window over the game. The window manager does not know it, so it stays over a full screen game and
/// a tiling manager does not move it.
pub struct Panel {
    window: Window,
    /// The page, and over it the built-in browser.
    layers: gtk::Overlay,
    browser: gtk::Fixed,
}

impl Panel {
    pub fn new<T>(target: &EventLoopWindowTarget<T>) -> Self {
        let window = WindowBuilder::new()
            .with_title("Vaalcore")
            .with_transparent(true)
            .with_decorations(false)
            .with_skip_taskbar(true)
            .with_visible(false)
            .with_focused(false)
            .build(target)
            .expect("the X server gives the program a window");
        window.gtk_window().realize();
        if let Some(window) = window.gtk_window().window() {
            window.set_override_redirect(true);
        }
        let layers = gtk::Overlay::new();
        let browser = gtk::Fixed::new();
        layers.add_overlay(&browser);
        layers.set_overlay_pass_through(&browser, true);
        if let Some(content) = window.default_vbox() {
            content.pack_start(&layers, true, true, 0);
            content.show_all();
        }
        let _ = window.set_ignore_cursor_events(true);
        Panel { window, layers, browser }
    }

    fn id(&self) -> Option<u32> {
        match self.window.window_handle().ok()?.as_raw() {
            RawWindowHandle::Xlib(handle) => Some(handle.window as u32),
            RawWindowHandle::Xcb(handle) => Some(handle.window.get()),
            _ => None,
        }
    }

    pub fn page_view(&self, builder: WebViewBuilder) -> wry::Result<WebView> {
        builder.build_gtk(&self.layers)
    }

    pub fn child_view(&self, builder: WebViewBuilder) -> wry::Result<WebView> {
        builder.build_gtk(&self.browser)
    }

    /// How many screen units a CSS pixel has.
    pub fn scale(&self) -> f64 {
        self.window.scale_factor()
    }

    /// Covers the game, or the main display when the game has no window.
    pub fn cover(&self, area: Option<Rect>) {
        let whole = || {
            let monitor = self.window.primary_monitor();
            let size = monitor.or_else(|| self.window.available_monitors().next())?.size();
            Some(Rect { x: 0.0, y: 0.0, width: size.width.into(), height: size.height.into() })
        };
        let Some(area) = area.or_else(whole) else { return };
        self.window.set_outer_position(PhysicalPosition::new(area.x, area.y));
        self.window.set_inner_size(PhysicalSize::new(area.width, area.height));
    }

    pub fn show(&self) {
        self.window.gtk_window().show();
        with_server(|server| server.raise(self.id()?).ok());
    }

    pub fn hide(&self) {
        self.window.gtk_window().hide();
    }

    pub fn take_input(&self) {
        let _ = self.window.set_ignore_cursor_events(false);
        // GTK sends its requests later, and the X server gives no input to a window that is not shown yet
        while gtk::events_pending() {
            gtk::main_iteration_do(false);
        }
        if let Some(display) = gtk::gdk::Display::default() {
            display.sync();
        }
        with_server(|server| server.focus(self.id()?).ok());
    }

    /// Lets the mouse through again. With a game, that game also gets the keyboard back.
    pub fn give_up_input(&self, game: Option<Game>) {
        let _ = self.window.set_ignore_cursor_events(true);
        if let Some(Game(window)) = game {
            with_server(|server| server.focus(window).ok());
        }
        self.hide();
    }

    pub fn raise_dialogs(&self) {}
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Game(u32);

impl Game {
    /// The game's window in pixels.
    pub fn bounds(self) -> Option<Rect> {
        with_server(|server| server.bounds(self.0).ok())
    }
}

/// Finds out whether the game is the active program.
#[derive(Default)]
pub struct Finder {}

impl Finder {
    pub fn front(&mut self, title: &str) -> Front {
        let front = with_server(|server| {
            let window = server.number(server.root, server.active_window)?;
            if server.number(window, server.process) == Some(std::process::id()) {
                return Some(Front::Own);
            }
            (server.title(window)? == title).then_some(Front::Game(Game(window)))
        });
        front.unwrap_or(Front::Other)
    }
}
