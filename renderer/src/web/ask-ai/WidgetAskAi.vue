<template>
  <Widget
    v-if="read"
    :config="{ ...config, anchor }"
    :removable="false"
    :hideable="false"
    :inline-edit="false"
  >
    <ask-ai
      v-if="read.isOk()"
      ref="chat"
      class="rounded-b"
      :item="read.value"
      :is-open="config.wmWants === 'show'"
      :questions="[t(':what_to_do'), t(':how_to_craft'), t(':what_worth')]"
      @close="close"
    />
    <div
      v-else
      class="bg-gray-800 text-gray-200 rounded-b"
      :style="{ width: `${ASK_AI_REM}rem` }"
    >
      <app-title-bar :title="t(':name')" @close="close" />
      <ui-error-box class="m-2">
        <template #name>{{ t(read.error.name) }}</template>
        <p>{{ t(read.error.message, read.error.format ?? []) }}</p>
      </ui-error-box>
    </div>
  </Widget>
</template>

<script lang="ts">
import type { WidgetSpec } from "../overlay/interfaces";
import { ASK_AI_REM, askAiDefault, type AskAiWidget, canAskAi } from "./widget";

export default {
  widget: {
    type: "ask-ai",
    instances: "single",
    initInstance: askAiDefault,
  } satisfies WidgetSpec,
};
</script>

<script setup lang="ts">
import { computed, nextTick, shallowRef, watch } from "vue";
import { tradeListsLoading } from "@/assets/data";
import { parseClipboard } from "@/parser";
import { Host, MainProcess } from "@/web/background/IPC";
import { useI18nNs } from "@/web/i18n";
import { injectWidgetManager } from "@/web/overlay/injections";
import { toParseError } from "@/web/price-check/parse-error";
import AppTitleBar from "@/web/ui/AppTitlebar.vue";
import UiErrorBox from "@/web/ui/UiErrorBox.vue";
import { anchorBesideItem } from "../overlay/anchor-beside-item";
import Widget from "../overlay/Widget.vue";
import AskAi from "./AskAi.vue";

const props = defineProps<{ config: AskAiWidget }>();

const wm = injectWidgetManager();
const { t } = useI18nNs("ask_ai");

props.config.wmWants = "hide";

const read = shallowRef<ReturnType<typeof readItem> | null>(null);
function readItem(clipboard: string) {
  return parseClipboard(clipboard).mapErr((err) =>
    toParseError(err, clipboard),
  );
}
const pressX = shallowRef(0);
const chat = shallowRef<InstanceType<typeof AskAi> | null>(null);

if (canAskAi()) {
  MainProcess.onEvent("MAIN->CLIENT::item-text", (e) => {
    if (e.target !== "ask-ai") return;
    read.value = readItem(e.clipboard);
    pressX.value = e.position.x;
    wm.show(props.config.wmId);
    focusChat();
    const first = read.value;
    void tradeListsLoading()?.then(() => {
      if (read.value === first) read.value = readItem(e.clipboard);
    }); // The download ends without the lists too
  });
  // The page gets the keys only after the copy of the item
  watch(wm.active, (isActive) => {
    if (isActive && props.config.wmWants === "show") focusChat();
  });
}

function focusChat() {
  void nextTick(() => chat.value?.focus()); // Nothing waits for the focus
}

const anchor = computed(() => anchorBesideItem(wm, pressX.value, "t"));

function close() {
  Host.sendEvent({ name: "OVERLAY->MAIN::focus-game", payload: undefined });
}
</script>
