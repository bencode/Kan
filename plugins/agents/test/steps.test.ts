import assert from "node:assert/strict";
import { test } from "node:test";
import type { ChatItem, ChatTurn } from "../src/chat/types.ts";
import { stepsLabel, tell, unfinished } from "../src/steps.ts";

const text = (text: string): ChatItem => ({ kind: "text", text });
const thinking: ChatItem = { kind: "thinking", text: "hm", ms: 6000 };
const tool = (id: string, more: object = {}): ChatItem =>
  ({ kind: "tool", id, name: "Bash", target: id, error: false, done: true, ...more });

test("the answer is what follows the last step; the rest folds", () => {
  const items = [thinking, text("first I look"), tool("ls"), text("The answer."), text("And more.")];
  const told = tell(items, "done");
  assert.deepEqual(told.steps, items.slice(0, 3));
  assert.deepEqual(told.answer, items.slice(3));
});

test("a turn that ended on a step answers with the last thing it said; one at work does not yet", () => {
  const items = [tool("a"), text("Done, saving."), tool("b")];
  assert.deepEqual(tell(items, "done").answer, [items[1]]);
  assert.deepEqual(tell(items, "done").steps, [items[0], items[2]]);
  assert.deepEqual(tell(items, "working").answer, []);
  assert.deepEqual(tell(items, "working").steps, items);
});

test("while it asks, what it said before the question stays in sight", () => {
  const items = [tool("a"), text("Two ways to do it."), tool("ask", { done: false })];
  assert.deepEqual(tell(items, "asking").answer, [items[1]]);
  assert.deepEqual(tell(items, "asking").steps, [items[0]]);
});

test("a turn cut short says so; a compaction on the way is a step", () => {
  const stopped: ChatItem = { kind: "note", note: "interrupted" };
  const compacted: ChatItem = { kind: "note", note: "compacted" };
  const told = tell([text("Looking."), compacted, stopped, tool("a")], "done");
  assert.deepEqual(told.answer, [text("Looking."), stopped]);
  assert.deepEqual(told.steps, [compacted, tool("a")]);
});

test("each changed file once, its lines added up, without edits that failed", () => {
  const edit = (id: string, target: string, add: number, del: number, error = false) => tool(id, { target, edit: { add, del }, error });
  const { files } = tell([edit("1", "/w/a.ts", 3, 1), edit("2", "/w/b.ts", 9, 0, true), edit("3", "/w/a.ts", 2, 2)], "done");
  assert.deepEqual(files, [{ path: "/w/a.ts", add: 5, del: 3 }]);
});

test("the line the steps fold to", () => {
  assert.equal(stepsLabel([thinking, tool("a"), tool("b")], 43_000), "Worked 43s · 2 steps");
  assert.equal(stepsLabel([tool("a")]), "1 step");
  assert.equal(stepsLabel([thinking], 43_000), "Thought for 6s");
});

test("a turn goes on until it says something, ends or is cut short", () => {
  const turn = (items: ChatItem[], took?: number, asked = "do it"): ChatTurn => ({ id: "u", at: 0, you: { text: asked, images: [], data: [] }, items, took });
  assert.equal(unfinished(turn([])), true);
  assert.equal(unfinished(turn([text("On it."), tool("a", { done: false })])), true);
  assert.equal(unfinished(turn([tool("a"), text("Done.")])), false);
  assert.equal(unfinished(turn([tool("a")], 5000)), false);
  assert.equal(unfinished(turn([], undefined, "/model opus")), false);
  assert.equal(unfinished(turn([tool("a"), { kind: "note", note: "interrupted" }])), false);
});
