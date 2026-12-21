// What the panel shows, from herdr's agents and Kan's tabs: no I/O here, so
// it is tested on its own (test/model.test.ts).
import type { Agent, Status } from "./herdr.ts";
import type { Progress } from "./steps.ts";
import { clock, day, duration } from "./time.ts";

/** What herdr's commands take for an agent: its name, else its pane. */
export function target(agent: Agent): string {
  return agent.name ?? agent.pane_id;
}

/** The folder the agent works in. */
export function folder(agent: Agent): string {
  return agent.foreground_cwd || agent.cwd || "";
}

/** A folder's last part, for headings. */
export function project(path: string): string {
  const parts = path.split("/").filter(Boolean);
  return parts.at(-1) ?? (path || "?");
}

/** The agent's name, else its kind. */
export function label(agent: Agent): string {
  return agent.name ?? agent.agent;
}

/** Most in need of the person first: waiting on them, then finished, busy, idle. */
const urgency: Record<Status, number> = { blocked: 0, done: 1, working: 2, unknown: 3, idle: 4 };

export function rank(status: Status): number {
  return urgency[status] ?? 3;
}

export const statusText: Record<Status, string> = {
  blocked: "needs you",
  done: "done",
  working: "working",
  unknown: "unknown",
  idle: "idle",
};

export type Group = { folder: string; name: string; agents: Agent[] };

/** Agents by folder; groups and their agents most urgent first, then by name. */
export function groups(agents: Agent[]): Group[] {
  const byFolder = new Map<string, Agent[]>();
  for (const agent of agents) {
    const key = folder(agent);
    byFolder.set(key, [...(byFolder.get(key) ?? []), agent]);
  }
  const byUrgency = (a: Agent, b: Agent) =>
    rank(a.agent_status) - rank(b.agent_status) || label(a).localeCompare(label(b));
  const list = [...byFolder].map(([folder, agents]) => ({
    folder,
    name: project(folder),
    agents: agents.sort(byUrgency),
  }));
  const top = (group: Group) => rank(group.agents[0].agent_status);
  return list.sort((a, b) => top(a) - top(b) || a.name.localeCompare(b.name) || a.folder.localeCompare(b.folder));
}

/** What the bar says of the session shown: how long it has worked, or when it
 * was done. Its status by herdr where the record says nothing. */
export function stateText(status: Status, { stage, since, over, stopped }: Progress, now: number): string {
  if (stage === "asking") return "Needs you";
  if (stage === "working") return since ? `Working ${duration(now - since)}` : "Working";
  const word = stopped ? "Stopped" : "Done";
  if (over) return `${word} ${day(over, now) === "Today" ? clock(over) : day(over, now)}`;
  if (stopped) return word;
  return { idle: "Idle", done: "Done", unknown: "", working: "Working", blocked: "Needs you" }[status];
}

/** A terminal read, without trailing spaces or blank lines at the end. */
export function tidy(text: string): string {
  return text
    .split("\n")
    .map(line => line.trimEnd())
    .join("\n")
    .replace(/\n+$/, "");
}

/** Keys offered while an agent waits on the person, as herdr names them. */
export const answerKeys: { key: string; label: string }[] = [
  { key: "enter", label: "Enter" },
  { key: "esc", label: "Esc" },
  { key: "up", label: "↑" },
  { key: "down", label: "↓" },
  { key: "1", label: "1" },
  { key: "2", label: "2" },
  { key: "3", label: "3" },
  { key: "y", label: "y" },
  { key: "n", label: "n" },
];

/** The session the panel shows: the one chosen last while it lives, else
 * the one active most recently. */
export function pick(agents: Agent[], chosen: string | null): Agent | null {
  const kept = chosen ? agents.find(a => target(a) === chosen || a.pane_id === chosen) : undefined;
  if (kept) return kept;
  return [...agents].sort((a, b) => (b.state_change_seq ?? 0) - (a.state_change_seq ?? 0))[0] ?? null;
}

/** Folders agents work in, most recently active first, for a new session. */
export function folders(agents: Agent[]): string[] {
  const sorted = [...agents].sort((a, b) => (b.state_change_seq ?? 0) - (a.state_change_seq ?? 0));
  return [...new Set(sorted.map(folder).filter(Boolean))];
}

/** A name herdr takes ([a-z][a-z0-9_-]{0,31}) and no live agent has:
 * kind-folder, then -2, -3, … */
export function newName(kind: string, cwd: string, taken: Iterable<string>): string {
  const used = new Set(taken);
  const slug = (text: string) => text.toLowerCase().replace(/[^a-z0-9_-]+/g, "-").replace(/^-+|-+$/g, "");
  let base = [slug(kind), slug(project(cwd))].filter(Boolean).join("-");
  if (!/^[a-z]/.test(base)) base = "agent-" + base;
  base = base.slice(0, 28).replace(/-+$/, "");
  if (!used.has(base)) return base;
  for (let n = 2; ; n++) if (!used.has(`${base}-${n}`)) return `${base}-${n}`;
}

/** Agents whose name, kind or folder has the words typed. */
export function matches(agent: Agent, query: string): boolean {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  const text = `${label(agent)} ${agent.agent} ${folder(agent)} ${agent.terminal_title_stripped ?? ""}`.toLowerCase();
  return words.every(word => text.includes(word));
}

/** The kinds offered first when starting a session. */
export const kinds = ["claude", "codex", "pi"];
