import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { h, nextTick, ref, shallowReactive } from "vue";
import {
  createApp,
  descendants,
  fakeNode,
  type FakeNode,
} from "@specs/fake-page";
import { settle } from "./held-requests";
import type { ItemCheckWidget } from "@/web/item-check/widget";
import WidgetItemCheck from "@/web/item-check/WidgetItemCheck.vue";

const page = vi.hoisted(() => ({
  copy: (() => {}) as (event: object) => void,
  /** What the parser reads in each text. It differs before and after the trade lists are there. */
  read: (text: string) => text,
  lists: Promise.withResolvers<void>(),
}));
vi.mock("@/web/background/IPC", () => ({
  MainProcess: {
    onEvent: (_name: string, listener: typeof page.copy) => {
      page.copy = listener;
    },
  },
}));
vi.mock("@/assets/data", () => ({
  tradeListsLoading: () => page.lists.promise,
}));
vi.mock("@/parser", async () => {
  const { ok } = await import("neverthrow");
  return {
    ItemCategory: {},
    ItemRarity: {},
    parseClipboard: (text: string) =>
      ok({ info: { refName: page.read(text) } }),
  };
});
vi.mock("@/web/item-check/hotkeyable-actions", () => ({
  registerActions: () => {},
}));
vi.mock("@/web/map-check/MapCheck.vue", () => ({
  default: { render: () => null },
}));
vi.mock("@/web/item-check/ItemInfo.vue", () => ({
  default: {
    props: ["item"],
    render: ({ item }: { item: { info: { refName: string } } }) =>
      h("div", item.info.refName),
  },
}));
vi.mock("@/web/overlay/Widget.vue", () => ({
  default: {
    setup: (_: unknown, { slots }: { slots: { default(): unknown } }) =>
      slots.default,
  },
}));

let config: ItemCheckWidget;
let root: FakeNode;
let app: ReturnType<typeof createApp>;
const shown = () =>
  descendants(root)
    .map(({ text }) => text)
    .join(" ");

beforeEach(() => {
  page.read = (text) => `${text} without lists`;
  page.lists = Promise.withResolvers();
  config = shallowReactive<ItemCheckWidget>({
    wmId: 1,
    wmType: "item-check",
    wmTitle: "",
    wmWants: "hide",
    wmZorder: "exclusive",
    wmFlags: [],
    hotkey: null,
    wikiKey: null,
    poedbKey: null,
    craftOfExileKey: null,
    filterBladeKey: null,
    stashSearchKey: null,
    samePricedKey: null,
    samePricedType: "both",
    maps: { profile: 1, showNewStats: false, selectedStats: [] },
  });
  vi.stubGlobal("window", { screenX: 0 });
  root = fakeNode("root");
  app = createApp(WidgetItemCheck, { config });
  app.provide("wm", {
    size: ref({ width: 1920, height: 1080 }),
    poePanelWidth: ref(600),
    show: () => (config.wmWants = "show"),
  });
  app.mount(root);
});
afterEach(() => {
  app.unmount();
  vi.unstubAllGlobals();
});

async function copy(clipboard: string) {
  page.copy({ target: "item-check", clipboard, position: { x: 1, y: 2 } });
  await nextTick();
}
async function listsArrive() {
  page.read = (text) => `${text} with lists`;
  page.lists.resolve();
  await settle();
}

it("shows an item at once, and reads the last one again with the trade lists", async () => {
  await copy("ring");
  expect(shown()).toContain("ring without lists");
  await copy("axe");

  await listsArrive();

  expect(shown()).toContain("axe with lists");
  expect(config.wmWants).toBe("show");
});

it("leaves an item that the user closed", async () => {
  await copy("ring");
  config.wmWants = "hide";

  await listsArrive();

  expect(shown()).not.toContain("with lists");
  expect(config.wmWants).toBe("hide");
});
