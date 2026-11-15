<script lang="ts">
  // Path: how you got to the page you are on. history.graph around the tab's
  // page as a tree, each page under the page whose link (or new tab, ↗) first
  // led to it.
  import { tick } from "svelte";
  import { kan, type Graph, type Tab } from "./kan";
  import { clock, duration, forest, type Page } from "./model";
  import { openPage } from "./open";
  import PageIcon from "./PageIcon.svelte";

  let { tab, changes }: { tab: Tab | null; changes: number } = $props();

  let graph = $state<Graph | null>(null);
  let message = $state("");
  let list: HTMLElement | undefined = $state();
  let shown = "";
  /** Bumped per load, so a slow answer never replaces a newer one. */
  let latest = 0;

  $effect(() => {
    void changes;
    void load(tab);
  });

  async function load(tab: Tab | null) {
    const id = ++latest;
    if (!tab || !/^(https?|file):/.test(tab.url)) return show(id, null, "Open a page to see how you got here.");
    try {
      show(id, await kan.graph({ tab: tab.id }), "");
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

  type Row =
    | { type: "page"; page: Page; tabEdge: boolean; search?: string }
    | { type: "also"; page: Page; depth: number; tabEdge: boolean; key: string };

  const rows = $derived.by((): Row[] => {
    if (!graph) return [];
    const { pages, parent, order } = forest(graph);
    const above = (id: number) => {
      const set = new Set<number>();
      for (let p = parent.get(id); p; p = parent.get(p.id)) set.add(p.id);
      return set;
    };
    const rows: Row[] = [];
    for (const page of order) {
      const edge = parent.get(page.id)?.edge;
      rows.push({ type: "page", page, tabEdge: edge?.kind === "tab", search: edge?.search ?? page.searched });
      // Where else the page led, other than back to where you came from.
      const ancestors = above(page.id);
      for (const e of page.out) {
        const to = pages.get(e.to);
        if (!to || e.to === page.id || parent.get(e.to)?.id === page.id || ancestors.has(e.to)) continue;
        rows.push({ type: "also", page: to, depth: page.depth + 1, tabEdge: e.kind === "tab", key: `${page.id}>${to.id}:${e.kind}` });
      }
    }
    return rows;
  });

  const indent = (depth: number) => 8 + depth * 16;
</script>

{#if message}
  <p class="empty">{message}</p>
{:else if graph}
  <div bind:this={list}>
    {#each rows as row (row.type === "page" ? row.page.id : row.key)}
      {#if row.type === "page"}
        {@const p = row.page}
        <button
          class="row"
          class:current={p.id === graph.center}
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
    {/each}
  </div>
  {#if graph.truncated}<p class="note">Only the nearest pages are shown.</p>{/if}
{/if}
