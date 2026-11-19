<script lang="ts">
  // Start a session: an agent of a kind in a folder, in a new herdr
  // workspace. Folders agents already work in come first.
  import type { Agent, Herdr } from "./herdr";
  import { folders, kinds, newName, target } from "./model";

  let { agents, api, empty, onstarted, oncancel }: {
    agents: Agent[];
    api: Herdr;
    empty: boolean;
    onstarted: (name: string) => void;
    oncancel?: () => void;
  } = $props();

  const known = $derived(folders(agents));
  let kind = $state(kinds[0]);
  let cwd = $state("");
  let starting = $state(false);
  let error = $state("");

  $effect(() => { if (!cwd && known[0]) cwd = known[0]; });

  async function start() {
    const path = cwd.trim();
    if (!path.startsWith("/")) {
      error = "Give the folder as a full path, like /Users/you/work/project.";
      return;
    }
    starting = true;
    error = "";
    try {
      const name = newName(kind, path, agents.map(target));
      onstarted(await api.start(name, kind, path));
    } catch (e) {
      error = e instanceof Error ? e.message : String(e);
    } finally {
      starting = false;
    }
  }
</script>

<div class="new">
  {#if empty}
    <p class="lead">No sessions in herdr yet. Start one here, and talk to it without leaving the page.</p>
  {/if}

  <span class="label">Agent</span>
  <div class="kinds">
    {#each kinds as k (k)}
      <button class:on={kind === k} onclick={() => (kind = k)}>{k === "claude" ? "Claude Code" : k === "codex" ? "Codex" : k}</button>
    {/each}
  </div>

  <label class="label" for="cwd">Folder</label>
  <input id="cwd" bind:value={cwd} list="folders" placeholder="/Users/you/work/project"
    onkeydown={e => e.key === "Enter" && !e.isComposing && start()} />
  <datalist id="folders">
    {#each known as path (path)}<option value={path}></option>{/each}
  </datalist>

  {#if error}<p class="note error">{error}</p>{/if}

  <div class="actions">
    {#if oncancel}<button class="plain" onclick={oncancel}>Cancel</button>{:else}<span></span>{/if}
    <button class="send" onclick={start} disabled={starting || !cwd.trim()}>
      {starting ? "Starting…" : "Start session"}
    </button>
  </div>
  <p class="hint">It opens in a new herdr workspace, so you can also pick it up in the terminal.</p>
</div>
