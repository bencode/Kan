// An answer given on the card, sent as keys: to Claude Code's questions a step
// at a time, as the screen takes them (claude-ask.ts), to other menus as they
// are drawn (terminal-prompt.ts). The screen is read again first, so no key
// goes to a question the person has not seen.
import { type ClaudeAsk, type ClaudeGoal, claudePrompt, driveClaude, squash, SUBMIT, typing } from "./claude-ask.ts";
import { keepsForAll, openMenu } from "./menu.ts";
import {
  answerKeySteps, multiSelectKeySteps, parseTerminalPrompt, type TerminalPrompt,
} from "./terminal-prompt.ts";

export type Reply =
  | { kind: "pick"; n: number }
  | { kind: "check"; want: ReadonlySet<number>; words: string }
  | { kind: "words"; words: string }
  | { kind: "back" }
  | { kind: "cancel" };

export type Io = {
  read: () => Promise<string>;
  send: (keys: string[]) => Promise<unknown>;
  pause: (ms: number) => Promise<void>;
  /** The card is still up. */
  live: () => boolean;
};

/** Sent; not sent, as the question is another one by now; or left halfway,
 * the screen not being as expected; or the card gone meanwhile. */
export type Outcome = "sent" | "changed" | "stuck" | "gone";

export function readPrompt(screen: string, ask: ClaudeAsk | undefined): TerminalPrompt | undefined {
  if (ask) return claudePrompt(screen, ask);
  const read = parseTerminalPrompt(screen);
  const menu = openMenu(screen);
  if (!menu || (read?.kind !== "raw" && !keepsForAll(menu))) return read;
  return { kind: "raw", excerpt: menu, canCancel: true, fingerprint: `raw\0${menu}` };
}

/** Without the rules drawn between parts, or the margin all lines have. */
function unframed(lines: string[]): string[] {
  const kept = lines.filter(line => !/^\s*[╌┄┈─━═]{8,}\s*$/.test(line));
  const margin = Math.min(...kept.filter(line => line.trim()).map(line => line.search(/\S/)));
  return kept.map(line => line.slice(margin));
}

/** What is asked, and what there is to know first (a command, a reason). */
export function asked(prompt: TerminalPrompt, ask: ClaudeAsk | undefined): { title: string; detail: string } {
  if (prompt.kind === "raw") return { title: "", detail: prompt.excerpt };
  if (prompt.heading === SUBMIT) return { title: SUBMIT, detail: prompt.body };
  if (ask) return { title: prompt.body, detail: "" };
  const lines = unframed(prompt.body.split("\n"));
  // Claude Code asks last, Codex first; between them, a command or a reason.
  const ends = lines.flatMap((line, i) => (line.trim() ? [i] : []));
  const at = [ends.at(-1), ends[0]].find(i => i !== undefined && /[?？]\s*$/.test(lines[i])) ?? -1;
  if (at < 0) return { title: "", detail: lines.join("\n") };
  const detail = lines.filter((_, i) => i !== at).join("\n").replace(/\n{3,}/g, "\n\n");
  return { title: lines[at].trim(), detail: detail.replace(/^(\s*\n)+/, "").trimEnd() };
}

export async function answer(io: Io, shown: TerminalPrompt, reply: Reply, ask: ClaudeAsk | undefined): Promise<Outcome> {
  const now = readPrompt(await io.read(), ask);
  if (!io.live()) return "gone";
  if (now?.fingerprint !== shown.fingerprint) return "changed";
  if (reply.kind === "cancel") {
    await io.send(["esc"]);
    return "sent";
  }
  if (ask) {
    const goal = goalOf(now, reply);
    return goal ? driveClaude({ ...io, pause: () => io.pause(120) }, goal) : "stuck";
  }
  if (reply.kind === "words") return write(io, now, reply.words);
  const keys = keysOf(now, reply);
  return keys ? press(io, keys) : "stuck";
}

async function press(io: Io, keys: string[]): Promise<Outcome> {
  for (const [i, key] of keys.entries()) {
    if (i) await io.pause(40);
    if (!io.live()) return "gone";
    await io.send([key]);
  }
  return "sent";
}

/** Words of one's own go into the menu's row for them all at once, and Enter
 * only when the screen shows them whole. */
async function write(io: Io, prompt: TerminalPrompt, words: string): Promise<Outcome> {
  const own = (p: TerminalPrompt | undefined) => (p?.kind === "menu" ? p.options.findIndex(o => o.writeIn) : -1);
  const at = own(prompt);
  if (prompt.kind !== "menu" || at < 0) return "stuck";
  const moves = answerKeySteps(prompt.selectedIndex, at).slice(0, -1);
  const moved = await press(io, [...moves, ...(prompt.options[at].typed ? ["ctrl+u"] : [])]);
  if (moved !== "sent") return moved;
  await io.pause(40);
  await io.send(typing(words));
  for (let tries = 0; tries < 20; tries++) {
    await io.pause(150);
    if (!io.live()) return "gone";
    const seen = parseTerminalPrompt(await io.read());
    const typed = seen?.kind === "menu" ? seen.options[own(seen)]?.typed : undefined;
    if (squash(typed ?? "") === squash(words)) {
      await io.send(["enter"]);
      return "sent";
    }
  }
  return "stuck";
}

function goalOf(prompt: TerminalPrompt, reply: Reply): ClaudeGoal | undefined {
  if (prompt.kind === "raw") return undefined;
  const row = prompt.options.find(o => o.writeIn)?.number;
  const writeIn = row ? { writeIn: row } : {};
  if (reply.kind === "pick") return { kind: "pick", n: reply.n, ...writeIn };
  if (reply.kind === "words") return { kind: "writeIn", typed: reply.words, ...writeIn };
  if (reply.kind === "back") return { kind: "back", ...writeIn };
  if (reply.kind !== "check") return undefined;
  const options = prompt.options.filter(o => !o.writeIn).length;
  return { kind: "multi", options, want: reply.want, ...(reply.words ? { typed: reply.words } : {}), ...writeIn };
}

function keysOf(prompt: TerminalPrompt, reply: Reply): string[] | undefined {
  if (prompt.kind === "multiselect") {
    return reply.kind === "check" ? multiSelectKeySteps(prompt.selectedIndex, prompt.options, reply.want) : undefined;
  }
  if (prompt.kind === "raw" || reply.kind !== "pick") return undefined;
  const at = prompt.options.findIndex(o => o.number === reply.n);
  return at < 0 ? undefined : answerKeySteps(prompt.selectedIndex, at);
}
