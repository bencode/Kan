# Monitor

What Kan itself uses, for developing Kan. Off by default: add `"monitor"` to `plugins.enabled` in `config.json`, then open `kan://monitor/` or pick Monitor in the side panel.

- **Totals**: memory (the footprint Activity Monitor shows) and CPU (percent of one core) of all Kan's processes, with the last three minutes as lines.
- **Processes**: Kan itself; the tabs each renderer runs, heaviest first (click to switch to the tab); Kan's own pages (side panels, DevTools, plugin backgrounds); Chromium's helpers (GPU, network, storage, a renderer with no page yet).
- How many tabs have no process (not loaded yet, or discarded), and kan.db's size.

It reads `app.status` and `tab.list` every two seconds while the page is visible and nothing while hidden. CPU is the change in each process's CPU time between two readings; the core supplies only the readings.

| Path | What |
|---|---|
| `src/model.ts` | A reading as sections of rows: CPU rates, names for pages and process types (tested in `test/`) |
| `src/App.svelte` | Reads while visible, shows totals and sections |
| `src/Spark.svelte` | The sparklines |
