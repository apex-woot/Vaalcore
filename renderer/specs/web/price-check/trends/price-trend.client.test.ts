import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { h, nextTick, shallowRef } from "vue";
import {
  createApp,
  descendants,
  fakeNode,
  type FakeNode,
} from "@specs/fake-page";
import { createTestFilters, createTestItemWithInfo } from "@specs/helper";
import { setupTests } from "@specs/vitest.setup";
import { init } from "@/web/i18n";
import PriceTrend from "@/web/price-check/trends/PriceTrend.vue";

/** The price file, which has one price for each item in `prices`. */
const file = vi.hoisted(() => ({
  prices: new Map<string, number>(),
  finish: (() => {}) as (loaded: boolean) => void,
  start: () => {},
}));
vi.mock("@/web/background/Prices", async () => {
  const { shallowRef } = await import("vue");
  const loading = shallowRef(false);
  const loadedAt = shallowRef(0);
  file.start = () => {
    loading.value = true;
    loadedAt.value = 0;
  };
  file.finish = (loaded) => {
    if (loaded) loadedAt.value += 1;
    loading.value = false;
  };
  return {
    usePoeninja: () => ({
      loadedAt,
      initialLoading: () => loading.value && loadedAt.value === 0,
      findPriceByQuery: ({ name }: { name: string }) => {
        const primaryValue = file.prices.get(name);
        if (primaryValue === undefined) return null;
        return {
          primaryValue,
          sparkline: { totalChange: 0, data: [] },
          url: "",
        };
      },
      autoCurrency: (value: number) => ({
        min: value,
        max: value,
        currency: "div",
      }),
    }),
  };
});
vi.mock("@/web/price-check/trends/getDetailsId", () => ({
  getDetailsId: ({ info }: { info: { refName: string } }) =>
    info.refName === "Rare Ring" ? undefined : { name: info.refName },
}));
vi.mock("@/web/ui/ItemQuickPrice.vue", () => ({
  default: {
    props: ["price"],
    render: ({ price }: { price: { min: number } }) =>
      h("div", `costs ${price.min}`),
  },
}));
vi.mock("vue3-apexcharts", () => ({ default: { render: () => null } }));

const ORB = createTestItemWithInfo({ refName: "Divine Orb" });
const RUNE = createTestItemWithInfo({ refName: "Greater Iron Rune" });
const RING = createTestItemWithInfo({ refName: "Rare Ring" });
const LOADS = "Getting price";

let root: FakeNode;
let app: ReturnType<typeof createApp>;
const item = shallowRef(ORB);
const shown = () =>
  descendants(root)
    .map(({ text }) => text)
    .join(" ");

async function check(next: typeof ORB) {
  item.value = next;
  await nextTick();
}

beforeEach(async () => {
  setupTests();
  vi.stubGlobal("document", { documentElement: { lang: "" } });
  file.prices = new Map([["Divine Orb", 3]]);
  file.start();
  item.value = ORB;
  root = fakeNode("root");
  app = createApp({
    render: () =>
      h(PriceTrend, { item: item.value, filters: createTestFilters() }),
  }).use(await init("en"));
  app.mount(root);
});
afterEach(() => {
  app.unmount();
  vi.unstubAllGlobals();
});

it("shows a loading state only while the price file loads, for an item that can have a price", async () => {
  file.prices.clear();
  await check(RUNE);
  expect(shown()).toContain(LOADS);

  await check(RING);
  expect(shown()).not.toContain(LOADS);

  await check(RUNE);
  file.finish(false);
  await nextTick();
  expect(shown()).not.toContain(LOADS);
});

it("shows the price as soon as the file is there, and that of the next item at once", async () => {
  file.prices.clear();
  await check(RUNE);
  file.prices.set("Divine Orb", 3).set("Greater Iron Rune", 7);
  file.finish(true);
  await nextTick();
  expect(shown()).toContain("costs 7");
  expect(shown()).not.toContain(LOADS);

  await check(ORB);
  expect(shown()).toContain("costs 3");
  expect(shown()).not.toContain("costs 7");
});
