import assert from "node:assert/strict";
import { test } from "node:test";
import type { Agent } from "../src/herdr.ts";
import { folders, groups, label, matches, newName, pick, project, stateText, target, tidy } from "../src/model.ts";

function agent(pane: string, status: Agent["agent_status"], cwd: string, name?: string, kind = "claude"): Agent {
  return { pane_id: pane, agent: kind, agent_status: status, cwd, foreground_cwd: cwd, name };
}

test("an agent is addressed by its name, else its pane", () => {
  assert.equal(target(agent("w1:p1", "idle", "/a", "reviewer")), "reviewer");
  assert.equal(target(agent("w1:p1", "idle", "/a")), "w1:p1");
  assert.equal(label(agent("w1:p1", "idle", "/a", undefined, "codex")), "codex");
});

test("groups by folder, the ones waiting on the person first", () => {
  const list = groups([
    agent("p1", "idle", "/work/kan", "a"),
    agent("p2", "working", "/work/brain", "b"),
    agent("p3", "blocked", "/work/brain", "c"),
    agent("p4", "done", "/work/kan", "d"),
    agent("p5", "idle", "/work/zeta", "e"),
  ]);
  assert.deepEqual(list.map(g => g.name), ["brain", "kan", "zeta"]);
  assert.deepEqual(list[0].agents.map(a => a.name), ["c", "b"]);
  assert.deepEqual(list[1].agents.map(a => a.name), ["d", "a"]);
});

test("a folder's heading is its last part", () => {
  assert.equal(project("/Users/me/work/Kan"), "Kan");
  assert.equal(project("/Users/me/work/Kan/"), "Kan");
  assert.equal(project(""), "?");
});

test("the bar says how long it has worked, or when it was done", () => {
  const now = new Date(2026, 10, 7, 14, 51).getTime();
  assert.equal(stateText("working", { stage: "working", since: now - 38_000 }, now), "Working 38s");
  assert.equal(stateText("idle", { stage: "working" }, now), "Working");
  assert.equal(stateText("blocked", { stage: "asking", since: now }, now), "Needs you");
  assert.match(stateText("idle", { stage: "done", over: now - 60_000 }, now), /^Done .*2:50|14:50/);
  assert.equal(stateText("idle", { stage: "done", over: now - 86_400_000 }, now), "Done Yesterday");
  assert.equal(stateText("done", { stage: "done", stopped: true }, now), "Stopped");
  assert.equal(stateText("idle", { stage: "done" }, now), "Idle");
});

test("a terminal read loses trailing spaces and blank lines", () => {
  assert.equal(tidy("a  \nb\n\n\n"), "a\nb");
});

test("the panel shows the session chosen last while it lives, else the most recently active", () => {
  const a = { ...agent("p1", "idle", "/w/a", "a"), state_change_seq: 3 };
  const b = { ...agent("p2", "idle", "/w/b", "b"), state_change_seq: 9 };
  assert.equal(pick([a, b], "a")?.name, "a");
  assert.equal(pick([a, b], "gone")?.name, "b");
  assert.equal(pick([a, b], null)?.name, "b");
  assert.equal(pick([], null), null);
});

test("folders for a new session, most recent first, once each", () => {
  const list = [
    { ...agent("p1", "idle", "/w/a"), state_change_seq: 1 },
    { ...agent("p2", "idle", "/w/b"), state_change_seq: 5 },
    { ...agent("p3", "idle", "/w/a"), state_change_seq: 7 },
  ];
  assert.deepEqual(folders(list), ["/w/a", "/w/b"]);
});

test("a new session's name is one herdr takes and no agent has", () => {
  assert.equal(newName("claude", "/Users/me/work/Kan", []), "claude-kan");
  assert.equal(newName("claude", "/Users/me/work/Kan", ["claude-kan", "claude-kan-2"]), "claude-kan-3");
  assert.equal(newName("codex", "/w/My Project.v2", []), "codex-my-project-v2");
  assert.match(newName("claude", "/w/" + "x".repeat(60), []), /^[a-z][a-z0-9_-]{0,31}$/);
});

test("the session list filters by name, kind and folder", () => {
  const a = agent("p1", "idle", "/work/brain2", "pi-brain2", "pi");
  assert.ok(matches(a, "brain"));
  assert.ok(matches(a, "pi brain2"));
  assert.ok(!matches(a, "codex"));
});

import { duration } from "../src/time.ts";

test("durations in the largest units that say them", () => {
  assert.equal(duration(6_200), "6s");
  assert.equal(duration(80_000), "1m 20s");
  assert.equal(duration(120_000), "2m");
  assert.equal(duration(7_500_000), "2h 5m");
});
