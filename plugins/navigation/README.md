# Navigation

Kan's Navigation side panel, and an example of a Kan plugin built with Svelte 5 and TypeScript.

- **Path**: how you got to the page you are on: today's pages around it as a tree, each under the page whose link (or new tab, ↗) first led to it.
- **Time**: where today's time went: the sites that took most of it, and today's pages in time order with how long each was looked at.
- **Recall**: when you were here before: the earlier days you visited the page, or the resource it is part of (its repository, workspace, project; see `kan history resources`), each with what led there, the pages and the time. Path marks a page seen on an earlier day with ↺, which opens Recall.

## How it is made

A Kan plugin is a folder with a `manifest.json` (shaped like a Chrome extension's) and static files, served at `kan://<id>/`. This one is a Vite project whose build is that folder:

| Path | What |
|---|---|
| `public/manifest.json` | Name, version, icon, and `side_panel.default_path`, the page shown in the side panel |
| `panel.html`, `src/main.ts` | The page and its entry point |
| `src/kan.ts` | The plugin bridge, typed: `window.kan.call` runs Kan commands (as the `kan` CLI does), `window.kan.on` listens to `tab.activated` and `tab.updated` |
| `src/model.ts` | `history.graph` as a forest: each page under the page that first led to it |
| `src/recall.ts` | Recall, composed from `history.resources`, `history.search` and `history.graph` |
| `src/App.svelte` | Follows the tab the person sees; switches views |
| `src/PathView.svelte`, `src/TimeView.svelte`, `src/RecallView.svelte` | The three views |

```sh
npm install
npm run build    # svelte-check, then vite build into dist/
```

`scripts/bundle.sh` builds it and copies `dist/` into `Kan.app/Contents/Resources/plugins/navigation`. To work on it against a development instance, link the build in as a user plugin (which wins over the built-in one) and reload the panel after each build:

```sh
ln -s "$PWD/dist" "$KAN_HOME/plugins/navigation"
npm run dev      # rebuilds on change
```
