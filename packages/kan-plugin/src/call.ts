import type { Method } from "./gen/index.js";
import type { Results } from "./results.js";

/** What a command returns: typed for the common ones, unknown for the rest. */
export type Result<M extends string> = M extends keyof Results ? Results[M] : unknown;

/** Runs one command; the generated groups are built on it. */
export type Call = <M extends Method>(method: M, params?: object) => Promise<Result<M>>;
