// Where an agent keeps its session (Claude Code, Codex, pi), from what herdr
// says the pane runs (agent.list's agent_session). What the file says is
// read in chat/ (from Isbell's web app).
import type { Agent } from "./herdr.ts";

/** Where the agent's session file may be, most likely first, when Kan
 * knows where its kind keeps them. `claudeDirs`: Claude Code's other config
 * folders (CLAUDE_CONFIG_DIR), from the plugin's settings. `config`: where
 * Kan's own config is, which tells the home folder too. */
export function sessionFiles(agent: Agent, claudeDirs: string[] = [], config?: string): string[] {
  const session = agent.agent_session;
  if (!session?.value) return [];
  if (session.kind === "path") return [session.value];
  const home = homeOf([agent.cwd, agent.foreground_cwd, config]);
  if (!home) return [];
  const expand = (path: string) => (path === "~" || path.startsWith("~/") ? home + path.slice(1) : path);
  if (agent.agent === "claude" && agent.cwd) {
    // <config>/projects/<cwd with every other character as ->/<id>.jsonl
    const project = agent.cwd.replace(/[^A-Za-z0-9]/g, "-");
    return ["~/.claude", ...claudeDirs].map(dir => `${expand(dir).replace(/\/+$/, "")}/projects/${project}/${session.value}.jsonl`);
  }
  if (agent.agent === "codex") {
    // ~/.codex/sessions/YYYY/MM/DD/rollout-<local start time>-<id>.jsonl; a
    // Codex id is a UUIDv7, whose first 48 bits are when it started. The
    // name's time is taken after the id's, up to 3 s later.
    const ms = parseInt(session.value.replace(/-/g, "").slice(0, 12), 16);
    if (!Number.isFinite(ms)) return [];
    const two = (n: number) => String(n).padStart(2, "0");
    return [0, 1, 2, 3].map(later => {
      const t = new Date(ms + later * 1000);
      const day = `${t.getFullYear()}/${two(t.getMonth() + 1)}/${two(t.getDate())}`;
      const time = `${day.replace(/\//g, "-")}T${two(t.getHours())}-${two(t.getMinutes())}-${two(t.getSeconds())}`;
      return `${home}/.codex/sessions/${day}/rollout-${time}-${session.value}.jsonl`;
    });
  }
  return [];
}

/** The home folder (macOS: /Users/<name>), from paths in it. */
function homeOf(paths: (string | undefined)[]): string | null {
  return paths.map(path => path?.match(/^\/Users\/[^/]+/)?.[0]).find(Boolean) ?? null;
}
