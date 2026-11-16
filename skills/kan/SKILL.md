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
statement add list update delete
plugin    run
cdp       call
```

- `kan help <group> [verb]` shows usage; `kan app commands` gives every command with typed parameters.
- `--tab N` targets a tab (default: the one the user sees). Set `KAN_AGENT=<your name>`: pages you open are recorded as yours.
- Kan may have several windows (`kan window list`); tabs and groups report their `window`. Commands without `--window` act on the window the user used last. `kan tab move N --window W` (or `kan group move G I --window W` for a group) moves it there without reloading.
- Open local files by path (`kan open report.html`). After editing a file the user has open, `kan page reload --tab N`. Keep files worth keeping in the `library` folder from `kan app info`.
- Open tabs with `--background`; the visible tab belongs to the user.
- Statements are what you say about a page, kept in Kan: `kan statement add <kind> '<json body>' --tab N`. Kan records who and when; the kind's plugin decides what the body means. List them with `kan statement list --tab N [--kind K]`; change or remove your own with `update` / `delete`.
- Annotate a page the user is reading, as on a blackboard: read it with `kan page text --tab N`, then add a layer of marks with `kan statement add marks.layer '<layer>' --tab N`. Each pass is a new layer (the user can turn layers off or delete them in the Marks side panel); improve your own with `kan statement update <id> '<layer>'`. The page draws it a moment later (and animates it): after about two seconds, check `kan page eval "window.__kanMarks?.state()" --tab N`, and once your layer's id shows up in `drawn`, `missing` or `invalid` (ask again if it does not yet), fix anything in `missing` (quote not found) or `invalid`.

  ```ts
  type Layer = { name?: string; marks: Mark[] };
  type Mark = {
    kind: "highlight" | "underline" | "strike" | "circle" | "box" | "bracket" | "arrow";
    at: Anchor;
    to?: Anchor;                    // required for arrow: from at to here
    style?: "wave" | "double";      // underline only
    color?: "red" | "blue" | "green" | "orange" | "violet" | "yellow" | "pink";
    symbol?: "✓" | "✗" | "!" | "?";  // in the left margin
    step?: number;                  // 1, 2, …: numbered, drawn in this order; marks may share a step
    note?: string;                  // in the margin; **bold**, `code`, line breaks
  };
  type Anchor =
    | { quote: string; prefix?: string; suffix?: string; closest?: string; page?: number }  // closest: e.g. "pre", the element around it; page: in a PDF
    | { selector: string };
  ```

  Quote text exactly as `kan page text` gives it (case and spacing do not matter); add `prefix` or `suffix` when the quote occurs more than once: the text right before or after it, copied exactly, punctuation and quotation marks included. Circle a few words, bracket a paragraph, box a value, keep notes short: the user reads them beside the text.
- PDFs are read and marked a page at a time, never whole. Open one in Marks' PDF reader: `kan open "kan://marks/pdf.html?src=<encodeURIComponent(PDF address)>"` (any http(s) PDF; Kan fetches it for the reader). Then, with `kan page eval … --tab N` (calls wait while the PDF arrives; if `__kanPdf` is not there yet, the reader is still starting: ask again):
  - `window.__kanPdf.info()`: `{ title, pages, outline: [{ title, depth, page? }] }`, the PDF's own table of contents;
  - `window.__kanPdf.text(n)`: page `n`'s text; read only the pages you need (`kan page text` gives only the pages laid out so far).

  Mark it under the PDF's own address, not the reader's: `kan statement add marks.layer '<layer>' --url <PDF address>`, every quote with its `page` (copied from `text(page)`). Marks on pages not yet shown are `pending` in `__kanMarks.state()` while their page's text is laid out, then `drawn`.
- Plugins are pages that drive Kan: a folder with `index.html` and `manifest.json` in the `directory` from `kan app plugins`, opened at `kan://<folder>/`, where `await kan.call("<group>.<verb>", {params})` runs any command and `kan.on("tab.activated" | "tab.updated" | "statement.changed", handler)` follows the user's tabs and what is said about pages. Add `"side_panel": {"default_path": "panel.html"}` to show it beside the page (`kan panel open <id>`).
