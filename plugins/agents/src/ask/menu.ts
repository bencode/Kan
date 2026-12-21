// A menu an agent has open in its input box's place (/model, a plan to carry
// out), which herdr reports as idle: text and Enter sent then would go to the
// menu, not to the agent. All end on a line that says how to leave.
const LEAVE = /\besc(?:ape)?(?:\/ctrl\+c)?\s+(?:to\s+)?(?:cancel|back|close)\b/i;
const RULE = /^\s*[─━═▔]{8,}\s*$/;
/** Lines under it: pi and agy keep their own status there. */
const UNDER = 4;
/** An input box: no menu is open over it. */
const INPUT = /^\s*[❯›>](?:\s|$)/;

/** What the open menu shows, down to the line that says how to leave it. */
export function openMenu(screen: string): string | undefined {
  const lines = screen.split("\n").map(line => line.trimEnd());
  const filled = lines.flatMap((line, i) => (line ? [i] : [])).slice(-UNDER);
  const end = filled.filter(i => LEAVE.test(lines[i])).at(-1);
  if (end === undefined || lines.slice(end).some(line => INPUT.test(line))) return undefined;
  const top = lines.slice(0, end).map(line => RULE.test(line)).lastIndexOf(true);
  // Alone under the input box, it is how to stop agy while it works.
  if (!lines.slice(top + 1, end).some(Boolean)) return undefined;
  return lines.slice(top + 1, end + 1).join("\n").replace(/^\n+/, "");
}

/** Enter there keeps the choice for every session, which options to click
 * would not tell. */
export const keepsForAll = (menu: string) => /\bto use this session only\b/i.test(menu);

/** The keys a screen can be answered with, as herdr names them. */
export function keysFor(screen: string): { key: string; label: string }[] {
  const named = (key: string, label = key) => ({ key, label });
  const move = [named("enter", keepsForAll(screen) ? "Enter · all new sessions" : "Enter"), named("esc", "Esc"), named("up", "↑"), named("down", "↓")];
  const more = [
    ...(/←\/→/.test(screen) ? [named("left", "←"), named("right", "→")] : []),
    ...(/\btab to toggle\b/i.test(screen) ? [named("tab", "Tab")] : []),
    ...(/\bs to use this session only\b/i.test(screen) ? [named("s", "S · this session")] : []),
  ];
  // pi's menus take typing as a search.
  return more.length || /\bset as default\b/i.test(screen) ? [...move, ...more] : [...move, ...["1", "2", "3", "y", "n"].map(key => named(key))];
}
