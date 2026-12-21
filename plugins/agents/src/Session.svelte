<script lang="ts">
  // One session as a chat, from the agent's own session file (Claude Code,
  // Codex, pi), read as it grows and told into turns (chat/, from Isbell);
  // for other kinds, or until the file is there, what its terminal shows.
  // Below, the composer, which writes to it and stops it; while it waits on
  // the person, what it asks in the composer's place.
  import { tick, untrack } from "svelte";
  import { answer, readPrompt, type Reply } from "./ask/answer.ts";
  import { openAsk } from "./ask/claude-ask.ts";
  import { openMenu } from "./ask/menu.ts";
  import Asking from "./Asking.svelte";
  import { contextOf, type Context } from "./chat/context.ts";
  import { readFooter, stepOnce, type Footer } from "./chat/footer.ts";
  import { unrecorded, type Sent } from "./chat/sent.ts";
  import { isCommand, routeSlash } from "./chat/slash.ts";
  import { entriesOf, readsRecord, turnsOf } from "./chat/turns.ts";
  import type { ChatTurn } from "./chat/types.ts";
  import Composer from "./Composer.svelte";
  import Conversation from "./Conversation.svelte";
  import { follow, type Follower } from "./follow";
  import { HerdrError, type Agent, type Herdr } from "./herdr";
  import { label, target, tidy } from "./model";
  import { kan } from "./client";
  import { sessionFiles } from "./session-file";
  import { interrupted, unfinished, type Progress, type Stage } from "./steps";

  let { agent, api, onprogress }: {
    agent: Agent;
    api: Herdr;
    /** Told where its last turn is, for the bar. */
    onprogress: (progress: Progress) => void;
  } = $props();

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
  /** What its terminal shows while it waits on the person. */
  let question = $state("");
  /** An answer is being sent: the card stays as it was meanwhile. */
  let answering = $state(false);
  /** Rises as an answer begins and ends: a screen read before is of no use after. */
  let moves = 0;
  /** How it was just answered: herdr may still say it waits, or is done, with
   * no question on screen. */
  let answered = $state.raw<{ by: Reply["kind"] } | null>(null);
  /** What was written and not sent, kept for each session. */
  const kept = `agents.draft.${untrack(() => name)}`;
  let draft = $state(load());
  /** What it shows under its input box: the last seen, while a menu hides it. */
  let footer = $state.raw<Footer>();
  let stepping = $state(false);
  let context = $state.raw<Context>();
  /** This view is gone, and sends no more keys. */
  let left = false;
  let sent = $state.raw<Sent[]>([]);
  /** Reading the session went wrong; the next read that goes well clears it. */
  let unread = $state("");
  /** What was last done to the agent was refused: it stays until something
   * else is done, or the question that refused it is answered. */
  let refused = $state("");
  let scroller: HTMLElement | undefined = $state();
  let column: HTMLElement | undefined = $state();
  /** The end is out of sight. */
  let away = $state(false);

  const status = $derived(agent.agent_status);
  const visible = $derived(turns.slice(Math.max(0, turns.length - shown)));
  const last = $derived(turns.at(-1));
  const ask = $derived(openAsk(turns));
  const piContext = $derived<Context | undefined>(footer?.context?.used === undefined ? undefined : { share: footer.context.used });
  /** What it asks. herdr does not always see that it waits (past the first of
   * Claude Code's questions), so an open question in the record counts too,
   * once it is on screen; so does a menu it has open. */
  const prompt = $derived.by(() => {
    const read = question ? readPrompt(question, ask) : undefined;
    if (read?.kind !== "raw" || (openMenu(question) && !ask)) return read;
    return answered || status !== "blocked" ? undefined : read;
  });
  const stage = $derived<Stage>(
    prompt || (status === "blocked" && !answered) ? "asking" : status === "working" || unfinished(last) || (answered && answered.by !== "cancel") ? "working" : "done",
  );
  const pending = $derived(unrecorded(sent, turns));

  $effect(() => {
    onprogress({
      stage,
      // What was just sent begins a turn before the record has it; one taken
      // up again after its end does not say when.
      since: pending.find(p => !p.queued)?.at ?? (last?.took === undefined ? last?.at || undefined : undefined),
      over: last?.ended,
      stopped: interrupted(last),
    });
  });

  $effect(() => {
    if (!answered) return;
    const timer = setTimeout(() => (answered = null), 4000);
    return () => clearTimeout(timer);
  });

  $effect(() => () => { left = true; });

  function load(): string {
    try { return localStorage.getItem(kept) ?? ""; } catch { return ""; }
  }

  $effect(() => {
    try {
      if (draft) localStorage.setItem(kept, draft);
      else localStorage.removeItem(kept);
    } catch { /* not kept */ }
  });

  let asked = false;
  $effect(() => {
    if (asked && stage !== "asking") refused = "";
    asked = stage === "asking";
  });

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
        footer = undefined;
        context = undefined;
      }
      if (follower === undefined) {
        const settings = (await kan.app.config().catch(() => null)) as
          { path?: string; values?: { plugins?: { settings?: { agents?: { claude_dirs?: unknown } } } } } | null;
        const dirs = settings?.values?.plugins?.settings?.agents?.claude_dirs;
        const files = readsRecord(kind) ? sessionFiles(agent, Array.isArray(dirs) ? dirs.filter(d => typeof d === "string") : [], settings?.path) : [];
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
          turns = turnsOf(entriesOf(kind, records));
          context = contextOf(kind, records);
        }
      }
      if (terminal) {
        screen = tidy(await api.read(name));
      }
      // The question on screen, while the agent waits on the person.
      const move = moves;
      const now = await api.screen(name);
      if (!answering && !stepping && move === moves) {
        question = agent.agent_status === "blocked" || openAsk(turns) || openMenu(now) ? now : "";
        footer = readFooter(kind, now) ?? footer;
      }
      unread = "";
    } catch (e) {
      unread = message(e);
    }
  }

  const atEnd = (el: HTMLElement) => el.scrollHeight - el.scrollTop - el.clientHeight < 40;

  function toEnd() {
    if (scroller) scroller.scrollTop = scroller.scrollHeight;
  }

  // What comes in keeps the end in sight if it was. Asked before the page
  // changes, so steps opened by hand do not count as something coming in.
  $effect.pre(() => {
    void [turns, pending, screen, stage];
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

  function message(e: unknown): string {
    if (e instanceof HerdrError && e.code === "agent_blocked") return "It is waiting on you: answer it first.";
    return e instanceof Error ? e.message : String(e);
  }

  /** Do something to the agent; whether it was taken. */
  async function act(does: () => Promise<unknown>): Promise<boolean> {
    refused = "";
    try {
      await does();
      setTimeout(read, 300);
      return true;
    } catch (e) {
      refused = message(e);
      return false;
    }
  }

  async function send(text: string): Promise<boolean> {
    const after = turns.at(-1)?.id ?? null;
    const queued = stage === "working";
    const route = routeSlash(kind, text);
    if ("missing" in route) {
      refused = `Write the ${route.missing} after ${text.trim()}.`;
      return false;
    }
    const taken = await act(async () => {
      const now = await api.screen(name);
      if (openMenu(now)) {
        question = now;
        throw new Error("It has a menu open: answer or leave it first.");
      }
      await api.prompt(name, route.send);
    });
    if (!taken) return false;
    // A command may never be in the record.
    if (follower && !terminal && !isCommand(text)) sent = [...pending, { text, at: Date.now(), after, queued }];
    await tick();
    toEnd();
    return true;
  }

  const pause = (ms: number) => new Promise<void>(done => setTimeout(done, ms));

  /** Answer the question shown, then wait for the screen to move on. */
  async function reply(given: Reply) {
    const [shownPrompt, asks] = [prompt, ask];
    if (!shownPrompt || answering) return;
    answering = true;
    moves++;
    refused = "";
    try {
      const io = { read: () => api.screen(name), send: (keys: string[]) => api.sendKeys(name, keys), pause, live: () => !left };
      const outcome = await answer(io, shownPrompt, given, asks);
      if (outcome === "changed") refused = "It asks something else by now: look again.";
      if (outcome === "stuck") refused = "The answer did not go through: finish it with Show terminal.";
      let now = "";
      for (let tries = 0; tries < 4 && !left; tries++) {
        await pause(300);
        now = await api.screen(name);
        if (readPrompt(now, asks)?.fingerprint !== shownPrompt.fingerprint) break;
      }
      answered = outcome === "sent" ? { by: given.kind } : null;
      question = now;
    } catch (e) {
      refused = message(e);
    } finally {
      answering = false;
      moves++;
    }
    read();
  }

  /** Its own Shift+Tab: the next mode, or pi's next thinking level. */
  async function step() {
    if (stepping || stage !== "done" || !footer) return;
    stepping = true;
    refused = "";
    try {
      const io = { read: () => api.screen(name), press: () => api.sendKeys(name, ["shift+tab"]), pause: () => pause(150), live: () => !left };
      const stepped = await stepOnce(io, kind);
      footer = stepped.footer ?? footer;
      if (stepped.end === "stuck") refused = "It did not switch. Try again, or look at its terminal.";
    } catch (e) {
      refused = message(e);
    } finally {
      stepping = false;
      moves++;
    }
  }

  const press = (key: string) => act(() => api.sendKeys(name, [key]));
</script>

<div class="session">
  <div class="scroll" bind:this={scroller}>
    <div class="column" bind:this={column}>
      {#if terminal}
        <pre class="screen">{screen}</pre>
      {:else}
        {#if turns.length > shown}
          <div class="marker"><button class="earlier" onclick={() => (shown += page)}>Show earlier</button></div>
        {:else if clipped}
          <div class="marker">Earlier turns are further back in the session file</div>
        {/if}
        {#if !turns.length && !pending.length && !prompt}
          <p class="empty">Nothing said yet. Write below to start.</p>
        {/if}
        <Conversation turns={visible} {stage} {pending} />
      {/if}
    </div>
  </div>

  <div class="composer">
    {#if away}<button class="latest" onclick={toEnd}>Latest ↓</button>{/if}
    <div class="column">
      {#if prompt}
        <Asking who={names[kind] ?? label(agent)} {prompt} {ask} screen={lastLines(tidy(question), 24)} busy={answering}
          note={refused || unread} keys={!draft} onreply={reply} onkey={press} />
      {/if}
      <div hidden={!!prompt}>
        <Composer name={label(agent)} {kind} {footer} model={last?.model} context={kind === "pi" ? piContext : context} {stepping}
          stage={prompt ? "asking" : stage} note={refused || unread} bind:draft onsend={send} onstep={step}
          onstop={async () => { await press("esc"); }} />
      </div>
    </div>
  </div>
</div>
