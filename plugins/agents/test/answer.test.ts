import { test } from "node:test";
import assert from "node:assert/strict";
import { answer, asked, readPrompt, type Io, type Reply } from "../src/ask/answer.ts";

const menu = (cursor: number, command = "rm notes.txt") => [
  "─".repeat(40), " Bash command", "╌".repeat(40), `   ${command}`, "╌".repeat(40), " Do you want to proceed?",
  ...["Yes", "Yes, and don't ask again", "No"].map((label, i) => ` ${i === cursor ? "❯" : " "} ${i + 1}. ${label}`),
  "", " Esc to cancel",
].join("\n");

async function give(reply: Reply, now = menu(0)) {
  const sent: string[] = [];
  const io: Io = { read: async () => now, send: async keys => sent.push(...keys), pause: async () => {}, live: () => true };
  const shown = readPrompt(menu(0), undefined);
  assert.ok(shown);
  return { outcome: await answer(io, shown, reply, undefined), sent };
}

test("a permission is asked by its question, the command apart", () => {
  const shown = readPrompt(menu(0), undefined);
  assert.ok(shown);
  const { title, detail } = asked(shown, undefined);
  assert.equal(title, "Do you want to proceed?");
  assert.equal(detail, "Bash command\n  rm notes.txt");
});

test("a choice goes as keys from where the cursor is", async () => {
  assert.deepEqual(await give({ kind: "pick", n: 3 }), { outcome: "sent", sent: ["down", "down", "enter"] });
  assert.deepEqual(await give({ kind: "cancel" }), { outcome: "sent", sent: ["esc"] });
});

test("two permissions that differ in the command alone are two questions", () => {
  const claude = (command: string[]) => [
    "─".repeat(40), " Bash command", "", ...command.map(line => `   ${line}`), "   Clean the build folder", "",
    " This command requires approval", "", " Do you want to proceed?", " ❯ 1. Yes", "   2. No", "", " Esc to cancel · Tab to amend",
  ];
  const codex = (command: string[]) => [
    "• I will clean up.", "", "  Would you like to run the following command?", "", ...command.map((line, i) => `  ${i ? " " : "$"} ${line}`), "",
    "› 1. Yes, proceed (y)", "  2. No (esc)", "", "  Press enter to confirm or esc to cancel",
  ];
  const long = Array.from({ length: 30 }, (_, i) => `echo ${i}`);
  const rests = [[], long, ["cat <<END", "--------", "* one", "> two", "END"]];
  for (const dialog of [claude, codex]) {
    for (const rest of rests) {
      const [build, work] = ["rm -rf build", "rm -rf ~/work"].map(first => readPrompt(dialog([first, ...rest]).join("\n"), undefined));
      assert.equal(build?.kind, "menu");
      assert.notEqual(build?.fingerprint, work?.fingerprint);
      assert.ok(build && asked(build, undefined).detail.includes("rm -rf build"));
    }
  }
});

test("no key goes to a question that is not the one shown", async () => {
  assert.deepEqual(await give({ kind: "pick", n: 1 }, menu(0, "rm -rf src")), { outcome: "changed", sent: [] });
  assert.deepEqual(await give({ kind: "cancel" }, "Done."), { outcome: "changed", sent: [] });
});

test("Codex's permission is asked by its first line, the reason and the command under it", () => {
  const shown = readPrompt([
    "  Would you like to run the following command?", "", "  Reason: may I write here?", "", "  $ touch a", "",
    "› 1. Yes, proceed (y)", "  2. No, and tell Codex what to do differently (esc)", "", "  Press enter to confirm or esc to cancel",
  ].join("\n"), undefined);
  assert.ok(shown);
  assert.deepEqual(asked(shown, undefined), {
    title: "Would you like to run the following command?", detail: "Reason: may I write here?\n\n$ touch a",
  });
});

test("words of one's own are sent once the screen shows them whole", async () => {
  const plan = (cursor: number, typed: string) => [
    "─".repeat(40), " Would you like to proceed?",
    ` ${cursor ? " " : "❯"} 1. Yes`, ` ${cursor ? "❯" : " "} 2. ${typed || "Tell Claude what to change"}`,
    "      shift+tab to approve with this feedback", "", " esc to cancel",
  ].join("\n");
  const screens = [plan(0, ""), plan(1, "fewer"), plan(1, "fewer steps")];
  const sent: string[][] = [];
  let reads = 0;
  const io: Io = {
    read: async () => screens[Math.min(reads++, 2)], send: async keys => { sent.push([...keys, `after ${reads} reads`]); },
    pause: async () => {}, live: () => true,
  };
  const shown = readPrompt(screens[0], undefined);
  assert.ok(shown);
  assert.equal(await answer(io, shown, { kind: "words", words: "fewer steps" }, undefined), "sent");
  assert.deepEqual(sent.map(keys => keys.at(0)), ["down", "f", "enter"]);
  assert.equal(sent.at(-1)?.at(-1), "after 3 reads");
});
