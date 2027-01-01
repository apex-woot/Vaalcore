import { beforeAll, describe, expect, it, vi } from "vitest";
import { KeyToElectron } from "@ipc/KeyToCode";
import { defaultConfigMock } from "@specs/vitest.setup";
import { AppConfig, TipsFrequency } from "@/web/Config";
import type { Widget } from "@/web/overlay/widgets";
import { registry } from "@/web/overlay/widget-registry";
import { shortcutActions } from "@/web/shortcut-actions";
import { readMessages } from "./app-i18n";

// PriceTrend.vue imports vue3-apexcharts, which reads window when it loads; no test draws a chart
vi.mock("vue3-apexcharts", () => ({ default: {} }));

type ConfigModule = typeof import("@/web/Config");

let actual: ConfigModule;

beforeAll(async () => {
  actual = await vi.importActual<ConfigModule>("@/web/Config");
});

/** Changes every array and object inside the value, so a default shared between two configs shows. */
function editDeeply(value: unknown) {
  if (Array.isArray(value)) {
    value.forEach(editDeeply);
    value.push("edited");
  } else if (typeof value === "object" && value !== null) {
    Object.values(value).forEach(editDeeply);
    Object.assign(value, { edited: true });
  }
}

describe("the widget registry", () => {
  // A wmType is the key of a widget in every saved config
  it("registers each widget type once, with the type and instances saved configs have", () => {
    const specs = registry.widgets.map(({ widget }) => [
      widget.type,
      widget.instances,
    ]);

    expect(specs).toEqual([
      ["menu", "single"],
      ["settings", "single"],
      ["item-search", "single"],
      ["experience-tracker", "single"],
      ["timer", "multi"],
      ["stash-search", "multi"],
      ["price-check", "single"],
      ["item-check", "single"],
      ["image-strip", "multi"],
      ["notepad", "multi"],
      ["library", "single"],
      ["stash-prices", "single"],
      ["appraiser", "single"],
      ["build-guide", "single"],
      ["ask-ai", "single"],
    ]);
  });

  it("returns the component of a widget type, and undefined for an unknown type", () => {
    const timer = registry.getWidgetComponent("timer");

    expect(timer?.widget.type).toBe("timer");
    expect(registry.getWidgetComponent("filter-generator")).toBeUndefined();
  });

  it("names each widget that the menu can add with an English UI text", () => {
    const english = readMessages("en");
    const names = registry.widgets
      .filter(({ widget }) => widget.instances === "multi")
      .map(({ widget }) => [widget.type, english.has(widget.trNameKey ?? "")]);

    expect(names).toEqual([
      ["timer", true],
      ["stash-search", true],
      ["image-strip", true],
      ["notepad", true],
    ]);
  });
});

describe("the widgets of defaultConfig()", () => {
  it("are each single widget and the default instances of the multi widgets, numbered from 1", () => {
    const widgets = actual.defaultConfig().widgets;

    expect(widgets.map((w) => [w.wmId, w.wmType])).toEqual([
      [1, "menu"],
      [2, "settings"],
      [3, "item-search"],
      [4, "experience-tracker"],
      [5, "stash-search"],
      [6, "stash-search"],
      [7, "price-check"],
      [8, "item-check"],
      [9, "library"],
      [10, "stash-prices"],
      [11, "appraiser"],
      [12, "build-guide"],
      [13, "ask-ai"],
    ]);
  });

  it("each have a registered component and the fields every widget has", () => {
    const invalid = actual
      .defaultConfig()
      .widgets.filter(
        (w: Widget) =>
          registry.getWidgetComponent(w.wmType) === undefined ||
          typeof w.wmTitle !== "string" ||
          !["show", "hide"].includes(w.wmWants) ||
          !(
            typeof w.wmZorder === "number" ||
            w.wmZorder === "exclusive" ||
            w.wmZorder === null
          ) ||
          !w.wmFlags.every((flag) => typeof flag === "string"),
      );

    expect(invalid).toEqual([]);
  });

  it("give the menu the only numeric wmZorder, which the window manager needs to find the top widget", () => {
    const ordered = actual
      .defaultConfig()
      .widgets.filter((w) => typeof w.wmZorder === "number");

    expect(ordered.map((w) => w.wmType)).toEqual(["menu"]);
  });

  it("leave the menu, price check, item check, library, stash prices and AI chat out of the menu", () => {
    const skipped = actual
      .defaultConfig()
      .widgets.filter((w) => w.wmFlags.includes("menu::skip"));

    expect(skipped.map((w) => w.wmType)).toEqual([
      "menu",
      "price-check",
      "item-check",
      "library",
      "stash-prices",
      "ask-ai",
    ]);
  });

  it.each([
    [{ hasMiddleClick: true }, "MiddleClick"],
    [{ hasMiddleClick: false }, "Y"],
  ])("set each hotkey once, in Vaalcore with %j", (host, key) => {
    vi.stubGlobal("vaalcoreHost", host);
    const shortcuts = shortcutActions(actual.defaultConfig()).map(
      ({ shortcut }) => shortcut,
    );
    vi.unstubAllGlobals();

    expect(shortcuts.slice(0, 2)).toEqual([
      `Ctrl + ${key}`,
      `Ctrl + Shift + ${key}`,
    ]);
    expect(shortcuts).toContain(`Ctrl + Alt + ${key}`);
    expect(new Set(shortcuts).size).toBe(shortcuts.length);
  });

  it("set only hotkeys that Kalandra knows in Kalandra", () => {
    const names = shortcutActions(actual.defaultConfig()).flatMap(
      ({ shortcut }) => shortcut.split(" + "),
    );

    expect(names).toContain("Y");
    expect(Object.keys(KeyToElectron)).toEqual(expect.arrayContaining(names));
  });

  it("are new objects at each call, so editing one config leaves the next one as it was", () => {
    const before = JSON.parse(JSON.stringify(actual.defaultConfig()));
    const edited = actual.defaultConfig();

    editDeeply(edited.widgets);

    expect(edited.widgets).not.toEqual(before.widgets);
    expect(actual.defaultConfig()).toEqual(before);
  });
});

describe("the test config", () => {
  it("has every top-level field of defaultConfig(), as the config upgrade rule says", () => {
    defaultConfigMock();

    expect(Object.keys(AppConfig()).sort()).toEqual(
      Object.keys(actual.defaultConfig()).sort(),
    );
  });

  it("has each value of TipsFrequency, which the tip schedule reads", () => {
    const names = Object.entries(actual.TipsFrequency).filter(
      ([, value]) => typeof value === "number",
    );

    expect(TipsFrequency).toEqual(Object.fromEntries(names));
  });
});
