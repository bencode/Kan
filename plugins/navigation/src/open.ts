import { kan } from "./kan";
import type { Page } from "./model";

/**
 * Chrome's "switch to tab": a page open in a tab shows that tab; any other
 * opens in a new tab, in the background for Cmd-click or middle-click.
 */
export function openPage(page: Page, activeTab: number | null, event: MouseEvent) {
  if (event.button === 2 || (activeTab !== null && page.tabs.includes(activeTab))) return;
  const background = event.metaKey || event.button === 1;
  void (page.tabs.length ? kan.showTab(page.tabs[0]) : kan.openTab(page.url, background));
}
