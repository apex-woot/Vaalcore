<template>
  <div
    style="top: 0; left: 0; height: 100%; width: 100%; position: absolute"
    class="flex grow h-full pointer-events-none"
    :class="{
      'flex-row': clickPosition === 'stash',
      'flex-row-reverse': clickPosition === 'inventory',
    }"
  >
    <check-position-circle
      v-if="showCheckPos"
      :position="checkPosition"
      style="z-index: -1"
    />
    <div
      v-if="!isBrowserShown"
      class="layout-column shrink-0"
      :style="{ width: `${area.gap}px` }"
    ></div>
    <div
      id="price-window"
      ref="priceWindow"
      class="layout-column shrink-0 self-start max-h-full text-gray-200 pointer-events-auto"
      style="width: 28.75rem; max-width: 100%; height: auto"
      :style="{ translate }"
    >
      <AppTitleBar
        :class="{ 'cursor-move': !isBrowserShown }"
        @mousedown="startMove"
        @close="closePriceCheck"
        @click="openLeagueSelection"
        :title="title"
      >
        <ui-popover
          v-if="stableOrbCost && xchgRateCurrency?.id"
          trigger="click"
          boundary="#price-window"
        >
          <template #target>
            <button>
              <i class="fas fa-exchange-alt" /> {{ stableOrbCost }}
            </button>
          </template>
          <template #content>
            <item-quick-price
              class="text-base"
              :price="{
                min: stableOrbCost,
                max: stableOrbCost,
                currency: xchgRateCurrency.id,
              }"
              item-img="/images/divine.png"
            />
            <div v-for="i in 9" :key="i">
              <div class="pl-1">
                {{ i / 10 }} div ⇒ {{ Math.round((stableOrbCost * i) / 10) }}
                {{ xchgRateCurrency.abbrev }}
              </div>
            </div>
          </template>
        </ui-popover>
        <i v-else-if="xchgRateLoading()" class="fas fa-dna fa-spin px-2" />
        <div v-else class="w-8" />
        <button
          v-if="canAskAi && item?.isOk() && !isBrowserShown"
          :aria-expanded="isChatOpen"
          @click="toggleChat"
        >
          <i class="fas fa-comment-dots" /> {{ t("ask_ai.name") }}
        </button>
      </AppTitleBar>
      <div class="layout-column min-h-0 bg-gray-800 rounded-b">
        <background-info />
        <template v-if="item?.isErr()">
          <ui-error-box class="m-4">
            <template #name>{{ t(item.error.name) }}</template>
            <template #actions
              ><reload-trade-data
                :item-text="item.error.rawText"
                :pos="checkPosition"
            /></template>
            <p>
              {{
                item.error.format
                  ? t(item.error.message, item.error.format)
                  : t(item.error.message)
              }}
            </p>
          </ui-error-box>
          <pre class="bg-gray-900 rounded m-4 overflow-x-hidden p-2">{{
            item.error.rawText
          }}</pre>
        </template>
        <template v-else-if="item?.isOk()">
          <unidentified-resolver
            :item="item.value"
            @identify="handleIdentification($event)"
          />
          <checked-item
            v-if="isLeagueSelected"
            ref="checkedItem"
            :item="item.value"
            :advanced-check="advancedCheck"
          />
        </template>
        <div v-else class="py-2 px-4">
          <i class="fas fa-info-circle text-gray-600"></i>
          {{ t("Loading...") }}
        </div>
        <div v-if="isBrowserShown" class="bg-gray-900 px-6 py-2 truncate">
          <i18n-t keypath="app.toggle_browser_hint" tag="div">
            <span class="bg-gray-400 text-gray-900 rounded px-1">{{
              overlayKey
            }}</span>
          </i18n-t>
        </div>
      </div>
    </div>
    <built-in-browser
      v-if="isBrowserShown"
      ref="browser"
      class="pointer-events-auto flex-1"
    />
    <!-- The browser only hides it, since the chat keeps its messages -->
    <div v-show="!isBrowserShown" class="layout-column flex-1 min-w-0">
      <div
        class="flex"
        :class="{
          'flex-row': clickPosition === 'stash',
          'flex-row-reverse': clickPosition === 'inventory',
        }"
      >
        <ask-ai
          v-if="canAskAi && item?.isOk()"
          v-show="isChatOpen"
          ref="chat"
          class="mt-6 self-start pointer-events-auto"
          :class="clickPosition === 'stash' ? 'rounded-r-lg' : 'rounded-l-lg'"
          :style="{ translate }"
          :item="item.value"
          :questions="[
            t('ask_ai.is_price_right'),
            t('ask_ai.list_for'),
            t('ask_ai.how_to_craft'),
          ]"
          :more-data="shownPrices"
          :is-open="isChatOpen && config.wmWants === 'show'"
          @close="isChatOpen = false"
        />
        <craft-help
          v-if="item?.isOk()"
          class="pointer-events-auto"
          :style="{ translate }"
          :item="item.value"
          :config="config"
          :click-position="clickPosition"
        />
        <related-items
          v-if="item?.isOk()"
          class="pointer-events-auto"
          :style="{ translate }"
          :item="item.value"
          :click-position="clickPosition"
        />
        <rate-limiter-state class="pointer-events-auto" />
      </div>
    </div>
  </div>
</template>

<script lang="ts">
import {
  defineComponent,
  PropType,
  shallowRef,
  watch,
  computed,
  nextTick,
  provide,
  ref,
} from "vue";
import { injectWidgetManager } from "@/web/overlay/injections";
import { Result, ok } from "neverthrow";
import { useI18n } from "vue-i18n";
import UiErrorBox from "@/web/ui/UiErrorBox.vue";
import UiPopover from "@/web/ui/Popover.vue";
import { hotkeyText, itemHotkeys } from "@/web/settings/hotkey-names";
import CheckedItem from "./CheckedItem.vue";
import BackgroundInfo from "./BackgroundInfo.vue";
import BuiltInBrowser from "./built-in-browser/BuiltInBrowser.vue";
import { MainProcess, Host } from "@/web/background/IPC";
import { usePoeninja } from "../background/Prices";
import { useLeagues } from "@/web/background/Leagues";
import { AppConfig } from "@/web/Config";
import { parseClipboard, ParsedItem } from "@/parser";
import AskAi from "@/web/ask-ai/AskAi.vue";
import type { DataPart } from "@/web/ask-ai/prompt";
import { ASK_AI_REM, canAskAi } from "@/web/ask-ai/widget";
import CraftHelp from "@/web/craft-help/CraftHelp.vue";
import { craftHelpWidth } from "@/web/craft-help/next-steps";
import RelatedItems from "./related-items/RelatedItems.vue";
import RateLimiterState from "./trade/RateLimiterState.vue";
import UnidentifiedResolver from "./unidentified-resolver/UnidentifiedResolver.vue";
import CheckPositionCircle from "./CheckPositionCircle.vue";
import AppTitleBar from "@/web/ui/AppTitlebar.vue";
import ItemQuickPrice from "@/web/ui/ItemQuickPrice.vue";
import { PriceCheckWidget, WidgetSpec } from "../overlay/interfaces";
import { loadUltraLateItems, tradeListsLoading } from "@/assets/data";
import { useWindowArea } from "./window-area";
import {
  dragTitleBar,
  layoutBox,
  translateBy,
  withinReach,
} from "@/web/ui/drag-title-bar";
import ReloadTradeData from "./fallback/ReloadTradeData.vue";
import { type ParseError, toParseError } from "./parse-error";

export default defineComponent({
  widget: {
    type: "price-check",
    instances: "single",
    initInstance: (): PriceCheckWidget => {
      const hotkeys = itemHotkeys();
      return {
        wmId: 0,
        wmType: "price-check",
        wmTitle: "",
        wmWants: "hide",
        wmZorder: "exclusive",
        wmFlags: ["hide-on-blur", "menu::skip"],
        showRateLimitState: false,
        apiLatencySeconds: 2,
        collapseListings: "api",
        smartInitialSearch: true,
        lockedInitialSearch: true,
        activateStockFilter: false,
        builtinBrowser: false,
        hotkey: hotkeys.key,
        hotkeyHold: "Ctrl",
        hotkeyLocked: hotkeys.locked,
        showSeller: false,
        searchStatRange: 10,
        showCursor: true,
        rememberCurrency: false,
        defaultAllSelected: false,
        itemHoverTooltip: "keybind",
        alwaysShowTier: false,
        coreCurrency: "exalted",
        currencyVolume: "both",
        rememberListingType: false,
        initialDelay: 48,
        suggestedPrice: true,
        expeditionPrices: false,
        savedAugments: {},
      };
    },
  } satisfies WidgetSpec,
  components: {
    AppTitleBar,
    AskAi,
    CheckedItem,
    UnidentifiedResolver,
    BackgroundInfo,
    BuiltInBrowser,
    CraftHelp,
    RelatedItems,
    RateLimiterState,
    CheckPositionCircle,
    ItemQuickPrice,
    UiErrorBox,
    UiPopover,
    ReloadTradeData,
  },
  props: {
    config: {
      type: Object as PropType<PriceCheckWidget>,
      required: true,
    },
  },
  setup(props) {
    const leagueId = computed(() => AppConfig().leagueId);

    watch(
      () => leagueId.value,
      () => {
        // still need this for when leagueId changes
        loadUltraLateItems();
      },
      { immediate: true },
    );

    const wm = injectWidgetManager();
    const {
      xchgRate,
      xchgRateCurrency,
      initialLoading: xchgRateLoading,
      queuePricesFetch,
    } = usePoeninja();

    void nextTick(() => {
      props.config.wmWants = "hide";
      props.config.wmFlags = ["hide-on-blur", "menu::skip"];
    }); // Nothing waits for the flags to change

    const item = ref<null | Result<ParsedItem, ParseError>>(null);
    const isChatOpen = shallowRef(false);
    const chat = shallowRef<InstanceType<typeof AskAi> | null>(null);
    const checkedItem = shallowRef<InstanceType<typeof CheckedItem> | null>(
      null,
    );
    const advancedCheck = shallowRef(false);
    const checkPosition = shallowRef({ x: 1, y: 1 });
    const { area, offset, placeFor, trackArea } = useWindowArea(
      () => props.config,
      wm,
      checkPosition,
      advancedCheck,
      () =>
        item.value?.isOk()
          ? craftHelpWidth(item.value.value, props.config.craftHelp) +
            (isChatOpen.value ? ASK_AI_REM : 0)
          : 0,
    );

    let lastCopy: unknown;
    MainProcess.onEvent("MAIN->CLIENT::item-text", (e) => {
      if (e.target !== "price-check") return;

      lastCopy = e;
      const readItem = () => {
        item.value = handleItemPaste({
          clipboard: e.clipboard,
          item: e.item as ParsedItem,
        });
      };
      // A search without an item or a stat that only the trade lists have would differ
      const loading = e.item ? undefined : tradeListsLoading();
      if (loading) {
        item.value = null;
        void loading.then(() => {
          if (lastCopy !== e || props.config.wmWants !== "show") return;
          readItem();
          if (Host.isElectron && !e.focusOverlay && !wm.active.value) {
            trackArea(e.position); // The side panels of the item make the area wider
          }
          if (item.value?.isOk()) queuePricesFetch();
        }); // The download ends without the lists too
      } else {
        readItem();
      }
      placeFor(e.position);
      if (Host.isElectron && !e.focusOverlay) {
        trackArea(e.position);
      }
      closeBrowser();
      wm.show(props.config.wmId);
      checkPosition.value = e.position;
      advancedCheck.value = e.focusOverlay;

      if (item.value?.isOk()) {
        queuePricesFetch();
      }
    });

    function handleItemPaste(e: { clipboard: string; item: ParsedItem }) {
      return (e.item ? ok(e.item) : parseClipboard(e.clipboard)).mapErr((err) =>
        toParseError(err, e.clipboard),
      );
    }

    function handleIdentification(identified: ParsedItem) {
      item.value = ok(identified);
    }

    MainProcess.onEvent("MAIN->OVERLAY::hide-exclusive-widget", () => {
      wm.hide(props.config.wmId);
    });

    watch(
      () => props.config.wmWants,
      (state) => {
        if (state === "hide") {
          closeBrowser();
        }
      },
    );

    const leagues = useLeagues();
    const title = computed(() => leagues.selectedId.value || "Vaalcore");
    const stableOrbCost = computed(() =>
      xchgRate.value ? Math.round(xchgRate.value) : null,
    );
    const isBrowserShown = computed(() =>
      props.config.wmFlags.includes("has-browser"),
    );
    const overlayKey = computed(() => hotkeyText(AppConfig().overlayKey, t));
    const showCheckPos = computed(
      () => wm.active.value && props.config.showCursor,
    );
    const isLeagueSelected = computed(() => Boolean(leagues.selectedId.value));
    const clickPosition = computed(() =>
      isBrowserShown.value ? "inventory" : area.value.side,
    );

    watch(isBrowserShown, (isShown) => {
      if (isShown) {
        wm.setFlag(props.config.wmId, "hide-on-blur", false);
        wm.setFlag(props.config.wmId, "invisible-on-blur", true);
      } else {
        wm.setFlag(props.config.wmId, "invisible-on-blur", false);
        wm.setFlag(props.config.wmId, "hide-on-blur", true);
      }
    });

    function closePriceCheck() {
      if (AppConfig().overlayAlwaysClose) {
        Host.sendEvent({
          name: "OVERLAY->MAIN::focus-game",
          payload: undefined,
        });
      } else if (isBrowserShown.value || !Host.isElectron) {
        wm.hide(props.config.wmId);
      } else {
        Host.sendEvent({
          name: "OVERLAY->MAIN::focus-game",
          payload: undefined,
        });
      }
    }

    function openLeagueSelection() {
      const settings = wm.widgets.value.find((w) => w.wmType === "settings");
      if (!settings) return;
      wm.setFlag(settings.wmId, `settings::widget=${props.config.wmId}`, true);
      wm.show(settings.wmId);
    }

    function toggleChat() {
      isChatOpen.value = !isChatOpen.value;
      if (isChatOpen.value) void chat.value?.focus(); // Nothing waits for the focus
    }

    function shownPrices(): DataPart[] {
      const search = checkedItem.value?.shownSearch();
      return [["Trade search in the price check window", search]];
    }

    const priceWindow = shallowRef<HTMLElement | null>(null);

    // The built-in browser fills the rest of the overlay, so the window beside it stays in its place
    function startMove(e: MouseEvent) {
      if (isBrowserShown.value) return;
      const from = offset.value;
      dragTitleBar(e, (moved) => {
        if (!priceWindow.value) return;
        const to = { x: from.x + moved.x, y: from.y + moved.y };
        const box = layoutBox(priceWindow.value);
        offset.value = withinReach(to, box, wm.size.value);
      });
    }

    const browser = shallowRef<InstanceType<typeof BuiltInBrowser>>();

    function showBrowser(url: string) {
      wm.setFlag(props.config.wmId, "has-browser", true);
      void nextTick(() => browser.value?.open(url)); // Nothing waits for the page to open
    }

    function closeBrowser() {
      wm.setFlag(props.config.wmId, "has-browser", false);
    }

    provide<(url: string) => void>("builtin-browser", showBrowser);

    const { t } = useI18n();

    return {
      t,
      area,
      priceWindow,
      startMove,
      translate: computed(() =>
        isBrowserShown.value ? undefined : translateBy(offset.value),
      ),
      clickPosition,
      isBrowserShown,
      browser,
      closePriceCheck,
      title,
      stableOrbCost,
      xchgRateCurrency,
      xchgRateLoading,
      showCheckPos,
      checkPosition,
      item,
      canAskAi: canAskAi(),
      isChatOpen,
      toggleChat,
      chat,
      checkedItem,
      shownPrices,
      advancedCheck,
      handleIdentification,
      overlayKey,
      isLeagueSelected,
      openLeagueSelection,
    };
  },
});
</script>
