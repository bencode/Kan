// The page graph as a forest: each page under the page that first led to it.
// Both views draw from this.

import type { Graph, GraphEdge, GraphNode } from "@kan/plugin";

export type Page = GraphNode & {
  /** Site shown under the title ("file" for local files). */
  host: string;
  /** Title, told apart from other pages with the same title. */
  label: string;
  /** Edges out of the page, oldest first. */
  out: GraphEdge[];
  /** When the page was first seen (pages only reached from before the range: 0). */
  start: number;
  depth: number;
};

export type Forest = {
  pages: Map<number, Page>;
  /** The page that first led to each page, and how. */
  parent: Map<number, { id: number; edge: GraphEdge }>;
  /** Depth-first, roots in time order: the order of the Path view. */
  order: Page[];
};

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

/** A row of the Path view: a page, a link to a page shown elsewhere, or a
 * fold standing for the hidden pages under a page. */
export type PathRow =
  | { type: "page"; page: Page; tabEdge: boolean; search?: string; transit: boolean }
  | { type: "also"; page: Page; depth: number; tabEdge: boolean; key: string }
  | { type: "fold"; under: Page; count: number };

/**
 * The Path view's rows: the forest depth-first, folded so a long tree stays
 * short. Shown: roots, the path from the root to `center`, the pages each
 * page on that path led to, two levels under `center`, and the children of
 * pages the person unfolded. Under a shown page whose children are hidden,
 * one fold row counts what it hides.
 */
export function pathRows({ pages, parent, order }: Forest, center: number | undefined,
                         unfolded: ReadonlySet<number>): PathRow[] {
  const path = new Set<number>();
  for (let id: number | undefined = center; id !== undefined; id = parent.get(id)?.id) path.add(id);
  const below = (id: number, levels: number) => {
    for (let p = parent.get(id), n = 1; p && n <= levels; p = parent.get(p.id), n++) if (p.id === center) return true;
    return false;
  };
  const size = new Map<number, number>();
  for (const page of [...order].reverse()) {
    const up = parent.get(page.id)?.id;
    size.set(page.id, (size.get(page.id) ?? 0) + 1);
    if (up !== undefined) size.set(up, (size.get(up) ?? 0) + (size.get(page.id) ?? 0));
  }
  const shown = new Set<number>();
  const folded = new Set<number>();  // pages whose hidden children have a fold row
  const above = (id: number) => {
    const set = new Set<number>();
    for (let p = parent.get(id); p; p = parent.get(p.id)) set.add(p.id);
    return set;
  };
  const rows: PathRow[] = [];
  for (const page of order) {
    const up = parent.get(page.id);
    const visible = !up || (shown.has(up.id) &&
      (path.has(page.id) || path.has(up.id) || below(page.id, 2) || unfolded.has(up.id)));
    if (!visible) {
      if (up && shown.has(up.id) && !folded.has(up.id)) {
        folded.add(up.id);
        // A page with one child hidden has them all hidden (the path's are
        // always shown, and so are theirs): the fold counts its subtree.
        rows.push({ type: "fold", under: pages.get(up.id)!, count: (size.get(up.id) ?? 1) - 1 });
      }
      continue;
    }
    shown.add(page.id);
    const edge = up?.edge;
    rows.push({ type: "page", page, tabEdge: edge?.kind === "tab", search: edge?.search ?? page.searched,
                transit: isTransit(page.url) });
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

/** Sign-in, auth and redirect pages: kept in the path, drawn quietly. */
export function isTransit(url: string): boolean {
  const u = parse(url);
  if (!u) return false;
  return /\/(log-?in|sign-?in|signin|oauth2?|auth|sso|callback|redirect)(\/|$)/i.test(u.pathname)
    || /(^|&)(next|redirect|redirect_uri|redirect_url|return_to|returnTo|continue)=/.test(u.search.slice(1));
}

function parse(url: string): URL | null {
  try {
    return new URL(url);
  } catch {
    return null;
  }
}

/** "14:05", "Yesterday 14:05", or "Nov 12 14:05" for an earlier day. */
export function clock(ms: number): string {
  const date = new Date(ms);
  const hm = date.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", hour12: false });
  const day = new Date();
  if (date.toDateString() === day.toDateString()) return hm;
  day.setDate(day.getDate() - 1);
  if (date.toDateString() === day.toDateString()) return `Yesterday ${hm}`;
  return `${date.toLocaleDateString([], { month: "short", day: "numeric" })} ${hm}`;
}

/** "Today", "Yesterday", "Thu, Oct 12", or "Oct 12, 2025" for another year. */
export function day(ms: number): string {
  const date = new Date(ms);
  const now = new Date();
  const yesterday = new Date();
  yesterday.setDate(now.getDate() - 1);
  if (date.toDateString() === now.toDateString()) return "Today";
  if (date.toDateString() === yesterday.toDateString()) return "Yesterday";
  if (date.getFullYear() !== now.getFullYear()) {
    return date.toLocaleDateString([], { year: "numeric", month: "short", day: "numeric" });
  }
  return date.toLocaleDateString([], { weekday: "short", month: "short", day: "numeric" });
}

/** "45 s", "12 min", "3 h 5 min". */
export function duration(ms: number): string {
  const s = Math.round(ms / 1000);
  if (s < 60) return `${s} s`;
  const min = Math.round(s / 60);
  if (min < 60) return `${min} min`;
  return `${Math.floor(min / 60)} h${min % 60 ? ` ${min % 60} min` : ""}`;
}
