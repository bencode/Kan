// Agents' answers as Markdown, with math and highlighted code. What they write
// is shown, never run: raw HTML is escaped and links go only to web addresses
// (the page has `kan`).
import highlighter from "highlight.js/lib/common";
import clojure from "highlight.js/lib/languages/clojure";
import dockerfile from "highlight.js/lib/languages/dockerfile";
import scheme from "highlight.js/lib/languages/scheme";
import { Marked } from "marked";
import { math } from "./math.ts";

highlighter.registerLanguage("clojure", clojure);
highlighter.registerLanguage("dockerfile", dockerfile);
highlighter.registerLanguage("scheme", scheme);

const escape = (text: string) =>
  text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

// CommonMark does not close **bold** after punctuation when a letter follows
// (**说明。**然后), as Chinese writes it all the time; this bold closes
// on any ** that has no space before it.
const strong = {
  name: "strong",
  level: "inline" as const,
  start: (src: string) => src.indexOf("**"),
  tokenizer(this: any, src: string) {
    const match = /^\*\*(?=\S)([\s\S]*?\S)\*\*/.exec(src);
    if (!match) return undefined;
    return { type: "strong", raw: match[0], text: match[1], tokens: this.lexer.inlineTokens(match[1]) };
  },
};

const marked = new Marked({
  extensions: [strong, ...math(escape)],
  gfm: true,
  breaks: true,
  renderer: {
    html: ({ text }) => escape(text),
    // Coloured when the fence names a language known here, never guessed. The
    // conversation answers its Copy button.
    code({ text, lang }) {
      const language = lang?.trim().split(/\s+/)[0] ?? "";
      const code = highlighter.getLanguage(language)
        ? highlighter.highlight(text, { language, ignoreIllegals: true }).value
        : escape(text);
      return `<div class="code"><button type="button">Copy</button><pre><code>${code}</code></pre></div>`;
    },
    link({ href, title, tokens }) {
      const label = this.parser.parseInline(tokens);
      if (!/^https?:\/\//i.test(href)) return label;
      return `<a href="${escape(href)}"${title ? ` title="${escape(title)}"` : ""} target="_blank" rel="noreferrer">${label}</a>`;
    },
    image: ({ text }) => escape(text),
  },
});

/** Answers told already: a session at work is read again every second or so,
 * and only its last words are new. */
const told = new Map<string, string>();

export function markdown(text: string): string {
  const known = told.get(text);
  if (known !== undefined) return known;
  const html = marked.parse(text, { async: false }) as string;
  if (told.size >= 500) told.clear();
  told.set(text, html);
  return html;
}
