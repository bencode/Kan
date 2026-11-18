import { svelte } from "@sveltejs/vite-plugin-svelte";
import { defineConfig } from "vite";

// The build is the plugin Kan loads: dist/ holds manifest.json (from public/),
// index.html and its assets, with relative URLs so they resolve under
// kan://monitor/.
export default defineConfig({
  base: "./",
  plugins: [svelte()],
  build: { outDir: "dist", emptyOutDir: true },
});
