import type { ParsedItem } from "@/parser";
import { EXPLICIT_MOD_TYPES } from "@/parser/modifiers";
import { fetchData } from "@/assets/data/fetch-data";

/** The modifiers of one kind, from the lowest tier to the best. An item can have one modifier of each group. */
interface ModFamily {
  groups: string[];
  tiers: Array<[requiredLevel: number, text: string]>;
}

/** The file that `make-guide-data.mjs` writes: the prefix and suffix families of each base. */
export interface CraftData {
  bases: Record<string, number>;
  pools: Array<[prefixes: number[], suffixes: number[]]>;
  families: ModFamily[];
}

/** The best tier of a family that an item can still get. */
export interface PossibleMod {
  text: string;
  /** 1 for the best tier of the family. */
  tier: number;
  tiers: number;
}

export interface PossibleMods {
  prefix: PossibleMod[];
  suffix: PossibleMod[];
}

let loading: Promise<CraftData> | undefined;

/** Loads the file at the first call, since most price checks never need it. */
export async function loadCraftData(): Promise<CraftData> {
  loading ??= fetchData("craft.json").then(
    async (response) => (await response.json()) as CraftData,
  );
  try {
    return await loading;
  } catch (error) {
    loading = undefined;
    throw error;
  }
}

/** Makes the text of a modifier and the ref of its stat equal: no numbers, no sign, and one word for each direction. */
function statKey(text: string): string {
  return text
    .replace(/\(-?[\d.]+-+[\d.]+\)|\d+(\.\d+)?/g, "#")
    .replace(/[+-](?=#)/g, "")
    .replace(/ \(local\)$/i, "")
    .replace(/\breduced\b/g, "increased")
    .replace(/\bless\b/g, "more")
    .toLowerCase();
}

const modKey = (lines: string[]) => lines.map(statKey).sort().join("\n");

/** Returns the modifiers that the item can still get at its item level, or null for a base that takes none. */
export function possibleMods(
  data: CraftData,
  item: ParsedItem,
): PossibleMods | null {
  const pool = data.pools[data.bases[item.info.refName]];
  if (!pool) return null;

  const [prefixes, suffixes] = pool.map((ids) =>
    ids.map((id) => data.families[id]),
  );
  const mods = item.newMods.filter((mod) =>
    EXPLICIT_MOD_TYPES.has(mod.info.type),
  );
  const taken = new Set(
    mods.flatMap(({ info, stats }) => {
      const key = modKey(stats.map(({ stat }) => stat.ref));
      const families = info.generation === "prefix" ? prefixes : suffixes;
      return families
        .filter(({ tiers }) => modKey(tiers[0][1].split("\n")) === key)
        .flatMap(({ groups }) => groups);
    }),
  );

  const itemLevel = item.itemLevel ?? 100;
  const stillPossible = (families: ModFamily[]) =>
    families.flatMap(({ groups, tiers }) => {
      const reachable = tiers.filter(([level]) => level <= itemLevel);
      if (!reachable.length || groups.some((group) => taken.has(group))) {
        return [];
      }
      return {
        text: reachable[reachable.length - 1][1],
        tier: tiers.length - reachable.length + 1,
        tiers: tiers.length,
      };
    });
  return { prefix: stillPossible(prefixes), suffix: stillPossible(suffixes) };
}
