<script lang="ts">
  // One session as a chat, from the agent's own session file (Claude Code,
  // Codex, pi), read as it grows; for other kinds, or before the file
  // exists, what its terminal shows. While it waits on the person, the
  // question as the terminal shows it and keys to answer; then a box that
  // types into it.
  import { tick, untrack } from "svelte";
  import { follow } from "./follow";
  import { HerdrError, type Agent, type Herdr } from "./herdr";
  import { markdown } from "./markdown";
  import { answerKeys, label, target, tidy } from "./model";
  import { blocks, busy, parser, sessionFile, type Item } from "./transcript";

  let { agent, api }: { agent: Agent; api: Herdr } = $props();

  const every = 1200;
  /** Items shown at first; earlier ones come on asking. */
  const page = 150;

  // The parent shows a new Session for another agent ({#key}), so these
  // stay for the agent this one was made for.
  const first = untrack(() => agent);
  const name = target(first);
  const file = sessionFile(first);
  const parse = file ? parser(first.agent) : null;
  const follower = file && parse ? follow(file) : null;

  let items = $state.raw<Item[]>([]);
  let shown = $state(page);
  let clipped = $state(false);
  /** No session file to read: the terminal instead. */
  let terminal = $state(!follower);
  let screen = $state("");
  let question = $state("");
  let draft = $state("");
  let error = $state("");
  let sending = $state(false);
  let scroller: HTMLElement | undefined = $state();
  let input: HTMLTextAreaElement | undefined = $state();
  let pinned = true;

  const status = $derived(agent.agent_status);
  const visible = $derived(blocks(items.slice(Math.max(0, items.length - shown))));

  async function read() {
    try {
      if (follower) {
        // Until the file is there (an agent may write it only once it is
        // asked something), the terminal; then the chat.
        const lines = await follower.read();
        terminal = lines === null;
        if (lines?.length) {
          lines.forEach(line => parse!.push(line));
          clipped = follower.clipped;
          await show(() => (items = parse!.items.map(item => ({ ...item }))));
        }
      }
      if (terminal) {
        const next = tidy(await api.read(name));
        if (next !== screen) await show(() => (screen = next));
      }
      // The question on screen, while the agent waits on the person.
      question = agent.agent_status === "blocked" ? lastLines(tidy(await api.screen(name)), 24) : "";
      error = "";
    } catch (e) {
      error = message(e);
    }
  }

  /** Change what is shown, staying at the bottom if the person was there. */
  async function show(change: () => void) {
    pinned = !scroller || scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 40;
    change();
    await tick();
    if (pinned && scroller) scroller.scrollTop = scroller.scrollHeight;
  }

  function lastLines(text: string, n: number): string {
    return text.split("\n").slice(-n).join("\n").replace(/^\n+/, "");
  }

  $effect(() => {
    let timer = 0;
    const start = () => {
      clearInterval(timer);
      if (document.visibilityState !== "visible") return;
      read();
      timer = setInterval(read, every);
    };
    start();
    // Once even while hidden, so the page is not empty when first shown.
    if (document.visibilityState !== "visible") read();
    document.addEventListener("visibilitychange", start);
    return () => {
      clearInterval(timer);
      document.removeEventListener("visibilitychange", start);
    };
  });

  $effect(() => { input?.focus(); });

  function message(e: unknown): string {
    if (e instanceof HerdrError && e.code === "agent_blocked") return "It is waiting on you: answer it above first.";
    return e instanceof Error ? e.message : String(e);
  }

  async function send() {
    const prompt = draft.trim();
    if (!prompt || sending) return;
    sending = true;
    error = "";
    try {
      await api.prompt(name, prompt);
      draft = "";
      if (scroller) scroller.scrollTop = scroller.scrollHeight;
      setTimeout(read, 300);
    } catch (e) {
      error = message(e);
    } finally {
      sending = false;
      input?.focus();
    }
  }

  async function press(key: string) {
    error = "";
    try {
      await api.sendKeys(name, [key]);
      setTimeout(read, 300);
    } catch (e) {
      error = message(e);
    }
  }

  function keydown(event: KeyboardEvent) {
    if (event.isComposing || event.key !== "Enter" || event.shiftKey) return;
    event.preventDefault();
    send();
  }

  /** A long tool output, cut for showing. */
  function cut(text: string | undefined): string {
    if (!text) return "";
    return text.length > 6000 ? text.slice(0, 6000) + "\n…" : text;
  }
</script>

{#snippet tool(item: Item & { kind: "tool" })}
  <details class="tool" class:error={item.error}>
    <summary><span class="name">{item.name}</span> <span class="detail">{item.detail}</span></summary>
    {#if item.output}<pre>{cut(item.output)}</pre>{/if}
  </details>
{/snippet}

<div class="session">
  <div class="scroll" bind:this={scroller}>
    {#if terminal}
      <pre class="screen">{screen}</pre>
    {:else}
      {#if items.length > shown || clipped}
        <div class="earlier">
          {#if items.length > shown}
            <button class="plain" onclick={() => (shown += page)}>Show earlier</button>
          {:else}
            <span>Earlier messages are in the session file.</span>
          {/if}
        </div>
      {/if}
      {#if items.length === 0}
        <p class="note">Nothing said yet. Write below to start.</p>
      {/if}
      {#each visible as block, i (i)}
        {#if block.kind === "steps"}
          <details class="steps">
            <summary>{block.tools.length} steps <span class="detail">· {[...new Set(block.tools.map(t => t.name))].join(", ")}</span>
              {#if block.tools.some(t => t.error)}<span class="failed">· some failed</span>{/if}</summary>
            {#each block.tools as item, j (j)}
              {@render tool(item)}
            {/each}
          </details>
        {:else}
        {@const item = block.item}
        {#if item.kind === "user"}
          <div class="user"><div class="bubble">{item.text}</div></div>
        {:else if item.kind === "assistant"}
          <div class="assistant md">{@html markdown(item.text)}</div>
        {:else if item.kind === "tool"}
          {@render tool(item)}
        {:else}
          <div class="noteline">{item.text}</div>
        {/if}
        {/if}
      {/each}
      {#if status === "working" || (status !== "blocked" && busy(items))}
        <div class="working"><span class="dot working"></span> {label(agent)} is working…</div>
      {/if}
    {/if}
  </div>

  {#if question}
    <div class="question">
      <div class="head">Waiting on you</div>
      <pre>{question}</pre>
      <div class="keys">
        {#each answerKeys as k (k.key)}
          <button onclick={() => press(k.key)}>{k.label}</button>
        {/each}
      </div>
    </div>
  {/if}

  {#if error}<p class="note error">{error}</p>{/if}

  <div class="composer">
    <textarea bind:this={input} bind:value={draft} onkeydown={keydown} rows="2"
      placeholder={`Message ${label(agent)}`}></textarea>
    <div class="actions">
      <span class="hint">↩ send · ⇧↩ new line</span>
      <button class="send" onclick={send} disabled={sending || !draft.trim()}>Send</button>
    </div>
  </div>
</div>
