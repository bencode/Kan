# @kan/plugin

A typed client for Kan: every command in Kan's command table as `kan.<group>.<verb>(params)`, named as in the `kan` CLI. `kan tab open https://example.com --background` is `kan.tab.open({ url: "https://example.com", background: true })`. A plugin can do what an agent can: it is the same command table, with the same checks and errors.

## In a plugin page

```ts
import { createClient } from "@kan/plugin";

const kan = createClient();          // uses the bridge Kan gives kan://<plugin>/ pages

const tabs = await kan.tab.list();   // Tab[]
const graph = await kan.history.graph({ tab: tabs[0].id });
await kan.group.add({ group: 2, tabs: [5] });

const off = kan.on("tab.updated", e => {   // { tab, url?, title?, loading? }
  if (e.url) refresh();
});
```

`kan.call(method, params)` runs any command by name. Errors reject with Kan's message.

The page must be opened in Kan at `kan://<plugin>/`: only there does the bridge exist (Vite's dev server cannot provide it; use `vite build --watch`).

## From Node

```ts
import { createClient } from "@kan/plugin";
import { socketTransport } from "@kan/plugin/node";

const kan = createClient({ transport: socketTransport() });  // $KAN_SOCKET, $KAN_HOME, or the installed Kan
console.log(await kan.history.time({ per: "host" }));
```

Pages it opens are recorded as `agent:<name>` with `$KAN_AGENT` (or `socketTransport(path, name)`). There are no events over the socket.

## How it is made

| Path | What |
|---|---|
| `commands.json` | The command table, as `kan help --json` prints it; `scripts/bundle.sh` refreshes it |
| `scripts/gen.mjs` | Generates `src/gen/<group>.ts`: one method per command, parameter types and docs from the table |
| `src/types.ts`, `src/results.ts` | Result types of the common commands (the table does not describe results); others are `unknown` |
| `src/transport.ts`, `src/node.ts` | How requests reach Kan: the page's bridge, or the socket |
| `test/types.ts` | Type checks: correct calls compile, wrong names, types and missing parameters do not |

```sh
npm install
npm run build    # generate, compile to dist/ (ES modules + .d.ts), check types
```

## A background

A plugin's background is the default export of an ES module its manifest names (`"background": {"script": "background.js", "events": [...]}`). Kan calls it once per event, in a fresh environment each time:

```ts
import type { Background } from "@kan/plugin";

export default (async (event, kan) => {
  if (event.type !== "tab.updated" || !event.changed.title || event.tab.group !== undefined) return;
  const groups = await kan.group.list();
  const match = groups.find(g => event.tab.title.includes(g.name));
  if (match) await kan.group.add({ group: match.id, tabs: [event.tab.id] });
}) satisfies Background;
```

Events: `tab.created` `{tab, opener?}`, `tab.updated` `{tab, changed: {url?, title?}}`, `tab.grouped` `{tab, from?, to?, by}`, each with `type` and `time`. `import type` leaves nothing behind at run time; `kan` is passed in.

It is a function, so a test calls it with a made-up event and a fake `kan` that implements only what it uses:

```ts
import type { Client } from "@kan/plugin";
import background from "../src/background.js";

const added: unknown[] = [];
const kan = { group: { list: async () => [{ id: 2, name: "Rust", color: "blue", collapsed: false, tabs: [] }],
                       add: async (p: unknown) => { added.push(p); } } } as unknown as Client;
await background({ type: "tab.updated", time: 0, changed: { title: "Rust closures" },
                   tab: { id: 5, url: "https://…", title: "Rust closures", active: true, state: "ok",
                          loading: false, loaded: true, devtools: false, zoom: 100 } }, kan);
// added is [{ group: 2, tabs: [5] }]
```

Against a running Kan, `kan plugin run <id> '<event JSON>'` runs it once (with real effects) and replies with how long it took and any error.
