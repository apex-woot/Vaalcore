import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { ask, installedProviders } from "@/web/ask-ai/assistant";

const QUESTION = { provider: "codex", system: "s", prompt: "p" } as const;
const { signal } = new AbortController();
const requests: Array<[string, RequestInit | undefined]> = [];

function hostAnswers(body: unknown, ok = true) {
  vi.stubGlobal("window", {
    fetch: async (url: string, init?: RequestInit) => {
      requests.push([url, init]);
      return { ok, status: ok ? 200 : 500, json: async () => body };
    },
  });
}

const sentId = (init?: RequestInit) =>
  init?.body && (JSON.parse(init.body as string) as Record<string, unknown>).id;

beforeEach(() => {
  requests.length = 0;
  vi.spyOn(console, "error").mockImplementation(() => {});
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

it("sends the question with the header that the host needs", async () => {
  hostAnswers({ text: "Yes" });
  vi.spyOn(Date, "now").mockReturnValue(4e12);

  expect(await ask(QUESTION, signal)).toEqual({ text: "Yes" });
  expect(requests).toEqual([
    [
      "/assistant",
      {
        method: "POST",
        body: JSON.stringify({ id: 4e12, ...QUESTION }),
        headers: { "x-kalandra-proxy": "1" },
      },
    ],
  ]);
});

it("returns the reason of the host, and failed for one it does not know", async () => {
  hostAnswers({ error: "signed-out" });
  expect(await ask(QUESTION, signal)).toEqual({ failure: "signed-out" });
  hostAnswers({ error: "new" });
  expect(await ask(QUESTION, signal)).toEqual({ failure: "failed" });
  hostAnswers({}, false);
  expect(await ask(QUESTION, signal)).toEqual({ failure: "failed" });
});

it("lists the installed programs, and null when the host does not answer", async () => {
  hostAnswers({ providers: ["codex"] });
  expect(await installedProviders()).toEqual(["codex"]);
  hostAnswers({}, false);
  expect(await installedProviders()).toBeNull();
});

it("stops the question that the user cleared by its id, and gives the next one a higher id", async () => {
  vi.spyOn(Date, "now").mockReturnValue(5e12);
  vi.stubGlobal("window", {
    fetch: (url: string, init?: RequestInit) => {
      requests.push([url, init]);
      return new Promise(() => {});
    },
  });
  const first = new AbortController();

  void ask(QUESTION, first.signal);
  first.abort();
  void ask(QUESTION, signal);

  expect(
    requests.map(([url, init]) => [init?.method, url, sentId(init)]),
  ).toEqual([
    ["POST", "/assistant", 5e12],
    ["DELETE", `/assistant/${5e12}`, undefined],
    ["POST", "/assistant", 5e12 + 1],
  ]);
});

it("sends no question that the user cleared, and stops none that has its answer", async () => {
  hostAnswers({ text: "Yes" });
  const controller = new AbortController();
  await ask(QUESTION, controller.signal);
  controller.abort();

  expect(await ask(QUESTION, controller.signal)).toEqual({
    failure: "stopped",
  });
  expect(requests).toHaveLength(1);
});
