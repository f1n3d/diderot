// Checks the guards that keep a page's content intact (src/guards.ts): blocks from the app that the schema can't hold
// and attribute values it doesn't set are refused, and pages that binding an editor would change are found, on a copy of
// their content. Pages with the column widths older web editors store open in the engine's editor and stay editable.
// Exits with 1 on any difference.
import { Editor, getSchema, type JSONContent } from "@tiptap/core";
import { Collaboration } from "@tiptap/extension-collaboration";
import { Node as PMNode } from "@tiptap/pm/model";
import { EditorState } from "@tiptap/pm/state";
import { initProseMirrorDoc, prosemirrorJSONToYDoc, updateYFragment } from "@tiptap/y-tiptap";
import * as Y from "yjs";
import { bindingChanges, checkAttributes, checkBlocks, unchanged } from "../src/guards";
import { holdsChildOrder, installChildOrder } from "../src/order";
import { ListJoiner } from "../src/extensions";
import { editorOptions, pageExtensions, schemaExtensions } from "../src/schema";
import { runTableCommand, type TableCommand } from "../src/tables";
import { Headless } from "./headless";

const schema = getSchema(schemaExtensions);
let differences = 0;

function expect(name: string, want: unknown, have: unknown) {
  if (JSON.stringify(want) === JSON.stringify(have)) return;
  differences++;
  console.log(`✗ ${name}\n  want: ${JSON.stringify(want)}\n  have: ${JSON.stringify(have)}`);
}

// MARK: Blocks from the app

const text = (value: string, marks?: JSONContent["marks"]): JSONContent => ({ type: "text", text: value, ...(marks ? { marks } : {}) });
const paragraph = (...content: JSONContent[]): JSONContent => ({ type: "paragraph", content });

/** "accepted", or the error the engine logs. */
function verdict(json: JSONContent): string {
  try {
    checkBlocks([PMNode.fromJSON(schema, json)]);
    return "accepted";
  } catch (error) {
    return String((error as Error).message);
  }
}

expect("paragraph", "accepted", verdict(paragraph(text("Hello "), text("bold", [{ type: "bold" }]))));
expect("callout", "accepted", verdict({ type: "callout", content: [paragraph(text("Note"))] }));
expect("toggle", "accepted", verdict({ type: "details", content: [{ type: "detailsSummary", content: [text("Title")] },
  { type: "detailsContent", content: [paragraph(text("Inside"))] }] }));
expect("table", "accepted", verdict({ type: "table", content: [{ type: "tableRow", content: [{ type: "tableCell", content: [paragraph()] }] }] }));
expect("paragraph in a paragraph", "invalid paragraph", verdict({ type: "paragraph", content: [paragraph(text("Hello"))] }));
expect("paragraph in a table", "invalid table", verdict({ type: "table", content: [paragraph(text("Hello"))] }));
expect("empty callout", "invalid callout", verdict({ type: "callout" }));
expect("toggle without its title", "invalid details", verdict({ type: "details", content: [paragraph(text("Hello"))] }));
expect("paragraph in a list", "invalid bulletList", verdict({ type: "bulletList", content: [paragraph(text("Hello"))] }));
expect("empty callout in a list", "invalid bulletList (callout)",
  verdict({ type: "bulletList", content: [{ type: "listItem", content: [paragraph(), { type: "callout" }] }] }));
expect("bold in a code block", "invalid codeBlock", verdict({ type: "codeBlock", content: [text("let a", [{ type: "bold" }])] }));
expect("the same mark twice", "invalid paragraph (text)", verdict(paragraph(text("Hello", [{ type: "bold" }, { type: "bold" }]))));

// MARK: Attributes from the app

/** "accepted", or the error the engine logs, for `setAttributes` on the block. */
function attributes(json: JSONContent, attrs: Record<string, unknown>): string {
  try {
    checkAttributes(PMNode.fromJSON(schema, json), attrs);
    return "accepted";
  } catch (error) {
    return String((error as Error).message);
  }
}

const callout: JSONContent = { type: "callout", content: [paragraph(text("Note"))] };
const columns = (count: number): JSONContent => ({ type: "columns", content: Array.from({ length: count }, () => ({ type: "column", content: [paragraph()] })) });
const code: JSONContent = { type: "codeBlock", content: [text("let a = 1")] };
const task: JSONContent = { type: "taskItem", content: [paragraph(text("Task"))] };
// Every value the app sets (BlockBars, AdvancedBlocks, the editor sheets, a task's box, a toggle's arrow).
for (const type of ["default", "info", "note", "success", "warning", "danger"]) expect(`callout ${type}`, "accepted", attributes(callout, { type }));
const layouts: [number, string[]][] = [[2, ["two_equal", "two_left_sidebar", "two_right_sidebar"]],
  [3, ["three_equal", "three_with_sidebars", "three_left_wide", "three_right_wide"]], [4, ["four_equal"]], [5, ["five_equal"]]];
for (const [count, names] of layouts) for (const layout of names) expect(`${layout} on ${count} columns`, "accepted", attributes(columns(count), { layout }));
expect("code language", "accepted", attributes(code, { language: "swift" }));
expect("plain code", "accepted", attributes(code, { language: null }));
expect("toggle opened", "accepted", attributes({ type: "details", content: [{ type: "detailsSummary" }, { type: "detailsContent", content: [paragraph()] }] }, { open: true }));
expect("embed link", "accepted", attributes({ type: "embed" }, { src: "https://www.youtube.com/watch?v=dQw4w9WgXcQ" }));
expect("formula", "accepted", attributes({ type: "mathBlock" }, { text: "a^2+b^2=c^2" }));
for (const sortBy of ["default", "title-asc", "recent"]) expect(`sub-pages ${sortBy}`, "accepted", attributes({ type: "subpages" }, { sortBy }));
expect("task checked", "accepted", attributes(task, { checked: true }));
// The image menu's alignment, alt text and "Replace" (BlockBars, `DocumentModel.replaceImage`).
const image: JSONContent = { type: "image", attrs: { src: "/api/files/a/alt.png", align: "center" } };
for (const align of ["left", "center", "right"]) expect(`image aligned ${align}`, "accepted", attributes(image, { align }));
expect("image alt text", "accepted", attributes(image, { alt: "A gradient" }));
expect("image alt text removed", "accepted", attributes(image, { alt: null }));
expect("image replaced", "accepted", attributes(image, { src: "/api/files/b/neu.png", attachmentId: "b", size: 2048, alt: null, height: null, aspectRatio: null }));
// The video's and the diagrams' menus align them and set their alt text, as the image's; their file stays.
for (const type of ["video", "drawio", "excalidraw"]) {
  const media: JSONContent = { type, attrs: { src: "/api/files/a/media", align: "center" } };
  for (const align of ["left", "center", "right"]) expect(`${type} aligned ${align}`, "accepted", attributes(media, { align }));
  expect(`${type} alt text`, "accepted", attributes(media, { alt: "A description" }));
  expect(`${type} alt text removed`, "accepted", attributes(media, { alt: null }));
  expect(`${type} justified`, `invalid ${type}.align`, attributes(media, { align: "justify" }));
  expect(`empty ${type} alt text`, `invalid ${type}.alt`, attributes(media, { alt: "" }));
  expect(`another ${type} file`, `invalid ${type}.src`, attributes(media, { src: "/api/files/b/other" }));
}
// The toolbar's alignment and indentation of paragraphs and headings (Docmost's TextAlign and Indent).
const heading: JSONContent = { type: "heading", attrs: { level: 2 }, content: [text("Title")] };
for (const textAlign of ["left", "center", "right", "justify", null]) {
  expect(`paragraph aligned ${textAlign}`, "accepted", attributes(paragraph(text("Hello")), { textAlign }));
  expect(`heading aligned ${textAlign}`, "accepted", attributes(heading, { textAlign }));
}
for (const indent of [0, 1, 8]) {
  expect(`paragraph indented ${indent}`, "accepted", attributes(paragraph(text("Hello")), { indent }));
  expect(`heading indented ${indent}`, "accepted", attributes(heading, { indent }));
}
// What the app never sends: a wrong type, a value the web doesn't know, an attribute it doesn't set this way.
expect("indent as text", "invalid paragraph.indent", attributes(paragraph(text("Hello")), { indent: "x" }));
expect("indent beyond the web's 8", "invalid paragraph.indent", attributes(paragraph(text("Hello")), { indent: 9 }));
expect("negative indent", "invalid heading.indent", attributes(heading, { indent: -1 }));
expect("half an indent step", "invalid paragraph.indent", attributes(paragraph(text("Hello")), { indent: 1.5 }));
expect("an unknown alignment", "invalid paragraph.textAlign", attributes(paragraph(text("Hello")), { textAlign: "middle" }));
expect("alignment of a code block", "invalid codeBlock.textAlign", attributes(code, { textAlign: "center" }));
expect("unknown callout type", "invalid callout.type", attributes(callout, { type: "error" }));
expect("three columns' layout on two", "invalid columns.layout", attributes(columns(2), { layout: "three_equal" }));
expect("an unknown layout", "invalid columns.layout", attributes(columns(2), { layout: "constructor" }));
expect("empty code language", "invalid codeBlock.language", attributes(code, { language: "" }));
expect("toggle opened as text", "invalid details.open", attributes({ type: "details", content: [{ type: "detailsSummary" }, { type: "detailsContent", content: [paragraph()] }] }, { open: "true" }));
expect("a script as embed link", "invalid embed.src", attributes({ type: "embed" }, { src: "javascript:alert(1)" }));
expect("formula as a number", "invalid mathBlock.text", attributes({ type: "mathBlock" }, { text: 2 }));
expect("unknown sub-page order", "invalid subpages.sortBy", attributes({ type: "subpages" }, { sortBy: "title-desc" }));
expect("task checked as a number", "invalid taskItem.checked", attributes(task, { checked: 1 }));
expect("image justified", "invalid image.align", attributes(image, { align: "justify" }));
expect("empty image alt text", "invalid image.alt", attributes(image, { alt: "" }));
expect("a script as image file", "invalid image.src", attributes(image, { src: "javascript:alert(1)" }));
expect("another server's image file", "invalid image.src", attributes(image, { src: "https://example.com/a.png" }));
expect("negative image size", "invalid image.size", attributes(image, { size: -1 }));
expect("an image's height", "invalid image.height", attributes(image, { height: 300 }));
expect("an image's link", "invalid image.href", attributes(image, { href: "https://example.com" }));
for (const icon of ["🔥", "👍🏽", "👨‍👩‍👧‍👦", "❤️", "🇩🇪", "1️⃣", null]) expect(`callout icon ${icon}`, "accepted", attributes(callout, { icon }));
expect("a letter as a callout icon", "invalid callout.icon", attributes(callout, { icon: "A" }));
expect("a digit as a callout icon", "invalid callout.icon", attributes(callout, { icon: "1" }));
expect("two emoji as a callout icon", "invalid callout.icon", attributes(callout, { icon: "🔥🔥" }));
expect("a word as a callout icon", "invalid callout.icon", attributes(callout, { icon: "Hinweis" }));
expect("an empty callout icon", "invalid callout.icon", attributes(callout, { icon: "" }));
expect("a callout icon as a number", "invalid callout.icon", attributes(callout, { icon: 1 }));
expect("an attribute the app doesn't set", "invalid callout.title", attributes(callout, { title: "x" }));
expect("a name from Object's prototype", "invalid callout.constructor", attributes(callout, { constructor: "x" }));

// MARK: Structural edits

/** The block as the app sends it back as `expected`: read from the engine's JSON, decoded and encoded again. */
const readBack = (node: PMNode): JSONContent => JSON.parse(JSON.stringify(node.toJSON()));
const list = (checked: boolean, ...items: string[]) => PMNode.fromJSON(schema, { type: "taskList", content: items.map((item) => (
  { type: "taskItem", attrs: { checked }, content: [{ type: "paragraph", attrs: { id: item, textAlign: null }, content: [
    text(item, [{ type: "link", attrs: { href: "https://example.com", target: "_blank", rel: null, class: null } }]),
  ] }] })) });

expect("a block nobody touched", true, unchanged(list(false, "one", "two"), readBack(list(false, "one", "two"))));
expect("an item a collaborator typed in", false, unchanged(list(false, "one", "two!"), readBack(list(false, "one", "two"))));
expect("an item a collaborator added", false, unchanged(list(false, "one", "two", "three"), readBack(list(false, "one", "two"))));
expect("an attribute a collaborator set", false, unchanged(list(true, "one", "two"), readBack(list(false, "one", "two"))));
expect("unreadable JSON", false, unchanged(list(false, "one"), { type: "futureBlock" }));

// MARK: Binding

function page(...blocks: (Y.XmlElement | Y.XmlText)[]): Y.Doc {
  const ydoc = new Y.Doc();
  ydoc.getXmlFragment("default").insert(0, blocks);
  return ydoc;
}
function element(name: string, children: (Y.XmlElement | Y.XmlText)[] = [], attrs: Record<string, string> = {}) {
  const node = new Y.XmlElement(name);
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
  node.insert(0, children);
  return node;
}
function yText(value: string, marks?: Record<string, object>) {
  const node = new Y.XmlText();
  node.insert(0, value, marks);
  return node;
}

/** Whether binding changes the page, and that the page itself stayed as it was; `childOrder` as on Docmost 0.98.1. */
function binding(ydoc: Y.Doc, childOrder = false) {
  const before = Y.encodeStateAsUpdate(ydoc);
  const changes = bindingChanges(ydoc, schema, childOrder);
  return { changes, untouched: Buffer.from(Y.encodeStateAsUpdate(ydoc)).equals(Buffer.from(before)) };
}
const keeps = { changes: false, untouched: true };
const changes = { changes: true, untouched: true };

expect("a page the schema holds", keeps, binding(prosemirrorJSONToYDoc(schema, { type: "doc", content: [
  { type: "heading", attrs: { level: 1 }, content: [text("Title")] },
  paragraph(text("Hello "), text("link", [{ type: "link", attrs: { href: "https://example.com" } }])),
  { type: "callout", content: [{ type: "bulletList", content: [{ type: "listItem", content: [paragraph(text("Item"))] }] }] },
] }, "default")));
expect("an empty page", keeps, binding(page()));
expect("an unknown block", changes, binding(page(element("paragraph", [yText("Hello")]), element("futureBlock", [element("paragraph")]))));
expect("an unknown block in a callout", changes, binding(page(element("callout", [element("futureBlock")]))));
expect("an unknown mark", changes, binding(page(element("paragraph", [yText("Hello", { futureMark: {} })]))));
expect("a paragraph in a paragraph", changes, binding(page(element("paragraph", [element("paragraph", [yText("Hello")])]))));
expect("footnotes before a block", changes, binding(page(element("footnotes"), element("paragraph", [yText("Hello")]))));
expect("text outside a block", changes, binding(page(yText("Hello"))));
// Not found: an unknown attribute of a known block goes when the block changes (BACKLOG.md, "Docmost names its version").
expect("an unknown attribute", keeps, binding(page(element("paragraph", [yText("Hello")], { futureAttribute: "x" }))));
// The binding joins neighboring texts only when its own client wrote them, which content from the server never is: Yjs
// gives a client a new id when content from elsewhere carries its own.
expect("neighboring texts", keeps, binding(page(element("paragraph", [yText("Hel"), yText("lo")]))));
// y-tiptap writes no hooks. Binding throws on one at the top level; inside a block y-tiptap 3.3 skips it and drops it
// with the block's next edit, so the guard looks for hooks itself.
expect("a hook", changes, binding(page(new Y.XmlHook("futureHook") as unknown as Y.XmlElement)));
expect("a hook in a block", changes, binding(page(element("paragraph", [new Y.XmlHook("futureHook") as unknown as Y.XmlElement]))));
// Values only other clients write: a shared type and a subdocument as attributes.
const shared = new Y.Map<string>();
shared.set("key", "value");
expect("a shared type and a subdocument as attributes", keeps, binding(page(element("paragraph", [yText("Hello")],
  { futureType: shared as unknown as string, futureDocument: new Y.Doc() as unknown as string }))));
expect("formatting and attributes of every kind", keeps, binding(prosemirrorJSONToYDoc(schema, { type: "doc", content: [
  { type: "heading", attrs: { level: 2 }, content: [text("Title", [{ type: "bold" }, { type: "italic" }])] },
  { type: "taskList", content: [{ type: "taskItem", attrs: { checked: true }, content: [paragraph(text("Done"))] }] },
  { type: "table", content: [{ type: "tableRow", content: [{ type: "tableCell", attrs: { colspan: 1, rowspan: 1, colwidth: [120] },
    content: [paragraph(text("Cell", [{ type: "link", attrs: { href: "https://example.com" } }]))] }] }] },
] }, "default")));

// Docmost 0.98.1 keeps a moved column's order and the footnotes' order in attributes of their own. The binding reads
// them on 0.98.1 (src/order.ts) and leaves them alone; on older servers, where the web client doesn't know them either,
// it reads the cells as they are. Either way binding writes nothing.
const row = (attrs?: Record<string, unknown>, cellAttrs?: Record<string, unknown>) => {
  const cell = (value: string) => element("tableCell", [element("paragraph", [yText(value)])], cellAttrs as Record<string, string>);
  return element("tableRow", [cell("A"), cell("B")], attrs as Record<string, string>);
};
const layoutPages: [string, () => Y.Doc][] = [
  ["a table with moved columns", () => page(element("table", [row()], { docmostTableColumns: [2, 1] as unknown as string }))],
  ["a row with a column order", () => page(element("table", [row({ docmostColumnBasis: { columns: [2, 1], cells: [], canonical: [] } })],
    { docmostTableColumns: [2, 1] as unknown as string }))],
  ["cells with column ids", () => page(element("table", [row(undefined, { docmostColumnId: "1:2" })]))],
  ["a table in a callout with moved columns", () => page(element("callout", [element("table", [row()], { docmostTableColumns: [2, 1] as unknown as string })]))],
  ["footnotes in their own order", () => page(element("paragraph", [yText("Hello")]),
    element("footnotes", [], { docmostFootnoteOrder: ["a", "b"] as unknown as string }))],
  ["a column order where Docmost keeps none", () => page(element("paragraph", [yText("Hello")], { docmostTableColumns: [1] as unknown as string }))],
];
expect("a table", keeps, binding(page(element("table", [row()])), true));
for (const [name, make] of layoutPages) {
  expect(name, keeps, binding(make(), true));
  expect(`${name}, before 0.98.1`, keeps, binding(make()));
}

// The order shows only through the engine's change to y-tiptap (patches/): an install that lost it passed every check.
const moved = page(element("table", [row()], { docmostTableColumns: [2, 1] as unknown as string }));
installChildOrder(moved);
expect("moved columns show in their order (else run Tools/build-engine.sh: y-tiptap lacks its patch)", "BA",
  initProseMirrorDoc(moved.getXmlFragment("default"), schema).doc.textContent);
// Spans and orders of columns that make no sense count from Docmost 0.99 only (FORMAT.md, "Child order"); the page keeps
// them. Each row of `rows` is its attributes and its cells' texts and attributes.
type Cells = [string, Record<string, unknown>?][];
const tableOf = (columns: unknown, ...rows: [Record<string, unknown>, Cells][]) => page(element("table", rows.map(([attrs, cells]) =>
  element("tableRow", cells.map(([value, cellAttrs]) => element("tableCell", [element("paragraph", [yText(value)])], cellAttrs as Record<string, string>)),
    attrs as Record<string, string>)), { docmostTableColumns: columns as string }));
const shows = (ydoc: Y.Doc, docmost099: boolean) => {
  installChildOrder(ydoc, docmost099);
  return initProseMirrorDoc(ydoc.getXmlFragment("default"), schema).doc;
};
const spans = () => page(element("table", [element("tableRow", [[5000, 65535], [0, 1.5], ["2", -1], [1000, 65534]].map(([colspan, rowspan]) =>
  element("tableCell", [element("paragraph", [yText("A")])], { colspan, rowspan } as unknown as Record<string, string>)))]));
const spansShown = (docmost099: boolean) => {
  const ydoc = spans();
  const shown: unknown[] = [];
  shows(ydoc, docmost099).descendants((node) => void (node.type.name === "tableCell" && shown.push([node.attrs.colspan, node.attrs.rowspan])));
  const stored = (ydoc.getXmlFragment("default").get(0) as Y.XmlElement).get(0) as Y.XmlElement;
  return { shown, stored: (stored.toArray() as Y.XmlElement[]).map((cell) => [cell.getAttribute("colspan"), cell.getAttribute("rowspan")]) };
};
const storedSpans = [[5000, 65535], [0, 1.5], ["2", -1], [1000, 65534]];
expect("spans that make no sense count as 1, and stay in the page", { shown: [[1, 1], [1, 1], [1, 1], [1000, 65534]], stored: storedSpans }, spansShown(true));
expect("…before 0.99 as they are", { shown: storedSpans, stored: storedSpans }, spansShown(false));
// With fewer cells than the table has columns, a row shows in its original order, which its own order tells.
const oddRow = () => tableOf([2, 1, 3], [{ docmostColumnBasis: [3, 1] }, [["A"], ["B"]]]);
expect("a row's order that skips a column is none", "AB", shows(oddRow(), true).textContent);
expect("…before 0.99 it is one", "BA", shows(oddRow(), false).textContent);
// Rows of 21 orders and a cell over columns 1 and 4, which only the last row's order keeps together.
const splitting = (n: number) => {
  const all: number[][] = [];
  const add = (order: number[], left: number[]) => {
    if (left.length) return left.forEach((column) => add([...order, column], left.filter((other) => other !== column)));
    if (Math.abs(order.indexOf(1) - order.indexOf(4)) > 1 && order.join() !== "1,2,3,4,5") all.push(order);
  };
  add([], [1, 2, 3, 4, 5]);
  return all.slice(0, n);
};
const manyOrders = (n: number) => {
  const [shown, ...written] = splitting(n - 1);
  return tableOf(shown, ...written.map((order): [Record<string, unknown>, Cells] => [{ docmostColumnBasis: order }, order.map((column) => [String(column)])]),
    [{ docmostColumnBasis: [1, 4, 2, 3, 5] }, [["14", { colspan: 2 }], ["2"], ["3"], ["5"]]]);
};
const lastRow = (ydoc: Y.Doc, docmost099: boolean) => shows(ydoc, docmost099).firstChild!.firstChild!.textContent;
expect("the 20th order is tried", "14235", lastRow(manyOrders(19), true));
expect("the 21st isn't: the original order", "12345", lastRow(manyOrders(20), true));
expect("…before 0.99 it is", "14235", lastRow(manyOrders(20), false));

// MARK: Widths older web editors store

/** The page's editor, bound as the engine binds it (`attachEditor`), on a server of each version. */
function open(ydoc: Y.Doc, [docmost0981, docmost099]: [boolean, boolean]) {
  if (bindingChanges(ydoc, schema, docmost0981)) throw new Error("unsupported content");
  if (docmost0981) installChildOrder(ydoc, docmost099);
  const onInvalidContent = (error: Error) => {
    throw error;
  };
  const editor = new Editor({ ...editorOptions, content: { type: "doc", content: [{ type: "paragraph" }] },
    extensions: [...pageExtensions(docmost0981, docmost099), ListJoiner, Collaboration.configure({ document: ydoc, ySyncOptions: { onInvalidContent } })] });
  return new Headless(EditorState.create({ schema: editor.schema, plugins: editor.extensionManager.plugins }));
}
type Widths = unknown[] | null;
/** A page with a table after a line: for each cell its text, its width list and its colspan (the list's length where left out). */
const widthPage = (...rows: [string, Widths, number?][][]) => page(element("paragraph", [yText("x")]), element("table", rows.map((cells) => element("tableRow", cells.map(([value, colwidth, colspan = colwidth?.length ?? 1]) =>
  element("tableCell", [element("paragraph", [yText(value)])], { colspan, rowspan: 1, ...(colwidth ? { colwidth } : {}) } as unknown as Record<string, string>))))));
/** Each cell's text and widths in the page's document; anything but a finite number by its name. */
const storedWidths = (ydoc: Y.Doc) => ((ydoc.getXmlFragment("default").get(1) as Y.XmlElement).toArray() as Y.XmlElement[]).map((row) =>
  (row.toArray() as Y.XmlElement[]).map((cell) => {
    const widths = cell.getAttribute("colwidth") as Widths | undefined;
    const text = cell.toArray().map((block) => (block as Y.XmlElement).toArray().join("")).join("/");
    return `${text} ${widths ? Array.from(widths, (width) => (Number.isFinite(width) ? width : String(width))).join(",") : "-"}`;
  }));
/** What `run` leaves of the widths, or the error that kept the page from opening or stopped the engine. */
function widths(ydoc: Y.Doc, version: [boolean, boolean], run: (view: Headless) => void) {
  try {
    run(open(ydoc, version));
    return storedWidths(ydoc);
  } catch (error) {
    return String(error);
  }
}
const typeInFirstCell = (view: Headless) => view.dispatch(view.state.tr.insertText("x", 7));
const command = (cell: [number, number], command: TableCommand) => (view: Headless) =>
  view.dispatch(runTableCommand(view.state, 3, cell, command)!.tr!);
for (const version of [[false, false], [true, false], [true, true]] as [boolean, boolean][]) {
  const on = `(0.98.1: ${version[0]}, 0.99: ${version[1]})`;
  for (const [stored, shown] of [[[64, undefined, 90], "64,undefined,90"], [[NaN], "NaN"], [[null], "null"]] as [unknown[], string][]) {
    expect(`a page with the widths ${shown} opens and takes typing, its widths left alone ${on}`, [[`xA ${shown}`]], widths(widthPage([["A", stored]]), version, typeInFirstCell));
    const live = widthPage([["A", stored.map(() => 70)]]);
    expect(`…and goes on when they arrive ${on}`, [[`xA ${shown}`]], widths(live, version, (view) => {
      const colleague = new Y.Doc();
      Y.applyUpdate(colleague, Y.encodeStateAsUpdate(live));
      (((colleague.getXmlFragment("default").get(1) as Y.XmlElement).get(0) as Y.XmlElement).get(0) as Y.XmlElement).setAttribute("colwidth", stored as unknown as string);
      Y.applyUpdate(live, Y.encodeStateAsUpdate(colleague));
      typeInFirstCell(view);
    }));
  }
  // prosemirror-tables' repair gives each cell the widths other cells have in its columns, here 155, none, 120.
  expect(`a merged cell with fewer widths than columns ${on}`, [["xA 155,0,120"], ["B 155", "C -", "D 120"]],
    widths(widthPage([["A", [155], 3]], [["B", [155]], ["C", null], ["D", [120]]]), version, typeInFirstCell));
  expect(`cells with and without a width merge ${on}`, [["A/B 0,0", "C 50"]], widths(widthPage([["A", [NaN]], ["B", null], ["C", [50]]]), version, command([0, 0], { name: "mergeRight" })));
  expect(`…with columns below ${on}`, [["A/B 155,0,0,130"], ["C 155", "D -", "E -", "F 130"]],
    widths(widthPage([["A", [155], 3], ["B", null]], [["C", [155]], ["D", null], ["E", null], ["F", [130]]]), version, command([0, 0], { name: "mergeRight" })));
  expect(`a column goes into a merged cell ${on}`, [["A 0,0,90"], ["B -", " -", "C 90"]],
    widths(widthPage([["A", [undefined, 90]]], [["B", null], ["C", null]]), version, command([1, 0], { name: "addColumnAfter" })));
  expect(`a column goes out of a merged cell ${on}`, [["A 0,90"], ["C -", "D 90"]],
    widths(widthPage([["A", [50, null, 90]]], [["B", null], ["C", null], ["D", null]]), version, command([1, 0], { name: "deleteColumn" })));
}
expect("a cell wider than its table is cut back to widths", [["xA 125,25"], ["B 125", "C 25"]],
  widths(widthPage([["A", [100, undefined, 50, NaN]]], [["B", null], ["C", null]]), [true, true], typeInFirstCell));

// References a, b and d deleted at once: the binding makes note a into c in place, so for a moment two notes are c. The
// page kept note b, without a reference, and lost note c.
const notes = (...ids: string[]) => schema.nodeFromJSON({ type: "doc", content: [
  { type: "paragraph", content: ids.map((id, index) => ({ type: "footnoteReference", attrs: { "data-id": id, referenceNumber: String(index + 1) } })) },
  { type: "footnotes", content: ids.map((id, index) => ({ type: "footnote", attrs: { id: `fn:${index + 1}`, "data-id": id }, content: [{ type: "paragraph", content: [{ type: "text", text: `note ${id}` }] }] })) },
] });
const noted = prosemirrorJSONToYDoc(schema, notes("a", "b", "c", "d").toJSON(), "default");
const notedPage = noted.getXmlFragment("default");
(notedPage.get(1) as Y.XmlElement).setAttribute("docmostFootnoteOrder", ["a", "b", "c", "d"] as unknown as string);
installChildOrder(noted);
updateYFragment(noted, notedPage, notes("c"), initProseMirrorDoc(notedPage, schema).meta);
expect("deleting several references keeps the note of the one that stays", notes("c").toJSON(), initProseMirrorDoc(notedPage, schema).doc.toJSON());
// Yjs before 13.6.31 lost a block's attributes on the server when one undo took back their change and the block's deletion
// (within half a second, one step): the app showed the callout's color, everyone else none.
const colored = page(element("callout", [element("paragraph", [yText("Hello")])], { type: "danger" }));
const server = new Y.Doc();
Y.applyUpdate(server, Y.encodeStateAsUpdate(colored));
colored.on("update", (update: Uint8Array) => Y.applyUpdate(server, update));
const undoing = new Y.UndoManager(colored.getXmlFragment("default"));
(colored.getXmlFragment("default").get(0) as Y.XmlElement).setAttribute("type", "success");
colored.getXmlFragment("default").delete(0, 1);
undoing.undo();
expect("an undone deletion reaches the server with the block's attributes", "danger",
  (server.getXmlFragment("default").get(0) as Y.XmlElement).getAttribute("type"));

// Only a server from 0.98.1 writes an order, so a page that holds one is read by it where the app doesn't know the version.
const held = (make: () => Y.Doc) => holdsChildOrder(make().getXmlFragment("default"));
expect("a page with moved columns holds an order", true, held(layoutPages[0][1]));
expect("…in a callout too", true, held(layoutPages[3][1]));
expect("footnotes in their own order hold one", true, held(layoutPages[4][1]));
expect("a plain table holds none", false, held(() => page(element("table", [row()]))));

/**
 * A page edited for long: its content `rounds` times replaced, each time by another client, as the UI tests' page is
 * by every run. Its state holds every round; its content only the last.
 */
function edited(rounds: number) {
  const blocks = () => Array.from({ length: 40 }, (_, index) => element("paragraph", [yText(`Paragraph ${index}`, index % 3 ? undefined : { bold: {} })]));
  const ydoc = page(...blocks());
  const fragment = ydoc.getXmlFragment("default");
  for (let round = 1; round <= rounds; round++) {
    ydoc.clientID = round;
    ydoc.transact(() => {
      fragment.delete(0, fragment.length);
      fragment.insert(0, blocks());
    });
  }
  return ydoc;
}
/** The fastest of seven runs after a first one, in ms: a run a pause or the compiler slowed down doesn't count. */
function fastest(run: () => void) {
  run();
  let best = Infinity;
  for (let attempt = 0; attempt < 7; attempt++) {
    const start = performance.now();
    run();
    best = Math.min(best, performance.now() - start);
  }
  return best;
}
const history = edited(1000);
expect("a page with a long history", keeps, binding(history));
// The check reads the content, not the history: it took as long as copying the whole state, every time a page opened.
// Measured against that copy on the same machine, so a slower one slows both.
const guard = fastest(() => bindingChanges(history, schema));
const wholeState = fastest(() => Y.applyUpdate(new Y.Doc(), Y.encodeStateAsUpdate(history)));
expect(`a long history costs the check little (${guard.toFixed(1)} ms, the whole state ${wholeState.toFixed(1)} ms)`, true, guard < wholeState / 4);

console.log(differences ? `${differences} guard difference(s)` : "The guards keep content intact.");
process.exitCode = differences ? 1 : 0;
