/** Reads the config that the user edits as text on the Config file page. */

import { type Config, defaultConfig } from "@/web/Config";
import type { Widget } from "@/web/overlay/widgets";

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/** Returns the paths of the values that are missing or of another kind than in `sample`. */
function wrongPaths(value: unknown, sample: unknown, path: string): string[] {
  if (isObject(sample)) {
    if (!isObject(value)) return [path];
    return Object.keys(sample).flatMap((key) =>
      wrongPaths(value[key], sample[key], path ? `${path}.${key}` : key),
    );
  }
  if (value === undefined) return [path];
  const isSameKind = Array.isArray(sample)
    ? Array.isArray(value)
    : typeof sample === "number"
      ? typeof value === "number"
      : // Many texts and switches can also be null, or one in place of the other
        typeof value !== "object" || value === null;
  return isSameKind ? [] : [path];
}

function wrongValues(config: object): string[] {
  const { widgets: samples, ...rest } = defaultConfig();
  const wrong = wrongPaths(config, rest, "");
  if (!("widgets" in config) || !Array.isArray(config.widgets)) {
    return [...wrong, "widgets"];
  }
  const widgets: unknown[] = config.widgets;
  widgets.forEach((widget, index) => {
    const id = isObject(widget) ? widget.wmId : undefined;
    const isUsed = widgets.some(
      (other, at) => at < index && isObject(other) && other.wmId === id,
    );
    if (typeof id !== "number" || isUsed) wrong.push(`widgets.${index}.wmId`);
  });
  for (const widget of samples) {
    // Its id and place in the order are its own
    const sample: Partial<Widget> = { ...widget };
    delete sample.wmId;
    delete sample.wmZorder;
    const own = widgets.filter(
      (widget) => isObject(widget) && widget.wmType === sample.wmType,
    );
    // The user can remove a widget such as the notepad, but not the ones that the app reads
    if (!own.length) wrong.push(`widgets.${sample.wmType}`);
    for (const found of own) {
      wrong.push(...wrongPaths(found, sample, `widgets.${sample.wmType}`));
    }
  }
  return wrong;
}

/**
 * Returns the config in `text`. It throws an error that names what is wrong, unless `current` has the same fault, since
 * an old config can lack a value that the app does without.
 */
export function parseConfigText(text: string, current: Config): Config {
  const config: Config = JSON.parse(text);
  if (!isObject(config)) throw new Error("{ }");
  const known = wrongValues(current);
  const wrong = wrongValues(config).filter((path) => !known.includes(path));
  if (config.configVersion !== current.configVersion) {
    wrong.push("configVersion");
  }
  // Save hides the Settings window by its id
  const settingsId = (widgets: Widget[]) =>
    widgets.find((widget) => widget.wmType === "settings")?.wmId;
  if (
    !wrong.length &&
    settingsId(config.widgets) !== settingsId(current.widgets)
  ) {
    wrong.push("widgets.settings.wmId");
  }
  if (wrong.length) throw new Error(wrong.join(", "));
  return config;
}
