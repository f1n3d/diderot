// Edits of a selection that runs over several blocks, as the web editor makes them: Tiptap's and ProseMirror's own
// commands, run on that selection. What each does to several blocks was observed on the web (tools/ranges-check.ts).
import { CommandManager, isMarkActive, type ChainedCommands, type Editor, type JSONContent } from "@tiptap/core";
import type { Node as PMNode } from "@tiptap/pm/model";
import { Selection, TextSelection, type Transaction } from "@tiptap/pm/state";
import type { Kind } from "./conversions";
import { checkAttributes, unchanged } from "./guards";
import type { Cursor } from "./keys";
import { locate, offsetOf, pathOf, positionOf, type Target } from "./steps";

/**
 * Where a selection begins or ends: `offset` into the text of the block at `target` (`offsetOf`), or the block
 * as a whole without one. `expected`: the block as the app shows it; one that changed since holds another text there.
 */
export type RangeEnd = { target: Target; offset?: number | null; expected?: JSONContent | null };

export type RangeEdit =
  | { op: "delete" }
  /** Turns the mark on, or off where all of the text has it. */
  | { op: "toggleMark"; type: string }
  /** Sets the mark, or takes it away without `attrs`. */
  | { op: "setMark"; type: string; attrs?: Record<string, unknown> | null }
  | { op: "convert"; kind: Kind }
  | { op: "align"; align: string };

/** What the toolbar shows for a selection: the marks all of its text has, the alignment of all its lines, and the kinds
 * its lines can turn into. */
export type RangeState = { marks: { type: string; attrs: Record<string, unknown> }[]; align: string | null; kinds: Kind[] };

type Range = { from: number; to: number };

/** The selection's positions; undefined where one of its blocks is gone or changed, or its end comes first. */
function resolveRange(doc: PMNode, start: RangeEnd, end: RangeEnd): Range | undefined {
  const position = (at: RangeEnd, isEnd: boolean) => {
    const found = locate(doc, at.target);
    if (!found || (at.expected && !unchanged(found.node, at.expected))) return undefined;
    if (at.offset === null || at.offset === undefined) return found.pos + (isEnd ? found.node.nodeSize : 0);
    if (!found.node.isTextblock || !Number.isInteger(at.offset) || at.offset < 0) return undefined;
    const inside = positionOf(found.node.content, at.offset);
    return inside === undefined ? undefined : found.pos + 1 + inside;
  };
  const from = position(start, false), to = position(end, true);
  return from === undefined || to === undefined || from >= to ? undefined : { from, to };
}

/** The selection for commands on its text: from the first line of a block taken whole to the last line of one. */
const textSelection = (doc: PMNode, { from, to }: Range) => TextSelection.between(doc.resolve(from), doc.resolve(to));

/** Runs Tiptap's commands on `tr`, one after the other, on the selection it has. */
function run(editor: Editor, tr: Transaction, commands: (chain: ChainedCommands) => ChainedCommands) {
  commands(new CommandManager({ editor, state: editor.state }).createChain(tr)).run();
}

/** Puts the blocks the selection touches into `wrapper`, which stands where they did; false where it can't. */
function wrap(tr: Transaction, { from, to }: Range, wrapper: (blocks: PMNode[]) => PMNode): boolean {
  const range = tr.doc.resolve(from).blockRange(tr.doc.resolve(to));
  if (!range) return false;
  const blocks: PMNode[] = [];
  for (let index = range.startIndex; index < range.endIndex; index++) blocks.push(range.parent.child(index));
  let node: PMNode;
  try {
    node = wrapper(blocks);
    node.check();
  } catch {
    return false; // The wrapper can't hold them: a list's items, a callout's own kind.
  }
  if (!range.parent.canReplaceWith(range.startIndex, range.endIndex, node.type)) return false;
  tr.replaceWith(range.start, range.end, node);
  return true;
}

function convert(editor: Editor, tr: Transaction, range: Range, kind: Kind): boolean {
  const nodes = editor.schema.nodes;
  tr.setSelection(textSelection(tr.doc, range));
  switch (kind) {
    case "paragraph": run(editor, tr, (chain) => chain.setNode("paragraph")); return true;
    case "heading1": case "heading2": case "heading3":
      run(editor, tr, (chain) => chain.toggleHeading({ level: kind === "heading1" ? 1 : kind === "heading2" ? 2 : 3 }));
      return true;
    case "bulletList": run(editor, tr, (chain) => chain.toggleBulletList()); return true;
    case "orderedList": run(editor, tr, (chain) => chain.toggleOrderedList()); return true;
    case "taskList": run(editor, tr, (chain) => chain.toggleTaskList()); return true;
    // Headings become text in it.
    case "quote": run(editor, tr, (chain) => chain.setNode("paragraph").toggleBlockquote()); return true;
    case "codeBlock": run(editor, tr, (chain) => chain.toggleCodeBlock()); return true;
    case "callout": return wrapKeeping(tr, range, 1, (blocks) => nodes.callout.create({ type: "info" }, blocks));
    case "syncedBlock": {
      if (tr.doc.resolve(range.from).blockRange(tr.doc.resolve(range.to))?.depth !== 0) return false;
      return wrapKeeping(tr, range, 1, (blocks) => nodes.transclusionSource.create(null, blocks));
    }
    case "toggle": {
      const start = tr.doc.resolve(range.from).blockRange(tr.doc.resolve(range.to))?.start;
      const made = wrap(tr, range, (blocks) => nodes.details.create({ open: true }, [nodes.detailsSummary.create(), nodes.detailsContent.create(null, blocks)]));
      // Into the new toggle's empty title.
      if (made) tr.setSelection(TextSelection.create(tr.doc, start! + 2));
      return made;
    }
  }
}

/** `wrap` with the selection on the same text afterwards, `depth` levels deeper. */
function wrapKeeping(tr: Transaction, range: Range, depth: number, wrapper: (blocks: PMNode[]) => PMNode): boolean {
  const { from, to } = tr.selection;
  if (!wrap(tr, range, wrapper)) return false;
  tr.setSelection(TextSelection.create(tr.doc, from + depth, to + depth));
  return true;
}

/**
 * Makes `edit` on the selection from `start` to `end` in `tr`, whose selection is then the one to show: on the same text,
 * or the cursor where a deletion joined the two ends. False when it doesn't apply: a block at an end is gone or changed,
 * or the blocks can't become that.
 */
export function editRange(editor: Editor, tr: Transaction, start: RangeEnd, end: RangeEnd, edit: RangeEdit): boolean {
  const range = resolveRange(tr.doc, start, end);
  if (!range) return false;
  const marks = editor.schema.marks;
  switch (edit.op) {
    case "delete":
      tr.deleteRange(range.from, range.to);
      tr.setSelection(Selection.near(tr.doc.resolve(tr.mapping.map(range.from)), 1));
      return true;
    case "toggleMark":
      if (!marks[edit.type]) return false;
      tr.setSelection(textSelection(tr.doc, range));
      run(editor, tr, (chain) => chain.toggleMark(edit.type));
      return true;
    case "setMark":
      if (!marks[edit.type]) return false;
      tr.setSelection(textSelection(tr.doc, range));
      run(editor, tr, (chain) => (edit.attrs ? chain.setMark(edit.type, edit.attrs) : chain.unsetMark(edit.type)));
      return true;
    case "convert":
      return convert(editor, tr, range, edit.kind);
    case "align":
      checkAttributes(editor.schema.nodes.paragraph.create(), { textAlign: edit.align });
      tr.setSelection(textSelection(tr.doc, range));
      run(editor, tr, (chain) => chain.setTextAlign(edit.align));
      return true;
  }
}

const kinds: Kind[] = ["paragraph", "heading1", "heading2", "heading3", "bulletList", "orderedList", "taskList", "quote", "callout", "toggle", "codeBlock", "syncedBlock"];

/** `RangeState` of the selection; undefined where it is gone. */
export function rangeState(editor: Editor, start: RangeEnd, end: RangeEnd): RangeState | undefined {
  const { doc, schema } = editor.state;
  const range = resolveRange(doc, start, end);
  if (!range) return undefined;
  const selected = editor.state.apply(editor.state.tr.setSelection(textSelection(doc, range)));
  const marks = new Map<string, { type: string; attrs: Record<string, unknown> }>();
  const aligns = new Set<string>();
  doc.nodesBetween(range.from, range.to, (node) => {
    if ("textAlign" in node.attrs) aligns.add(node.attrs.textAlign ?? "left");
    for (const mark of node.marks) marks.set(JSON.stringify(mark), { type: mark.type.name, attrs: mark.attrs });
  });
  return {
    marks: [...marks.values()].filter((mark) => isMarkActive(selected, schema.marks[mark.type], mark.attrs)),
    align: aligns.size === 1 ? [...aligns][0] : null,
    // Those that change the page: "Text" in a list doesn't, nor a callout around some of a list's items.
    kinds: kinds.filter((kind) => {
      const tr = editor.state.tr;
      try {
        return convert(editor, tr, range, kind) && shape(tr.doc, doc) !== shape(doc, tr.doc);
      } catch {
        return false;
      }
    }),
  };
}

/** The document's blocks that `other` doesn't have, an edit of it or what it was before: the rest are the same objects.
 * Without their ids and alignment, which `setNode` gives anew. */
function shape(doc: PMNode, other: PMNode): string {
  const same = new Set(other.children);
  return JSON.stringify(doc.children.filter((block) => !same.has(block)),
    (key, value) => (key === "id" || key === "textAlign" || key === "indent" ? undefined : value));
}

/** Where `tr`'s selection lies in the document now, `after` mapping its positions there; null outside any text. */
export function selectionEnds(doc: PMNode, selection: Selection, after: (pos: number) => number): { from: Cursor; to: Cursor } | null {
  const cursor = (pos: number): Cursor | undefined => {
    const $pos = doc.resolve(after(pos));
    return $pos.parent.isTextblock ? { path: pathOf(doc, $pos.before()), offset: offsetOf($pos.parent.content, $pos.parentOffset) } : undefined;
  };
  const from = cursor(selection.from), to = cursor(selection.to);
  return from && to ? { from, to } : null;
}
