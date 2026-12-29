<template>
  <div
    class="flex flex-col min-h-0 bg-gray-800 border-4 border-t-0 border-gray-900"
    :style="{ width: `${ASK_AI_REM}rem`, maxHeight: '80vh' }"
  >
    <app-title-bar
      class="shrink-0"
      :title="t(':name')"
      @close="emit('close')"
    />
    <div class="flex items-start gap-2 px-2 pt-2">
      <div class="flex-1 min-w-0 truncate text-gray-200">
        {{ item.info.name }}
      </div>
      <ui-tabs
        class="shrink-0"
        v-model="provider"
        :tabs="tabs"
        :disabled="chat.isWaiting.value"
      />
      <button
        class="btn"
        :title="t(':clear')"
        :disabled="!chat.messages.value.length"
        @click="chat.clear"
      >
        <i class="fas fa-eraser" />
      </button>
    </div>
    <div
      ref="list"
      class="px-2 overflow-y-auto min-h-0 font-sans text-gray-300"
      aria-live="polite"
    >
      <template v-for="(message, i) in shown" :key="i">
        <p v-if="message.role === 'player'" :class="$style.question">
          {{ message.text }}
        </p>
        <div v-else class="my-2 flex flex-col gap-1.5">
          <component
            :is="block.isList ? 'ul' : 'div'"
            v-for="(block, b) in message.blocks"
            :key="b"
            :class="{ 'list-disc pl-5': block.isList }"
          >
            <component
              :is="block.isList ? 'li' : 'p'"
              v-for="(line, l) in block.lines"
              :key="l"
            >
              <component
                :is="part.isBold ? 'strong' : 'span'"
                v-for="(part, p) in line"
                :key="p"
                :class="{ 'text-gray-100': part.isBold }"
                >{{ part.text }}</component
              >
            </component>
          </component>
        </div>
      </template>
      <p v-if="chat.isWaiting.value" class="my-2 text-gray-500">
        <i class="fas fa-circle-notch fa-spin" />
        {{ t(":waiting", [PROVIDERS[asked].name]) }}
      </p>
      <ui-error-box v-if="problem" class="my-2">
        <template #name>{{
          t(`ask_ai.error_${problem}`, [PROVIDERS[failing].name])
        }}</template>
        <p>
          {{ t(`ask_ai.error_${problem}_help`, [PROVIDERS[failing].command]) }}
        </p>
        <template #actions>
          <button class="btn" @click="tryAgain">{{ t(":try_again") }}</button>
        </template>
      </ui-error-box>
    </div>
    <div v-if="canAsk" class="flex flex-wrap gap-1 px-2 pt-1">
      <button
        v-for="question in questions"
        :key="question"
        class="btn text-left"
        @click="chat.ask(question)"
      >
        {{ question }}
      </button>
    </div>
    <form class="flex gap-1 p-2" @submit.prevent="askTyped">
      <input
        ref="field"
        v-model="typed"
        type="text"
        class="flex-1 min-w-0 rounded bg-gray-900 font-sans text-gray-200 placeholder-gray-500 px-2 py-1"
        :placeholder="t(':placeholder')"
        :aria-label="t(':placeholder')"
      />
      <button class="btn" :title="t(':send')" :disabled="!canAsk">
        <i class="fas fa-paper-plane" />
      </button>
    </form>
  </div>
</template>

<script setup lang="ts">
import { computed, nextTick, onUnmounted, shallowRef, watch } from "vue";
import { useI18n } from "vue-i18n";
import type { ParsedItem } from "@/parser";
import { AppConfig } from "@/web/Config";
import { useLeagues } from "@/web/background/Leagues";
import { usePoeninja } from "@/web/background/Prices";
import { loadCraftData } from "@/web/craft-help/mod-pool";
import { offersCraftHelp } from "@/web/craft-help/next-steps";
import { useI18nNs } from "@/web/i18n";
import AppTitleBar from "@/web/ui/AppTitlebar.vue";
import UiErrorBox from "@/web/ui/UiErrorBox.vue";
import UiTabs from "@/web/ui/UiTabs.vue";
import { parseAnswer } from "./answer-text";
import { ask, installedProviders, type Provider, PROVIDERS } from "./assistant";
import { createChat, type Message } from "./chat";
import { type DataPart, itemData, promptText, systemText } from "./prompt";
import { ASK_AI_REM, type AskAiWidget } from "./widget";

const emit = defineEmits<{
  (e: "close"): void;
}>();

const props = defineProps<{
  item: ParsedItem;
  /** The questions that a click asks. */
  questions: string[];
  /** Returns more data for the AI at the time of a question. */
  moreData?: () => DataPart[];
  /** False when the user closed the window or the chat, which both stay in the page. */
  isOpen: boolean;
}>();

const { t } = useI18nNs("ask_ai");
const { t: translate } = useI18n();
const leagues = useLeagues();
const { queuePricesFetch } = usePoeninja();

const provider = computed({
  get: () => AppConfig<AskAiWidget>("ask-ai")?.provider ?? "claude",
  set(value: Provider) {
    const widget = AppConfig<AskAiWidget>("ask-ai");
    if (widget) widget.provider = value;
  },
});
const tabs = Object.entries(PROVIDERS).map(([value, { name }]) => ({
  value,
  label: name,
}));

const installed = shallowRef<Provider[] | null>(null);
async function findPrograms() {
  installed.value = await installedProviders();
}
void findPrograms().then(() => {
  const [first] = installed.value ?? [];
  if (first && !installed.value?.includes(provider.value)) {
    provider.value = first;
  }
}); // Until then a question itself finds out whether the program is there

const chat = createChat(send);
onUnmounted(chat.clear);
watch(
  () => props.isOpen,
  (isOpen) => {
    if (!isOpen) chat.stop();
  },
);

/** Who got the open question, which stays when the user then chooses the other AI. */
const asked = shallowRef(provider.value);

async function send(messages: Message[], signal: AbortSignal) {
  // What the user sees now, since the window can change before the modifiers are loaded
  const { item } = props;
  const to = (asked.value = provider.value);
  const league = leagues.selectedId.value;
  const more = props.moreData?.() ?? [];
  const craft = offersCraftHelp(item)
    ? await loadCraftData().catch((error: unknown) => {
        console.error("[ask AI] Could not load the modifiers:", error);
        return null;
      })
    : null;
  const data = [...itemData(item, league, craft, translate), ...more];
  const question = {
    provider: to,
    system: systemText(AppConfig().language),
    prompt: promptText(data, messages),
  };
  return await ask(question, signal);
}

watch(
  // A copy of the same item goes on with its conversation
  () => `${props.item.info.refName}\n${props.item.rawText}`,
  () => {
    chat.clear();
    typed.value = "";
    queuePricesFetch();
  },
);
queuePricesFetch();

const shown = computed(() =>
  chat.messages.value.map(({ role, text }) => ({
    role,
    text,
    blocks: role === "assistant" ? parseAnswer(text) : [],
  })),
);
const isMissing = computed(
  () => installed.value?.includes(provider.value) === false,
);
const problem = computed(() =>
  chat.isWaiting.value
    ? null
    : isMissing.value
      ? "missing"
      : chat.failure.value,
);
const failing = computed(() =>
  isMissing.value ? provider.value : asked.value,
);
const canAsk = computed(() => !chat.isWaiting.value && !isMissing.value);

const typed = shallowRef("");
function askTyped() {
  if (!canAsk.value) return;
  void chat.ask(typed.value); // ask() keeps its own failure
  typed.value = "";
}

function tryAgain() {
  // It asks at once, since the user can choose the other AI while the programs load. The host finds a missing one too
  if (chat.failure.value) void chat.retry(); // retry() keeps its own failure
  void findPrograms(); // Nothing waits for the list
}

const list = shallowRef<HTMLElement | null>(null);
watch(
  [() => chat.messages.value.length, chat.isWaiting, problem],
  () => {
    // The start of an answer is what the user reads first
    const last = list.value?.lastElementChild;
    last?.scrollIntoView({ block: "nearest" });
  },
  { flush: "post" },
);

const field = shallowRef<HTMLInputElement | null>(null);
defineExpose({
  focus: () => nextTick(() => field.value?.focus()),
});
</script>

<style lang="postcss" module>
.question {
  @apply my-2 ml-8 px-2 py-1 rounded bg-gray-700 text-gray-200;
}
</style>
