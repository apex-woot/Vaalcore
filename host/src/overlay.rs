//! Decides when the overlay is on the screen, and whether it or the game gets the input.

use std::mem;
use std::time::{Duration, Instant};

use serde_json::json;

use crate::keys::Mods;
use crate::messages::Rect;
use crate::platform::{self, Finder, Front, Game, Panel};
use crate::views::Views;

/// How long the page shows its notice when the game starts.
const NOTICE_TIME: Duration = Duration::from_secs(4);
/// How long only Alt is held before the overlay hides. The game then shows the names of the items on the ground.
const ALT_TIME: Duration = Duration::from_millis(275);
const COVER_TIME: Duration = Duration::from_secs(1);

pub struct Overlay {
    pub panel: Panel,
    pub views: Views,
    pub title: String,
    pub stays_visible: bool,
    /// Whether the page draws anything while the game has the input.
    pub has_content: bool,
    finder: Finder,
    game: Option<Game>,
    is_game_active: bool,
    is_open: bool,
    is_shown: bool,
    notice_ends: Option<Instant>,
    covered: Option<Instant>,
    alt: Alt,
}

impl Overlay {
    pub fn new(panel: Panel, views: Views) -> Self {
        Overlay {
            panel,
            views,
            title: "Path of Exile 2".into(),
            stays_visible: false,
            has_content: false,
            finder: Finder::default(),
            game: None,
            is_game_active: false,
            is_open: false,
            is_shown: false,
            notice_ends: None,
            covered: None,
            alt: Alt::default(),
        }
    }

    pub fn is_open(&self) -> bool {
        self.is_open
    }

    pub fn is_game_active(&self) -> bool {
        self.is_game_active
    }

    pub fn game_has_input(&self) -> bool {
        self.is_game_active && !self.is_open
    }

    pub fn game_bounds(&self) -> Option<Rect> {
        self.game?.bounds()
    }

    pub fn show_notice(&mut self) {
        self.notice_ends = Some(Instant::now() + NOTICE_TIME);
        self.update();
    }

    pub fn toggle(&mut self) {
        if self.is_open { self.close() } else { self.open() }
    }

    pub fn open(&mut self) {
        if self.is_open {
            return;
        }
        self.is_open = true;
        self.update();
        self.panel.take_input();
        let _ = self.views.page.focus();
        self.send_focus();
    }

    /// Gives the input back to the game.
    pub fn close(&mut self) {
        if !self.is_open {
            return;
        }
        self.is_open = false;
        self.is_shown = false;
        self.panel.give_up_input(self.game.filter(|_| self.is_game_active));
        self.send_focus();
        self.update();
    }

    pub fn send_focus(&self) {
        let state = json!({"game": self.game_has_input(), "overlay": self.is_open});
        self.views.send("MAIN->OVERLAY::focus-change", state);
    }

    /// Looks at what the user does. It returns whether the game became the active program.
    pub fn look(&mut self) -> bool {
        let front = self.finder.front(&self.title);
        let is_active = match front {
            Front::Game(game) => {
                self.game = Some(game);
                true
            }
            Front::Own => self.is_game_active,
            Front::Other => false,
        };
        let has_changed = is_active != self.is_game_active;
        if has_changed {
            self.is_game_active = is_active;
            if self.is_open {
                self.is_open = false;
                self.is_shown = false;
                self.panel.give_up_input(None);
            }
            self.send_focus();
        }
        if self.is_open {
            self.panel.raise_dialogs();
        }
        let watches_alt = self.is_shown && self.game_has_input();
        if let Some(is_visible) = self.alt.look(watches_alt, platform::mods()) {
            self.views.send("MAIN->OVERLAY::visibility", json!({"isVisible": is_visible}));
        }
        self.update();
        has_changed && is_active
    }

    /// Alt that belongs to a hotkey hides nothing.
    pub fn hotkey_pressed(&mut self) {
        self.alt.key = AltKey::Used;
    }

    pub fn update(&mut self) {
        let is_notice = self.notice_ends.is_some_and(|end| end > Instant::now());
        let has_reason = self.has_content || is_notice || self.alt.is_hidden;
        let is_shown = self.is_open || self.stays_visible || (self.is_game_active && has_reason);
        // ponytail: one look per second at a moved window
        if is_shown
            && (!self.is_shown || self.covered.is_none_or(|time| time.elapsed() > COVER_TIME))
        {
            self.panel.cover(self.game_bounds());
            self.covered = Some(Instant::now());
        }
        if is_shown && !self.is_shown {
            self.panel.show();
        } else if !is_shown && self.is_shown {
            self.panel.hide();
        }
        self.is_shown = is_shown;
    }
}

#[derive(Debug, Default, PartialEq)]
enum AltKey {
    #[default]
    Released,
    HeldSince(Instant),
    /// A hotkey used it, so it hides nothing until it is released.
    Used,
}

/// Follows an Alt key that is held alone.
#[derive(Default)]
struct Alt {
    key: AltKey,
    is_hidden: bool,
}

impl Alt {
    /// Returns whether the page must show itself, when that changes.
    fn look(&mut self, is_watched: bool, mods: Mods) -> Option<bool> {
        if !mods.alt {
            self.key = AltKey::Released;
        }
        if !is_watched || mods != Mods::ALT {
            return mem::take(&mut self.is_hidden).then_some(true);
        }
        if self.key == AltKey::Released {
            self.key = AltKey::HeldSince(Instant::now());
        }
        let is_due = matches!(self.key, AltKey::HeldSince(start) if start.elapsed() >= ALT_TIME);
        (is_due && !mem::replace(&mut self.is_hidden, true)).then_some(false)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hides_while_only_alt_is_held() {
        let mut alt = Alt::default();
        assert_eq!(alt.look(true, Mods::ALT), None);
        alt.key = AltKey::HeldSince(Instant::now() - ALT_TIME);
        assert_eq!(alt.look(true, Mods::ALT), Some(false));
        assert_eq!(alt.look(true, Mods::ALT), None);
        assert_eq!(alt.look(true, Mods::default()), Some(true));
        assert_eq!(alt.look(true, Mods::default()), None);
    }

    #[test]
    fn stays_for_the_alt_of_a_hotkey() {
        let mut alt = Alt { key: AltKey::Used, is_hidden: false };
        assert_eq!(alt.look(true, Mods::ALT), None);
        assert_eq!(alt.key, AltKey::Used);
        alt.look(true, Mods::default());
        assert_eq!(alt.key, AltKey::Released);
    }
}
