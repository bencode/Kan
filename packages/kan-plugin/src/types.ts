// What common commands return. Times are Unix milliseconds.

/** A statement's page, and where on it (the shape is the statement kind's). */
export type StatementTarget = {
  url: string;
  anchor?: Record<string, unknown>;
};

/** Something a person, agent or plugin said about pages (kan statement).
 * Kan keeps kind, author, time and targets; the body's shape is defined by
 * whoever names the kind (a plugin, e.g. "marks.layer"). */
export type Statement = {
  id: number;
  kind: string;
  /** "human", "agent", "agent:<name>" or "plugin:<id>". */
  author: string;
  /** Unix ms. */
  time: number;
  body: Record<string, unknown>;
  targets: StatementTarget[];
};

export type Tab = {
  id: number;
  url: string;
  title: string;
  /** The tab its window shows. */
  active: boolean;
  /** The window it is in (BrowserWindow.id). */
  window: number;
  /** ok | crashed | unresponsive */
  state: string;
  loading: boolean;
  /** Loaded at least once (tabs restored at launch load when shown). */
  loaded: boolean;
  devtools: boolean;
  zoom: number;
  group?: number;
  /** Who last moved it into, out of or between groups: "human", "agent" or "agent:<name>",
   * "plugin:<id>" (kept by Kan); absent for a tab opened into a group and left there. */
  groupedBy?: string;
};

export type Group = {
  id: number;
  name: string;
  color: string;
  collapsed: boolean;
  /** Tab ids, in order. */
  tabs: number[];
  /** The window its tabs are in. */
  window: number;
};

/** A browser window, as window.list shows it. */
export type BrowserWindow = {
  id: number;
  /** The one the person used last: commands without --window act on it. */
  current: boolean;
  /** The tab it shows. */
  active: number | null;
  /** Tab ids, in order. */
  tabs: number[];
  /** Group ids, in order. */
  groups: number[];
};

/** What pages are part of (a repository, a workspace, a project), as Kan
 * finds it from addresses. A page can be part of several. */
export type ResourceRef = {
  id: number;
  /** The address the resource's pages are at or under. */
  url: string;
  /** The title of the page at that address, else its path. */
  title: string;
};

/** A resource in history.resources, with counts over its pages. */
export type Resource = ResourceRef & {
  pages: number;
  visits: number;
  last_visit?: number;
};

/** A visit in history.search. */
export type Download = {
  id: number;
  url: string;
  /** The file, in the Downloads folder. */
  path: string;
  name: string;
  state: "downloading" | "done" | "canceled" | "failed";
  received: number;
  /** Missing when the server does not say. */
  total?: number;
  /** The tab whose page started it. */
  tab?: number;
  /** Epoch ms. */
  started: number;
  ended?: number;
};

export type Visit = {
  id: number;
  url: string;
  title: string;
  time: number;
  /** human, agent, agent:<name> or plugin:<id> */
  actor: string;
  /** typed, link, search, back_forward, agent, restore, … */
  how: string;
  source: string;
  tab?: number;
  from_visit?: number;
  /** The visit in the tab that opened this one's tab. */
  opener_visit?: number;
  search?: string;
  /** Time actively looked at, when Kan timed it. */
  active_ms?: number;
  resources: ResourceRef[];
};

/** A page in history.graph. */
export type GraphNode = {
  id: number;
  url: string;
  title: string;
  /** Visits in the range; 0 for a page only on the trail. */
  visits: number;
  first?: number;
  last?: number;
  by: string[];
  /** Search terms that started the trail at this page. */
  searched?: string;
  active_ms?: number;
  /** Tabs showing the page now. */
  tabs: number[];
  resources: ResourceRef[];
};

/** One page leading to another: a link in the same tab, or a new tab. */
export type GraphEdge = {
  from: number;
  to: number;
  kind: "link" | "tab";
  first: number;
  count: number;
  search?: string;
};

export type Graph = {
  nodes: GraphNode[];
  edges: GraphEdge[];
  /** The page the graph is drawn around, when one was given. */
  center?: number;
  truncated: boolean;
  since: number;
  until: number;
};

export type TimeItem = {
  url?: string;
  title?: string;
  host?: string;
  resource?: ResourceRef;
  active_ms: number;
  visits: number;
};

export type TimeReport = {
  since: number;
  until?: number;
  total_ms: number;
  items: TimeItem[];
};

export type PageText = {
  tab: number;
  url: string;
  title: string;
  text: string;
};

/** One of Kan's processes, from app.status. */
export type KanProcess = {
  pid: number;
  /** browser (the app), renderer, gpu-process, utility:<service>, … */
  type: string;
  /** Bytes: the footprint Activity Monitor shows. */
  memory: number;
  /** Milliseconds of CPU (user + system) since the process started. */
  cpuTime: number;
  /** Epoch ms. */
  started?: number;
  /** Tabs this renderer runs. */
  tabs?: number[];
  /** Other pages it runs: side panels, DevTools, plugin backgrounds. */
  pages?: string[];
};

/** What Kan itself uses; read twice for CPU rates (Δ cpuTime / Δ at). */
export type AppStatus = {
  /** Epoch ms of this reading. */
  at: number;
  processes: KanProcess[];
  db?: { path: string; bytes: number; walBytes: number };
};

export type AppInfo = {
  version: string;
  cdpPort: number;
  defaultBrowser: boolean;
  library: string;
  tabsVertical: boolean;
  tabsCollapsed: boolean;
  /** The caller's window (a plugin page's own), else the one used last; panel and attention are its. */
  window: number;
  /** The tab that window shows, as tab.list reports it. */
  tab: Tab | null;
  /** The plugin in the side panel. */
  panel: string | null;
  panelOpen: boolean;
  /** What the person looks at: {tab, visit}, or why nothing (inactive, hidden, locked, idle, no page). */
  attention: { tab: number; visit: number } | string;
};

export type PluginInfo = {
  id: string;
  path: string;
  builtin: boolean;
  enabled: boolean;
  name?: string;
  version?: string;
  description?: string;
  icon?: string;
  sidePanel?: string;
  /** The popup under its toolbar button. */
  popup?: { url: string; shortcut?: string };
  /** The command that prints how agents use it (`kan plugin skill <id>`). */
  skill?: string;
  /** Why it does not load. */
  error?: string;
};

/** panel.open and panel.close: the plugin in the side panel. */
export type PanelState = {
  panel: string | null;
};

/** action.toggle: the plugin whose popup is now shown, and whether it is busy. */
export type ActionToggled = {
  popup: string | null;
  busy: boolean;
};

/** panel.toggle: also whether the panel is shown (with a plugin, or asking for one). */
export type PanelToggled = {
  panel: string | null;
  panelOpen: boolean;
};
