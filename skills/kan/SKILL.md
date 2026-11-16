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
devtools  open close toggle inspect console
omnibox   suggest
window    list new close show shot address tabs-vertical tabs-collapse
panel     open close toggle
plugin    run
cdp       call
```

- `kan help <group> [verb]` shows usage; `kan app commands` gives every command with typed parameters.
- `--tab N` targets a tab (default: the one the user sees). Set `KAN_AGENT=<your name>`: pages you open are recorded as yours.
- Kan may have several windows (`kan window list`); tabs and groups report their `window`. Commands without `--window` act on the window the user used last. `kan tab move N --window W` (or `kan group move G I --window W` for a group) moves it there without reloading.
- Open local files by path (`kan open report.html`). After editing a file the user has open, `kan page reload --tab N`. Keep files worth keeping in the `library` folder from `kan app info`.
- Open tabs with `--background`; the visible tab belongs to the user.
- Plugins are pages that drive Kan: a folder with `index.html` and `manifest.json` in the `directory` from `kan app plugins`, opened at `kan://<folder>/`, where `await kan.call("<group>.<verb>", {params})` runs any command and `kan.on("tab.activated" | "tab.updated", handler)` follows the user's tabs. Add `"side_panel": {"default_path": "panel.html"}` to show it beside the page (`kan panel open <id>`).
