<script lang="ts">
  // One session at a time: the one chosen last while it lives, else the one
  // active most recently. The others are a click away in the switcher; with
  // none, the panel offers to start one. herdr's agents are read every two
  // seconds while this page is visible.
  import { kan } from "./client";
  import { herdr, type Agent } from "./herdr";
  import { attention, folder, label, pick, project, statusText, target } from "./model";
  import NewSession from "./NewSession.svelte";
  import Session from "./Session.svelte";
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
  /** What waits on the person in the sessions not shown. */
  const others = $derived(attention((agents ?? []).filter(a => a !== current)));
  const showNew = $derived(creating || (agents !== null && current === null));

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
        <span class="dot {current.agent_status}"></span>
        <span class="title">{label(current)}</span>
        <span class="sub" title={folder(current)}>{project(folder(current))} · {statusText[current.agent_status]}</span>
      {:else}
        <span class="title">New session</span>
      {/if}
      {#if agents?.length}<span class="caret">▾</span>{/if}
      {#if others.blocked}<span class="badge blocked" title="Other sessions waiting on you">{others.blocked}</span>{/if}
    </button>
    {#if current && !showNew}
      <button class="icon" onclick={() => api.focus(target(current)).catch(() => {})} title="Show it in herdr">↗</button>
    {/if}
    <button class="icon" onclick={() => { creating = true; switching = false; }} title="New session">＋</button>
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
      <Session agent={current} {api} />
    {/key}
  {/if}
</div>
