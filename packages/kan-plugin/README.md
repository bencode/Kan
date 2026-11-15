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
