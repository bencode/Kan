import assert from "node:assert/strict";
import { test } from "node:test";
import type { Agent } from "../src/herdr.ts";
import { sessionFiles } from "../src/session-file.ts";

test("where each kind keeps its session", () => {
  const base = { pane_id: "p", agent_status: "idle" } as const;
  const claude: Agent = { ...base, agent: "claude", cwd: "/Users/me/work/my.app", agent_session: { kind: "id", value: "abc" } };
  assert.deepEqual(sessionFiles(claude), ["/Users/me/.claude/projects/-Users-me-work-my-app/abc.jsonl"]);
  // Claude Code's other config folders (CLAUDE_CONFIG_DIR), from the settings, after ~/.claude.
  assert.deepEqual(sessionFiles(claude, ["~/.rec/claude/accounts/1/config/", "/opt/claude"]), [
    "/Users/me/.claude/projects/-Users-me-work-my-app/abc.jsonl",
    "/Users/me/.rec/claude/accounts/1/config/projects/-Users-me-work-my-app/abc.jsonl",
    "/opt/claude/projects/-Users-me-work-my-app/abc.jsonl",
  ]);
  // Working outside the home folder: Kan's config says where that is.
  assert.deepEqual(sessionFiles({ ...claude, cwd: "/tmp/x" }), []);
  assert.deepEqual(sessionFiles({ ...claude, cwd: "/tmp/x" }, [], "/Users/me/.config/kan/config.json"), ["/Users/me/.claude/projects/-tmp-x/abc.jsonl"]);
  const pi: Agent = { ...base, agent: "pi", agent_session: { kind: "path", value: "/Users/me/.pi/s.jsonl" } };
  assert.deepEqual(sessionFiles(pi), ["/Users/me/.pi/s.jsonl"]);
  const id = "01a1e769-a53d-7080-93e6-89da6a440837";
  const codex: Agent = { ...base, agent: "codex", cwd: "/Users/me/w", agent_session: { kind: "id", value: id } };
  const two = (n: number) => String(n).padStart(2, "0");
  // Its name's time may be up to 3 s after its id's.
  assert.deepEqual(sessionFiles(codex), [0, 1, 2, 3].map(later => {
    const t = new Date(0x01a1e769a53d + later * 1000);
    const stamp = `${t.getFullYear()}-${two(t.getMonth() + 1)}-${two(t.getDate())}T${two(t.getHours())}-${two(t.getMinutes())}-${two(t.getSeconds())}`;
    return `/Users/me/.codex/sessions/${stamp.slice(0, 10).replace(/-/g, "/")}/rollout-${stamp}-${id}.jsonl`;
  }));
  assert.deepEqual(sessionFiles({ ...base, agent: "gemini", cwd: "/Users/me" }), []);
});
