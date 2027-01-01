import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { computed, h, nextTick, ref, shallowReactive, shallowRef } from "vue";
import type { IpcEventPayload } from "@ipc/types";
import {
  createApp,
  descendants,
  fakeNode,
  type FakeNode,
} from "@specs/fake-page";
import { setupTests } from "@specs/vitest.setup";
import { settle } from "../held-requests";
import { type AskAiWidget, askAiDefault } from "@/web/ask-ai/widget";
import WidgetAskAi from "@/web/ask-ai/WidgetAskAi.vue";
import { init } from "@/web/i18n";

type Copied = IpcEventPayload<"MAIN->CLIENT::item-text">;
const page = vi.hoisted((): { copy: (event: Copied) => void } => ({
  copy: () => {},
}));
vi.mock("@/web/background/IPC", () => ({
  MainProcess: {
    onEvent: (_name: string, listener: typeof page.copy) => {
      page.copy = listener;
    },
  },
  Host: {},
}));
vi.mock("@/web/ask-ai/AskAi.vue", () => ({
  default: {
    props: ["isOpen"],
    methods: { focus() {} },
    render: ({ isOpen }: { isOpen: boolean }) =>
      h("div", isOpen ? "open chat" : "closed chat"),
  },
}));
vi.mock("@/web/overlay/Widget.vue", () => ({
  default: {
    setup: (_: unknown, { slots }: { slots: { default(): unknown } }) =>
      slots.default,
  },
}));
const lists = vi.hoisted(() => ({
  loading: undefined as Promise<void> | undefined,
  known: new Set(["ring"]),
}));
vi.mock("@/assets/data", async (importActual) => ({
  ...(await importActual<typeof import("@/assets/data")>()),
  tradeListsLoading: () => lists.loading,
}));
vi.mock("@/parser", async (importActual) => {
  const { err, ok } = await import("neverthrow");
  return {
    ...(await importActual<typeof import("@/parser")>()),
    parseClipboard: (text: string) =>
      lists.known.has(text) ? ok({}) : err(text),
  };
});

const show = vi.fn(() => {
  config.wmWants = "show";
});
let config: AskAiWidget;
let root: FakeNode;
let app: ReturnType<typeof createApp>;
const shown = () =>
  descendants(root)
    .map(({ text }) => text)
    .join(" ");

beforeEach(async () => {
  setupTests();
  vi.stubGlobal("vaalcoreHost", {});
  vi.stubGlobal("document", { documentElement: { lang: "" } });
  vi.stubGlobal("window", { screenX: 0 });
  root = fakeNode("root");
  config = shallowReactive({ ...askAiDefault(), wmId: 12 });
  app = createApp(WidgetAskAi, { config }).use(await init("en"));
  app.provide("wm", {
    size: ref({ width: 1920, height: 1080 }),
    active: shallowRef(false),
    poePanelWidth: computed(() => 600),
    show,
  });
  app.mount(root);
});
afterEach(() => {
  app.unmount();
  lists.loading = undefined;
  lists.known = new Set(["ring"]);
  vi.unstubAllGlobals();
});

async function copy(clipboard: string) {
  page.copy({
    target: "ask-ai",
    clipboard,
    position: { x: 300, y: 400 },
    focusOverlay: true,
  });
  await nextTick();
}

it("tells the chat when the window closes, and keeps it for the same item", async () => {
  await copy("ring");
  expect(shown()).toContain("open chat");
  // As OverlayWindow.vue does when the game gets the focus
  config.wmWants = "hide";
  await nextTick();
  expect(shown()).toContain("closed chat");
  await copy("ring");
  expect(shown()).toContain("open chat");
});

it("reads the item again once the trade lists are there", async () => {
  const download = Promise.withResolvers<void>();
  lists.loading = download.promise;
  await copy("item.unknown");
  expect(shown()).toContain("Unknown Item");

  lists.known.add("item.unknown");
  download.resolve();
  await settle();

  expect(shown()).toContain("open chat");
});

it.each([
  ["item.unknown", ["Unknown Item"]],
  [
    "item.wrong_language|German|English",
    [
      "POE2 language doesn't match Vaalcore",
      "POE2 is set to German but Vaalcore is currently set to English",
    ],
  ],
])("says why it cannot read an item: %s", async (clipboard, texts) => {
  await copy(clipboard);

  expect(show).toHaveBeenCalledWith(12);
  for (const text of texts) expect(shown()).toContain(text);
});
