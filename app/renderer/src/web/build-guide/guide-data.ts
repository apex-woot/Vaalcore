import { fetchData } from "@/assets/data/fetch-data";

export enum PassiveKind {
  Small = 0,
  Notable = 1,
  Keystone = 2,
}

export interface Passive {
  name: string;
  kind: PassiveKind;
  x: number;
  y: number;
  text: string;
  /** The id of the ascendancy that the passive is in, or an empty text for one of the main tree. */
  ascendancy: string;
}

export interface GuideData {
  /** The names of the ascendancies and gems by id, in English. A gem's id is the last part of its game id. */
  ascendancies: Map<string, string>;
  gems: Map<string, string>;
  passives: Map<string, Passive>;
  lines: Array<[Passive, Passive]>;
}

/** The file that `make-guide-data.mjs` writes. */
interface GuideFile {
  ascendancies: Record<string, string>;
  gems: Record<string, string>;
  passives: Array<
    [
      id: string,
      name: string,
      kind: PassiveKind,
      x: number,
      y: number,
      text: string,
      ascendancy: string,
    ]
  >;
  lines: Array<[number, number]>;
}

let loading: Promise<GuideData> | undefined;

/** Loads the file at the first call, since a user without a build never needs it. */
export async function loadGuideData(): Promise<GuideData> {
  loading ??= fetchData("build-guide.json").then(async (response) =>
    readGuideFile((await response.json()) as GuideFile),
  );
  try {
    return await loading;
  } catch (error) {
    loading = undefined;
    throw error;
  }
}

function readGuideFile(file: GuideFile): GuideData {
  const passives = file.passives.map(
    ([, name, kind, x, y, text, ascendancy]): Passive => ({
      name,
      kind,
      x,
      y,
      text,
      ascendancy,
    }),
  );
  return {
    ascendancies: new Map(Object.entries(file.ascendancies)),
    gems: new Map(Object.entries(file.gems)),
    passives: new Map(file.passives.map(([id], i) => [id, passives[i]])),
    lines: file.lines.map(([from, to]) => [passives[from], passives[to]]),
  };
}

export function gemRefName(data: GuideData, id: string): string {
  const key = id.slice(id.lastIndexOf("/") + 1);
  return data.gems.get(key) ?? key;
}
