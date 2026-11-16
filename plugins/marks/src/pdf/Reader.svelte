<script lang="ts">
  // The PDF reader: the pages, a toolbar (outline, zoom, fit to width, page)
  // and the PDF's own outline beside them; window.__kanPdf for agents, who
  // read a PDF a page at a time. Marks are not drawn here: the background
  // draws them on this page as on any other, under the PDF's address
  // (markedURL); render.js asks (need) for the text of the pages they are on.
  // The reader's own toolbar, outline and messages carry data-kan-marks, as
  // the marks' layer does: they are this plugin's, not the PDF's, so marks
  // never anchor to their text.
  import type { PDFDocumentProxy } from "pdfjs-dist";
  import { onMount } from "svelte";
  import { fitScale, layout, open, pageText, type Layout } from "./document";
  import { current, outline, type OutlineEntry } from "./outline";

  const TOOLBAR = 40, SIDEBAR = 260;
  const src = new URLSearchParams(location.search).get("src");

  let pdf: PDFDocumentProxy | null = null;
  let laid: Layout | null = null;
  let pagesEl = $state<HTMLElement>();
  let scale = $state(1);
  let page = $state(1);
  let total = $state(0);
  let entries = $state<OutlineEntry[]>([]);
  let hasOutline = $state(false);
  let showOutline = $state(false);
  let error = $state("");
  const here = $derived(current(entries, page));
  let navEl = $state<HTMLElement>();

  // Keep the section being read in sight in the outline.
  $effect(() => {
    navEl?.querySelector(`[data-key="${here}"]`)?.scrollIntoView({ block: "nearest" });
  });

  const top = (n: number) => (laid?.pages[n - 1]?.offsetTop ?? 0) - TOOLBAR - 8;
  const goTo = (n: number) => scrollTo({ top: top(n) });

  /** Lay the pages out at this zoom, keeping the page being read in view;
   * one zoom after another (a click while the window resizes), none for the zoom they are at. */
  let zooming: Promise<void> = Promise.resolve();
  function zoom(next: number) {
    const to = Math.min(3, Math.max(0.5, Math.round(next * 100) / 100));
    const done = zooming.then(() => relayout(to));
    zooming = done.catch((e: unknown) => console.error("pdf: cannot lay out the pages", e));
    return done;
  }
  async function relayout(to: number) {
    if (!pdf || !pagesEl || (laid && to === scale)) return;
    const keep = page;
    laid?.dispose();
    scale = to;
    laid = await layout(pdf, pagesEl, scale);
    goTo(keep);
  }

  /** Fit to the window's width, and keep fitting as it changes (side panel opened) until zoomed by hand. */
  let fitting = true;
  async function fit() {
    if (!pdf) return;
    fitting = true;
    const first = (await pdf.getPage(1)).getViewport({ scale: 1 });
    return zoom(fitScale(first.width, innerWidth - (showOutline ? SIDEBAR : 0)));
  }
  const byHand = (next: number) => {
    fitting = false;
    void zoom(next);
  };
  let resizing = 0;
  function resized() {
    clearTimeout(resizing);
    if (fitting) resizing = window.setTimeout(fit, 200);
  }

  /** The page being read: the one under the upper third of the window. */
  function track() {
    const y = scrollY + innerHeight / 3;
    const at = laid?.pages.filter(p => p.offsetTop <= y).at(-1);
    page = at ? Number(at.dataset.kanPage) : 1;
  }

  /** Show or hide the outline; the pages fit the room left (laying them out again redraws the marks). */
  function toggleOutline() {
    showOutline = !showOutline;
    fit();
  }

  function why(e: unknown): string {
    const message = e instanceof Error ? e.message : String(e);
    const name = e instanceof Error ? e.name : "";
    const status = e instanceof Error && "status" in e && typeof e.status === "number" ? e.status : 0;
    if (name === "InvalidPDFException") return `这不是 PDF，或者文件已损坏：${message}`;
    if (message.includes("密码")) return message;
    if (status === 502) return `读不到这个 PDF：网络上取不到 ${src}`;
    if (status) return `读不到这个 PDF：${src} 的服务器回答 ${status}`;
    return `读不到这个 PDF：${message}`;
  }

  async function start() {
    if (!src) {
      error = "用法：kan://marks/pdf.html?src=<PDF 的网址，encodeURIComponent 编码>";
      return;
    }
    // A part of a large PDF that cannot be fetched breaks it after it opened.
    const opening = open(src, e => {
      console.error("pdf:", e);
      error ||= why(e);
    });
    let sections: Promise<OutlineEntry[]> = Promise.resolve([]);
    // There for agents from the start: their calls wait for the PDF.
    window.__kanPdf = {
      info: async () => {
        const { pdf: doc, title } = await opening;
        return { title, pages: doc.numPages, outline: (await sections).map(({ title, depth, page }) => ({ title, depth, page })) };
      },
      text: async number => pageText((await opening).pdf, number),
      need: pages => laid?.need(pages),
    };
    try {
      const opened = await opening;
      const doc = opened.pdf;
      // Finding the bookmarks' pages may need much of the file: not waited for.
      sections = outline(doc).then(found => (entries = found), (e: unknown) => {
        console.error("outline: cannot read the bookmarks", e);
        return [];
      });
      pdf = doc;
      total = doc.numPages;
      document.title = opened.title;
      // Whether it has bookmarks decides the room for the pages.
      const bookmarks: unknown = await doc.getOutline();
      hasOutline = showOutline = Array.isArray(bookmarks) && bookmarks.length > 0;
      await fit();
    } catch (e) {
      console.error("pdf:", e);
      error ||= why(e);
      document.title = "打不开这个 PDF";
    } finally {
      document.documentElement.removeAttribute("data-kan-opening");
    }
  }

  onMount(start);
</script>

<svelte:window onscroll={track} onresize={resized} />

<header data-kan-marks style:height="{TOOLBAR}px">
  {#if hasOutline}
    <button class:on={showOutline} onclick={toggleOutline} title="大纲">☰</button>
  {/if}
  <span class="grow"></span>
  {#if total}
    <button onclick={() => byHand(scale - 0.1)} disabled={scale <= 0.5} title="缩小">−</button>
    <span class="zoom">{Math.round(scale * 100)}%</span>
    <button onclick={() => byHand(scale + 0.1)} disabled={scale >= 3} title="放大">+</button>
    <button onclick={fit} title="适应宽度，两侧留出批注的位置">适应宽度</button>
    <span class="where">{page} / {total}</span>
  {/if}
</header>

{#if showOutline}
  <nav data-kan-marks bind:this={navEl} style:top="{TOOLBAR}px" style:width="{SIDEBAR}px">
    {#each entries as entry (entry.key)}
      <button class="entry" data-key={entry.key} class:here={entry.key === here} style:padding-left="{12 + entry.depth * 14}px"
              disabled={entry.page === undefined} onclick={() => entry.page && goTo(entry.page)}>
        <span class="title">{entry.title}</span>
        {#if entry.page}<span class="at">{entry.page}</span>{/if}
      </button>
    {/each}
  </nav>
{/if}

{#if error}<p data-kan-marks class="error">{error}</p>{/if}

<main bind:this={pagesEl} style:margin-top="{TOOLBAR}px" style:padding-left="{showOutline ? SIDEBAR : 0}px"></main>
