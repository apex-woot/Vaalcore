//! The messages of `app/ipc/types.ts` that the page sends and this host uses.

use std::time::Duration;

use serde::Deserialize;
use serde::de::{DeserializeOwned, IgnoredAny};
use serde_json::Value;

/// A message that the page sends. An unknown name and a missing field are errors.
#[derive(Deserialize)]
#[serde(tag = "name", content = "payload")]
pub enum PageEvent {
    #[serde(rename = "CLIENT->MAIN::save-config", rename_all = "camelCase")]
    SaveConfig {
        contents: String,
        /// The page got no config.json, so these settings are not the user's.
        #[serde(default)]
        is_file_unread: bool,
    },
    #[serde(rename = "CLIENT->MAIN::config-repaired")]
    ConfigRepaired,
    #[serde(rename = "CLIENT->MAIN::update-host-config")]
    UpdateHostConfig(Box<HostConfig>),
    #[serde(rename = "CLIENT->MAIN::user-action")]
    UserAction(UserAction),
    #[serde(rename = "CLIENT->MAIN::log-entry")]
    LogEntry { level: String, message: String },
    #[serde(rename = "CLIENT->MAIN::write-data")]
    WriteData(WriteData),
    #[serde(rename = "OVERLAY->MAIN::render-state", rename_all = "camelCase")]
    RenderState { should_show: bool },
    #[serde(rename = "OVERLAY->MAIN::focus-game")]
    FocusGame,
    #[serde(rename = "OVERLAY->MAIN::focus-overlay")]
    FocusOverlay,
    /// The answer is an `item-copied` with the same id.
    #[serde(rename = "OVERLAY->MAIN::copy-item")]
    CopyItem { id: String, at: Option<Point> },
    #[serde(rename = "OVERLAY->MAIN::track-area")]
    TrackArea(TrackArea),
    #[serde(rename = "OVERLAY->MAIN::controller-press")]
    ControllerPress { buttons: Vec<u32> },
    /// What this host leaves out on purpose: it has one page, it does not read the screen, and it has no account on
    /// Kalandra's website and no shortcut portal of Wayland.
    #[serde(
        rename = "CLIENT->MAIN::used-recently",
        alias = "OVERLAY->MAIN::read-text",
        alias = "OVERLAY->MAIN::reading-shown",
        alias = "CLIENT->MAIN::account-action",
        alias = "CLIENT->MAIN::price-sample",
        alias = "CLIENT->MAIN::configure-desktop-shortcuts"
    )]
    LeftOut(IgnoredAny),
}

impl PageEvent {
    /// Reads the JSON text of a message, or returns an error that names the message.
    pub fn read(text: &str) -> Result<Self, String> {
        serde_json::from_str(text).map_err(|error| {
            let message: Value = serde_json::from_str(text).unwrap_or_default();
            format!("{}: {error}", message["name"])
        })
    }
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "kebab-case")]
pub enum UserAction {
    Quit,
    OpenSetup,
    StashSearch {
        text: String,
    },
    /// This host does not update itself.
    #[serde(alias = "update-and-restart")]
    CheckForUpdate,
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "kebab-case")]
pub enum WriteData {
    /// The start of a session has a name, and its end has none.
    Session { start: bool, name: Option<String> },
    /// This host does not collect item data.
    #[serde(alias = "client-log-event")]
    LogItem,
}

/// The settings. A value that is missing or wrong is listed in `problems` and has the default of the page, so that the
/// others, such as the hotkeys, still work.
#[derive(Deserialize)]
#[serde(try_from = "Value")]
pub struct HostConfig {
    pub shortcuts: Vec<Shortcut>,
    pub controller_actions: Vec<ControllerAction>,
    pub restore_clipboard: bool,
    /// Milliseconds that the game gets to copy an item before the first look at the clipboard.
    pub initial_delay: f64,
    pub client_log: Option<String>,
    pub stash_scroll: bool,
    pub overlay_key: String,
    pub window_title: String,
    pub read_client_log: bool,
    pub always_show_overlay: bool,
    pub start_with_game: bool,
    /// None from a page that could not read the saved settings.
    pub builtin_browser: Option<bool>,
    pub problems: Vec<String>,
}

impl TryFrom<Value> for HostConfig {
    type Error = &'static str;

    fn try_from(payload: Value) -> Result<Self, Self::Error> {
        if !payload.is_object() {
            return Err("the settings are not an object");
        }
        let mut fields = Fields { payload, problems: Vec::new() };
        Ok(HostConfig {
            shortcuts: fields.list("shortcuts"),
            controller_actions: fields.list("controllerActions"),
            restore_clipboard: fields.value("restoreClipboard", false),
            initial_delay: fields.value("initialDelay", 48.0),
            client_log: fields.value("clientLog", None),
            stash_scroll: fields.value("stashScroll", true),
            overlay_key: fields.value("overlayKey", "Shift + Space".into()),
            window_title: fields.value("windowTitle", "Path of Exile 2".into()),
            read_client_log: fields.value("readClientLog", false),
            always_show_overlay: fields.value("alwaysShowOverlay", false),
            builtin_browser: fields.value("builtinBrowser", None),
            // The only one that the page may leave out
            start_with_game: fields.payload.get("startWithGame").is_some()
                && fields.value("startWithGame", false),
            problems: fields.problems,
        })
    }
}

/// Reads each field of an object by itself.
struct Fields {
    payload: Value,
    problems: Vec<String>,
}

impl Fields {
    fn value<T: DeserializeOwned>(&mut self, name: &str, default: T) -> T {
        let Some(value) = self.payload.get(name) else {
            self.problems.push(format!("{name} is missing"));
            return default;
        };
        T::deserialize(value).unwrap_or_else(|error| {
            self.problems.push(format!("{name}: {error}"));
            default
        })
    }

    fn list<T: DeserializeOwned>(&mut self, name: &str) -> Vec<T> {
        let entries: Vec<Value> = self.value(name, Vec::new());
        let entries = entries.iter().enumerate().filter_map(|(index, entry)| {
            let read = T::deserialize(entry);
            read.map_err(|error| self.problems.push(format!("{name}[{index}]: {error}"))).ok()
        });
        entries.collect()
    }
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

/// The area that the mouse was in during a copy, in CSS pixels of the screen.
#[derive(Clone, Copy, Debug, Default, PartialEq, serde::Serialize)]
pub struct CursorArea {
    pub left: f64,
    pub top: f64,
    pub right: f64,
    pub bottom: f64,
}

impl CursorArea {
    /// The smallest area with all of the places, or the corner of the screen without one.
    pub fn around(places: &[Point]) -> Self {
        let [first, rest @ ..] = places else { return Self::default() };
        let start = CursorArea { left: first.x, top: first.y, right: first.x, bottom: first.y };
        rest.iter().fold(start, |area, place| CursorArea {
            left: area.left.min(place.x),
            top: area.top.min(place.y),
            right: area.right.max(place.x),
            bottom: area.bottom.max(place.y),
        })
    }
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

#[cfg(test)]
pub mod tests {
    use serde_json::json;

    use super::*;

    /// The examples that `app/renderer/specs/web/host-contract.test.ts` writes with the types of `app/ipc/`.
    pub fn contract() -> Value {
        serde_json::from_str(include_str!("contract.json")).unwrap()
    }

    pub fn field_names(value: &Value) -> Vec<&String> {
        value.as_object().unwrap().keys().collect()
    }

    fn page_messages() -> Vec<Value> {
        contract()["pageMessages"].as_array().unwrap().clone()
    }

    /// Returns what the host would log for a message.
    fn problems(message: &Value) -> Vec<String> {
        match PageEvent::read(&message.to_string()) {
            Ok(PageEvent::UpdateHostConfig(config)) => config.problems,
            Ok(_) => Vec::new(),
            Err(error) => vec![error],
        }
    }

    /// Returns the JSON pointers of the fields inside a value, each before the fields inside it.
    fn fields(value: &Value, path: &str) -> Vec<String> {
        let inside: Vec<(String, &Value)> = match value {
            Value::Object(map) => map.iter().map(|(name, value)| (name.clone(), value)).collect(),
            Value::Array(list) => {
                list.iter().enumerate().map(|(index, value)| (index.to_string(), value)).collect()
            }
            _ => Vec::new(),
        };
        let nested = inside.into_iter().flat_map(|(name, value)| {
            let path = format!("{path}/{name}");
            let nested = fields(value, &path);
            std::iter::once(path).chain(nested)
        });
        nested.collect()
    }

    #[test]
    fn reads_each_message_of_the_page() {
        for message in page_messages() {
            assert_eq!(problems(&message), [""; 0], "{message}");
        }
    }

    /// A new or renamed field in `app/ipc/` fails here. Read it, or add it to this list when this host has no use for it.
    #[test]
    fn reads_each_field_except_these() {
        let mut unread: Vec<String> = Vec::new();
        for message in page_messages() {
            let name = message["name"].as_str().unwrap();
            if matches!(PageEvent::read(&message.to_string()), Ok(PageEvent::LeftOut(_))) {
                continue;
            }
            for field in fields(&message["payload"], "") {
                if unread
                    .iter()
                    .any(|path| format!("{name}{field}/").starts_with(&format!("{path}/")))
                {
                    continue;
                }
                let mut wrong = message.clone();
                // No type that the host reads can be made from it
                *wrong["payload"].pointer_mut(&field).unwrap() = json!([[]]);
                if problems(&wrong).is_empty() {
                    unread.push(format!("{name}{field}"));
                }
            }
        }
        unread.sort();
        assert_eq!(
            unread,
            [
                "CLIENT->MAIN::update-host-config/browserLink",
                "CLIENT->MAIN::update-host-config/currencyFlip",
                "CLIENT->MAIN::update-host-config/expeditionPrices",
                "CLIENT->MAIN::update-host-config/hideOverlayOnBlur",
                "CLIENT->MAIN::update-host-config/language",
                "CLIENT->MAIN::update-host-config/libraryOutputPath",
                "CLIENT->MAIN::update-host-config/logItems",
                "CLIENT->MAIN::update-host-config/logKeys",
                "CLIENT->MAIN::update-host-config/stashCapture",
                "CLIENT->MAIN::write-data/data",
                "CLIENT->MAIN::write-data/header",
                "CLIENT->MAIN::write-data/text",
                "OVERLAY->MAIN::track-area/dpr",
            ]
        );
    }

    #[test]
    fn names_a_message_that_it_cannot_read() {
        let problem = |message: Value| problems(&message).join("");
        let unknown = problem(json!({ "name": "OVERLAY->MAIN::new", "payload": {} }));
        assert!(unknown.starts_with("\"OVERLAY->MAIN::new\": unknown variant"), "{unknown}");
        let missing = problem(json!({ "name": "CLIENT->MAIN::save-config", "payload": {} }));
        let expected = "\"CLIENT->MAIN::save-config\": missing field `contents`";
        assert!(missing.starts_with(expected), "{missing}");
        assert_eq!(problem(json!("")).split(':').next(), Some("null"));
    }

    #[test]
    fn keeps_the_settings_that_it_can_read() {
        let messages = page_messages();
        let message =
            messages.iter().find(|message| message["name"] == "CLIENT->MAIN::update-host-config");
        let mut payload = message.unwrap()["payload"].clone();
        let count = payload["shortcuts"].as_array().unwrap().len();
        payload["shortcuts"][1]["action"]["type"] = json!("new-action");
        payload["restoreClipboard"] = json!("yes");
        let map = payload.as_object_mut().unwrap();
        map.remove("windowTitle");
        map.remove("startWithGame");

        let config = HostConfig::try_from(payload).unwrap();

        assert_eq!(config.shortcuts.len(), count - 1);
        assert_eq!(config.controller_actions.len(), 1);
        assert_eq!(config.overlay_key, "Alt + Space");
        assert_eq!(config.window_title, "Path of Exile 2");
        assert!(!config.restore_clipboard && !config.start_with_game);
        let names: Vec<_> = config.problems.iter().map(|line| line.split(' ').next()).collect();
        assert_eq!(
            names,
            [Some("shortcuts[1]:"), Some("restoreClipboard:"), Some("windowTitle")],
            "{:?}",
            config.problems
        );
        assert_eq!(HostConfig::try_from(json!({})).unwrap().problems.len(), 11);
        // Defaults in place of all settings would turn off every hotkey
        assert!(HostConfig::try_from(Value::Null).is_err());
    }
}
