import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { h, nextTick, shallowReactive } from "vue";
import {
  createApp,
  descendants,
  fakeNode,
  type FakeNode,
} from "@specs/fake-page";
import { present } from "@specs/present";
import { setupTests } from "@specs/vitest.setup";
import { createVirtualItem } from "@/parser/ParsedItem";
import type { Answer, Provider, Question } from "@/web/ask-ai/assistant";
import AskAi from "@/web/ask-ai/AskAi.vue";
import type { DataPart } from "@/web/ask-ai/prompt";
import { type AskAiWidget, askAiDefault } from "@/web/ask-ai/widget";
import { AppConfig } from "@/web/Config";
import { init } from "@/web/i18n";

interface FakeHost {
  asked: Question[];
  answer: Answer;
  installed: Provider[];
  /** The answer about the programs takes until then. */
  list: Promise<void>;
  signal?: AbortSignal;
  /** Loading the modifiers takes until then. */
  craftData: Promise<null>;
}
const host = vi.hoisted(
  (): FakeHost => ({
    asked: [],
    answer: { text: "" },
    installed: [],
    list: Promise.resolve(),
    craftData: Promise.resolve(null),
  }),
);
vi.mock("@/web/ask-ai/assistant", async (importActual) => ({
  ...(await importActual<typeof import("@/web/ask-ai/assistant")>()),
  installedProviders: async () => {
    await host.list;
    return host.installed;
  },
  ask: async (question: Question, signal: AbortSignal) => {
    host.asked.push(question);
    host.signal = signal;
    return host.answer;
  },
}));
vi.mock("@/web/craft-help/mod-pool", () => ({
  loadCraftData: () => host.craftData,
}));
vi.mock("@/web/craft-help/next-steps", () => ({
  offersCraftHelp: () => true,
  knowsSlots: () => false,
}));
vi.mock("@/web/background/Leagues", () => ({
  useLeagues: () => ({ selectedId: { value: "Rise" } }),
}));
vi.mock("@/web/background/Prices", async (importActual) => ({
  ...(await importActual<typeof import("@/web/background/Prices")>()),
  usePoeninja: () => ({
    xchgRate: { value: undefined },
    xchgRateCurrency: { value: undefined },
    queuePricesFetch: () => {},
  }),
}));

const item = (name: string) =>
  createVirtualItem({
    info: { name, refName: name, namespace: "ITEM", icon: "", tags: [] },
  });
let listings = "";
const props = shallowReactive({
  item: item("Ruby Ring"),
  questions: ["Why?"],
  moreData: (): DataPart[] => [["Listings", listings]],
  isOpen: true,
});
const Page = { render: () => h(AskAi, { ...props }) };
let root: FakeNode;
let app: ReturnType<typeof createApp>;

const textOf = (node: FakeNode) =>
  descendants(node)
    .map(({ text }) => text)
    .join(" ");
const findButton = (label: string) =>
  descendants(root).find(
    (node) =>
      node.tag === "button" &&
      (textOf(node).includes(label) || node.props.title === label),
  );
function click(label: string) {
  const button = present(findButton(label));
  (button.props.onClick as () => void)();
}
const settle = () => vi.waitFor(() => nextTick());

beforeEach(async () => {
  setupTests({ widgets: [shallowReactive({ ...askAiDefault(), wmId: 1 })] });
  vi.stubGlobal("document", { documentElement: { lang: "" } });
  host.asked = [];
  host.answer = { text: "4 div" };
  host.installed = ["claude", "codex"];
  host.craftData = Promise.resolve(null);
  host.list = Promise.resolve();
  props.isOpen = true;
  props.item = item("Ruby Ring");
  root = fakeNode("root");
  app = createApp(Page).use(await init("en"));
  app.mount(root);
  await settle();
});
afterEach(() => {
  app.unmount();
  vi.unstubAllGlobals();
});

describe("the chat", () => {
  it("asks a quick question about the item and shows the answer", async () => {
    click("Why?");
    await vi.waitFor(() => expect(textOf(root)).toContain("4 div"));

    expect(host.asked[0].provider).toBe("claude");
    expect(host.asked[0].system).toContain("The player's league is Rise.");
    expect(host.asked[0].prompt).toContain("Ruby Ring");
    expect(host.asked[0].prompt).toMatch(/Player: Why\?$/);
  });

  it("asks about what the user saw at the click, from the AI that was chosen then", async () => {
    let load: (data: null) => void = () => {};
    host.craftData = new Promise((resolve) => (load = resolve));
    host.answer = { failure: "failed" };
    listings = "4 divine";
    click("Why?");
    await nextTick();
    expect(present(findButton("ChatGPT")).props.disabled).toBe(true);
    // As the list of the installed programs does
    present(AppConfig<AskAiWidget>("ask-ai")).provider = "codex";
    listings = "another search";
    await nextTick();
    expect(textOf(root)).toContain("Claude is thinking");
    load(null);
    await vi.waitFor(() =>
      expect(textOf(root)).toContain("Claude could not answer"),
    );

    expect(host.asked[0].provider).toBe("claude");
    expect(host.asked[0].prompt).toContain("4 divine");
    expect(present(findButton("ChatGPT")).props.disabled).toBe(false);
  });

  it("stops the question when the window has no item any more", async () => {
    click("Why?");
    await vi.waitFor(() => expect(host.asked).toHaveLength(1));
    app.unmount();

    expect(host.signal?.aborted).toBe(true);
    app = createApp(Page).use(await init("en"));
    app.mount(root);
  });

  it("stops the question when the user closes the window, and keeps it to ask again", async () => {
    let load: (data: null) => void = () => {};
    host.craftData = new Promise((resolve) => (load = resolve));
    click("Why?");
    await nextTick();
    props.isOpen = false;
    await nextTick();
    props.isOpen = true;
    await nextTick();
    expect(textOf(root)).toContain("Your question to Claude was stopped");

    click("Try again");
    load(null);
    await vi.waitFor(() => expect(textOf(root)).toContain("4 div"));
  });

  it("tries again with the AI that was chosen at the click", async () => {
    host.answer = { failure: "failed" };
    click("Why?");
    await vi.waitFor(() =>
      expect(textOf(root)).toContain("Claude could not answer"),
    );

    let list: () => void = () => {};
    host.list = new Promise((resolve) => (list = resolve));
    click("Try again");
    present(AppConfig<AskAiWidget>("ask-ai")).provider = "codex";
    list();
    await vi.waitFor(() => expect(host.asked).toHaveLength(2));

    expect(host.asked[1].provider).toBe("claude");
  });

  it("starts again for another item, and goes on for a copy of the same one", async () => {
    click("Why?");
    await vi.waitFor(() => expect(textOf(root)).toContain("4 div"));

    props.item = item("Ruby Ring");
    await nextTick();
    expect(textOf(root)).toContain("4 div");
    props.item = item("Bow");
    await nextTick();
    expect(textOf(root)).toContain("Bow");
    expect(textOf(root)).not.toContain("4 div");
  });

  it("asks the other program after a switch, and saves the choice", async () => {
    host.answer = { failure: "limit" };
    click("Why?");
    await vi.waitFor(() =>
      expect(textOf(root)).toContain("The limit of your Claude account"),
    );

    host.answer = { text: "4 div" };
    click("ChatGPT");
    await nextTick();
    click("Try again");
    await vi.waitFor(() => expect(textOf(root)).toContain("4 div"));

    expect(host.asked.map(({ provider }) => provider)).toEqual([
      "claude",
      "codex",
    ]);
    expect(AppConfig("ask-ai")).toMatchObject({ provider: "codex" });
  });

  it("says how to get a program that is not installed, and finds it after that", async () => {
    app.unmount();
    host.installed = [];
    app = createApp(Page).use(await init("en"));
    app.mount(root);
    await vi.waitFor(() =>
      expect(textOf(root)).toContain("Claude is not on this computer"),
    );
    expect(textOf(root)).not.toContain("Why?");

    host.installed = ["claude"];
    click("Try again");
    await vi.waitFor(() => expect(textOf(root)).toContain("Why?"));
    expect(host.asked).toEqual([]);
  });
});
