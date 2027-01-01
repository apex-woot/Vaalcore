/** Returns whether the program behind the page is the one in `host/`, whose `bridge.js` sets the value, and not Kalandra's `main/`. */
export function isVaalcore(): boolean {
  return "vaalcoreHost" in globalThis;
}
