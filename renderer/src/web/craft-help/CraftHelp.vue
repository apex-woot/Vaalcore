<template>
  <div
    v-if="offersCraftHelp(item)"
    class="mt-6 self-start layout-column min-h-0 bg-gray-800 text-gray-400 border-4 border-gray-900"
    :style="{
      maxHeight: '80vh',
      width: `${craftHelpWidth(item, config.craftHelp)}rem`,
    }"
    :class="clickPosition === 'stash' ? 'rounded-r-lg' : 'rounded-l-lg'"
  >
    <button
      class="shrink-0 px-2 py-1 flex items-center gap-2 text-left hover:text-gray-200"
      :aria-expanded="config.craftHelp === true"
      @click="config.craftHelp = !config.craftHelp"
    >
      <i class="fas fa-hammer" />
      <span class="flex-1">{{ t(":name") }}</span>
      <i
        class="fas text-xs"
        :class="config.craftHelp ? 'fa-chevron-up' : 'fa-chevron-down'"
      />
    </button>
    <div v-if="config.craftHelp" class="p-2 pt-0 overflow-y-auto min-h-0">
      <p v-if="blocked">{{ t(blocked) }}</p>
      <template v-else>
        <h3 class="text-gray-200">{{ t(":next") }}</h3>
        <ol>
          <li
            v-for="(step, index) in steps"
            :key="step.id"
            class="py-1 border-b border-gray-700"
            :class="{ 'text-gray-200': index === 0 }"
          >
            {{ t(`craft_help.step_${step.id}`) }}
            <div
              v-for="orb in step.orbs"
              :key="orb.name"
              class="flex items-center gap-1 text-sm"
            >
              <span class="w-6 h-6 shrink-0"
                ><ui-item-img :icon="orb.icon" overflow-hidden
              /></span>
              <span class="flex-1">
                {{ orb.name }}
                <span v-if="orb.minModLevel > 1" class="text-gray-500">{{
                  t(":min_level", [orb.minModLevel])
                }}</span>
              </span>
              <span v-if="orb.price" class="whitespace-nowrap">{{
                orb.price
              }}</span>
            </div>
          </li>
        </ol>
        <p v-if="failed" class="mt-2 text-red-400">{{ t(":load_failed") }}</p>
        <template v-for="list in modLists" :key="list.title">
          <h3 class="mt-2 text-gray-200">
            {{ t(list.title) }}
            <span v-if="list.open" class="text-gray-500">{{
              t(":open", [list.open])
            }}</span>
          </h3>
          <ul class="text-sm">
            <li
              v-for="mod in list.mods"
              :key="mod.text"
              class="flex gap-2 border-b border-gray-700"
            >
              <span class="flex-1 whitespace-pre-line">{{ mod.text }}</span>
              <span
                class="whitespace-nowrap"
                :class="mod.tier === 1 ? 'text-green-500' : 'text-gray-500'"
                >{{ t(":tier", [mod.tier, mod.tiers]) }}</span
              >
            </li>
          </ul>
        </template>
        <p v-if="modLists.length" class="mt-2 text-xs text-gray-500">
          {{ t(":no_odds") }}
        </p>
      </template>
    </div>
  </div>
</template>

<script setup lang="ts">
import { computed, shallowRef, watch } from "vue";
import type { ParsedItem } from "@/parser";
import { itemIsModifiable } from "@/parser/ParsedItem";
import { ITEM_BY_REF } from "@/assets/data";
import { displayRounding, usePoeninja } from "@/web/background/Prices";
import { useI18nNs } from "@/web/i18n";
import UiItemImg from "@/web/ui/UiItemImg.vue";
import type { PriceCheckWidget } from "../overlay/interfaces";
import { type CraftData, loadCraftData, possibleMods } from "./mod-pool";
import {
  craftHelpWidth,
  knowsSlots,
  nextSteps,
  offersCraftHelp,
  openSlots,
} from "./next-steps";

const props = defineProps<{
  item: ParsedItem;
  config: PriceCheckWidget;
  clickPosition: string;
}>();

const { t } = useI18nNs("craft_help");
const { cachedCurrencyByQuery, xchgRate } = usePoeninja();

const data = shallowRef<CraftData | null>(null);
const failed = shallowRef(false);

watch(
  () => props.config.craftHelp && offersCraftHelp(props.item),
  async (isOpen) => {
    if (!isOpen || data.value) return;
    try {
      data.value = await loadCraftData();
      failed.value = false;
    } catch (error) {
      failed.value = true;
      console.error("[craft help] Could not load the modifiers:", error);
    }
  },
  { immediate: true },
);

const blocked = computed(() => {
  if (!itemIsModifiable(props.item)) return ":cannot_change";
  if (props.item.isUnidentified) return ":identify_first";
  if (!knowsSlots(props.item)) return ":slots_unknown";
  return null;
});

function priceOf(name: string): string | undefined {
  // The price data is not reactive, and the exchange rate changes with it
  if (!xchgRate.value) return undefined;
  const price = cachedCurrencyByQuery({ ns: "ITEM", name }, 1);
  return price && `${displayRounding(price.min)} ${price.currency}`;
}

const steps = computed(() =>
  nextSteps(props.item).map(({ id, orbs }) => ({
    id,
    orbs: orbs.map(({ refName, minModLevel }) => {
      const info = ITEM_BY_REF("ITEM", refName)?.[0];
      return {
        name: info?.name ?? refName,
        icon: info?.icon ?? "",
        minModLevel,
        price: priceOf(refName),
      };
    }),
  })),
);

const modLists = computed(() => {
  const mods = data.value && possibleMods(data.value, props.item);
  if (!mods) return [];
  const open = openSlots(props.item);
  const lists = [
    { title: ":prefix", open: open.prefix, mods: mods.prefix },
    { title: ":suffix", open: open.suffix, mods: mods.suffix },
  ];
  // The next orb of a full item makes room for either kind
  const isFull = open.prefix + open.suffix === 0;
  return lists.filter((list) => isFull || list.open > 0);
});
</script>
