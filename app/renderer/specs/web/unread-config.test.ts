import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { ConfigProblem } from "@ipc/config-problem";
import type { IpcEventPayload } from "@ipc/types";
import { present } from "@specs/present";
import { Host } from "@/web/background/IPC";
import type * as ConfigModule from "@/web/Config";
import { saveProblem } from "@/web/unread-config";

// Config.ts loads every widget through the registry
vi.mock("@/web/overlay/widget-registry", () => ({
  registry: { widgets: [] },
}));

const page = await vi.importActual<typeof ConfigModule>("@/web/Config");

type Changed = IpcEventPayload<"MAIN->CLIENT::config-changed">;
type NotSaved = IpcEventPayload<"MAIN->CLIENT::config-not-saved">;

const UNREADABLE: ConfigProblem = {
  reason: "unreadable",
  file: "config.json",
  message: "EBUSY: resource busy or locked, open",
};

let receive: (event: Changed) => void;
let fail: (event: NotSaved) => void;

/** Loads the page's config as at its start, from the account name in config.json or, for null, after main could not read it. */
async function start(savedName: string | null) {
  Host.configProblem.value = savedName === null ? UNREADABLE : null;
  vi.mocked(Host.getConfig).mockResolvedValueOnce(
    savedName === null ? null : configOf(savedName),
  );
  await page.initConfig();
}

function configOf(accountName: string): string {
  return JSON.stringify({ ...page.defaultConfig(), accountName });
}

/** Changes a setting of the page and returns what the page then sends to main. */
function saveWith(accountName: string) {
  vi.mocked(Host.sendEvent).mockClear();
  page.AppConfig().accountName = accountName;
  page.saveConfig();
  const [event] = present(vi.mocked(Host.sendEvent).mock.calls.at(-1));
  if (event.name !== "CLIENT->MAIN::save-config") throw new Error(event.name);
  const { contents, ...rest } = event.payload;
  return { accountName: JSON.parse(contents).accountName, ...rest };
}

beforeEach(() => {
  vi.stubGlobal("document", { documentElement: { style: {} } });
  vi.mocked(Host.onEvent).mockImplementation((name, listener) => {
    if (name === "MAIN->CLIENT::config-changed") {
      receive = listener as typeof receive;
    }
    if (name === "MAIN->CLIENT::config-not-saved") {
      fail = listener as typeof fail;
    }
    return new AbortController();
  });
});

afterEach(() => {
  Host.configProblem.value = null;
  vi.unstubAllGlobals();
  vi.mocked(Host.onEvent).mockReset();
});

describe("a page that started while config.json could not be read", () => {
  beforeEach(async () => {
    await start(null);
  });

  it("says so with each save, since its settings are not the user's", () => {
    expect(saveWith("A#1")).toEqual({ accountName: "A#1", isFileUnread: true });
    expect(saveWith("B#2")).toEqual({ accountName: "B#2", isFileUnread: true });
  });

  it("takes the user's settings from a page that read the file, and saves as usual from then on", () => {
    receive({ contents: configOf("User#1") });
    expect(page.AppConfig().accountName).toBe("User#1");
    expect(Host.configProblem.value).toBeNull();
    expect(saveWith("User#2")).toEqual({ accountName: "User#2" });
  });

  it("takes the settings of another page that could not read it either, for this run", () => {
    receive({ contents: configOf("Guest#1"), isFileUnread: true });
    expect(page.AppConfig().accountName).toBe("Guest#1");
    expect(saveWith("Guest#2")).toEqual({
      accountName: "Guest#2",
      isFileUnread: true,
    });
  });
});

describe("a page that read config.json", () => {
  beforeEach(async () => {
    await start("User#1");
  });

  it("saves without that note", () => {
    expect(saveWith("User#2")).toEqual({ accountName: "User#2" });
  });

  it("keeps its settings when a page saves that could not read the file", () => {
    receive({ contents: configOf(""), isFileUnread: true });
    expect(page.AppConfig().accountName).toBe("User#1");
    expect(saveWith("User#4")).toEqual({ accountName: "User#4" });
  });

  it("sends settings again that the host could not save, and names the problem until a save works", () => {
    const contents = () => {
      const [event] = present(vi.mocked(Host.sendEvent).mock.calls.at(-1));
      return (event.payload as { contents: string }).contents;
    };
    saveWith("User#2");
    vi.mocked(Host.sendEvent).mockClear();
    page.saveConfig();
    expect(Host.sendEvent).not.toHaveBeenCalled();

    fail({ contents: configOf("User#2"), message: "disk full" });
    expect(saveProblem.value).toBe("disk full");
    page.saveConfig();
    expect(JSON.parse(contents()).accountName).toBe("User#2");

    receive({ contents: contents() });
    expect(saveProblem.value).toBeNull();
    vi.mocked(Host.sendEvent).mockClear();
    page.saveConfig();
    expect(Host.sendEvent).not.toHaveBeenCalled();
  });

  it("keeps a newer change when two saves with the same settings are answered late", () => {
    const sent = ["A#1", "B#1", "A#1"].map((name) => {
      saveWith(name);
      const [event] = present(vi.mocked(Host.sendEvent).mock.calls.at(-1));
      return event.payload as Changed;
    });
    page.AppConfig().accountName = "C#1";

    for (const answer of sent) receive(answer);

    expect(page.AppConfig().accountName).toBe("C#1");
  });

  it("takes the settings of another page that read it", () => {
    receive({ contents: configOf("User#3") });
    expect(page.AppConfig().accountName).toBe("User#3");
  });
});

it("a page that started without a config.json, or with one that main moved aside, saves as usual", async () => {
  await start("User#1");
  vi.mocked(Host.getConfig).mockResolvedValueOnce(null);
  await page.initConfig();
  expect(saveWith("New#1")).toEqual({ accountName: "New#1" });

  Host.configProblem.value = {
    reason: "no-config",
    file: "config.json",
    backup: "config-broken.json",
  };
  expect(saveWith("New#2")).toEqual({ accountName: "New#2" });
});
