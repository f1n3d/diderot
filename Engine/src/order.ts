// Docmost 0.98.1's child order (FORMAT.md, "Child order"): a table's columns and the footnotes can be shown in another
// order than their Yjs children, so that moving a column or a citation rewrites a few attributes instead of the cells
// or notes themselves. The engine's change to y-tiptap (patches/@tiptap__y-tiptap@3.3.3.patch) asks the object
// installed here, on the Y.Doc, which order a row or the footnotes section shows, what an element's attributes look like
// to the editor, and how to insert and delete children by their shown place. A document without it binds as before.
import * as Y from "yjs";

/** Where the patched y-tiptap looks for the order: a property of the Y.Doc, under a key no one else uses. */
const hookKey = Symbol.for("diderot.childOrder");

const tableColumns = "docmostTableColumns";
const columnBasis = "docmostColumnBasis";
const columnId = "docmostColumnId";
const footnoteOrder = "docmostFootnoteOrder";
/** Attributes no node of the schema has: the editor never sees them, and the binding never removes them. */
const hidden = [tableColumns, columnBasis, columnId, footnoteOrder];
const cellTypes = new Set(["tableCell", "tableHeader"]);

type Child = Y.XmlElement | Y.XmlText | Y.XmlHook;
type Naming = (cell: Y.XmlElement) => string;

/**
 * A cell's own name, `"<client>:<clock>"` of its Yjs item: the same on every client, and new for a cell made anew, so a
 * row's record of its cells can't name a cell that came after it.
 */
export function cellKey(cell: Y.XmlElement): string {
  const item = cell._item;
  if (!item) throw new Error("cell isn't in a document");
  return `${item.id.client}:${item.id.clock}`;
}

/**
 * Has the binding of `doc` show and edit Docmost 0.98.1's order of table columns and footnotes. `keyOf` names a cell:
 * its own Yjs id by default; a copy of a page's content (src/guards.ts) names its cells by their originals. With
 * `docmost099` spans and orders that make no sense are read as Docmost 0.99 reads them. Only there: older web editors take
 * them as they are and repair the table they see, and a repair of another reading would undo theirs, over and over.
 */
export function installChildOrder(doc: Y.Doc, docmost099 = false, keyOf: Naming = cellKey) {
  const holder = doc as unknown as Record<symbol, ChildOrder | undefined>;
  holder[hookKey]?.detach();
  holder[hookKey] = new ChildOrder(doc, docmost099, keyOf);
}

/**
 * Whether `fragment` keeps an order of table columns or footnotes. Only a server from 0.98.1 writes one, so the page is
 * read by it also where the app doesn't know the server's version (Docmost Cloud, a server updated meanwhile).
 */
export function holdsChildOrder(fragment: Y.XmlFragment): boolean {
  return fragment.toArray().some((child) => isElement(child)
    && (attribute(child, tableColumns) !== undefined || attribute(child, footnoteOrder) !== undefined || holdsChildOrder(child)));
}

// MARK: Reading the attributes

const attribute = (element: Child, name: string): unknown =>
  element instanceof Y.XmlHook ? undefined : (element.getAttribute as (name: string) => unknown).call(element, name);
const isElement = (child: unknown, name?: string): child is Y.XmlElement =>
  child instanceof Y.XmlElement && (name === undefined || child.nodeName === name);
const range = (n: number) => Array.from({ length: n }, (_, index) => index + 1);
const sameJSON = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

/** A permutation of the columns 1…n: what Docmost writes as an order of columns. */
function isColumnOrder(value: unknown): value is number[] {
  if (!Array.isArray(value) || value.length === 0) return false;
  const seen = new Set<number>();
  return value.every((column) => Number.isInteger(column) && column >= 1 && column <= value.length && !seen.has(column) && !!seen.add(column));
}

/** What a row says of its cells when it was last written: the columns of then, its cells shown and in original order. */
type RowRecord = { columns: number[]; cells: unknown[]; canonical: unknown[] };

function recordOf(row: Y.XmlElement): RowRecord | undefined {
  const value = attribute(row, columnBasis) as Partial<RowRecord> | undefined;
  if (typeof value !== "object" || value === null || Array.isArray(value)) return undefined;
  return isColumnOrder(value.columns) && Array.isArray(value.cells) && Array.isArray(value.canonical) ? (value as RowRecord) : undefined;
}

/** The largest spans that count (from Docmost 0.99). */
const largestSpan = { colspan: 1000, rowspan: 65534 };
type SpanName = keyof typeof largestSpan;
const isSpan = (value: unknown): value is number => Number.isInteger(value) && (value as number) >= 1;
const makesSense = (name: SpanName, value: unknown) => isSpan(value) && value <= largestSpan[name];

/** A cell's colspan or rowspan as stored; 1 where it has none or, with `docmost099`, one that makes no sense. */
function span(cell: Child, name: SpanName, docmost099: boolean): unknown {
  const value = attribute(cell, name);
  return value === undefined || value === null || (docmost099 && !makesSense(name, value)) ? 1 : value;
}

/**
 * `children` in the order a list of names gives: each name ranks the child it resolves to, and a child no name ranks
 * stays right behind the ranked child before it in Yjs order, or in front if there is none. So a cell or footnote that
 * came after the list was written keeps its place next to its neighbor. A name listed twice counts where it comes
 * first; with `last`, where it comes last, as Docmost's client shows footnotes (but deletes by the first; both found
 * by tools/compare-order.ts).
 */
function arrange(children: Child[], names: unknown, resolve: (name: unknown) => Child | undefined, last = false): Child[] {
  if (!Array.isArray(names) || names.length === 0) return children;
  const ranked = new Set<Child>();
  for (const name of last ? [...names].reverse() : names) {
    const child = resolve(name);
    if (child) ranked.add(child);
  }
  const followers = new Map<Child | null, Child[]>();
  let anchor: Child | null = null;
  for (const child of children) {
    if (ranked.has(child)) anchor = child;
    else followers.set(anchor, [...(followers.get(anchor) ?? []), child]);
  }
  const ranks = last ? [...ranked].reverse() : [...ranked];
  return [...(followers.get(null) ?? []), ...ranks.flatMap((child) => [child, ...(followers.get(child) ?? [])])];
}

// MARK: Rows

/** A row as it records itself: its cells, how they are named, and its record or the basis it was inserted under. */
type Row = {
  row: Y.XmlElement;
  cells: Child[];
  nameOf: Map<Child, string>;
  resolve: (name: unknown) => Child | undefined;
  record?: RowRecord;
  plain?: unknown[];
  shown: Child[];
};

/** A grid of original columns: for each row, its cells in shown order and the original columns each one takes. */
type Grid = { row: Row; cells: { cell: Child; columns: number[] }[] }[];

/** The columns a table shows and every row's cells in that order. */
type Layout = { columns: number[]; rows: Map<Y.XmlElement, Child[]> };

/** The footnotes as Docmost numbers them: the notes in order, and the number of each note and reference. */
type FootnoteLayout = { order: Child[]; numbers: Map<Y.XmlElement, number> };

/** What stays true while the document doesn't change: rebuilt after every write (`ChildOrder.version`). */
type Memo = {
  version: string;
  rows: Map<Y.XmlElement, Row>;
  layouts: Map<Y.XmlElement, Layout | null>;
  inserted: Map<Y.XmlElement, Map<Y.XmlElement, Child[]> | null>;
  footnotes: Map<Y.XmlFragment, FootnoteLayout | null>;
};

/** The most orders tried for rows on one grid (from Docmost 0.99). */
const mostOrdersTried = 20;

/** The object the patched y-tiptap finds on the document; its methods are what the patch calls. */
class ChildOrder {
  private epoch = 0;
  private memo: Memo | undefined;
  private readonly bump = () => void this.epoch++;

  constructor(private readonly doc: Y.Doc, private readonly docmost099: boolean, private readonly keyOf: Naming) {
    // Another client's change lands in a transaction of its own; reading starts after it, in the binding's observer.
    doc.on("beforeTransaction", this.bump);
    doc.on("beforeObserverCalls", this.bump);
    doc.on("afterTransaction", this.bump);
  }

  detach() {
    this.doc.off("beforeTransaction", this.bump);
    this.doc.off("beforeObserverCalls", this.bump);
    this.doc.off("afterTransaction", this.bump);
  }

  // MARK: What the patch calls

  /** `parent`'s children in the order the editor shows them, or null where Yjs order holds (no order on it). */
  children(parent: Y.XmlFragment): Child[] | null {
    if (this.isOrderedRow(parent)) return this.layoutOf(parent.parent as Y.XmlElement)?.rows.get(parent) ?? this.rowOf(parent).shown;
    if (this.isOrderedSection(parent)) return this.shownFootnotes(parent);
    return null;
  }

  /**
   * The order in which the binding deletes `parent`'s children, null where Yjs order holds: a row's shown order, the
   * footnotes by the ids that order them (which, unlike the shown order, ignores that two notes share an id).
   */
  deletionOrder(parent: Y.XmlFragment): Child[] | null {
    if (this.isOrderedRow(parent)) return this.children(parent);
    if (this.isOrderedSection(parent)) {
      const layout = this.footnoteLayout(rootOf(parent));
      if (layout) return layout.order;
      return arrange(parent.toArray(), attribute(parent, footnoteOrder), footnoteById(parent.toArray()));
    }
    return null;
  }

  /**
   * An element's attributes as the editor sees them: without the order's own and without spans that make no sense
   * (`makesSense`), and footnotes numbered as shown.
   */
  attributes(element: Y.XmlElement): Record<string, unknown> {
    const attributes: Record<string, unknown> = element.getAttributes();
    for (const name of hidden) delete attributes[name];
    if (this.docmost099 && cellTypes.has(element.nodeName)) {
      for (const name of ["colspan", "rowspan"] as const) if (!makesSense(name, attributes[name])) delete attributes[name];
    }
    if (element.nodeName === "footnote" || element.nodeName === "footnoteReference") {
      const number = this.footnoteLayout(rootOf(element))?.numbers.get(element);
      if (number !== undefined && element.nodeName === "footnote") attributes.id = `fn:${number}`;
      if (number !== undefined && element.nodeName === "footnoteReference") attributes.referenceNumber = String(number);
    }
    return attributes;
  }

  /** Inserts new children at `index` of the shown order; false where the binding inserts at a Yjs index as before. */
  insert(parent: Y.XmlFragment, index: number, children: Child[]): boolean {
    if (this.isOrderedRow(parent)) {
      this.insertCells(parent, index, children);
      return true;
    }
    if (this.isOrderedSection(parent)) {
      this.insertFootnotes(parent, index, children);
      return true;
    }
    // A row added to a table shown in another order: its cells come in the order shown, which the row records.
    const layout = isElement(parent, "table") ? this.layoutOf(parent) : null;
    if (layout) {
      for (const child of children) if (isElement(child, "tableRow") && child._item === null) child.setAttribute(columnBasis, [...layout.columns] as never);
    }
    return false;
  }

  /**
   * Deletes `count` children from `index` of the shown order; false where the binding deletes by Yjs index as before.
   * `children`: the ones the binding compared, where it knows them. Within one change two footnotes can share an id, and
   * looked up by it, a note went whose reference stayed.
   */
  delete(parent: Y.XmlFragment, index: number, count: number, children?: Child[]): boolean {
    const order = this.deletionOrder(parent);
    if (!order) return false;
    if (!Number.isInteger(index) || !Number.isInteger(count) || index < 0 || count < 0 || index + count > order.length) {
      throw new RangeError(`no children ${index}…${index + count} of ${order.length} to delete`);
    }
    const doomed = children ?? order.slice(index, index + count);
    if (!this.isOrderedRow(parent)) {
      this.doc.transact(() => deleteRuns(parent, doomed));
      return true;
    }
    const layout = this.layoutOf(parent.parent as Y.XmlElement);
    const canonical = this.canonicalOf(this.rowOf(parent));
    this.doc.transact(() => {
      deleteRuns(parent, doomed);
      const gone = new Set(doomed);
      if (layout) this.writeRow(parent, layout.columns, order.filter((cell) => !gone.has(cell)), canonical.filter((cell) => !gone.has(cell)));
    });
    return true;
  }

  /**
   * Forgets the binding's nodes that a change from elsewhere may have reordered or renumbered without touching them: the
   * rows of a table whose layout may have changed, and the footnotes, their references and what holds them.
   */
  invalidate(root: Y.XmlFragment, transaction: Y.Transaction, forget: (type: Y.AbstractType<any>) => void) {
    let footnotes = false;
    const tables = new Set<Y.XmlElement>();
    transaction.changed.forEach((keys, type) => {
      // Text inside a block moves nothing.
      if (!(type instanceof Y.XmlFragment) || type._item?.deleted) return;
      const childList = keys.has(null);
      if (childList) footnotes = true;
      if (!(type instanceof Y.XmlElement)) return;
      const name = type.nodeName;
      if (name === "footnotes" && keys.has(footnoteOrder)) footnotes = true;
      if ((name === "footnote" || name === "footnoteReference") && keys.has("data-id")) footnotes = true;
      if (name === "table" || name === "tableRow" || cellTypes.has(name)) footnotes = true;
      if (name === "table" && (childList || keys.has(tableColumns))) tables.add(type);
      if (name === "tableRow" && (childList || keys.has(columnBasis)) && isElement(type.parent, "table")) tables.add(type.parent);
      if (cellTypes.has(name) && ["colspan", "rowspan", "colwidth"].some((key) => keys.has(key)) && isElement(type.parent?.parent, "table")) {
        tables.add(type.parent!.parent as Y.XmlElement);
      }
    });
    for (const table of tables) {
      // Also under a value that is no list: it counts as no order, and the rows may still show the one before.
      if (attribute(table, tableColumns) !== undefined) table.toArray().forEach((row) => forget(row));
    }
    const section = footnotes ? sectionOf(root) : undefined;
    if (!section) return;
    const read = [section, ...section.toArray(), ...this.references(root, section)];
    const forgotten = new Set<Y.AbstractType<any>>();
    for (const element of read) {
      // Up to the root: the binding reuses a node whose Yjs type it hasn't forgotten, with the old children inside.
      let type: Y.AbstractType<any> | null = element;
      while (type && !forgotten.has(type)) {
        forgotten.add(type);
        forget(type);
        type = type._item ? (type._item.parent as Y.AbstractType<any>) : null;
      }
    }
  }

  // MARK: Rows and tables

  /** Under any list, also one that is no order of columns: there Docmost's client keeps showing the rows as they record. */
  private isOrderedRow(parent: Y.XmlFragment): parent is Y.XmlElement {
    return isElement(parent, "tableRow") && isElement(parent.parent, "table") && Array.isArray(attribute(parent.parent, tableColumns));
  }

  /** The memo for the document as it is now; a write since the last read starts a new one. */
  private current(): Memo {
    const version = this.version();
    if (this.memo?.version !== version) this.memo = { version, rows: new Map(), layouts: new Map(), inserted: new Map(), footnotes: new Map() };
    return this.memo;
  }

  /**
   * Changes whenever the document may have: at the edges of every transaction, and within one with every local write,
   * which adds an item of this client (inserts, attributes) or marks one deleted. The binding reads and writes by turns
   * inside one transaction, and its comparisons ask for every row and reference; this keeps them from recomputing.
   */
  private version(): string {
    let deletions = 0;
    this.doc._transaction?.deleteSet.clients.forEach((items) => (deletions += items.length));
    return `${this.epoch}:${this.doc.clientID}:${Y.getState(this.doc.store, this.doc.clientID)}:${deletions}`;
  }

  private rowOf(row: Y.XmlElement): Row {
    const memo = this.current();
    let found = memo.rows.get(row);
    if (!found) memo.rows.set(row, (found = this.readRow(row)));
    return found;
  }

  /**
   * Names a row's cells. A cell answers to its own name, and to the name it carries (`docmostColumnId`, given it by the
   * client that last wrote the row) unless that is another cell's own or an earlier cell took it: a cell copied or
   * remade elsewhere keeps the place its record gave it.
   */
  private readRow(row: Y.XmlElement): Row {
    const cells = row.toArray();
    const byName = new Map<string, Child>();
    const nameOf = new Map<Child, string>();
    for (const cell of cells) {
      if (isElement(cell)) {
        const own = this.keyOf(cell);
        byName.set(own, cell);
        nameOf.set(cell, own);
      }
    }
    const owners = new Set(byName.keys());
    const taken = new Set<string>();
    for (const cell of cells) {
      const carried = attribute(cell, columnId);
      if (!isElement(cell) || typeof carried !== "string" || !/^\d+:\d+$/.test(carried) || owners.has(carried) || taken.has(carried)) continue;
      taken.add(carried);
      byName.set(carried, cell);
      nameOf.set(cell, carried);
    }
    const resolve = (name: unknown) => (typeof name === "string" ? byName.get(name) : undefined);
    const record = recordOf(row);
    const stored = attribute(row, columnBasis);
    const plain = !record && Array.isArray(stored) && (!this.docmost099 || isColumnOrder(stored)) ? stored : undefined;
    return { row, cells, nameOf, resolve, record, plain, shown: record ? arrange(cells, record.cells, resolve) : cells };
  }

  /** The order of columns a row was written under, if it is one of the table's `width`; else the original order. */
  private basisOf(row: Row, width: number): number[] {
    const basis = row.record?.columns ?? row.plain;
    return isColumnOrder(basis) && basis.length === width ? basis : range(width);
  }

  /** A row's cells in the order of the original columns. */
  private canonicalOf(row: Row): Child[] {
    if (row.record) return arrange(row.cells, row.record.canonical, row.resolve);
    if (!row.plain) return row.cells;
    // Inserted while the table showed another order: its cells came in the shown order of then, the plain basis.
    const basis = row.plain;
    const placed: { cell: Child; at: number }[] = [];
    let used = 0;
    for (const cell of row.cells) {
      const colspan = span(cell, "colspan", this.docmost099);
      const columns = isSpan(colspan) ? basis.slice(used, used + colspan) : [];
      if (columns.length === 0) return row.cells;
      used += columns.length;
      placed.push({ cell, at: Math.min(...(columns as number[])) - 1 });
    }
    if (used === basis.length) return placed.sort((a, b) => a.at - b.at).map(({ cell }) => cell);
    // Cells under one from a row above: only the whole table tells which columns are theirs.
    return this.insertedRows(row.row.parent as Y.XmlElement)?.get(row.row) ?? row.cells;
  }

  /** The cells of the rows inserted under an order (a plain basis), in the original order of the columns. */
  private insertedRows(table: Y.XmlElement): Map<Y.XmlElement, Child[]> | null {
    const memo = this.current();
    if (!memo.inserted.has(table)) memo.inserted.set(table, this.placeInsertedRows(table));
    return memo.inserted.get(table)!;
  }

  private placeInsertedRows(table: Y.XmlElement): Map<Y.XmlElement, Child[]> | null {
    const order = attribute(table, tableColumns);
    if (!isColumnOrder(order)) return null;
    const rows = this.rowsOf(table);
    const grid = layGrid(rows.map((row) => ({ row, basis: this.basisOf(row, order.length) })), this.docmost099);
    if (!grid) return null;
    const placed = place(grid.filter(({ row }) => row.plain), range(order.length));
    return placed && new Map(placed.map(({ row, cells }) => [row.row, cells]));
  }

  private rowsOf(table: Y.XmlElement): Row[] {
    return table.toArray().filter((row): row is Y.XmlElement => isElement(row)).map((row) => this.rowOf(row));
  }

  private layoutOf(table: Y.XmlElement): Layout | null {
    const memo = this.current();
    if (!memo.layouts.has(table)) memo.layouts.set(table, this.readLayout(table));
    return memo.layouts.get(table)!;
  }

  /**
   * The columns a table shows and its rows' cells in that order. Rows written under the table's order show as they
   * record themselves; when clients disagree (one moved columns while another edited offline), the rows go onto a grid
   * of original columns, shown in the first order every merged cell fits; failing all, or `mostOrdersTried` from 0.99, in
   * the original order.
   */
  private readLayout(table: Y.XmlElement): Layout | null {
    const order = attribute(table, tableColumns);
    if (!isColumnOrder(order)) return null;
    const rows = this.rowsOf(table);
    const n = order.length;
    const width = rows.length ? rows[0].shown.reduce((sum, cell) => sum + Number(span(cell, "colspan", this.docmost099)), 0) : 0;
    const bases = rows.map((row) => this.basisOf(row, n));
    const asRecorded = (columns: number[]): Layout => ({ columns, rows: new Map(rows.map((row) => [row.row, row.shown])) });
    const canonical = (): Layout => ({ columns: range(width), rows: new Map(rows.map((row) => [row.row, this.canonicalOf(row)])) });
    const underOrder = bases.every((basis) => sameJSON(basis, order));

    if (width !== n) {
      // A column came or went since the order was written: still that order if every row was written under it.
      const complete = rows.every((row) => row.plain || (row.record && row.record.cells.length === row.cells.length));
      return underOrder && complete ? asRecorded(order) : canonical();
    }
    if (underOrder) return asRecorded(order);
    const grid = layGrid(rows.map((row, index) => ({ row, basis: bases[index] })), this.docmost099);
    if (!grid) return canonical();
    const tried = new Set<string>();
    for (const columns of [order, range(n), ...bases]) {
      if (tried.has(columns.join())) continue;
      if (this.docmost099 && tried.size === mostOrdersTried) break;
      tried.add(columns.join());
      const placed = place(grid, columns);
      if (placed) return { columns, rows: new Map(placed.map(({ row, cells }) => [row.row, cells])) };
    }
    return canonical();
  }

  /** Inserts new cells at a shown place, after the cell shown before it, and records the row anew. */
  private insertCells(row: Y.XmlElement, index: number, cells: Child[]) {
    const shown = this.children(row)!;
    if (!Number.isInteger(index) || index < 0 || index > shown.length) throw new RangeError(`no place ${index} among ${shown.length} cells`);
    if (new Set(cells).size !== cells.length || cells.some((cell) => !isElement(cell) || !cellTypes.has(cell.nodeName) || cell._item !== null)) {
      throw new TypeError("only new table cells go into a row");
    }
    const layout = this.layoutOf(row.parent as Y.XmlElement);
    const before = this.rowOf(row);
    const canonical = this.canonicalOf(before).map((cell) => before.nameOf.get(cell));
    const at = index === 0 ? 0 : row.toArray().indexOf(shown[index - 1]) + 1;
    this.doc.transact(() => {
      row.insert(at, cells as Y.XmlElement[]);
      if (!layout) return;
      // The new cells take the original columns of their Yjs neighbors, as the binding inserted them there.
      const after = this.rowOf(row);
      this.writeRow(row, layout.columns, [...shown.slice(0, index), ...cells, ...shown.slice(index)], arrange(after.cells, canonical, after.resolve));
    });
  }

  /**
   * Records a row as the table's `columns` show it: each cell carries the name it answers to, and the row lists them in
   * shown and in original order, so another client finds the cells again even if theirs got other ids.
   */
  private writeRow(row: Y.XmlElement, columns: number[], shown: Child[], canonical: Child[]) {
    const { cells, nameOf } = this.rowOf(row);
    for (const cell of cells) {
      const name = nameOf.get(cell);
      if (name !== undefined && attribute(cell, columnId) !== name) (cell as Y.XmlElement).setAttribute(columnId, name as never);
    }
    const names = (list: Child[]) => list.map((cell) => nameOf.get(cell));
    row.setAttribute(columnBasis, { columns: [...columns], cells: names(shown), canonical: names(canonical) } as never);
  }

  // MARK: Footnotes

  private isOrderedSection(parent: Y.XmlFragment): parent is Y.XmlElement {
    return isElement(parent, "footnotes") && parent.parent instanceof Y.XmlFragment && parent.parent._item === null && sectionOf(parent.parent) === parent;
  }

  private shownFootnotes(section: Y.XmlElement): Child[] {
    const layout = this.footnoteLayout(rootOf(section));
    if (layout) return layout.order;
    const notes = section.toArray();
    const ids = attribute(section, footnoteOrder) as unknown[];
    // An id two notes share can't tell them apart: then they stay as they are.
    const shared = ids.some((id) => notes.filter((note) => attribute(note, "data-id") === id).length > 1);
    return shared ? notes : arrange(notes, ids, footnoteById(notes), true);
  }

  /** The references of the page, in the order shown, without those in the footnotes section. */
  private references(root: Y.XmlFragment, section: Y.XmlElement): Y.XmlElement[] {
    const found: Y.XmlElement[] = [];
    const walk = (parent: Y.XmlFragment) => {
      for (const child of this.children(parent) ?? parent.toArray()) {
        if (!isElement(child) || child === section) continue;
        if (child.nodeName === "footnoteReference") found.push(child);
        walk(child);
      }
    };
    walk(root);
    return found;
  }

  private footnoteLayout(root: Y.XmlFragment): FootnoteLayout | null {
    const memo = this.current();
    if (!memo.footnotes.has(root)) memo.footnotes.set(root, this.readFootnotes(root));
    return memo.footnotes.get(root)!;
  }

  /**
   * Numbers the footnotes as Docmost does: by the order of their first references in the page, then of references in
   * the notes numbered so far. Only when every note has a unique id and exactly one reference reaches it; otherwise
   * the notes keep their stored numbers and the order written for them.
   */
  private readFootnotes(root: Y.XmlFragment): FootnoteLayout | null {
    const section = sectionOf(root);
    if (!section) return null;
    const notes = section.toArray();
    if (!notes.every((note) => isElement(note, "footnote"))) return null;
    const byId = new Map<string, Y.XmlElement>();
    for (const note of notes as Y.XmlElement[]) {
      const id = attribute(note, "data-id");
      if (typeof id !== "string" || id.trim() === "" || byId.has(id)) return null;
      byId.set(id, note);
    }
    const queue = this.references(root, section);
    const numbers = new Map<Y.XmlElement, number>();
    let next = 1;
    for (let index = 0; index < queue.length; index++) {
      const id = attribute(queue[index], "data-id");
      const note = typeof id === "string" ? byId.get(id) : undefined;
      if (!note || numbers.has(note)) return null;
      numbers.set(queue[index], next);
      numbers.set(note, next++);
      queue.push(...this.references(note, section));
    }
    if (!notes.every((note) => numbers.has(note as Y.XmlElement))) return null;
    const order = [...notes].sort((a, b) => numbers.get(a as Y.XmlElement)! - numbers.get(b as Y.XmlElement)!);
    return { order, numbers };
  }

  /** Inserts new footnotes at a shown place, after the note shown before it, and writes the order shown then. */
  private insertFootnotes(section: Y.XmlElement, index: number, notes: Child[]) {
    const shown = this.children(section)!;
    if (!Number.isInteger(index) || index < 0 || index > shown.length) throw new RangeError(`no place ${index} among ${shown.length} footnotes`);
    const at = index === 0 ? 0 : section.toArray().indexOf(shown[index - 1]) + 1;
    this.doc.transact(() => {
      section.insert(at, notes as Y.XmlElement[]);
      const ids = [...shown.slice(0, index), ...notes, ...shown.slice(index)].map((note) => attribute(note, "data-id"));
      if (!sameJSON(attribute(section, footnoteOrder), ids)) section.setAttribute(footnoteOrder, ids as never);
    });
  }
}

// MARK: Helpers

/** The root fragment a type belongs to. */
function rootOf(type: Y.AbstractType<any>): Y.XmlFragment {
  let current = type;
  while (current._item) current = current._item.parent as Y.AbstractType<any>;
  return current as Y.XmlFragment;
}

/** The footnotes section that numbers the page: its last block, if that holds an order of footnotes. */
function sectionOf(root: Y.XmlFragment): Y.XmlElement | undefined {
  const last = root.length ? root.get(root.length - 1) : undefined;
  return isElement(last, "footnotes") && Array.isArray(attribute(last, footnoteOrder)) ? last : undefined;
}

/** Resolves a footnote id to the first note that has it. */
function footnoteById(notes: Child[]) {
  return (id: unknown) => (typeof id === "string" ? notes.find((note) => attribute(note, "data-id") === id) : undefined);
}

/** Deletes children in runs of Yjs neighbors, the last run first, so the indexes of the others still hold. */
function deleteRuns(parent: Y.XmlFragment, doomed: Child[]) {
  const children = parent.toArray();
  const indexes = doomed.map((child) => children.indexOf(child)).sort((a, b) => b - a);
  for (let end = 0; end < indexes.length;) {
    let start = end;
    while (start + 1 < indexes.length && indexes[start + 1] === indexes[start] - 1) start++;
    parent.delete(indexes[start], start - end + 1);
    end = start + 1;
  }
}

/**
 * Lays rows onto a grid of original columns, each along the order it was written under: a cell takes the next columns
 * not still covered by a cell from above. Null where the rows don't fit together (bad spans, a cell past the end or
 * on a covered column, a column left empty).
 */
function layGrid(rows: { row: Row; basis: number[] }[], docmost099: boolean): Grid | null {
  const covering = new Map<number, number>(); // column → rows it stays covered, this one included
  const grid: Grid = [];
  for (const { row, basis } of rows) {
    const above = (column: number) => (covering.get(column) ?? 0) > 0;
    const cells: Grid[number]["cells"] = [];
    const taken = new Map<number, number>();
    let next = 0;
    for (const cell of row.shown) {
      const colspan = span(cell, "colspan", docmost099);
      const rowspan = span(cell, "rowspan", docmost099);
      if (!isSpan(colspan) || !isSpan(rowspan)) return null;
      while (next < basis.length && above(basis[next])) next++;
      if (next + colspan > basis.length) return null;
      const columns = basis.slice(next, next + colspan);
      if (columns.some(above)) return null;
      next += colspan;
      for (const column of columns) taken.set(column, rowspan);
      cells.push({ cell, columns });
    }
    if (!basis.every((column) => above(column) || taken.has(column))) return null;
    for (const [column, rowspan] of taken) covering.set(column, rowspan);
    for (const [column, left] of covering) covering.set(column, left - 1);
    grid.push({ row, cells });
  }
  return grid;
}

/**
 * Shows grid rows in an order of original columns: each cell at the leftmost place of its columns, which must stay
 * together, and a merged cell's widths must stay with their columns. Null where the order splits or flips a cell.
 */
function place(grid: Grid, order: number[]): { row: Row; cells: Child[] }[] | null {
  const position = new Map(order.map((column, index) => [column, index]));
  const rows: { row: Row; cells: Child[] }[] = [];
  for (const { row, cells } of grid) {
    const placed: { cell: Child; at: number }[] = [];
    for (const { cell, columns } of cells) {
      const at = columns.map((column) => position.get(column));
      if (at.some((index) => index === undefined)) return null;
      const left = Math.min(...(at as number[]));
      if (Math.max(...(at as number[])) - left + 1 !== columns.length) return null;
      const widths = attribute(cell, "colwidth");
      if (columns.length > 1 && Array.isArray(widths) && at.some((index, i) => (widths[i] ?? 0) !== (widths[index! - left] ?? 0))) return null;
      placed.push({ cell, at: left });
    }
    rows.push({ row, cells: placed.sort((a, b) => a.at - b.at).map(({ cell }) => cell) });
  }
  return rows;
}
