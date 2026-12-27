<template>
  <svg
    v-if="view"
    :viewBox="view.box"
    class="w-full max-h-80 bg-gray-800 rounded"
    role="img"
    :aria-label="label"
  >
    <path
      :d="view.allLines"
      :stroke-width="view.unit"
      class="stroke-gray-700"
    />
    <path
      :d="view.takenLines"
      :stroke-width="view.unit * 3"
      class="stroke-yellow-600"
    />
    <circle
      v-for="passive in passives"
      :key="`${passive.x},${passive.y}`"
      :cx="passive.x"
      :cy="passive.y"
      :r="view.unit * RADIUS[passive.kind]"
      :class="passive === selected ? 'fill-green-400' : 'fill-yellow-500'"
      @mouseenter="emit('select', passive)"
    />
  </svg>
</template>

<script setup lang="ts">
import { computed } from "vue";
import { type Passive, PassiveKind } from "./guide-data";

const props = defineProps<{
  /** The passives of the main tree that the build takes. */
  passives: Passive[];
  lines: Array<[Passive, Passive]>;
  selected: Passive | null;
  label: string;
}>();

const emit = defineEmits<{ select: [passive: Passive] }>();

/** The radius of each kind, in the thinnest line's widths. */
const RADIUS = {
  [PassiveKind.Small]: 4,
  [PassiveKind.Notable]: 7,
  [PassiveKind.Keystone]: 10,
};
const LINE_WIDTHS_ACROSS = 700;

const pathOf = (lines: Array<[Passive, Passive]>) =>
  lines.map(([from, to]) => `M${from.x} ${from.y}L${to.x} ${to.y}`).join("");

const view = computed(() => {
  if (!props.passives.length) return null;
  const xs = props.passives.map(({ x }) => x);
  const ys = props.passives.map(({ y }) => y);
  const [left, top] = [Math.min(...xs), Math.min(...ys)];
  const [width, height] = [Math.max(...xs) - left, Math.max(...ys) - top];
  const margin = 500;
  const taken = new Set(props.passives);
  return {
    box: `${left - margin} ${top - margin} ${width + 2 * margin} ${height + 2 * margin}`,
    unit: (Math.max(width, height) + 2 * margin) / LINE_WIDTHS_ACROSS,
    allLines: pathOf(props.lines.filter(([from]) => !from.ascendancy)),
    takenLines: pathOf(
      props.lines.filter(([from, to]) => taken.has(from) && taken.has(to)),
    ),
  };
});
</script>
