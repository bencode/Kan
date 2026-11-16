// Type checks for the generated client (tsc only, never run). Correct calls
// must compile; each @ts-expect-error line must fail to compile.

import {
  createClient, type Background, type Graph, type Statement, type Tab, type Transport, type BrowserWindow,
} from "../src/index.js";

const transport: Transport = { call: async () => null };
const kan = createClient({ transport });

export async function correct() {
  const tabs: Tab[] = await kan.tab.list();
  const graph: Graph = await kan.history.graph({ tab: tabs[0].id, depth: 2 });
  await kan.tab.open({ url: "https://example.com", background: true });
  await kan.tab.open();
  await kan.group.add({ group: 2, tabs: [5, 6] });
  await kan.history.time({ per: "host", limit: 5 });
  await kan.window.tabsVertical();
  const info = await kan.app.info();
  const open: boolean = info.panelOpen;
  const any: unknown = await kan.page.eval({ expression: "document.title" });
  const viaCall: Tab[] = await kan.call("tab.list");
  const windows: BrowserWindow[] = await kan.window.list();
  await kan.tab.move({ tab: tabs[0].id, window: windows[0].id });
  const here: Tab[] = await kan.tab.list({ window: info.window });
  const off = kan.on("tab.updated", e => { const url: string | undefined = e.url; void url; });
  off();
  const said: Statement = await kan.statement.add({ kind: "marks.layer", body: { marks: [] }, tab: tabs[0].id });
  const layers: Statement[] = await kan.statement.list({ kind: "marks.layer", url: said.targets[0].url });
  await kan.statement.update({ id: said.id, body: { marks: [] } });
  const offSaid = kan.on("statement.changed", e => { const urls: string[] = e.urls; void urls; });
  offSaid();
  return { graph, open, any, viaCall, here, layers };
}

export async function wrong() {
  // @ts-expect-error unknown parameter name
  await kan.tab.open({ address: "https://example.com" });
  // @ts-expect-error wrong parameter type
  await kan.group.add({ group: "2" });
  // @ts-expect-error missing required parameter
  await kan.page.eval({});
  // @ts-expect-error a required parameter means params are required
  await kan.page.eval();
  // @ts-expect-error unknown command
  await kan.tab.explode();
  // @ts-expect-error unknown method name
  await kan.call("tab.explode");
  // @ts-expect-error result is typed
  const n: number = await kan.tab.list();
  // @ts-expect-error unknown event
  kan.on("tab.exploded", () => {});
  return n;
}

// A background, written as plugins write it.
export const background = (async (event, kan) => {
  if (event.type === "tab.updated") {
    const title: string | undefined = event.changed.title;
    void title;
  } else if (event.type === "tab.grouped") {
    const by: string = event.by;
    void by;
  }
  if (event.type === "statement.changed") {
    const change: "added" | "updated" | "deleted" = event.change;
    void change;
    return;
  }
  const groups = await kan.group.list();
  if (groups.length) await kan.group.add({ group: groups[0].id, tabs: [event.tab.id] });
}) satisfies Background;

// @ts-expect-error a background must take the event and return a promise
export const notBackground = ((event: string) => event) satisfies Background;

export const wrongEvent = (async event => {
  // @ts-expect-error no such event
  if (event.type === "tab.exploded") return;
}) satisfies Background;
