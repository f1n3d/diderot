// Return and Backspace in a text block, as the app's editor handles them: from the engine's document as it is when the
// key arrives, applied in one transaction (as steps, src/steps.ts), with the place for the cursor. The app built these
// edits from its copy of the page and read the engine's document for the blocks to send, and a Return's save and its
// new line went as two transactions.
//
// The rules are the app's, which follow the web where it lifts a line out of a list, quote, callout or toggle, and in
// what Backspace does at a block's start: it takes a first item's line out of its list and a quote's first line out of
// the quote, joins a line right after a list, quote or callout with their last line, turns an empty code block into a
// paragraph, removes an empty callout and an empty first line of a toggle's content, dissolves a toggle from its title
// and removes an image, a divider or another block without content right before the line (from an empty line, the first
// Backspace selects it on the web; the app marks it). Where the app differs from the web, it keeps its own: a heading
// split mid-text continues in a paragraph, a new line takes no attributes, and columns, tabs and tables that hold nothing
// go with Backspace, where the web's key does nothing. `pnpm run compare-keys` puts the rules beside Docmost's editor,
// case by case.
import type { JSONContent } from "@tiptap/core";
import { Fragment, Node as PMNode, type ResolvedPos, type Schema } from "@tiptap/pm/model";
import { EditorState } from "@tiptap/pm/state";
import { fromApp, settleMarks } from "./guards";
import { difference, rebase } from "./rebase";
import { applySteps, items, lists, locate, offsetOf, pathOf, type Step, type Target } from "./steps";

/** Where the cursor goes: the text block at `path`, `offset` into its content (`offsetOf`). */
export type Cursor = { path: number[]; offset: number };

/** The steps of one key, and the cursor afterwards. */
export type KeyEdit = { steps: Step[]; cursor: Cursor };

/**
 * What Backspace at a block's start does: joins it with the text block at `path` (the one before it, or the last line of
 * a list, quote or callout right before it), removes it (an empty line after a table or a closed toggle, a toggle's empty
 * first line, or an empty callout with its line; the app puts the cursor in the text before, which it knows), leaves the
 * list or quote (a first item's only line or a quote's first line, with its text), becomes a plain paragraph (an empty
 * code block, a toggle's title, whose toggle goes, or a line of columns, tabs or a table that hold nothing, in their
 * place), removes the block without content at `path` right before it (an image, a divider, a formula …), selects that
 * block from an empty line, or nothing.
 */
export type BackspacePlan =
  | { kind: "join"; path: number[] }
  | { kind: "remove" }
  | { kind: "leave" }
  | { kind: "plain" }
  | { kind: "removeBefore"; path: number[] }
  | { kind: "select"; path: number[] }
  | { kind: "none" };

/** Text blocks the app edits as text, which Backspace joins (`DocumentModel.editableTextTypes`). */
const joinable = new Set(["paragraph", "heading", "detailsSummary"]);
const paragraph: JSONContent = { type: "paragraph" };
/** A new list item of `type` with `line`: a task starts open. */
const newItem = (type: string, line: JSONContent): JSONContent => ({ type, ...(type === "taskItem" ? { attrs: { checked: false } } : {}), content: [line] });

/** The levels from what holds a line of columns, tabs or a table (a column, a tab's panel, a cell) up to the block. */
const levelsToBox: Record<string, number> = { column: 1, tabPanel: 2, tableCell: 2, tableHeader: 2 };

/**
 * The position of the columns, tabs or table around the line right after `$line`, if they hold nothing but that line and
 * empty ones: no key got rid of them.
 */
function emptyBoxAround($line: ResolvedPos): number | undefined {
  const levels = levelsToBox[$line.parent.type.name];
  if (!levels) return undefined;
  const depth = $line.depth - levels;
  return holdsNothing($line.node(depth), $line.nodeAfter) ? $line.before(depth) : undefined;
}

/**
 * Whether `block` holds nothing but empty lines, `line` aside, whose text the caller knows better: no text, no block
 * without content (an image, a divider …) and no synced block, which other pages may show. A tab's name counts once it
 * isn't the one it began with ("Tab 1").
 */
function holdsNothing(block: PMNode, line?: PMNode | null): boolean {
  let nothing = true;
  block.descendants((node) => {
    if (node === line || !nothing) return false;
    if (node.type.name === "tabLabel") nothing = /^(Tab \d+)?$/.test(node.textContent);
    else if (node.isAtom || node.type.name === "transclusionSource") nothing = false;
    return node.type.name !== "tabLabel";
  });
  return nothing;
}

/**
 * The app's line `json` as the engine holds it by now: the app's input (`base` → `json`) applied onto what a
 * collaborator changed since (`rebase`). The app's copy lags behind their typing, so a key decided on it alone dropped
 * their words: a line the app has empty may hold them, and its text goes into the line before on Backspace. Undefined
 * when both changed the same text, which line the user meant then can't be told: the key is refused. Without `base`,
 * the app's line.
 */
function lineNow(schema: Schema, node: PMNode, json: JSONContent, base?: JSONContent | null): PMNode | undefined {
  const line = fromApp(schema, json);
  if (!base) return line;
  const now = settleMarks(node), from = fromApp(schema, base);
  return now.eq(from) ? line : rebase(now, from, line);
}

/**
 * Whether a collaborator changed the line (`base` → `node`) at or after the cursor, where Return splits it: the text
 * after the cursor goes on in the new line as the app has it (`after`), so their change there would be lost or end up
 * before it. `before` and `after` are the app's line on both sides of the cursor.
 */
function changedAfterCursor(schema: Schema, node: PMNode, base: PMNode, before: PMNode, after: JSONContent[]): boolean {
  const theirs = difference(base.content, settleMarks(node).content);
  if (!theirs) return false;
  const cursor = before.content.size;
  const mine = difference(base.content, before.content.append(Fragment.fromArray(after.map((item) => fromApp(schema, item)))));
  // The cursor in the line the app's input began from; within the app's own change, at its start.
  const cursorInBase = !mine || mine.start >= cursor ? cursor : mine.endB <= cursor ? cursor - (mine.endB - mine.endA) : mine.start;
  return theirs.endA > cursorInBase || theirs.start >= cursorInBase;
}

/**
 * Return in the text block at `target`: it keeps `json`, its text before the cursor (with `base`, the block the app's
 * input started from, as a save), and the text after the cursor (`after`, inline content) continues in a new line:
 * - a toggle's title stays whole, and an empty line starts its content (open) or follows it (closed);
 * - an empty line leaves a quote or callout, a toggle as its last line, or an item as its last line below the first;
 * - in a nested list, an empty line ending its last item goes a level up, as an item of the list around it
 *   (`toOuterList`);
 * - an empty item that holds only that line leaves the list;
 * - an item's line continues in a new item after it;
 * - any other line in a new paragraph after it.
 * With `lifts` false, an empty line leaves nothing: a pasted one with more lines after it (`enterLinesEdit`).
 * Decided on the line as the engine holds it by now (`lineNow`): one a collaborator typed into since doesn't count as
 * empty. Undefined when the block is gone or another type, or when a collaborator changed the line where the app's
 * input did, or after the cursor, whose text goes on in the new line as the app has it.
 */
export function enterEdit(schema: Schema, doc: PMNode, target: Target, json: JSONContent, after: JSONContent[],
  base?: JSONContent | null, lifts = true): KeyEdit | undefined {
  const found = locate(doc, target);
  if (!found || found.node.type.name !== json.type) return undefined;
  const now = lineNow(schema, found.node, json, base);
  if (!now) return undefined;
  const before = fromApp(schema, json);
  const path = pathOf(doc, found.pos);
  const $pos = doc.resolve(found.pos);
  const parent = $pos.parent, index = $pos.index();
  // A toggle's title keeps all its text, saved on its base as typing is: a change after the cursor stays there.
  const inTitle = found.node.type.name === "detailsSummary" && parent.type.name === "details";
  if (base && !inTitle && changedAfterCursor(schema, found.node, fromApp(schema, base), before, after)) return undefined;
  const save: Step = { op: "replace", target, json: [json], base };
  const line = (content: JSONContent[]): JSONContent => (content.length ? { type: "paragraph", content } : paragraph);

  if (inTitle) {
    const detailsPath = path.slice(0, -1);
    const title = before.type.create(before.attrs, before.content.append(Fragment.fromArray(after.map((node) => fromApp(schema, node)))), before.marks);
    const steps: Step[] = [{ ...save, json: [title.toJSON()] }];
    const content = parent.childCount > 1 ? parent.child(1) : undefined;
    if (parent.attrs.open === true && content) {
      const contentPath = [...detailsPath, 1];
      steps.push(content.childCount === 0
        ? { op: "replace", target: { path: contentPath, type: content.type.name }, json: [{ type: content.type.name, content: [paragraph] }] }
        : { op: "insert", target: { path: [...contentPath, 0], type: content.child(0).type.name }, json: [paragraph], position: "before" });
      return { steps, cursor: { path: [...contentPath, 0], offset: 0 } };
    }
    steps.push({ op: "insert", target: { path: detailsPath, type: parent.type.name }, json: [paragraph], position: "after" });
    return { steps, cursor: { path: next(detailsPath), offset: 0 } };
  }

  if (lifts && now.content.size === 0 && after.length === 0 && path.length >= 2) {
    const last = index === parent.childCount - 1;
    const container = parent.type.name;
    let lifted: KeyEdit | undefined;
    if (container === "blockquote" || container === "callout") lifted = lift(doc, path, 1, false, paragraph);
    else if (container === "detailsContent" && last && parent.childCount > 1) lifted = lift(doc, path, 2, false, paragraph);
    // An item's last line: up a level in a nested list, out of the list otherwise, with the item if it holds only the line.
    else if (items.has(container) && last) lifted = toOuterList(doc, path) ?? lift(doc, path, 2, index === 0, paragraph);
    if (lifted) return lifted;
  }

  if (items.has(parent.type.name)) {
    const itemPath = path.slice(0, -1);
    return {
      steps: [save, { op: "insert", target: { path: itemPath, type: parent.type.name }, json: [newItem(parent.type.name, line(after))], position: "after" }],
      cursor: { path: [...next(itemPath), 0], offset: 0 },
    };
  }
  return {
    steps: [save, { op: "insert", target: { path, type: found.node.type.name }, json: [line(after)], position: "after" }],
    cursor: { path: next(path), offset: 0 },
  };
}

/**
 * Return after each of several lines at once (text with line breaks pasted or dictated): the block at `target` keeps
 * `json`, its text up to the first break (with `base` as in `enterEdit`), and each of `lines`, a line's inline content
 * (the last with the text that was after the cursor), goes where Return puts it, as `enterEdit` would key by key. In one
 * transaction: key by key, 100 lines took seconds and the editor jumped from line to line. A toggle's title keeps its
 * first line and the others go where Return in the title goes, into its content (open) or after it; key by key they all
 * ran together in the title. The cursor ends in the last line. Undefined when the block is gone or a line doesn't fit.
 */
export function enterLinesEdit(schema: Schema, doc: PMNode, target: Target, json: JSONContent, lines: JSONContent[][],
  base?: JSONContent | null): KeyEdit | undefined {
  const tr = EditorState.create({ doc }).tr;
  const steps: Step[] = [];
  let cursor: Cursor | undefined;
  /** Adds an edit's steps, applied to `tr` so the next one is built from the document they leave. */
  const add = (edit: KeyEdit | undefined) => {
    if (!edit || !applySteps(tr, edit.steps)) return false;
    steps.push(...edit.steps);
    cursor = edit.cursor;
    return true;
  };
  let current = target, keep = json, pending = lines;
  if (locate(doc, target)?.node.type.name === "detailsSummary") {
    // Return in the title opens an empty line where its text goes on; the first of the other lines fills it.
    if (!add(enterEdit(schema, doc, target, json, [], base)) || !cursor || pending.length === 0) return undefined;
    current = { path: cursor.path, type: "paragraph" };
    keep = { type: "paragraph", ...(pending[0].length ? { content: pending[0] } : {}) };
    pending = pending.slice(1);
    if (pending.length === 0 && !add({ steps: [{ op: "replace", target: current, json: [keep] }], cursor })) return undefined;
    base = undefined;
  }
  for (const [index, after] of pending.entries()) {
    // Only the last break can leave a list or quote: key by key, the text after an empty line went on in the new line.
    const last = index === pending.length - 1;
    if (!add(enterEdit(schema, tr.doc, current, keep, after, index === 0 ? base : undefined, last)) || !cursor) return undefined;
    const line = locate(tr.doc, { path: cursor.path });
    if (!line) return undefined;
    current = { path: cursor.path, type: line.node.type.name };
    keep = line.node.toJSON();
  }
  return cursor ? { steps, cursor } : undefined;
}

/**
 * What Backspace at the start of the block at `target` does, empty or not (`BackspacePlan`); undefined when it's gone.
 * `marked`: the block the Backspace before marked from the empty line (`select`), which goes now if it is still the one
 * right before it.
 */
export function backspacePlan(doc: PMNode, target: Target, empty: boolean, marked?: number[] | null): BackspacePlan | undefined {
  const found = locate(doc, target);
  if (!found) return undefined;
  // An empty code block becomes a paragraph, as on the web; Backspace had no way to get rid of one. With code, the key
  // is the text view's, which has nothing to delete there.
  if (found.node.type.name === "codeBlock") return { kind: empty ? "plain" : "none" };
  // A toggle's title dissolves the toggle, as on the web (Docmost's `unsetDetails`): the title goes on as a paragraph,
  // and the content follows it. The key did nothing there, and a toggle could only be deleted whole.
  if (found.node.type.name === "detailsSummary") return { kind: "plain" };
  const path = pathOf(doc, found.pos);
  const $pos = doc.resolve(found.pos);
  const parent = $pos.parent, index = $pos.index();
  let previousPath: number[], sibling = false;
  if (items.has(parent.type.name) && index === 0) {
    // An item's first line joins the previous item's last block. With further blocks, the item would go with them, or
    // they would stay without the line an item starts with.
    if (parent.childCount !== 1) return { kind: "none" };
    const itemPath = path.slice(0, -1);
    const previousItem = itemPath[itemPath.length - 1] > 0 ? $pos.node(-1).child(itemPath[itemPath.length - 1] - 1) : undefined;
    // A first item leaves the list, with its text, as on the web: with text the key did nothing, and a checkbox or a
    // bullet could only go through the block type.
    if (!previousItem || previousItem.childCount === 0) return { kind: "leave" };
    previousPath = [...previous(itemPath), previousItem.childCount - 1];
  } else {
    if (index === 0) {
      // A quote's first line leaves the quote, as on the web (ProseMirror lifts it), and an empty callout goes whole, as
      // Docmost's Backspace has it: a callout keeps the key otherwise.
      if (parent.type.name === "blockquote") return { kind: "leave" };
      if (parent.type.name === "callout" && parent.childCount === 1 && empty) return { kind: "remove" };
      // A toggle's empty first line goes, as on the web, the cursor into its title: from there the toggle goes.
      if (parent.type.name === "detailsContent" && empty) return { kind: "remove" };
      return { kind: empty && emptyBoxAround($pos) !== undefined ? "plain" : "none" };
    }
    const inside = lastLineIn(doc, previous(path), $pos);
    previousPath = inside ?? previous(path);
    sibling = !inside;
  }
  const before = nodeAt(doc, previousPath);
  if (joinable.has(before?.type.name ?? "")) return { kind: "join", path: previousPath };
  // A block without content right before the line, in the same parent (an image, a divider, a formula, an attachment …):
  // the web removes it from a line with text (ProseMirror's `joinBackward`); from an empty line it takes the line away and
  // selects the block, which the next Backspace removes. The app has no selected block, and the keyboard goes with the
  // line: the line stays and the app marks the block, which the next Backspace names (`marked`).
  if (sibling && before?.isAtom) {
    const isMarked = marked?.length === previousPath.length && marked.every((index, depth) => index === previousPath[depth]);
    return empty && !isMarked ? { kind: "select", path: previousPath } : { kind: "removeBefore", path: previousPath };
  }
  return { kind: empty ? "remove" : "none" };
}

/**
 * Backspace at the start of the text block at `target`, which holds `json` by now (its input goes with it): joins it with
 * the text block before, removes it, leaves the list, turns from an empty code block into a paragraph, or removes the
 * block without content before it (`backspacePlan`, with `marked` as there). Decided and joined with the line as
 * the engine holds it (`lineNow`, from `base`): a collaborator's words in it go along, and a line or code block they
 * typed into isn't removed or turned. Null when it does nothing there (also where it would select the block before),
 * undefined when the block is gone or another type, or both changed the same text. The cursor goes where the texts meet,
 * into the line that leaves the list, into the new paragraph, or stays at the start of the line whose block before went;
 * after a removal (cursor null) the app puts it into the text before.
 */
export function backspaceEdit(schema: Schema, doc: PMNode, target: Target, json: JSONContent, base?: JSONContent | null, marked?: number[] | null):
  { edit: { steps: Step[]; cursor: Cursor | null }; plan: BackspacePlan } | null | undefined {
  const found = locate(doc, target);
  if (!found || found.node.type.name !== json.type) return undefined;
  const typed = lineNow(schema, found.node, json, base);
  if (!typed) return undefined;
  const plan = backspacePlan(doc, target, typed.content.size === 0, marked);
  if (!plan || plan.kind === "none" || plan.kind === "select") return null;
  const path = pathOf(doc, found.pos);
  const $pos = doc.resolve(found.pos);
  if (plan.kind === "removeBefore") {
    // The line stays, with what was typed, and moves up into the place of the block that goes.
    const before = nodeAt(doc, plan.path)!;
    const steps: Step[] = typed.eq(found.node) ? [] : [{ op: "replace", target: { path, type: found.node.type.name }, json: [typed.toJSON()] }];
    steps.push({ op: "delete", target: { path: plan.path, type: before.type.name } });
    return { edit: { steps, cursor: { path: plan.path, offset: 0 } }, plan };
  }
  if (plan.kind === "plain") {
    if (found.node.type.name !== "detailsSummary") {
      // The code block's place, or that of the columns, tabs or table around the line, takes an empty line.
      const box = found.node.type.name === "codeBlock" ? undefined : emptyBoxAround($pos);
      const node = box === undefined ? found.node : doc.nodeAt(box)!, place = box === undefined ? path : pathOf(doc, box);
      return { edit: { steps: [{ op: "replace", target: { path: place, type: node.type.name }, json: [paragraph] }], cursor: { path: place, offset: 0 } }, plan };
    }
    // The toggle's place takes its title as a paragraph, with what was typed, and its content's blocks after it; of a
    // toggle that holds nothing, only the line with the cursor is left.
    const toggle = $pos.parent, togglePath = path.slice(0, -1);
    const blocks = typed.content.size === 0 && holdsNothing(toggle, found.node) ? [paragraph] : dissolvedToggle(schema, toggle, typed.content);
    return { edit: { steps: [{ op: "replace", target: { path: togglePath, type: toggle.type.name }, json: blocks }], cursor: { path: togglePath, offset: 0 } }, plan };
  }
  if (plan.kind === "leave") {
    // The line goes along as it is, with what was typed; an empty one as a new paragraph, as Return leaves a list. An
    // item goes with its only line; a quote's first line goes alone.
    const item = items.has($pos.parent.type.name);
    const lifted = lift(doc, path, item ? 2 : 1, item, typed.content.size === 0 ? paragraph : typed.toJSON());
    return lifted ? { edit: lifted, plan } : null;
  }
  // The block, or what holds only it: its item, or the empty callout.
  const whole = $pos.parent.childCount === 1 && (items.has($pos.parent.type.name) || $pos.parent.type.name === "callout");
  const removal: Step = whole
    ? { op: "delete", target: { path: path.slice(0, -1), type: $pos.parent.type.name } }
    : { op: "delete", target: { path, type: found.node.type.name } };
  if (plan.kind === "remove") return { edit: { steps: [removal], cursor: null }, plan };
  const into = nodeAt(doc, plan.path)!;
  const joined = into.type.create(into.attrs, into.content.append(typed.content), into.marks);
  return {
    edit: { steps: [{ op: "replace", target: { path: plan.path, type: into.type.name }, json: [joined.toJSON()] }, removal], cursor: { path: plan.path, offset: offsetOf(into.content) } },
    plan,
  };
}

/**
 * What takes a dissolved toggle's place, as the web's `unsetDetails` makes it: its title, `title` (the text it holds by
 * now), as a paragraph, and its content's blocks after it. Backspace at the title's start and ⌘⌥D dissolve a toggle.
 */
export function dissolvedToggle(schema: Schema, toggle: PMNode, title: Fragment): JSONContent[] {
  const blocks: JSONContent[] = [schema.nodes.paragraph.create(null, title).toJSON()];
  if (toggle.childCount > 1) toggle.child(1).forEach((block) => blocks.push(block.toJSON()));
  return blocks;
}

/**
 * A heading for an item's only line: the line leaves the list as `json`, as on the web. The cursor goes to its end.
 * Undefined when the block is gone or not an item's only block.
 */
export function liftLineEdit(schema: Schema, doc: PMNode, target: Target, json: JSONContent): KeyEdit | undefined {
  const found = locate(doc, target);
  if (!found) return undefined;
  const $pos = doc.resolve(found.pos);
  if (!items.has($pos.parent.type.name) || $pos.parent.childCount !== 1) return undefined;
  const lifted = lift(doc, pathOf(doc, found.pos), 2, true, json);
  return lifted && { ...lifted, cursor: { ...lifted.cursor, offset: offsetOf(PMNode.fromJSON(schema, json).content) } };
}

/**
 * Puts `replacement` where the web lifts the line at `line` out of the list, quote, callout or toggle `levels` above it.
 * A child that goes (an item, a quote's line) is replaced before the container if it's the first, else after; one that
 * stays (an item keeping its first line, a toggle's content) gets it after itself. In between, the container is split
 * after the child. The line goes, with its item if `withItem` (the item holds only it), and with the container if nothing
 * else is left in it. The cursor goes to the replacement's start.
 */
function lift(doc: PMNode, line: number[], levels: number, withItem: boolean, replacement: JSONContent): KeyEdit | undefined {
  if (line.length <= levels) return undefined;
  const containerPath = line.slice(0, -levels), removing = withItem ? line.slice(0, -1) : line;
  const container = nodeAt(doc, containerPath), gone = nodeAt(doc, removing);
  if (!container || !gone || (withItem && gone.childCount !== 1)) return undefined;
  const index = line[containerPath.length], count = container.childCount;
  const replacesChild = removing.length === containerPath.length + 1;
  const steps: Step[] = [];
  if (index < count - 1 && (index > 0 || !replacesChild)) {
    steps.push({ op: "split", target: { path: [...containerPath, index], type: container.child(index).type.name } });
  }
  const before = replacesChild && index === 0 && count > 1;
  steps.push({ op: "insert", target: { path: containerPath, type: container.type.name }, json: [replacement], position: before ? "before" : "after" });
  let cursorPath = containerPath, containerNow = containerPath;
  if (before) containerNow = next(containerPath);
  else cursorPath = next(containerPath);
  if (replacesChild && count === 1) {
    // Its only child: the container goes, and the replacement takes its place.
    steps.push({ op: "delete", target: { path: containerNow, type: container.type.name } });
    cursorPath = containerPath;
  } else {
    steps.push({ op: "delete", target: { path: [...containerNow, ...removing.slice(containerPath.length)], type: gone.type.name } });
  }
  return { steps, cursor: { path: cursorPath, offset: 0 } };
}

/**
 * Return in the empty line at `line`, the last block of a nested list's last item, as on the web (Tiptap's
 * `splitListItem`): the line goes a level up, as a new item right after the item that holds the list, and the item and
 * the list it leaves empty go. The cursor goes to the new item. Undefined where the list sits in an item of another kind
 * (the web, too, makes the line one of that item's) and where blocks follow the list in its item (the web's split
 * scrambles the item there): Return makes the line one of the item's then, as before.
 */
function toOuterList(doc: PMNode, line: number[]): KeyEdit | undefined {
  const itemPath = line.slice(0, -1), listPath = line.slice(0, -2), outerPath = line.slice(0, -3);
  const item = nodeAt(doc, itemPath), list = nodeAt(doc, listPath), outer = nodeAt(doc, outerPath);
  if (!item || !list || !outer || !items.has(item.type.name) || outer.type !== item.type) return undefined;
  const at = (path: number[]) => path[path.length - 1];
  if (at(line) !== item.childCount - 1 || at(itemPath) !== list.childCount - 1 || at(listPath) !== outer.childCount - 1) return undefined;
  const gone = item.childCount > 1 ? { path: line, type: nodeAt(doc, line)!.type.name }
    : list.childCount > 1 ? { path: itemPath, type: item.type.name } : { path: listPath, type: list.type.name };
  return {
    // The new item goes after the one holding the list first, so the paths inside that one stay as they are.
    steps: [{ op: "insert", target: { path: outerPath, type: outer.type.name }, json: [newItem(item.type.name, paragraph)], position: "after" },
      { op: "delete", target: gone }],
    cursor: { path: [...next(outerPath), 0], offset: 0 },
  };
}

/**
 * The last line of the list, quote or callout at `before`, which Backspace at the start of the line right after it (at
 * `$line`) joins, as on the web: a list's last line (its last item's last block, through nested lists) unless the line is
 * in an item of that list's kind (Tiptap's list keymap), a quote's last block unless the line's own parent is a quote
 * (Tiptap's quote, which lifts the line out of it there), a callout's last block on the page's top level only (Docmost's
 * callout). Only where that block is a text line Backspace joins; undefined otherwise.
 */
function lastLineIn(doc: PMNode, before: number[], $line: ResolvedPos): number[] | undefined {
  let node = nodeAt(doc, before), path = before;
  if (!node) return undefined;
  if (lists.has(node.type.name)) {
    // In an item of the list's kind, at any depth, the web moves the line into the list instead (not yet the app's).
    const kind = node.firstChild?.type;
    for (let depth = $line.depth; depth > 0; depth--) if ($line.node(depth).type === kind) return undefined;
    while (node && lists.has(node.type.name)) {
      const item: PMNode | null = node.lastChild;
      if (!item?.lastChild) return undefined;
      path = [...path, node.childCount - 1, item.childCount - 1];
      node = item.lastChild;
    }
  } else if ((node.type.name === "blockquote" && $line.parent.type.name !== "blockquote") || (node.type.name === "callout" && $line.depth === 0)) {
    path = [...path, node.childCount - 1];
    node = node.lastChild ?? undefined;
  } else {
    return undefined;
  }
  return node && joinable.has(node.type.name) ? path : undefined;
}

function nodeAt(doc: PMNode, path: number[]): PMNode | undefined {
  let node: PMNode | undefined = doc;
  for (const index of path) node = node && index >= 0 && index < node.childCount ? node.child(index) : undefined;
  return node;
}

const next = (path: number[]) => [...path.slice(0, -1), path[path.length - 1] + 1];
const previous = (path: number[]) => [...path.slice(0, -1), path[path.length - 1] - 1];
