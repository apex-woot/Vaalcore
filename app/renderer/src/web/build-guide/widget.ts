import type { Anchor, Widget } from "../overlay/widgets";
import { type Build, MAX_LEVEL } from "./build-file";

export type BuildTab = "gear" | "gems" | "tree";

export interface BuildGuideWidget extends Widget {
  anchor: Anchor;
  build: Build | null;
  level: number;
  tab: BuildTab;
}

export function buildGuideDefault(): BuildGuideWidget {
  return {
    wmId: 0,
    wmType: "build-guide",
    wmTitle: "{icon=fa-scroll}",
    wmWants: "hide",
    wmZorder: null,
    wmFlags: ["invisible-on-blur"],
    anchor: { pos: "tl", x: 30, y: 10 },
    build: null,
    level: MAX_LEVEL,
    tab: "gear",
  };
}
