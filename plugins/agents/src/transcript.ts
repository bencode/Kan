// An agent's conversation from its own session file (Claude Code, Codex,
// pi), as items to show as a chat: what the person said, what the agent
// answered, the tools it used. herdr says which session a pane runs
// (agent.list's agent_session); the file is read through Kan. No I/O here.
import type { Agent } from "./herdr.ts";

export type Item =
  | { kind: "user"; text: string }
  | { kind: "assistant"; text: string }
  | { kind: "tool"; id?: string; name: string; detail: string; output?: string; error?: boolean }
  | { kind: "note"; text: string };

/** The agent's session file, when Kan knows where its kind keeps them. */
export function sessionFile(agent: Agent): string | null {
  const session = agent.agent_session;
  if (!session?.value) return null;
  if (session.kind === "path") return session.value;
  const home = homeOf(agent);
  if (!home) return null;
  if (agent.agent === "claude" && agent.cwd) {
    // ~/.claude/projects/<cwd with every other character as ->/<id>.jsonl
    return `${home}/.claude/projects/${agent.cwd.replace(/[^A-Za-z0-9]/g, "-")}/${session.value}.jsonl`;
  }
  if (agent.agent === "codex") {
    // ~/.codex/sessions/YYYY/MM/DD/rollout-<local start time>-<id>.jsonl; a
    // Codex id is a UUIDv7, whose first 48 bits are when it started.
    const ms = parseInt(session.value.replace(/-/g, "").slice(0, 12), 16);
    if (!Number.isFinite(ms)) return null;
    const t = new Date(ms);
    const two = (n: number) => String(n).padStart(2, "0");
    const day = `${t.getFullYear()}/${two(t.getMonth() + 1)}/${two(t.getDate())}`;
    const time = `${t.getFullYear()}-${two(t.getMonth() + 1)}-${two(t.getDate())}T${two(t.getHours())}-${two(t.getMinutes())}-${two(t.getSeconds())}`;
    return `${home}/.codex/sessions/${day}/rollout-${time}-${session.value}.jsonl`;
  }
  return null;
}

/** The home folder, from where the agent works (macOS: /Users/<name>). */
function homeOf(agent: Agent): string | null {
  for (const path of [agent.cwd, agent.foreground_cwd, agent.agent_session?.value]) {
    const home = path?.match(/^\/Users\/[^/]+/)?.[0];
    if (home) return home;
  }
  return null;
}

/** Reads one kind's lines as they come, keeping what links them (a tool's
 * result arrives after its call). */
export type Parser = { items: Item[]; push(line: string): void };

export function parser(kind: string): Parser | null {
  const items: Item[] = [];
  const tools = new Map<string, Item & { kind: "tool" }>();
  const add = (item: Item) => {
    if ((item.kind === "user" || item.kind === "assistant") && !item.text.trim()) return;
    items.push(item);
    if (item.kind === "tool" && item.id) tools.set(item.id, item);
  };
  const result = (id: string, output: string, error = false) => {
    const tool = tools.get(id);
    if (tool) Object.assign(tool, { output, error });
  };
  const read = { claude: claudeLine, codex: codexLine(), pi: piLine }[kind];
  if (!read) return null;
  return {
    items,
    push(line: string) {
      let record: any;
      try { record = JSON.parse(line); } catch { return; }
      if (record && typeof record === "object") read(record, add, result);
    },
  };
}

type Add = (item: Item) => void;
type Result = (id: string, output: string, error?: boolean) => void;

// Claude Code: {type: "user" | "assistant", message: {content}}; tool
// results come back as the user's.
function claudeLine(record: any, add: Add, result: Result) {
  if (record.isSidechain || record.isMeta) return;
  const content = record.message?.content;
  if (record.type === "user") {
    if (typeof content === "string") return userText(content, add);
    for (const block of Array.isArray(content) ? content : []) {
      if (block.type === "text") userText(block.text, add);
      else if (block.type === "tool_result") result(block.tool_use_id, text(block.content), !!block.is_error);
    }
  } else if (record.type === "assistant") {
    for (const block of Array.isArray(content) ? content : []) {
      if (block.type === "text") add({ kind: "assistant", text: block.text });
      else if (block.type === "tool_use" || block.type === "mcp_tool_use") {
        add({ kind: "tool", id: block.id, name: block.name, detail: detail(block.input) });
      } else if (block.type === "mcp_tool_result") result(block.tool_use_id, text(block.content), !!block.is_error);
    }
  }
}

/** What the person typed, without what Claude Code wraps around commands. */
function userText(raw: string, add: Add) {
  const command = raw.match(/<command-name>([^<]*)<\/command-name>/);
  if (command) return add({ kind: "note", text: command[1] });
  if (/^\s*<(local-command|system-reminder|command-)/.test(raw)) return;
  if (raw.startsWith("[Request interrupted")) return add({ kind: "note", text: "interrupted" });
  add({ kind: "user", text: raw });
}

// Codex: its finished items (event_msg item_completed) say plainly what
// happened; older files have only response_item messages and calls.
function codexLine() {
  let items = false;
  return (record: any, add: Add, result: Result) => {
    const payload = record.payload ?? {};
    if (record.type === "event_msg" && payload.type === "item_completed") {
      items = true;
      const item = payload.item ?? {};
      switch (item.type) {
        case "UserMessage": return add({ kind: "user", text: text(item.content) });
        case "AgentMessage": return add({ kind: "assistant", text: text(item.content) });
        case "Reasoning": return;
        case "CommandExecution": {
          const command = item.parsed_cmd?.[0]?.cmd ?? (Array.isArray(item.command) ? item.command.at(-1) : "");
          // Finished items: a missing output is an empty one, not one to come.
          return add({ kind: "tool", name: "exec", detail: command, output: item.aggregated_output ?? "",
            error: item.exit_code !== undefined && item.exit_code !== 0 });
        }
        default: {
          const { type, id, ...rest } = item;
          return add({ kind: "tool", name: type ?? "tool", detail: detail(rest), output: "" });
        }
      }
    }
    if (items || record.type !== "response_item") return;
    if (payload.type === "message") {
      const body = text(payload.content);
      if (payload.role === "assistant") add({ kind: "assistant", text: body });
      else if (payload.role === "user" && !/^\s*(# AGENTS\.md|<environment_context>|<user_instructions>)/.test(body)) {
        add({ kind: "user", text: body });
      }
    } else if (payload.type === "function_call" || payload.type === "custom_tool_call") {
      add({ kind: "tool", id: payload.call_id, name: payload.name, detail: detail(payload.arguments ?? payload.input) });
    } else if (payload.type === "function_call_output" || payload.type === "custom_tool_call_output") {
      result(payload.call_id, text(payload.output));
    }
  };
}

// pi: {type: "message", message: {role: user | assistant | toolResult}}.
function piLine(record: any, add: Add, result: Result) {
  if (record.type !== "message") return;
  const message = record.message ?? {};
  const content = Array.isArray(message.content) ? message.content : [];
  if (message.role === "user") add({ kind: "user", text: text(content) });
  else if (message.role === "assistant") {
    for (const block of content) {
      if (block.type === "text") add({ kind: "assistant", text: block.text });
      else if (block.type === "toolCall") add({ kind: "tool", id: block.id, name: block.name, detail: detail(block.arguments) });
    }
  } else if (message.role === "toolResult") result(message.toolCallId, text(content), !!message.isError);
}

/** What the chat shows: items, with runs of tool calls (at least `run`)
 * folded into one block of steps. */
export type Block = { kind: "item"; item: Item } | { kind: "steps"; tools: (Item & { kind: "tool" })[] };

export function blocks(items: Item[], run = 3): Block[] {
  const out: Block[] = [];
  let tools: (Item & { kind: "tool" })[] = [];
  const flush = () => {
    if (tools.length >= run) out.push({ kind: "steps", tools });
    else out.push(...tools.map(item => ({ kind: "item" as const, item })));
    tools = [];
  };
  for (const item of items) {
    if (item.kind === "tool") tools.push(item);
    else { flush(); out.push({ kind: "item", item }); }
  }
  flush();
  return out;
}

/** Whether the session says the agent is still on it: the last thing in
 * it is the person's message, or a tool call with no result yet. (herdr
 * does not always see it working, pi's for one.) */
export function busy(items: Item[]): boolean {
  const last = items.at(-1);
  return last?.kind === "user" || (last?.kind === "tool" && last.output === undefined);
}

/** The text in a content value: a string, or blocks with text. */
export function text(content: unknown): string {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content.map(block => (typeof block === "string" ? block : block?.text ?? "")).filter(Boolean).join("\n");
  }
  if (content && typeof content === "object" && "text" in content) return String((content as any).text);
  return "";
}

/** A tool call in one line: the argument that says most, else its JSON. */
export function detail(input: unknown): string {
  let value = input;
  if (typeof value === "string") {
    try { value = JSON.parse(value); } catch { return oneLine(value as string); }
  }
  if (value && typeof value === "object") {
    const fields = value as Record<string, unknown>;
    for (const key of ["command", "cmd", "file_path", "path", "url", "pattern", "query", "description", "prompt"]) {
      if (typeof fields[key] === "string") return oneLine(fields[key] as string);
    }
    return oneLine(JSON.stringify(value));
  }
  return "";
}

function oneLine(text: string): string {
  const line = text.replace(/\s+/g, " ").trim();
  return line.length > 160 ? line.slice(0, 159) + "…" : line;
}
