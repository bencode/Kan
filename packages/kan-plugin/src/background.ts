// A plugin's background: a function Kan calls with each event its manifest
// names ("background": {"script", "events"}). Write it as the module's
// default export, checked with `satisfies Background`:
//
//   import type { Background } from "@kan/plugin";
//   export default (async (event, kan) => { … }) satisfies Background;
//
// Each run starts fresh: nothing in the module survives to the next event,
// so ask Kan (kan.tab.list(), kan.history.…) for what you need.

import type { Client } from "./index.js";
import type { Tab } from "./types.js";

/** A tab opened (not one restored with the session). */
export interface TabCreatedEvent {
  type: "tab.created";
  time: number;
  tab: Tab;
  /** The tab it was opened from. */
  opener?: number;
}

/** A tab's address or title changed. */
export interface TabUpdatedEvent {
  type: "tab.updated";
  time: number;
  tab: Tab;
  /** Only what changed. */
  changed: { url?: string; title?: string };
}

/** A tab's group changed: grouped, moved to another group, or ungrouped. */
export interface TabGroupedEvent {
  type: "tab.grouped";
  time: number;
  tab: Tab;
  /** The group it left. */
  from?: number;
  /** The group it is in now. */
  to?: number;
  /** Who moved it: "human", "agent:<name>", "plugin:<id>". */
  by: string;
}

export type BackgroundEvent = TabCreatedEvent | TabUpdatedEvent | TabGroupedEvent;

/** The function a background module exports by default. */
export type Background = (event: BackgroundEvent, kan: Client) => Promise<void>;
