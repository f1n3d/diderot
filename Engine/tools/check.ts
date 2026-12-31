// Checks the engine's extensions against what Docmost's editor makes of documents, as recorded in spec/ (see
// FORMAT.md): the same schema, the same plugins that change documents, the same block ids and the same result for
// every scenario. Exits with 1 on any difference.
import fs from "node:fs";
import { describeDocumentPlugins, describeSchema } from "./describe-schema";
import { describeBlockIds, describeTabIds, describeTabsOnCreate, runScenarios } from "./behaviors";
import { pageExtensions, schemaExtensions } from "../src/schema";

// Left out on purpose (FORMAT.md): the footnote plugin's refusal of text selections that cross footnotes, and its
// renumbering after steps that cancel out in front of a reference.
const leftOutFilters = new Set(["footnoteRules"]);
const leftOutScenarios = new Set(["footnotes trigger: no change before a reference"]);

let differences = 0;

// TipTap's warnings (e.g. two extensions of one name) count as differences: one left standing would hide new ones.
const warn = console.warn;
console.warn = (...args: unknown[]) => {
  differences++;
  warn(...args);
};

function expected(name: string): Record<string, unknown> {
  const { docmost, ...data } = JSON.parse(fs.readFileSync(`spec/${name}.json`, "utf8"));
  console.log(`spec/${name}.json: Docmost ${docmost}`);
  return data;
}

/** Compares two lists or maps entry by entry, keyed by `key`; prints each entry that differs. */
function compare(label: string, want: unknown, have: unknown, key?: (entry: any) => string) {
  const plain = (value: unknown) => JSON.parse(JSON.stringify(value));
  const entries = (value: unknown): [string, unknown][] =>
    Array.isArray(value) && key ? value.map((entry) => [key(entry), entry]) : Object.entries(plain(value) as object);
  const wanted = new Map(entries(plain(want)));
  const had = new Map(entries(plain(have)));
  for (const name of new Set([...wanted.keys(), ...had.keys()])) {
    // As text, so the order of keys counts too: it is the order in the document's JSON.
    if (JSON.stringify(wanted.get(name)) === JSON.stringify(had.get(name))) continue;
    differences++;
    console.log(`✗ ${label} ${name}\n  Docmost: ${JSON.stringify(wanted.get(name))}\n  engine:  ${JSON.stringify(had.get(name))}`);
  }
}

const schema = expected("schema");
// Left out on purpose (FORMAT.md), Docmost's checks that are functions: TipTap's of a cell's `colwidth`, as older web
// editors store lists it refuses and pages with those have to open, and those of "Recently updated", which the engine only
// keeps.
for (const { name, attrs } of schema.nodes as { name: string; attrs: Record<string, { validate?: string }> }[]) {
  for (const [attribute, spec] of Object.entries(attrs)) {
    if (spec.validate === "(function)" && (attribute === "colwidth" || name === "recentlyUpdated")) delete spec.validate;
  }
}
const ownSchema = describeSchema(schemaExtensions);
compare("schema", { topNode: schema.topNode, nodeOrder: (schema.nodes as any[]).map((node) => node.name), markOrder: (schema.marks as any[]).map((mark) => mark.name) },
  { topNode: ownSchema.topNode, nodeOrder: ownSchema.nodes.map((node) => node.name), markOrder: ownSchema.marks.map((mark) => mark.name) });
compare("node", schema.nodes, ownSchema.nodes, (node) => node.name);
compare("mark", schema.marks, ownSchema.marks, (mark) => mark.name);
const plugins = expected("plugins") as { plugins: { key: string; filters: boolean }[] };
for (const plugin of plugins.plugins) plugin.filters &&= !leftOutFilters.has(plugin.key);
compare("plugins", plugins, describeDocumentPlugins(schemaExtensions));
const behaviors = expected("behaviors");
compare("block ids", behaviors.blockIds, describeBlockIds(schemaExtensions));
compare("tab ids", behaviors.tabIds, describeTabIds(schemaExtensions));
compare("tabs on create", { content: behaviors.tabsOnCreate }, { content: describeTabsOnCreate(schemaExtensions) });
const withoutLeftOut = (results: object) => Object.fromEntries(Object.entries(results).filter(([name]) => !leftOutScenarios.has(name)));
compare("scenario", withoutLeftOut(behaviors.results as object), withoutLeftOut(runScenarios(schemaExtensions)));

// Bound to a page, the engine makes the automatic changes of the server's version (`pageExtensions`): 0.98.1's web editor
// writes no paragraph at the end there, and up to 0.98.0 diagrams got no ids. The schema stays the same. Only 0.99's cuts
// back a cell wider than its table (the scenarios above, table-check).
for (const [docmost0981, docmost099] of [[false, false], [true, false], [true, true]]) {
  const extensions = pageExtensions(docmost0981, docmost099);
  const idTypes = (extensions.find((extension) => extension.name === "uniqueID")?.options as { types?: string[] } | undefined)?.types;
  compare(`page extensions (0.98.1: ${docmost0981}, 0.99: ${docmost099})`,
    { trailingParagraph: !docmost0981, idTypes: docmost0981 ? ["heading", "paragraph", "transclusionSource", "sectionAnchor", "drawio", "excalidraw"] : ["heading", "paragraph", "transclusionSource"], schema: true },
    { trailingParagraph: extensions.some((extension) => extension.name === "trailingNode"), idTypes,
      schema: JSON.stringify(describeSchema(extensions)) === JSON.stringify(ownSchema) });
}

console.log(differences ? `${differences} difference(s)` : "The engine matches Docmost's format.");
process.exitCode = differences ? 1 : 0;
