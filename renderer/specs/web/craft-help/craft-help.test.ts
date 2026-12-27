import fs from "fs";
import { beforeAll, describe, expect, it } from "vitest";
import { setupTests } from "@specs/vitest.setup";
import { init } from "@/assets/data";
import { type ParsedItem, parseClipboard } from "@/parser";
import { type CraftData, possibleMods } from "@/web/craft-help/mod-pool";
import {
  nextSteps,
  offersCraftHelp,
  openSlots,
} from "@/web/craft-help/next-steps";
import {
  ArmourHighValueRareItem,
  MagicItem,
  MagicWarlordCuirass,
  NormalItem,
  RareGoldRing,
  RareRubyRing,
  UniqueItem,
} from "@specs/Parser/items";

const data = JSON.parse(
  fs.readFileSync("public/data/craft.json", "utf8"),
) as CraftData;

const read = ({ rawText }: { rawText: string }) =>
  parseClipboard(rawText)._unsafeUnwrap();
function modsOf(item: ParsedItem) {
  const mods = possibleMods(data, item);
  if (!mods) throw new Error(`No modifiers for ${item.info.refName}`);
  return mods;
}
const stepIds = (item: ParsedItem) => nextSteps(item).map(({ id }) => id);
const orbsOf = (item: ParsedItem, id: string) =>
  nextSteps(item)
    .find((step) => step.id === id)
    ?.orbs.map(({ refName }) => refName);

beforeAll(async () => {
  setupTests();
  await init("en");
});

describe("possibleMods", () => {
  it("leaves out the groups of the modifiers that the item has", () => {
    const ring = read(RareRubyRing);
    const has = ring.newMods.filter(({ info }) => info.generation);
    const all = modsOf({ ...ring, newMods: [] });
    const left = modsOf(ring);

    const count = (mods: typeof all) => mods.prefix.length + mods.suffix.length;
    expect(has.length).toBeGreaterThan(0);
    expect(count(all) - count(left)).toBeGreaterThanOrEqual(has.length);
  });

  it("gives the best tier that the item level allows", () => {
    const ring = { ...read(RareGoldRing), newMods: [] };
    const life = (itemLevel: number) =>
      modsOf({ ...ring, itemLevel }).prefix.find(({ text }) =>
        text.endsWith("to maximum Life"),
      );

    expect(life(100)?.tier).toBe(1);
    expect(life(1)?.tier).toBe(life(1)?.tiers);
  });

  it("has nothing for a unique", () => {
    expect(possibleMods(data, read(UniqueItem))).toBeNull();
  });
});

describe("nextSteps", () => {
  it("starts a normal item with an Orb of Transmutation", () => {
    expect(stepIds(read(NormalItem))).toEqual(["transmute", "alchemy"]);
  });

  it("makes a full magic item rare", () => {
    expect(openSlots(read(MagicWarlordCuirass))).toEqual({
      prefix: 0,
      suffix: 0,
    });
    expect(stepIds(read(MagicWarlordCuirass))).toEqual(["regal", "essence"]);
  });

  it("offers an omen for each kind when a rare item has room for both", () => {
    expect(stepIds(read(RareGoldRing))).toEqual([
      "exalt",
      "exalt_prefix",
      "exalt_suffix",
      "annul",
    ]);
  });

  it("swaps a modifier of a full rare item", () => {
    expect(stepIds(read(ArmourHighValueRareItem))[0]).toBe("chaos");
  });

  it("leaves out an orb whose modifiers are above the item level", () => {
    expect(orbsOf(read(MagicItem), "regal")).toEqual(["Regal Orb"]);
    expect(orbsOf(read(MagicWarlordCuirass), "regal")).toEqual([
      "Regal Orb",
      "Greater Regal Orb",
      "Perfect Regal Orb",
    ]);
  });

  it("does not cover a unique", () => {
    expect(offersCraftHelp(read(UniqueItem))).toBe(false);
  });
});
