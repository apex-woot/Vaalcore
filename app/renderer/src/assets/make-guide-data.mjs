// @ts-check

// Builds public/data/craft.json (the modifiers each base can roll) and public/data/build-guide.json (the names and
// places behind the ids of a .build file) from the RePoE export of the game's files, https://github.com/repoe-fork/poe2.
// Run it after a game patch: npm run make-guide-data

import fs from "fs";

const SOURCE = "https://repoe-fork.github.io/poe2/";

/** @param {string} file */
async function load(file) {
  // eslint-disable-next-line no-restricted-globals -- this script runs in Node, not in the page
  const response = await fetch(`${SOURCE}${file}.min.json`);
  if (!response.ok) throw new Error(`${file} (status ${response.status})`);
  return await response.json();
}

/** Keeps the shown part of the game's links, such as `[ItemRarity|Rare]`. @param {string} text */
const plain = (text) => text.replace(/\[(?:[^\]|]*\|)?([^\]]*)\]/g, "$1");

/** @param {string} file @param {unknown} data */
function save(file, data) {
  const text = JSON.stringify(data) + "\n";
  fs.writeFileSync(`./public/data/${file}`, text);
}

const [
  mods,
  modsByBase,
  baseItems,
  gems,
  tree,
  ascendancies,
  passiveTexts,
  statTexts,
] = await Promise.all(
  [
    "mods",
    "mods_by_base",
    "base_items",
    "skill_gems",
    "passive_skill_trees/Default",
    "ascendancies",
    "stat_translations/passive_skill_stat_descriptions",
    "stat_translations/stat_descriptions",
  ].map(load),
);

makeCraft();
makeBuildGuide();

function makeCraft() {
  const craftable = new Set();
  for (const line of fs
    .readFileSync("./public/data/en/items.ndjson", "utf-8")
    .trim()
    .split("\n")) {
    const item = JSON.parse(line);
    if (item.namespace === "ITEM" && item.craftable)
      craftable.add(item.refName);
  }

  /** @type {Map<string, number>} */
  const familyIds = new Map();
  /** @type {Map<string, number>} */
  const poolIds = new Map();
  /** @type {Record<string, number>} */
  const bases = {};

  /** @param {Map<string, number>} ids @param {unknown} value */
  function idOf(ids, value) {
    const key = JSON.stringify(value);
    const id = ids.get(key) ?? ids.size;
    ids.set(key, id);
    return id;
  }

  /** @param {Record<string, Record<string, number>> | undefined} families */
  const familyList = (families = {}) =>
    Object.values(families).map((tiers) =>
      idOf(familyIds, {
        groups: mods[Object.keys(tiers)[0]].groups,
        tiers: Object.keys(tiers)
          .map((id) => [mods[id].required_level, plain(mods[id].text ?? "")])
          .sort((a, b) => a[0] - b[0]),
      }),
    );

  for (const tagSets of Object.values(modsByBase)) {
    for (const { bases: ids, mods: pool } of Object.values(tagSets)) {
      if (!pool.prefix && !pool.suffix) continue;
      for (const id of ids) {
        const name = baseItems[id]?.name;
        if (!craftable.has(name)) continue;
        bases[name] = idOf(poolIds, [
          familyList(pool.prefix),
          familyList(pool.suffix),
        ]);
      }
    }
  }
  /** @param {Map<string, number>} ids */
  const values = (ids) => [...ids.keys()].map((key) => JSON.parse(key));
  save("craft.json", {
    bases,
    pools: values(poolIds),
    families: values(familyIds),
  });
}

function makeBuildGuide() {
  const textByStat = new Map();
  for (const text of [...statTexts, ...passiveTexts]) {
    for (const id of text.ids) textByStat.set(id, text);
  }
  const placeByHash = new Map();
  for (const group of tree.groups) {
    for (const {
      hash,
      radius,
      position_clockwise: step,
      connections,
    } of group.passives) {
      const angle = (2 * Math.PI * step) / tree.skills_per_orbit[radius];
      const distance = tree.orbit_radii[radius];
      placeByHash.set(hash, {
        x: Math.round(group.x + distance * Math.sin(angle)),
        y: Math.round(group.y - distance * Math.cos(angle)),
        connections,
      });
    }
  }

  const nodes = Object.values(tree.passives).filter(
    (node) => node.name && !node.name.startsWith("DNT-UNUSED"),
  );
  const indexByHash = new Map(nodes.map((node, index) => [node.hash, index]));
  /** @type {number[][]} */
  const lines = [];
  const passives = nodes.map((node, index) => {
    const place = placeByHash.get(node.hash);
    for (const hash of place.connections) {
      const other = indexByHash.get(hash);
      if (other !== undefined && nodes[other].ascendancy === node.ascendancy) {
        lines.push([index, other]);
      }
    }
    const kind = node.is_keystone ? 2 : node.is_notable ? 1 : 0;
    const text = passiveText(node.stats, textByStat);
    return [
      node.id,
      plain(node.name),
      kind,
      place.x,
      place.y,
      text,
      node.ascendancy ?? "",
    ];
  });

  save("build-guide.json", {
    ascendancies: Object.fromEntries(
      Object.entries(ascendancies).map(([id, { name }]) => [id, name]),
    ),
    // The folder of a gem differs between the tools that write .build files
    gems: Object.fromEntries(
      Object.entries(gems).map(([id, gem]) => [
        id.split("/").pop(),
        plain(gem.base_item.display_name),
      ]),
    ),
    passives,
    lines,
  });
}

/** @param {Record<string, number>} stats @param {Map<string, any>} textByStat */
function passiveText(stats, textByStat) {
  const out = new Set();
  for (const id of Object.keys(stats)) {
    const text = textByStat.get(id);
    if (!text) continue;
    const values = text.ids.map(
      (/** @type {string} */ stat) => stats[stat] ?? 0,
    );
    const variant = text.English.find((/** @type {any} */ { condition }) =>
      condition.every(
        (/** @type {any} */ { min, max, negated }, /** @type {number} */ i) =>
          (values[i] >= (min ?? -Infinity) &&
            values[i] <= (max ?? Infinity)) !== Boolean(negated),
      ),
    );
    if (!variant) continue;
    out.add(
      plain(
        variant.string.replace(
          /\{(\d+)\}/g,
          (/** @type {string} */ _, /** @type {string} */ i) =>
            shownNumber(
              values[+i],
              variant.index_handlers[+i] ?? [],
              variant.format[+i],
            ),
        ),
      ),
    );
  }
  return [...out].join("\n");
}

/** @param {number} value @param {string[]} handlers @param {string} format */
function shownNumber(value, handlers, format) {
  for (const handler of handlers) {
    if (handler === "negate") value = -value;
    else if (handler === "add_one") value += 1;
    else if (handler === "divide_by_one_hundred") value /= 100;
    else if (handler.startsWith("divide_by_ten")) value /= 10;
    else if (handler.startsWith("per_minute_to_per_second")) value /= 60;
    else if (handler.startsWith("milliseconds_to_seconds")) value /= 1000;
    else throw new Error(`Unknown number format ${handler}`);
  }
  const digits = String(Math.round(value * 100) / 100);
  return format.startsWith("+") && value > 0 ? `+${digits}` : digits;
}
