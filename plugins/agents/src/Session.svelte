<script lang="ts">
  // One session as a chat, from the agent's own session file (Claude Code,
  // Codex, pi), read as it grows and told into turns (chat/, from Isbell);
  // for other kinds, or until the file is there, what its terminal shows.
  // While it waits on the person, the question as the terminal shows it and
  // keys to answer; then a box that types into it.
  import { tick, untrack } from "svelte";
  import { modelName } from "./chat/tools.ts";
  import { entriesOf, readsRecord, turnsOf } from "./chat/turns.ts";
  import type { ChatTurn } from "./chat/types.ts";
  import Conversation, { type Pending } from "./Conversation.svelte";
  import { follow, type Follower } from "./follow";
  import { HerdrError, type Agent, type Herdr } from "./herdr";
  import { answerKeys, label, target, tidy } from "./model";
  import { kan } from "./client";
  import { sessionFiles } from "./session-file";
  import type { Stage } from "./steps";

  let { agent, api }: { agent: Agent; api: Herdr } = $props();

  const every = 1200;
  /** Turns shown at first; earlier ones come on asking. */
  const page = 40;
  const names: Record<string, string> = { claude: "Claude", codex: "Codex", pi: "pi" };

  // The parent shows a new Session for another agent ({#key}), so these
  // stay for the agent this one was made for.
  const first = untrack(() => agent);
  const name = target(first);
  /** Not known at once for an agent started here: herdr tells it later. */
  const kind = $derived(agent.agent);
  /** Follows the session file once the plugin's settings are read (they may
   * name Claude Code's other config folders); null when there is none to read. */
  let follower: Follower | null | undefined;
  /** The record's lines read so far, parsed. */
  const records: unknown[] = [];

  let turns = $state.raw<ChatTurn[]>([]);
  let shown = $state(page);
  let clipped = $state(false);
  /** No session file to read: the terminal instead. */
  let terminal = $state(!readsRecord(first.agent));
  let screen = $state("");
  let question = $state("");
  let pending = $state<Pending[]>([]);
  let draft = $state("");
  let error = $state("");
  let sending = $state(false);
  let scroller: HTMLElement | undefined = $state();
  let column: HTMLElement | undefined = $state();
  /** The end is out of sight. */
  let away = $state(false);
  let input: HTMLTextAreaElement | undefined = $state();

  const status = $derived(agent.agent_status);
  const visible = $derived(turns.slice(Math.max(0, turns.length - shown)));
  const model = $derived(turns.at(-1)?.model);
  /** herdr does not always see an agent working (pi's), so the record says
   * so too: the last turn has its question and no end, or a call running. */
  const working = $derived(status === "working" || (status !== "blocked" && unfinished(turns.at(-1))));

  const stage = $derived<Stage>(status === "blocked" ? "asking" : working ? "working" : "done");

  function unfinished(turn: ChatTurn | undefined): boolean {
    if (!turn) return false;
    const last = turn.items.at(-1);
    if (last?.kind === "tool") return !last.done;
    return !!turn.you && turn.took === undefined && !turn.items.some(i => i.kind === "text");
  }

  /** A read under way: reads do not overlap, or two would take the same
   * part of the file and the record would hold its lines twice. */
  let reading: Promise<void> | null = null;

  function read(): Promise<void> {
    reading ??= readOnce().finally(() => (reading = null));
    return reading;
  }

  /** What the follower follows, as herdr names it: an agent started here has
   * no kind or session until herdr knows them, and /clear or /resume starts
   * another session. */
  let followed: { kind?: string; session?: string } = {};

  async function readOnce() {
    try {
      const session = agent.agent_session?.value;
      if (kind !== followed.kind || session !== followed.session) {
        followed = { kind, session };
        follower = undefined;
        records.length = 0;
        turns = [];
        clipped = false;
      }
      if (follower === undefined) {
        const settings = (await kan.app.config().catch(() => null)) as
          { values?: { plugins?: { settings?: { agents?: { claude_dirs?: unknown } } } } } | null;
        const dirs = settings?.values?.plugins?.settings?.agents?.claude_dirs;
        const files = readsRecord(kind) ? sessionFiles(agent, Array.isArray(dirs) ? dirs.filter(d => typeof d === "string") : []) : [];
        follower = files.length ? follow(files) : null;
        terminal = !follower;
      }
      if (follower) {
        // Until the file is there (an agent may write it only once it is
        // asked something), the terminal; then the chat.
        const lines = await follower.read();
        terminal = lines === null;
        if (lines?.length) {
          for (const line of lines) {
            try { records.push(JSON.parse(line)); } catch { /* a part of a line, where reading began */ }
          }
          clipped = follower.clipped;
          const next = turnsOf(entriesOf(kind, records));
          turns = next;
          // What was sent is shown until the record has it.
          const asked = new Set(next.slice(-5).map(t => t.you?.text.trim()));
          pending = pending.filter(p => !asked.has(p.text.trim()));
        }
      }
      if (terminal) {
        screen = tidy(await api.read(name));
      }
      // The question on screen, while the agent waits on the person.
      question = agent.agent_status === "blocked" ? lastLines(tidy(await api.screen(name)), 24) : "";
      error = "";
    } catch (e) {
      error = message(e);
    }
  }

  const atEnd = (el: HTMLElement) => el.scrollHeight - el.scrollTop - el.clientHeight < 40;

  function toEnd() {
    if (scroller) scroller.scrollTop = scroller.scrollHeight;
  }

  // What comes in keeps the end in sight if it was. Asked before the page
  // changes, so steps opened by hand do not count as something coming in.
  $effect.pre(() => {
    void [turns, pending, screen, question, working];
    if (scroller && atEnd(scroller)) tick().then(toEnd);
  });

  $effect(() => {
    if (!scroller || !column) return;
    const el = scroller;
    const look = () => (away = !atEnd(el));
    let width = el.clientWidth;
    let height = el.clientHeight;
    // A panel made wider, text made larger or a longer draft keeps the end in
    // sight too. Such a change can scroll by itself first: not the person's.
    const scrolled = () => { if (el.clientWidth === width && el.clientHeight === height) look(); };
    const sizes = new ResizeObserver(() => {
      const resized = el.clientWidth !== width || el.clientHeight !== height;
      ({ clientWidth: width, clientHeight: height } = el);
      if (resized && !away) toEnd();
      look();
    });
    sizes.observe(el);
    sizes.observe(column);
    el.addEventListener("scroll", scrolled, { passive: true });
    return () => {
      sizes.disconnect();
      el.removeEventListener("scroll", scrolled);
    };
  });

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
      if (follower && !terminal) pending = [...pending, { text: prompt, at: Date.now() }];
      await tick();
      toEnd();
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
</script>

{#snippet asking()}
  <div class="asking">
    <div class="head"><span class="dot-warn"></span>{names[kind] ?? label(agent)} is asking</div>
    <pre>{question}</pre>
    <div class="keys">
      {#each answerKeys as k (k.key)}
        <button onclick={() => press(k.key)}>{k.label}</button>
      {/each}
    </div>
  </div>
{/snippet}

<div class="session">
  <div class="scroll" bind:this={scroller}>
    <div class="column" bind:this={column}>
      {#if terminal}
        <pre class="screen">{screen}</pre>
        {#if question}{@render asking()}{/if}
      {:else}
        {#if turns.length > shown}
          <div class="marker"><button class="earlier" onclick={() => (shown += page)}>Show earlier</button></div>
        {:else if clipped}
          <div class="marker">Earlier turns are further back in the session file</div>
        {/if}
        {#if !turns.length && !pending.length && !question}
          <p class="empty">Nothing said yet. Write below to start.</p>
        {/if}
        <Conversation turns={visible} {stage} asking={question ? asking : undefined} {pending} />
      {/if}
    </div>
  </div>

  <div class="composer">
    {#if away}<button class="latest" onclick={toEnd}>Latest ↓</button>{/if}
    <div class="column">
      {#if error}<p class="note error">{error}</p>{/if}
      <textarea bind:this={input} bind:value={draft} onkeydown={keydown} rows="2"
        placeholder={`Message ${label(agent)}`}></textarea>
      <div class="actions">
        {#if model}<span class="model">{modelName(model)}</span>{/if}
        <span class="hint">↩ send · ⇧↩ new line</span>
        <button class="send" onclick={send} disabled={sending || !draft.trim()}>Send</button>
      </div>
    </div>
  </div>
</div>
