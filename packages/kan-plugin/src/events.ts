/** The tab the person sees changed (Chrome's tabs.onActivated). */
export type TabActivated = {
  tab: number;
};

/** A tab's address, title or loading changed; only what changed is present
 * (Chrome's tabs.onUpdated). */
export type TabUpdated = {
  tab: number;
  url?: string;
  title?: string;
  loading?: boolean;
};

/** A statement was added, its body changed, or it was deleted. */
export type StatementChanged = {
  id: number;
  kind: string;
  change: "added" | "updated" | "deleted";
  /** The pages it is about (without #fragments). */
  urls: string[];
};

/** Events a plugin page can listen to with kan.on. */
export type Events = {
  "tab.activated": TabActivated;
  "tab.updated": TabUpdated;
  "statement.changed": StatementChanged;
};
