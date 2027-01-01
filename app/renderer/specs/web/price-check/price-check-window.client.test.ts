import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { computed, h, nextTick, ref, shallowReactive } from "vue";
import type { IpcEventPayload } from "@ipc/types";
import {
  createApp,
  descendants,
  type FakeNode,
  fakeNode,
} from "@specs/fake-page";
import { present } from "@specs/present";
import { priceCheckWidgetMock, setupTests } from "@specs/vitest.setup";
import { createVirtualItem } from "@/parser/ParsedItem";
import { init } from "@/web/i18n";
import PriceCheckWindow from "@/web/price-check/PriceCheckWindow.vue";

type Copied = IpcEventPayload<"MAIN->CLIENT::item-text">;
const page = vi.hoisted((): { copy: (event: Copied) => void } => ({
  copy: () => {},
}));
vi.mock("@/web/background/IPC", async (importMock) => ({
  ...(await importMock<typeof import("@/web/background/IPC")>()),
  MainProcess: {
    onEvent: (name: string, listener: typeof page.copy) => {
      if (name === "MAIN->CLIENT::item-text") page.copy = listener;
    },
  },
}));
vi.mock("@/web/ask-ai/AskAi.vue", () => ({
  default: {
    props: ["isOpen"],
    methods: { focus() {} },
    unmounted: chatUnmounted,
    render: ({ isOpen }: { isOpen: boolean }) =>
      h("div", isOpen ? "open chat" : "closed chat"),
  },
}));
const empty = vi.hoisted(() => ({ default: { render: () => null } }));
vi.mock("@/web/price-check/CheckedItem.vue", () => empty);
vi.mock("@/web/price-check/BackgroundInfo.vue", () => empty);
vi.mock("@/web/price-check/built-in-browser/BuiltInBrowser.vue", () => empty);
vi.mock("@/web/craft-help/CraftHelp.vue", () => empty);
vi.mock("@/web/price-check/related-items/RelatedItems.vue", () => empty);
vi.mock("@/web/price-check/trade/RateLimiterState.vue", () => empty);
vi.mock(
  "@/web/price-check/unidentified-resolver/UnidentifiedResolver.vue",
  () => empty,
);
vi.mock("@/assets/data", async (importActual) => ({
  ...(await importActual<typeof import("@/assets/data")>()),
  loadUltraLateItems: () => {},
}));

const chatUnmounted = vi.hoisted(() => vi.fn());
let config: ReturnType<typeof priceCheckWidgetMock>;
let root: FakeNode;
let app: ReturnType<typeof createApp>;

beforeEach(async () => {
  setupTests({ fontSize: 16 });
  vi.stubGlobal("vaalcoreHost", {});
  vi.stubGlobal("document", { documentElement: { lang: "" } });
  vi.stubGlobal("window", { screenX: 0, screenY: 0, devicePixelRatio: 1 });
  config = shallowReactive(priceCheckWidgetMock());
  root = fakeNode("root");
  app = createApp(PriceCheckWindow, { config }).use(await init("en"));
  app.provide("wm", {
    size: ref({ width: 1920, height: 1080 }),
    active: ref(true),
    poePanelWidth: computed(() => 600),
    show: () => (config.wmWants = "show"),
    setFlag: () => {},
  });
  app.mount(root);
  await nextTick();
  await checkRing();
});
afterEach(() => {
  app.unmount();
  vi.unstubAllGlobals();
});

const shown = () =>
  descendants(root)
    .map(({ text }) => text)
    .join(" ");
async function checkRing() {
  page.copy({
    target: "price-check",
    clipboard: "",
    item: createVirtualItem({
      info: {
        name: "Ruby Ring",
        refName: "Ruby Ring",
        namespace: "ITEM",
        icon: "",
        tags: [],
      },
    }),
    position: { x: 300, y: 400 },
    focusOverlay: true,
  });
  await nextTick();
}
async function clickChatButton() {
  const button = descendants(root).find(
    (node) => "aria-expanded" in node.props,
  );
  (present(button).props.onClick as () => void)();
  await nextTick();
}

it("tells the chat when the user closes the chat or the window", async () => {
  expect(shown()).toContain("closed chat");
  await clickChatButton();
  expect(shown()).toContain("open chat");
  config.wmWants = "hide";
  await nextTick();
  expect(shown()).toContain("closed chat");
  await checkRing();
  expect(shown()).toContain("open chat");
  await clickChatButton();
  expect(shown()).toContain("closed chat");
});

it("keeps the chat and its question behind the built-in browser", async () => {
  chatUnmounted.mockClear();
  await clickChatButton();
  const chat = present(
    descendants(root).find(({ text }) => text === "open chat"),
  );
  const isHidden = () => {
    for (let node: FakeNode | null = chat; node; node = node.parent) {
      if (node.style.display === "none") return true;
    }
    return false;
  };

  config.wmFlags = ["has-browser"];
  await nextTick();
  expect(isHidden()).toBe(true);
  config.wmFlags = [];
  await nextTick();

  expect(isHidden()).toBe(false);
  expect(chatUnmounted).not.toHaveBeenCalled();
  expect(shown()).toContain("open chat");
});
