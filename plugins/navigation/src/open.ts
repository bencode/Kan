import { kan } from "./client";
import type { Page } from "./model";

/**
 * Chrome's "switch to tab": a page open in a tab shows that tab; any other
 * opens in a new tab, in the background for Cmd-click or middle-click. A tab
 * closed since the panel last looked is opened again.
 */
export async function openPage(page: Page, activeTab: number | null, event: MouseEvent) {
  if (event.button === 2 || (activeTab !== null && page.tabs.includes(activeTab))) return;
  const background = event.metaKey || event.button === 1;
  for (const tab of page.tabs) {
    try {
      await kan.tab.show({ tab });
      return;
    } catch {
      // Closed meanwhile: try the next, or open the page.
    }
  }
  await kan.tab.open({ url: page.url, background });
}
