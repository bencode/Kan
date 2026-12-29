// herdr's API, from this page: each request is one JSON line to herdr's
// socket through Kan's socket.request (the manifest lists the socket).
import type { Client } from "@kan/plugin";

export const SOCKET = "~/.config/herdr/herdr.sock";

/** An agent as herdr's agent.list reports it (the fields used here). */
export type Agent = {
  pane_id: string;
  /** Its unique name, if it has one; commands also take the pane id. */
  name?: string;
  /** The kind: claude, codex, pi, …; missing while an agent just started. */
  agent: string;
  agent_status: Status;
  cwd?: string;
  foreground_cwd?: string;
  terminal_title_stripped?: string;
  workspace_id?: string;
  focused?: boolean;
  /** The agent's own session: its id, or its file (`kind: "path"`). */
  agent_session?: { kind: string; value: string } | null;
  /** What hooks report about the pane; Isbell's says the kind and session (sessionOf). */
  tokens?: Record<string, string> | null;
  /** Rises when its state changes: the larger, the more recently active. */
  state_change_seq?: number;
};

export type Status = "idle" | "working" | "blocked" | "done" | "unknown";

/** herdr's error, with its code (agent_blocked, agent_not_found, …). */
export class HerdrError extends Error {
  readonly code: string;
  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

/** The agent's session: a file herdr names, else the id Isbell's hook reports
 * (Claude Code and Codex, without herdr's own integration), else herdr's id. */
export function sessionOf({ agent, agent_session, tokens }: Pick<Agent, "agent" | "agent_session" | "tokens">): Agent["agent_session"] {
  if (agent_session?.kind === "path") return agent_session;
  // Tokens outlive the agent that left them: another kind's are not this one's.
  const id = tokens?.isbell_agent === agent ? tokens.isbell_session : undefined;
  return id ? { kind: "id", value: id } : agent_session;
}

let sequence = 0;

export function herdr(kan: Client) {
  async function request<T>(method: string, params: object = {}, timeout = 10_000): Promise<T> {
    const id = `kan-agents:${++sequence}`;
    const reply = (await kan.call("socket.request", {
      path: SOCKET,
      message: { id, method, params },
      timeout,
    })) as unknown;
    if (!reply || typeof reply !== "object") {
      throw new Error(`herdr's socket answered what is not herdr's: ${String(reply).slice(0, 120)}`);
    }
    const { result, error } = reply as { result?: T; error?: { code: string; message: string } };
    if (error) throw new HerdrError(error.code, error.message);
    return result as T;
  }

  return {
    list: async () =>
      (await request<{ agents: Agent[] }>("agent.list")).agents.map(agent => ({ ...agent, agent_session: sessionOf(agent) })),
    /** What the agent's terminal shows, soft wraps joined; for an idle agent
     * herdr can bring back more than the screen holds. */
    read: async (target: string, lines = 400) => {
      const read = (params: object) =>
        request<{ read: { text: string } }>("agent.read", { target, ...params }).then(r => r.read.text);
      try {
        return await read({ source: "recent_unwrapped", lines });
      } catch (e) {
        // While it waits on the person, an agent on the alternate screen
        // (Codex, Claude) gives only what is on screen.
        if (e instanceof HerdrError && e.code !== "agent_not_found") return read({ source: "visible" });
        throw e;
      }
    },
    /** Only what the agent's terminal shows now. */
    screen: async (target: string) =>
      (await request<{ read: { text: string } }>("agent.read", { target, source: "visible" })).read.text,
    /** Type text and Enter into the agent; refused while it is blocked. */
    prompt: (target: string, text: string) => request("agent.prompt", { target, text }),
    sendKeys: (target: string, keys: string[]) => request("agent.send_keys", { target, keys }),
    /** A new herdr workspace in `cwd` running a new agent of `kind`, named
     * `name`; resolves when the agent is ready for input. */
    start: async (name: string, kind: string, cwd: string) => {
      const created = await request<{ root_pane: { pane_id: string } }>("workspace.create", {
        cwd, label: name, focus: false,
      });
      await request("agent.start", { name, kind, pane_id: created.root_pane.pane_id, timeout_ms: 60_000 }, 70_000);
      return name;
    },
  };
}

export type Herdr = ReturnType<typeof herdr>;
