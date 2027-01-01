import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  type Component,
  type ComponentPublicInstance,
  createSSRApp,
  shallowRef,
} from "vue";
import { renderToString } from "vue/server-renderer";
import { NO_LINK } from "@ipc/browser-link";
import {
  priceCheckWidgetMock,
  setupFetchMock,
  setupTests,
} from "@specs/vitest.setup";
import type { IpcEventPayload } from "@ipc/types";
import { present } from "@specs/present";
import { createServerSwitch } from "@/web/appraiser/server-switch";
import { appraiserWidget } from "@/web/appraiser/settings";
import SetupTab from "@/web/appraiser/SetupTab.vue";
import { appraiserDefault } from "@/web/appraiser/widget";
import { Host } from "@/web/background/IPC";
import { AppConfig } from "@/web/Config";
import type { PriceCheckWidget } from "@/web/overlay/widgets";
import { init } from "@/web/i18n";
import EstimatedValue from "@/web/price-check/settings-estimated-value.vue";
import PriceCheck from "@/web/price-check/settings-price-check.vue";
import { isFlipOn } from "@/web/screen-reading/price-overlay";
import PriceOverlay from "@/web/screen-reading/settings-price-overlay.vue";
import About from "@/web/settings/about.vue";
import Debug from "@/web/settings/debug.vue";
import General from "@/web/settings/general.vue";
import SettingsWindow from "@/web/settings/SettingsWindow.vue";
import { requireWidget } from "@/web/settings/utils";
import { doneSteps, nextStep, shownSteps } from "@/web/setup/setup-steps";
import SetupOverlays from "@/web/setup/SetupOverlays.vue";
import WidgetLibrary from "@/web/library/WidgetLibrary.vue";
import StashPrices from "@/web/stash-prices/settings-stash-prices.vue";
import {
  stashPricesDefault,
  type StashPricesWidget,
} from "@/web/stash-prices/widget";
import { libraryDefaultWithModOptions } from "@/web/library/saved-mod-options";
import { widgetEntry } from "./hotkey-config";

type Window = ComponentPublicInstance & {
  menuItems: { name?: string; isSelected?: boolean }[];
};

// PriceTrend.vue imports vue3-apexcharts, which reads window when it loads
vi.mock("vue3-apexcharts", () => ({ default: {} }));

/** Returns the HTML of a page of the settings. */
async function render(page: Component): Promise<string> {
  vi.stubGlobal("document", { documentElement: { lang: "" } });
  const plugin = await init("en");
  const app = createSSRApp(page, { config: AppConfig() }).use(plugin);
  return await renderToString(app);
}

describe("the page in Vaalcore", () => {
  beforeEach(() => {
    vi.stubGlobal("vaalcoreHost", {});
    setupFetchMock();
    vi.mocked(Host.proxy).mockReset();
    setupTests({
      priceOverlay: true,
      widgets: [
        priceCheckWidgetMock({ suggestedPrice: true }),
        Object.assign(stashPricesDefault(), { wmId: 3, enabled: true }),
        Object.assign(libraryDefaultWithModOptions(), { wmId: 4 }),
        widgetEntry(5, "menu", { alwaysShow: false }),
        Object.assign(appraiserDefault(), { wmId: 6 }),
      ],
    });
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it("never asks Kalandra's server whether the appraiser may run, and allows it", async () => {
    vi.useFakeTimers();
    const serverSwitch = createServerSwitch();

    await serverSwitch.check();
    await vi.advanceTimersByTimeAsync(60 * 60_000);

    expect(Host.proxy).not.toHaveBeenCalled();
    expect(serverSwitch.isAllowed()).toBe(true);
  });

  it("has the appraiser off in a new config", () => {
    expect(appraiserDefault().enabled).toBe(false);
    Reflect.deleteProperty(globalThis, "vaalcoreHost");
    expect(appraiserDefault().enabled).toBe(true);
  });

  it("shows the settings of the appraiser and the marks", async () => {
    expect(await render(PriceOverlay)).toMatch(
      /fa-check-square[^>]*>[^/]*<\/i>[^]{0,80}Use alternative Stash/,
    );
    expect(await render(StashPrices)).not.toContain("Stash tab name");

    Object.assign(appraiserWidget(), { enabled: true, searchPace: 40 });
    const html = await render(StashPrices);
    expect(html).toContain("Stash tab name");
    expect(html).toContain("Tab in a folder");
    expect(html).toContain(">Highlight<");
    // The most that counts here, and not the saved number
    expect(html).toMatch(/per 5 minutes<\/label><input value="20"/);
    expect(html).not.toContain("Adjust position");
    expect(html).not.toContain("browser extension");
  });

  it("names the step of the account by its number here", async () => {
    AppConfig().accountName = "";
    expect(await render(SetupTab)).toContain("its number in step 2");
    Reflect.deleteProperty(globalThis, "vaalcoreHost");
    expect(await render(SetupTab)).toContain("its number in step 3");
  });

  it("has no currency flip, and keeps its hotkey in the config", () => {
    AppConfig().screenReading.flipKey = "F7";

    expect(isFlipOn(AppConfig())).toBe(false);
    expect(AppConfig().screenReading.flipKey).toBe("F7");
  });

  it("leaves the steps that it cannot do out of the guided setup", () => {
    const done = doneSteps(AppConfig(), NO_LINK);

    expect(shownSteps()).toEqual(["login", "account", "overlays", "tab"]);
    expect(nextStep(done)).toBe("login");
    expect(nextStep({ ...done, overlays: true }, "account")).toBe("tab");
  });

  it.each([
    ["Price check", PriceCheck, "sign-in to the trade site"],
    ["Estimated value", EstimatedValue, "Sign in with Discord"],
    ["Estimated value", EstimatedValue, "Share"],
    ["Appraiser Overlay", PriceOverlay, "Currency flip"],
    ["Appraiser Overlay", PriceOverlay, "above the XP bar"],
    ["About", About, "Check now"],
    ["Debug", Debug, "Record all key presses"],
    ["General", General, "Enable the Library widget"],
    ["General", General, "Fully hide overlay when it loses focus"],
    ["Price check", PriceCheck, "Initial clipboard check delay"],
    ["Guided setup, overlays", SetupOverlays, "Expedition"],
    ["Guided setup, tab", SetupTab, "Expedition"],
  ])("hides on the page %s what it cannot do", async (_, page, text) => {
    expect(await render(page)).not.toContain(text);
    Reflect.deleteProperty(globalThis, "vaalcoreHost");
    expect(await render(page)).toContain(text);
  });

  it("offers the delay of a copy where the host waits for one", async () => {
    vi.stubGlobal("vaalcoreHost", { hasCopyDelay: true });

    expect(await render(PriceCheck)).toContain("Initial clipboard check delay");
  });

  it("does not count saved Expedition prices for the guided setup, and keeps them in the config", () => {
    const priceCheck = requireWidget<PriceCheckWidget>(
      "price-check",
      AppConfig(),
    );
    requireWidget<StashPricesWidget>("stash-prices", AppConfig()).enabled =
      false;
    priceCheck.expeditionPrices = true;

    expect(doneSteps(AppConfig(), NO_LINK).overlays).toBe(false);
    expect(priceCheck.expeditionPrices).toBe(true);
    Reflect.deleteProperty(globalThis, "vaalcoreHost");
    expect(doneSteps(AppConfig(), NO_LINK).overlays).toBe(true);
  });

  it("draws no Library widget, also when a saved config shows it", async () => {
    vi.stubGlobal("document", { documentElement: { lang: "" } });
    const config = { ...libraryDefaultWithModOptions(), wmWants: "show" };
    const app = createSSRApp(WidgetLibrary, { config }).use(await init("en"));

    expect(await renderToString(app)).toBe("<!---->");
  });

  it("opens the guided setup when the host asks for it, and else leaves the page", async () => {
    vi.stubGlobal("document", { documentElement: { lang: "" } });
    let open: ((event: { isSetup: boolean }) => void) | undefined;
    vi.mocked(Host.onEvent).mockImplementation((name, cb) => {
      if (name === "MAIN->OVERLAY::open-settings") {
        open = cb as (
          event: IpcEventPayload<"MAIN->OVERLAY::open-settings">,
        ) => void;
      }
      return new AbortController();
    });
    const app = createSSRApp(SettingsWindow, {
      config: { wmId: 9, wmType: "settings", wmWants: "show", wmFlags: [] },
    }).use(await init("en"));
    app.provide("wm", {
      widgets: shallowRef([]),
      size: shallowRef({ width: 1920, height: 1080 }),
      active: shallowRef(true),
    });
    let menu: Window | undefined;
    app.mixin({
      created(this: ComponentPublicInstance) {
        if ("menuItems" in this) menu = this as Window;
      },
    });
    await renderToString(app);
    const page = () =>
      present(menu).menuItems.find((item) => item.isSelected)?.name;

    present(open)({ isSetup: false });
    expect(page()).toBe("Hotkeys");
    present(open)({ isSetup: true });
    expect(page()).toBe("Guided setup");
  });
});
