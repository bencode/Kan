// A turn told in two parts: what the agent did on the way, which folds to a
// line, and its answer. No I/O here, so it is tested on its own
// (test/steps.test.ts).
import type { ChatItem, ChatTurn, ToolItem } from "./chat/types.ts";
import { duration } from "./time.ts";

export type Changed = { path: string; add: number; del: number };

/** Whether the turn goes on, waits on the person, or is over. */
export type Stage = "working" | "asking" | "done";

/** Where the shown session's last turn is, for the bar: since when it goes on,
 * or when it was over, if the record says, and whether it was cut short. */
export type Progress = { stage: Stage; since?: number; over?: number; stopped?: boolean };

export function interrupted(turn: ChatTurn | undefined): boolean {
  const last = turn?.items.at(-1);
  return last?.kind === "note" && last.note === "interrupted";
}

/** herdr does not always see an agent working (pi's), so its record says so
 * too: a call still running, or a question with no end and nothing said. A
 * command (/model) may never be answered: only herdr tells. */
export function unfinished(turn: ChatTurn | undefined): boolean {
  const last = turn?.items.at(-1);
  if (!turn || (last && wentWrong(last))) return false;
  if (last?.kind === "tool") return !last.done;
  if (!last && turn.you?.text.startsWith("/")) return false;
  return !!turn.you && turn.took === undefined && !turn.items.some(isSaid);
}

export type Told = {
  /** What it did, thought and said on the way, in order. */
  steps: ChatItem[];
  /** What it said last, and how the turn went wrong, if it did. */
  answer: ChatItem[];
  /** The files it changed, each once. */
  files: Changed[];
};

const isSaid = (item: ChatItem) => item.kind === "text" || item.kind === "plan";
const isStep = (item: ChatItem) => item.kind === "tool" || item.kind === "thinking";
const wentWrong = (item: ChatItem) => item.kind === "note" && item.note !== "compacted";

/** The answer is what follows the last step. The call that asks the person is
 * left out while it waits, so what was said before the question stays in
 * sight; a turn that ended on a step answers with the last thing it said. */
export function tell(items: ChatItem[], stage: Stage): Told {
  const last = (list: ChatItem[], is: (item: ChatItem) => boolean) => list.map(is).lastIndexOf(true);
  const settled = (item: ChatItem) => item.kind !== "tool" || item.done;
  const shown = stage === "asking" ? items.slice(0, last(items, settled) + 1) : items;
  const end = last(shown, isStep) + 1;
  const said = stage !== "working" && !shown.slice(end).some(isSaid) ? last(shown, isSaid) : -1;
  const answers = (item: ChatItem, i: number) => i >= end || i === said || wentWrong(item);
  return {
    steps: shown.filter((item, i) => !answers(item, i)),
    answer: shown.filter(answers),
    files: changed(shown),
  };
}

function changed(items: ChatItem[]): Changed[] {
  const byPath = items.reduce((files, item) => {
    if (item.kind !== "tool" || !item.edit || item.error) return files;
    const { add, del } = files.get(item.target) ?? { add: 0, del: 0 };
    return files.set(item.target, { path: item.target, add: add + item.edit.add, del: del + item.edit.del });
  }, new Map<string, Changed>());
  return [...byPath.values()];
}

/** The line the steps fold to: "Worked 43s · 3 steps". */
export function stepsLabel(steps: ChatItem[], took?: number): string {
  const tools = steps.filter((item): item is ToolItem => item.kind === "tool").length;
  if (!tools) {
    const thought = steps.reduce((ms, item) => ms + (item.kind === "thinking" ? item.ms ?? 0 : 0), 0);
    return thought ? `Thought for ${duration(thought)}` : "Thought";
  }
  const count = `${tools} step${tools === 1 ? "" : "s"}`;
  return took === undefined ? count : `Worked ${duration(took)} · ${count}`;
}
