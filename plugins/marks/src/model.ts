// What a layer of marks is: the body of a "marks.layer" statement, as agents
// write it (skills/kan/SKILL.md) and as the page draws it. Kan stores the
// statement and never reads its body; this file is where its shape lives.

import type { Statement } from "@kan/plugin";

export const KIND = "marks.layer";

/** Where a mark is: a passage of the page's text (as `kan page text` gives
 * it; prefix and suffix tell repeated passages apart; closest takes the
 * element around it, e.g. "pre"; page, in a PDF, the page it is on, as
 * __kanPdf.text(page) gives it) or an element. */
export type Anchor =
  | { quote: string; prefix?: string; suffix?: string; closest?: string; page?: number }
  | { selector: string };

/** What the PDF reader offers on its page (kan://marks/pdf.html): agents
 * read a PDF a page at a time, never whole; render.js asks for the text
 * layers of the pages marks are on. */
export type PdfApi = {
  info(): Promise<{ title: string; pages: number; outline: { title: string; depth: number; page?: number }[] }>;
  text(page: number): Promise<string>;
  need(pages: number[]): void;
};

declare global {
  interface Window { __kanPdf?: PdfApi }
}

export const kinds = ["highlight", "underline", "strike", "circle", "box", "bracket", "arrow"] as const;
export const colors = ["red", "blue", "green", "orange", "violet", "yellow", "pink"] as const;
export const symbols = ["✓", "✗", "!", "?"] as const;
const styles = ["wave", "double"] as const;

export type Mark = {
  kind: (typeof kinds)[number];
  at: Anchor;
  /** An arrow from `at` to here; needed for kind "arrow". */
  to?: Anchor;
  /** For underline only. */
  style?: (typeof styles)[number];
  color?: (typeof colors)[number];
  symbol?: (typeof symbols)[number];
  /** The order the layer explains things in: a number shown once per step. */
  step?: number;
  /** **bold**, `code` and line breaks; everything else is plain text. */
  note?: string;
};

export type MarkLayer = { name?: string; marks: Mark[] };

/** A mark of a layer, by its place in the layer's list. */
export type Placed = { index: number; mark: Mark };
export type Invalid = { index: number; error: string };

/** A layer as the page draws it: its well-formed marks, and why the others are not. */
export type DrawLayer = { id: number; marks: Placed[]; invalid: Invalid[] };

const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const oneOf = <T extends string>(list: readonly T[], value: unknown): value is T =>
  typeof value === "string" && (list as readonly string[]).includes(value);

function anchorError(value: unknown, name: string): string | null {
  if (!isObject(value)) return `${name} must be an object with quote or selector`;
  if (typeof value.selector === "string") return value.selector ? null : `${name}.selector is empty`;
  if (typeof value.quote !== "string" || !value.quote.trim()) return `${name} needs a quote (text from the page) or a selector`;
  for (const key of ["prefix", "suffix", "closest"]) {
    if (value[key] !== undefined && typeof value[key] !== "string") return `${name}.${key} must be text`;
  }
  if (value.page !== undefined && !(Number.isInteger(value.page) && Number(value.page) >= 1)) {
    return `${name}.page must be a page number from 1`;
  }
  return null;
}

function markError(value: unknown): string | null {
  if (!isObject(value)) return "a mark must be an object";
  if (!oneOf(kinds, value.kind)) return `kind must be one of ${kinds.join(", ")}`;
  const at = anchorError(value.at, "at");
  if (at) return at;
  if (value.to !== undefined || value.kind === "arrow") {
    const to = anchorError(value.to, "to");
    if (to) return value.kind === "arrow" && value.to === undefined ? `kind "arrow" needs "to"` : to;
  }
  if (value.style !== undefined && (value.kind !== "underline" || !oneOf(styles, value.style))) {
    return `style is for underline: ${styles.join(" or ")}`;
  }
  if (value.color !== undefined && !oneOf(colors, value.color)) return `color must be one of ${colors.join(", ")}`;
  if (value.symbol !== undefined && !oneOf(symbols, value.symbol)) return `symbol must be one of ${symbols.join(" ")}`;
  if (value.step !== undefined && !(Number.isInteger(value.step) && (value.step as number) > 0)) {
    return "step must be a whole number from 1";
  }
  if (value.note !== undefined && typeof value.note !== "string") return "note must be text";
  return null;
}

/** A layer's body, sorted into the marks to draw and the ones that cannot be. */
export function check(body: unknown): { name: string; marks: Placed[]; invalid: Invalid[] } {
  if (!isObject(body) || !Array.isArray(body.marks)) {
    return { name: "", marks: [], invalid: [{ index: -1, error: "the body needs marks: a list" }] };
  }
  const marks: Placed[] = [], invalid: Invalid[] = [];
  body.marks.forEach((mark: unknown, index: number) => {
    const error = markError(mark);
    if (error) invalid.push({ index, error });
    else marks.push({ index, mark: mark as Mark });
  });
  return { name: typeof body.name === "string" ? body.name : "", marks, invalid };
}

export function toDraw(layer: Statement): DrawLayer {
  const { marks, invalid } = check(layer.body);
  return { id: layer.id, marks, invalid };
}

/** The address marks are kept under: without its #fragment (as Kan keeps statements). */
export function pageURL(url: string): string {
  const hash = url.indexOf("#");
  return hash < 0 ? url : url.slice(0, hash);
}

/** This plugin's PDF reader: kan://marks/pdf.html?src=<the PDF's address>. */
const reader = "kan://marks/pdf.html";

/** The address a tab's marks are kept under: the reader's are the PDF's it shows. */
export function markedURL(tabURL: string): string {
  const src = tabURL.startsWith(reader + "?") ? new URL(tabURL).searchParams.get("src") : null;
  return pageURL(src ?? tabURL);
}

// Which layers the person turned off: this plugin's own state (kan://marks
// pages share it), not part of the statements. A layer is known by id and
// time together: kan.db gives a deleted statement's id to the next one.
const hiddenKey = "marks.hidden";

export const layerKey = (layer: Pick<Statement, "id" | "time">) => `${layer.id}@${layer.time}`;

export function hiddenLayers(storage: Storage): Set<string> {
  const saved: unknown = JSON.parse(storage.getItem(hiddenKey) ?? "[]");
  return new Set(Array.isArray(saved) ? saved.filter((key): key is string => typeof key === "string") : []);
}

export function setHidden(storage: Storage, key: string, hidden: boolean): void {
  const keys = hiddenLayers(storage);
  if (hidden) keys.add(key);
  else keys.delete(key);
  storage.setItem(hiddenKey, JSON.stringify([...keys]));
}

/** What the page reports after drawing (window.__kanMarks.state()). */
export type MarkState = {
  drawn: { layer: number; index: number }[];
  missing: { layer: number; index: number; which: "at" | "to" }[];
  /** On a PDF page whose text is still being laid out; drawn once it is. */
  pending: { layer: number; index: number; page: number }[];
  invalid: { layer: number; index: number; error: string }[];
};
