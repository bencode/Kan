# Agents

Talk to the coding agents herdr runs without leaving the page. Off by default: add `"agents"` to `plugins.enabled` in `config.json`, then press Cmd+Shift+K (View > Agents) or open `kan://agents/`.

- **One session at a time**: the one chosen last while it lives, else the one active most recently. With none, the panel offers to start one.
- **As a chat**, from the agent's own session file, read as it grows (only its last 768 KB at first): what you said on the right, its answers as Markdown, each tool call on one line (open it for the output), runs of three or more folded into "N steps". Claude Code (`~/.claude/projects/…/<id>.jsonl`), Codex (`~/.codex/sessions/…/rollout-…-<id>.jsonl`, found from the UUIDv7's time) and pi (the path herdr reports); other kinds, or a session whose file is not there yet, show what the terminal shows.
- **Waiting on you**: the question as the terminal shows it, with keys to answer (Enter, Esc, arrows, digits, y, n).
- **Writing**: Return sends (`agent.prompt`), Shift+Return is a new line.
- **Other sessions** are in the switcher (the name at the top): by folder, the ones waiting on you first, filtered as you type. A red count says how many others wait on you. ＋ starts one: an agent of a kind in a folder, in a new herdr workspace. ↗ shows the session in herdr.

It talks to herdr's socket (`~/.config/herdr/herdr.sock`, listed in the manifest's `sockets`) through Kan's `socket.request`, and reads session files through `_kan/fetch` (file://, in parts).

| Path | What |
|---|---|
| `src/herdr.ts` | herdr's API over `socket.request` |
| `src/transcript.ts` | Session files to chat items, per kind; where each kind keeps them (tested) |
| `src/follow.ts` | A file read as it grows, with Range |
| `src/markdown.ts` | Answers as Markdown, raw HTML escaped, links only to the web |
| `src/model.ts` | Which session, grouping, names, the page line (tested) |
| `src/App.svelte` | The bar and which view |
| `src/Session.svelte`, `src/Switcher.svelte`, `src/NewSession.svelte` | The views |
