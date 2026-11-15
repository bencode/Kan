// Kan's plugin bridge, typed. Kan gives the main frame of every kan:// page
// `window.kan`: `call` runs any command in Kan's command table (the same
// commands as the `kan` CLI, with the same errors), `on` listens to events.
// Only the commands and events this plugin uses are typed here.

export interface Tab {
  id: number;
  url: string;
  title: string;
  active: boolean;
  group?: number;
}

/** A page in history.graph. Times are Unix milliseconds. */
export interface GraphNode {
  id: number;
  url: string;
  title: string;
  /** Visits in the range; 0 for a page only reached from before it. */
  visits: number;
  first?: number;
  last?: number;
  /** Search terms that started the trail at this page. */
  searched?: string;
  /** Time actively looked at, when Kan timed it. */
  active_ms?: number;
  /** Tabs showing the page now. */
  tabs: number[];
}

/** One page leading to another: a link in the same tab, or a new tab. */
export interface GraphEdge {
  from: number;
  to: number;
  kind: "link" | "tab";
  first: number;
  count: number;
  /** Search terms between the two pages. */
  search?: string;
}

export interface Graph {
  nodes: GraphNode[];
  edges: GraphEdge[];
  /** The page the graph is drawn around, if one was given. */
  center?: number;
  truncated: boolean;
  since: number;
  until: number;
}

export interface TimeItem {
  url?: string;
  title?: string;
  host?: string;
  active_ms: number;
  visits: number;
}

export interface TimeReport {
  since: number;
  total_ms: number;
  items: TimeItem[];
}

export interface TabActivated {
  tab: number;
}

/** Only the fields that changed are present (Chrome's tabs.onUpdated). */
export interface TabUpdated {
  tab: number;
  url?: string;
  title?: string;
  loading?: boolean;
}

interface Events {
  "tab.activated": TabActivated;
  "tab.updated": TabUpdated;
}

interface Bridge {
  call(method: string, params?: Record<string, unknown>): Promise<unknown>;
  on<E extends keyof Events>(event: E, handler: (data: Events[E]) => void): () => void;
}

declare global {
  interface Window {
    kan?: Bridge;
  }
}

function bridge(): Bridge {
  if (!window.kan) throw new Error("window.kan is missing: open this page from Kan, at kan://navigation/");
  return window.kan;
}

const call = <T>(method: string, params: Record<string, unknown> = {}) =>
  bridge().call(method, params) as Promise<T>;

export const kan = {
  tabs: () => call<Tab[]>("tab.list"),
  showTab: (tab: number) => call("tab.show", { tab }),
  openTab: (url: string, background: boolean) => call("tab.open", { url, background }),
  graph: (params: { tab?: number; depth?: number; since?: number }) => call<Graph>("history.graph", params),
  time: (params: { per: "page" | "host"; limit?: number; since?: number }) => call<TimeReport>("history.time", params),
  on: <E extends keyof Events>(event: E, handler: (data: Events[E]) => void) => bridge().on(event, handler),
};
