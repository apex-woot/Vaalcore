import type { ShortcutAction } from "./types";

/** Why a hotkey is not registered: a key name without a code, a key the game uses, a key another program holds, or macOS. */
export type HotkeyFailure =
  | "unknown-key"
  | "game-key"
  | "taken"
  | "no-permission";

export interface UnregisteredHotkey {
  shortcut: string;
  reason: HotkeyFailure;
}

/** The hotkeys of the config that main did not register, sent after each `update-host-config` and each change. */
interface IpcUnregisteredHotkeys {
  name: "MAIN->CLIENT::unregistered-hotkeys";
  payload: { hotkeys: UnregisteredHotkey[] };
}

/** An action that controller buttons start when all of them are down, by their numbers in the Gamepad API. */
export interface ControllerAction {
  buttons: number[];
  action: ShortcutAction["action"];
}

/** The buttons of a controller action were pressed. The page sees them, since the system has no hotkeys for them. */
interface IpcControllerPress {
  name: "OVERLAY->MAIN::controller-press";
  payload: { buttons: number[] };
}

export type IpcHotkeys = IpcUnregisteredHotkeys | IpcControllerPress;
