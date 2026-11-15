// Navigation: how you got to the page you are on.
//
// Shows history.graph around the current tab's page as a tree: each page sits
// under the page that first led to it (a link in the same tab, or a new tab
// opened from it, marked ↗). Pages nothing earlier led to start a tree. The
// panel follows the current tab through kan.on.

const view = document.getElementById("view");
let activeTab = null;  // the tab whose page is shown
let shown = "";        // the graph last drawn, to redraw only on change
let center = null;     // its page, to scroll only when it changes
let timer = 0;

// ---- data --------------------------------------------------------------------

function refreshSoon() {
  clearTimeout(timer);
  timer = setTimeout(refresh, 150);
}

async function refresh() {
  try {
    const tabs = await kan.call("tab.list");
    const tab = tabs.find(t => t.active);
    activeTab = tab?.id ?? null;
    if (!tab || !/^(https?|file):/.test(tab.url)) return empty("Open a page to see how you got here.");
    let graph;
    try {
      graph = await kan.call("history.graph", { tab: tab.id });
    } catch (e) {
      const message = String(e?.message ?? e);
      return empty(message.startsWith("not in history") ? "This page is not in today's history yet." : message);
    }
    const key = JSON.stringify(graph.nodes) + JSON.stringify(graph.edges) + graph.center;
    if (key === shown) return;
    const moved = graph.center !== center;
    shown = key;
    center = graph.center;
    draw(graph, moved);
  } catch (e) {
    empty(String(e?.message ?? e));
  }
}

kan.on("tab.activated", refreshSoon);
// A new address, or a load that finished (its visit is written by then).
kan.on("tab.updated", e => { if ("url" in e || e.loading === false) refreshSoon(); });
refresh();

// ---- model -------------------------------------------------------------------

function model(graph) {
  const nodes = new Map(graph.nodes.map(n => [n.id, { ...n, out: [] }]));
  for (const e of [...graph.edges].sort((a, b) => a.first - b.first)) nodes.get(e.from)?.out.push(e);

  // A title several pages share (single-page apps) gets the part of the address
  // that tells them apart.
  const count = new Map();
  for (const n of nodes.values()) count.set(n.title, (count.get(n.title) ?? 0) + 1);
  for (const n of nodes.values()) {
    const url = parse(n.url);
    n.host = !url ? n.url : url.protocol === "file:" ? "file" : url.host;
    n.label = n.title || n.host;
    if (url && count.get(n.title) > 1) {
      const last = decodeURIComponent(url.pathname).split("/").filter(Boolean).pop() ?? "/";
      n.label = last + (n.title ? " · " + n.title : "");
    }
  }

  // Each page under the page that first led to it, in time order.
  const parent = new Map(), order = [];
  const visit = (n, depth) => {
    n.depth = depth;
    order.push(n);
    for (const e of n.out) {
      const child = nodes.get(e.to);
      if (!child || child.depth !== undefined) continue;
      parent.set(child.id, { id: n.id, edge: e });
      visit(child, depth + 1);
    }
  };
  for (const n of [...nodes.values()].sort((a, b) => a.first - b.first)) if (n.depth === undefined) visit(n, 0);
  return { nodes, parent, order };
}

function parse(url) {
  try { return new URL(url); } catch { return null; }
}

// ---- view --------------------------------------------------------------------

function empty(text) {
  shown = "";
  center = null;
  view.replaceChildren(el("div", "empty", text));
}

function draw(graph, moved) {
  const { nodes, parent, order } = model(graph);
  const ancestors = id => {
    const set = new Set();
    for (let p = parent.get(id); p; p = parent.get(p.id)) set.add(p.id);
    return set;
  };
  const rows = [];
  for (const n of order) {
    const edge = parent.get(n.id)?.edge;
    const row = el("div", "row" + (n.id === graph.center ? " current" : ""));
    row.style.paddingLeft = indent(n.depth) + "px";
    for (let d = 1; d <= n.depth; d++) {
      const guide = el("span", "guide");
      guide.style.left = indent(d) - 9 + "px";
      row.append(guide);
    }
    const kind = el("span", "kind", edge?.kind === "tab" ? "↗" : "");
    if (edge?.kind === "tab") kind.title = "Opened in a new tab";
    const line = el("div", "line");
    line.append(icon(n), el("span", "title", n.label));
    const search = edge?.search || n.searched;
    if (search) line.append(el("span", "chip", "⌕ " + search));
    if (n.tabs.length) line.append(Object.assign(el("span", "open"), { title: "Open in a tab" }));
    const meta = el("div", "meta", [time(n.first), n.host, n.visits > 1 ? `${n.visits} visits` : ""]
      .filter(Boolean).join(" · "));
    const body = el("div", "body");
    body.append(line, meta);
    row.append(kind, body);
    row.title = `${n.title}\n${n.url}`;
    listen(row, n);
    rows.push(row);

    // Where else this page led, other than back to where you came from.
    const above = ancestors(n.id);
    for (const e of n.out) {
      const to = nodes.get(e.to);
      if (!to || e.to === n.id || parent.get(e.to)?.id === n.id || above.has(e.to)) continue;
      const also = el("div", "also", (e.kind === "tab" ? "↗ " : "→ ") + "also " + to.label);
      also.style.paddingLeft = indent(n.depth + 1) + 12 + "px";
      listen(also, to);
      rows.push(also);
    }
  }
  if (graph.truncated) rows.push(el("div", "note", "Only the nearest pages are shown."));
  const scroll = document.scrollingElement.scrollTop;
  view.replaceChildren(...rows);
  if (moved) view.querySelector(".current")?.scrollIntoView({ block: "center" });
  else document.scrollingElement.scrollTop = scroll;
}

const indent = depth => 8 + depth * 16;

// Chrome's "switch to tab": a page that is open shows its tab; any other
// opens in a new tab (Cmd-click or middle-click: in the background).
function listen(element, node) {
  const open = background => {
    if (node.tabs.includes(activeTab)) return;
    const tab = node.tabs[0] ?? null;
    if (tab !== null) kan.call("tab.show", { tab });
    else kan.call("tab.open", { url: node.url, background });
  };
  element.addEventListener("click", e => open(e.metaKey));
  element.addEventListener("auxclick", e => { if (e.button === 1) open(true); });
}

function time(ms) {
  const date = new Date(ms), today = new Date();
  const hm = date.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", hour12: false });
  return date.toDateString() === today.toDateString() ? hm
    : date.toLocaleDateString([], { month: "short", day: "numeric" }) + " " + hm;
}

// The site's favicon, or its first letter on a colour of its own.
const colors = ["#e8710a", "#1a73e8", "#188038", "#d93025", "#9334e6", "#007b83", "#b06000", "#c5221f"];
function icon(node) {
  const span = el("span", "icon");
  let hash = 0;
  for (const c of node.host) hash = (hash * 31 + c.charCodeAt(0)) | 0;
  span.style.background = colors[Math.abs(hash) % colors.length];
  span.textContent = (node.host.replace(/^www\./, "")[0] ?? "?").toUpperCase();
  if (/^https?:/.test(node.url)) {
    const img = new Image();
    img.onload = () => { span.style.background = "none"; span.replaceChildren(img); };
    img.src = new URL("/favicon.ico", node.url).href;
  }
  return span;
}

function el(tag, className, text) {
  const element = document.createElement(tag);
  element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
}
