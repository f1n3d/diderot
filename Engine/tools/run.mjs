// Runs one of the TypeScript tools here with Node, bundled by esbuild: `node tools/run.mjs tools/check.ts`.
// With `--docmost`, imports of `editor-ext/…` resolve to Docmost's editor extensions in a Docmost checkout next to this
// repository (or at DOCMOST_CHECKOUT), for the tools that run Docmost's own editor (observe-docmost, compare-docmost,
// compare-keys, compare-order), and `docmost-y-tiptap` to y-tiptap with Docmost's change to it instead of the engine's.
import { build } from "esbuild";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";
import os from "node:os";
import fs from "node:fs";

const args = process.argv.slice(2);
const entry = args.find((arg) => !arg.startsWith("--"));
const engine = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const checkoutDirectory = process.env.DOCMOST_CHECKOUT ? path.resolve(process.env.DOCMOST_CHECKOUT) : path.resolve(engine, "../../docmost");
const editorExt = path.join(checkoutDirectory, "packages/editor-ext/src");
if (args.includes("--docmost") && !fs.existsSync(editorExt)) {
  console.error(`No Docmost checkout at ${path.dirname(path.dirname(path.dirname(editorExt)))}`);
  process.exit(1);
}
// Older packages make checks red that have nothing wrong (table-check with a Yjs before 13.6.33). pnpm keeps what it installed
// as the lockfile's last part.
const installedLock = path.join(engine, "node_modules/.pnpm/lock.yaml");
if (!fs.existsSync(installedLock) || !fs.readFileSync(path.join(engine, "pnpm-lock.yaml"), "utf8").endsWith(fs.readFileSync(installedLock, "utf8"))) {
  console.error("Engine/node_modules isn't what pnpm-lock.yaml asks for: run `corepack pnpm install --frozen-lockfile` in Engine/");
  process.exit(1);
}
const directory = fs.mkdtempSync(path.join(os.tmpdir(), "engine-tool-"));
const outfile = path.join(directory, "tool.cjs");
/**
 * Docmost's sources resolve their packages through our node_modules first, then through the checkout's own: with
 * Docmost's dependencies installed there, they got a ProseMirror of their own, and a state with plugins from both sides
 * failed ("Adding different instances of a keyed plugin").
 */
const ours = {
  name: "ours",
  setup(bundler) {
    const checkout = fs.realpathSync(path.dirname(path.dirname(path.dirname(editorExt))));
    bundler.onResolve({ filter: /^[^./]/ }, async (resolving) => {
      if (resolving.pluginData?.ours || !resolving.importer.startsWith(checkout + path.sep)) return undefined;
      const found = await bundler.resolve(resolving.path, { kind: resolving.kind, resolveDir: engine, pluginData: { ours: true } });
      return found.errors.length ? undefined : found;
    });
  },
};
/**
 * y-tiptap as Docmost's client runs it (its patch in the checkout's `patches/`), for compare-order: the engine's own
 * patch taken out of the installed package, Docmost's put in. It imports what the installed package imports.
 */
const docmostBinding = {
  name: "docmost-y-tiptap",
  setup(bundler) {
    const installed = fs.realpathSync(path.join(engine, "node_modules/@tiptap/y-tiptap"));
    bundler.onResolve({ filter: /^docmost-y-tiptap$/ }, () => {
      const copy = path.join(directory, "docmost-y-tiptap");
      if (!fs.existsSync(copy)) {
        fs.mkdirSync(path.join(copy, "dist"), { recursive: true });
        for (const file of ["index.js", "index.cjs"]) fs.copyFileSync(path.join(installed, "dist", file), path.join(copy, "dist", file));
        // Docmost's patch has hunks without context lines, which BSD patch places wrongly.
        const patch = (file, reverse) => {
          // Not inside a repository that holds the temporary folder: git would apply relative to its root.
          const env = { ...process.env, GIT_CEILING_DIRECTORIES: directory };
          const result = spawnSync("git", ["apply", "--unidiff-zero", ...(reverse ? ["-R"] : []), file], { cwd: copy, env, encoding: "utf8" });
          if (result.status !== 0) throw new Error(`git apply ${file}: ${result.stdout}${result.stderr}`);
        };
        const theirs = path.join(checkoutDirectory, "patches/@tiptap__y-tiptap@3.3.1.patch");
        if (!fs.existsSync(theirs)) throw new Error(`No change to y-tiptap in ${checkoutDirectory}: Docmost has it from 0.98.1`);
        patch(path.join(engine, "patches/@tiptap__y-tiptap@3.3.1.patch"), true);
        patch(theirs, false);
      }
      return { path: path.join(copy, "dist/index.js"), namespace: "file" };
    });
    bundler.onResolve({ filter: /^[^./]/ }, async (resolving) => {
      if (resolving.pluginData?.docmostBinding || !resolving.importer.startsWith(path.join(directory, "docmost-y-tiptap") + path.sep)) return undefined;
      return bundler.resolve(resolving.path, { kind: resolving.kind, resolveDir: path.join(installed, "dist"), pluginData: { docmostBinding: true } });
    });
  },
};
try {
  await build({
    entryPoints: [entry],
    bundle: true,
    platform: "node",
    format: "cjs",
    outfile,
    alias: args.includes("--docmost") ? { "editor-ext": editorExt } : {},
    plugins: args.includes("--docmost") ? [docmostBinding, ours] : [],
    define: { "process.env.NODE_ENV": '"production"' },
    logLevel: "warning",
  });
  const { status } = spawnSync(process.execPath, [outfile], { stdio: "inherit", cwd: engine });
  process.exitCode = status ?? 1;
} finally {
  fs.rmSync(directory, { recursive: true, force: true });
}
