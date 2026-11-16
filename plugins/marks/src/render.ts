// Runs in the web page (sent with page.eval as dist/render.js): draws layers
// of marks over the page like a teacher's board. Marks are anchored to text
// or elements; every position is measured from the page each time it is
// drawn and never stored. The drawing sits in its own layer over the page and
// never changes the page's own elements.

import rough from "roughjs";
import type { Options } from "roughjs/bin/core";
import type { RoughSVG } from "roughjs/bin/svg";
import type { Anchor, DrawLayer, Mark, MarkState } from "./model.ts";

type Api = {
  draw(layers: DrawLayer[], play: boolean): Promise<MarkState>;
  state(): MarkState;
  reveal(layer: number, index: number): boolean;
  replay(): void;
};

declare global {
  interface Window { __kanMarks?: Api }
}

const SVGNS = "http://www.w3.org/2000/svg";
const INK: Record<NonNullable<Mark["color"]>, string> = {
  red: "#e03131", blue: "#1c7ed6", green: "#2b8a3e", orange: "#e8590c",
  violet: "#7048e8", yellow: "#ffd43b", pink: "#d6336c",
};
const HAND = '"Hannotate SC", "Noteworthy", "Chalkboard SE", cursive';
const SKIP = "script,style,noscript,template,[data-kan-marks]";

type Box = { l: number; t: number; r: number; b: number };
/** A resolved anchor: a passage (one range per text node) or an element. */
type Target = { parts: Range[] } | { el: Element };
type Index = { text: string; nodes: Text[]; offs: number[] };

// ---- Anchors: the page's text without whitespace, lower case, each char mapped back to its node

const low = (c: string) => { const l = c.toLowerCase(); return l.length === 1 ? l : c; };
const squash = (s: string | undefined) => (s ?? "").split("").filter(c => !/\s/.test(c)).map(low).join("");

function textIndex(root: Node): Index {
  const chars: string[] = [], nodes: Text[] = [], offs: number[] = [];
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
    acceptNode: n => (n.parentElement && !n.parentElement.closest(SKIP) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT),
  });
  for (let n = walker.nextNode() as Text | null; n; n = walker.nextNode() as Text | null) {
    const d = n.data;
    for (let i = 0; i < d.length; i++) {
      if (!/\s/.test(d[i])) { chars.push(low(d[i])); nodes.push(n); offs.push(i); }
    }
  }
  return { text: chars.join(""), nodes, offs };
}

/** [s, e) of the index as ranges, one per text node (text only, no element boxes). */
function pieces(ix: Index, s: number, e: number): Range[] {
  const out: Range[] = [];
  for (let i = s; i < e;) {
    let j = i;
    while (j + 1 < e && ix.nodes[j + 1] === ix.nodes[i]) j++;
    const r = document.createRange();
    r.setStart(ix.nodes[i], ix.offs[i]);
    r.setEnd(ix.nodes[i], ix.offs[j] + 1);
    out.push(r);
    i = j + 1;
  }
  return out;
}

const visible = (parts: Range[]) => parts.some(r => [...r.getClientRects()].some(b => b.width > 0));

/** The best place for a quote: of all where it occurs, the one whose
 * surroundings match prefix and suffix most, among those on screen. */
function findQuote(ix: Index, at: { quote: string; prefix?: string; suffix?: string }): Range[] | null {
  const q = squash(at.quote), pre = squash(at.prefix), suf = squash(at.suffix);
  if (!q) return null;
  let best: Range[] | null = null, bestScore = -1;
  for (let i = ix.text.indexOf(q), tries = 0; i >= 0 && tries < 500; i = ix.text.indexOf(q, i + 1), tries++) {
    let score = 0;
    for (let k = 1; k <= pre.length && ix.text[i - k] === pre[pre.length - k]; k++) score++;
    for (let k = 0; k < suf.length && ix.text[i + q.length + k] === suf[k]; k++) score++;
    if (score <= bestScore) continue;
    const parts = pieces(ix, i, i + q.length);
    if (visible(parts)) { best = parts; bestScore = score; }
  }
  return best;
}

/** The text a quote is looked for in: the page's, or, for a quote on a PDF
 * page, that page's (the PDF reader marks its pages data-kan-page and, once
 * their text is laid out, data-kan-text); a number: that page's text is not
 * there yet. */
function scope(whole: () => Index, pages: Map<number, Index | null>, at: Anchor): Index | number | null {
  if ("selector" in at || at.page === undefined) return whole();
  if (!pages.has(at.page)) {
    const page = document.querySelector(`[data-kan-page="${at.page}"]`);
    pages.set(at.page, page?.hasAttribute("data-kan-text") ? textIndex(page) : null);
  }
  const ix = pages.get(at.page);
  if (ix) return ix;
  // The reader marks <html> data-kan-opening until its pages are laid out.
  const coming = document.querySelector(`[data-kan-page="${at.page}"]`) || document.documentElement.hasAttribute("data-kan-opening");
  return coming ? at.page : null;
}

/** Where an anchor is on the page; throws on a selector the page cannot parse. */
function resolve(ix: Index | null, at: Anchor): Target | null {
  if ("selector" in at) {
    const el = document.querySelector(at.selector);
    return el ? { el } : null;
  }
  if (!ix) return null;
  const parts = findQuote(ix, at);
  if (!parts) return null;
  if (at.closest) {
    const el = parts[0].startContainer.parentElement?.closest(at.closest);
    return el ? { el } : null;
  }
  return { parts };
}

// ---- Geometry, in document coordinates

function lines(t: Target): Box[] {
  const raw = "el" in t ? [t.el.getBoundingClientRect()] : t.parts.flatMap(r => [...r.getClientRects()]);
  const out: Box[] = [];
  for (const b of raw) {
    if (b.width < 1 || b.height < 1) continue;
    const x = { l: b.left + scrollX, t: b.top + scrollY, r: b.right + scrollX, b: b.bottom + scrollY };
    const mid = (x.t + x.b) / 2;
    const same = out.find(L => Math.abs((L.t + L.b) / 2 - mid) < Math.min(L.b - L.t, x.b - x.t) / 2);
    if (same) Object.assign(same, { l: Math.min(same.l, x.l), r: Math.max(same.r, x.r), t: Math.min(same.t, x.t), b: Math.max(same.b, x.b) });
    else out.push(x);
  }
  return out.sort((a, b) => a.t - b.t);
}

const union = (ls: Box[]): Box => ls.reduce((u, x) => ({
  l: Math.min(u.l, x.l), t: Math.min(u.t, x.t), r: Math.max(u.r, x.r), b: Math.max(u.b, x.b),
}));

/** The column a mark sits in, for the margins: the block holding all of it,
 * from its left edge to where its text ends (a <pre> is as wide as the page,
 * its text is not). */
function column(t: Target): { l: number; r: number } {
  let el: Element | null;
  if ("el" in t) {
    el = t.el;
  } else {
    const all = document.createRange();
    all.setStart(t.parts[0].startContainer, t.parts[0].startOffset);
    const last = t.parts[t.parts.length - 1];
    all.setEnd(last.endContainer, last.endOffset);
    const common = all.commonAncestorContainer;
    el = common instanceof Element ? common : common.parentElement;
  }
  while (el && el !== document.body && getComputedStyle(el).display.startsWith("inline")) el = el.parentElement;
  const block = el ?? document.body;
  const contents = document.createRange();
  contents.selectNodeContents(block);
  const box = block.getBoundingClientRect(), text = contents.getBoundingClientRect();
  return { l: box.left + scrollX, r: Math.min(box.right, text.right) + scrollX };
}

// ---- Drawing

const seedOf = (s: string) => [...s].reduce((h, c) => (h * 31 + c.charCodeAt(0)) >>> 0, 7) % 2147483647 || 1;

function escapeNote(note: string): string {
  return note.replace(/[&<>"']/g, ch => `&#${ch.charCodeAt(0)};`)
    .replace(/\*\*(.+?)\*\*/g, "<b>$1</b>").replace(/`(.+?)`/g, "<code>$1</code>").replace(/\n/g, "<br>");
}

/** Everything drawn for one mark, to animate, flash or scroll to. */
type Drawn = { key: string; nodes: (SVGElement | HTMLElement)[]; top: number };

function create(): Api {
  let layers: DrawLayer[] = [];
  let state: MarkState = { drawn: [], missing: [], pending: [], invalid: [] };
  let drawn: Drawn[] = [];
  /** Marks this page has drawn: only others animate when new marks arrive. */
  const seen = new Set<string>();
  let root: HTMLElement | null = null;

  function render(play: "new" | "all" | "none") {
    root?.remove();
    root = document.createElement("div");
    root.setAttribute("data-kan-marks", "");
    root.style.cssText = "position:absolute;left:0;top:0;width:0;height:0;overflow:visible;pointer-events:none;z-index:2147483647";
    document.documentElement.appendChild(root);
    const svg = document.createElementNS(SVGNS, "svg");
    const de = document.documentElement;
    svg.setAttribute("width", String(de.scrollWidth));
    svg.setAttribute("height", String(de.scrollHeight));
    svg.style.cssText = "position:absolute;left:0;top:0;overflow:visible";
    root.appendChild(svg);
    const board = new Board(root, svg, rough.svg(svg));

    let whole: Index | null = null;
    const pages = new Map<number, Index | null>();
    const within = (at: Anchor) => scope(() => (whole ??= textIndex(document.body)), pages, at);
    state = { drawn: [], missing: [], pending: [], invalid: layers.flatMap(l => l.invalid.map(i => ({ layer: l.id, ...i }))) };
    drawn = [];
    // Each layer in its own step order; layers as given (newest first).
    for (const layer of layers) {
      const ordered = [...layer.marks].sort((a, b) => (a.mark.step ?? 1e9) - (b.mark.step ?? 1e9) || a.index - b.index);
      const numbered = new Set<number>();
      for (const { index, mark } of ordered) {
        const key = `${layer.id}:${index}`;
        const atIn = within(mark.at), toIn = mark.to ? within(mark.to) : null;
        // A PDF page whose text is not laid out yet: the reader is asked for it; drawn on the redraw that follows.
        if (typeof atIn === "number" || typeof toIn === "number") {
          state.pending.push({ layer: layer.id, index, page: typeof atIn === "number" ? atIn : Number(toIn) });
          continue;
        }
        let at: Target | null, to: Target | null;
        try {
          at = resolve(atIn, mark.at);
          to = mark.to ? resolve(toIn, mark.to) : null;
        } catch (error) {
          // A selector the browser cannot parse: this mark is invalid, the others still draw.
          state.invalid.push({ layer: layer.id, index, error: error instanceof Error ? error.message : String(error) });
          continue;
        }
        if (!at) { state.missing.push({ layer: layer.id, index, which: "at" }); continue; }
        if (mark.to && !to) state.missing.push({ layer: layer.id, index, which: "to" });
        const number = mark.step && !numbered.has(mark.step) ? mark.step : null;
        if (number) numbered.add(number);
        const nodes = board.mark(mark, key, at, to, number);
        if (!nodes) { state.missing.push({ layer: layer.id, index, which: "at" }); continue; }
        state.drawn.push({ layer: layer.id, index });
        drawn.push({ key, nodes, top: nodes.top });
      }
    }
    if (state.pending.length) window.__kanPdf?.need([...new Set(state.pending.map(p => p.page))]);
    const animate = play === "all" ? drawn : play === "new" ? drawn.filter(d => !seen.has(d.key)) : [];
    if (animate.length) animatingUntil = Date.now() + board.animate(animate.map(d => d.nodes));
    drawn.forEach(d => seen.add(d.key));
  }

  // Redraw (without animation) when the page's layout or content changes;
  // watched from the first drawing, once the document has a body. Changes
  // settle for 300 ms, but a page that never stops changing still redraws
  // every 1.5 s; a redraw waits for an animation to finish.
  let timer = 0, waitingSince = 0, animatingUntil = 0, watching = false;
  const later = () => {
    const now = Date.now();
    if (!timer) waitingSince = now;
    clearTimeout(timer);
    const wait = Math.max(Math.min(300, waitingSince + 1500 - now), animatingUntil - now, 0);
    timer = window.setTimeout(() => { timer = 0; if (layers.length) render("none"); }, wait);
  };
  function watch() {
    if (watching) return;
    watching = true;
    addEventListener("resize", later);
    // The observer reports the body's size once when it starts: only a different size is a change.
    let size = "";
    new ResizeObserver(([entry]) => {
      const next = `${entry.contentRect.width}x${entry.contentRect.height}`;
      if (size && next !== size) later();
      size = next;
    }).observe(document.body);
    // Not this plugin's own (the PDF reader's toolbar counts pages as it scrolls); a
    // PDF page's text laid out even when it has none (data-kan-text); the reader opened.
    new MutationObserver(records => {
      const own = (node: Node) => (node instanceof Element ? node : node.parentElement)?.closest("[data-kan-marks]");
      if (records.some(r => !own(r.target))) later();
    }).observe(document.body, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ["data-kan-text"] });
    new MutationObserver(later).observe(document.documentElement, { attributes: true, attributeFilter: ["data-kan-opening"] });
  }

  return {
    async draw(next, play) {
      // Sent while the page is still being parsed: draw once its text is there.
      if (document.readyState === "loading") {
        await new Promise(done => document.addEventListener("DOMContentLoaded", done, { once: true }));
      }
      layers = next;
      if (!layers.length) {
        root?.remove();
        root = null;
        drawn = [];
        state = { drawn: [], missing: [], pending: [], invalid: [] };
        return state;
      }
      watch();
      render(play ? "new" : "none");
      return state;
    },
    state: () => state,
    reveal(layer, index) {
      const found = drawn.find(d => d.key === `${layer}:${index}`);
      if (!found) return false;
      // Far away, jump: scrolling smoothly past every page between would have them all drawn (a long PDF).
      const top = Math.max(0, found.top - innerHeight / 3);
      scrollTo({ top, behavior: Math.abs(top - scrollY) > innerHeight * 2 ? "instant" : "smooth" });
      for (const node of found.nodes) {
        node.animate([{ opacity: 1 }, { opacity: 0.15 }, { opacity: 1 }, { opacity: 0.15 }, { opacity: 1 }], { duration: 1200 });
      }
      return true;
    },
    replay() {
      if (layers.length) render("all");
    },
  };
}

/** Draws marks into one SVG layer (and notes beside it), with rough.js. */
class Board {
  private sides: Record<"left" | "right", Box[]> = { left: [], right: [] };
  private root: HTMLElement;
  private svg: SVGSVGElement;
  private rc: RoughSVG;

  constructor(root: HTMLElement, svg: SVGSVGElement, rc: RoughSVG) {
    this.root = root;
    this.svg = svg;
    this.rc = rc;
  }

  private add<T extends SVGElement | HTMLElement>(node: T, into: (SVGElement | HTMLElement)[]): T {
    if (node instanceof SVGElement) this.svg.appendChild(node);
    else this.root.appendChild(node);
    into.push(node);
    return node;
  }

  private text(x: number, y: number, s: string, size: number, color: string): SVGTextElement {
    const t = document.createElementNS(SVGNS, "text");
    t.setAttribute("x", String(x));
    t.setAttribute("y", String(y));
    t.setAttribute("fill", color);
    t.setAttribute("font-size", String(size));
    t.setAttribute("font-family", HAND);
    t.setAttribute("text-anchor", "middle");
    t.textContent = s;
    return t;
  }

  /** Draw one mark; null when it has no box on the page (hidden). */
  mark(m: Mark, key: string, at: Target, to: Target | null, number: number | null) {
    const ls = lines(at);
    if (!ls.length) return null;
    const fill = INK[m.color ?? (m.kind === "highlight" ? "yellow" : "red")];
    // Lines, numbers and notes: yellow is for fills only, too light to read.
    const ink = fill === INK.yellow ? "#e67700" : fill;
    const o: Options = { stroke: fill, strokeWidth: 2, roughness: 1.3, bowing: 1.5, seed: seedOf(key) };
    const u = union(ls), col = column(at), nodes: (SVGElement | HTMLElement)[] = [];
    const w = u.r - u.l, h = u.b - u.t;
    const rc = this.rc;

    if (m.kind === "highlight") {
      for (const L of ls) {
        const g = this.add(rc.rectangle(L.l - 2, L.t + (L.b - L.t) * 0.1, L.r - L.l + 4, (L.b - L.t) * 0.88,
          { ...o, stroke: "none", fill, fillStyle: "solid", roughness: 0.6 }), nodes);
        g.style.opacity = ".5";
        g.style.mixBlendMode = "multiply";
        g.dataset.fill = "1";
      }
    } else if (m.kind === "underline") {
      for (const L of ls) {
        if (m.style === "wave") {
          let d = `M ${L.l} ${L.b + 2}`;
          for (let x = L.l; x < L.r; x += 8) d += " q 2 -3 4 0 t 4 0";
          const p = this.add(document.createElementNS(SVGNS, "path"), nodes);
          p.setAttribute("d", d);
          p.setAttribute("stroke", fill);
          p.setAttribute("fill", "none");
          p.setAttribute("stroke-width", "1.8");
        } else {
          this.add(rc.line(L.l, L.b + 1, L.r, L.b + 1, o), nodes);
          if (m.style === "double") this.add(rc.line(L.l, L.b + 5, L.r, L.b + 5, o), nodes);
        }
      }
    } else if (m.kind === "strike") {
      for (const L of ls) this.add(rc.line(L.l, (L.t + L.b) / 2, L.r, (L.t + L.b) / 2, o), nodes);
    } else if (m.kind === "circle") {
      this.add(rc.ellipse((u.l + u.r) / 2, (u.t + u.b) / 2, w + 22, h + 9, { ...o, strokeWidth: 2.2, roughness: 1 }), nodes);
    } else if (m.kind === "box") {
      this.add(rc.rectangle(u.l - 6, u.t - 4, w + 12, h + 8, o), nodes);
    } else if (m.kind === "bracket") {
      const x = Math.max(10, col.l - 14), y0 = u.t, y1 = u.b, ym = (y0 + y1) / 2;
      this.add(rc.path(`M ${x + 8} ${y0} Q ${x} ${y0} ${x} ${y0 + 10} L ${x} ${ym - 8} Q ${x} ${ym} ${x - 7} ${ym} ` +
        `Q ${x} ${ym} ${x} ${ym + 8} L ${x} ${y1 - 10} Q ${x} ${y1} ${x + 8} ${y1}`, { ...o, roughness: 0.7 }), nodes);
    }
    const tl = to && lines(to);
    if (tl?.length) this.arrow(u, union(tl), col, o, nodes);

    // Left margin: the step's number (when it has no note to carry it), then a symbol further out.
    let mx = Math.max(14, col.l - 22);
    const my = (ls[0].t + ls[0].b) / 2;
    if (number && !m.note) {
      this.add(rc.circle(mx, my, 22, { ...o, stroke: ink, strokeWidth: 1.5, roughness: 0.8 }), nodes);
      this.add(this.text(mx, my + 5, String(number), 15, ink), nodes);
      mx = Math.max(14, mx - 28);
    }
    if (m.symbol) this.add(this.text(mx, my + 8, m.symbol, 24, ink), nodes);
    if (m.note) this.note(m.note, key, ls, u, col, ink, number, nodes);
    return Object.assign(nodes, { top: u.t });
  }

  private arrow(u: Box, v: Box, col: { l: number }, o: Options, nodes: (SVGElement | HTMLElement)[]) {
    const a = { x: (u.l + u.r) / 2, y: (u.t + u.b) / 2 }, b = { x: (v.l + v.r) / 2, y: (v.t + v.b) / 2 };
    const below = v.t >= u.b, above = v.b <= u.t;
    let s, e, ctl;
    if ((below || above) && Math.abs(b.y - a.y) > 90) {
      // Far apart in one column: from its lower (or upper) edge, bow out into the left margin.
      s = { x: u.l + 8, y: below ? u.b + 3 : u.t - 3 }; e = { x: v.l - 8, y: b.y };
      ctl = { x: Math.max(6, Math.min(u.l, v.l, col.l) - 70), y: (a.y + b.y) / 2 };
    } else if (below || above) {
      // A line or two apart: from one's edge to the other's, bent a little.
      s = { x: a.x, y: below ? u.b + 3 : u.t - 3 }; e = { x: b.x, y: below ? v.t - 3 : v.b + 3 };
      ctl = { x: (s.x + e.x) / 2 + (e.y - s.y) * 0.6, y: (s.y + e.y) / 2 - (e.x - s.x) * 0.2 };
    } else {
      // On one line: over the top.
      s = { x: b.x > a.x ? u.r + 4 : u.l - 4, y: u.t }; e = { x: b.x > a.x ? v.l - 4 : v.r + 4, y: v.t };
      ctl = { x: (s.x + e.x) / 2, y: Math.min(s.y, e.y) - 30 };
    }
    this.add(this.rc.path(`M ${s.x} ${s.y} Q ${ctl.x} ${ctl.y} ${e.x} ${e.y}`, { ...o, roughness: 0.6 }), nodes);
    const angle = Math.atan2(e.y - ctl.y, e.x - ctl.x);
    for (const turn of [angle + 2.6, angle - 2.6]) {
      this.add(this.rc.line(e.x, e.y, e.x + 13 * Math.cos(turn), e.y + 13 * Math.sin(turn), { ...o, roughness: 0.5 }), nodes);
    }
  }

  /** A note in the margin (right, else left, else a bubble below), clear of the others, with a line to its mark. */
  private note(note: string, key: string, ls: Box[], u: Box, col: { l: number; r: number }, ink: string,
               number: number | null, nodes: (SVGElement | HTMLElement)[]) {
    const el = document.createElement("div");
    const badge = number
      ? `<span style="display:inline-block;min-width:18px;height:18px;line-height:17px;margin-right:5px;` +
        `border:1.5px solid ${ink};border-radius:50%;text-align:center;font-size:13px">${number}</span>`
      : "";
    el.innerHTML = badge + escapeNote(note);
    const docW = document.documentElement.scrollWidth;
    const room = { right: docW - col.r - 40, left: col.l - 40 };
    const side = room.right >= 180 ? "right" : room.left >= 180 ? "left" : "below";
    const width = side === "below" ? Math.min(300, u.r - u.l + 40) : Math.min(250, room[side]);
    el.style.cssText = `position:absolute;width:${width}px;font:16px/1.35 ${HAND};color:${ink};` +
      "padding:3px 6px;background:#fffdf8;border-radius:6px;box-shadow:0 0 0 1px rgba(0,0,0,.06);" +
      (side === "below" ? "box-shadow:0 2px 10px rgba(0,0,0,.18);" : "");
    this.add(el, nodes);
    const first = ls[0];
    let x: number, y: number;
    if (side === "below") {
      x = Math.max(8, u.l);
      y = u.b + 8;
    } else {
      x = side === "right" ? col.r + 28 : col.l - 28 - width;
      y = first.t - 4;
      for (const p of this.sides[side]) if (y < p.b + 10 && y + el.offsetHeight > p.t - 10) y = p.b + 10;
      this.sides[side].push({ l: x, r: x + width, t: y, b: y + el.offsetHeight });
    }
    el.style.left = `${x}px`;
    el.style.top = `${y}px`;
    if (side !== "below") {
      const fromX = side === "right" ? Math.max(col.r, u.r) + 6 : Math.min(col.l, u.l) - 6;
      const toX = side === "right" ? x - 4 : x + width + 4;
      const g = this.add(this.rc.line(fromX, (first.t + first.b) / 2, toX, y + 12,
        { stroke: ink, strokeWidth: 1, roughness: 0.8, seed: seedOf(key + "note") }), nodes);
      g.style.opacity = ".55";
    }
  }

  /** Draw these marks stroke by stroke, one mark after another; returns how long that takes, in ms. */
  animate(groups: (SVGElement | HTMLElement)[][]): number {
    const strokes = (node: Element): SVGPathElement[] =>
      node instanceof SVGPathElement ? [node] : [...node.querySelectorAll("path")];
    const isText = (node: Element) => node instanceof HTMLElement || node instanceof SVGTextElement;
    // Hide everything first, with no transition: notes were measured for
    // layout, so a transition now would fade them out instead of in.
    for (const node of groups.flat()) {
      node.style.transition = "none";
      if (isText(node)) node.style.opacity = "0";
      else if (node.dataset.fill) node.style.clipPath = "inset(0 100% 0 0)";
      else for (const p of strokes(node)) {
        const len = p.getTotalLength();
        p.style.transition = "none";
        p.style.strokeDasharray = `${len}`;
        p.style.strokeDashoffset = `${len}`;
      }
    }
    this.root.getBoundingClientRect();  // the hidden state takes effect before the transitions start
    groups.forEach((nodes, step) => {
      const delay = step * 650;
      for (const node of nodes) {
        if (isText(node)) {
          node.style.transition = `opacity 400ms ease ${delay + 300}ms`;
          node.style.opacity = "";
        } else if (node.dataset.fill) {
          node.style.transition = `clip-path 450ms ease ${delay}ms`;
          node.style.clipPath = "inset(0 0 0 0)";
        } else {
          node.style.transition = "";
          for (const p of strokes(node)) {
            p.style.transition = `stroke-dashoffset 500ms ease ${delay}ms`;
            p.style.strokeDashoffset = "0";
          }
        }
      }
    });
    return (groups.length - 1) * 650 + 700;
  }
}

window.__kanMarks ??= create();
