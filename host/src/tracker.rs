//! Follows the mouse while the price check window is shown: the overlay opens for the mouse, or closes when it leaves.

use crate::keys::Mods;
use crate::messages::{Point, TrackArea};

#[derive(Debug, PartialEq)]
pub enum Step {
    Nothing,
    Hide,
    Open,
    /// Opens the overlay for good: a click means that the user works in the window.
    Pin,
    Close,
}

pub struct Tracker {
    track: TrackArea,
    last: Option<Point>,
}

impl Tracker {
    pub fn new(track: TrackArea) -> Self {
        Tracker { track, last: None }
    }

    /// Returns what to do for the mouse at a place, in CSS pixels of the screen.
    pub fn look(&mut self, place: Point, mods: Mods, is_pressed: bool, is_open: bool) -> Step {
        if is_pressed && self.track.area.contains(place) {
            return Step::Pin;
        }
        // Only a move counts, since the window can open under a mouse that rests
        let last = self.last.replace(place);
        if last.is_none() || last == Some(place) {
            return Step::Nothing;
        }
        let held = if mods.ctrl {
            "Ctrl"
        } else if mods.alt {
            "Alt"
        } else {
            ""
        };
        let is_inside = self.track.area.contains(place);
        if !is_open && held != self.track.hold_key {
            let from = self.track.from;
            let distance = (place.x - from.x).hypot(place.y - from.y);
            return if distance > self.track.close_threshold { Step::Hide } else { Step::Nothing };
        }
        match (is_inside, is_open) {
            (true, false) => Step::Open,
            (false, true) => Step::Close,
            _ => Step::Nothing,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::messages::Rect;

    fn step(x: f64, ctrl: bool, is_open: bool) -> Step {
        let area = Rect { x: 500.0, y: 0.0, width: 300.0, height: 800.0 };
        let from = Point { x: 100.0, y: 100.0 };
        let mut tracker =
            Tracker::new(TrackArea { hold_key: "Ctrl".into(), close_threshold: 40.0, from, area });
        let mods = Mods { ctrl, ..Mods::default() };
        assert_eq!(tracker.look(from, mods, false, is_open), Step::Nothing);
        tracker.look(Point { x, y: 100.0 }, mods, false, is_open)
    }

    #[test]
    fn opens_and_closes_for_the_mouse() {
        assert_eq!(step(120.0, false, false), Step::Nothing);
        assert_eq!(step(200.0, false, false), Step::Hide);
        assert_eq!(step(200.0, true, false), Step::Nothing);
        assert_eq!(step(600.0, true, false), Step::Open);
        assert_eq!(step(600.0, false, true), Step::Nothing);
        assert_eq!(step(200.0, false, true), Step::Close);
    }
}
