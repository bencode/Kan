// A PDF's own table of contents (its bookmarks), as a flat list of sections
// and subsections, each with the page it starts on. Adapted from Gamma
// Reader's pdf-outline.tsx.

import type { PDFDocumentProxy } from "pdfjs-dist";

export type OutlineEntry = { key: string; title: string; depth: number; page?: number };

/** The parts of a PDF document the outline reads. */
export type OutlineSource = Pick<PDFDocumentProxy, "getOutline" | "getDestination" | "getPageIndex" | "numPages">;

type Raw = { title: string; dest: unknown; items: Raw[] };

const isObject = (value: unknown): value is Record<string, unknown> => typeof value === "object" && value !== null;

function raw(value: unknown): Raw | null {
  if (!isObject(value) || typeof value.title !== "string") return null;
  return {
    title: value.title.trim() || "（无标题）",
    dest: value.dest,
    items: Array.isArray(value.items) ? value.items.flatMap(item => raw(item) ?? []) : [],
  };
}

/** The page (from 1) a bookmark points to; none when it cannot be resolved. */
async function pageOf(pdf: OutlineSource, entry: Raw): Promise<number | undefined> {
  try {
    const dest: unknown = typeof entry.dest === "string" ? await pdf.getDestination(entry.dest) : entry.dest;
    if (!Array.isArray(dest)) return undefined;
    const target: unknown = dest[0];
    const index = typeof target === "number" ? target
      : isObject(target) && typeof target.num === "number" && typeof target.gen === "number"
        ? await pdf.getPageIndex({ num: target.num, gen: target.gen })
        : undefined;
    return index !== undefined && index >= 0 && index < pdf.numPages ? index + 1 : undefined;
  } catch (error) {
    console.error(`outline: cannot find the page of "${entry.title}"`, error);
    return undefined;
  }
}

async function flatten(pdf: OutlineSource, entries: Raw[], depth: number, parent: string): Promise<OutlineEntry[]> {
  const groups = await Promise.all(entries.map(async (entry, index) => {
    const key = parent ? `${parent}.${index}` : String(index);
    const page = await pageOf(pdf, entry);
    return [{ key, title: entry.title, depth, page }, ...await flatten(pdf, entry.items, depth + 1, key)];
  }));
  return groups.flat();
}

/** The document's sections in reading order; [] when it has no bookmarks. */
export async function outline(pdf: OutlineSource): Promise<OutlineEntry[]> {
  const items: unknown = await pdf.getOutline();
  return Array.isArray(items) ? flatten(pdf, items.flatMap(item => raw(item) ?? []), 0, "") : [];
}

/** The section the reader is in: the last one starting on or before this page. */
export function current(entries: OutlineEntry[], page: number): string | undefined {
  return entries.filter(e => e.page !== undefined && e.page <= page).at(-1)?.key;
}
