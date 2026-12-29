import { ref, shallowRef } from "vue";
import type { Answer, Failure } from "./assistant";

export interface Message {
  role: "player" | "assistant";
  text: string;
}

/**
 * Holds one conversation in memory. `send` gets all its messages, of which the last is the open question, and a signal
 * that aborts when the user no longer wants the answer.
 */
export function createChat(
  send: (messages: Message[], signal: AbortSignal) => Promise<Answer>,
) {
  const messages = ref<Message[]>([]);
  const isWaiting = shallowRef(false);
  const failure = shallowRef<Failure | null>(null);
  let open = new AbortController();

  async function request() {
    open = new AbortController();
    const { signal } = open;
    failure.value = null;
    isWaiting.value = true;
    const answer = await send([...messages.value], signal).catch(
      (error: unknown) => {
        console.error("[ask AI] Could not send the question:", error);
        return { failure: "failed" } satisfies Answer;
      },
    );
    // The user cleared or closed the chat, or checks another item
    if (signal.aborted) return;
    isWaiting.value = false;
    if ("text" in answer) {
      messages.value.push({ role: "assistant", text: answer.text });
    } else {
      failure.value = answer.failure;
    }
  }

  return {
    messages,
    isWaiting,
    failure,
    async ask(text: string) {
      if (isWaiting.value || !text.trim()) return;
      // The question without an answer makes room for the new one
      if (failure.value) messages.value.pop();
      messages.value.push({ role: "player", text: text.trim() });
      await request();
    },
    retry: request,
    /** Stops the open question, which stays to ask again. */
    stop() {
      if (!isWaiting.value) return;
      open.abort();
      isWaiting.value = false;
      failure.value = "stopped";
    },
    clear() {
      open.abort();
      messages.value = [];
      isWaiting.value = false;
      failure.value = null;
    },
  };
}
