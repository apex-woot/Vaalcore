import { expect, it } from "vitest";
import { parseAnswer } from "@/web/ask-ai/answer-text";

/** The blocks as text, with the bold parts in brackets. */
const shown = (answer: string) =>
  parseAnswer(answer).map(({ isList, lines }) => [
    isList ? "list" : "text",
    ...lines.map((parts) =>
      parts.map(({ text, isBold }) => (isBold ? `[${text}]` : text)).join(""),
    ),
  ]);

it("splits an answer into paragraphs, lists and bold parts", () => {
  expect(
    shown("# Price\nAbout **4 div**.\n\nWhy:\n- **Life** roll\n\n* Chaos"),
  ).toEqual([
    ["text", "[Price]", "About [4 div]."],
    ["text", "Why:"],
    ["list", "[Life] roll", "Chaos"],
  ]);
});

it("keeps the text of a link and leaves HTML as text", () => {
  expect(shown("See [the notes](https://example.com/a) <img src=x>")).toEqual([
    ["text", "See the notes <img src=x>"],
  ]);
});
