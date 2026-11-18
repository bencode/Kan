import type { AppStatus, KanProcess, Tab } from "@kan/plugin";

/** One process as the monitor shows it. */
export type Row = {
  pid: number;
  /** What the person reads first: a tab's title, "GPU", "Navigation panel". */
  label: string;
  /** The rest of what it runs, or its Chromium type. */
  detail: string;
  memory: number;
  /** Percent of one core since the previous reading; null on the first. */
  cpu: number | null;
  /** The tabs it runs, to switch to them. */
  tabs: Tab[];
};

export type Section = { name: string; rows: Row[] };

export type View = {
  sections: Section[];
  memory: number;
  /** null until there are two readings. */
  cpu: number | null;
  processes: number;
  /** Tabs with no process: not loaded yet, or discarded. */
  unloaded: Tab[];
};

/**
 * CPU use of each process between two readings, in percent of one core.
 * A pid seen before is the same process only if it started at the same time
 * (macOS reuses pids).
 */
export function cpuRates(previous: AppStatus | null, next: AppStatus): Map<number, number> {
  const rates = new Map<number, number>();
  if (!previous) return rates;
  const elapsed = next.at - previous.at;
  if (elapsed <= 0) return rates;
  const before = new Map(previous.processes.map(p => [p.pid, p]));
  for (const p of next.processes) {
    const old = before.get(p.pid);
    if (!old || old.started !== p.started) continue;
    rates.set(p.pid, Math.max(0, ((p.cpuTime - old.cpuTime) / elapsed) * 100));
  }
  return rates;
}

/** A page that is not a tab, by what it is: a plugin's panel or background, DevTools. */
export function pageLabel(url: string): string {
  const plugin = /^kan:\/\/([^/]+)\/(.*)$/.exec(url);
  if (plugin) {
    const [, id, path] = plugin;
    return path.startsWith("__kan/background.html") ? `${id} background` : `${id} panel`;
  }
  if (/\/devtools\/devtools_app\.html/.test(url) || url.startsWith("devtools://")) return "DevTools";
  try {
    return new URL(url).host || url;
  } catch {
    return url;
  }
}

/** Chromium's process type in words: gpu-process → GPU, utility:network.mojom.NetworkService → Network. */
export function typeLabel(type: string): string {
  if (type === "browser") return "Kan";
  if (type === "gpu-process") return "GPU";
  if (type === "renderer") return "Renderer";
  if (type.startsWith("utility:")) {
    const name = type.slice("utility:".length).split(".").pop()!.replace(/Service$/, "");
    return name.replace(/([a-z])([A-Z])/g, "$1 $2") || "Utility";
  }
  return type;
}

function tabTitle(tab: Tab): string {
  return tab.title || tab.url || `Tab ${tab.id}`;
}

/** Group a reading for display: Kan itself, tabs, Kan's own pages, Chromium's helpers. */
export function describe(status: AppStatus, tabs: Tab[], previous: AppStatus | null): View {
  const rates = cpuRates(previous, status);
  const byID = new Map(tabs.map(t => [t.id, t]));
  const kan: Row[] = [], tabRows: Row[] = [], pageRows: Row[] = [], helpers: Row[] = [];
  const running = new Set<number>();

  for (const p of status.processes) {
    const own = (p.tabs ?? []).flatMap(id => byID.get(id) ?? []);
    own.forEach(t => running.add(t.id));
    const pages = (p.pages ?? []).map(pageLabel);
    const row = (label: string, detail: string): Row =>
      ({ pid: p.pid, label, detail, memory: p.memory, cpu: previous ? rates.get(p.pid) ?? null : null, tabs: own });

    if (p.type === "browser") kan.push(row("Kan", "the app: windows, history, commands"));
    else if (own.length) {
      const more = [...own.slice(1).map(tabTitle), ...pages];
      tabRows.push(row(tabTitle(own[0]), more.length ? `also ${more.join(", ")}` : hostOf(own[0])));
    } else if (pages.length) pageRows.push(row(pages[0], pages.slice(1).join(", ")));
    else if (p.type === "renderer") helpers.push(row("Renderer", "no page yet: Chromium's spare, or a page starting"));
    else helpers.push(row(typeLabel(p.type), p.type));
  }

  const heaviest = (rows: Row[]) => rows.sort((a, b) => b.memory - a.memory);
  const sections = [
    { name: "Kan", rows: kan },
    { name: "Tabs", rows: heaviest(tabRows) },
    { name: "Kan pages", rows: heaviest(pageRows) },
    { name: "Chromium", rows: heaviest(helpers) },
  ].filter(s => s.rows.length);

  return {
    sections,
    memory: sum(status.processes),
    cpu: previous ? [...rates.values()].reduce((a, b) => a + b, 0) : null,
    processes: status.processes.length,
    unloaded: tabs.filter(t => !running.has(t.id)),
  };
}

function sum(processes: KanProcess[]): number {
  return processes.reduce((total, p) => total + p.memory, 0);
}

function hostOf(tab: Tab): string {
  try {
    return new URL(tab.url).host || tab.url;
  } catch {
    return tab.url;
  }
}

export function formatBytes(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${(bytes / 1024 ** 3).toFixed(2)} GB`;
  if (bytes >= 1024 ** 2) return `${(bytes / 1024 ** 2).toFixed(bytes >= 100 * 1024 ** 2 ? 0 : 1)} MB`;
  return `${Math.round(bytes / 1024)} KB`;
}

export function formatCPU(percent: number | null): string {
  if (percent === null) return "–";
  return percent >= 10 ? `${Math.round(percent)}%` : `${percent.toFixed(1)}%`;
}
