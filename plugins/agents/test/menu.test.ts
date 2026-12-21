import { test } from "node:test";
import assert from "node:assert/strict";
import { readPrompt } from "../src/ask/answer.ts";
import { keysFor, openMenu } from "../src/ask/menu.ts";

const rule = "─".repeat(40);
const claudeModel = ["❯ hi", "▔".repeat(40), "  Select model", "", "    1.  Default  Opus 5.5", "  ❯ 2.  Haiku 5.5 ✔  Fastest", "",
  "  ◐ Medium effort (default) ←/→ to adjust", "", "  ↑/↓ to navigate · s to use this session only · enter to save · esc to cancel", ""].join("\n");
const codexPlan = ["• Here it is.", "", "  Implement this plan?", "", "› 1. Yes, implement this plan  Start coding",
  "  2. No, stay in Plan mode     Keep planning", "", "  enter select · esc back"].join("\n");
const piLevel = ["said before", rule, "Thinking Level", "→ ✓ high   Deep reasoning", "    max    Maximum reasoning", "",
  "  Enter to select · Ctrl+S to set as default · Escape/Ctrl+C to cancel", rule, "~/work", "0.0%/1.0M (auto)      deepseek • high"].join("\n");

test("a menu open in the input box's place is seen by how it is left", () => {
  assert.match(openMenu(claudeModel) ?? "", /^ {2}Select model/);
  assert.match(openMenu(piLevel) ?? "", /^Thinking Level[^─]*to cancel$/);
  const box = [rule, "❯ ", rule, "  ➜ app | Haiku 5.5"];
  const working = ["⣷  Generating...", rule, ">", rule, "esc to cancel            auto · Gemini Neon · high"].join("\n");
  assert.equal(openMenu(working), undefined);
  assert.equal(openMenu(["Press esc to cancel, it said.", "› Ask Codex", "  GPT-6 high · ~/work", "  ? for shortcuts"].join("\n")), undefined);
  assert.equal(openMenu(["Press esc to cancel, it said.", ...box, "  ⏸ plan mode on (shift+tab to cycle) · esc to interrupt"].join("\n")), undefined);
});

test("a menu whose Enter keeps the choice for every session is answered on the screen, by its keys", () => {
  assert.equal(readPrompt(claudeModel, undefined)?.kind, "raw");
  assert.deepEqual(keysFor(claudeModel).map(k => k.key), ["enter", "esc", "up", "down", "left", "right", "s"]);
  assert.equal(readPrompt(piLevel, undefined)?.kind, "raw");
  assert.deepEqual(keysFor(piLevel).map(k => k.key), ["enter", "esc", "up", "down"]);
  assert.equal(readPrompt(codexPlan, undefined)?.kind, "menu");
});
