<script lang="ts">
  // Recall: the earlier days the page you are on, or what it is part of (its
  // repository, workspace, project), was visited. Each day: what led there,
  // the pages looked at, and for how long.
  import type { Tab } from "@kan/plugin";
  import { kan } from "./client";
  import { day, duration } from "./model";
  import { openPage } from "./open";
  import PageIcon from "./PageIcon.svelte";
  import { entry, recall, startOfDay, type Entry, type Recall } from "./recall";

  let { tab, changes }: { tab: Tab | null; changes: number } = $props();

  let data = $state<Recall | null>(null);
  let entries = $state(new Map<number, Entry>());
  /** Tabs by the address they show, to switch to a page already open. */
  let open = $state(new Map<string, number[]>());
  let message = $state("");
  /** Days the person unfolded. */
  let unfolded = $state(new Set<number>());
  /** Pages a day shows before folding the rest. */
  const brief = 5;
  let shown = "";
  /** Bumped per load, so a slow answer never replaces a newer one. */
  let latest = 0;

  $effect(() => {
    void changes;
    void load(tab);
  });

  async function load(tab: Tab | null) {
    const id = ++latest;
    if (!tab || !/^https?:/.test(tab.url)) {
      data = null;
      shown = "";
      message = "Open a page to see when you were here before.";
      return;
    }
    try {
      const [next, tabs] = await Promise.all([recall(tab.url, startOfDay(Date.now())), kan.tab.list()]);
      if (id !== latest) return;
      message = "";
      const byUrl = new Map<string, number[]>();
      for (const t of tabs) byUrl.set(t.url, [...(byUrl.get(t.url) ?? []), t.id]);
      open = byUrl;
      const key = JSON.stringify(next);
      if (key === shown) return;
      shown = key;
      if (next.url !== data?.url) unfolded = new Set();
      data = next;
      entries = new Map();
      // A day whose trail cannot be read still shows its pages.
      const found = await Promise.all(next.days.map(d => entry(d).catch((e): Entry => {
        console.error("[navigation] recall entry:", e);
        return {};
      })));
      if (id === latest) entries = new Map(next.days.map((d, i) => [d.start, found[i]]));
    } catch (e) {
      if (id === latest) message = e instanceof Error ? e.message : String(e);
    }
  }

  const host = (url: string) => (URL.canParse(url) ? new URL(url).host : url);
  const bare = (url: string) => url.replace(/^https?:\/\//, "");
</script>

{#if message}
  <p class="empty">{message}</p>
{:else if data}
  <section class="head">
    {#if data.resource}
      <div class="name" title={data.resource.url}>{data.resource.title}</div>
      <div class="meta">{bare(data.resource.url)}</div>
    {:else}
      <div class="name">{tab?.title || bare(data.url)}</div>
      <div class="meta">This page</div>
    {/if}
  </section>

  {#each data.days as d (d.start)}
    {@const how = entries.get(d.start)}
    {@const all = unfolded.has(d.start) || d.pages.length <= brief + 1}
    {@const shownPages = all ? d.pages : d.pages.filter((p, i) => i < brief || p.asked)}
    <section class="day">
      <div class="when">
        <span>{day(d.start)}</span>
        <span class="spent">{d.active_ms ? duration(d.active_ms) : ""}</span>
      </div>
      {#if how?.from || how?.search}
        <div class="from">
          {#if how.search}⌕ {how.search}{/if}
          {#if how.from}{how.search ? " · " : "← "}{how.from}{/if}
        </div>
      {/if}
      {#each shownPages as p (p.url + p.title)}
        {@const page = { url: p.url, tabs: open.get(p.url) ?? [] }}
        <button
          class="row"
          class:current={p.asked}
          title="{p.title}&#10;{p.url}"
          onclick={e => openPage(page, tab?.id ?? null, e)}
          onauxclick={e => openPage(page, tab?.id ?? null, e)}
        >
          <span class="kind"></span>
          <PageIcon url={p.url} host={host(p.url)} />
          <span class="title">{p.title || bare(p.url)}</span>
          {#if page.tabs.length}<span class="open" title="Open in a tab"></span>{/if}
          <span class="spent">{p.active_ms ? duration(p.active_ms) : ""}</span>
        </button>
      {/each}
      {#if !all}
        <button class="also fold" onclick={() => (unfolded = new Set([...unfolded, d.start]))}>
          + {d.pages.length - shownPages.length} more
        </button>
      {/if}
    </section>
  {:else}
    <p class="empty">Not visited before today.</p>
  {/each}
  {#if data.truncated}<p class="note">Only the latest visits are shown.</p>{/if}
{/if}

<style>
  .head { padding: 6px 14px 10px; border-bottom: 1px solid var(--line); margin-bottom: 4px; }
  .name { font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .day { padding: 6px 0 4px; }
  .when { display: flex; justify-content: space-between; padding: 0 16px 2px; font-size: 12px; font-weight: 600; }
  .from { padding: 0 16px 3px; font-size: 11px; color: var(--dim); white-space: nowrap; overflow: hidden;
    text-overflow: ellipsis; }
  .row .title { flex: 1; }
  .fold { padding-left: 40px; font-style: italic; }
  .spent { flex: none; font-size: 11px; color: var(--dim); font-weight: normal; font-variant-numeric: tabular-nums; }
</style>
