import assert from "node:assert/strict";
import { test } from "node:test";
import type { BackgroundEvent, Client, Statement, Tab } from "@kan/plugin";
import background from "../src/background.ts";

const url = "https://paulgraham.com/ds.html";
const tab = (id: number, more: Partial<Tab> = {}): Tab => ({
  id, url, title: "Do Things that Don't Scale", active: true, state: "ok", loading: false, loaded: true,
  devtools: false, zoom: 100, window: 1, ...more,
});
const layer = (id: number): Statement => ({
  id, kind: "marks.layer", author: "agent:claude", time: 0, targets: [{ url }],
  body: { marks: [{ kind: "circle", at: { quote: "scale" } }] },
});

// A fake Kan: these tabs and layers; page.eval records [tab, expression] and fails for `failing`.
function setup(tabs: Tab[], layers: Statement[], { hidden = [] as string[], failing = -1 } = {}) {
  const evals: [number, string][] = [];
  const saved = new Map([["marks.hidden", JSON.stringify(hidden)]]);
  globalThis.localStorage = { getItem: (k: string) => saved.get(k) ?? null } as Storage;
  globalThis.fetch = (async () => ({ ok: true, text: async () => "/*render.js*/" })) as unknown as typeof fetch;
  const kan = {
    tab: { list: async () => tabs },
    statement: { list: async (p: { url: string }) => (p.url === url ? layers : []) },
    page: { eval: async (p: { tab: number; expression: string }) => {
      if (p.tab === failing) throw new Error("the page navigated away");
      evals.push([p.tab, p.expression]);
    } },
  } as unknown as Client;
  return { evals, run: (event: BackgroundEvent) => background(event, kan) };
}

const loaded = (t: Tab): BackgroundEvent => ({ type: "tab.loaded", time: 0, tab: t });
const changed = (change: "added" | "deleted"): BackgroundEvent =>
  ({ type: "statement.changed", time: 0, id: 1, kind: "marks.layer", change, urls: [url] });

test("a page without marks is left untouched when it loads", async () => {
  const { evals, run } = setup([], []);
  await run(loaded(tab(1, { url: "https://example.com/" })));
  assert.deepEqual(evals, []);
});

test("a page with marks gets them drawn when it loads, without animation", async () => {
  const { evals, run } = setup([], [layer(7)]);
  await run(loaded(tab(1)));
  assert.equal(evals.length, 1);
  assert.match(evals[0][1], /^\/\*render\.js\*\/\n;window\.__kanMarks\.draw\(\[\{"id":7,.*\], false\)$/s);
});

test("new marks are drawn, animated, in every loaded tab showing the page", async () => {
  const tabs = [tab(1), tab(2, { url: url + "#part" }), tab(3, { loading: true }), tab(4, { url: "https://example.com/" }),
    tab(5, { loaded: false })];
  const { evals, run } = setup(tabs, [layer(7)]);
  await run(changed("added"));
  assert.deepEqual(evals.map(([t]) => t), [1, 2, 3]);
  assert.ok(evals.every(([, e]) => e.endsWith(", true)")));
});

test("the PDF reader showing a page's PDF gets its marks when they change", async () => {
  const reader = tab(9, { url: `kan://marks/pdf.html?src=${encodeURIComponent(url)}` });
  const { evals, run } = setup([reader], [layer(7)]);
  await run(changed("added"));
  assert.deepEqual(evals.map(([t]) => t), [9]);
});

test("layers the person turned off are not drawn; with none left, the page's marks go", async () => {
  const { evals, run } = setup([tab(1)], [layer(7), layer(8)], { hidden: ["7@0", "8@0"] });
  await run(changed("deleted"));
  assert.deepEqual(evals, [[1, "window.__kanMarks?.draw([], false) ?? null"]]);
});

test("a page still loading gets its marks as soon as it has a title (it waits for its document)", async () => {
  const { evals, run } = setup([], [layer(7)]);
  await run({ type: "tab.updated", time: 0, tab: tab(1, { loading: true }), changed: { title: "Do Things" } });
  assert.equal(evals.length, 1);
});

test("a single-page app's new address without marks takes the old ones away", async () => {
  const { evals, run } = setup([], [layer(7)]);
  await run({ type: "tab.updated", time: 0, tab: tab(1, { url: "https://paulgraham.com/other.html" }), changed: { url: "https://paulgraham.com/other.html" } });
  assert.deepEqual(evals, [[1, "window.__kanMarks?.draw([], false) ?? null"]]);
});

test("a loaded page changing its title draws nothing", async () => {
  const { evals, run } = setup([], [layer(7)]);
  await run({ type: "tab.updated", time: 0, tab: tab(1), changed: { title: "(3) Do Things" } });
  assert.deepEqual(evals, []);
});

test("a page still loading a new address does not clear what it has not drawn yet", async () => {
  const { evals, run } = setup([], []);
  await run({ type: "tab.updated", time: 0, tab: tab(1, { url: "https://example.com/", loading: true }), changed: { url: "https://example.com/" } });
  assert.deepEqual(evals, []);
});

test("one tab failing does not keep the others undrawn, and the run fails saying which", async () => {
  const { evals, run } = setup([tab(1), tab(2)], [layer(7)], { failing: 1 });
  await assert.rejects(run(changed("added")), /tab 1: the page navigated away/);
  assert.deepEqual(evals.map(([t]) => t), [2]);
});
