import assert from "node:assert/strict";
import { test } from "node:test";
import type { Agent } from "../src/herdr.ts";
import { blocks, busy, detail, parser, sessionFile } from "../src/transcript.ts";

function read(kind: string, records: object[]) {
  const p = parser(kind)!;
  for (const record of records) p.push(JSON.stringify(record));
  return p.items;
}

test("Claude Code: the person, the answer, a tool with its result; meta and wrappers left out", () => {
  const items = read("claude", [
    { type: "user", message: { content: "hi" } },
    { type: "user", isMeta: true, message: { content: "caveat" } },
    { type: "user", message: { content: "<local-command-stdout>x</local-command-stdout>" } },
    { type: "user", message: { content: "<command-name>/clear</command-name>" } },
    { type: "assistant", message: { content: [{ type: "thinking", thinking: "…" }, { type: "text", text: "Hello" }] } },
    { type: "assistant", message: { content: [{ type: "tool_use", id: "t1", name: "Bash", input: { command: "ls -la" } }] } },
    { type: "user", message: { content: [{ type: "tool_result", tool_use_id: "t1", content: "a\nb" }] } },
    { type: "assistant", isSidechain: true, message: { content: [{ type: "text", text: "sub" }] } },
  ]);
  assert.deepEqual(items, [
    { kind: "user", text: "hi" },
    { kind: "note", text: "/clear" },
    { kind: "assistant", text: "Hello" },
    { kind: "tool", id: "t1", name: "Bash", detail: "ls -la", output: "a\nb", error: false },
  ]);
});

test("Codex: finished items when the file has them", () => {
  const items = read("codex", [
    { type: "response_item", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "# AGENTS.md" }] } },
    { type: "event_msg", payload: { type: "item_completed", item: { type: "UserMessage", content: [{ type: "text", text: "fix it" }] } } },
    { type: "event_msg", payload: { type: "item_completed", item: { type: "Reasoning" } } },
    { type: "event_msg", payload: { type: "item_completed", item: { type: "CommandExecution", parsed_cmd: [{ cmd: "rg foo" }], aggregated_output: "x", exit_code: 1 } } },
    { type: "response_item", payload: { type: "message", role: "assistant", content: [{ type: "output_text", text: "dup" }] } },
    { type: "event_msg", payload: { type: "item_completed", item: { type: "AgentMessage", content: [{ type: "Text", text: "Done" }] } } },
  ]);
  assert.deepEqual(items, [
    { kind: "user", text: "fix it" },
    { kind: "tool", name: "exec", detail: "rg foo", output: "x", error: true },
    { kind: "assistant", text: "Done" },
  ]);
});

test("Codex: messages and calls in files without finished items, instructions left out", () => {
  const items = read("codex", [
    { type: "response_item", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "<environment_context>…" }] } },
    { type: "response_item", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "hello" }] } },
    { type: "response_item", payload: { type: "function_call", call_id: "c1", name: "shell", arguments: "{\"command\":\"ls\"}" } },
    { type: "response_item", payload: { type: "function_call_output", call_id: "c1", output: "ok" } },
    { type: "response_item", payload: { type: "message", role: "assistant", content: [{ type: "output_text", text: "Hi" }] } },
  ]);
  assert.deepEqual(items, [
    { kind: "user", text: "hello" },
    { kind: "tool", id: "c1", name: "shell", detail: "ls", output: "ok", error: false },
    { kind: "assistant", text: "Hi" },
  ]);
});

test("pi: messages, tool calls and their results", () => {
  const items = read("pi", [
    { type: "session", id: "s" },
    { type: "message", message: { role: "user", content: [{ type: "text", text: "hello" }] } },
    { type: "message", message: { role: "assistant", content: [{ type: "thinking", thinking: "…" }, { type: "toolCall", id: "c", name: "bash", arguments: { command: "git log" } }] } },
    { type: "message", message: { role: "toolResult", toolCallId: "c", content: [{ type: "text", text: "abc" }] } },
    { type: "message", message: { role: "assistant", content: [{ type: "text", text: "Done" }] } },
  ]);
  assert.deepEqual(items, [
    { kind: "user", text: "hello" },
    { kind: "tool", id: "c", name: "bash", detail: "git log", output: "abc", error: false },
    { kind: "assistant", text: "Done" },
  ]);
});

test("a broken line, as the first of a file read from its middle, is left out", () => {
  const p = parser("pi")!;
  p.push('e": "half"}');
  assert.deepEqual(p.items, []);
});

test("where each kind keeps its session", () => {
  const base = { pane_id: "p", agent_status: "idle" } as const;
  const claude: Agent = { ...base, agent: "claude", cwd: "/Users/me/work/my.app", agent_session: { kind: "id", value: "abc" } };
  assert.equal(sessionFile(claude), "/Users/me/.claude/projects/-Users-me-work-my-app/abc.jsonl");
  const pi: Agent = { ...base, agent: "pi", agent_session: { kind: "path", value: "/Users/me/.pi/s.jsonl" } };
  assert.equal(sessionFile(pi), "/Users/me/.pi/s.jsonl");
  const id = "01a1e769-a53d-7080-93e6-89da6a440837";
  const codex: Agent = { ...base, agent: "codex", cwd: "/Users/me/w", agent_session: { kind: "id", value: id } };
  const t = new Date(0x01a1e769a53d);
  const two = (n: number) => String(n).padStart(2, "0");
  const stamp = `${t.getFullYear()}-${two(t.getMonth() + 1)}-${two(t.getDate())}T${two(t.getHours())}-${two(t.getMinutes())}-${two(t.getSeconds())}`;
  assert.equal(sessionFile(codex), `/Users/me/.codex/sessions/${stamp.slice(0, 10).replace(/-/g, "/")}/rollout-${stamp}-${id}.jsonl`);
  assert.equal(sessionFile({ ...base, agent: "gemini", cwd: "/Users/me" }), null);
});

test("a tool call in one line", () => {
  assert.equal(detail({ command: "ls\n  -la" }), "ls -la");
  assert.equal(detail('{"file_path":"/a/b"}'), "/a/b");
  assert.equal(detail({ x: 1 }), '{"x":1}');
});

test("runs of three or more tool calls fold into steps", () => {
  const tool = (n: number) => ({ kind: "tool" as const, name: `t${n}`, detail: "" });
  const say = { kind: "assistant" as const, text: "x" };
  const out = blocks([say, tool(1), tool(2), say, tool(3), tool(4), tool(5), say]);
  assert.deepEqual(out.map(b => (b.kind === "steps" ? `steps:${b.tools.length}` : b.item.kind)),
    ["assistant", "tool", "tool", "assistant", "steps:3", "assistant"]);
});

test("the session says the agent is on it while the last thing is the person's, or a call without result", () => {
  assert.equal(busy([{ kind: "assistant", text: "a" }, { kind: "user", text: "q" }]), true);
  assert.equal(busy([{ kind: "tool", name: "bash", detail: "" }]), true);
  assert.equal(busy([{ kind: "tool", name: "bash", detail: "", output: "" }]), false);
  assert.equal(busy([{ kind: "assistant", text: "done" }]), false);
  assert.equal(busy([]), false);
});
