import { type ParsedItem, ItemCategory, ItemRarity } from "@/parser";
import { ACCESSORY, ARMOUR, WEAPON } from "@/parser/meta";
import { ModifierType } from "@/parser/modifiers";
import { explicitModifierCount } from "@/web/price-check/filters/common";
import { itemMaxModifiersBySlot } from "@/web/price-check/filters/create-stat-filters";
import { ItemHasEmptyModifier } from "@/web/price-check/filters/interfaces";

/** A currency, and the lowest level of the modifiers it adds, which is above 1 for a Greater or Perfect orb. */
interface Orb {
  refName: string;
  minModLevel: number;
}

export interface CraftStep {
  /** The key of the step's text in the `craft_help` namespace. */
  id: string;
  orbs: Orb[];
}

/** The number of modifiers of each kind that the item has room for. */
export interface OpenSlots {
  prefix: number;
  suffix: number;
}

const only = (refName: string): Orb[] => [{ refName, minModLevel: 1 }];

// The levels are from the "Minimum Modifier Level" lines on poe2db.tw, since the export of the game's files lacks them
const withBetterOrbs = (refName: string, greater: number, perfect: number) => [
  ...only(refName),
  { refName: `Greater ${refName}`, minModLevel: greater },
  { refName: `Perfect ${refName}`, minModLevel: perfect },
];

const TRANSMUTATION = withBetterOrbs("Orb of Transmutation", 44, 70);
const AUGMENTATION = withBetterOrbs("Orb of Augmentation", 44, 70);
const REGAL = withBetterOrbs("Regal Orb", 35, 50);
const EXALTED = withBetterOrbs("Exalted Orb", 35, 50);
const CHAOS = withBetterOrbs("Chaos Orb", 35, 50);

/** Returns whether the game lets a rare item of the category exist, unlike a flask or a charm. */
function canBeRare({ category }: ParsedItem): boolean {
  return (
    category !== undefined &&
    (WEAPON.has(category) ||
      ARMOUR.has(category) ||
      ACCESSORY.has(category) ||
      category === ItemCategory.Quiver ||
      category === ItemCategory.Jewel)
  );
}

/** Returns whether craft help covers the item: equipment, a jewel, a flask or a charm that is not unique. */
export function offersCraftHelp(item: ParsedItem): boolean {
  return (
    item.info.namespace === "ITEM" &&
    item.rarity !== undefined &&
    item.rarity !== ItemRarity.Unique &&
    (canBeRare(item) ||
      item.category === ItemCategory.Flask ||
      item.category === ItemCategory.Charm)
  );
}

export function openSlots(item: ParsedItem): OpenSlots {
  const { prefixes, suffixes } = explicitModifierCount(item);
  const max = itemMaxModifiersBySlot(
    item,
    item.statsByType.map(({ stat, sources }) => ({
      statRef: stat.ref,
      roll: sources[0]?.contributes,
    })),
  );
  return {
    prefix: Math.max(0, max[ItemHasEmptyModifier.Prefix] - prefixes),
    suffix: Math.max(0, max[ItemHasEmptyModifier.Suffix] - suffixes),
  };
}

/** Returns what the user can do to the item next, the usual choice first. */
export function nextSteps(item: ParsedItem): CraftStep[] {
  const { prefix, suffix } = openSlots(item);
  const { total } = explicitModifierCount(item);
  const steps: CraftStep[] = [];
  const add = (id: string, orbs: Orb[], isUseful = true) => {
    if (isUseful) steps.push({ id, orbs });
  };

  if (item.rarity === ItemRarity.Normal) {
    add("transmute", TRANSMUTATION);
    add("alchemy", only("Orb of Alchemy"), canBeRare(item));
  } else if (item.rarity === ItemRarity.Magic) {
    add("augment", AUGMENTATION, prefix + suffix > 0);
    add("regal", REGAL, canBeRare(item));
    add("essence", [], canBeRare(item));
    add("annul", only("Orb of Annulment"), !steps.length);
  } else if (prefix + suffix > 0) {
    const hasChoice = prefix > 0 && suffix > 0;
    add("exalt", EXALTED);
    add("exalt_prefix", only("Omen of Sinistral Exaltation"), hasChoice);
    add("exalt_suffix", only("Omen of Dextral Exaltation"), hasChoice);
    add("annul", only("Orb of Annulment"), total > 0);
  } else {
    const isFractured = item.newMods.some(
      ({ info }) => info.type === ModifierType.Fractured,
    );
    add("chaos", CHAOS);
    add("whittling", only("Omen of Whittling"));
    add("annul", only("Orb of Annulment"));
    add("fracture", only("Fracturing Orb"), !isFractured && total >= 4);
    add("divine", only("Divine Orb"));
    add("vaal", only("Vaal Orb"));
  }

  const itemLevel = item.itemLevel ?? 100;
  return steps.map(({ id, orbs }) => ({
    id,
    orbs: orbs.filter(({ minModLevel }) => minModLevel <= itemLevel),
  }));
}
