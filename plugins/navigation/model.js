// Shared by the views: the page graph as a forest, and drawing helpers.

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

// Chrome's "switch to tab": a page that is open shows its tab; any other
// opens in a new tab (Cmd-click or middle-click: in the background).
function listen(element, node) {
  // activeTab: the tab the person sees (panel.js).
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
