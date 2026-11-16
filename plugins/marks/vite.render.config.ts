import { defineConfig } from "vite";

// dist/render.js: what runs in the web page, one classic script with
// rough.js inside, so it can be sent whole through page.eval.
export default defineConfig({
  build: {
    outDir: "dist",
    emptyOutDir: false,
    lib: { entry: "src/render.ts", formats: ["iife"], name: "kanMarksRender", fileName: () => "render.js" },
  },
});
