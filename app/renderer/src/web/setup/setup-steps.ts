import type { BrowserLinkState } from "@ipc/browser-link";
import { isTabStarted } from "@/web/appraiser/setup";
import type { Config } from "@/web/Config";
import { overlayPrices } from "@/web/screen-reading/price-overlay";
import { isVaalcore } from "@/web/vaalcore";

export const STEPS = [
  "extension",
  "login",
  "account",
  "overlays",
  "tab",
] as const;
export type StepId = (typeof STEPS)[number];

/** Returns the steps that the user sees. Vaalcore has no browser extension and no appraiser of a whole tab. */
export function shownSteps(): StepId[] {
  return STEPS.filter(
    (step) => !isVaalcore() || (step !== "extension" && step !== "tab"),
  );
}

/** Returns which steps of the guided setup are done, also by a user who never opened it. */
export function doneSteps(
  config: Config,
  { isConnected, isSignedIn, isAppSignedIn }: BrowserLinkState,
): Record<StepId, boolean> {
  const hasAccount = config.accountName.includes("#");
  return {
    account: Boolean(config.leagueId) && hasAccount,
    // The sign-in of the built-in browser needs no extension
    extension: isConnected || isAppSignedIn,
    login: isSignedIn === true || isAppSignedIn,
    overlays: Object.values(overlayPrices(config)).some(Boolean),
    tab: isTabStarted(config) && hasAccount,
  };
}

/** Returns the first shown step after `current` that is not done, or null. */
export function nextStep(
  done: Record<StepId, boolean>,
  current?: StepId,
): StepId | null {
  const steps = shownSteps();
  const from = current === undefined ? 0 : steps.indexOf(current) + 1;
  return steps.slice(from).find((step) => !done[step]) ?? null;
}
