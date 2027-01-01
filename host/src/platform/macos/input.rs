//! The keys, the mouse and the clipboard.

use std::cell::Cell;
use std::ptr::NonNull;

use block2::RcBlock;
use objc2::rc::Retained;
use objc2::runtime::AnyObject;
use objc2_app_kit::{NSEvent, NSEventMask, NSEventModifierFlags, NSPasteboard};
use objc2_core_foundation::CGPoint;
use objc2_core_graphics::{
    CGEvent, CGEventFlags, CGEventSource, CGEventSourceStateID, CGEventTapLocation, CGEventType,
    CGMouseButton,
};

use crate::keys::{Key, Mods};
use crate::messages::Point;

fn key_code(key: Key) -> u16 {
    match key {
        Key::Ctrl => 0x3B,
        Key::Shift => 0x38,
        Key::Alt => 0x3A,
        Key::Cmd => 0x37,
        Key::A => 0x00,
        Key::C => 0x08,
        Key::F => 0x03,
        Key::V => 0x09,
        Key::Enter => 0x24,
        Key::Escape => 0x35,
        Key::Home => 0x73,
        Key::Delete => 0x75,
        Key::Up => 0x7E,
        Key::Left => 0x7B,
        Key::Right => 0x7C,
    }
}

/// Presses or releases one key while others are held. macOS drops it without the Accessibility permission.
pub fn send_key(key: Key, is_down: bool, held: &[Key]) {
    let mut flags = CGEventFlags::empty();
    for key in held {
        flags |= match key {
            Key::Ctrl => CGEventFlags::MaskControl,
            Key::Shift => CGEventFlags::MaskShift,
            Key::Alt => CGEventFlags::MaskAlternate,
            Key::Cmd => CGEventFlags::MaskCommand,
            _ => CGEventFlags::empty(),
        };
    }
    let source = CGEventSource::new(CGEventSourceStateID::HIDSystemState);
    let event = CGEvent::new_keyboard_event(source.as_deref(), key_code(key), is_down);
    CGEvent::set_flags(event.as_deref(), flags);
    CGEvent::post(CGEventTapLocation::HIDEventTap, event.as_deref());
}

/// Only X11 needs it.
pub fn release_hotkey() {}

pub fn mods() -> Mods {
    let flags = NSEvent::modifierFlags_class();
    Mods {
        ctrl: flags.contains(NSEventModifierFlags::Control),
        shift: flags.contains(NSEventModifierFlags::Shift),
        alt: flags.contains(NSEventModifierFlags::Option),
    }
}

/// Leaves out the middle button, which can still be down from the hotkey that opened the window.
pub fn is_mouse_pressed() -> bool {
    NSEvent::pressedMouseButtons() & !(1 << 2) != 0
}

/// The mouse in points from the top left of the main display.
pub fn cursor() -> Point {
    let place = CGEvent::location(CGEvent::new(None).as_deref());
    Point { x: place.x, y: place.y }
}

pub fn move_mouse(place: Point) {
    let place = CGPoint::new(place.x, place.y);
    let source = CGEventSource::new(CGEventSourceStateID::HIDSystemState);
    let kind = CGEventType::MouseMoved;
    let event = CGEvent::new_mouse_event(source.as_deref(), kind, place, CGMouseButton::Left);
    CGEvent::post(CGEventTapLocation::HIDEventTap, event.as_deref());
}

/// A number that grows with each copy, so a copy of the same text shows too.
pub fn clipboard_count() -> Option<i64> {
    Some(NSPasteboard::generalPasteboard().changeCount() as i64)
}

/// Calls back for each turn of the mouse wheel over other programs, with a positive number for up.
pub struct Wheel {
    block: RcBlock<dyn Fn(NonNull<NSEvent>)>,
    monitor: Option<Retained<AnyObject>>,
}

impl Wheel {
    pub fn new(on_turn: impl Fn(f64) + Send + 'static) -> Self {
        let scrolled = Cell::new(0.0);
        let block = RcBlock::new(move |event: NonNull<NSEvent>| {
            // SAFETY: AppKit keeps the event for the time of the call
            let event = unsafe { event.as_ref() };
            let delta = event.scrollingDeltaY();
            if !event.hasPreciseScrollingDeltas() {
                return on_turn(delta);
            }
            // A trackpad sends many small steps for the distance of one turn of a wheel
            let sum = scrolled.get() + delta / 30.0;
            scrolled.set(if sum.abs() >= 1.0 { 0.0 } else { sum });
            if sum.abs() >= 1.0 {
                on_turn(sum);
            }
        });
        Wheel { block, monitor: None }
    }

    pub fn watch(&mut self, is_on: bool) {
        if is_on && self.monitor.is_none() {
            let mask = NSEventMask::ScrollWheel;
            self.monitor =
                NSEvent::addGlobalMonitorForEventsMatchingMask_handler(mask, &self.block);
        } else if !is_on && let Some(monitor) = self.monitor.take() {
            // SAFETY: this is the monitor that AppKit returned, removed once
            unsafe { NSEvent::removeMonitor(&monitor) };
        }
    }
}
