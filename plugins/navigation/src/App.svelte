<script lang="ts">
  // Three views of where you have been, beside the page: Path (how you got to
  // the page you are on), Time (where today's time went) and Recall (the
  // earlier days you were at this page, or what it is part of). All follow
  // the tab the person sees.
  import type { Tab } from "@kan/plugin";
  import { kan } from "./client";
  import PathView from "./PathView.svelte";
  import RecallView from "./RecallView.svelte";
  import TimeView from "./TimeView.svelte";

  type View = "path" | "time" | "recall";
  const views: { id: View; name: string }[] = [
    { id: "path", name: "Path" },
    { id: "time", name: "Time" },
    { id: "recall", name: "Recall" },
  ];

  let view = $state<View>(remembered());
  /** The tab the person sees. */
  let tab = $state<Tab | null>(null);
  /** Bumped when something the views show may have changed. */
  let changes = $state(0);
  let error = $state("");

  function remembered(): View {
    try {
      const saved = localStorage.getItem("view");
      return views.some(v => v.id === saved) ? (saved as View) : "path";
    } catch {
      return "path";
    }
  }

  function choose(next: View) {
    view = next;
    try {
      localStorage.setItem("view", next);
    } catch {
      // Not remembered; the view still changes.
    }
  }

  let timer = 0;
  function refreshSoon() {
    clearTimeout(timer);
    timer = setTimeout(refresh, 150);
  }

  async function refresh() {
    try {
      // The tab this panel's window shows (each window has its own panel).
      const { window } = await kan.app.info();
      tab = (await kan.tab.list({ window })).find(t => t.active) ?? null;
      error = "";
    } catch (e) {
      error = e instanceof Error ? e.message : String(e);
    }
    changes++;
  }

  $effect(() => {
    const offs = [
      kan.on("tab.activated", refreshSoon),
      // A new address, or a load that finished (its visit is written by then).
      kan.on("tab.updated", e => {
        if (e.url !== undefined || e.loading === false) refreshSoon();
      }),
    ];
    void refresh();
    return () => offs.forEach(off => off());
  });
</script>

<header>
  <div class="switch" role="tablist">
    {#each views as v (v.id)}
      <button role="tab" aria-selected={view === v.id} class:on={view === v.id} onclick={() => choose(v.id)}>
        {v.name}
      </button>
    {/each}
  </div>
</header>

<main>
  {#if error}
    <p class="empty">{error}</p>
  {:else if view === "path"}
    <PathView {tab} {changes} onRecall={() => choose("recall")} />
  {:else if view === "time"}
    <TimeView {tab} {changes} />
  {:else}
    <RecallView {tab} {changes} />
  {/if}
</main>

<style>
  header {
    position: sticky; top: 0; z-index: 1; padding: 8px 10px; background: var(--bg);
    border-bottom: 1px solid var(--line);
  }
  .switch { display: inline-flex; padding: 2px; border-radius: 7px; background: var(--chip); }
  .switch button {
    border: 0; background: none; color: var(--fg); font: inherit; padding: 2px 12px; border-radius: 5px;
  }
  .switch button.on { background: var(--bg); box-shadow: 0 0 0 0.5px var(--line), 0 1px 2px rgba(0, 0, 0, 0.08); }
  main { padding: 6px 0 12px; }
</style>
