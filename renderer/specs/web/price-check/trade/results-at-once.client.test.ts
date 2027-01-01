import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { type Component, h, nextTick, shallowRef } from "vue";
import {
  createApp,
  descendants,
  fakeNode,
  type FakeNode,
} from "@specs/fake-page";
import { createTestFilters, createTestItemWithInfo } from "@specs/helper";
import { setupTests } from "@specs/vitest.setup";
import type { ParsedItem } from "@/parser";
import { init } from "@/web/i18n";
import type {
  BulkSearch,
  PricingResult as BulkResult,
} from "@/web/price-check/trade/pathofexile-bulk";
import type { SearchResult } from "@/web/price-check/trade/pathofexile-trade";
import TradeBulk from "@/web/price-check/trade/TradeBulk.vue";
import TradeListing from "@/web/price-check/trade/TradeListing.vue";

/** The searches that the page sent, in their order. The test answers each one. */
const sent = vi.hoisted(() => ({
  trade: [] as Array<(answer: SearchResult) => void>,
  bulk: [] as Array<(answer: Array<BulkSearch | null>) => void>,
}));
vi.mock("@/web/price-check/trade/pathofexile-trade", () => ({
  createTradeRequest: () => ({}),
  requestTradeResultList: () =>
    new Promise((resolve) => sent.trade.push(resolve)),
  requestResults: async (_query: string, ids: string[]) =>
    ids.map((id) => ({
      id,
      accountName: id,
      priceAmount: 1,
      priceCurrency: "divine",
    })),
}));
vi.mock("@/web/price-check/trade/pathofexile-bulk", () => ({
  execBulkSearch: () => new Promise((resolve) => sent.bulk.push(resolve)),
}));
vi.mock("@/web/price-check/trade/TradeItem.vue", () => ({
  default: {
    props: ["result"],
    render: ({ result }: { result: { id: string } }) => h("tr", result.id),
  },
}));
vi.mock("@/web/price-check/trade/SuggestedPrice.vue", () => ({
  default: {
    props: ["loading"],
    render: ({ loading }: { loading: boolean }) =>
      h("div", loading ? "loads" : "loaded"),
  },
}));
const empty = vi.hoisted(() => ({ default: { render: () => null } }));
vi.mock("@/web/price-check/trade/ExtractionValue.vue", () => empty);
vi.mock("@/web/price-check/trade/OnlineFilter.vue", () => empty);
vi.mock("@/web/price-check/trade/TradeLinks.vue", () => empty);

const FIRST = createTestItemWithInfo({ refName: "Greater Chaos Orb" });
const SECOND = createTestItemWithInfo({ refName: "Perfect Chaos Orb" });

let root: FakeNode;
let app: ReturnType<typeof createApp>;
const item = shallowRef<ParsedItem>(FIRST);
const service = shallowRef<{ execSearch(): void } | null>(null);

const shown = () =>
  descendants(root)
    .map(({ text }) => text)
    .join(" ");

async function mount(component: Component) {
  root = fakeNode("root");
  app = createApp({
    render: () =>
      h(component, {
        ref: service,
        item: item.value,
        filters: createTestFilters(),
        stats: [],
      }),
  }).use(await init("en"));
  app.provide("builtin-browser", () => {});
  app.mount(root);
}

/** Shows the item and starts its search in the next tick, as CheckedItem.vue does. */
async function check(next: ParsedItem) {
  item.value = next;
  await nextTick();
  service.value?.execSearch();
  await nextTick();
}

/** Runs the pending promises. The fake clock stands still, so a timer that hides a result keeps it hidden. */
const answered = () => vi.advanceTimersByTimeAsync(0);

beforeEach(() => {
  vi.useFakeTimers();
  setupTests();
  vi.stubGlobal("document", { documentElement: { lang: "" } });
  sent.trade = [];
  sent.bulk = [];
  item.value = FIRST;
});
afterEach(() => {
  app.unmount();
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe("the listings of a trade search", () => {
  const answer = (at: number, ...ids: string[]) => {
    sent.trade[at]({ id: `query-${at}`, result: ids, total: ids.length });
    return answered();
  };

  beforeEach(async () => {
    await mount(TradeListing);
    await check(FIRST);
  });

  it("load until the answer is there, and show at once then", async () => {
    expect(shown()).toContain("loads");

    await answer(0, "first-listing");

    expect(shown()).toContain("first-listing");
    expect(shown()).toContain("loaded");
  });

  it("stop loading at once when nothing matches", async () => {
    await answer(0);
    expect(shown()).toContain("loaded");
  });

  it("go away with their item, before the search of the next one starts", async () => {
    await answer(0, "first-listing");
    expect(service.value).toMatchObject({ list: { total: 1 } });

    item.value = SECOND;
    await nextTick();

    expect(shown()).not.toContain("first-listing");
    expect(shown()).toContain("loads");
    // Ask AI reads these
    expect(service.value).toMatchObject({ list: null, listings: [] });
  });

  it("never come from the search of the item before", async () => {
    await check(SECOND);
    await answer(0, "first-listing");
    expect(shown()).not.toContain("first-listing");
    expect(shown()).toContain("loads");

    await answer(1, "second-listing");
    expect(shown()).toContain("second-listing");
    expect(sent.trade).toHaveLength(2);
  });
});

it.each([
  ["a trade", TradeListing, "trade"],
  ["an exchange", TradeBulk, "bulk"],
] as const)(
  "hides the error of %s search with its item",
  async (_, component, api) => {
    await mount(component);
    await check(FIRST);
    sent[api][0](Promise.reject(new Error("status 503")) as never);
    await answered();
    expect(shown()).toContain("status 503");

    item.value = SECOND;
    await nextTick();

    expect(shown()).not.toContain("status 503");
  },
);

describe("the offers of an exchange search", () => {
  const offers = (haveTag: string, seller: string): BulkSearch => {
    const listing: BulkResult = {
      id: seller,
      relativeDate: seller,
      exchangeAmount: 1,
      itemAmount: 40,
      stock: 400,
      accountStatus: "online",
      isMine: false,
      accountName: seller,
      ign: seller,
    };
    return { queryId: haveTag, haveTag, total: 1, listed: [listing] };
  };
  const answer = (at: number, ...found: Array<BulkSearch | null>) => {
    sent.bulk[at](found);
    return answered();
  };

  beforeEach(async () => {
    await mount(TradeBulk);
    await check(FIRST);
  });

  it("load until the answer is there, and show at once then", async () => {
    expect(shown()).toContain("...");

    await answer(0, offers("divine", "first-seller"));

    expect(shown()).toContain("first-seller");
    expect(shown()).not.toContain("...");
  });

  it("go away with their item, before the search of the next one starts", async () => {
    await answer(0, offers("divine", "first-seller"));

    item.value = SECOND;
    await nextTick();

    expect(shown()).not.toContain("first-seller");
    expect(shown()).toContain("...");
  });

  it("never come from the search of the item before", async () => {
    await check(SECOND);
    await answer(0, offers("divine", "first-seller"));
    expect(shown()).not.toContain("first-seller");

    await answer(1, offers("divine", "second-seller"));
    expect(shown()).toContain("second-seller");
    expect(sent.bulk).toHaveLength(2);
  });

  it("need a second search only for an item that stays for 0.9 seconds", async () => {
    await answer(0, null);
    await vi.advanceTimersByTimeAsync(800);
    expect(sent.bulk).toHaveLength(1);

    await check(SECOND);
    await answer(1, null);
    await vi.advanceTimersByTimeAsync(800);
    expect(sent.bulk).toHaveLength(2);

    await vi.advanceTimersByTimeAsync(100);
    expect(sent.bulk).toHaveLength(3);
  });
});
