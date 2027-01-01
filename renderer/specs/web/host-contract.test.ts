import { expect, it } from "vitest";
import type { ConfigProblem } from "@ipc/config-problem";
import type {
  HostConfig,
  HostState,
  IpcEvent,
  IpcEventPayload,
  ShortcutAction,
} from "@ipc/types";

type PageMessage = Extract<
  IpcEvent["name"],
  `${"CLIENT" | "OVERLAY"}->MAIN::${string}`
>;
type UserAction = IpcEventPayload<"CLIENT->MAIN::user-action">;
type WriteData = IpcEventPayload<"CLIENT->MAIN::write-data">;
type Action = ShortcutAction["action"];

// Each mapped type below makes `tsc` fail until a new message, action or reason has its example here

const actions: { [Type in Action["type"]]: Required<Action> & { type: Type } } =
  {
    "toggle-overlay": { type: "toggle-overlay" },
    "copy-item": {
      type: "copy-item",
      target: "price-check",
      focusOverlay: true,
    },
    "trigger-event": { type: "trigger-event", target: "read-screen" },
    "stash-search": { type: "stash-search", text: '"T15"' },
    "paste-in-chat": { type: "paste-in-chat", text: "/hideout", send: true },
  };

const hostConfig: Required<HostConfig> = {
  shortcuts: Object.values(actions).map((action, index) => ({
    shortcut: `Alt + ${index}`,
    keepModKeys: true,
    action,
  })),
  controllerActions: [{ buttons: [4, 5], action: actions["toggle-overlay"] }],
  restoreClipboard: true,
  clientLog: "/logs/Client.txt",
  gameConfig: "/config/poe2_production_Config.ini",
  stashScroll: true,
  overlayKey: "Alt + Space",
  logKeys: true,
  windowTitle: "Path of Exile 2 (window)",
  readClientLog: true,
  libraryAlpha: true,
  libraryOutputPath: "/library",
  initialDelay: 48,
  alwaysShowOverlay: true,
  hideOverlayOnBlur: true,
  stashCapture: true,
  expeditionPrices: true,
  language: "en",
  startWithGame: true,
};

const userActions: {
  [Name in UserAction["action"]]: UserAction & { action: Name };
} = {
  "quit": { action: "quit" },
  "check-for-update": { action: "check-for-update" },
  "update-and-restart": { action: "update-and-restart" },
  "stash-search": { action: "stash-search", text: '"T15"' },
};

const writes: {
  [Name in WriteData["action"]]: Array<WriteData & { action: Name }>;
} = {
  "log-item": [{ action: "log-item", text: "a,b" }],
  "session": [
    { action: "session", start: true, name: "first", header: "a,b" },
    { action: "session", start: false },
  ],
  "client-log-event": [
    {
      action: "client-log-event",
      data: { type: "game-start", ts: 1765544490000, ms: 1004484500 },
    },
  ],
};

const pageMessages: {
  [Name in PageMessage]: Array<Required<IpcEventPayload<Name>>>;
} = {
  "CLIENT->MAIN::save-config": [{ contents: '{"configVersion":64}' }],
  "CLIENT->MAIN::update-host-config": [hostConfig],
  "CLIENT->MAIN::used-recently": [{ isOverlay: true }],
  "CLIENT->MAIN::user-action": Object.values(userActions),
  "CLIENT->MAIN::log-entry": [{ level: "warn", message: "No league list" }],
  "CLIENT->MAIN::write-data": Object.values(writes).flat(),
  "OVERLAY->MAIN::focus-game": [undefined],
  "OVERLAY->MAIN::focus-overlay": [{ byController: true }],
  "OVERLAY->MAIN::render-state": [{ shouldShow: true }],
  "OVERLAY->MAIN::track-area": [
    {
      holdKey: "Ctrl",
      closeThreshold: 40,
      from: { x: 1, y: 2 },
      area: { x: 3, y: 4, width: 460, height: 1080 },
      dpr: 2,
    },
  ],
  "OVERLAY->MAIN::controller-press": [{ buttons: [4, 5] }],
  "OVERLAY->MAIN::read-text": [{ id: 1, image: "iVBORw0KGgo=" }],
  "OVERLAY->MAIN::reading-shown": [
    {
      buttons: [{ id: "open-prices", x: 1, y: 2, width: 30, height: 40 }],
      closeOnClick: true,
      closeOnWheel: "ctrl",
    },
  ],
  "OVERLAY->MAIN::copy-item": [{ id: "1", at: { x: 1, y: 2 } }],
};

const configProblems: {
  [Reason in ConfigProblem["reason"]]: ConfigProblem & { reason: Reason };
} = {
  "unreadable": {
    reason: "unreadable",
    file: "/data/config.json",
    message: "permission denied",
  },
  "not-json": {
    reason: "not-json",
    file: "/data/config.json",
    backup: "/data/config-broken-1.json",
  },
};

const hostState: HostState = {
  contents: '{"configVersion":64}',
  configProblem: null,
  version: "0.27.7",
  updater: { state: "initial" },
};

it("writes the examples that the Rust tests of host/ read", async () => {
  const contract = {
    pageMessages: Object.entries(pageMessages).flatMap(([name, payloads]) =>
      payloads.map((payload) => ({ name, payload })),
    ),
    hostState,
    configProblems: Object.values(configProblems),
  };

  // After a change of the types, `npx vitest run host-contract -u` writes the file, and `cargo test` then reads it
  await expect(`${JSON.stringify(contract, null, 2)}\n`).toMatchFileSnapshot(
    "../../../host/src/contract.json",
  );
});
