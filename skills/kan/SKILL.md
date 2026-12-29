---
name: kan
description: Drive the Kan browser the user has open. Use for anything about their browser, tabs, tab groups, pages they have open or visited (read, open, find, screenshot, run JavaScript), or their browsing history.
---

# kan

`kan <group> <verb>` controls the running Kan browser. Output is JSON.

```text
app       info config plugins commands key default-browser
tab       list open show close reopen next previous select move search discard
page      goto back forward reload stop zoom text eval shot wait kill source
group     list create add remove move rename color collapse expand ungroup close
history   search graph time resources delete stats import
download  list
devtools  open close toggle inspect console
omnibox   suggest
window    list new close show shot address tabs-vertical tabs-collapse
panel     open close toggle
action    toggle busy
statement add list update delete
plugin    run
socket    request
cdp       call
```

- `kan help <group> [verb]` shows usage; `kan app commands` gives every command with typed parameters.
- `--tab N` targets a tab (default: the one the user sees). Set `KAN_AGENT=<your name>`: pages you open are recorded as yours.
- Kan may have several windows (`kan window list`); tabs and groups report their `window`. Commands without `--window` act on the window the user used last. `kan tab move N --window W` (or `kan group move G I --window W` for a group) moves it there without reloading.
- Open local files by path (`kan open report.html`). After editing a file the user has open, `kan page reload --tab N`. Keep files worth keeping in the `library` folder from `kan app info`.
- Open tabs you only read with `--background`; the visible tab belongs to the user, except to work in a page with agent-browser (next).
- To click, type or fill in a page, use agent-browser attached to Kan over CDP: `agent-browser --cdp <cdpPort from kan app info> …`. Work in a tab its window shows: in a background tab its clicks report success but never reach http(s) pages. `kan open <url>` (or `kan tab show N`), then in `agent-browser --cdp <port> tab list` take the last tab with that url (newest), select it with `tab tN`, and work there (`snapshot -i`, `click @eN`, `fill @eN …`). Its input does not move the user's mouse or take their keyboard, but they see the page change. Always select your tab first: agent-browser's list also holds Kan's hidden plugin pages, and the one it calls current may be one. Its `close` only disconnects; Kan keeps running.
- Downloads save to the Downloads folder without asking. After clicking a download, `kan download list` gives each file's `path` and `state` (`downloading`, `done`, `canceled`, `failed`), newest first: read the file once it is `done`.
- Statements are what you say about a page, kept in Kan: `kan statement add <kind> '<json body>' --tab N`. Kan records who and when; the kind's plugin decides what the body means. List them with `kan statement list --tab N [--kind K]`; change or remove your own with `update` / `delete`.
- When Kan seems slow or heavy, `kan app status` lists its processes with memory and CPU time, and which tabs each renderer runs.
- Plugins add abilities beyond these commands (marking up a page, reading a PDF, …): `kan app plugins` lists them, each with a description and whether it is `enabled`; before using one that has a `skill`, run `kan plugin skill <id>` and follow it.
- Plugins are pages that drive Kan: a folder with `index.html` and `manifest.json` in the `directory` from `kan app plugins`, opened at `kan://<folder>/`, where `await kan.call("<group>.<verb>", {params})` runs any command and `kan.on("tab.activated" | "tab.updated" | "statement.changed", handler)` follows the user's tabs and what is said about pages. Add `"side_panel": {"default_path": "panel.html"}` to show it beside the page (`kan panel open <id>`), with `"shortcut": "cmd+shift+k"` in it for a key that shows and hides it; list local Unix sockets in `"sockets": ["~/…/x.sock"]` for its pages to reach with `socket.request`. A manifest's `"side_panel"` puts a page beside the web page, its `"action"` under a toolbar button (see README, Plugins).
