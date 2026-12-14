import { defineConfig } from "vite";

// Emits static assets only: ZigForge serves them; no Node runtime at deploy.
export default defineConfig({
  build: {
    outDir: "dist",
    emptyOutDir: true,
    lib: {
      entry: "src/index.ts",
      formats: ["es"],
      fileName: () => "zigforge-ui.js",
    },
    rollupOptions: {
      // Lit and Web Awesome are resolved at build time and bundled once.
      output: { inlineDynamicImports: true },
    },
  },
});
