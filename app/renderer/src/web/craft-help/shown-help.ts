import type { ParsedItem } from "@/parser";
import { itemIsModifiable } from "@/parser/ParsedItem";
import { ITEM_BY_REF } from "@/assets/data";
import { displayRounding, usePoeninja } from "@/web/background/Prices";
import { type CraftData, possibleMods } from "./mod-pool";
import { knowsSlots, nextSteps, openSlots } from "./next-steps";

/** Returns the key of the text that says why craft help has no steps for the item, or null when it has some. */
export function blockedReason(item: ParsedItem): string | null {
  if (!itemIsModifiable(item)) return "craft_help.cannot_change";
  if (item.isUnidentified) return "craft_help.identify_first";
  if (!knowsSlots(item)) return "craft_help.slots_unknown";
  return null;
}

function priceOf(name: string): string | undefined {
  const { cachedCurrencyByQuery, xchgRate } = usePoeninja();
  // The price data is not reactive, and the exchange rate changes with it
  if (!xchgRate.value) return undefined;
  const price = cachedCurrencyByQuery({ ns: "ITEM", name }, 1);
  return price && `${displayRounding(price.min)} ${price.currency}`;
}

/** Returns the next steps with the name, icon and price of each orb. */
export function pricedSteps(item: ParsedItem) {
  return nextSteps(item).map(({ id, orbs }) => ({
    id,
    orbs: orbs.map(({ refName, minModLevel }) => {
      const info = ITEM_BY_REF("ITEM", refName)?.[0];
      return {
        name: info?.name ?? refName,
        icon: info?.icon ?? "",
        minModLevel,
        price: priceOf(refName),
      };
    }),
  }));
}

/** Returns the prefixes and suffixes that the item can get next, each with the text key of its title. */
export function possibleModLists(data: CraftData, item: ParsedItem) {
  const mods = possibleMods(data, item);
  if (!mods) return [];
  const open = openSlots(item);
  const lists = [
    { title: "craft_help.prefix", open: open.prefix, mods: mods.prefix },
    { title: "craft_help.suffix", open: open.suffix, mods: mods.suffix },
  ];
  // The next orb of a full item makes room for either kind
  const isFull = open.prefix + open.suffix === 0;
  return lists.filter((list) => isFull || list.open > 0);
}
