import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { computed, h, nextTick, ref, shallowReactive } from "vue";
import { createApp, descendants, fakeNode } from "@specs/fake-page";
import { HeldTradeLists } from "@specs/held-trade-lists";
import { NormalOnTradeOnlyBase, RareItem } from "@specs/Parser/items";
import { priceCheckWidgetMock, setupTests } from "@specs/vitest.setup";
import * as Data from "@/assets/data";
import { setTradeLists } from "@/assets/data/trade-lists";
import type { ParsedItem } from "@/parser";
import { createVirtualItem } from "@/parser/ParsedItem";
import { connectTradeLists } from "@/web/background/TradeData";
import { init } from "@/web/i18n";
import PriceCheckWindow from "@/web/price-check/PriceCheckWindow.vue";

const page = vi.hoisted(() => ({
  copy: (() => {}) as (event: object) => void,
  /** The items that CheckedItem.vue got, which it searches. */
  checked: [] as string[],
}));
vi.mock("@/web/background/IPC", async (importMock) => ({
  ...(await importMock<typeof import("@/web/background/IPC")>()),
  MainProcess: {
    onEvent: (name: string, listener: (event: object) => void) => {
      if (name === "MAIN->CLIENT::item-text") page.copy = listener;
    },
  },
}));
vi.mock("@/web/background/Leagues", async () => {
  const { shallowRef } = await import("vue");
  const selectedId = shallowRef("Standard");
  return { useLeagues: () => ({ selectedId, selected: shallowRef() }) };
});
vi.mock("@/web/price-check/CheckedItem.vue", () => ({
  default: {
    props: ["item"],
    render({ item }: { item: ParsedItem }) {
      page.checked.push(item.info.refName);
      return h("div", `checks ${item.info.refName}`);
    },
  },
}));
const empty = vi.hoisted(() => ({ default: { render: () => null } }));
vi.mock("@/web/price-check/BackgroundInfo.vue", () => empty);
vi.mock("@/web/price-check/built-in-browser/BuiltInBrowser.vue", () => empty);
vi.mock("@/web/craft-help/CraftHelp.vue", () => empty);
vi.mock("@/web/price-check/related-items/RelatedItems.vue", () => empty);
vi.mock("@/web/price-check/trade/RateLimiterState.vue", () => empty);
vi.mock(
  "@/web/price-check/unidentified-resolver/UnidentifiedResolver.vue",
  () => empty,
);

const NEW_ITEM = NormalOnTradeOnlyBase.info.refName;
let lists: HeldTradeLists;
let config: ReturnType<typeof priceCheckWidgetMock>;
let root: ReturnType<typeof fakeNode>;
let app: ReturnType<typeof createApp>;

async function mount() {
  config = shallowReactive(priceCheckWidgetMock());
  root = fakeNode("root");
  app = createApp(PriceCheckWindow, { config }).use(await init("en"));
  app.provide("wm", {
    size: ref({ width: 1920, height: 1080 }),
    active: ref(false),
    poePanelWidth: computed(() => 600),
    show: () => (config.wmWants = "show"),
    setFlag: () => {},
  });
  app.mount(root);
  await nextTick();
}

const shown = () =>
  descendants(root)
    .map(({ text }) => text)
    .join(" ");

async function check(clipboard: string, item?: ParsedItem) {
  page.copy({
    target: "price-check",
    clipboard,
    item,
    position: { x: 300, y: 400 },
    focusOverlay: false,
  });
  await nextTick();
}

beforeEach(async () => {
  page.checked = [];
  setupTests({ fontSize: 16 });
  vi.stubGlobal("document", { documentElement: { lang: "" } });
  vi.stubGlobal("window", { screenX: 0, screenY: 0, devicePixelRatio: 1 });
  vi.spyOn(console, "error").mockImplementation(() => {});
  vi.spyOn(console, "warn").mockImplementation(() => {});
  lists = new HeldTradeLists();
  setTradeLists(lists);
  await Data.init("en", "in background");
});
afterEach(async () => {
  app.unmount();
  await lists.end({ error: "the test ended" });
  connectTradeLists();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("a price check before the trade lists are there", () => {
  beforeEach(async () => {
    await mount();
  });

  it("opens with a loading state, and searches once, with the item of the lists", async () => {
    await check(NormalOnTradeOnlyBase.rawText);
    expect(config.wmWants).toBe("show");
    expect(shown()).toContain("Loading...");
    expect(page.checked).toEqual([]);

    await lists.end({ items: [NEW_ITEM] });

    expect(shown()).not.toContain("Loading...");
    expect(page.checked).toEqual([NEW_ITEM]);
  });

  it("goes on without the lists when their download fails", async () => {
    await check(RareItem.rawText);
    await lists.end({ error: "status 503" });
    expect(page.checked).toEqual([RareItem.info.refName]);
  });

  it("checks only the last of two items", async () => {
    await check(NormalOnTradeOnlyBase.rawText);
    await check(RareItem.rawText);
    await lists.end({ items: [NEW_ITEM] });

    expect(page.checked).toEqual([RareItem.info.refName]);
  });

  it("keeps an item that came already read after one that waits", async () => {
    await check(NormalOnTradeOnlyBase.rawText);
    await check("", createVirtualItem({ ...RareItem, rawText: "" }));
    await lists.end({ items: [NEW_ITEM] });

    expect(page.checked).toEqual([RareItem.info.refName]);
  });

  it("searches nothing for a window that the user closed", async () => {
    await check(NormalOnTradeOnlyBase.rawText);
    config.wmWants = "hide";
    await lists.end({ items: [NEW_ITEM] });

    expect(page.checked).toEqual([]);
  });
});
