// @kan/plugin: Kan's commands as a typed client, named as in the kan CLI:
// `kan tab open` is kan.tab.open(), `kan history graph` kan.history.graph().
// A plugin can do what an agent can: it is the same command table.

import type { Call, Result } from "./call.js";
import type { Events } from "./events.js";
import { groups, type Method } from "./gen/index.js";
import { pageTransport, type Transport } from "./transport.js";

export type * from "./background.js";
export type { Call, Result } from "./call.js";
export type * from "./events.js";
export type * from "./gen/index.js";
export type { Results } from "./results.js";
export type * from "./types.js";
export { pageTransport, type Transport } from "./transport.js";

export interface ClientOptions {
  /** How requests reach Kan; default: the plugin page's bridge. */
  transport?: Transport;
}

/** A client for Kan: `kan.<group>.<verb>(params)` for every command, plus
 * `kan.call(method, params)` and `kan.on(event, handler)`. */
export function createClient(options: ClientOptions = {}) {
  const transport = options.transport ?? pageTransport();
  const call: Call = (method, params) => transport.call(method, params ?? {}) as Promise<never>;
  return {
    ...groups(call),
    /** Any command by name, as `kan <group> <verb>` would run it. */
    call: <M extends Method>(method: M, params?: object): Promise<Result<M>> => call(method, params),
    /** Listen to an event (plugin pages); returns a function that stops listening. */
    on<E extends keyof Events>(event: E, handler: (data: Events[E]) => void): () => void {
      if (!transport.on) throw new Error(`kan.on("${event}"): events are not available over this transport`);
      return transport.on(event, handler);
    },
  };
}

export type Client = ReturnType<typeof createClient>;
