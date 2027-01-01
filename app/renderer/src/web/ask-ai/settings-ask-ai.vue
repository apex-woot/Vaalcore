<template>
  <div class="flex flex-col gap-4 p-2 max-w-md">
    <div>
      <div class="flex-1 mb-1">{{ t(":provider") }}</div>
      <div class="flex gap-x-4">
        <ui-radio
          v-for="({ name }, id) in PROVIDERS"
          :key="id"
          v-model="provider"
          :value="id"
          >{{ name }}</ui-radio
        >
      </div>
    </div>
    <p
      v-for="({ name, command }, id) in PROVIDERS"
      :key="id"
      class="text-gray-500"
    >
      {{ t(`ask_ai.setup_${id}`, [name, command]) }}
    </p>
    <p class="text-gray-500">{{ t(":what_is_sent") }}</p>
  </div>
</template>

<script lang="ts">
export default {
  name: "ask_ai.name",
};
</script>

<script setup lang="ts">
import { useI18nNs } from "@/web/i18n";
import UiRadio from "@/web/ui/UiRadio.vue";
import { configModelValue, configProp, requireWidget } from "../settings/utils";
import { PROVIDERS } from "./assistant";
import type { AskAiWidget } from "./widget";

const props = defineProps(configProp());

const provider = configModelValue(
  () => requireWidget<AskAiWidget>("ask-ai", props.config),
  "provider",
);
const { t } = useI18nNs("ask_ai");
</script>
