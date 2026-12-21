// Times as the chat shows them.

/** How long, in the largest units that say it: 6s, 1m 20s, 2h 5m. */
export function duration(ms: number): string {
  const s = Math.max(0, Math.round(ms / 1000));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return s % 60 ? `${m}m ${s % 60}s` : `${m}m`;
  const h = Math.floor(m / 60);
  return m % 60 ? `${h}h ${m % 60}m` : `${h}h`;
}

/** The time of day, as the person's clock shows it. */
export function clock(ms: number): string {
  return new Date(ms).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
}

/** A day's name: Today, Yesterday, else its date. */
export function day(ms: number, now = Date.now()): string {
  const d = new Date(ms).toDateString();
  if (d === new Date(now).toDateString()) return "Today";
  if (d === new Date(now - 86_400_000).toDateString()) return "Yesterday";
  return new Date(ms).toLocaleDateString(undefined, { month: "short", day: "numeric", weekday: "short" });
}
