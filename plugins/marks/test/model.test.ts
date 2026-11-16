import assert from "node:assert/strict";
import { test } from "node:test";
import { check, hiddenLayers, pageURL, setHidden } from "../src/model.ts";

const at = { quote: "do things that don't scale" };

test("well-formed marks are kept with their place in the layer", () => {
  const { name, marks, invalid } = check({ name: "论点", marks: [{ kind: "circle", at, note: "全文论点", step: 1 }] });
  assert.equal(name, "论点");
  assert.deepEqual(marks, [{ index: 0, mark: { kind: "circle", at, note: "全文论点", step: 1 } }]);
  assert.deepEqual(invalid, []);
});

test("a malformed mark is set aside with the reason; the others still draw", () => {
  const { marks, invalid } = check({ marks: [
    { kind: "arrow", at },
    { kind: "scribble", at },
    { kind: "box", at, color: "#ff0000" },
    { kind: "underline", at, step: 0 },
    { kind: "box", at: { quote: " " } },
    { kind: "highlight", at: { selector: "pre" } },
  ] });
  assert.deepEqual(invalid, [
    { index: 0, error: 'kind "arrow" needs "to"' },
    { index: 1, error: "kind must be one of highlight, underline, strike, circle, box, bracket, arrow" },
    { index: 2, error: "color must be one of red, blue, green, orange, violet, yellow, pink" },
    { index: 3, error: "step must be a whole number from 1" },
    { index: 4, error: "at needs a quote (text from the page) or a selector" },
  ]);
  assert.deepEqual(marks.map(m => m.index), [5]);
});

test("a body without a list of marks says so", () => {
  assert.deepEqual(check({ marks: "none" }).invalid, [{ index: -1, error: "the body needs marks: a list" }]);
});

test("marks are kept under the address without its fragment", () => {
  assert.equal(pageURL("https://example.com/a?b=1#c"), "https://example.com/a?b=1");
});

test("turned-off layers are remembered", () => {
  const saved = new Map<string, string>();
  const storage = { getItem: (k: string) => saved.get(k) ?? null, setItem: (k: string, v: string) => { saved.set(k, v); } } as Storage;
  setHidden(storage, "3@100", true);
  setHidden(storage, "5@200", true);
  setHidden(storage, "3@100", false);
  assert.deepEqual([...hiddenLayers(storage)], ["5@200"]);
});
