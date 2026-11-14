---
name: kan
description: Drive the Kan browser the user has open. Use for anything about their browser, tabs, tab groups, pages they have open or visited (read, open, find, screenshot, run JavaScript), or their browsing history.
---

# kan

`kan <group> <verb>` controls the running Kan browser. Output is JSON.

```text
app       info config commands key default-browser
tab       list open show close reopen next previous select move search discard
page      goto back forward reload stop zoom text eval shot wait kill source
group     list create add remove move rename color collapse expand ungroup close
history   search delete stats import
devtools  open close toggle inspect console
omnibox   suggest
window    shot address tabs-vertical tabs-collapse
cdp       call
```

- `kan help <group> [verb]` shows usage; `kan app commands` gives every command with typed parameters.
- `--tab N` targets a tab (default: the one the user sees). Set `KAN_AGENT=<your name>`: pages you open are recorded as yours.
- Open local files by path (`kan open report.html`); a page reloads when its file changes, so you can edit what the user is reading. Keep files worth keeping in the `library` folder from `kan app info`.
- Open tabs with `--background`; the visible tab belongs to the user.
