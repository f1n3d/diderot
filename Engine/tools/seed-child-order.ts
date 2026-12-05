// Gives a page Docmost 0.98.1's order of table columns and footnotes (FORMAT.md, "Child order"), as Docmost's block
// edits write it, for the UI test of such a page (Tools/run-uitests.sh). Connected as a client of the collab server, it
// shows each table's columns in the order COLUMNS names (original columns from 1, "3,1,2") and the footnotes in the
// order of their references, and leaves the cells and footnotes where they are:
//
//   SEED_COLLAB_URL=ws://localhost:3003/collab SEED_PAGE=<page id> SEED_TOKEN=<collab token> COLUMNS=3,1,2 \
//     node tools/run.mjs tools/seed-child-order.ts
//
// For tables without merged cells, as the test's.
import { HocuspocusProvider } from "@hocuspocus/provider";
import * as Y from "yjs";
import { cellKey } from "../src/order";

const [url, page, token] = ["SEED_COLLAB_URL", "SEED_PAGE", "SEED_TOKEN"].map((name) => {
  const value = process.env[name];
  if (!value) throw new Error("SEED_COLLAB_URL, SEED_PAGE and SEED_TOKEN are needed");
  return value;
});
const columns = (process.env.COLUMNS ?? "").split(",").map(Number);
if (columns.length === 0 || [...columns].sort((a, b) => a - b).some((column, index) => column !== index + 1)) {
  throw new Error(`COLUMNS isn't an order of columns: ${process.env.COLUMNS ?? ""}`);
}

// esbuild bundles the tools as CommonJS, which has no top-level await.
async function seed() {
  const document = new Y.Doc();
  const provider = new HocuspocusProvider({ url, name: `page.${page}`, token, document });
  const deadline = setTimeout(() => {
    console.error("No sync with the collab server within 30 s");
    process.exit(1);
  }, 30_000);
  await new Promise<void>((resolve, reject) => {
    provider.on("synced", ({ state }: { state: boolean }) => state && resolve());
    provider.on("authenticationFailed", ({ reason }: { reason: string }) => reject(new Error(`Collab server refused: ${reason}`)));
  });

  const elements = (parent: Y.XmlFragment) => parent.toArray().filter((child): child is Y.XmlElement => child instanceof Y.XmlElement);
  const all = (parent: Y.XmlFragment, name: string): Y.XmlElement[] =>
    elements(parent).flatMap((child) => [...(child.nodeName === name ? [child] : []), ...all(child, name)]);

  const fragment = document.getXmlFragment("default");
  let tables = 0;
  document.transact(() => {
    for (const table of all(fragment, "table")) {
      const rows = elements(table);
      if (rows.some((row) => elements(row).length !== columns.length)) continue;
      table.setAttribute("docmostTableColumns", columns as never);
      for (const row of rows) {
        const keys = elements(row).map((cell) => {
          const key = cellKey(cell);
          cell.setAttribute("docmostColumnId", key);
          return key;
        });
        row.setAttribute("docmostColumnBasis", { columns, cells: columns.map((column) => keys[column - 1]), canonical: keys } as never);
      }
      tables++;
    }
    // The footnotes in the order of their references, which number them then.
    const footnotes = elements(fragment).at(-1);
    if (footnotes?.nodeName === "footnotes") {
      const ids = all(fragment, "footnoteReference").map((reference) => reference.getAttribute("data-id"));
      footnotes.setAttribute("docmostFootnoteOrder", ids as never);
    }
  });

  while (provider.hasUnsyncedChanges) await new Promise((resolve) => setTimeout(resolve, 100));
  clearTimeout(deadline);
  provider.destroy();
  console.log(`Column order ${columns.join(",")} on ${tables} table(s)`);
  return tables;
}

seed().then((tables) => process.exit(tables > 0 ? 0 : 1), (error) => {
  console.error(String(error));
  process.exit(1);
});
