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

/** Events a plugin page can listen to with kan.on. */
export type Events = {
  "tab.activated": TabActivated;
  "tab.updated": TabUpdated;
};
