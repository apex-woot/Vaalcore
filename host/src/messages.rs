//! The messages of `ipc/types.ts` that the page sends and this host uses.

use std::time::Duration;

use serde::Deserialize;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostConfig {
    pub shortcuts: Vec<Shortcut>,
    pub controller_actions: Vec<ControllerAction>,
    pub restore_clipboard: bool,
    /// Milliseconds that the game gets to copy an item before the first look at the clipboard.
    pub initial_delay: f64,
    pub client_log: Option<String>,
    pub game_config: Option<String>,
    pub stash_scroll: bool,
    pub overlay_key: String,
    pub window_title: String,
    pub read_client_log: bool,
    pub always_show_overlay: bool,
    #[serde(default)]
    pub start_with_game: bool,
}

impl HostConfig {
    pub fn first_delay(&self) -> Duration {
        Duration::from_millis(self.initial_delay.clamp(0.0, 400.0) as u64)
    }
}

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Shortcut {
    pub shortcut: String,
    #[serde(default)]
    pub keep_mod_keys: bool,
    pub action: Action,
}

#[derive(Deserialize)]
pub struct ControllerAction {
    pub buttons: Vec<u32>,
    pub action: Action,
}

#[derive(Clone, Deserialize, PartialEq, Debug)]
#[serde(tag = "type", rename_all = "kebab-case", rename_all_fields = "camelCase")]
pub enum Action {
    CopyItem {
        target: String,
        #[serde(default)]
        focus_overlay: bool,
    },
    TriggerEvent {
        target: String,
    },
    StashSearch {
        text: String,
    },
    ToggleOverlay,
    PasteInChat {
        text: String,
        send: bool,
    },
}

#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, serde::Serialize)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, serde::Serialize)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl Rect {
    pub fn contains(&self, point: Point) -> bool {
        point.x >= self.x
            && point.x < self.x + self.width
            && point.y >= self.y
            && point.y < self.y + self.height
    }
}

/// Where the price check window is, in CSS pixels of the screen.
#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackArea {
    pub hold_key: String,
    pub close_threshold: f64,
    pub from: Point,
    pub area: Rect,
}
