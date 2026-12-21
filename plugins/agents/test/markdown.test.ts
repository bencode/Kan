import assert from "node:assert/strict";
import { test } from "node:test";
import { markdown } from "../src/markdown.ts";

test("bold closes after Chinese punctuation", () => {
  assert.match(markdown("**目前停在方案待确认。**关键待决定项"), /<strong>目前停在方案待确认。<\/strong>关键/);
  assert.match(markdown("a **b** c"), /<strong>b<\/strong>/);
  assert.match(markdown("**`code`** and"), /<strong><code>code<\/code><\/strong>/);
});

test("what agents write is shown, never run", () => {
  assert.doesNotMatch(markdown("<img src=x onerror=alert(1)>"), /<img/);
  assert.doesNotMatch(markdown("[x](javascript:alert(1))"), /href/);
});
