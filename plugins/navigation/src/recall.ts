// Recall: the earlier days a page, or the resource it is part of (its
// repository, workspace, project), was visited. Composed in the panel from
// history.resources, history.search and history.graph; Kan has no recall
// command of its own.

import type { ResourceRef, Visit } from "@kan/plugin";
import { kan } from "./client";
import { forest } from "./model";

export type RecallPage = {
  url: string;
  title: string;
  active_ms: number;
  /** First visit that day. */
  first: number;
  /** The page Recall was asked about (or one with its title). */
  asked: boolean;
};

export type RecallDay = {
  /** Local midnight. */
  start: number;
  active_ms: number;
  /** In the order first visited. */
  pages: RecallPage[];
  /** The day's first visit to the resource, where its trail is looked up. */
  firstUrl: string;
};

export type Recall = {
  url: string;
  resource: ResourceRef | null;
  /** Newest first. */
  days: RecallDay[];
  /** More visits than were read: older days may be missing. */
  truncated: boolean;
};

/** What led into the resource on a day: a page, or a search. */
export type Entry = {
  /** The page's title. */
  from?: string;
  search?: string;
};

const READ = 2000;

export function startOfDay(ms: number): number {
  const d = new Date(ms);
  d.setHours(0, 0, 0, 0);
  return d.getTime();
}

/** The next local midnight (days are 23 or 25 hours when clocks change). */
function nextDay(start: number): number {
  const d = new Date(start);
  d.setDate(d.getDate() + 1);
  return d.getTime();
}

/** The resource the page is part of: the deepest, if several. */
async function resourceOf(url: string): Promise<ResourceRef | null> {
  const found = await kan.history.resources({ url });
  return found.sort((a, b) => b.url.length - a.url.length)[0] ?? null;
}

/** Visits worth recalling: not restored tabs, not search result pages. */
const counts = (v: Visit) => v.how !== "restore" && !v.search;

/** The earlier days (before `before`) of the page or its resource. */
export async function recall(url: string, before: number, days = 10): Promise<Recall> {
  const resource = await resourceOf(url);
  const visits = await kan.history.search(
    resource ? { resource: resource.id, until: before, limit: READ } : { url, until: before, limit: READ });
  const byDay = new Map<number, RecallDay>();
  const pagesOf = new Map<number, Map<string, RecallPage>>();
  for (const v of visits.filter(counts)) {
    const start = startOfDay(v.time);
    let day = byDay.get(start);
    if (!day) {
      if (byDay.size === days) break;
      day = { start, active_ms: 0, pages: [], firstUrl: v.url };
      byDay.set(start, day);
      pagesOf.set(start, new Map());
    }
    // Pages of one title are one row (a pull request's files and commits
    // tabs); it opens the address visited first.
    const pages = pagesOf.get(start)!;
    const key = v.title || v.url;
    let page = pages.get(key);
    if (!page) {
      page = { url: v.url, title: v.title, active_ms: 0, first: v.time, asked: false };
      pages.set(key, page);
    }
    page.url = v.url;
    page.asked ||= v.url === url;
    page.active_ms += v.active_ms ?? 0;
    // Newest first: the last one seen is the day's first.
    page.first = v.time;
    day.firstUrl = v.url;
    day.active_ms += v.active_ms ?? 0;
  }
  for (const [start, day] of byDay) day.pages = [...pagesOf.get(start)!.values()].sort((a, b) => a.first - b.first);
  return { url, resource, days: [...byDay.values()], truncated: visits.length === READ };
}

/** The latest visit before `before` to the page itself, else to its resource. */
export async function lastSeen(url: string, before: number):
  Promise<{ time: number; same: boolean; resource: ResourceRef | null } | null> {
  const [resource, own] = await Promise.all([
    resourceOf(url),
    kan.history.search({ url, until: before, limit: 20 }),
  ]);
  const mine = own.find(counts);
  if (mine) return { time: mine.time, same: true, resource };
  if (!resource) return null;
  const theirs = (await kan.history.search({ resource: resource.id, until: before, limit: 20 })).find(counts);
  return theirs ? { time: theirs.time, same: false, resource } : null;
}

/** How the person came to the resource that day: the page or search before
 * its first page, from that day's graph. */
export async function entry(day: RecallDay): Promise<Entry> {
  const graph = await kan.history.graph({ url: day.firstUrl, since: day.start, until: nextDay(day.start), depth: 1 });
  if (graph.center === undefined) return {};
  const { pages, parent } = forest(graph);
  const up = parent.get(graph.center);
  if (up) {
    return { from: pages.get(up.id)?.label, search: up.edge.search };
  }
  return { search: pages.get(graph.center)?.searched };
}
