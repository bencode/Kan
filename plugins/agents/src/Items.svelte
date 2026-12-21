<script lang="ts">
  // What an agent said and did in a turn (after Isbell's chat-items): its
  // words in Markdown, its thinking folded away, and its tool calls, those in
  // a row sharing one box that folds to a line when nothing in it changed a
  // file or went wrong.
  import type { ChatItem, ToolItem } from "./chat/types.ts";
  import { markdown } from "./markdown";
  import { duration } from "./time";

  let { items, working }: { items: ChatItem[]; working: boolean } = $props();

  type Run = ChatItem | ToolItem[];

  /** The items in order, tool calls that follow one another in one run. */
  const runs = $derived(
    items.reduce<Run[]>((acc, item) => {
      const last = acc.at(-1);
      if (item.kind === "tool" && Array.isArray(last)) last.push(item);
      else acc.push(item.kind === "tool" ? [item] : item);
      return acc;
    }, []),
  );

  /** Runs opened or folded by hand, by their first call. */
  let toggled = $state<Record<string, boolean>>({});
  let thoughts = $state<Record<number, boolean>>({});
  let outputs = $state<Record<string, boolean>>({});

  const notes = { interrupted: "Interrupted", failed: "Failed", compacted: "Context compacted" };

  function counts(tools: ToolItem[]): [string, number][] {
    const map = new Map<string, number>();
    for (const tool of tools) map.set(tool.name, (map.get(tool.name) ?? 0) + 1);
    return [...map];
  }

  /** Calls that changed a file or went wrong are worth seeing; the rest fold away. */
  function isOpen(tools: ToolItem[]): boolean {
    return toggled[tools[0].id] ?? (tools.length === 1 || tools.some(t => t.edit || t.error));
  }

  function cut(text: string): string {
    return text.length > 8000 ? text.slice(0, 8000) + "\n…" : text;
  }
</script>

{#each runs as run, i (Array.isArray(run) ? `tools ${run[0].id}` : i)}
  {#if Array.isArray(run)}
    {@const open = isOpen(run)}
    {@const last = run.at(-1)}
    {#if run.length > 1}
      <button class="fold" aria-expanded={open} onclick={() => (toggled[run[0].id] = !open)}>
        <span class="chevron" class:open>›</span>
        <span>{run.length} tools</span>
        <span class="counts">{#each counts(run) as [name, n] (name)}<span>{name} {n}</span>{/each}</span>
      </button>
    {/if}
    {#if open}
      <div class="tools">
        {#each run as tool (tool.id)}
          {@const output = !!tool.output}
          {@const shown = outputs[tool.id] ?? false}
          <div class="tool">
            <button class="row" disabled={!output} aria-expanded={output ? shown : undefined}
              onclick={() => (outputs[tool.id] = !shown)}>
              <span class="chevron" class:open={shown} class:hidden={!output}>›</span>
              <span class="name" class:error={tool.error}>{tool.name}</span>
              <span class="target">{tool.target}</span>
              {#if tool.edit}<span class="edit"><span class="add">+{tool.edit.add}</span> <span class="del">−{tool.edit.del}</span></span>{/if}
              {#if tool.error}<span class="failed">failed</span>{/if}
              {#if working && tool === last && !tool.done}<span class="spinner" role="status" aria-label="Working"></span>{/if}
            </button>
            {#if shown && tool.output}<pre>{cut(tool.output)}</pre>{/if}
          </div>
        {/each}
      </div>
    {/if}
  {:else if run.kind === "text"}
    <div class="md">{@html markdown(run.text)}</div>
  {:else if run.kind === "thinking"}
    {@const open = thoughts[i] ?? false}
    <button class="fold" aria-expanded={open} onclick={() => (thoughts[i] = !open)}>
      <span class="chevron" class:open>›</span>
      {run.ms === undefined ? "Thought" : `Thought for ${duration(run.ms)}`}
    </button>
    {#if open}<p class="thinking">{run.text}</p>{/if}
  {:else if run.kind === "note"}
    <p class="note-line" class:danger={run.note === "failed"}>{notes[run.note]}{run.text ? ` · ${run.text}` : ""}</p>
  {/if}
{/each}
