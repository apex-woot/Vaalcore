import type { Anchor, WidgetManager } from "./interfaces";

/**
 * Returns the place of a widget beside the game's panel that holds the item, for a key press at `pressX` on the screen:
 * in the middle of that side, or at the top.
 */
export function anchorBesideItem(
  wm: Pick<WidgetManager, "size" | "poePanelWidth">,
  pressX: number,
  row: "c" | "t" = "c",
): Anchor {
  const { width } = wm.size.value;
  const panel = wm.poePanelWidth.value;
  const isStash = pressX <= window.screenX + width / 2;
  return {
    pos: isStash ? `${row}l` : `${row}r`,
    y: row === "c" ? 50 : 0,
    x: ((isStash ? panel : width - panel) / width) * 100,
  };
}
