import { beforeEach, describe, expect, it, vi } from "vitest";
import { HeldTradeLists } from "@specs/held-trade-lists";
import { setupTests } from "@specs/vitest.setup";
import { settle } from "@specs/web/held-requests";

type Data = typeof import("@/assets/data");

describe("a start that does not wait for the trade lists", () => {
  let data: Data;
  let lists: HeldTradeLists;
  const found = () => data.TRADE_ITEM_BY_REF({ name: "Temple Maul" });

  beforeEach(async () => {
    setupTests();
    vi.spyOn(console, "error").mockImplementation(() => {});
    // The lookups and the wait are module variables
    vi.resetModules();
    data = await import("@/assets/data");
    lists = new HeldTradeLists();
    (await import("@/assets/data/trade-lists")).setTradeLists(lists);
    await data.init("en", "in background");
  });

  it("has the game data while the trade site never answers", async () => {
    await settle();

    expect(data.ITEM_BY_REF("ITEM", "Exalted Orb")).toHaveLength(1);
    expect(data.tradeListsLoading()).toBeDefined();
    expect(found()).toBeUndefined();
  });

  it("finds the items of the lists once they are there", async () => {
    await lists.end({ items: ["Temple Maul"] });

    expect(data.tradeListsLoading()).toBeUndefined();
    expect(found()).toHaveLength(1);
  });

  it("ends the wait without the lists when the download fails", async () => {
    await lists.end({ error: "status 503" });

    expect(data.tradeListsLoading()).toBeUndefined();
    expect(found()).toBeUndefined();
  });

  it("waits for the download that a change of language started in its place", async () => {
    const waited = vi.fn();
    void data.tradeListsLoading()?.then(waited);
    await data.loadForLang("de", "in background");

    await lists.end({ error: "aborted" });
    expect(waited).not.toHaveBeenCalled();

    await lists.end({ items: ["Temple Maul"] });
    expect(waited).toHaveBeenCalledOnce();
    expect(found()).toHaveLength(1);
  });

  it("keeps the lists, without a wait, during a later download", async () => {
    await lists.end({ items: ["Temple Maul"] });
    await data.loadForLang("de", "in background");

    expect(data.tradeListsLoading()).toBeUndefined();
    expect(found()).toHaveLength(1);
  });
});
