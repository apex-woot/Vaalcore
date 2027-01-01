import type { ParsedItem } from "@/parser";

/** The UI text keys that say why the app cannot read an item. */
export interface ParseError {
  name: string;
  message: string;
  rawText: ParsedItem["rawText"];
  format?: string[];
}

export function toParseError(err: string, rawText: string): ParseError {
  if (err.startsWith("item.wrong_language")) {
    const [name, gameLang, eeLang] = err.split("|");
    return {
      name,
      message: `${name}_help`,
      rawText,
      format: [gameLang, eeLang],
    };
  }
  return { name: err, message: `${err}_help`, rawText };
}
