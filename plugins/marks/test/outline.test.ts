import assert from "node:assert/strict";
import { test } from "node:test";
import { current, outline, type OutlineSource } from "../src/pdf/outline.ts";

// A fake document of 10 pages: page references { num: 100 + index, gen: 0 }, and named destinations.
function pdf(items: unknown, named: Record<string, unknown[]> = {}): OutlineSource {
  return {
    numPages: 10,
    getOutline: async () => items,
    getDestination: async (id: string) => named[id] ?? null,
    getPageIndex: async (ref: { num: number }) => ref.num - 100,
  } as unknown as OutlineSource;
}
const at = (index: number) => [{ num: 100 + index, gen: 0 }, { name: "XYZ" }, 0, 700, 0];

test("nested bookmarks become sections and subsections, each with its page", async () => {
  const entries = await outline(pdf([
    { title: "1 Introduction", dest: at(0), items: [] },
    { title: "3 Model Architecture", dest: "section.3", items: [
      { title: "3.1 Encoder and Decoder Stacks", dest: at(2), items: [] },
      { title: "3.2 Attention", dest: at(3), items: [{ title: "3.2.1 Scaled Dot-Product Attention", dest: [3], items: [] }] },
    ] },
  ], { "section.3": at(2) }));
  assert.deepEqual(entries.map(({ key, title, depth, page }) => [key, title, depth, page]), [
    ["0", "1 Introduction", 0, 1],
    ["1", "3 Model Architecture", 0, 3],
    ["1.0", "3.1 Encoder and Decoder Stacks", 1, 3],
    ["1.1", "3.2 Attention", 1, 4],
    ["1.1.0", "3.2.1 Scaled Dot-Product Attention", 2, 4],
  ]);
});

test("a bookmark whose page cannot be found is listed without one", async () => {
  const entries = await outline(pdf([
    { title: "Missing", dest: "nowhere", items: [] },
    { title: "Past the end", dest: at(42), items: [] },
  ]));
  assert.deepEqual(entries.map(e => e.page), [undefined, undefined]);
});

test("a PDF without bookmarks has no outline", async () => {
  assert.deepEqual(await outline(pdf(null)), []);
});

test("the reader is in the last section starting on or before its page", () => {
  const entries = [
    { key: "0", title: "Intro", depth: 0, page: 1 },
    { key: "1", title: "Model", depth: 0, page: 3 },
    { key: "1.0", title: "Attention", depth: 1, page: 4 },
    { key: "2", title: "Lost", depth: 0 },
  ];
  assert.equal(current(entries, 3), "1");
  assert.equal(current(entries, 9), "1.0");
  assert.equal(current([], 2), undefined);
});
