<script lang="ts">
  // The other sessions, over the current one: type to filter, click or
  // Return to switch, Escape or a click outside to close.
  import type { Agent } from "./herdr";
  import { groups, label, matches, statusText } from "./model";

  let { agents, current, onchoose, onnew, onclose }: {
    agents: Agent[];
    current: Agent | null;
    onchoose: (agent: Agent) => void;
    onnew: () => void;
    onclose: () => void;
  } = $props();

  let query = $state("");
  let input: HTMLInputElement | undefined = $state();
  const list = $derived(groups(agents.filter(a => matches(a, query))));
  const first = $derived(list[0]?.agents[0]);

  $effect(() => { input?.focus(); });

  function keydown(event: KeyboardEvent) {
    if (event.key === "Escape") onclose();
    else if (event.key === "Enter" && !event.isComposing && first) onchoose(first);
  }
</script>

<div class="scrim" onclick={onclose} role="presentation"></div>
<div class="switcher" role="dialog" aria-label="Sessions">
  <input bind:this={input} bind:value={query} onkeydown={keydown} placeholder="Find a session" />
  <div class="sessions">
    <button class="row add" onclick={onnew}><span class="plus">＋</span><span class="what">New session</span></button>
    {#each list as group (group.folder)}
      <h2 title={group.folder}>{group.name}</h2>
      {#each group.agents as agent (agent.pane_id)}
        <button class="row" class:current={agent === current} onclick={() => onchoose(agent)}>
          <span class="dot {agent.agent_status}"></span>
          <span class="what">{label(agent)}<span class="kind">&nbsp;· {agent.name ? agent.agent : agent.workspace_id ?? agent.pane_id}</span></span>
          <span class="status {agent.agent_status}">{statusText[agent.agent_status]}</span>
        </button>
      {/each}
    {:else}
      <p class="note">No session matches.</p>
    {/each}
  </div>
</div>
