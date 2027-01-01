import fs from "fs";
import vm from "vm";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

const BRIDGE = fs.readFileSync("../../host/src/bridge.js", "utf8");
let posted: unknown[];
let press: (event: object) => void;
let host: { setOverlayKey(key: string): void };
let FakeElement: { prototype: object };

beforeEach(() => {
  posted = [];
  const window: Record<string, unknown> = {
    ipc: { postMessage: (text: string) => posted.push(JSON.parse(text)) },
    addEventListener(_type: string, listener: (event: object) => void) {
      press = (event) =>
        listener({
          target: {},
          preventDefault: vi.fn(),
          stopImmediatePropagation: vi.fn(),
          ...event,
        });
    },
  };
  vi.useFakeTimers();
  FakeElement = function () {};
  vm.runInNewContext(BRIDGE, {
    window,
    HTMLElement: FakeElement,
    URL,
    setInterval,
    clearInterval,
  });
  host = window.vaalcoreHost as typeof host;
  host.setOverlayKey("Shift + Space");
});

afterEach(() => {
  vi.useRealTimers();
});

const space = { key: " ", code: "Space", shiftKey: true };
const textField = { selectionStart: 0 };

it("closes the overlay with the overlay key, but not while the user types", () => {
  press({ ...space, target: textField });
  expect(posted).toEqual([]);
  press(space);
  expect(posted).toEqual([{ kind: "close" }]);
});

it("closes the overlay with a middle click only when it is the overlay key", () => {
  const click = { button: 1, ctrlKey: true };
  press(click);
  host.setOverlayKey("Ctrl + MiddleClick");
  press({ ...click, button: 0 });
  press({ ...click, ctrlKey: false });
  expect(posted).toEqual([]);
  press(click);
  expect(posted).toEqual([{ kind: "close" }]);
  host.setOverlayKey("");
  press({ button: 0 });
  expect(posted).toHaveLength(1);
});

it("closes the overlay with Escape and Ctrl + W also from a text field", () => {
  press({ key: "Escape", code: "Escape", target: textField });
  press({ key: "w", code: "KeyW", ctrlKey: true, target: textField });
  expect(posted).toHaveLength(2);
});

it("closes the browser when its element leaves the page, and opens it again", () => {
  const url = "https://www.pathofexile.com/trade2";
  const place = { x: 1, y: 2, width: 300, height: 400 };
  const addView = () =>
    Object.assign(Object.create(FakeElement.prototype), {
      localName: "webview",
      isConnected: true,
      getBoundingClientRect: () => place,
    });
  const opened = [
    { kind: "browser-place", place },
    { kind: "browser-open", url },
  ];
  const view = addView();
  Object.assign(view, { src: url });
  vi.advanceTimersByTime(1000);
  expect(posted).toEqual(opened);

  view.isConnected = false;
  vi.advanceTimersByTime(1000);
  expect(posted).toEqual([...opened, { kind: "browser-close" }]);
  expect(vi.getTimerCount()).toBe(0);

  posted.length = 0;
  Object.assign(addView(), { src: url });
  expect(posted).toEqual(opened);
});
