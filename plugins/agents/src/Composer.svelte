<script lang="ts">
  // Writing to the agent: Return sends. While it works and nothing is
  // written, the button stops it, as Escape does. Under the box, its mode, to
  // switch as Shift+Tab does, its model, and how much of its context is used;
  // over it, its commands, once a slash is typed.
  import type { Context } from "./chat/context.ts";
  import type { Footer, Mode } from "./chat/footer.ts";
  import { chosen, slashItems, type SlashCommand } from "./chat/slash.ts";
  import { modelName } from "./chat/tools.ts";
  import type { Stage } from "./steps";

  let { name, kind, footer, model, context, stepping, stage, note, draft = $bindable(), onsend, onstep, onstop }: {
    name: string;
    kind: string;
    footer?: Footer;
    /** By its record, for an agent that does not show it. */
    model?: string;
    context?: Context;
    /** Its mode is being switched. */
    stepping: boolean;
    stage: Stage;
    /** What went wrong, over the box. */
    note: string;
    draft: string;
    /** Whether it was taken: the words stay if not. */
    onsend: (text: string) => Promise<boolean>;
    onstep: () => void;
    onstop: () => Promise<void>;
  } = $props();

  let sending = $state(false);
  let stopping = $state(false);
  let input: HTMLTextAreaElement | undefined = $state();

  const working = $derived(stage === "working");
  const asking = $derived(stage === "asking");

  const modes: Record<Mode, string> = { auto: "Auto", normal: "Default", edits: "Accept edits", plan: "Plan", bypass: "Bypass permissions" };
  const mode = $derived(footer?.mode && (kind === "claude" && footer.mode === "normal" ? "Manual" : modes[footer.mode]));
  const running = $derived([modelName(footer?.model ?? model ?? ""), footer?.effort].filter(Boolean).join(" · "));
  const used = $derived(
    context?.share !== undefined ? `${Math.round(context.share)}% used`
      : context?.tokens ? `${Math.round(context.tokens / 1000)}k used` : "",
  );

  /** The commands offered, for these words: the row moved to, or put away. */
  let menu = $state.raw({ of: "", at: 0, moved: false, away: false });
  const here = $derived(menu.of === draft ? menu : { of: draft, at: 0, moved: false, away: false });
  const offered = $derived(here.away ? [] : slashItems(kind, draft));

  function choose(command: SlashCommand) {
    draft = chosen(command);
    menu = { of: draft, at: 0, moved: false, away: true };
    input?.focus();
  }

  /** Keys the list of commands takes while it shows; whether it took this one. */
  function inMenu(event: KeyboardEvent): boolean {
    const command = offered[here.at];
    if (!command || event.shiftKey || event.metaKey || event.ctrlKey || event.altKey) return false;
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      const by = event.key === "ArrowDown" ? 1 : offered.length - 1;
      menu = { ...here, at: (here.at + by) % offered.length, moved: true };
    } else if (event.key === "Tab") choose(command);
    else if (event.key === "Escape") menu = { ...here, away: true };
    // A command written in full goes as it is, as does one not listed.
    else if (event.key === "Enter" && (here.moved || (command.name !== draft && command.name.startsWith(draft)))) choose(command);
    else return false;
    return true;
  }

  // At first, and back from a question, which takes its place; not from what
  // the person is writing in elsewhere.
  $effect(() => { if (!asking && document.activeElement === document.body) input?.focus(); });
  $effect(() => { if (!working) stopping = false; });

  async function send() {
    const text = draft.trim();
    if (!text || sending) return;
    sending = true;
    if (await onsend(text)) draft = "";
    sending = false;
    input?.focus();
  }

  /** Once at a time, and not again until it is seen to stop or a while has
   * passed: Escape on an agent at rest means something else (in Claude Code,
   * twice goes back in the conversation). */
  async function stop() {
    if (!working || stopping) return;
    stopping = true;
    await onstop();
    setTimeout(() => (stopping = false), 4000);
    input?.focus();
  }

  function keydown(event: KeyboardEvent) {
    if (event.isComposing) return;
    if (inMenu(event)) {
      event.preventDefault();
    } else if (event.key === "Tab" && event.shiftKey && (footer?.mode || footer?.effort)) {
      event.preventDefault();
      onstep();
    } else if (event.key === "Escape" && working) {
      event.preventDefault();
      stop();
    } else if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault();
      send();
    }
  }
</script>

{#if note}<p class="note error" role="alert">{note}</p>{/if}
<div class="box">
  {#if offered.length}
    <div class="commands" role="listbox" aria-label="Commands">
      {#each offered as command, i (command.name)}
        <button role="option" tabindex="-1" aria-selected={i === here.at} onmousedown={e => e.preventDefault()} onclick={() => choose(command)}>
          <code>{command.name}{#if command.args}&nbsp;<i>{command.args}</i>{/if}</code><span>{command.hint}</span>
        </button>
      {/each}
    </div>
  {/if}
  <textarea bind:this={input} bind:value={draft} onkeydown={keydown} rows="1"
    placeholder={working ? "Add something for it to read next" : `Message ${name}`}></textarea>
  <div class="tools">
    {#if mode}
      <button class="mode" class:plan={footer?.mode === "plan"} class:edits={footer?.mode === "edits"} class:bypass={footer?.mode === "bypass"}
        disabled={stage !== "done" || stepping} onclick={onstep} title="Switch mode (Shift+Tab)">{mode}</button>
      {#if running}<span class="model">{running}</span>{/if}
    {:else if footer?.effort}
      <button class="mode model" disabled={stage !== "done" || stepping} onclick={onstep} title="Next thinking level (Shift+Tab)">{running}</button>
    {:else if running}<span class="model">{running}</span>{/if}
    {#if used}<span class="used" class:full={(context?.share ?? 0) > 70} title="Context in use">{used}</span>{/if}
    {#if working && !draft.trim()}
      <button class="go" onclick={stop} disabled={stopping} title="Stop (Esc)" aria-label="Stop">
        <svg viewBox="0 0 16 16" width="14" height="14"><rect x="3.5" y="3.5" width="9" height="9" rx="1.5" fill="currentColor" /></svg>
      </button>
    {:else}
      <button class="go" onclick={send} disabled={sending || !draft.trim()} title="Send (Return; Shift+Return for a new line)" aria-label="Send">
        <svg viewBox="0 0 16 16" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M8 13V3.5M3.8 7.5 8 3.3l4.2 4.2" /></svg>
      </button>
    {/if}
  </div>
</div>
