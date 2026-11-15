import type { Events } from "./events.js";

/** How requests reach Kan. The API is the same over every transport. */
export interface Transport {
  /** Run a command; rejects with Kan's error message. */
  call(method: string, params: object): Promise<unknown>;
  /** Listen to an event; returns a function that stops listening. */
  on?<E extends keyof Events>(event: E, handler: (data: Events[E]) => void): () => void;
}

/** What Kan gives a plugin page's main frame. */
interface Bridge {
  call(method: string, params?: object): Promise<unknown>;
  on(event: string, handler: (data: unknown) => void): () => void;
}

/** A plugin page (kan://<id>/…): the bridge Kan injects as window.kan.
 * Looked up on each use, so a page without it still loads and can show
 * the error. */
export function pageTransport(): Transport {
  const bridge = (): Bridge => {
    const found = (globalThis as { kan?: Bridge }).kan;
    if (!found) {
      throw new Error("Kan's plugin bridge is missing: open this page in Kan at kan://<plugin>/ "
        + "(Vite's dev server cannot provide it; use vite build --watch)");
    }
    return found;
  };
  return {
    call: async (method, params) => bridge().call(method, params),
    on: (event, handler) => bridge().on(event, handler as (data: unknown) => void),
  };
}
