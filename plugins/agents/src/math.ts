// LaTeX in agents' answers as MathML, which the page shows itself. Every way
// agents write it: $…$ and \(…\) in a line, $$…$$ and \[…\] on their own.
import type { TokenizerAndRendererExtension } from "marked";
import temml from "temml";

/** What is not LaTeX temml can read shows as it was written. */
function render(source: string, tex: string, displayMode: boolean, escape: (text: string) => string): string {
  try {
    const shown = temml.renderToString(tex.trim(), { displayMode, throwOnError: true, trust: false });
    return displayMode ? `<span class="math">${shown}</span>` : shown;
  } catch (error) {
    if (!(error instanceof temml.ParseError)) console.error("[agents] math", tex, error);
    return escape(source);
  }
}

const own = /^(?:\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\])/;
// A $ opens before anything but a space and closes after anything but one,
// with no letter or number next: prices and shell variables are not math.
const inLine = /^(?:\$(?![\s$])((?:\\.|[^\\$\n])+?)(?<!\s)\$(?![\w$])|\\\(([\s\S]+?)\\\))/;

export function math(escape: (text: string) => string): TokenizerAndRendererExtension[] {
  return [
    {
      name: "mathBlock",
      level: "block",
      start: src => /\n {0,3}(?:\$\$|\\\[)/.exec(src)?.index,
      tokenizer(src) {
        const lead = /^ {0,3}/.exec(src)?.[0] ?? "";
        const match = own.exec(src.slice(lead.length));
        // Words after it on its last line make it part of a paragraph.
        if (!match || !/^[ \t]*(?:\n|$)/.test(src.slice(lead.length + match[0].length))) return undefined;
        return { type: "mathBlock", raw: lead + match[0], tex: match[1] ?? match[2] };
      },
      renderer: token => render(token.raw, token.tex, true, escape),
    },
    {
      name: "math",
      level: "inline",
      start: src => /\$|\\[([]/.exec(src)?.index,
      tokenizer(src) {
        const display = own.exec(src);
        const match = display ?? inLine.exec(src);
        if (!match) return undefined;
        return { type: "math", raw: match[0], tex: match[1] ?? match[2], display: !!display };
      },
      renderer: token => render(token.raw, token.tex, token.display, escape),
    },
  ];
}
