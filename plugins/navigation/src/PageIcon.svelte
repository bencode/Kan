<script lang="ts">
  // The site's favicon, or its first letter on a colour of its own.
  let { url, host }: { url: string; host: string } = $props();

  const colors = ["#e8710a", "#1a73e8", "#188038", "#d93025", "#9334e6", "#007b83", "#b06000", "#c5221f"];
  const color = $derived.by(() => {
    let hash = 0;
    for (const c of host) hash = (hash * 31 + c.charCodeAt(0)) | 0;
    return colors[Math.abs(hash) % colors.length];
  });
  const letter = $derived((host.replace(/^www\./, "")[0] ?? "?").toUpperCase());
  const favicon = $derived(/^https?:/.test(url) ? new URL("/favicon.ico", url).href : null);
  let loaded = $state(false);
</script>

<span class="icon" style:background={loaded ? "none" : color}>
  {#if favicon}
    <img src={favicon} alt="" class:hidden={!loaded} onload={() => (loaded = true)} onerror={() => (loaded = false)} />
  {/if}
  {#if !loaded}{letter}{/if}
</span>

<style>
  .icon {
    flex: none; width: 16px; height: 16px; border-radius: 4px; display: inline-grid; place-items: center;
    font-size: 10px; font-weight: 600; color: #fff; overflow: hidden; position: relative;
  }
  img { width: 16px; height: 16px; }
  .hidden { position: absolute; opacity: 0; }
</style>
