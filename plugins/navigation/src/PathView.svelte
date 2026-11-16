<script lang="ts">
  // Path: how you got to the page you are on. history.graph around the tab's
  // page as a tree, each page under the page whose link (or new tab, ↗) first
  // led to it.
  import { tick } from "svelte";
  import type { Graph, Tab } from "@kan/plugin";
  import { kan } from "./client";
  import { clock, day, duration, forest, pathRows } from "./model";
  import { openPage } from "./open";
  import PageIcon from "./PageIcon.svelte";
  import { lastSeen, startOfDay } from "./recall";

  let { tab, changes, onRecall }: { tab: Tab | null; changes: number; onRecall: () => void } = $props();

  let graph = $state<Graph | null>(null);
  /** When the page, or what it is part of, was last visited before today. */
  let before = $state<Awaited<ReturnType<typeof lastSeen>>>(null);
  let seenFor = "";
  let message = $state("");
  let list: HTMLElement | undefined = $state();
  /** Pages whose hidden children the person asked to see. */
  let unfolded = $state(new Set<number>());
  let shown = "";
  /** Bumped per load, so a slow answer never replaces a newer one. */
  let latest = 0;

  $effect(() => {
    void changes;
    void load(tab);
  });

  async function load(tab: Tab | null) {
    const id = ++latest;
    if (!tab || !/^(https?|file):/.test(tab.url)) {
      before = null;
      return show(id, null, "Open a page to see how you got here.");
    }
    // Another page: its hint is not the last one's.
    if (tab.url !== seenFor) before = null;
    seenFor = tab.url;
    void lastSeen(tab.url, startOfDay(Date.now())).then(
      seen => { if (id === latest) before = seen; },
      e => {
        console.error("[navigation] last seen:", e);
        if (id === latest) before = null;
      });
    try {
      show(id, await kan.history.graph({ tab: tab.id }), "");
    } catch (e) {
      const text = e instanceof Error ? e.message : String(e);
      show(id, null, text.startsWith("not in history") ? "This page is not in today's history yet." : text);
    }
  }

  async function show(id: number, next: Graph | null, text: string) {
    if (id !== latest) return;
    message = text;
    const key = JSON.stringify(next);
    if (key === shown) return;
    const moved = next?.center !== graph?.center;
    shown = key;
    graph = next;
    if (moved) {
      await tick();
      list?.querySelector(".current")?.scrollIntoView({ block: "center" });
    }
  }

  const rows = $derived(graph ? pathRows(forest(graph), graph.center, unfolded) : []);

  const indent = (depth: number) => 8 + depth * 16;
</script>

{#if message}
  <p class="empty">{message}</p>
{:else if graph}
  <div bind:this={list}>
    {#each rows as row (row.type === "page" ? row.page.id : row.type === "also" ? row.key : `fold-${row.under.id}`)}
      {#if row.type === "page"}
        {@const p = row.page}
        <button
          class="row"
          class:current={p.id === graph.center}
          class:transit={row.transit}
          style:padding-left="{indent(p.depth)}px"
          title="{p.title}&#10;{p.url}"
          onclick={e => openPage(p, tab?.id ?? null, e)}
          onauxclick={e => openPage(p, tab?.id ?? null, e)}
        >
          {#each { length: p.depth } as _, d (d)}
            <span class="guide" style:left="{indent(d + 1) - 9}px"></span>
          {/each}
          <span class="kind" title={row.tabEdge ? "Opened in a new tab" : undefined}>{row.tabEdge ? "↗" : ""}</span>
          <span class="body">
            <span class="line">
              <PageIcon url={p.url} host={p.host} />
              <span class="title">{p.label}</span>
              {#if row.search}<span class="chip">⌕ {row.search}</span>{/if}
              {#if p.tabs.length}<span class="open" title="Open in a tab"></span>{/if}
            </span>
            <span class="meta">
              {[p.first ? clock(p.first) : "", p.host, p.visits > 1 ? `${p.visits} visits` : "",
                p.active_ms ? duration(p.active_ms) : ""].filter(Boolean).join(" · ")}
            </span>
          </span>
        </button>
      {:else if row.type === "fold"}
        <button
          class="also fold"
          style:padding-left="{indent(row.under.depth + 1) + 12}px"
          onclick={() => (unfolded = new Set([...unfolded, row.under.id]))}
        >
          + {row.count} {row.count === 1 ? "page" : "pages"}
        </button>
      {:else}
        <button
          class="also"
          style:padding-left="{indent(row.depth) + 12}px"
          onclick={e => openPage(row.page, tab?.id ?? null, e)}
          onauxclick={e => openPage(row.page, tab?.id ?? null, e)}
        >
          {row.tabEdge ? "↗" : "→"} also {row.page.label}
        </button>
      {/if}
      {#if row.type === "page" && row.page.id === graph.center && before}
        <button
          class="also recall"
          style:padding-left="{indent(row.page.depth) + 12}px"
          title="See the earlier days in Recall"
          onclick={onRecall}
        >
          ↺ {before.same ? "Here before" : before.resource?.title} · {day(before.time)}
        </button>
      {/if}
    {/each}
  </div>
  {#if graph.truncated}<p class="note">Only the nearest pages are shown.</p>{/if}
{/if}

<style>
  .transit { opacity: 0.55; font-size: 12px; }
  .fold { font-style: italic; }
  .recall { color: var(--accent); }
</style>
