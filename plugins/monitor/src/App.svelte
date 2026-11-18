<script lang="ts">
  // What Kan itself uses, read from app.status every two seconds while this
  // page is visible (in a tab or the side panel), and nothing while hidden.
  import type { AppStatus, Tab } from "@kan/plugin";
  import { kan } from "./client";
  import { describe, formatBytes, formatCPU, type View } from "./model";
  import Spark from "./Spark.svelte";

  const every = 2000;
  /** Totals of the last three minutes, for the sparklines. */
  const keep = 90;

  let view = $state<View | null>(null);
  let db = $state<AppStatus["db"]>(undefined);
  let memoryTrend = $state<number[]>([]);
  let cpuTrend = $state<number[]>([]);
  let error = $state("");
  let previous: AppStatus | null = null;

  async function read() {
    try {
      const [status, tabs] = await Promise.all([kan.app.status(), kan.tab.list()]);
      const next = describe(status, tabs, previous);
      previous = status;
      view = next;
      db = status.db;
      memoryTrend = [...memoryTrend, next.memory].slice(-keep);
      if (next.cpu !== null) cpuTrend = [...cpuTrend, next.cpu].slice(-keep);
      error = "";
    } catch (e) {
      error = e instanceof Error ? e.message : String(e);
    }
  }

  // Read while visible; a gap while hidden would make the next rate an
  // average over it, so start over from a fresh reading.
  $effect(() => {
    let timer = 0;
    const start = () => {
      clearInterval(timer);
      if (document.visibilityState !== "visible") return;
      previous = null;
      read();
      timer = setInterval(read, every);
    };
    start();
    document.addEventListener("visibilitychange", start);
    return () => {
      clearInterval(timer);
      document.removeEventListener("visibilitychange", start);
    };
  });

  function show(tab: Tab) {
    kan.tab.show({ tab: tab.id }).catch(e => (error = e instanceof Error ? e.message : String(e)));
  }
</script>

<main>
  {#if view}
    <header>
      <div class="stat">
        <span class="name">Memory</span>
        <span class="value">{formatBytes(view.memory)}</span>
        <Spark values={memoryTrend} />
      </div>
      <div class="stat">
        <span class="name">CPU</span>
        <span class="value">{formatCPU(view.cpu)}</span>
        <Spark values={cpuTrend} floor={100} />
      </div>
      <div class="stat">
        <span class="name">Processes</span>
        <span class="value">{view.processes}</span>
      </div>
    </header>

    {#each view.sections as section (section.name)}
      <section>
        <h2>
          <span>{section.name}</span>
          <span class="num">{formatBytes(section.rows.reduce((t, r) => t + r.memory, 0))}</span>
          <span class="num"></span>
        </h2>
        {#each section.rows as row (row.pid)}
          {@const tab = row.tabs[0]}
          <div class="row" class:link={!!tab} title="pid {row.pid}">
            {#if tab}
              <button class="what" onclick={() => show(tab)}>
                <span class="label">{row.label}</span>
                <span class="detail">{row.detail}</span>
              </button>
            {:else}
              <div class="what">
                <span class="label">{row.label}</span>
                <span class="detail">{row.detail}</span>
              </div>
            {/if}
            <span class="num">{formatBytes(row.memory)}</span>
            <span class="num cpu" class:busy={(row.cpu ?? 0) >= 20}>{formatCPU(row.cpu)}</span>
          </div>
        {/each}
      </section>
    {/each}

    <footer>
      {#if view.unloaded.length}
        <p>{view.unloaded.length} {view.unloaded.length === 1 ? "tab has" : "tabs have"} no process (not loaded yet or discarded)</p>
      {/if}
      {#if db}
        <p>kan.db {formatBytes(db.bytes)}{db.walBytes ? ` + ${formatBytes(db.walBytes)} log` : ""}</p>
      {/if}
      <p>CPU is percent of one core over the last {every / 1000} s. Hover a row for its pid.</p>
    </footer>
  {:else if !error}
    <p class="note">Reading…</p>
  {/if}
  {#if error}<p class="note error">{error}</p>{/if}
</main>
