// Applies random transactions like the engine's (blocks replaced, inserted, deleted, moved, split; attributes; typing;
// footnote references; changes from other users) to the app's test documents, with Docmost's extensions and with ours
// side by side, and reports where the documents differ (`pnpm run compare`, needs a Docmost checkout like observe).
// SEED and ROUNDS (four transactions each) vary the run.
import fs from "node:fs";
import { Editor, type AnyExtension, type JSONContent } from "@tiptap/core";
import { Fragment, Node as PMNode, type Schema } from "@tiptap/pm/model";
import { EditorState, type Transaction } from "@tiptap/pm/state";
import { docmostExtensions } from "./docmost-reference";
import { editorOptions, schemaExtensions } from "../src/schema";

let seed = Number(process.env.SEED ?? 1);
const rounds = Number(process.env.ROUNDS ?? 500);
const random = () => {
  // Factors small enough to stay exact: past 2^53 the generator lost bits and soon went in circles.
  seed = (seed * 48271) % 2147483647;
  return seed / 2147483647;
};
const pick = <T>(list: T[]): T => list[Math.floor(random() * list.length)];

/** An editor whose block ids come from a counter, so both sides number alike. */
function setup(extensions: AnyExtension[]) {
  const counter = { next: 0 };
  const repeatable = extensions.map((extension) =>
    extension.name === "uniqueID" ? extension.configure({ generateID: () => `id${++counter.next}` }) : extension,
  );
  return { editor: new Editor({ ...editorOptions, extensions: repeatable, content: { type: "doc", content: [{ type: "paragraph" }] } }), counter };
}
const sides = [setup(docmostExtensions), setup(schemaExtensions)];

const t = (text: string) => ({ type: "text", text });
const ref = (id: string) => ({ type: "footnoteReference", attrs: { "data-id": id } });
const p = (...content: JSONContent[]) => ({ type: "paragraph", content });
const tab = (label: string, id: string | undefined, ...content: JSONContent[]) =>
  ({ type: "tab", ...(id === undefined ? {} : { attrs: { id } }), content: [{ type: "tabLabel", content: label ? [t(label)] : [] }, { type: "tabPanel", content }] });
const tabs = (...items: JSONContent[]) => ({ type: "tabs", content: items });
const card = { type: "integrationCard", attrs: { url: "https://github.com/o/r/issues/1", provider: "github" } };
const chip = { type: "integrationMention", attrs: { url: "https://linear.app/o/issue/A-1", provider: "linear" } };
const providerLink = (text: string) => ({ type: "text", text, marks: [{ type: "link", attrs: { href: "https://gitlab.com/o/r/-/issues/2", integrationProvider: "gitlab" } }] });
const date = (day: string) => ({ type: "date", attrs: { date: day } });
const hint = (text: string) => ({ type: "templatePlaceholder", attrs: { hint: text } });
const sharePoint = "https://contoso.sharepoint.com/sites/team";
const microsoftFile = { type: "microsoftFile", attrs: { items: [{ driveId: "d1", itemId: "i1", webUrl: `${sharePoint}/Plan.docx`, name: "Plan.docx" }] } };
const microsoftFolder = { type: "microsoftFolder", attrs: { driveId: "d1", itemId: "f1", webUrl: `${sharePoint}/Shared`, name: "Shared" } };
const folderAsPictures = { type: "microsoftFolder", attrs: { ...microsoftFolder.attrs, view: "gallery" } };
const htmlBlock = { type: "htmlBlock", attrs: { htmlBlockId: "h1", revision: 3, height: 240 } };
const cloudFile = { type: "cloudFile", attrs: { provider: "dropbox", items: [{ itemId: "id:1", webUrl: "https://www.dropbox.com/scl/fi/1/Plan.pdf", name: "Plan.pdf" }] } };
const cloudFolder = { type: "cloudFolder", attrs: { itemId: "42", name: "Shared", webUrl: "https://app.box.com/folder/42" } };
const cell = (text: string, attrs: Record<string, unknown> = {}) => ({ type: "tableCell", attrs, content: [p(...(text ? [t(text)] : []))] });
const table = (...rows: JSONContent[][]) => ({ type: "table", content: rows.map((content) => ({ type: "tableRow", content })) });
/** Cells that span more columns than their table has, as an import leaves them. */
const wideTitle = table([cell("Title", { colspan: 9 })], [cell("a"), cell("b")]);
const wideCells = table([cell("One"), cell("Wide", { colspan: 6, rowspan: 2, colwidth: [90, 80, 0, 70, 61, 50] })], [cell("c", { colwidth: [120] })],
  [cell("d"), cell("Less", { colspan: 4 })], [cell("e"), cell("f"), cell("g")], [cell("h")]);
const inCallout = (...content: JSONContent[]) => ({ type: "tableCell", content: [{ type: "callout", content }] });
/** Cells that overlap, as after two people merged at the same time, beside one with a table of its own. */
const overlapping = table([cell("a"), cell("Tall", { rowspan: 3 }), cell("b")], [cell("Wide", { colspan: 5, colwidth: [90, 80, 70, 60, 50] })],
  [cell("c", { colspan: 2, rowspan: 2 }), inCallout(wideTitle)], [cell("d"), cell("Wider", { colspan: 7 })]);
/** A table with random spans and widths: cells overlap, rows are too short, a cell holds another table. */
function randomTable(inner = false): JSONContent {
  const upTo = (most: number) => 1 + Math.floor(random() * most);
  return table(...Array.from({ length: upTo(4) }, () => Array.from({ length: upTo(3) }, (): JSONContent => {
    if (!inner && random() < 0.1) return inCallout(p(t("in")), randomTable(true));
    const colspan = random() < 0.5 ? 1 : upTo(6), rowspan = random() < 0.6 ? 1 : upTo(3);
    const colwidth = random() < 0.6 ? null : Array.from({ length: colspan }, () => pick([0, 50, 75, 120]));
    return cell("r", { colspan, rowspan, colwidth });
  })));
}
const fixtures = "../Packages/DocmostKit/Tests/DocmostKitTests/Fixtures";
const documents: JSONContent[] = [
  ...fs.readdirSync(fixtures).filter((name) => name.startsWith("fixture-")).map((name) => JSON.parse(fs.readFileSync(`${fixtures}/${name}`, "utf8"))),
  JSON.parse(fs.readFileSync("../Tools/editor-test-page.json", "utf8")),
  { type: "doc", content: [
    { type: "paragraph", content: [t("x"), ref("f2"), t("y"), ref("f1")] },
    { type: "bulletList", content: [{ type: "listItem", content: [{ type: "paragraph", content: [ref("f3")] }] }] },
    { type: "footnotes", content: ["f1", "f2", "f3", "f9"].map((id) => ({ type: "footnote", attrs: { id, "data-id": id }, content: [{ type: "paragraph", content: [t(`note ${id}`)] }] })) },
  ] },
  // Docmost 0.97: tabs (one without an id, one with a taken id), integration links, sorted subpages.
  { type: "doc", content: [
    p(t("before")),
    tabs(
      tab("One", "ta", p(t("first panel")), { type: "bulletList", content: [{ type: "listItem", content: [p(t("item"))] }] }),
      tab("Two", "tb", p(t("second"), ref("f1")), { type: "callout", content: [p(t("in a callout"))] }),
      tab("", "", p(t("no id"))),
      tab("Four", "ta", p(t("taken id"))),
    ),
    p(t("see "), chip, t(" and "), providerLink("the issue")),
    card,
    { type: "subpages", attrs: { sortBy: "recent" } },
    { type: "columns", content: [{ type: "column", content: [tabs(tab("In a column", "tc", p(t("c"))))] }, { type: "column", content: [p(t("d"))] }] },
    p(t("after")),
    { type: "footnotes", content: [{ type: "footnote", attrs: { id: "f1", "data-id": "f1" }, content: [p(t("note"))] }] },
  ] },
  // Docmost 0.98: dates, a template's hints (also as a heading's only content and in a cell), Microsoft 365 files and
  // folders, audio with its file's name.
  { type: "doc", content: [
    p(t("due "), date("2026-11-20"), t(" by "), hint("the owner")),
    { type: "heading", attrs: { level: 2 }, content: [hint("Name the goal")] },
    { type: "table", content: [{ type: "tableRow", content: [
      { type: "tableCell", content: [p(hint("Who"))] },
      { type: "tableCell", content: [p(date("2027-01-31"), ref("f1"))] },
    ] }] },
    { type: "audio", attrs: { src: "/api/files/a1/memo.m4a", name: "memo.m4a", attachmentId: "a1", size: 1200 } },
    microsoftFile,
    microsoftFolder,
    { type: "bulletList", content: [{ type: "listItem", content: [p(t("on "), date("2026-12-24"))] }] },
    p(t("after")),
    { type: "footnotes", content: [{ type: "footnote", attrs: { id: "f1", "data-id": "f1" }, content: [p(t("note"))] }] },
  ] },
  // Docmost 0.99: HTML blocks (also in a synced block), Box and Dropbox, a folder as pictures, cells wider than their
  // table, two of the same next to each other.
  { type: "doc", content: [
    p(t("before")),
    wideTitle,
    wideTitle,
    htmlBlock,
    { type: "transclusionSource", content: [htmlBlock, wideCells] },
    overlapping,
    cloudFile,
    cloudFolder,
    folderAsPictures,
    p(t("after")),
  ] },
].filter((doc) => {
  try {
    PMNode.fromJSON(sides[0].editor.schema, doc);
    return true;
  } catch {
    return false; // Fixtures with unknown types test the app's fallback.
  }
});
const newBlocks: JSONContent[] = [
  { type: "paragraph", content: [t("new "), ref("fa")] },
  { type: "paragraph", attrs: { indent: 3 }, content: [t("indented")] },
  { type: "heading", attrs: { level: 3, indent: 2 }, content: [t("H"), ref("fb")] },
  { type: "bulletList", content: [{ type: "listItem", content: [{ type: "paragraph", attrs: { indent: 4 }, content: [t("li"), ref("fc")] }] }] },
  { type: "table", content: [
    { type: "tableRow", content: [{ type: "tableCell", content: [{ type: "paragraph", attrs: { indent: 1 }, content: [ref("fd")] }] }, { type: "tableCell", content: [{ type: "paragraph" }] }] },
    { type: "tableRow", content: [{ type: "tableCell", content: [{ type: "paragraph" }] }] },
  ] },
  { type: "image", attrs: { src: "/a.png" } },
  { type: "callout", content: [{ type: "paragraph", attrs: { indent: 2 }, content: [t("c")] }] },
  { type: "transclusionSource", content: [{ type: "paragraph", content: [t("s"), ref("fa")] }] },
  { type: "paragraph", content: [t("visit https://example.com ")] },
  tabs(tab("New", undefined, p(t("n")))),
  tabs(tab("Copy", "ta", p(t("copy"))), tab("Empty", "", p())),
  card,
  p(t("chip "), chip),
  { type: "subpages", attrs: { sortBy: "title-asc" } },
  p(t("by "), date("2026-11-21"), t(" ")),
  p(hint("Describe it")),
  microsoftFile,
  microsoftFolder,
  { type: "audio", attrs: { src: "/api/files/a2/talk.mp3", name: "talk.mp3" } },
  folderAsPictures,
  htmlBlock,
  cloudFile,
  cloudFolder,
  wideTitle,
  wideCells,
  overlapping,
];

type Change = [label: string, apply: (tr: Transaction, schema: Schema) => void];

/** A random change, drawn from the document as it is on both sides. */
function randomChange(doc: PMNode): Change {
  const blocks: { pos: number; node: PMNode }[] = [];
  doc.descendants((node, pos) => {
    if (node.isBlock && node.type.name !== "footnotes" && node.type.name !== "footnote") blocks.push({ pos, node });
    return node.type.name !== "footnotes";
  });
  const top: { pos: number; node: PMNode }[] = [];
  doc.forEach((node, pos) => {
    if (node.type.name !== "footnotes") top.push({ pos, node });
  });
  const references: number[] = [];
  doc.descendants((node, pos) => {
    if (node.type.name === "footnoteReference") references.push(pos);
  });
  const textblocks = blocks.filter(({ node }) => node.isTextblock && node.type.name !== "codeBlock");

  const target = pick(blocks), first = pick(top), second = pick(top), block = pick(textblocks);
  const extra = random() < 0.2 ? randomTable() : pick(newBlocks);
  const indent = Math.floor(random() * 10), addReference = random() < 0.5, referenceId = pick(["f1", "f2", "fz"]);
  const offset = Math.floor(random() * (block.node.content.size + 1));
  const typed = pick(["a", " ", "x y ", "https://example.org ", "mail@example.org "]);
  const remote = random() < 0.3;
  const reference = references.length ? pick(references) : -1;
  const fromOthers = (tr: Transaction) => remote && tr.setMeta("y-sync$", { isChangeOrigin: true });
  const at = `${target.node.type.name}@${target.pos}`;

  const cells = blocks.filter(({ node }) => node.type.name === "tableCell" || node.type.name === "tableHeader");
  const spanTarget = cells.length ? pick(cells) : null, spans = { colspan: 1 + Math.floor(random() * 6), rowspan: 1 + Math.floor(random() * 3) };
  const tabsFound = blocks.filter(({ node }) => node.type.name === "tab");
  const tabTarget = tabsFound.length ? pick(tabsFound) : null, newTabId = pick(["", "ta", "tb", "zz"]);

  switch (pick(["same", "edited", "insert", "delete", "move", "attributes", "everything", "split", "twoSteps", "type", "erase", "reference", "unreference", "tabId", "spans"])) {
    // Each side copies its own node: their random tab ids differ.
    case "same":
      return [`replace ${at} with itself`, (tr, schema) => tr.replaceWith(target.pos, target.pos + target.node.nodeSize, PMNode.fromJSON(schema, tr.doc.nodeAt(target.pos)!.toJSON()))];
    case "edited":
      return [`replace ${at} edited`, (tr, schema) => {
        const json = tr.doc.nodeAt(target.pos)!.toJSON();
        const edited = { ...json, attrs: { ...json.attrs, ...(target.node.type.name === "paragraph" ? { indent } : {}) } };
        if (target.node.isTextblock) edited.content = [...(json.content ?? []), t(" more"), ...(addReference ? [ref(referenceId)] : [])];
        tr.replaceWith(target.pos, target.pos + target.node.nodeSize, PMNode.fromJSON(schema, edited));
      }];
    case "insert":
      return [`insert ${extra.type} after ${first.node.type.name}@${first.pos}${remote ? " (remote)" : ""}`, (tr, schema) => {
        tr.insert(first.pos + first.node.nodeSize, PMNode.fromJSON(schema, extra));
        fromOthers(tr);
      }];
    case "delete":
      return [`delete ${at}`, (tr) => tr.delete(target.pos, target.pos + target.node.nodeSize)];
    case "move":
      return [`move ${first.node.type.name}@${first.pos} after ${second.node.type.name}@${second.pos}`, (tr) => {
        if (first.pos === second.pos) return;
        const node = tr.doc.nodeAt(first.pos)!;
        tr.delete(first.pos, first.pos + node.nodeSize);
        tr.insert(tr.mapping.map(second.pos + second.node.nodeSize, 1), node);
      }];
    case "attributes":
      return [`set attributes of ${at}`, (tr) => tr.setNodeMarkup(target.pos, undefined, {
        ...target.node.attrs,
        ...("indent" in target.node.attrs ? { indent } : {}),
        ...("textAlign" in target.node.attrs ? { textAlign: "center" } : {}),
      })];
    case "everything":
      return ["whole document from another user", (tr, schema) => {
        tr.replaceWith(0, tr.doc.content.size, Fragment.fromJSON(schema, tr.doc.toJSON().content));
        tr.setMeta("y-sync$", { isChangeOrigin: true });
      }];
    case "split":
      return [`split after ${at}`, (tr) => tr.split(target.pos + target.node.nodeSize)];
    case "type":
      return [`type ${JSON.stringify(typed)} in ${block.node.type.name}@${block.pos}+${offset}${remote ? " (remote)" : ""}`, (tr) => {
        if (tr.doc.resolve(block.pos + 1 + offset).parent.type.name === "footnoteReference") return;
        tr.insertText(typed, block.pos + 1 + offset);
        fromOthers(tr);
      }];
    case "erase":
      return [`erase in ${block.node.type.name}@${block.pos}+${offset}${remote ? " (remote)" : ""}`, (tr) => {
        if (offset === 0) return;
        tr.delete(block.pos + 1 + Math.max(0, offset - 2), block.pos + 1 + offset);
        fromOthers(tr);
      }];
    case "reference":
      return [`reference in ${block.node.type.name}@${block.pos}+${offset}${remote ? " (remote)" : ""}`, (tr, schema) => {
        tr.insert(block.pos + 1 + offset, PMNode.fromJSON(schema, ref(referenceId)));
        fromOthers(tr);
      }];
    case "spans":
      return [`spans ${spans.colspan}×${spans.rowspan} for the cell@${spanTarget?.pos}${remote ? " (remote)" : ""}`, (tr) => {
        if (!spanTarget) return;
        tr.setNodeMarkup(spanTarget.pos, undefined, { ...spanTarget.node.attrs, ...spans });
        fromOthers(tr);
      }];
    case "tabId":
      return [`tab id ${JSON.stringify(newTabId)} at tab@${tabTarget?.pos}${remote ? " (remote)" : ""}`, (tr) => {
        if (!tabTarget) return;
        tr.setNodeAttribute(tabTarget.pos, "id", newTabId);
        fromOthers(tr);
      }];
    default:
      return [`remove reference@${reference}${remote ? " (remote)" : ""}`, (tr) => {
        if (reference < 0) return;
        tr.delete(reference, reference + tr.doc.nodeAt(reference)!.nodeSize);
        fromOthers(tr);
      }];
  }
}

/**
 * Tab ids that neither side had at the start of the round are random on each side: they become "new1", "new2", … in
 * document order, so the two sides compare by where new ids went.
 */
function withNamedTabIds(json: any, known: Set<unknown>): any {
  if (typeof json !== "object" || json === null) return json;
  const names = new Map<unknown, string>();
  const rename = (node: any): any => {
    if (Array.isArray(node)) return node.map(rename);
    if (typeof node !== "object" || node === null) return node;
    const copy = { ...node };
    if (copy.type === "tab" && typeof copy.attrs?.id === "string" && copy.attrs.id !== "" && !known.has(copy.attrs.id)) {
      if (!names.has(copy.attrs.id)) names.set(copy.attrs.id, `new${names.size + 1}`);
      copy.attrs = { ...copy.attrs, id: names.get(copy.attrs.id) };
    }
    if (copy.content) copy.content = rename(copy.content);
    return copy;
  };
  return rename(json);
}

/** The ids of the tabs in a document's JSON. */
function tabIdsIn(json: any, found = new Set<unknown>()): Set<unknown> {
  if (Array.isArray(json)) json.forEach((item) => tabIdsIn(item, found));
  else if (typeof json === "object" && json !== null) {
    if (json.type === "tab") found.add(json.attrs?.id);
    if (json.content) tabIdsIn(json.content, found);
  }
  return found;
}

/** Where two JSON values first differ. */
function firstDifference(a: any, b: any, path = ""): string {
  if (JSON.stringify(a) === JSON.stringify(b)) return "";
  if (typeof a !== "object" || typeof b !== "object" || a === null || b === null) return `${path}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`;
  for (const key of new Set([...Object.keys(a), ...Object.keys(b)])) {
    const found = firstDifference(a[key], b[key], `${path}/${key}`);
    if (found) return found;
  }
  return `${path}: order of keys`;
}

let transactions = 0, differences = 0;
for (let round = 0; round < rounds; round++) {
  const start = pick(documents);
  let states = sides.map(({ editor }) => EditorState.create({
    schema: editor.schema,
    doc: PMNode.fromJSON(editor.schema, start),
    plugins: editor.extensionManager.plugins,
  }));
  const log: string[] = [];
  for (let step = 0; step < 4; step++) {
    const [label, apply] = randomChange(states[0].doc);
    log.push(label);
    const results = states.map((state, side) => {
      sides[side].counter.next = 1000 * step;
      try {
        const tr = state.tr;
        apply(tr, state.schema);
        const { state: next, transactions: applied } = state.applyTransaction(tr);
        return { next, json: applied.length ? next.doc.toJSON() : "refused" };
      } catch {
        return { next: state, json: "error" };
      }
    });
    transactions++;
    const known = tabIdsIn(start);
    const difference = firstDifference(withNamedTabIds(results[0].json, known), withNamedTabIds(results[1].json, known));
    if (difference) {
      differences++;
      console.log(`✗ round ${round}: ${log.join(" → ")}\n  Docmost vs engine at ${difference}`);
      break;
    }
    states = results.map((result) => result.next);
  }
}
console.log(`${transactions} transactions, ${differences} with a different document (SEED=${process.env.SEED ?? 1})`);
process.exitCode = differences ? 1 : 0;
