import fs from "fs";
import { describe, expect, it } from "vitest";
import { isForLevel, parseBuild } from "@/web/build-guide/build-file";

const file = (fields: object) =>
  JSON.stringify({ name: "Test", passives: ["strength89"], ...fields });

describe("parseBuild", () => {
  it("reads ids with and without fields", () => {
    const build = parseBuild(
      "\uFEFF" +
        file({
          skills: [
            "Metadata/Items/Gems/SkillGemSpark",
            {
              id: "Metadata/Items/Gems/SkillGemEarthquake",
              level_interval: [5, 40],
              support_skills: ["Metadata/Items/Gems/SupportGemRage"],
            },
          ],
          inventory_slots: [
            { inventory_id: "Ring1", unique_name: "Kalandra's Touch" },
          ],
        }),
    );

    expect(build?.passives).toEqual([
      { id: "strength89", levels: [0, 100], note: "", weaponSet: 0 },
    ]);
    expect(build?.skills.map(({ levels }) => levels)).toEqual([
      [0, 100],
      [5, 40],
    ]);
    expect(build?.skills[1].supports[0].id).toBe(
      "Metadata/Items/Gems/SupportGemRage",
    );
    expect(build?.slots[0]).toMatchObject({
      id: "Ring1",
      unique: "Kalandra's Touch",
    });
  });

  it("removes nested markup from a note", () => {
    const note = "<b>{<m>{Step #1}}\r\n<rgb(200, 103, 110)>{Next: Life}";
    const build = parseBuild(
      file({ passives: [{ id: "a", additional_text: note }] }),
    );
    expect(build?.passives[0].note).toBe("Step #1\nNext: Life");
  });

  it("removes thousands of nested tags at once, and keeps other braces", () => {
    const deep = "<b>{".repeat(50_000) + "a {b}" + "}".repeat(50_000);
    const start = performance.now();
    const build = parseBuild(
      file({ passives: [{ id: "a", additional_text: deep }] }),
    );

    expect(build?.passives[0].note).toBe("a {b}");
    expect(performance.now() - start).toBeLessThan(500);
  });

  it("replaces half of a surrogate pair, which the host cannot save", () => {
    expect(parseBuild(file({ name: "a\ud800" }))?.name).toBe("a\ufffd");
  });

  it("limits the entries of a list", () => {
    const skills = Array.from({ length: 5000 }, () => ({
      id: "a",
      support_skills: Array.from({ length: 50 }, () => "b"),
    }));
    const build = parseBuild(file({ skills }));

    expect(build?.skills).toHaveLength(1000);
    expect(build?.skills[0].supports).toHaveLength(10);
  });

  it("reads the weapon set of a passive", () => {
    const build = parseBuild(
      file({ passives: ["a", { id: "b", weapon_set: 2 }] }),
    );
    expect(build?.passives.map(({ weaponSet }) => weaponSet)).toEqual([0, 2]);
  });

  it("keeps only a secure web link", () => {
    expect(parseBuild(file({ link: "https://example.com/a" }))?.link).toBe(
      "https://example.com/a",
    );
    expect(parseBuild(file({ link: "javascript:alert(1)" }))?.link).toBeNull();
    expect(parseBuild(file({ link: "no link" }))?.link).toBeNull();
  });

  it.each([
    ["text", "eNrtPWtz2zay"],
    ["another JSON file", '{"name":"x","version":1}'],
    ["a list", "[]"],
    ["wrong types", '{"name":5,"passives":{},"skills":[null,3]}'],
  ])("returns null for %s", (_, text) => {
    expect(parseBuild(text)).toBeNull();
  });
});

describe("isForLevel", () => {
  it("includes both ends of the range", () => {
    const entry = { id: "a", note: "", levels: [5, 40] as [number, number] };
    expect([4, 5, 40, 41].map((level) => isForLevel(entry, level))).toEqual([
      false,
      true,
      true,
      false,
    ]);
  });
});

describe("build-guide.json", () => {
  const data = JSON.parse(
    fs.readFileSync("public/data/build-guide.json", "utf8"),
  ) as {
    ascendancies: Record<string, string>;
    gems: Record<string, string>;
    passives: unknown[][];
    lines: number[][];
  };

  it("names the ids of the game's documentation", () => {
    expect(data.gems.SkillGemEarthquake).toBe("Earthquake");
    expect(data.ascendancies.Sorceress1).toBe("Stormweaver");
    expect(data.passives.some(([id]) => id === "strength89")).toBe(true);
  });

  it("joins only passives that it has", () => {
    expect(data.lines.flat().every((i) => i in data.passives)).toBe(true);
  });
});
