# Marks

A Kan plugin: a blackboard on the page. An agent reads a page (`kan page text`) and adds a layer of marks; the page draws them with rough.js, in SVG over the page, stroke by stroke in the layer's step order.

- **A layer** is a statement of kind `marks.layer` about the page, kept by Kan in `kan.db`; its body is `{ name?, marks: Mark[] }` (`src/model.ts`, and `public/SKILL.md` for agents: `kan plugin skill marks`). Each annotating pass is a new layer; nothing overwrites another's.
- **Marks are anchored to the page's text** (a quote, with the words before or after it when it occurs more than once) or to an element (a CSS selector), never to coordinates: they follow the text when the window is resized or the page reflows. A mark whose text is no longer on the page is listed as not found; a malformed one is listed with what is wrong; the others still draw.
- **The background** (`src/background.ts`) draws a page's layers as soon as the page has a title or a new address, again when it has fully loaded, and in every tab showing the page when one of its layers is added, changed or deleted: new marks animate, the rest appear at once. It sends `render.js` into the page with `page.eval`; the page keeps it as `window.__kanMarks` (`draw`, `state`, `reveal`, `replay`).
- **The side panel** lists the current page's layers, newest first. Turning a layer off is this plugin's own setting (`localStorage`, shared by its pages): the statement stays as written. Delete removes the statement. Click a mark to scroll to it; 重放 plays the layers again in order.
- **The PDF reader** (`pdf.html?src=<PDF address>`, `src/pdf/`) shows a PDF with pdf.js: its outline (the PDF's bookmarks), zoom, fit to width (kept as the window changes until zoomed by hand), the page being read. Kan fetches the PDF (`_kan/fetch`, see Kan's README): whole up to 5 MB, larger ones in parts as their pages are shown. A page's picture and text layer are made near the viewport, and a page's text layer when a mark is on it; a PDF is never laid out as text in full. Agents read it by page through `window.__kanPdf` (`info`, `text(page)`) and mark it under the PDF's own address with `page` on each quote; the reader's tab counts as that address (`markedURL`).

Known limits:

- marks on content that scrolls inside its own box, or on fixed elements, do not follow it;
- pages in cross-origin frames and drawn on canvas cannot be marked;
- notes take the margin beside the text, over whatever the page has there (on MDN, its table of contents);
- the page's own scripts can see `window.__kanMarks`;
- in the PDF reader: password-protected PDFs do not open; an underline sits a little low, as pdf.js's text boxes are taller than the letters; `kan page text` gives only the pages laid out so far;
- PDFs from `file://` addresses are not fetched yet.

```sh
npm install
npm run build    # check, test, build the panel and background, then render.js (rough.js bundled)
```
