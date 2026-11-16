// Showing a PDF with pdf.js, a page at a time: each page's picture and its
// text layer (its text, positioned over it, which marks quote) are made near
// the viewport, and a page's text layer also when a mark is on that page. A
// long PDF is never laid out as text in full; agents read it by page
// (__kanPdf.text). Kan fetches the PDF for the plugin
// (kan://marks/_kan/fetch): whole when small, otherwise the parts the pages
// shown need (pdf.js asks for parts itself only of http(s) addresses).

import {
  getDocument, GlobalWorkerOptions, PDFDataRangeTransport, TextLayer, type PDFDocumentLoadingTask,
  type PDFDocumentProxy, type PDFPageProxy, type PageViewport, type RenderTask,
} from "pdfjs-dist";
import workerUrl from "pdfjs-dist/build/pdf.worker.min.mjs?url";

GlobalWorkerOptions.workerSrc = workerUrl;

/** Room left beside the page, on each side, for marks' notes. */
const NOTES = 280;
/** pdf.js's own part size. */
const CHUNK = 65536;
/** Larger PDFs come in parts as their pages are shown; smaller ones whole, in one request. */
const WHOLE = 5 * 1024 * 1024;

export type Opened = { pdf: PDFDocumentProxy; title: string };

/** The site's answer was not the PDF; `status` is its HTTP status (502: Kan could not reach it). */
const failed = (status: number) => Object.assign(new Error(`HTTP ${status}`), { status });

/** The parts pdf.js asks for, fetched through Kan with Range. pdf.js waits
 * for a part for good, so one that cannot be had (after two more tries) breaks the PDF. */
class Parts extends PDFDataRangeTransport {
  readonly via: string;
  readonly broke: (error: unknown) => void;
  constructor(via: string, length: number, first: Uint8Array, broke: (error: unknown) => void) {
    super(length, first);
    this.via = via;
    this.broke = broke;
  }
  override requestDataRange(begin: number, end: number) {
    const get = async (tries: number): Promise<void> => {
      try {
        const response = await fetch(this.via, { headers: { Range: `bytes=${begin}-${end - 1}` } });
        if (response.status !== 206) throw failed(response.status);
        this.onDataRange(begin, new Uint8Array(await response.arrayBuffer()));
      } catch (error) {
        console.error(`pdf: cannot fetch bytes ${begin}-${end - 1}`, error);
        if (tries <= 1) return this.broke(error);
        await new Promise(done => setTimeout(done, 1000));
        return get(tries - 1);
      }
    };
    void get(3);
  }
}

/** Where pdf.js reads the PDF: its first part says how large it is and whether the site serves parts. */
async function source(src: string, broke: (error: unknown) => void): Promise<{ range: Parts } | { url: string }> {
  const via = new URL(`_kan/fetch?url=${encodeURIComponent(src)}`, location.href).href;
  const head = await fetch(via, { headers: { Range: `bytes=0-${CHUNK - 1}` } });
  const total = Number(head.headers.get("Content-Range")?.split("/")[1]);
  if (head.status === 206 && Number.isInteger(total) && total > WHOLE) {
    return { range: new Parts(via, total, new Uint8Array(await head.arrayBuffer()), broke) };
  }
  await head.body?.cancel();
  if (!head.ok) throw failed(head.status);
  return { url: via };
}

/** The file's name in its address, as people read it (as written when not %-encoded text). */
function fileName(src: string): string {
  const name = new URL(src).pathname.split("/").filter(Boolean).at(-1) ?? src;
  try {
    return decodeURIComponent(name);
  } catch (error) {
    if (error instanceof URIError) return name;
    throw error;
  }
}

/** The PDF at this address; fails saying why (unreachable, not a PDF, a
 * password). `broke`: a part of a large PDF could not be fetched later; the
 * PDF is then closed, and what waited for it fails. */
export async function open(src: string, broke: (error: unknown) => void): Promise<Opened> {
  const assets = (path: string) => new URL(`pdfjs/${path}/`, location.href).href;
  const broken = (error: unknown) => {
    broke(error);
    void task.destroy();
  };
  const task: PDFDocumentLoadingTask = getDocument({
    ...await source(src, broken),
    disableAutoFetch: true, rangeChunkSize: CHUNK,
    cMapUrl: assets("cmaps"), standardFontDataUrl: assets("standard_fonts"), wasmUrl: assets("wasm"),
  });
  const locked = new Promise<never>((_, reject) => {
    task.onPassword = () => {
      void task.destroy();
      reject(new Error("这个 PDF 有密码，这一版还不支持"));
    };
  });
  const pdf = await Promise.race([task.promise, locked]);
  const { info } = await pdf.getMetadata();
  const named = typeof info === "object" && info !== null && "Title" in info && typeof info.Title === "string"
    ? info.Title.trim() : "";
  return { pdf, title: named || fileName(src) };
}

/** A page's text (from 1), as its text layer holds it: what marks on that page quote. */
export async function pageText(pdf: PDFDocumentProxy, number: number): Promise<string> {
  if (!Number.isInteger(number) || number < 1 || number > pdf.numPages) {
    throw new Error(`no page ${number}: this PDF has pages 1 to ${pdf.numPages}`);
  }
  const { items } = await (await pdf.getPage(number)).getTextContent();
  return items.map(item => ("str" in item ? item.str + (item.hasEOL ? "\n" : "") : "")).join("");
}

/** The zoom at which the first page fills the window, keeping room beside it for notes. */
export function fitScale(pageWidth: number, viewWidth: number): number {
  return Math.min(3, Math.max(0.5, (viewWidth - NOTES * 2) / pageWidth));
}

export type Layout = {
  /** One element per page, in order (data-kan-page from 1). */
  pages: HTMLElement[];
  /** Lay out these pages' text (for marks on them); each gets data-kan-text when done. */
  need(pages: number[]): void;
  /** Stop drawing and free the pictures (before laying out again). */
  dispose(): void;
};

type Part = {
  number: number; box: HTMLElement; canvas: HTMLCanvasElement; text: HTMLElement;
  page: PDFPageProxy | null; viewport: PageViewport; visible: boolean; task: RenderTask | null; written: boolean;
};

/** Lay the pages out in `container` at this zoom: a box per page, sized as the
 * first page until its own page is read (most PDFs' pages are one size). A
 * page's picture is drawn while it is near the viewport; its text layer is
 * made then, or when asked for (need), and kept. */
export async function layout(pdf: PDFDocumentProxy, container: HTMLElement, scale: number): Promise<Layout> {
  const dpr = devicePixelRatio;
  const first = (await pdf.getPage(1)).getViewport({ scale });
  const size = (part: Part) => {
    part.box.style.width = `${part.viewport.width}px`;
    part.box.style.height = `${part.viewport.height}px`;
  };
  const parts: Part[] = Array.from({ length: pdf.numPages }, (_, i) => {
    const box = document.createElement("div");
    box.className = "page";
    box.dataset.kanPage = String(i + 1);
    box.style.cssText = `--scale-factor:${scale};--total-scale-factor:${scale}`;
    const canvas = document.createElement("canvas");
    canvas.width = 0;
    canvas.height = 0;
    const text = document.createElement("div");
    text.className = "textLayer";
    box.append(canvas, text);
    const part = { number: i + 1, box, canvas, text, page: null, viewport: first, visible: false, task: null, written: false };
    size(part);
    return part;
  });
  container.replaceChildren(...parts.map(p => p.box));

  let disposed = false;
  const load = async (part: Part): Promise<PDFPageProxy> => {
    if (part.page) return part.page;
    const page = await pdf.getPage(part.number);
    if (!part.page) {
      part.page = page;
      part.viewport = page.getViewport({ scale });
      size(part);
    }
    return page;
  };
  const write = async (part: Part) => {
    if (part.written) return;
    part.written = true;
    try {
      const page = await load(part);
      if (disposed) return;
      await new TextLayer({ textContentSource: page.streamTextContent(), container: part.text, viewport: part.viewport }).render();
      part.box.dataset.kanText = "";
    } catch (error) {
      part.written = false;  // asked for again (need), tried again
      throw error;
    }
  };
  const draw = async (part: Part) => {
    part.visible = true;
    const page = await load(part);
    if (disposed || !part.visible || part.task) return;
    part.canvas.width = Math.floor(part.viewport.width * dpr);
    part.canvas.height = Math.floor(part.viewport.height * dpr);
    const task = page.render({
      canvas: part.canvas, viewport: part.viewport, transform: dpr === 1 ? undefined : [dpr, 0, 0, dpr, 0, 0],
    });
    part.task = task;
    task.promise.catch((error: unknown) => {
      if (error instanceof Error && error.name === "RenderingCancelledException") return;
      console.error(`page ${part.number}: cannot draw it`, error);
    });
  };
  const release = (part: Part) => {
    part.visible = false;
    part.task?.cancel();
    part.task = null;
    part.page?.cleanup();
    part.canvas.width = 0;
    part.canvas.height = 0;
  };
  const failed = (part: Part, what: string) => (error: unknown) => console.error(`page ${part.number}: cannot ${what}`, error);
  // Pages within two screens of the viewport are drawn, their text laid out,
  // if still there a moment later (not while scrolled past); farther pictures are freed.
  const observer = new IntersectionObserver(entries => {
    for (const entry of entries) {
      const part = parts.find(p => p.box === entry.target);
      if (!part) continue;
      if (!entry.isIntersecting) {
        release(part);
        continue;
      }
      part.visible = true;
      setTimeout(() => {
        if (disposed || !part.visible) return;
        draw(part).catch(failed(part, "draw it"));
        write(part).catch(failed(part, "lay out its text"));
      }, 250);
    }
  }, { rootMargin: "200% 0px" });
  parts.forEach(p => observer.observe(p.box));

  return {
    pages: parts.map(p => p.box),
    need(pages) {
      for (const n of pages) {
        const part = parts[n - 1];
        if (part) write(part).catch(failed(part, "lay out its text"));
      }
    },
    dispose() {
      disposed = true;
      observer.disconnect();
      parts.forEach(release);
    },
  };
}
