import type { ParsedItem } from "@/parser";
import {
  type ItemFilters,
  ItemHasEmptyModifier,
  ItemIsElementalModifier,
  type StatFilter,
} from "./filters/interfaces";
import { suggestedPriceEnabled } from "./price-check-config";
import { apiToSatisfySearch } from "./trade/common";
import {
  createTradeRequest as createExchangeRequest,
  type PricingResult as BulkListing,
} from "./trade/pathofexile-bulk";
import {
  createTradeRequest,
  type PricingResult,
} from "./trade/pathofexile-trade";
import type { SearchResult } from "./trade/trade-request";
import { suggestedPriceText, suggestPrice } from "./trade/suggested-price";
import { usePoeninja } from "@/web/background/Prices";

/** What the price check window reads from TradeListing.vue, or from TradeBulk.vue for a currency. */
export interface TradeService {
  execSearch(): void;
  /** Why the search failed. The window then shows no listings, but some can be loaded. */
  error?: string | null;
  list?: SearchResult | null;
  listings?: Array<PricingResult & { listedTimes: number }>;
  selectedResults?: Array<BulkListing | undefined>;
  selectedCurr?: "xchgExalted" | "xchgChaos" | "xchgStable";
}

const BULK_CURRENCY = {
  xchgExalted: "exalted",
  xchgChaos: "chaos",
  xchgStable: "divine",
};
const MAX_LISTINGS = 20;

/** The stats whose text does not say what the user chose for them. */
const CHOICES: Record<string, Record<number, string>> = {
  "item.has_empty_modifier": ItemHasEmptyModifier,
  "item.elemental_dps": ItemIsElementalModifier,
};

function searchedStats(stats: StatFilter[]): string {
  return stats
    .filter(({ disabled }) => !disabled)
    .map(({ text, roll, not, option, tradeId }) => {
      const limits = [
        option && CHOICES[tradeId[0]]?.[option.value],
        typeof roll?.min === "number" && `at least ${roll.min}`,
        typeof roll?.max === "number" && `at most ${roll.max}`,
      ].filter(Boolean);
      return `- ${not ? "not " : ""}${text}${limits.length ? ` (${limits.join(", ")})` : ""}`;
    })
    .join("\n");
}

/** The rest of the search as the trade site gets it, such as the league, the item level or the smallest stock. */
function otherFilters(
  filters: ItemFilters,
  stats: StatFilter[],
  item: ParsedItem,
): string {
  const { query } =
    apiToSatisfySearch(item, stats, filters) === "bulk"
      ? createExchangeRequest(filters, item, [])
      : createTradeRequest(filters, stats, item);
  const { league } = filters.trade;
  return JSON.stringify({
    league,
    ...query,
    stats: undefined,
    have: undefined,
  });
}

function listingText(listing: PricingResult & { listedTimes: number }): string {
  return [
    `- ${listing.priceAmount} ${listing.priceCurrency}`,
    `listed ${listing.relativeDate}`,
    listing.itemLevel && `item level ${listing.itemLevel}`,
    listing.stackSize && `stock ${listing.stackSize}`,
    listing.level && `gem level ${listing.level}`,
    listing.gemSockets && `${listing.gemSockets} gem sockets`,
    listing.quality && `quality ${listing.quality}`,
    listing.corrupted && "corrupted",
    listing.isInstantBuyout && "instant buyout",
    listing.listedTimes > 1 && `${listing.listedTimes} from this seller`,
    listing.isMine && "the player's own listing",
    listing.inDemand && "in demand",
    listing.gone && "gone, so not for sale any more",
  ]
    .filter(Boolean)
    .join(", ");
}

/** Describes the filters that are on and what the search found, without the names of the sellers. */
export function shownSearchText(
  filters: ItemFilters,
  stats: StatFilter[],
  item: ParsedItem,
  service: TradeService | null,
): string {
  const { veiled } = filters;
  const searched = [
    searchedStats(stats),
    veiled &&
      !veiled.disabled &&
      `- Unrevealed Modifiers (at least ${veiled.veiledCount})`,
  ]
    .filter(Boolean)
    .join("\n");
  return [
    searched && `Stats that the search asks for:\n${searched}`,
    `Other filters of the search: ${otherFilters(filters, stats, item)}`,
    foundText(service),
  ]
    .filter(Boolean)
    .join("\n");
}

function foundText(service: TradeService | null): string {
  if (!service) return "The player has not searched with these filters yet.";
  if (service.error) {
    return "The search failed, so the listings and their prices are not known.";
  }
  if (service.selectedResults) {
    const currency = BULK_CURRENCY[service.selectedCurr ?? "xchgExalted"];
    const rows = service.selectedResults.flatMap((row) =>
      row
        ? `- ${row.exchangeAmount} ${currency} for ${row.itemAmount}, stock ${row.stock}, listed ${row.relativeDate}`
        : [],
    );
    return ["Offers on the currency exchange:", ...rows].join("\n");
  }

  const listings = service.listings ?? [];
  const total = service.list?.total;
  const { xchgRate } = usePoeninja();
  const estimate =
    suggestedPriceEnabled() && xchgRate.value
      ? suggestPrice(listings, total)
      : null;
  const estimated = estimate && suggestedPriceText(estimate);
  return [
    `Found: ${total ?? "still loading"}. The cheapest:`,
    ...listings.slice(0, MAX_LISTINGS).map(listingText),
    estimated &&
      `The app's estimate from them: ${estimated.price} (${estimated.range}), reliability ${estimate?.reliability}`,
  ]
    .filter(Boolean)
    .join("\n");
}
