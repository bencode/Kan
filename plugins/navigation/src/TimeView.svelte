<script lang="ts">
  // Time: where today's time went. A total and the sites that took most of
  // it, then today's pages in time order with how long each was looked at.
  // Lanes on the left join each page to the page that led to it, so trails
  // that interleave stay apart. Brief pages fold into one row.
  import type { Graph, Tab, TimeReport } from "@kan/plugin";
  import { kan } from "./client";
  import { clock, duration, forest, type Page } from "./model";
  import { openPage } from "./open";
  import PageIcon from "./PageIcon.svelte";

  let { tab, changes }: { tab: Tab | null; changes: number } = $props();

  /** Pages looked at for less than this (or not timed) fold away. */
  const brief = 10_000;
  const rowHeight = 36;
  const laneWidth = 12;

  let graph = $state<Graph | null>(null);
  let sites = $state<TimeReport | null>(null);
  let message = $state("");
  /** Folds the person opened, by their first page. */
  let unfolded = $state(new Set<number>());
  let shown = "";
  /** Bumped per load, so a slow answer never replaces a newer one. */
  let latest = 0;

  $effect(() => {
    void changes;
    void load();
  });

  // Time keeps adding up while the person reads: refresh every minute.
  $effect(() => {
    const timer = setInterval(() => {
      if (document.visibilityState === "visible") void load();
    }, 60_000);
    return () => clearInterval(timer);
  });

  async function load() {
    const id = ++latest;
    try {
      const [g, s] = await Promise.all([kan.history.graph(), kan.history.time({ per: "host", limit: 5 })]);
      if (id !== latest) return;
      message = "";
      const key = JSON.stringify([g, s]);
      if (key === shown) return;
      shown = key;
      graph = g;
      sites = s;
    } catch (e) {
      if (id === latest) message = e instanceof Error ? e.message : String(e);
    }
  }

  /** The page the person sees, as a node id. */
  const current = $derived(graph?.nodes.find(n => tab && n.tabs.includes(tab.id) && n.url === tab.url)?.id);

  type Row =
    | { type: "page"; page: Page; lane: number; parentRow?: number; tabEdge: boolean }
    | { type: "fold"; first: number; pages: Page[]; lane: number };

  /** Rows in time order, brief runs folded, each page in a lane. */
  const rows = $derived.by((): Row[] => {
    if (!graph) return [];
    const { pages: all, parent } = forest(graph);
    const pages = [...all.values()].filter(p => p.visits > 0).sort((a, b) => a.start - b.start);
    const isBrief = (p: Page) => (p.active_ms ?? 0) < brief && p.id !== current;

    // Runs of brief pages fold into one row, until the person opens it.
    const rows: Row[] = [];
    for (const page of pages) {
      const last = rows.at(-1);
      if (isBrief(page) && !unfolded.has(page.id)) {
        if (last?.type === "fold") last.pages.push(page);
        else rows.push({ type: "fold", first: page.id, pages: [page], lane: 0 });
      } else {
        rows.push({ type: "page", page, lane: 0, tabEdge: false });
      }
    }
    // A fold of one page is just that page.
    for (let i = 0; i < rows.length; i++) {
      const r = rows[i];
      if (r.type === "fold" && r.pages.length === 1) rows[i] = { type: "page", page: r.pages[0], lane: 0, tabEdge: false };
    }

    // Lanes, as `git log --graph` draws branches: a page continues its
    // parent's lane when it is the parent's first shown child, else takes the
    // lowest lane free from the parent's row on.
    const rowOf = new Map<number, number>();
    rows.forEach((r, i) => {
      for (const p of r.type === "page" ? [r.page] : r.pages) rowOf.set(p.id, i);
    });
    // The nearest ancestor shown above the page. One shown below it (a page
    // first opened directly, and later reached by a link) draws no edge.
    const shownParent = (id: number, row: number) => {
      for (let p = parent.get(id); p; p = parent.get(p.id)) {
        const i = rowOf.get(p.id);
        if (i !== undefined) return i < row ? { row: i, tabEdge: parent.get(id)?.edge.kind === "tab" } : undefined;
      }
      return undefined;
    };
    const laneOf = new Map<number, number>();
    const tip: number[] = [];  // row last drawn in each lane
    const busy: number[] = []; // last row each lane is used to
    rows.forEach((r, i) => {
      const lead = r.type === "page" ? r.page : r.pages[0];
      const from = r.type === "page" ? shownParent(lead.id, i) : undefined;
      let lane = -1;
      if (from && tip[laneOf.get(from.row)!] === from.row) lane = laneOf.get(from.row)!;
      else {
        const start = from?.row ?? i;
        lane = busy.findIndex(b => b < start);
        if (lane < 0) lane = busy.length;
      }
      laneOf.set(i, lane);
      tip[lane] = i;
      busy[lane] = i;
      r.lane = lane;
      if (r.type === "page" && from) {
        r.parentRow = from.row;
        r.tabEdge = from.tabEdge;
      }
    });
    return rows;
  });

  const lanes = $derived(Math.max(1, ...rows.map(r => r.lane + 1)));
  const laneX = (lane: number) => 6 + lane * laneWidth;
  const rowY = (row: number) => row * rowHeight + rowHeight / 2;

  function unfold(fold: Page[]) {
    unfolded = new Set([...unfolded, ...fold.map(p => p.id)]);
  }

  const most = $derived(Math.max(1, ...(sites?.items.map(s => s.active_ms) ?? [])));
</script>

{#if message}
  <p class="empty">{message}</p>
{:else if graph && sites}
  <section class="summary">
    <div class="total">Today <strong>{sites.total_ms ? duration(sites.total_ms) : "—"}</strong></div>
    {#each sites.items as site (site.host)}
      <div class="site">
        <span class="name">{site.host}</span>
        <span class="bar"><span style:width="{(site.active_ms / most) * 100}%"></span></span>
        <span class="spent">{duration(site.active_ms)}</span>
      </div>
    {:else}
      <p class="hint">Time counts while Kan is in front, the page is visible and you are there.</p>
    {/each}
  </section>

  <div class="timeline" style:--lanes={lanes}>
    <svg width={laneX(lanes)} height={rows.length * rowHeight} aria-hidden="true">
      {#each rows as r, i (i)}
        {#if r.type === "page" && r.parentRow !== undefined}
          {@const a = rows[r.parentRow]}
          {@const x1 = laneX(a.lane)}
          {@const x2 = laneX(r.lane)}
          {@const y1 = rowY(r.parentRow)}
          {@const y2 = rowY(i)}
          <path
            class:tab={r.tabEdge}
            d={x1 === x2
              ? `M${x1},${y1} L${x2},${y2}`
              : `M${x1},${y1} C${x1},${y1 + rowHeight * 0.7} ${x2},${y1 + rowHeight * 0.3} ${x2},${y1 + rowHeight} L${x2},${y2}`}
          />
        {/if}
      {/each}
      {#each rows as r, i (i)}
        <circle
          cx={laneX(r.lane)}
          cy={rowY(i)}
          r={r.type === "page" && r.page.id === current ? 4.5 : 3.5}
          class:current={r.type === "page" && r.page.id === current}
          class:fold={r.type === "fold"}
        />
      {/each}
    </svg>
    {#each rows as r (r.type === "page" ? r.page.id : `fold-${r.first}`)}
      {#if r.type === "page"}
        {@const p = r.page}
        <button
          class="row trow"
          class:current={p.id === current}
          title="{p.title}&#10;{p.url}"
          onclick={e => openPage(p, tab?.id ?? null, e)}
          onauxclick={e => openPage(p, tab?.id ?? null, e)}
        >
          <span class="clock">{clock(p.start)}</span>
          <span class="body">
            <span class="line">
              <PageIcon url={p.url} host={p.host} />
              <span class="title">{p.label}</span>
              {#if p.tabs.length}<span class="open" title="Open in a tab"></span>{/if}
            </span>
            <span class="meta">{p.host}</span>
          </span>
          <span class="spent">{p.active_ms ? duration(p.active_ms) : ""}</span>
        </button>
      {:else}
        <button class="row trow fold" onclick={() => unfold(r.pages)}>
          <span class="clock">{clock(r.pages[0].start)}</span>
          <span class="body"><span class="meta">+{r.pages.length} brief pages</span></span>
        </button>
      {/if}
    {/each}
  </div>
  {#if graph.truncated}<p class="note">Only the latest pages are shown.</p>{/if}
{/if}

<style>
  .summary { padding: 6px 14px 10px; border-bottom: 1px solid var(--line); margin-bottom: 6px; }
  .total { margin-bottom: 6px; }
  .site { display: grid; grid-template-columns: minmax(0, 9em) 1fr auto; gap: 8px; align-items: center;
    font-size: 11px; color: var(--dim); padding: 1px 0; }
  .name { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .bar { height: 4px; border-radius: 2px; background: var(--chip); overflow: hidden; }
  .bar span { display: block; height: 100%; background: var(--accent); }
  .hint { margin: 0; font-size: 11px; color: var(--dim); }
  .timeline { position: relative; }
  svg { position: absolute; left: 56px; top: 0; pointer-events: none; overflow: visible; }
  path { fill: none; stroke: var(--dim); stroke-width: 1.5; }
  path.tab { stroke: var(--accent); }
  circle { fill: var(--bg); stroke: var(--fg); stroke-width: 1.5; }
  circle.current { fill: var(--accent); stroke: var(--accent); }
  circle.fold { stroke: var(--dim); stroke-dasharray: 2 2; }
  .trow { height: 36px; padding-left: calc(58px + var(--lanes) * 12px); }
  .clock { position: absolute; left: 8px; width: 38px; text-align: right; font-size: 11px; color: var(--dim);
    font-variant-numeric: tabular-nums; }
  .spent { flex: none; font-size: 11px; color: var(--dim); font-variant-numeric: tabular-nums; }
  .fold .meta { font-style: italic; }
</style>
