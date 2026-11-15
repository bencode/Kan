// The page graph as a forest: each page under the page that first led to it.
// Both views draw from this.

import type { Graph, GraphEdge, GraphNode } from "./kan";

export interface Page extends GraphNode {
  /** Site shown under the title ("file" for local files). */
  host: string;
  /** Title, told apart from other pages with the same title. */
  label: string;
  /** Edges out of the page, oldest first. */
  out: GraphEdge[];
  /** When the page was first seen (pages only reached from before the range: 0). */
  start: number;
  depth: number;
}

export interface Forest {
  pages: Map<number, Page>;
  /** The page that first led to each page, and how. */
  parent: Map<number, { id: number; edge: GraphEdge }>;
  /** Depth-first, roots in time order: the order of the Path view. */
  order: Page[];
}

export function forest(graph: Graph): Forest {
  const pages = new Map<number, Page>();
  for (const n of graph.nodes) {
    const url = parse(n.url);
    const host = !url ? n.url : url.protocol === "file:" ? "file" : url.host;
    pages.set(n.id, { ...n, host, label: n.title || host, out: [], start: n.first ?? 0, depth: -1 });
  }
  for (const e of [...graph.edges].sort((a, b) => a.first - b.first)) pages.get(e.from)?.out.push(e);

  // Single-page apps give many pages one title: add the part of the address
  // that tells them apart.
  const count = new Map<string, number>();
  for (const p of pages.values()) count.set(p.title, (count.get(p.title) ?? 0) + 1);
  for (const p of pages.values()) {
    const url = parse(p.url);
    if (!url || (count.get(p.title) ?? 0) < 2) continue;
    const last = decodeURIComponent(url.pathname).split("/").filter(Boolean).pop() || url.search || url.host;
    p.label = p.title ? `${last} · ${p.title}` : last;
  }

  // Pages nothing earlier led to start a tree, in time order; going back to a
  // page already placed (a cycle) adds no branch.
  const parent: Forest["parent"] = new Map();
  const order: Page[] = [];
  const place = (p: Page, depth: number) => {
    p.depth = depth;
    order.push(p);
    for (const e of p.out) {
      const child = pages.get(e.to);
      if (!child || child.depth >= 0) continue;
      parent.set(child.id, { id: p.id, edge: e });
      place(child, depth + 1);
    }
  };
  for (const p of [...pages.values()].sort((a, b) => a.start - b.start)) if (p.depth < 0) place(p, 0);
  return { pages, parent, order };
}

/** A row of the Path view: a page, or a link to a page shown elsewhere. */
export type PathRow =
  | { type: "page"; page: Page; tabEdge: boolean; search?: string }
  | { type: "also"; page: Page; depth: number; tabEdge: boolean; key: string };

/** The Path view's rows: the forest depth-first, and under each page the
 * other pages it led to that sit elsewhere in the tree. */
export function pathRows({ pages, parent, order }: Forest): PathRow[] {
  const above = (id: number) => {
    const set = new Set<number>();
    for (let p = parent.get(id); p; p = parent.get(p.id)) set.add(p.id);
    return set;
  };
  const rows: PathRow[] = [];
  for (const page of order) {
    const edge = parent.get(page.id)?.edge;
    rows.push({ type: "page", page, tabEdge: edge?.kind === "tab", search: edge?.search ?? page.searched });
    // Where else the page led, other than back to where you came from.
    const ancestors = above(page.id);
    for (const e of page.out) {
      const to = pages.get(e.to);
      if (!to || e.to === page.id || parent.get(e.to)?.id === page.id || ancestors.has(e.to)) continue;
      rows.push({ type: "also", page: to, depth: page.depth + 1, tabEdge: e.kind === "tab", key: `${page.id}>${to.id}:${e.kind}` });
    }
  }
  return rows;
}

function parse(url: string): URL | null {
  try {
    return new URL(url);
  } catch {
    return null;
  }
}

/** "14:05", or "Nov 14 14:05" for another day. */
export function clock(ms: number): string {
  const date = new Date(ms);
  const hm = date.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", hour12: false });
  return date.toDateString() === new Date().toDateString()
    ? hm
    : `${date.toLocaleDateString([], { month: "short", day: "numeric" })} ${hm}`;
}

/** "45 s", "12 min", "3 h 5 min". */
export function duration(ms: number): string {
  const s = Math.round(ms / 1000);
  if (s < 60) return `${s} s`;
  const min = Math.round(s / 60);
  if (min < 60) return `${min} min`;
  return `${Math.floor(min / 60)} h${min % 60 ? ` ${min % 60} min` : ""}`;
}
