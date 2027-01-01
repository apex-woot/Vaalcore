import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { HeldTradeLists } from "@specs/held-trade-lists";
import { setupTests } from "@specs/vitest.setup";
import { setTradeLists } from "@/assets/data/trade-lists";

const mount = vi.hoisted(() => vi.fn());
vi.mock("vue", async (importActual) => ({
  ...(await importActual<typeof import("vue")>()),
  createApp: () => ({ use: () => {}, mount, config: {} }),
}));
vi.mock("@/web/App.vue", () => ({ default: {} }));
vi.mock("@/web/Config", () => ({
  initConfig: () => {},
  AppConfig: (type?: string) => (type ? undefined : { language: "en" }),
}));
vi.mock("@/web/background/IPC", () => ({
  Host: { init: () => {}, onEvent: () => {} },
}));
vi.mock("@/web/background/TradeData", () => ({
  connectTradeLists: () => setTradeLists(new HeldTradeLists()),
}));

beforeEach(() => {
  setupTests();
  vi.stubGlobal("window", {
    addEventListener: () => {},
    localStorage: { getItem: () => null },
    location: { hash: "", pathname: "/" },
  });
  vi.stubGlobal("document", {
    addEventListener: () => {},
    documentElement: { lang: "", style: {}, dataset: {} },
  });
  vi.spyOn(console, "error").mockImplementation(() => {});
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

it("opens the app while the trade site never answers", async () => {
  await import("@/main");
  await vi.waitFor(() => expect(mount).toHaveBeenCalledWith("#app"));
});
