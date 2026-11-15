// Navigation: views of where you have been, beside the page.
//
// Each view (path.js, …) loads its data for the tab the person sees and
// returns rows to draw; this file picks the view, follows the current tab
// through kan.on, and redraws only when the data changed.

const view = document.getElementById("view");
const views = { path: PathView };
let current = "path";
let activeTab = null;  // the tab the person sees
let shown = "";        // the data last drawn, to redraw only on change
let focus = null;      // the row it centred on, to scroll only when it changes
let timer = 0;

function refreshSoon() {
  clearTimeout(timer);
  timer = setTimeout(refresh, 150);
}

async function refresh() {
  try {
    const tabs = await kan.call("tab.list");
    const tab = tabs.find(t => t.active) ?? null;
    activeTab = tab?.id ?? null;
    const result = await views[current].load(tab);
    if (result.empty !== undefined) return empty(result.empty);
    const key = current + JSON.stringify(result.data);
    if (key === shown) return;
    const moved = result.focus !== focus;
    shown = key;
    focus = result.focus;
    const scroll = document.scrollingElement.scrollTop;
    view.replaceChildren(...views[current].draw(result.data));
    if (moved) view.querySelector(".current")?.scrollIntoView({ block: "center" });
    else document.scrollingElement.scrollTop = scroll;
  } catch (e) {
    empty(String(e?.message ?? e));
  }
}

function empty(text) {
  shown = "";
  focus = null;
  view.replaceChildren(el("div", "empty", text));
}

kan.on("tab.activated", refreshSoon);
// A new address, or a load that finished (its visit is written by then).
kan.on("tab.updated", e => { if ("url" in e || e.loading === false) refreshSoon(); });
refresh();
