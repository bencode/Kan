// Agents' answers as Markdown. What they write is shown, never run: raw HTML
// is escaped and links go only to web addresses (the page has `kan`).
import { Marked } from "marked";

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
  extensions: [strong],
  gfm: true,
  breaks: true,
  renderer: {
    html: ({ text }) => escape(text),
    link({ href, title, tokens }) {
      const label = this.parser.parseInline(tokens);
      if (!/^https?:\/\//i.test(href)) return label;
      return `<a href="${escape(href)}"${title ? ` title="${escape(title)}"` : ""} target="_blank" rel="noreferrer">${label}</a>`;
    },
    image: ({ text }) => escape(text),
  },
});

export function markdown(text: string): string {
  return marked.parse(text, { async: false }) as string;
}
