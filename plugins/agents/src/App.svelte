<script lang="ts">
  // One session at a time: the one chosen last while it lives, else the one
  // active most recently. The others are a click away in the switcher; with
  // none, the panel offers to start one. herdr's agents are read every two
  // seconds while this page is visible.
  import { kan } from "./client";
  import { herdr, type Agent } from "./herdr";
  import { folder, label, pick, project, stateText, target } from "./model";
  import NewSession from "./NewSession.svelte";
  import Session from "./Session.svelte";
  import type { Progress } from "./steps";
  import Switcher from "./Switcher.svelte";

  const api = herdr(kan);
  const every = 2000;
  const remembered = "agents.selected";

  let agents = $state<Agent[] | null>(null);
  let error = $state("");
  let chosen = $state<string | null>(load());
  let switching = $state(false);
  let creating = $state(false);

  const current = $derived(agents ? pick(agents, chosen) : null);
  /** The sessions not shown that wait on the person. */
  const waiting = $derived((agents ?? []).filter(a => a !== current && a.agent_status === "blocked"));
  const showNew = $derived(creating || (agents !== null && current === null));

  /** Where the shown session's last turn is, and the time it is told by. */
  let progress = $state<Progress>({ stage: "done" });
  let now = $state(Date.now());
  const dot = $derived({ asking: "blocked", working: "working", done: current?.agent_status }[progress.stage]);
  $effect(() => {
    now = Date.now();
    if (progress.stage !== "working") return;
    const timer = setInterval(() => (now = Date.now()), 1000);
    return () => clearInterval(timer);
  });

  function load(): string | null {
    try { return localStorage.getItem(remembered); } catch { return null; }
  }

  function choose(name: string) {
    chosen = name;
    switching = false;
    creating = false;
    try { localStorage.setItem(remembered, name); } catch { /* not kept */ }
  }

  /** A read of the list under way: reads do not overlap, so a slow one
   * cannot answer after a newer one and bring back an older list. */
  let reading: Promise<void> | null = null;

  function refresh(): Promise<void> {
    reading ??= refreshOnce().finally(() => (reading = null));
    return reading;
  }

  async function refreshOnce() {
    try {
      agents = await api.list();
      error = "";
    } catch (e) {
      const message = e instanceof Error ? e.message : String(e);
      error = /no such socket|nothing is listening/.test(message)
        ? "herdr is not running. Start it in a terminal (herdr), and its sessions appear here."
        : message;
    }
  }

  $effect(() => {
    let timer = 0;
    const start = () => {
      clearInterval(timer);
      if (document.visibilityState !== "visible") return;
      refresh();
      timer = setInterval(refresh, every);
    };
    start();
    // Once even while hidden, so the page is not empty when first shown.
    if (document.visibilityState !== "visible") refresh();
    document.addEventListener("visibilitychange", start);
    return () => {
      clearInterval(timer);
      document.removeEventListener("visibilitychange", start);
    };
  });

  async function started(name: string) {
    await refresh();
    choose(name);
  }
</script>

<div class="app">
  <header class="bar">
    <button class="switch" class:open={switching} onclick={() => (switching = !switching)} disabled={!agents?.length}
      title="Sessions">
      {#if current && !showNew}
        <span class="dot {dot}"></span>
        <span class="title">{label(current)}</span>
        <span class="sub" title={folder(current)}>{project(folder(current))}</span>
      {:else}
        <span class="title">New session</span>
      {/if}
      {#if agents?.length}
        <svg class="caret" viewBox="0 0 12 12" width="11" height="11" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="m3 4.5 3 3 3-3" /></svg>
      {/if}
    </button>
    {#if current && !showNew}
      <span class="state {progress.stage}">{stateText(current.agent_status, progress, now)}</span>
    {/if}
    {#if waiting.length}
      <button class="waiting" title={waiting.map(label).join(", ")}
        onclick={() => (waiting.length === 1 ? choose(target(waiting[0])) : (switching = true))}>{waiting.length} waiting</button>
    {/if}
  </header>

  {#if error}<p class="note error">{error}</p>{/if}

  {#if switching && agents}
    <Switcher {agents} current={current} onchoose={a => choose(target(a))} onnew={() => { creating = true; switching = false; }}
      onclose={() => (switching = false)} />
  {/if}

  {#if showNew && agents}
    <NewSession {agents} {api} empty={agents.length === 0} onstarted={started}
      oncancel={agents.length && current ? () => (creating = false) : undefined} />
  {:else if current}
    {#key target(current)}
      <Session agent={current} {api} onprogress={p => (progress = p)} />
    {/key}
  {/if}
</div>
