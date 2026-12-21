<script lang="ts">
  // What the agent asks, in the composer's place: its options to click or
  // press by number, a row for an answer of one's own, or, where the screen
  // is no menu known here, the screen itself and keys.
  import { untrack } from "svelte";
  import { asked, type Reply } from "./ask/answer.ts";
  import type { ClaudeAsk } from "./ask/claude-ask.ts";
  import type { TerminalPrompt, TerminalPromptMultiOption } from "./ask/terminal-prompt.ts";
  import { keysFor, openMenu } from "./ask/menu.ts";

  let { who, prompt, ask, screen, busy, note, keys, onreply, onkey }: {
    who: string;
    prompt: TerminalPrompt;
    /** Claude Code's question, by its record. */
    ask?: ClaudeAsk;
    screen: string;
    /** An answer is being sent. */
    busy: boolean;
    note: string;
    /** Whether number keys answer at once: not when the person was writing. */
    keys: boolean;
    onreply: (reply: Reply) => void;
    onkey: (key: string) => void;
  } = $props();

  let card: HTMLElement | undefined = $state();
  let lines: HTMLElement | undefined = $state();
  let input: HTMLInputElement | undefined = $state();
  let terminal = $state(false);
  /** What is checked and written here, for the question it was for. */
  let mine = $state.raw<{ of: string; checked?: Set<number>; words?: string }>({ of: "" });

  const { title, detail } = $derived(asked(prompt, ask));
  const raw = $derived(terminal || prompt.kind === "raw");
  const shown = $derived(prompt.kind === "raw" ? prompt.excerpt : screen);
  const own = $derived(mine.of === prompt.fingerprint ? mine : { of: prompt.fingerprint });
  const options = $derived(prompt.kind === "raw" ? [] : prompt.options);
  const multiple = $derived(prompt.kind === "multiselect");
  const checked = $derived(own.checked ?? new Set(prompt.kind === "multiselect" ? prompt.options.filter(o => o.checked).map(o => o.number) : []));
  const words = $derived(own.words ?? options.find(o => o.writeIn)?.typed ?? "");
  const ready = $derived(!busy && (checked.size > 0 || !!words.trim()));

  // Only from the composer it replaces: number keys typed elsewhere (the
  // switcher's search) are not answers.
  $effect(() => {
    void prompt.fingerprint;
    const at = document.activeElement;
    const free = at === document.body || !!card?.closest(".composer")?.contains(at);
    if (free && untrack(() => keys)) card?.focus();
  });

  // The row its cursor is on stays in sight.
  $effect(() => {
    void shown;
    if (raw) lines?.querySelector(".cursor")?.scrollIntoView({ block: "nearest" });
  });

  function toggle(n: number) {
    const next = new Set(checked);
    if (!next.delete(n)) next.add(n);
    mine = { ...own, checked: next };
  }

  function choose(option: TerminalPromptMultiOption) {
    if (busy) return;
    if (option.writeIn) input?.focus();
    else if (multiple && option.checked === undefined) terminal = true;
    else if (multiple) toggle(option.number);
    else onreply({ kind: "pick", n: option.number });
  }

  function submit() {
    if (multiple && ready) onreply({ kind: "check", want: checked, words: words.trim() });
    else if (!multiple && !busy && words.trim()) onreply({ kind: "words", words: words.trim() });
  }

  function keydown(event: KeyboardEvent) {
    if (event.isComposing || event.metaKey || event.ctrlKey || event.altKey || raw) return;
    const writing = event.target === input;
    if (event.key === "Escape") {
      event.preventDefault();
      if (writing) card?.focus();
      else if (prompt.canCancel && !busy) onreply({ kind: "cancel" });
    } else if (event.key === "Enter" && (writing || event.target === card)) {
      event.preventDefault();
      submit();
    } else if (!writing && /^[1-9]$/.test(event.key)) {
      const option = options.find(o => o.number === Number(event.key));
      if (!option) return;
      event.preventDefault();
      choose(option);
    }
  }
</script>

<!-- svelte-ignore a11y_no_noninteractive_element_interactions, a11y_no_noninteractive_tabindex -->
<section class="ask" bind:this={card} tabindex="-1" onkeydown={keydown} aria-label="{who} is asking">
  {#if raw}
    <h3>{openMenu(shown) ? `${who} has a menu open` : `${who} is asking`}</h3>
    <!-- Columns set wide apart for a terminal, closer. -->
    <div class="lines" bind:this={lines}>
      {#each shown.split("\n") as line, i (i)}
        <div class:cursor={/^\s*[❯›→]\s/.test(line)}>{line.replace(/(\S) {3,}/g, "$1  ") || " "}</div>
      {/each}
    </div>
    <div class="keys">
      {#each keysFor(shown) as k (k.key)}
        <button onclick={() => onkey(k.key)}>{k.label}</button>
      {/each}
    </div>
  {:else}
    <h3>{title || `${who} is asking`}</h3>
    <div class="body">
      {#if detail}<pre>{detail}</pre>{/if}
      {#each options as option (option.number)}
        {@const on = multiple && checked.has(option.number)}
        {#if option.writeIn}
          <label class="option own">
            <kbd>{option.number}</kbd>
            <input bind:this={input} value={words} disabled={busy} placeholder={option.typed ? "Type something else" : option.label}
              oninput={e => (mine = { ...own, words: e.currentTarget.value })} />
            {#if !multiple && words.trim()}<button class="send" onclick={submit} disabled={busy}>Send</button>{/if}
          </label>
        {:else}
          <button class="option" class:on disabled={busy} aria-pressed={multiple ? on : undefined} onclick={() => choose(option)}>
            <kbd>{on ? "✓" : option.number}</kbd>
            <span>{option.label}{#if option.description}<small>{option.description}</small>{/if}</span>
          </button>
        {/if}
      {/each}
    </div>
  {/if}
  {#if note}<p class="note error" role="alert">{note}</p>{/if}
  {#if prompt.kind !== "raw"}
    <div class="foot">
      {#if !raw}
        {#if prompt.canGoBack}<button disabled={busy} onclick={() => onreply({ kind: "back" })}>Back</button>{/if}
        {#if prompt.canCancel}<button disabled={busy} title="Esc" onclick={() => onreply({ kind: "cancel" })}>Cancel</button>{/if}
      {/if}
      <button onclick={() => (terminal = !terminal)}>{terminal ? "Show options" : "Show terminal"}</button>
      {#if multiple && !raw}<button class="send" disabled={!ready} onclick={submit}>Submit</button>{/if}
    </div>
  {/if}
</section>
