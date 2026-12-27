import { describe, expect, it, vi } from "vitest";
import { present } from "@specs/present";
import type { Config } from "@/web/Config";

// PriceTrend.vue imports vue3-apexcharts, which reads window when it loads; no test draws a chart
vi.mock("vue3-apexcharts", () => ({ default: {} }));

type ConfigModule = typeof import("@/web/Config");

const actual = await vi.importActual<ConfigModule>("@/web/Config");
vi.resetModules();
vi.doMock("@/web/Config", () => actual);
const { parseConfigText: parse } = await import("@/web/settings/config-file");

/** Returns the config as saved, after `edit` changed it. */
function edited(edit: (config: Config) => void = () => {}): string {
  const config = actual.defaultConfig();
  edit(config);
  return JSON.stringify(config);
}

const widget = (config: Config, type: string) =>
  present(config.widgets.find((w) => w.wmType === type));

describe("the config that the user edits as text", () => {
  it("takes a change of any value, and one of a kind that the value can have", () => {
    const text = edited((config) => {
      config.fontSize = 20;
      Object.assign(widget(config, "menu"), {
        anchor: { pos: "br", x: 50, y: 60 },
      });
      Object.assign(widget(config, "price-check"), {
        hotkeyLocked: null,
        showSeller: "ign",
      });
    });
    expect(parse(text, actual.defaultConfig())).toEqual(JSON.parse(text));
  });

  it.each<[string, (config: Config) => void]>([
    ["fontSize", (c) => Object.assign(c, { fontSize: "big" })],
    ["commands", (c) => Object.assign(c, { commands: {} })],
    ["overlayKey", (c) => Object.assign(c, { overlayKey: undefined })],
    ["configVersion", (c) => (c.configVersion = 3)],
    [
      "widgets.menu.anchor.x",
      (c) => Object.assign(widget(c, "menu"), { anchor: { pos: "tl", y: 1 } }),
    ],
    [
      "widgets.price-check",
      (c) => (c.widgets = c.widgets.filter((w) => w.wmType !== "price-check")),
    ],
    ["widgets.1.wmId", (c) => (c.widgets[1].wmId = c.widgets[0].wmId)],
    ["widgets.settings.wmId", (c) => (widget(c, "settings").wmId = 900)],
  ])("names %s when it is wrong", (path, edit) => {
    expect(() => parse(edited(edit), actual.defaultConfig())).toThrow(path);
  });

  it("refuses text that is not a JSON object", () => {
    expect(() => parse("{", actual.defaultConfig())).toThrow();
    expect(() => parse("[]", actual.defaultConfig())).toThrow();
  });

  it("lets a fault pass that the current config has too", () => {
    const current: Config = JSON.parse(
      edited((c) => Object.assign(c, { tipsFrequency: undefined })),
    );
    expect(
      parse(JSON.stringify({ ...current, fontSize: 18 }), current),
    ).toMatchObject({ fontSize: 18 });
  });
});
