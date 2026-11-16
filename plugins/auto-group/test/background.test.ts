import assert from "node:assert/strict";
import { test } from "node:test";
import type { Client, Group, Tab, TabUpdatedEvent } from "@kan/plugin";
import background from "../src/background.ts";

const base = { active: true, state: "ok", loading: false, loaded: true, devtools: false, zoom: 100, window: 1 };
const groups: Group[] = [{ id: 2, name: "Rust", color: "blue", collapsed: true, tabs: [1, 2], window: 1 }];
const member = (id: number): Tab => ({ ...base, id, url: `https://doc.rust-lang.org/stable/book/ch0${id}.html`, title: "The Rust Book", group: 2 });

// A fake kan with the window as `tabs`; records group.add.
function run(newTab: Partial<Tab>) {
  const tab: Tab = { ...base, id: 5, url: "https://doc.rust-lang.org/stable/book/ch13.html", title: "Closures - The Rust Book", ...newTab };
  const added: unknown[] = [];
  const kan = {
    tab: { list: async () => [member(1), member(2), tab] },
    group: { list: async () => groups, add: async (p: unknown) => { added.push(p); } },
  } as unknown as Client;
  const event: TabUpdatedEvent = { type: "tab.updated", time: 0, tab, changed: { title: tab.title } };
  return background(event, kan).then(() => added);
}

test("an ungrouped page goes into the group it belongs to", async () => {
  assert.deepEqual(await run({}), [{ group: 2, tabs: [5] }]);
});

test("a tab whose group the person changed is left alone", async () => {
  assert.deepEqual(await run({ groupedBy: "human" }), []);
});

test("a tab already in a group is left alone", async () => {
  assert.deepEqual(await run({ group: 2 }), []);
});

test("a page in another window is not put in this window's group", async () => {
  assert.deepEqual(await run({ window: 2 }), []);
});

test("a tab another agent or plugin moved is still grouped", async () => {
  assert.deepEqual(await run({ groupedBy: "agent:claude" }), [{ group: 2, tabs: [5] }]);
});
