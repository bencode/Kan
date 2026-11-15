// Path: how you got to the page you are on. history.graph around the current
// tab's page as a tree: each page under the page that first led to it (a link
// in the same tab, or a new tab opened from it, marked ↗).

const indent = depth => 8 + depth * 16;

const PathView = {
  /// The graph to draw for `tab`, or { empty: why }.
  async load(tab) {
    if (!tab || !/^(https?|file):/.test(tab.url)) return { empty: "Open a page to see how you got here." };
    try {
      const graph = await kan.call("history.graph", { tab: tab.id });
      return { data: graph, focus: graph.center };
    } catch (e) {
      const message = String(e?.message ?? e);
      return { empty: message.startsWith("not in history") ? "This page is not in today's history yet." : message };
    }
  },

  draw(graph) {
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
    return rows;
  },
};
