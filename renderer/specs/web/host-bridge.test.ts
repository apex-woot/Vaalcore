import fs from "fs";
import vm from "vm";
import { beforeEach, expect, it, vi } from "vitest";

const BRIDGE = fs.readFileSync("../host/src/bridge.js", "utf8");
let posted: unknown[];
let press: (event: object) => void;
let host: { setOverlayKey(key: string): void };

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
  vm.runInNewContext(BRIDGE, { window, HTMLElement: function () {} });
  host = window.vaalcoreHost as typeof host;
  host.setOverlayKey("Shift + Space");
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
