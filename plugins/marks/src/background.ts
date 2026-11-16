// Draws a page's layers of marks when it gets a new address, and while it
// loads as soon as it has a title (the page waits for its document; images
// and trackers can keep a page loading for many seconds), again once it has
// fully loaded (a reload changes neither address nor title), and when a layer
// of its marks is added, changed or deleted. Title changes of a loaded page
// (unread counts, timers) draw nothing. Layers the person turned off in the
// side panel are left out.

import type { Background, Client, Tab } from "@kan/plugin";
import { clear, draw, renderer } from "./draw.ts";
import { hiddenLayers, KIND, layerKey, markedURL, toDraw } from "./model.ts";

/** The tabs to draw, whether new marks animate, and whether a page with none
 * left needs its old marks taken away (one that just loaded has none). */
type Plan = { tabs: Tab[]; play: boolean; clearEmpty: boolean };

export default (async (event, kan) => {
  let plan: Plan;
  if (event.type === "tab.loaded") {
    plan = { tabs: [event.tab], play: false, clearEmpty: false };
  } else if (event.type === "tab.updated" && (event.changed.url !== undefined || event.tab.loading)) {
    // A new address without loading: a single-page app, whose old marks must go.
    plan = { tabs: [event.tab], play: false, clearEmpty: event.changed.url !== undefined && !event.tab.loading };
  } else if (event.type === "statement.changed" && event.kind === KIND) {
    const urls = new Set(event.urls);
    const tabs = (await kan.tab.list()).filter(t => urls.has(markedURL(t.url)) && t.loaded);
    plan = { tabs, play: event.change !== "deleted", clearEmpty: true };
  } else {
    return;
  }
  await drawAll(kan, plan);
}) satisfies Background;

async function drawAll(kan: Client, { tabs, play, clearEmpty }: Plan) {
  const hidden = hiddenLayers(localStorage);
  let script: string | undefined;
  const failures: string[] = [];
  for (const tab of tabs) {
    try {
      const layers = (await kan.statement.list({ kind: KIND, url: markedURL(tab.url) }))
        .filter(layer => !hidden.has(layerKey(layer)))
        .map(toDraw);
      if (layers.length) {
        script ??= await renderer(import.meta.url);
        await draw(kan, tab.id, layers, play, script);
      } else if (clearEmpty) {
        await clear(kan, tab.id);
      }
    } catch (error) {
      // One page that navigated away mid-run should not keep the others undrawn.
      failures.push(`tab ${tab.id}: ${error instanceof Error ? error.message : String(error)}`);
    }
  }
  if (failures.length) throw new Error(failures.join("; "));
}
