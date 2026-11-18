<script lang="ts">
  // A line of recent values, scaled to their own range (from zero), or to at
  // least `floor` so a quiet CPU stays near the bottom.
  let { values, floor = 0 }: { values: number[]; floor?: number } = $props();

  const width = 120, height = 24;
  const points = $derived.by(() => {
    if (values.length < 2) return "";
    const top = Math.max(floor, ...values) || 1;
    const step = width / (values.length - 1);
    return values.map((v, i) => `${(i * step).toFixed(1)},${(height - 1 - (v / top) * (height - 2)).toFixed(1)}`).join(" ");
  });
</script>

<svg viewBox="0 0 {width} {height}" preserveAspectRatio="none" aria-hidden="true">
  {#if points}<polyline {points} />{/if}
</svg>

<style>
  svg { width: 100%; height: 24px; display: block; margin-top: 4px }
  polyline { fill: none; stroke: var(--accent); stroke-width: 1.5; vector-effect: non-scaling-stroke;
    stroke-linejoin: round }
</style>
