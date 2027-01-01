/** Returns whether the program behind the page is the one in `host/`, whose `bridge.js` sets the value, and not Kalandra's `main/`. */
export function isVaalcore(): boolean {
  return "vaalcoreHost" in globalThis;
}

/** Returns whether the delay before the clipboard is read does anything. Vaalcore reads the clipboard once it has changed, where the system tells it so. */
export function hasCopyDelay(): boolean {
  const { vaalcoreHost } = globalThis as {
    vaalcoreHost?: { hasCopyDelay?: boolean };
  };
  return !isVaalcore() || vaalcoreHost?.hasCopyDelay === true;
}
