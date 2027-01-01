import { afterEach, beforeEach, expect, it, vi } from "vitest";
import {
  createApp,
  descendants,
  fakeNode,
  type FakeNode,
} from "@specs/fake-page";
import { present } from "@specs/present";
import { setupTests } from "@specs/vitest.setup";
import { init } from "@/web/i18n";
import HotkeyInput from "@/web/settings/HotkeyInput.vue";

let set: ReturnType<typeof vi.fn<(hotkey: string | null) => void>>;

beforeEach(() => {
  setupTests();
  vi.stubGlobal("vaalcoreHost", { hasMiddleClick: true });
  vi.stubGlobal("document", { documentElement: { lang: "" } });
  set = vi.fn();
});

afterEach(() => {
  vi.unstubAllGlobals();
});

async function field(props = {}): Promise<FakeNode> {
  const root = fakeNode("root");
  const app = createApp(HotkeyInput, { ...props, "onUpdate:modelValue": set });
  app.use(await init("en")).mount(root);
  return present(descendants(root).find(({ tag }) => tag === "input"));
}

function click(input: FakeNode, event = {}) {
  const press = input.props.onMousedown as (event: object) => void;
  press({ button: 1, preventDefault() {}, ...event });
}

it("takes a middle click with modifiers, and none without, which the game uses", async () => {
  const input = await field();

  click(input);
  click(input, { button: 0, ctrlKey: true });
  expect(set.mock.calls).toEqual([]);
  click(input, { ctrlKey: true, altKey: true });
  click(input, { shiftKey: true });
  expect(set.mock.calls).toEqual([
    ["Ctrl + Alt + MiddleClick"],
    ["Shift + MiddleClick"],
  ]);
});

it("takes the click alone in a field with its modifier beside it", async () => {
  const input = await field({ noModKeys: true });

  click(input);
  click(input, { ctrlKey: true });
  expect(set.mock.calls).toEqual([["MiddleClick"], ["MiddleClick"]]);
});

it("takes no middle click in a program that cannot take it from the game", async () => {
  vi.stubGlobal("vaalcoreHost", { hasMiddleClick: false });

  click(await field(), { ctrlKey: true });
  expect(set.mock.calls).toEqual([]);
});

it("shows a middle click in words", async () => {
  const { props } = await field({ modelValue: "Ctrl + Shift + MiddleClick" });

  expect(props.placeholder).toBe("Ctrl + Shift + Middle click");
});
