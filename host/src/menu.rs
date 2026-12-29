//! The icon in the menu bar or tray.

use std::error::Error;
use std::path::Path;

use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{Icon, TrayIcon, TrayIconBuilder};

use crate::keys::MIDDLE_CLICK;

pub const PERMISSION: &str = "permission";
pub const OPEN: &str = "open";
pub const SETTINGS: &str = "settings";
pub const BOOST: &str = "boost";
pub const COPY_LOG: &str = "copy-log";
pub const FOLDER: &str = "folder";
pub const QUIT: &str = "quit";

/// A separate Mac app that starts the game.
pub const BOOST_APP: &str = "/Applications/PoE2 Boost (Standalone).app";

pub struct TrayMenu {
    tray: TrayIcon,
    menu: Menu,
    open: MenuItem,
    permission: MenuItem,
}

fn icon() -> Option<Icon> {
    let bytes: &[u8] = include_bytes!("../icons/tray.png");
    let mut decoder = png::Decoder::new(std::io::Cursor::new(bytes));
    decoder.set_transformations(
        png::Transformations::normalize_to_color8() | png::Transformations::ALPHA,
    );
    let mut reader = decoder.read_info().ok()?;
    let mut pixels = vec![0; reader.output_buffer_size()?];
    let frame = reader.next_frame(&mut pixels).ok()?;
    Icon::from_rgba(pixels, frame.width, frame.height).ok()
}

impl TrayMenu {
    pub fn new(on_choice: impl Fn(String) + Send + Sync + 'static) -> Result<Self, Box<dyn Error>> {
        MenuEvent::set_event_handler(Some(std::sync::Arc::new(move |event: MenuEvent| {
            on_choice(event.id.0)
        })));
        let item = |id: &str, text: &str| MenuItem::with_id(id, text, true, None);
        let open = item(OPEN, "Open Overlay");
        let menu = Menu::with_items(&[
            &open,
            &item(SETTINGS, "Settings..."),
            &PredefinedMenuItem::separator(),
            &item(COPY_LOG, "Copy Log"),
            &item(FOLDER, "Open Config Folder"),
            &PredefinedMenuItem::separator(),
            &item(QUIT, concat!("Quit Vaalcore ", env!("CARGO_PKG_VERSION"))),
        ])?;
        if cfg!(target_os = "macos") && Path::new(BOOST_APP).exists() {
            menu.insert(&item(BOOST, "Start Path of Exile 2 with Boost"), 2)?;
        }
        let mut builder =
            TrayIconBuilder::new().with_menu(Box::new(menu.clone())).with_tooltip("Vaalcore");
        if let Some(icon) = icon() {
            builder = builder.with_icon(icon);
        }
        let tray = builder.build()?;
        Ok(TrayMenu { tray, menu, open, permission: item(PERMISSION, "Allow Accessibility...") })
    }

    pub fn set_overlay_key(&self, key: &str) {
        let key = key.replace(MIDDLE_CLICK, "Middle click");
        self.open.set_text(format!("Open Overlay ({key} in game)"));
    }

    /// Shows that the user must allow the app to press keys.
    pub fn set_needs_permission(&self, is_needed: bool) {
        self.tray.set_title(is_needed.then_some("!"));
        let _ = if is_needed {
            self.menu.prepend(&self.permission)
        } else {
            self.menu.remove(&self.permission)
        };
    }
}
