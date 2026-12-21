// The panel's size, by the keys that zoom a page: with the cursor in the
// panel, Cmd+Plus, Cmd+Minus and Cmd+0 come here before Kan's menu. Kept
// between runs.
const steps = [0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2];
const remembered = "agents.zoom";

const keys: Record<string, (now: number) => number | undefined> = {
  "=": now => steps.find(step => step > now),
  "+": now => steps.find(step => step > now),
  "-": now => steps.filter(step => step < now).at(-1),
  "0": () => 1,
};

export function zoomKeys() {
  const saved = Number(localStorage.getItem(remembered));
  let zoom = steps.includes(saved) ? saved : 1;
  const apply = () => document.documentElement.style.setProperty("zoom", String(zoom));
  apply();
  addEventListener("keydown", event => {
    const next = event.metaKey && !event.ctrlKey && !event.altKey ? keys[event.key] : undefined;
    if (!next) return;
    event.preventDefault();
    zoom = next(zoom) ?? zoom;
    localStorage.setItem(remembered, String(zoom));
    apply();
  });
}
