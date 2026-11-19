// Agents' answers as Markdown. What they write is shown, never run: raw HTML
// is escaped and links go only to web addresses (the page has `kan`).
import { Marked } from "marked";

const escape = (text: string) =>
  text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

const marked = new Marked({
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
