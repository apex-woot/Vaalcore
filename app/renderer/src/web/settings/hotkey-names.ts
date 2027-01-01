/** The hotkeys that differ per system, since only Vaalcore on a Mac can take a middle click from the game. */

/** The middle mouse button in a hotkey, as `host/src/keys.rs` reads it. `KeyToCode` lacks it, since it is no key. */
export const MIDDLE_CLICK = "MiddleClick";

export function hasMiddleClick(): boolean {
  const { vaalcoreHost } = globalThis as {
    vaalcoreHost?: { hasMiddleClick?: boolean };
  };
  return vaalcoreHost?.hasMiddleClick === true;
}

/** Returns the default hotkeys that read an item. Y is the only letter that no default control of the game uses. */
export function itemHotkeys() {
  const key = hasMiddleClick() ? MIDDLE_CLICK : "Y";
  return {
    key,
    locked: `Ctrl + Shift + ${key}`,
    askAi: `Ctrl + Alt + ${key}`,
  };
}

/** Returns a hotkey as the user reads it. */
export function hotkeyText(hotkey: string, t: (key: string) => string): string {
  return hotkey.replace(MIDDLE_CLICK, t("settings.middle_click"));
}
