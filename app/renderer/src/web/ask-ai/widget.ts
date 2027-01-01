import type { Widget } from "../overlay/widgets";
import { itemHotkeys } from "../settings/hotkey-names";
import { isVaalcore } from "../vaalcore";
import type { Provider } from "./assistant";

export interface AskAiWidget extends Widget {
  hotkey: string | null;
  provider: Provider;
}

export function askAiDefault(): AskAiWidget {
  return {
    wmId: 0,
    wmType: "ask-ai",
    wmTitle: "",
    wmWants: "hide",
    wmZorder: "exclusive",
    wmFlags: ["hide-on-blur", "menu::skip"],
    hotkey: itemHotkeys().askAi,
    provider: "claude",
  };
}

/** Returns whether the program behind the page can start an AI program, which only the one in `host/` can. */
export function canAskAi(): boolean {
  return isVaalcore();
}

/** The width of the chat in rem, which the price check adds to the area where the mouse keeps the overlay open. */
export const ASK_AI_REM = 26;
