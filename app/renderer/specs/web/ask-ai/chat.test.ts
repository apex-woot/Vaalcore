import { describe, expect, it, vi } from "vitest";
import type { Answer } from "@/web/ask-ai/assistant";
import { createChat, type Message } from "@/web/ask-ai/chat";

/** A chat whose answers the test gives by hand, in the order of the questions. */
function chatWithHeldAnswers() {
  const sent: Message[][] = [];
  const answers: Array<(answer: Answer) => void> = [];
  const signals: AbortSignal[] = [];
  const chat = createChat((messages, signal) => {
    sent.push(messages);
    signals.push(signal);
    return new Promise((resolve) => answers.push(resolve));
  });
  return { chat, sent, signals, answers };
}
const texts = (messages: Message[]) => messages.map(({ text }) => text);

describe("createChat", () => {
  it("waits for the answer, and sends the earlier messages with the next question", async () => {
    const { chat, sent, answers } = chatWithHeldAnswers();

    const first = chat.ask(" What is it worth? ");
    expect(chat.isWaiting.value).toBe(true);
    answers[0]({ text: "4 div" });
    await first;
    expect(chat.isWaiting.value).toBe(false);
    void chat.ask("Why?");

    expect(sent[1]).toEqual([
      { role: "player", text: "What is it worth?" },
      { role: "assistant", text: "4 div" },
      { role: "player", text: "Why?" },
    ]);
  });

  it("asks nothing for an empty text or while it waits", () => {
    const { chat, sent } = chatWithHeldAnswers();

    void chat.ask("  ");
    void chat.ask("One");
    void chat.ask("Two");

    expect(sent.map(texts)).toEqual([["One"]]);
  });

  it("keeps the question after a failure and sends it again", async () => {
    const { chat, sent, answers } = chatWithHeldAnswers();

    const first = chat.ask("One");
    answers[0]({ failure: "timeout" });
    await first;
    expect(chat.failure.value).toBe("timeout");
    const again = chat.retry();
    expect(chat.failure.value).toBeNull();
    answers[1]({ text: "Yes" });
    await again;

    expect(sent.map(texts)).toEqual([["One"], ["One"]]);
    expect(texts(chat.messages.value)).toEqual(["One", "Yes"]);
  });

  it("replaces a failed question with a new one", async () => {
    const { chat, sent, answers } = chatWithHeldAnswers();

    const first = chat.ask("One");
    answers[0]({ failure: "failed" });
    await first;
    void chat.ask("Two");

    expect(texts(sent[1])).toEqual(["Two"]);
  });

  it("drops an answer that comes after a clear", async () => {
    const { chat, signals, answers } = chatWithHeldAnswers();

    const old = chat.ask("About the ring");
    chat.clear();
    const next = chat.ask("About the bow");
    expect(signals.map(({ aborted }) => aborted)).toEqual([true, false]);
    answers[0]({ text: "The ring is good" });
    await old;
    expect(chat.isWaiting.value).toBe(true);
    answers[1]({ text: "The bow is bad" });
    await next;

    expect(texts(chat.messages.value)).toEqual([
      "About the bow",
      "The bow is bad",
    ]);
  });

  it("keeps a question that it stops, to ask it again", async () => {
    const { chat, sent, signals, answers } = chatWithHeldAnswers();

    chat.stop();
    expect(chat.failure.value).toBeNull();
    const old = chat.ask("One");
    chat.stop();
    answers[0]({ text: "late" });
    await old;
    expect(signals[0].aborted).toBe(true);
    expect(chat.isWaiting.value).toBe(false);
    expect(chat.failure.value).toBe("stopped");
    void chat.retry();

    expect(sent.map(texts)).toEqual([["One"], ["One"]]);
  });

  it("stops waiting when the question cannot be built", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    const chat = createChat(() => Promise.reject(new Error("no data")));

    await chat.ask("One");

    expect(chat.isWaiting.value).toBe(false);
    expect(chat.failure.value).toBe("failed");
  });
});
