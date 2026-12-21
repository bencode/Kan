<script lang="ts">
  // What the agent did on the way to its answer: its tool calls, thinking and
  // words in between, a line each. Open while it is at it, then folded to one
  // line; opened or folded by hand, it stays so.
  import type { ChatItem } from "./chat/types.ts";
  import { markdown } from "./markdown";
  import { stepsLabel } from "./steps";
  import { duration } from "./time";

  let { steps, done, took }: { steps: ChatItem[]; done: boolean; took?: number } = $props();

  let toggled = $state<boolean | null>(null);
  const open = $derived(toggled ?? !done);
  /** Steps whose output or thinking is shown. */
  let shown = $state<Record<string, boolean>>({});

  /** A call by its id: words move out to the answer, and places change. */
  const key = (step: ChatItem, i: number) => (step.kind === "tool" ? step.id : String(i));

  function cut(text: string): string {
    return text.length > 8000 ? text.slice(0, 8000) + "\n…" : text;
  }
</script>

<div class="steps">
  <button class="fold" aria-expanded={open} onclick={() => (toggled = !open)}>
    <span class="chevron" class:open>›</span>{stepsLabel(steps, done ? took : undefined)}
  </button>
  {#if open}
    <ol>
      {#each steps as step, i (key(step, i))}
        {@const open = !!shown[key(step, i)]}
        {@const more = step.kind === "tool" ? step.output : step.kind === "thinking" ? step.text : undefined}
        <li>
          {#if step.kind === "text" || step.kind === "plan"}
            <div class="md">{@html markdown(step.text)}</div>
          {:else if step.kind === "note"}
            <p>Context compacted</p>
          {:else}
            <button class="step" disabled={!more} aria-expanded={more ? open : undefined}
              onclick={() => (shown[key(step, i)] = !open)}>
              <span class="chevron" class:open class:hidden={!more}>›</span>
              {#if step.kind === "thinking"}
                <span class="name">{step.ms === undefined ? "Thought" : `Thought for ${duration(step.ms)}`}</span>
              {:else}
                <span class="name">{step.name}</span>
                <span class="target">{step.target}</span>
                {#if step.edit}<span class="edit"><span class="add">+{step.edit.add}</span> <span class="del">−{step.edit.del}</span></span>{/if}
                {#if step.error}<span class="failed">failed</span>{/if}
                {#if !done && !step.done}<span class="spinner" role="status" aria-label="Running"></span>{/if}
              {/if}
            </button>
            {#if more && open}<pre class:thinking={step.kind === "thinking"}>{cut(more)}</pre>{/if}
          {/if}
        </li>
      {/each}
    </ol>
  {/if}
</div>
