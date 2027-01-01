export interface Part {
  text: string;
  isBold: boolean;
}

/** Lines that belong together: a bullet list, or a paragraph. */
export interface Block {
  isList: boolean;
  lines: Part[][];
}

const BULLET = /^\s*[-*•]\s+/;

function parseLine(line: string): Part[] {
  const plain = line
    .replace(BULLET, "")
    .replace(/^#+\s+(.*)$/, (_, title) => `**${title.replaceAll("**", "")}**`)
    .replace(/\[([^\]]+)\]\([^)\s]+\)/g, "$1");
  return plain
    .split("**")
    .map((text, i) => ({ text, isBold: i % 2 === 1 }))
    .filter(({ text }) => text);
}

/** Splits an answer into paragraphs and lists with bold parts. The rest of its Markdown stays text. */
export function parseAnswer(answer: string): Block[] {
  const blocks: Block[] = [];
  let isNew = true;
  for (const line of answer.split("\n")) {
    if (!line.trim()) {
      isNew = true;
      continue;
    }
    const isList = BULLET.test(line);
    const last = blocks.at(-1);
    if (last?.isList === isList && (isList || !isNew)) {
      last.lines.push(parseLine(line));
    } else {
      blocks.push({ isList, lines: [parseLine(line)] });
    }
    isNew = false;
  }
  return blocks;
}
