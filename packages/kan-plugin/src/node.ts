// @kan/plugin/node: the same client from Node, over Kan's socket, as the kan
// CLI talks to it. For agents' scripts and tests against a running Kan.

import { connect } from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";
import type { Transport } from "./transport.js";

/** Kan's socket: $KAN_SOCKET, else kan.sock in $KAN_HOME, else the installed Kan's. */
export function defaultSocket(): string {
  const env = process.env;
  if (env.KAN_SOCKET) return env.KAN_SOCKET;
  if (env.KAN_HOME) return join(env.KAN_HOME.replace(/^~/, homedir()), "kan.sock");
  return join(homedir(), "Library/Application Support/Kan/kan.sock");
}

/**
 * Requests over Kan's Unix socket, one JSON line each. `agent` names the
 * caller in history (agent:<name>), as $KAN_AGENT does for the CLI.
 * No events: kan.on is for plugin pages.
 */
export function socketTransport(path = defaultSocket(), agent = process.env.KAN_AGENT): Transport {
  let next = 1;
  return {
    call: (method, params) => new Promise((resolve, reject) => {
      const id = next++;
      const socket = connect(path);
      socket.setEncoding("utf8");  // a character split across chunks stays whole
      let buffer = "";
      let settled = false;
      const settle = (error: Error | null, result?: unknown) => {
        if (settled) return;
        settled = true;
        socket.destroy();
        if (error) reject(error);
        else resolve(result);
      };
      socket.on("error", error => settle(new Error(`Kan is not running (no socket at ${path}): ${error.message}`)));
      socket.on("close", () => settle(new Error(`${method}: Kan closed the connection without a reply`)));
      socket.on("data", (chunk: string) => {
        buffer += chunk;
        const end = buffer.indexOf("\n");
        if (end < 0) return;
        let reply: { result?: unknown; error?: { message: string } };
        try {
          reply = JSON.parse(buffer.slice(0, end));
        } catch {
          return settle(new Error(`${method}: Kan sent a reply that is not JSON`));
        }
        settle(reply.error ? new Error(reply.error.message) : null, reply.result);
      });
      const body = agent ? { ...params, actor: agent } : params;
      socket.write(JSON.stringify({ id, method, params: body }) + "\n");
    }),
  };
}
