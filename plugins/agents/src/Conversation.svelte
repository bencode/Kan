<script lang="ts">
  // A session's conversation as a chat: what was asked on the right; under it
  // what the agent did, folded to a line once done, its answer, and the files
  // it changed; the day between turns on different days. The last turn shows
  // the agent at work, or that it asks. What was just sent shows after it
  // until the record has it.
  import type { Snippet } from "svelte";
  import type { Sent } from "./chat/sent.ts";
  import type { ChatItem, ChatTurn } from "./chat/types.ts";
  import { markdown } from "./markdown";
  import { project } from "./model";
  import { interrupted, tell, type Stage } from "./steps";
  import Steps from "./Steps.svelte";
  import { clock, day } from "./time";

  let { turns, stage, asking, pending }: {
    turns: ChatTurn[];
    /** Where the last turn is. */
    stage: Stage;
    /** What the agent asks, under its last turn, once it is read. */
    asking?: Snippet;
    /** What was sent and is not in the record yet. */
    pending: Sent[];
  } = $props();

  let copied = $state<string | null>(null);

  const notes = { interrupted: "Interrupted", failed: "Failed", compacted: "Context compacted" };

  /** Where what was sent is: an agent stopped before it took it may keep it,
   * and take it with the next. */
  function whereIs({ queued }: Sent): string {
    if (!queued) return "Sent";
    return stage !== "working" && interrupted(turns.at(-1)) ? "Goes with your next message" : "Queued";
  }

  function newDay(i: number): boolean {
    const turn = turns[i];
    const before = turns[i - 1]?.at ?? 0;
    return turn.at > 0 && new Date(turn.at).toDateString() !== new Date(before).toDateString();
  }

  function said(answer: ChatItem[]): string {
    return answer.flatMap(item => (item.kind === "text" ? [item.text] : [])).join("\n\n");
  }

  async function copy(id: string, answer: ChatItem[]) {
    await navigator.clipboard.writeText(said(answer));
    copied = id;
    setTimeout(() => { if (copied === id) copied = null; }, 1500);
  }

  /** The Copy button of each code block, which comes with the Markdown. */
  function copyCode(node: HTMLElement) {
    const onclick = async (event: MouseEvent) => {
      const button = event.target instanceof Element ? event.target.closest(".code > button") : null;
      if (!button) return;
      await navigator.clipboard.writeText(button.parentElement?.querySelector("code")?.textContent ?? "");
      button.textContent = "Copied";
      setTimeout(() => (button.textContent = "Copy"), 1500);
    };
    node.addEventListener("click", onclick);
    return () => node.removeEventListener("click", onclick);
  }
</script>

<div class="conversation" {@attach copyCode}>
  {#each turns as turn, i (turn.id)}
    {@const at = i === turns.length - 1 ? stage : "done"}
    {@const { steps, answer, files } = tell(turn.items, at)}
    {#if newDay(i)}
      <div class="day">{day(turn.at)}</div>
    {/if}
    <section class="turn">
      {#if turn.you?.text.trim()}
        <div class="you">
          <div class="bubble">{turn.you.text}</div>
          {#if turn.at}<span class="stamp">{clock(turn.at)}</span>{/if}
        </div>
      {/if}
      {#if steps.length}<Steps {steps} done={at === "done"} took={turn.took} />{/if}
      {#each answer as item, n (n)}
        {#if item.kind === "text"}
          <div class="md">{@html markdown(item.text)}</div>
        {:else if item.kind === "note"}
          <p class="note-line" class:danger={item.note === "failed"}>{notes[item.note]}{item.text ? ` · ${item.text}` : ""}</p>
        {/if}
      {/each}
      {#if files.length && at === "done"}
        <div class="files">
          {#each files as file (file.path)}
            <span class="file" title={file.path}>{project(file.path)} <span class="add">+{file.add}</span> <span class="del">−{file.del}</span></span>
          {/each}
        </div>
      {/if}
      {#if at === "asking"}
        {@render asking?.()}
      {:else if at === "working"}
        <p class="working"><span class="pulse"></span>Working</p>
      {:else if said(answer)}
        <div class="foot">
          <button onclick={() => copy(turn.id, answer)}>{copied === turn.id ? "Copied" : "Copy"}</button>
          {#if turn.at && turn.took !== undefined}<span>{clock(turn.at + turn.took)}</span>{/if}
        </div>
      {/if}
    </section>
  {/each}
  {#if !turns.length && asking}{@render asking()}{/if}
  {#each pending as p (p.at)}
    <section class="turn">
      <div class="you"><div class="bubble">{p.text}</div><span class="stamp shown">{whereIs(p)}</span></div>
    </section>
  {/each}
</div>
