// Drawing a page's layers from outside it (the background and the side
// panel): render.js is sent into the page with page.eval, then told what to draw.

import type { Client } from "@kan/plugin";
import type { DrawLayer, MarkState } from "./model.ts";

/** render.js, from this plugin (kan://marks/render.js). */
export async function renderer(base: string): Promise<string> {
  const file = "render.js";  // a variable: Vite must not bundle it as an asset
  const response = await fetch(new URL(file, base));
  if (!response.ok) throw new Error(`render.js: ${response.status} ${response.statusText}`);
  return response.text();
}

/** Draw these layers on the tab's page once its document is there; `play` animates marks the page has not drawn yet. */
export async function draw(kan: Client, tab: number, layers: DrawLayer[], play: boolean, script: string): Promise<MarkState> {
  const expression = `${script}\n;window.__kanMarks.draw(${JSON.stringify(layers)}, ${play})`;
  return (await kan.page.eval({ tab, expression })) as MarkState;
}

/** Take this page's marks away, if it has any drawn (nothing is sent into a page that has none). */
export async function clear(kan: Client, tab: number): Promise<void> {
  await kan.page.eval({ tab, expression: "window.__kanMarks?.draw([], false) ?? null" });
}
