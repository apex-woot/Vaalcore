<template>
  <div class="layout-column h-full p-2 gap-2">
    <div>{{ t(":config_file_hint") }}</div>
    <textarea
      v-model="text"
      class="grow rounded bg-gray-900 p-2 resize-none font-mono text-sm whitespace-pre"
      spellcheck="false"
      @input="read"
    ></textarea>
    <div v-if="problem" class="text-red-400 break-words">
      {{ t(":config_file_wrong", [problem]) }}
    </div>
  </div>
</template>

<script lang="ts">
import { defineComponent, onUnmounted, shallowRef } from "vue";
import { useI18nNs } from "@/web/i18n";
import { parseConfigText } from "./config-file";
import { settingsDraft } from "./draft";
import { configProp } from "./utils";

export default defineComponent({
  name: "settings.config_file",
  props: configProp(),
  setup(props) {
    const { t } = useI18nNs("settings");
    const text = shallowRef(JSON.stringify(props.config, null, 2));
    const { problem } = settingsDraft;

    onUnmounted(() => {
      problem.value = null;
    });

    return {
      t,
      text,
      problem,
      read() {
        try {
          settingsDraft.replace(parseConfigText(text.value, props.config));
          problem.value = null;
        } catch (error) {
          problem.value = error instanceof Error ? error.message : "";
        }
      },
    };
  },
});
</script>
