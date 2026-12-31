// Runs Docmost's order of table columns and footnotes (FORMAT.md, "Child order") as its web client does and as
// the engine does, side by side (`pnpm run compare-order`, needs a Docmost checkout like compare). Docmost's side is its
// change to y-tiptap and its own reading of the layout attributes, from the checkout; the engine's is src/order.ts and
// patches/@tiptap__y-tiptap@3.3.3.patch. Both bind an editor of the same schema and plugins to a copy of one page, with
// the same Yjs client, and make the same random edits to tables and footnotes, while a server moves columns and
// reorders footnotes as Docmost's block edits do (its own functions) and another web client edits too, at times while
// out of touch. Some pages hold what makes no sense (spans, orders of columns) or rows of many orders, which 0.99 reads
// with care. After every step, the engine's editor must show what Docmost's shows, Docmost must read the engine's
// document as its own, and the two documents must be the same. With an order of footnotes stored, Docmost
// deletes a footnote by its place in Yjs order: another one goes, and its document says other than its editor, or it
// writes the right one anew. The engine's document must then say what the editors show, and the page ends there. SEED
// and ROUNDS vary the run.
import { Editor, getSchema, type JSONContent } from "@tiptap/core";
import { Fragment, Node as PMNode, Slice } from "@tiptap/pm/model";
import { EditorState, type Plugin, type Transaction } from "@tiptap/pm/state";
import { CellSelection, TableMap } from "@tiptap/pm/tables";
import * as ours from "@tiptap/y-tiptap";
// @ts-expect-error: y-tiptap with Docmost's patch, a copy run.mjs makes.
import * as theirs from "docmost-y-tiptap";
import * as Y from "yjs";
import { getPageChildOrder, installPageChildOrder, setTableColumnOrder } from "editor-ext/lib/table/yjs-column-order";
import { setFootnoteOrder } from "editor-ext/lib/footnotes/yjs-footnote-order";
import { cellKey, installChildOrder } from "../src/order";
import { editorOptions, pageExtensions } from "../src/schema";
import { runTableCommand, type TableCommand } from "../src/tables";

let seed = Number(process.env.SEED ?? 1);
const rounds = Number(process.env.ROUNDS ?? 60);
const random = () => {
  // Factors small enough to stay exact: past 2^53 the generator lost bits and soon went in circles.
  seed = (seed * 48271) % 2147483647;
  return seed / 2147483647;
};
const chance = (p: number) => random() < p;
const below = (n: number) => Math.floor(random() * n);
const pick = <T>(list: readonly T[]): T => list[below(list.length)];
const shuffled = <T>(list: readonly T[]) => {
  const copy = [...list];
  for (let i = copy.length - 1; i > 0; i--) {
    const j = below(i + 1);
    [copy[i], copy[j]] = [copy[j], copy[i]];
  }
  return copy;
};

// Without block ids: UniqueID leaves changes from other users alone by the engine's y-tiptap's plugin key, which
// Docmost's copy doesn't carry, so the two sides would differ by the ids alone. Without the trailing paragraph, as the
// engine and Docmost's client have it on 0.98.1.
const extensions = pageExtensions(true, true).filter((extension) => extension.name !== "uniqueID");
const schema = getSchema(extensions);
// From the extension manager: an editor that isn't mounted has none in its state, and the footnotes stayed unnumbered.
const plugins = () => new Editor({ ...editorOptions, extensions, content: { type: "doc", content: [{ type: "paragraph" }] } }).extensionManager.plugins;

// MARK: Editors without a view

type Binding = typeof ours;
const docmost = theirs as Binding;

/**
 * Stands in for ProseMirror's view, which needs a DOM: it applies transactions and runs the views of the sync and undo
 * plugins, which is all the binding asks of a view.
 */
class Headless {
  state: EditorState;
  private readonly views: { update?: (view: never, previous: EditorState) => void }[] = [];

  constructor(state: EditorState) {
    this.state = state;
    for (const plugin of state.plugins as Plugin[]) {
      const key = (plugin as unknown as { key: string }).key;
      if (plugin.spec.view && /^y-(sync|undo)\$/.test(key)) this.views.push(plugin.spec.view(this as never));
    }
  }

  dispatch(tr: Transaction) {
    const previous = this.state;
    this.state = this.state.apply(tr);
    for (const view of this.views) view.update?.(this as never, previous);
  }

  hasFocus() {
    return false;
  }
}

/** A client: a Yjs document with a client id of its own (or shared, for the two compared sides) and an editor bound to it. */
class Client {
  readonly doc = new Y.Doc();
  readonly view: Headless;

  constructor(readonly binding: Binding, clientID: number, state: Uint8Array, install: (doc: Y.Doc) => void) {
    this.doc.clientID = clientID;
    Y.applyUpdate(this.doc, state);
    install(this.doc);
    const fragment = this.doc.getXmlFragment("default");
    this.view = new Headless(EditorState.create({ schema, plugins: [binding.ySyncPlugin(fragment), binding.yUndoPlugin(), ...plugins()] }));
  }

  /**
   * Applies what `from` has and this client lacks; false where the binding throws. y-tiptap itself does at times when
   * blocks move ("Position 43 out of range", src/engine.ts), without any order stored too.
   */
  receive(from: Y.Doc): boolean {
    try {
      Y.applyUpdate(this.doc, Y.encodeStateAsUpdate(from, Y.encodeStateVector(this.doc)), "remote");
      return true;
    } catch {
      return false;
    }
  }

  undo() {
    return this.binding.undo(this.view.state);
  }

  stopCapturing() {
    this.binding.yUndoPluginKey.getState(this.view.state)?.undoManager?.stopCapturing();
  }
}

/** What Docmost reads from a client's document: a copy with its child order, through its y-tiptap. */
function docmostReading(doc: Y.Doc): JSONContent {
  const copy = new Y.Doc();
  Y.applyUpdate(copy, Y.encodeStateAsUpdate(doc));
  installPageChildOrder(copy);
  return docmost.yXmlFragmentToProseMirrorRootNode(copy.getXmlFragment("default"), schema).toJSON();
}

// MARK: Pages

const t = (text: string): JSONContent => ({ type: "text", text });
const ref = (id: string): JSONContent => ({ type: "footnoteReference", attrs: { "data-id": id } });
const p = (...content: JSONContent[]): JSONContent => ({ type: "paragraph", ...(content.length ? { content } : {}) });
let footnoteIds = 0;
const newFootnote = () => `f${++footnoteIds}`;

/** A table of up to 5 by 5 cells, some spanning two rows or columns, with a header row at times and widths kept at times. */
function randomTable(name: string, footnotes: string[]): JSONContent {
  for (;;) {
    const rows = 1 + below(5);
    const columns = 1 + below(5);
    const taken: boolean[][] = Array.from({ length: rows }, () => Array(columns).fill(false));
    const header = chance(0.3);
    const widths = chance(0.4);
    const content: JSONContent[] = [];
    for (let r = 0; r < rows; r++) {
      const cells: JSONContent[] = [];
      for (let c = 0; c < columns; c++) {
        if (taken[r][c]) continue;
        let colspan = 1;
        let rowspan = 1;
        if (chance(0.2)) {
          colspan = 1 + below(Math.min(2, columns - c));
          rowspan = 1 + below(Math.min(2, rows - r));
          for (let dr = 0; dr < rowspan; dr++) for (let dc = 0; dc < colspan; dc++) if (taken[r + dr][c + dc]) colspan = rowspan = 1;
        }
        for (let dr = 0; dr < rowspan; dr++) for (let dc = 0; dc < colspan; dc++) taken[r + dr][c + dc] = true;
        const text: JSONContent[] = [t(`${name}${r}${c}`)];
        if (chance(0.1)) {
          const id = newFootnote();
          footnotes.push(id);
          text.push(ref(id));
        }
        cells.push({
          type: header && r === 0 ? "tableHeader" : "tableCell",
          attrs: { colspan, rowspan, colwidth: widths ? Array.from({ length: colspan }, () => 80 + 20 * below(4)) : null },
          content: [p(...text)],
        });
      }
      content.push({ type: "tableRow", content: cells });
    }
    const table = PMNode.fromJSON(schema, { type: "table", content });
    if (!TableMap.get(table).problems && content.every((row) => row.content!.length > 0)) return table.toJSON();
  }
}

function randomPage(): JSONContent {
  const footnotes: string[] = [];
  const paragraph = (name: string) => {
    const content: JSONContent[] = [t(name)];
    for (let i = below(3); i > 0; i--) {
      const id = newFootnote();
      footnotes.push(id);
      content.push(ref(id), t(`${name}${i}`));
    }
    return p(...content);
  };
  const content: JSONContent[] = [paragraph("A"), randomTable("T", footnotes), paragraph("B")];
  if (chance(0.5)) content.push(randomTable("U", footnotes), paragraph("C"));
  if (footnotes.length) {
    content.push({ type: "footnotes", content: footnotes.map((id, index) =>
      ({ type: "footnote", attrs: { id: `fn:${index + 1}`, "data-id": id }, content: [p(t(`note ${id}`))] })) });
  }
  return { type: "doc", content };
}

/**
 * A table whose rows were each written under another order of its five columns, as clients out of touch leave it: `orders`
 * of them, the table's and the original one among them, split the last row's merged cell (columns 1 and 4) before the one
 * it was written under comes. From 0.99 only 20 are tried.
 */
function tableOfManyOrders(orders: number): JSONContent {
  const cell = (text: string, colspan = 1): JSONContent => ({ type: "tableCell", attrs: { colspan }, content: [p(t(text))] });
  const rows = Array.from({ length: orders - 2 }, (_, r) => range(5).map((column) => cell(`${r}.${column}`)));
  return { type: "table", content: [...rows, [cell("1+4", 2), cell("2"), cell("3"), cell("5")]].map((content) => ({ type: "tableRow", content })) };
}

function writeManyOrders(table: Y.XmlElement) {
  const together = (order: number[]) => Math.abs(order.indexOf(1) - order.indexOf(4)) === 1;
  const orders = new Map<string, number[]>();
  while (orders.size < table.length) {
    const order = shuffled(range(5));
    if (!together(order) && order.join() !== "1,2,3,4,5") orders.set(order.join(), order);
  }
  const [shown, ...written] = orders.values();
  table.setAttribute("docmostTableColumns", shown as never);
  (table.toArray() as Y.XmlElement[]).forEach((row, r) => {
    const keys = (row.toArray() as Y.XmlElement[]).map(cellKey);
    const columns = r < table.length - 1 ? written[r] : [1, 4, 2, 3, 5];
    const cells = r < table.length - 1 ? columns.map((column) => keys[column - 1]) : keys;
    row.setAttribute("docmostColumnBasis", { columns, cells, canonical: keys } as never);
  });
}

const range = (n: number) => Array.from({ length: n }, (_, index) => index + 1);

// MARK: The server's block edits

/** Every table on the server's page: its Yjs element and the table as Docmost reads it. */
function serverTables(server: Y.Doc) {
  const read = docmostReading(server);
  const tables: { element: Y.XmlElement; node: PMNode }[] = [];
  const fragment = server.getXmlFragment("default");
  fragment.toArray().forEach((element, index) => {
    if (element instanceof Y.XmlElement && element.nodeName === "table") tables.push({ element, node: PMNode.fromJSON(schema, read.content![index]) });
  });
  return tables;
}

/**
 * Moves a table's columns into a random order as Docmost's block edits do (its `setTableColumnOrder`, each row's cells
 * in their new order): only orders that keep every merged cell together.
 */
function moveColumns(server: Y.Doc): string | undefined {
  const tables = serverTables(server);
  if (!tables.length) return undefined;
  const { element, node } = pick(tables);
  const map = TableMap.get(node);
  for (let attempt = 0; attempt < 10; attempt++) {
    const order = shuffled(Array.from({ length: map.width }, (_, index) => index + 1));
    const position = new Map(order.map((column, index) => [column - 1, index]));
    const rows = new Map<Y.XmlElement, Y.XmlElement[]>();
    let together = true;
    node.forEach((row, rowOffset, r) => {
      const yRow = element.get(r) as Y.XmlElement;
      const cells = (getPageChildOrder(yRow)?.children() ?? yRow.toArray()) as Y.XmlElement[];
      const placed: { cell: Y.XmlElement; at: number }[] = [];
      row.forEach((_, cellOffset, index) => {
        const rect = map.findCell(rowOffset + 1 + cellOffset);
        const at = Array.from({ length: rect.right - rect.left }, (_, i) => position.get(rect.left + i)!);
        if (Math.max(...at) - Math.min(...at) + 1 !== at.length) together = false;
        placed.push({ cell: cells[index], at: Math.min(...at) });
      });
      rows.set(yRow, placed.sort((a, b) => a.at - b.at).map(({ cell }) => cell));
    });
    if (!together) continue;
    try {
      server.transact(() => setTableColumnOrder(element, order, rows));
    } catch {
      return undefined; // A table with spans that make no sense, which the block edits refuse.
    }
    return `columns ${order.join(",")}`;
  }
  return undefined;
}

const oddSpans = [0, -1, 1.5, 1001, 5000, 65535, "2", "x", true];
const oddOrders = [undefined, [], [1, 1], [2, 3], [0, 1], [1, 2.5], [3, 1], ["2", "1"], "2,1", { 0: 1 }, 7];

/**
 * Leaves a span or an order of columns that makes no sense (from 0.99 it doesn't count), or takes an order away; on a
 * row only with `rows`.
 */
function leaveNonsense(server: Y.Doc, rows = false): string | undefined {
  const tables = serverTables(server);
  if (!tables.length) return undefined;
  const table = pick(tables).element;
  const row = pick(table.toArray() as Y.XmlElement[]);
  const set = (element: Y.XmlElement, name: string, value: unknown) => {
    server.transact(() => (value === undefined ? element.removeAttribute(name) : element.setAttribute(name, value as never)));
    return `${element.nodeName} ${name} ${JSON.stringify(value)}`;
  };
  const roll = random() * (rows ? 1 : 0.75);
  if (roll < 0.5) return row.length ? set(pick(row.toArray() as Y.XmlElement[]), pick(["colspan", "rowspan"]), pick(oddSpans)) : undefined;
  if (roll < 0.75) return set(table, "docmostTableColumns", pick(oddOrders));
  const record = row.getAttribute("docmostColumnBasis") as object | undefined;
  return set(row, "docmostColumnBasis", record && !Array.isArray(record) ? { ...record, columns: pick(oddOrders) } : pick(oddOrders));
}

/**
 * The footnotes' order as Docmost's block edits write it after moving citations: the order of the references, while
 * the footnotes stay where they are; at times one that doesn't match (stale ids, one missing), as offline clients leave.
 */
function orderFootnotes(server: Y.Doc): string | undefined {
  const fragment = server.getXmlFragment("default");
  const list = fragment.length ? fragment.get(fragment.length - 1) : undefined;
  if (!(list instanceof Y.XmlElement) || list.nodeName !== "footnotes") return undefined;
  const ids = (list.toArray() as Y.XmlElement[]).map((footnote) => footnote.getAttribute("data-id") as string);
  const order = chance(0.7) ? shuffled(ids) : [...shuffled(ids).slice(1), "gone"];
  server.transact(() => setFootnoteOrder(list, order));
  return `footnotes ${order.join(",")}`;
}

// MARK: Edits

type Edit =
  | { kind: "type"; pos: number }
  | { kind: "paste"; pos: number }
  | { kind: "select"; pos: number; cells: [number, number] }
  | { kind: "table"; pos: number; cell: [number, number]; command: TableCommand }
  | { kind: "reference"; pos: number; id: string }
  | { kind: "unreference"; pos: number }
  | { kind: "move"; from: number; to: number }
  | { kind: "undo" };

const commands: TableCommand[] = ["addRowBefore", "addRowAfter", "addColumnBefore", "addColumnAfter", "deleteRow", "deleteColumn",
  "mergeRight", "mergeDown", "split", "moveColumnLeft", "moveColumnRight", "moveRowUp", "moveRowDown", "toggleHeaderRow",
  "toggleHeaderColumn"].map((name) => ({ name } as TableCommand));

/** A random edit of tables and footnotes on `doc`, as the user of a client makes them. */
function randomEdit(doc: PMNode): Edit | undefined {
  const textblocks: number[] = [];
  const references: number[] = [];
  const tables: { pos: number; node: PMNode }[] = [];
  doc.descendants((node, pos) => {
    if (node.isTextblock) textblocks.push(pos + 1 + (chance(0.5) ? 0 : node.content.size));
    if (node.type.name === "footnoteReference") references.push(pos);
    if (node.type.name === "table") tables.push({ pos, node });
    return node.type.name !== "footnoteReference";
  });
  const roll = random();
  if (roll < 0.15 && textblocks.length) return { kind: "type", pos: pick(textblocks) };
  if (roll < 0.22 && textblocks.length) return { kind: "paste", pos: pick(textblocks) };
  if (roll < 0.26 && tables.length) {
    const { pos, node } = pick(tables);
    const cells = TableMap.get(node).map.filter((cell) => cell !== 0);
    return { kind: "select", pos: pos + 1, cells: [pick(cells), pick(cells)] };
  }
  if (roll < 0.55 && tables.length) {
    const { pos, node } = pick(tables);
    const r = below(node.childCount);
    if (node.child(r).childCount === 0) return undefined;
    return { kind: "table", pos, cell: [r, below(node.child(r).childCount)], command: pick(commands) };
  }
  if (roll < 0.7 && textblocks.length) return { kind: "reference", pos: pick(textblocks), id: newFootnote() };
  if (roll < 0.8 && references.length) return { kind: "unreference", pos: pick(references) };
  if (roll < 0.9) {
    const blocks = doc.childCount - (doc.lastChild?.type.name === "footnotes" ? 1 : 0);
    if (blocks > 1) return { kind: "move", from: below(blocks), to: below(blocks) };
  }
  return { kind: "undo" };
}

/** Makes `edit` on a client's editor; false when it doesn't apply there. */
function make(client: Client, edit: Edit): boolean {
  client.stopCapturing();
  try {
    return apply(client, edit);
  } catch {
    return false;
  }
}

function apply(client: Client, edit: Edit): boolean {
  const { state } = client.view;
  switch (edit.kind) {
    case "type":
      client.view.dispatch(state.tr.insertText("x", edit.pos));
      return true;
    case "paste": {
      // Two lines. In front of text, y-tiptap 3.3.3 keeps the old block for the second one, where it kept it for the first.
      const lines = [p(t("v")), p(t("w"))].map((line) => PMNode.fromJSON(schema, line));
      client.view.dispatch(state.tr.replace(edit.pos, edit.pos, new Slice(Fragment.from(lines), 1, 1)));
      return true;
    }
    case "select":
      client.view.dispatch(state.tr.setSelection(CellSelection.create(state.doc, edit.pos + edit.cells[0], edit.pos + edit.cells[1])));
      return true;
    case "table": {
      const result = runTableCommand(state, edit.pos, edit.cell, edit.command);
      if (!result?.tr?.docChanged) return false;
      client.view.dispatch(result.tr);
      return true;
    }
    case "reference":
      client.view.dispatch(state.tr.insert(edit.pos, schema.nodes.footnoteReference.create({ "data-id": edit.id })));
      return true;
    case "unreference":
      client.view.dispatch(state.tr.delete(edit.pos, edit.pos + state.doc.nodeAt(edit.pos)!.nodeSize));
      return true;
    case "move": {
      let from = 0;
      for (let i = 0; i < edit.from; i++) from += state.doc.child(i).nodeSize;
      const block = state.doc.child(edit.from);
      const tr = state.tr.delete(from, from + block.nodeSize);
      let to = 0;
      for (let i = 0; i < edit.to; i++) to += tr.doc.child(i).nodeSize;
      client.view.dispatch(tr.insert(to, block));
      return true;
    }
    case "undo":
      return client.undo();
  }
}

// MARK: Run

const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
const failures: string[] = [];
const totals = { steps: 0, columnMoves: 0, footnoteOrders: 0, nonsense: 0, thrown: 0, edits: 0, colleague: 0, offline: 0 };
let docmostInconsistent = 0;
let docmostParted = 0;

/** Whether the page's footnotes have an order of their own stored. */
function hasFootnoteOrder(doc: Y.Doc): boolean {
  const fragment = doc.getXmlFragment("default");
  const last = fragment.length ? fragment.get(fragment.length - 1) : undefined;
  return last instanceof Y.XmlElement && last.nodeName === "footnotes" && last.getAttribute("docmostFootnoteOrder") !== undefined;
}

/** A page without its footnotes' numbers and order, which Docmost reads anew where references and footnotes don't pair up. */
function unnumbered(node: JSONContent): JSONContent {
  if (node.type === "footnoteReference") return { type: node.type, attrs: { "data-id": node.attrs?.["data-id"] } };
  const content = node.content?.map(unnumbered);
  if (node.type === "footnote") return { type: node.type, attrs: { "data-id": node.attrs?.["data-id"] }, content };
  if (node.type === "footnotes") content?.sort((a, b) => (JSON.stringify(a) < JSON.stringify(b) ? -1 : 1));
  return { ...node, content };
}

for (let round = 0; round < rounds; round++) {
  const start = seed;
  const log: string[] = [];
  const server = new Y.Doc();
  server.clientID = 9;
  const page = randomPage();
  // Without an order of footnotes, under which the documents may differ (`parted`).
  const odd = chance(0.4);
  const orders = odd && chance(0.3) ? 19 + below(3) : 0;
  if (orders) page.content!.splice(1, 0, tableOfManyOrders(orders));
  ours.prosemirrorJSONToYXmlFragment(schema, page, server.getXmlFragment("default"));
  installPageChildOrder(server);
  if (orders) {
    server.transact(() => writeManyOrders(server.getXmlFragment("default").get(1) as Y.XmlElement));
    log.push(`a table of ${orders} orders`);
  }
  for (let i = below(3); i > 0; i--) log.push(moveColumns(server) ?? "");
  if (!odd && chance(0.5)) log.push(orderFootnotes(server) ?? "");
  const nonsense = odd && chance(0.6) ? leaveNonsense(server, true) : undefined;
  if (nonsense) totals.nonsense++;
  log.push(nonsense ?? "");

  const state = Y.encodeStateAsUpdate(server);
  const web = new Client(docmost, 7, state, installPageChildOrder);
  const engine = new Client(ours, 7, state, (doc) => installChildOrder(doc, true));
  const colleague = new Client(docmost, 11, state, installPageChildOrder);
  // The compared clients send nothing: the server gets the web client's changes (the engine's are the same).
  const send = () => server.transact(() => Y.applyUpdate(server, Y.encodeStateAsUpdate(web.doc, Y.encodeStateVector(server))));
  send();
  let colleagueOnline = true;

  const compare = (step: string) => {
    totals.steps++;
    log.push(step);
    const shown = engine.view.state.doc.toJSON();
    const webShown = web.view.state.doc.toJSON();
    const read = docmostReading(engine.doc);
    const webRead = docmostReading(web.doc);
    // Docmost's own editor doesn't always show what Docmost reads from its document afresh (footnote numbers and order,
    // seen where references and footnotes don't pair up): counted only, as the engine is held to Docmost's editor.
    const consistent = same(webShown, webRead);
    const differ = !Buffer.from(Y.encodeStateAsUpdate(engine.doc)).equals(Buffer.from(Y.encodeStateAsUpdate(web.doc)));
    const parted = differ && hasFootnoteOrder(web.doc);
    if (!consistent) docmostInconsistent++;
    if (parted) docmostParted++;
    const problems = [
      !same(shown, webShown) && "the engine's editor shows another page than Docmost's",
      // Where the selected cells are gone, the cursor of the two can land in different places: not compared.
      web.view.state.selection instanceof CellSelection && !same(engine.view.state.selection.toJSON(), web.view.state.selection.toJSON())
        && `the selection differs: ${JSON.stringify(engine.view.state.selection)}, Docmost's ${JSON.stringify(web.view.state.selection)}`,
      !parted && !same(read, webRead) && "Docmost reads the engine's document as another page",
      !parted && differ && "the documents differ",
      parted && !(consistent ? same(read, webRead) : same(unnumbered(read), unnumbered(webShown)))
        && "the engine's document says other than the editors show",
    ].filter(Boolean);
    if (!problems.length) return !parted;
    failures.push(`SEED=${start} ROUNDS=1, after ${log.filter(Boolean).join(" → ")}: ${problems.join("; ")}\n`
      + `  engine:  ${describe(shown)}\n  Docmost: ${describe(webShown)}\n  Docmost reads the engine's: ${describe(read)}`);
    return false;
  };

  if (!compare("open")) continue;
  // Only read: at the first edit of a row whose record has such an order, Docmost's client deletes another cell in its
  // document than in its editor (one goes missing), which the engine doesn't.
  if (nonsense?.startsWith("tableRow")) continue;
  for (let step = 0; step < 12; step++) {
    const roll = random();
    let name: string | undefined;
    if (roll < 0.5) {
      const edit = randomEdit(web.view.state.doc);
      if (!edit || !make(web, edit)) continue;
      const applied = make(engine, edit);
      totals.edits++;
      // Before either hears from the server: a change the engine left out would come to it from there.
      if (!compare(applied ? `edit ${JSON.stringify(edit)}` : `${edit.kind} applied by Docmost only`)) break;
      send();
      continue;
    } else if (roll < 0.65) {
      name = moveColumns(server);
      if (name) totals.columnMoves++;
    } else if (roll < 0.72) {
      name = odd ? leaveNonsense(server) : orderFootnotes(server);
      if (name) totals[odd ? "nonsense" : "footnoteOrders"]++;
    } else if (roll < 0.9) {
      // A colleague on the web, at times out of touch for a while: their edits meet the others' late.
      if (colleagueOnline && !colleague.receive(server)) break;
      const edit = randomEdit(colleague.view.state.doc);
      if (!edit || !make(colleague, edit)) continue;
      name = `colleague ${edit.kind}${colleagueOnline ? "" : " offline"}`;
      totals.colleague++;
      if (!colleagueOnline) totals.offline++;
    } else {
      colleagueOnline = !colleagueOnline;
      name = colleagueOnline ? "colleague back" : "colleague away";
    }
    if (colleagueOnline) {
      Y.applyUpdate(server, Y.encodeStateAsUpdate(colleague.doc, Y.encodeStateVector(server)));
      if (!colleague.receive(server)) break;
    }
    const taken = [web.receive(server), engine.receive(server)];
    if (taken.includes(false)) {
      totals.thrown++;
      if (taken[0]) failures.push(`SEED=${start} ROUNDS=1, after ${log.filter(Boolean).join(" → ")} → ${name}: only the engine throws`);
      break;
    }
    send();
    if (!compare(name)) break;
  }
}

/** A page in short: blocks by their text, tables by rows, footnote numbers. */
function describe(doc: JSONContent): string {
  const text = (node: JSONContent): string => node.type === "text" ? node.text!
    : node.type === "footnoteReference" ? `[${node.attrs?.referenceNumber ?? "?"}]`
    : (node.content ?? []).map(text).join(node.type === "tableRow" ? " | " : node.type === "table" ? " / " : node.type === "footnotes" ? " ; " : "");
  return (doc.content ?? []).map((block) => block.type === "table" ? `{${text(block)}}` : block.type === "footnotes"
    ? `notes(${(block.content ?? []).map((note) => `${note.attrs?.id}=${text(note)}`).join(", ")})` : text(block)).join(" ");
}

console.log(`${totals.steps} steps in ${rounds} pages: ${totals.edits} edits on both sides, ${totals.columnMoves} column moves and `
  + `${totals.footnoteOrders} footnote orders by the server, ${totals.nonsense} times a span or order that makes no sense, ${totals.colleague} edits by a colleague (${totals.offline} offline).`);
if (docmostInconsistent) console.log(`(${docmostInconsistent} times Docmost's own editor showed other than Docmost read: not compared.)`);
if (totals.thrown) console.log(`(${totals.thrown} pages ended where y-tiptap threw on a change from elsewhere.)`);
if (docmostParted) console.log(`(${docmostParted} pages ended where Docmost's client deleted another footnote in its document than in its editor.)`);
if (failures.length) {
  for (const failure of failures.slice(0, 5)) console.log(`✗ ${failure}`);
  console.log(`${failures.length} page(s) where the engine and Docmost part`);
  process.exit(1);
}
console.log("The engine shows and writes Docmost's order of columns and footnotes as Docmost's client does.");
