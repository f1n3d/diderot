// Bundles the engine as an IIFE for the app's invisible WebView, and the syntax colors of code blocks (src/highlight.ts).
// Tools/third-party-notices.mjs builds with the same options, to list the packages they put in.
import { build } from "esbuild";
import { fileURLToPath, pathToFileURL } from "node:url";
import path from "node:path";
import fs from "node:fs";

const here = path.dirname(fileURLToPath(import.meta.url));

export const engineOptions = {
  entryPoints: [path.join(here, "src/engine.ts")],
  bundle: true,
  format: "iife",
  platform: "browser",
  target: ["safari26"],
  minify: true,
  sourcemap: false,
  define: { "process.env.NODE_ENV": '"production"' },
};

// The syntax colors of code blocks, for a JavaScript context of the app's own: no page, so no browser globals.
export const highlightOptions = {
  entryPoints: [path.join(here, "src/highlight.ts")],
  bundle: true,
  format: "iife",
  platform: "neutral",
  mainFields: ["module", "main"],
  target: ["safari26"],
  minify: true,
  sourcemap: false,
};

// Run itself (`node build.mjs`), not imported; the real path, as `import.meta.url` has it.
if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  const outfile = path.resolve(here, "../Diderot/Resources/Engine/engine.js");
  fs.mkdirSync(path.dirname(outfile), { recursive: true });
  await build({ ...engineOptions, outfile, logLevel: "info" });
  console.log(`engine.js: ${(fs.statSync(outfile).size / 1024 / 1024).toFixed(2)} MB`);

  const highlight = path.resolve(here, "../Diderot/Resources/Engine/highlight.js");
  await build({ ...highlightOptions, outfile: highlight, logLevel: "info" });
  console.log(`highlight.js: ${(fs.statSync(highlight).size / 1024 / 1024).toFixed(2)} MB`);
}
