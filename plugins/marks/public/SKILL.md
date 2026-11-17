# Marks: mark up a page or PDF for the user

Use it when the user asks you to annotate, mark up, highlight or explain a page or a PDF in Kan: you point things out on the page itself, as a teacher on a blackboard, and the user reads your marks beside the text. Explain in your reply as well; the marks show where.

## A page

1. Read it: `kan page text --tab N`.
2. Add a layer of marks: `kan statement add marks.layer '<layer>' --tab N`. Each pass is a new layer (the user can turn layers off or delete them in the Marks side panel); improve your own with `kan statement update <id> '<layer>'`.
3. The page draws it a moment later, stroke by stroke. After about two seconds, check `kan page eval "window.__kanMarks?.state()" --tab N`: once your layer's id shows up in `drawn`, `missing`, `pending` or `invalid` (ask again if it does not yet), fix anything in `missing` (quote not found) or `invalid` (with what is wrong).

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

Quote text exactly as you read it (case and spacing do not matter); add `prefix` or `suffix` when the quote occurs more than once: the text right before or after it, copied exactly, punctuation and quotation marks included. Circle a few words, bracket a paragraph, box a value, keep notes short: the user reads them beside the text.

## A PDF

PDFs are read and marked a page at a time, never whole.

1. Open it in Marks' PDF reader: `kan open "kan://marks/pdf.html?src=<encodeURIComponent(PDF address)>"` (any http(s) PDF, or a local one as `file:///…`; Kan fetches it for the reader).
2. Read it with `kan page eval … --tab N` (calls wait while the PDF arrives; if `__kanPdf` is not there yet, the reader is still starting: ask again):
   - `window.__kanPdf.info()`: `{ title, pages, outline: [{ title, depth, page? }] }`, the PDF's own table of contents;
   - `window.__kanPdf.text(n)`: page `n`'s text. Read only the pages you need; `kan page text` gives only the pages laid out so far.
3. Mark it under the PDF's own address, not the reader's: `kan statement add marks.layer '<layer>' --url <PDF address>`, every quote with its `page`, copied from `text(page)`.
4. Check `__kanMarks.state()` as for a page: marks on pages not yet shown are `pending` while their page's text is laid out, then `drawn`.
