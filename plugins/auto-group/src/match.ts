// Which existing group a page clearly belongs to, from the groups' other
// tabs: first by address, then by words. Unsure means no group.

import type { Group, Tab } from "@kan/plugin";

export type Match = { group: number; why: string };

/** Word scores below this, or under twice the runner-up, decide nothing. */
export const minWordScore = 3;

export function pick(tab: Pick<Tab, "id" | "url" | "title">, tabs: Tab[], groups: Group[]): Match | undefined {
  const members = new Map(groups.map(g => [g.id, tabs.filter(t => t.group === g.id && t.id !== tab.id)]));
  return byAddress(tab.url, groups, members) ?? byWords(tab.title, groups, members);
}

type Members = Map<number, Tab[]>;

function byAddress(url: string, groups: Group[], members: Members): Match | undefined {
  const page = parse(url);
  if (!page) return undefined;
  // The group whose tabs share the longest leading path with the page, if no
  // other group shares as much (github.com/<owner>/<repo>), and if the page
  // reaches as deep as the group's own tabs agree: for local files, the
  // project's folder, never just the home folder. A host alone decides
  // nothing: one group with two GitHub pages does not own GitHub.
  const ranked = groups
    .map(g => ({ g, paths: members.get(g.id)!.map(t => parse(t.url)).filter(u => u?.host === page.host).map(u => u!.path) }))
    .filter(x => x.paths.length > 0)
    .map(({ g, paths }) => ({
      g,
      shared: Math.max(...paths.map(p => sharedPrefix(p, page.path))),
      // How deep the group's tabs agree; one tab: its folder.
      root: paths.length > 1 ? Math.min(...paths.map(p => sharedPrefix(p, paths[0]))) : paths[0].length - 1,
    }))
    .sort((a, b) => b.shared - a.shared);
  const [best, second] = ranked;
  const floor = page.host === "file" ? 3 : 2;  // file: past /Users/<name>
  if (!best || (second && second.shared === best.shared) || best.shared < Math.max(floor, best.root)) return undefined;
  return { group: best.g.id, why: `path ${page.host}/${page.path.slice(0, best.shared).join("/")}` };
}

function byWords(title: string, groups: Group[], members: Members): Match | undefined {
  const words = new Set(tokens(title));
  if (words.size === 0 || groups.length === 0) return undefined;
  // Per group: its name's words count twice, its tabs' titles' words once.
  const vocab = new Map(groups.map(g => {
    const named = new Set(tokens(g.name));
    const titled = new Set(members.get(g.id)!.flatMap(t => tokens(t.title)));
    return [g.id, (w: string) => (named.has(w) ? 2 : titled.has(w) ? 1 : 0)] as const;
  }));
  // Words most groups share (pull, request, a user name) weigh little.
  const idf = (w: string) => Math.log(1 + groups.length / groups.filter(g => vocab.get(g.id)!(w) > 0).length);
  const scored = groups
    .map(g => {
      const hits = [...words].filter(w => vocab.get(g.id)!(w) > 0);
      return { g, hits, score: hits.reduce((sum, w) => sum + idf(w) * vocab.get(g.id)!(w), 0) };
    })
    .sort((a, b) => b.score - a.score);
  const [best, second] = scored;
  // At least two words: one word of a group's name ("Work") is not enough.
  if (best.hits.length < 2 || best.score < minWordScore || (second && best.score < 2 * second.score)) return undefined;
  return { group: best.g.id, why: `words: ${best.hits.join(", ")}` };
}

// Too common to say what a page is about; with a few groups, idf cannot tell.
const stopwords = new Set(
  "the and for with from into onto your you our are was were has have had not but its this that these those what why how when where who which more most all any can will would should does did don about over under after before than then also just only via per".split(" "),
);

/** Lowercase Latin words and numbers-with-letters, and pairs of CJK characters. */
export function tokens(text: string): string[] {
  const lower = text.toLowerCase();
  const latin = (lower.match(/[a-z0-9]+/g) ?? []).filter(w => w.length >= 2 && !/^\d+$/.test(w) && !stopwords.has(w));
  const cjk = (lower.match(/[\u4e00-\u9fff]+/g) ?? []).flatMap(run =>
    run.length === 1 ? [run] : Array.from({ length: run.length - 1 }, (_, i) => run.slice(i, i + 2)),
  );
  return [...latin, ...cjk];
}

function parse(url: string): { host: string; path: string[] } | undefined {
  if (!URL.canParse(url)) return undefined;
  const u = new URL(url);
  if (!["http:", "https:", "file:"].includes(u.protocol)) return undefined;
  return { host: u.protocol === "file:" ? "file" : u.host, path: u.pathname.split("/").filter(Boolean) };
}

function sharedPrefix(a: string[], b: string[]): number {
  const n = a.findIndex((s, i) => s !== b[i]);
  return n === -1 ? Math.min(a.length, b.length) : n;
}
