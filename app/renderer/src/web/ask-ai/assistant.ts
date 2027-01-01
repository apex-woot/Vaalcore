/** Sends questions to `/assistant` of the program in `host/`, which starts the user's own AI program. */

import { ownFetch } from "@/web/background/own-server";

export type Provider = "claude" | "codex";

/** The name of each provider, and the command that starts its program in a terminal. */
export const PROVIDERS: Record<Provider, { name: string; command: string }> = {
  claude: { name: "Claude", command: "claude" },
  codex: { name: "ChatGPT", command: "codex" },
};

const FAILURES = [
  "missing",
  "signed-out",
  "limit",
  "timeout",
  "stopped",
  "failed",
] as const;

/** Why there is no answer, as `Failure` in `host/src/assistant.rs` names it. */
export type Failure = (typeof FAILURES)[number];

export interface Question {
  provider: Provider;
  system: string;
  prompt: string;
}

export type Answer = { text: string } | { failure: Failure };

async function request(
  init?: RequestInit,
  path: `/${string}` = "/assistant",
): Promise<Record<string, unknown>> {
  const response = await ownFetch(path, {
    ...init,
    // The host returns 403 without it, as for /proxy
    headers: { "x-kalandra-proxy": "1" },
  });
  if (!response.ok) throw new Error(`The host answered ${response.status}`);
  return (await response.json()) as Record<string, unknown>;
}

/** Returns the providers whose program is on this computer, or null when the host did not say. */
export async function installedProviders(): Promise<Provider[] | null> {
  try {
    return (await request()).providers as Provider[];
  } catch (error) {
    console.error("[ask AI] Could not list the programs:", error);
    return null;
  }
}

let lastId = 0;

/** Returns a higher id than before, also after the page loads again, since the host stops all but the highest. */
function nextId(): number {
  lastId = Math.max(lastId + 1, Date.now());
  return lastId;
}

/** Asks a question, whose program the host ends when `signal` aborts before the answer. */
export async function ask(
  question: Question,
  signal: AbortSignal,
): Promise<Answer> {
  if (signal.aborted) return { failure: "stopped" };
  const id = nextId();
  const stop = () => {
    request({ method: "DELETE" }, `/assistant/${id}`).catch(
      (error: unknown) => {
        console.error("[ask AI] Could not stop the question:", error);
      },
    );
  };
  signal.addEventListener("abort", stop);
  try {
    const { text, error } = await request({
      method: "POST",
      body: JSON.stringify({ id, ...question }),
    });
    if (typeof text === "string") return { text };
    return { failure: FAILURES.find((known) => known === error) ?? "failed" };
  } catch (error) {
    console.error("[ask AI] The question failed:", error);
    return { failure: "failed" };
  } finally {
    signal.removeEventListener("abort", stop);
  }
}
