<template>
  <Widget :config="config" :removable="false" readonly :title="t(':name')">
    <div
      class="widget-default-style p-2 text-gray-400 flex flex-col gap-2 min-h-0"
      style="width: 34rem; max-width: 100%; max-height: 75vh"
    >
      <div class="flex items-center gap-2">
        <div class="flex-1 min-w-0">
          <template v-if="build">
            <div class="text-gray-200 truncate">{{ build.name }}</div>
            <div class="text-sm truncate">
              {{ subtitle }}
              <a
                v-if="build.link"
                :href="build.link"
                target="_blank"
                class="underline"
                >{{ t(":open_guide") }}</a
              >
            </div>
          </template>
          <p v-else>{{ t(":how_to") }}</p>
        </div>
        <label class="btn cursor-pointer whitespace-nowrap">
          <i class="fas fa-file-import" /> {{ t(":open_file") }}
          <input type="file" class="sr-only" @change="openFile" />
        </label>
      </div>
      <p v-if="problem" class="text-red-400">{{ t(problem) }}</p>
      <template v-if="build && data">
        <div class="flex items-start justify-between">
          <ui-tabs v-model="config.tab" :tabs="tabs" />
          <label class="flex items-center gap-1">
            {{ t(":level") }}
            <input
              v-model.number="config.level"
              type="number"
              min="1"
              :max="MAX_LEVEL"
              class="w-16 rounded bg-gray-700 text-gray-200 px-1"
            />
          </label>
        </div>
        <div class="overflow-y-auto min-h-0">
          <p v-if="build.description" class="mb-2 text-sm whitespace-pre-line">
            {{ build.description }}
          </p>
          <ul v-if="config.tab === 'gear'">
            <li v-for="(slot, i) in gear" :key="i" :class="$style.row">
              <span class="w-24 shrink-0 text-gray-500">{{ slot.label }}</span>
              <div class="flex-1 min-w-0">
                <button
                  v-if="slot.unique"
                  class="text-orange-400 underline text-left"
                  :title="t(':check_price')"
                  @click="checkPrice($event, slot.unique)"
                >
                  {{ slot.unique.name }}
                </button>
                <span v-else class="text-gray-200">{{ slot.title }}</span>
                <p class="text-sm whitespace-pre-line">{{ slot.note }}</p>
              </div>
            </li>
          </ul>
          <ul v-else-if="config.tab === 'gems'">
            <li v-for="(skill, i) in skills" :key="i" :class="$style.row">
              <span class="w-8 h-8 shrink-0"
                ><ui-item-img
                  v-if="skill.icon"
                  :icon="skill.icon"
                  overflow-hidden
              /></span>
              <div class="flex-1 min-w-0">
                <span class="text-gray-200">{{ skill.name }}</span>
                <div class="text-sm">{{ skill.supports.join(", ") }}</div>
                <p
                  v-for="note in skill.notes"
                  :key="note"
                  class="text-sm text-gray-500 whitespace-pre-line"
                >
                  {{ note }}
                </p>
              </div>
            </li>
          </ul>
          <template v-else>
            <ui-tabs
              v-if="hasWeaponSets"
              :model-value="String(weaponSet)"
              :tabs="[
                { value: '1', label: t(':weapon_set', [1]) },
                { value: '2', label: t(':weapon_set', [2]) },
              ]"
              @update:model-value="weaponSet = Number($event)"
            />
            <passive-map
              :passives="mainPassives"
              :lines="data.lines"
              :selected="selected"
              :label="t(':tree')"
              @select="selected = $event"
            />
            <div class="my-1 min-h-16 text-sm">
              <template v-if="selected">
                <div class="text-gray-200">{{ selected.name }}</div>
                <p class="whitespace-pre-line">{{ selected.text }}</p>
                <p class="whitespace-pre-line text-gray-500">
                  {{ passiveNotes.get(selected) }}
                </p>
              </template>
              <p v-else>{{ t(":point_at_passive") }}</p>
            </div>
            <p v-if="unknownPassives" class="text-orange-400 text-sm">
              {{ t(":old_passives", [unknownPassives]) }}
            </p>
            <template v-for="list in passiveLists" :key="list.title">
              <h3 class="mt-2 text-gray-200">{{ list.title }}</h3>
              <ul>
                <li
                  v-for="passive in list.passives"
                  :key="passive.name + passive.x"
                  :class="$style.row"
                  @mouseenter="selected = passive"
                >
                  <span class="w-40 shrink-0">{{ passive.name }}</span>
                  <div class="flex-1 text-sm whitespace-pre-line">
                    {{ passive.text }}
                    <p class="text-gray-500">{{ passiveNotes.get(passive) }}</p>
                  </div>
                </li>
              </ul>
            </template>
          </template>
          <p v-if="!hasEntries">{{ t(":nothing_here") }}</p>
        </div>
      </template>
    </div>
  </Widget>
</template>

<script lang="ts">
import type { WidgetSpec } from "../overlay/interfaces";
import { buildGuideDefault, type BuildGuideWidget } from "./widget";

export default {
  widget: {
    type: "build-guide",
    instances: "single",
    initInstance: buildGuideDefault,
  } satisfies WidgetSpec,
};
</script>

<script setup lang="ts">
import { computed, shallowRef, watch } from "vue";
import { createVirtualItem, ItemRarity } from "@/parser/ParsedItem";
import { type BaseType, ITEM_BY_REF } from "@/assets/data";
import { Host } from "@/web/background/IPC";
import { useClientLog } from "@/web/client-log/client-log";
import { useI18nNs } from "@/web/i18n";
import UiItemImg from "@/web/ui/UiItemImg.vue";
import UiTabs from "@/web/ui/UiTabs.vue";
import Widget from "../overlay/Widget.vue";
import {
  type BuildEntry,
  isForLevel,
  MAX_BUILD_BYTES,
  MAX_LEVEL,
  parseBuild,
} from "./build-file";
import {
  gemRefName,
  type GuideData,
  loadGuideData,
  type Passive,
  PassiveKind,
} from "./guide-data";
import PassiveMap from "./PassiveMap.vue";

const props = defineProps<{ config: BuildGuideWidget }>();

const { t } = useI18nNs("build_guide");
const { playerLevel } = useClientLog();

const build = computed(() => props.config.build);
const data = shallowRef<GuideData | null>(null);
const problem = shallowRef<string | null>(null);
const selected = shallowRef<Passive | null>(null);

const tabs = computed(() => [
  { value: "gear", label: t(":gear") },
  { value: "gems", label: t(":gems") },
  { value: "tree", label: t(":tree") },
]);

// The log names the level only when the character reaches it
watch(playerLevel, (level) => {
  props.config.level = level;
});

watch(
  () => build.value !== null && props.config.wmWants === "show",
  async (isShown) => {
    if (!isShown || data.value) return;
    try {
      data.value = await loadGuideData();
    } catch (error) {
      problem.value = ":load_failed";
      console.error("[build guide] Could not load the game data:", error);
    }
  },
  { immediate: true },
);

async function openFile(e: Event) {
  const input = e.target as HTMLInputElement;
  const file = input.files?.[0];
  if (!file) return;
  const opened =
    file.size <= MAX_BUILD_BYTES
      ? parseBuild(await file.text().catch(() => ""))
      : null;
  // The same file can be picked again after a change
  input.value = "";
  problem.value = opened ? null : ":not_a_build";
  if (!opened) return;
  props.config.build = opened;
  props.config.level = MAX_LEVEL;
  selected.value = null;
}

const subtitle = computed(() => {
  if (!build.value) return "";
  const { ascendancy, author } = build.value;
  return [data.value?.ascendancies.get(ascendancy) ?? ascendancy, author]
    .filter(Boolean)
    .join(" · ");
});

const forLevel = <T extends BuildEntry>(entries: T[]) =>
  entries.filter((entry) => isForLevel(entry, props.config.level));

const SLOTS = new Map([
  ["weapon", ":slot_weapon"],
  ["offhand", ":slot_offhand"],
  ["helm", ":slot_helm"],
  ["bodyarmour", ":slot_bodyarmour"],
  ["gloves", ":slot_gloves"],
  ["boots", ":slot_boots"],
  ["amulet", ":slot_amulet"],
  ["ring", ":slot_ring"],
  ["belt", ":slot_belt"],
  ["flask", ":slot_flask"],
  ["charm", ":slot_charm"],
  ["trinket", ":slot_charm"],
]);

/** Returns the name of a slot such as `Ring2`, or its id when the app has no name for it. */
function slotLabel(id: string): string {
  const kind = id.replace(/\d+$/, "");
  const key = SLOTS.get(kind.toLowerCase());
  const number = Number(id.slice(kind.length));
  const name = key ? t(key) : kind;
  return number > 1 ? `${name} ${number}` : name;
}

const gear = computed(() =>
  forLevel(build.value?.slots ?? []).map(({ id, note, unique }) => {
    // Mobalytics and Maxroll put the item's name in the first line of the note
    const [firstLine, ...otherLines] = note.split("\n");
    const info = ITEM_BY_REF("UNIQUE", unique ?? firstLine)?.[0];
    const isNamed = unique !== null && unique !== firstLine;
    return {
      label: slotLabel(id),
      unique: info,
      title: unique ?? firstLine,
      note: (isNamed ? note : otherLines.join("\n")).trim(),
    };
  }),
);

const skills = computed(() => {
  const guide = data.value;
  if (!guide) return [];
  const infoOf = (id: string) => {
    const refName = gemRefName(guide, id);
    const info = ITEM_BY_REF("GEM", refName)?.[0];
    return { name: info?.name ?? refName, icon: info?.icon ?? "" };
  };
  return forLevel(build.value?.skills ?? []).map((skill) => {
    const supports = forLevel(skill.supports).map(({ id, note }) => ({
      name: infoOf(id).name,
      note,
    }));
    return {
      ...infoOf(skill.id),
      supports: supports.map(({ name }) => name),
      notes: [
        skill.note,
        ...supports.map(({ name, note }) => note && `${name}: ${note}`),
      ].filter(Boolean),
    };
  });
});

const weaponSet = shallowRef(1);
const hasWeaponSets = computed(() =>
  build.value?.passives.some((entry) => entry.weaponSet),
);
const passives = computed(() =>
  forLevel(build.value?.passives ?? []).filter(
    (entry) => !entry.weaponSet || entry.weaponSet === weaponSet.value,
  ),
);
/** The passives of the shown weapon set that the game has, each with the guide's note. */
const passiveNotes = computed(() => {
  const notes = new Map<Passive, string>();
  for (const { id, note } of passives.value) {
    const passive = data.value?.passives.get(id);
    if (passive) notes.set(passive, notes.get(passive) || note);
  }
  return notes;
});
const knownPassives = computed(() => [...passiveNotes.value.keys()]);
const unknownPassives = computed(
  () => passives.value.filter(({ id }) => !data.value?.passives.has(id)).length,
);
const mainPassives = computed(() =>
  knownPassives.value.filter(({ ascendancy }) => !ascendancy),
);
const passiveLists = computed(() =>
  [
    {
      title: t(":ascendancy"),
      passives: knownPassives.value.filter(({ ascendancy }) => ascendancy),
    },
    {
      title: t(":keystones"),
      passives: mainPassives.value.filter(
        ({ kind }) => kind === PassiveKind.Keystone,
      ),
    },
    {
      title: t(":notables"),
      passives: mainPassives.value.filter(
        ({ kind }) => kind === PassiveKind.Notable,
      ),
    },
  ].filter((list) => list.passives.length),
);

const hasEntries = computed(
  () =>
    ({ gear: gear, gems: skills, tree: passives })[props.config.tab].value
      .length > 0,
);

function checkPrice(e: MouseEvent, info: BaseType) {
  const item = createVirtualItem({ rarity: ItemRarity.Unique, info });
  Host.selfDispatch({
    name: "MAIN->CLIENT::item-text",
    payload: {
      clipboard: item.rawText,
      item,
      position: {
        x: window.screenX + e.clientX,
        y: window.screenY + e.clientY,
      },
      focusOverlay: true,
      target: "price-check",
    },
  });
}
</script>

<style lang="postcss" module>
.row {
  @apply flex gap-2 py-1 border-b border-gray-700;
}
</style>
