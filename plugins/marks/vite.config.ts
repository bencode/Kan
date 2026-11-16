import { svelte } from "@sveltejs/vite-plugin-svelte";
import { defineConfig } from "vite";

// The plugin Kan loads, in dist/: manifest.json (from public/), the side
// panel (panel.html and its assets) and the background (background.js, its
// exports kept: Kan calls the default one). Relative URLs, so everything
// resolves under kan://marks/. render.js comes from vite.render.config.ts.
export default defineConfig({
  base: "./",
  plugins: [svelte()],
  build: {
    outDir: "dist",
    emptyOutDir: true,
    rollupOptions: {
      input: { panel: "panel.html", background: "src/background.ts" },
      preserveEntrySignatures: "strict",
      output: { entryFileNames: "[name].js" },
    },
  },
});
