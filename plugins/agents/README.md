# Agents

Talk to the coding agents herdr runs without leaving the page. Off by default: add `"agents"` to `plugins.enabled` in `config.json`, then press Cmd+Shift+K (View > Agents) or open `kan://agents/`.

- **One session at a time**: the one chosen last while it lives, else the one active most recently. With none, the panel offers to start one.
- **As a chat**, from the agent's own session file, read as it grows (only its last 768 KB at first): what you said on the right, its answers as Markdown with math and highlighted code. What it did on the way (tool calls, thinking, words in between) shows a line each while it works and folds to "Worked 43s · 3 steps" once done; the files it changed are listed under the answer. Claude Code (`~/.claude/projects/…/<id>.jsonl`), Codex (`~/.codex/sessions/…/rollout-…-<id>.jsonl`, found from the UUIDv7's time) and pi (the path herdr reports); other kinds, or a session whose file is not there yet, show what the terminal shows.
- **Waiting on you**: what it asks takes the composer's place, with its options to click or press by number, a row for an answer of your own, and the command or plan it is about. Claude Code's questions (AskUserQuestion) come from its record, one after another, with a way back; permissions, plans and other agents' menus from the terminal. Show terminal, or a screen that is no such menu, gives the screen itself and keys (Enter, Esc, arrows, digits, y, n). Number keys do not answer while you have something written.
- **The bar** says how the session is: working and for how long, needing you, or when it was done or stopped. "1 waiting" beside it is another session that needs you, a click away.
- **Writing**: Return sends (`agent.prompt`), Shift+Return is a new line. While it works, what you send shows as queued until it takes it, and the button (or Esc) stops it.
- **Other sessions** are in the switcher (the name at the top): by folder, the ones waiting on you first, filtered as you type. New session, at its top, starts one: an agent of a kind in a folder, in a new herdr workspace.

Claude Code run with another config folder (`CLAUDE_CONFIG_DIR`, as account switchers do) keeps its sessions there; list such folders in Kan's `config.json` and they are looked in after `~/.claude`:

```json
{"plugins": {"settings": {"agents": {"claude_dirs": ["~/.claude-work"]}}}}
```

It talks to herdr's socket (`~/.config/herdr/herdr.sock`, listed in the manifest's `sockets`) through Kan's `socket.request`, and reads session files through `_kan/fetch` (file://, in parts).

| Path | What |
|---|---|
| `src/herdr.ts` | herdr's API over `socket.request` |
| `src/chat/` | Session files to turns, per kind: Isbell's model (`web/src/model/chat`), with its tests |
| `src/ask/` | What an agent asks, from its record and terminal, and an answer as keys: Isbell's `claude-ask` and `terminal-prompt`, with their tests, and `answer.ts` |
| `src/session-file.ts` | Where each kind keeps its sessions (tested) |
| `src/follow.ts` | A file read as it grows, with Range |
| `src/steps.ts` | A turn split into what was done on the way, the answer and the changed files (tested) |
| `src/markdown.ts`, `src/math.ts` | Answers as Markdown, raw HTML escaped, links only to the web; code by highlight.js, LaTeX to MathML by temml (tested) |
| `src/model.ts` | Which session, grouping, names, the page line (tested) |
| `src/App.svelte` | The bar and which view |
| `src/zoom.ts` | Cmd+Plus, Cmd+Minus and Cmd+0 with the cursor in the panel size the panel, not the page |
| `src/Session.svelte`, `src/Conversation.svelte`, `src/Steps.svelte`, `src/Composer.svelte`, `src/Asking.svelte` | A session as a chat, writing to it, and answering it |
| `src/Switcher.svelte`, `src/NewSession.svelte` | The other views |
