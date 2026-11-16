// When a page gets its title, put its tab into the existing group it clearly
// belongs to. Tabs already in a group, and tabs whose group the person
// changed (groupedBy "human"), are left alone.

import type { Background } from "@kan/plugin";
import { pick } from "./match.ts";

export default (async (event, kan) => {
  if (event.type !== "tab.updated" || !event.changed.title) return;
  const [tabs, groups] = await Promise.all([kan.tab.list(), kan.group.list()]);
  // As it is now: runs are queued, so the event's snapshot may be behind.
  const tab = tabs.find(t => t.id === event.tab.id);
  if (!tab || tab.group !== undefined || tab.groupedBy === "human" || !/^(https?|file):/.test(tab.url)) return;
  const match = pick(tab, tabs, groups);
  if (match) await kan.group.add({ group: match.group, tabs: [tab.id] });
}) satisfies Background;
