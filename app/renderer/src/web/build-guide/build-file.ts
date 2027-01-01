/**
 * The `.build` file of the game's Build Planner, which guide sites offer as a download:
 * https://www.pathofexile.com/developer/docs/game. Only the fields that the widget shows are here.
 */
export interface Build {
  name: string;
  author: string;
  link: string | null;
  description: string;
  ascendancy: string;
  passives: BuildPassive[];
  skills: BuildSkill[];
  slots: BuildSlot[];
}

/** The first and last character level that an entry is for. */
export type LevelRange = [from: number, to: number];

export interface BuildEntry {
  id: string;
  levels: LevelRange;
  note: string;
}

export interface BuildPassive extends BuildEntry {
  /** 1 or 2 for a passive that only one weapon set has, or 0. */
  weaponSet: number;
}

export interface BuildSkill extends BuildEntry {
  supports: BuildEntry[];
}

export interface BuildSlot extends BuildEntry {
  unique: string | null;
}

export const MAX_LEVEL = 100;
/** The builds of the guide sites have up to 50 kB. */
export const MAX_BUILD_BYTES = 300_000;
/** The most entries that are read from one list, several times what a character can have. */
const MAX_ENTRIES = 1000;
const MAX_SUPPORTS = 10;

type Fields = Record<string, unknown>;

const isFields = (value: unknown): value is Fields =>
  typeof value === "object" && value !== null && !Array.isArray(value);
// Rust's JSON reader refuses a config with half of a surrogate pair in it
const textOf = (value: unknown) =>
  typeof value === "string" ? value.toWellFormed() : "";

/** Removes the game's markup, such as `<red>{text}`, and keeps the text in it. */
function plainText(value: unknown): string {
  const isMarkup: boolean[] = [];
  return textOf(value)
    .replace(/\r\n/g, "\n")
    .replace(/<[^<>{}]*>\{|[{}]/g, (part) => {
      if (part !== "}") {
        isMarkup.push(part !== "{");
        return part === "{" ? part : "";
      }
      return isMarkup.pop() ? "" : part;
    })
    .trim();
}

/** Reads `[from, to]`, or the first level alone. */
function levelsOf(value: unknown): LevelRange {
  const [from, to] = Array.isArray(value) ? (value as unknown[]) : [value];
  return [
    Number.isFinite(from) ? Number(from) : 0,
    Number.isFinite(to) ? Number(to) : MAX_LEVEL,
  ];
}

/** Reads a list whose entries are an id or an object with one, and skips anything else. */
function entriesOf<T extends BuildEntry>(
  list: unknown,
  idField: string,
  read: (entry: BuildEntry, fields: Fields) => T,
): T[] {
  if (!Array.isArray(list)) return [];
  return list.slice(0, MAX_ENTRIES).flatMap((value: unknown) => {
    const fields = isFields(value) ? value : { [idField]: value };
    const id = textOf(fields[idField]);
    if (!id) return [];
    const levels = levelsOf(fields.level_interval);
    return read(
      { id, levels, note: plainText(fields.additional_text) },
      fields,
    );
  });
}

function webLink(value: unknown): string | null {
  const link = textOf(value);
  return URL.canParse(link) && new URL(link).protocol === "https:"
    ? link
    : null;
}

/** Reads the text of a `.build` file, or returns null when it is not one. */
export function parseBuild(text: string): Build | null {
  let file: unknown;
  try {
    file = JSON.parse(text.replace(/^\uFEFF/, ""));
  } catch {
    return null;
  }
  if (!isFields(file)) return null;

  const build = {
    name: plainText(file.name),
    author: textOf(file.author),
    link: webLink(file.link),
    description: plainText(file.description),
    ascendancy: textOf(file.ascendancy),
    passives: entriesOf(file.passives, "id", (entry, fields) => ({
      ...entry,
      weaponSet: Number(fields.weapon_set) || 0,
    })),
    skills: entriesOf(file.skills, "id", (entry, fields) => ({
      ...entry,
      supports: entriesOf(
        fields.support_skills,
        "id",
        (support) => support,
      ).slice(0, MAX_SUPPORTS),
    })),
    slots: entriesOf(file.inventory_slots, "inventory_id", (entry, fields) => ({
      ...entry,
      unique: textOf(fields.unique_name) || null,
    })),
  };
  const isEmpty =
    !build.passives.length && !build.skills.length && !build.slots.length;
  return build.name && !isEmpty ? build : null;
}

export function isForLevel({ levels }: BuildEntry, level: number): boolean {
  return level >= levels[0] && level <= levels[1];
}
