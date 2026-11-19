<script module lang="ts">
  /** What was sent and is not in the record yet, and when. */
  export type Pending = { text: string; at: number };
</script>

<script lang="ts">
  // A session's conversation as a chat (after Isbell's conversation): what
  // was asked on the right, what the agent said and did under it, the day
  // between turns on different days; the last turn shows the agent at work,
  // or that it asks. What was just sent shows after it until the record has it.
  import type { Snippet } from "svelte";
  import { modelName } from "./chat/tools.ts";
  import type { ChatTurn } from "./chat/types.ts";
  import Items from "./Items.svelte";
  import { clock, day, duration } from "./time";

  let { turns, name, working, asking, pending }: {
    turns: ChatTurn[];
    /** The agent's name as people say it: Claude, Codex, pi. */
    name: string;
    working: boolean;
    /** That the agent asks, under its last turn. */
    asking?: Snippet;
    pending: Pending[];
  } = $props();

  let copied = $state<string | null>(null);

  function newDay(i: number): boolean {
    const turn = turns[i];
    const before = turns[i - 1]?.at ?? 0;
    return turn.at > 0 && new Date(turn.at).toDateString() !== new Date(before).toDateString();
  }

  function when(turn: ChatTurn): string {
    return [turn.at ? clock(turn.at) : "", turn.took ? `took ${duration(turn.took)}` : ""].filter(Boolean).join(" · ");
  }

  function said(turn: ChatTurn): string {
    return turn.items.flatMap(item => (item.kind === "text" ? [item.text] : [])).join("\n\n");
  }

  async function copy(turn: ChatTurn) {
    await navigator.clipboard.writeText(said(turn));
    copied = turn.id;
    setTimeout(() => { if (copied === turn.id) copied = null; }, 1500);
  }
</script>

<div class="conversation">
  {#each turns as turn, i (turn.id)}
    {@const last = i === turns.length - 1}
    {#if newDay(i)}
      <div class="day">{day(turn.at)} {clock(turn.at)}</div>
    {/if}
    <section class="turn">
      {#if turn.you?.text.trim()}
        <div class="you">
          <div class="bubble">{turn.you.text}</div>
          {#if turn.at}<span class="stamp">{clock(turn.at)}</span>{/if}
        </div>
      {/if}
      {#if turn.items.length || (last && (working || asking))}
        <div class="reply">
          <div class="who">
            <span class="badge" aria-hidden="true">{name.slice(0, 1).toUpperCase()}</span>
            <b>{name}</b>
            {#if turn.model}<span>{modelName(turn.model)}</span>{/if}
          </div>
          <Items items={turn.items} working={last && working} />
          {#if last && asking}{@render asking()}{/if}
          {#if last && working}
            <p class="working"><span class="pulse"></span>Working</p>
          {:else if !(last && asking) && (when(turn) || said(turn))}
            <div class="foot">
              {#if when(turn)}<span>{when(turn)}</span>{/if}
              {#if said(turn)}<button onclick={() => copy(turn)}>{copied === turn.id ? "Copied" : "Copy"}</button>{/if}
            </div>
          {/if}
        </div>
      {/if}
    </section>
  {/each}
  {#if !turns.length && asking}{@render asking()}{/if}
  {#each pending as p (p.at)}
    <section class="turn">
      <div class="you"><div class="bubble">{p.text}</div><span class="stamp shown">Sent</span></div>
    </section>
  {/each}
</div>
