import type { TradeLists } from "@/assets/data/trade-lists";
import { settle } from "./web/held-requests";

/** Trade lists whose downloads run until the test ends them, as with a trade site that does not answer. */
export class HeldTradeLists implements TradeLists {
  items = new Set<string>();
  stats = new Map<string, { [type: string]: string[] }>();
  statIds = new Set<string>();
  private running: Array<(error: string | null) => void> = [];

  load() {
    return new Promise<string | null>((resolve) => this.running.push(resolve));
  }

  expressInterest() {}

  /** Ends the oldest download with these items, or without a change of the lists and with an error. */
  async end(result: { items: string[] } | { error: string }) {
    if ("items" in result) this.items = new Set(result.items);
    this.running.shift()?.("error" in result ? result.error : null);
    await settle();
  }
}
