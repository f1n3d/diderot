// Guards that keep a page's content intact: the engine takes no block from the app that the schema can't hold, replaces
// no block that changed since the app built its replacement, and edits no page that binding its editor would change.
import type { JSONContent } from "@tiptap/core";
import { Mark, Node as PMNode, type Schema } from "@tiptap/pm/model";
import { initProseMirrorDoc } from "@tiptap/y-tiptap";
import * as Y from "yjs";
import { cellKey, installChildOrder } from "./order";

/**
 * Throws when a block from the app doesn't fit the schema at some level: inserting it checks only the content of its
 * new parent. Applied, such a block would show as saved, and the next web client to open the page would delete it for
 * everyone (y-tiptap removes what it can't create).
 */
export function checkBlocks(nodes: readonly PMNode[]) {
  for (const node of nodes) {
    try {
      node.check();
    } catch (error) {
      // ProseMirror's message quotes page text, and engine errors go to the app's log: only the type names.
      const inner = /for node (\w+)/.exec(String(error))?.[1];
      throw new Error(`invalid ${node.type.name}${inner && inner !== node.type.name ? ` (${inner})` : ""}`);
    }
  }
}

/**
 * `node` with only marks that can stand together, as ProseMirror's own commands leave them: inline code alone, and of
 * two marks of one type the later. The app's editor holds others next to each other (a line with inline code made bold):
 * `checkBlocks` refused the whole line, and all that was typed in it from then on was lost.
 */
export function settleMarks(node: PMNode): PMNode {
  const marks = node.marks.reduce((set, mark) => mark.addToSet(set), Mark.none);
  if (node.isText) return node.mark(marks);
  const content: PMNode[] = [];
  node.forEach((child) => content.push(settleMarks(child)));
  return node.type.create(node.attrs, content, marks);
}

/** A block from the app's JSON, its marks settled (`settleMarks`). Throws for a type the schema doesn't know. */
export function fromApp(schema: Schema, json: JSONContent): PMNode {
  return settleMarks(PMNode.fromJSON(schema, json));
}

/** The web's column layouts (Docmost's `ColumnsLayout`) and how many columns each is for: the web counts by the name. */
const columnLayouts: Record<string, number> = {
  two_equal: 2, two_left_sidebar: 2, two_right_sidebar: 2,
  three_equal: 3, three_left_wide: 3, three_right_wide: 3, three_with_sidebars: 3,
  four_equal: 4, five_equal: 5,
};
const oneOf = (...values: string[]) => (value: unknown) => typeof value === "string" && values.includes(value);
const isBoolean = (value: unknown) => typeof value === "boolean";
/** TipTap's TextAlign on paragraphs and headings; null is the web's "unset". */
const isAlignment = (value: unknown) => value === null || oneOf("left", "center", "right", "justify")(value);
const graphemes = new Intl.Segmenter(undefined, { granularity: "grapheme" });
/** One emoji: one user-perceived character (also one of several code points, 👍🏽 or 👨‍👩‍👧‍👦) drawn as a picture. */
const isEmoji = (value: unknown) =>
  typeof value === "string" && value.length <= 32 && [...graphemes.segment(value)].length === 1
  && /\p{Extended_Pictographic}|\p{Emoji_Presentation}|\uFE0F/u.test(value);
/** Docmost's Indent: whole steps from 0 to 8, as its commands clamp them. */
const isIndent = (value: unknown) => Number.isInteger(value) && (value as number) >= 0 && (value as number) <= 8;
/** The web's image, video and diagram menus: alignment and alt text (none once emptied). */
const mediaMenu = { align: oneOf("left", "center", "right"), alt: (value: unknown) => value === null || (typeof value === "string" && value !== "") };

/**
 * The attributes the app sets with `setAttributes`, and the values each takes, as on the web. The schema types none
 * (validators there would make y-tiptap drop web content that fails them), so a wrong value from the app, such as
 * `indent: "x"`, was stored as it came and shown wrongly on every client.
 */
const settable: Record<string, Record<string, (value: unknown, node: PMNode) => boolean>> = {
  // The emoji from the web's callout menu, or null without one (Docmost's `updateCalloutIcon`).
  callout: { type: oneOf("default", "info", "note", "success", "warning", "danger"), icon: (value) => value === null || isEmoji(value) },
  codeBlock: { language: (value) => value === null || (typeof value === "string" && value !== "") },
  columns: { layout: (value, node) => typeof value === "string" && Object.hasOwn(columnLayouts, value) && columnLayouts[value] === node.childCount },
  details: { open: isBoolean },
  drawio: mediaMenu,
  embed: { src: (value) => typeof value === "string" && /^https?:\/\//i.test(value) },
  excalidraw: mediaMenu,
  heading: { textAlign: isAlignment, indent: isIndent },
  // The image's menu also replaces the picture: "Replace" puts the upload's file in the image without the old picture's alt
  // text, height and aspect ratio (the app's `replaceImage`).
  image: {
    ...mediaMenu,
    src: (value) => typeof value === "string" && value.startsWith("/api/files/"),
    attachmentId: (value) => typeof value === "string" && value !== "",
    size: (value) => value === null || (Number.isInteger(value) && (value as number) >= 0),
    height: (value) => value === null,
    aspectRatio: (value) => value === null,
  },
  mathBlock: { text: (value) => typeof value === "string" },
  paragraph: { textAlign: isAlignment, indent: isIndent },
  subpages: { sortBy: oneOf("default", "title-asc", "recent") },
  taskItem: { checked: isBoolean },
  video: mediaMenu,
};

/** Throws for an attribute `setAttributes` doesn't set on the block's type, or a value it doesn't take (`settable`). */
export function checkAttributes(node: PMNode, attrs: Record<string, unknown>) {
  const rules = Object.hasOwn(settable, node.type.name) ? settable[node.type.name] : {};
  for (const [name, value] of Object.entries(attrs)) {
    // Not the value: a formula's or a link's can quote page content, and engine errors go to the app's log.
    if (!Object.hasOwn(rules, name) || !rules[name](value, node)) throw new Error(`invalid ${node.type.name}.${name}`);
  }
}

/**
 * Whether `current` is still the block the app read as `expected` (from the engine's own document, so a block nobody
 * touched comes back equal). A structural edit replaces the whole block: built from an older state, it would undo what a
 * collaborator typed since, without notice. Unreadable JSON counts as changed.
 */
export function unchanged(current: PMNode, expected: JSONContent): boolean {
  try {
    return current.eq(PMNode.fromJSON(current.type.schema, expected));
  } catch {
    return false;
  }
}

/**
 * Whether binding an editor to the page's Yjs document would change it. The binding's first render deletes whatever the
 * schema can't hold (unknown types or marks, content a newer Docmost allows in more places) and syncs that to the
 * server, so it runs on a copy here: of the content only, which is all the binding reads. A copy of the whole state
 * took the page's history along, on a page edited for long most of its state; it cost as much as the sync itself on
 * every open, on the UI tests' page (6,718 clients) half a second in Node and more in the app. With `childOrder` the
 * binding will read Docmost 0.98.1's order of table columns and footnotes (src/order.ts), and so does the copy, with
 * each cell named as in the page.
 */
export function bindingChanges(ydoc: Y.Doc, schema: Schema, childOrder = false): boolean {
  // No client writes hooks. y-tiptap 3.3 binds one inside a block without a word and drops it with the block's next
  // edit (3.0 threw there, as it still does at the top level), so the copy below wouldn't show it.
  if (holdsHook(ydoc.getXmlFragment("default"))) return true;
  let changed = false;
  try {
    const originals = new Map<Y.XmlElement, Y.XmlElement>();
    const copy = copyContent(ydoc.getXmlFragment("default"), originals);
    // As before 0.99 too: how spans and orders that make no sense are read drops no content.
    if (childOrder) installChildOrder(copy, false, (cell) => cellKey(originals.get(cell) ?? cell));
    copy.on("update", () => (changed = true));
    const { doc } = initProseMirrorDoc(copy.getXmlFragment("default"), schema);
    // Binding also fits the top level into the schema's order and drops what doesn't fit.
    if (doc.childCount > 0 && !doc.type.validContent(doc.content)) changed = true;
  } catch {
    changed = true; // Unreadable content (malformed Yjs) would make binding throw too.
  }
  return changed;
}

type XmlContent = Y.XmlElement | Y.XmlText | Y.XmlHook;

const holdsHook = (type: Y.XmlFragment | Y.XmlElement): boolean =>
  type.toArray().some((child) => child instanceof Y.XmlHook || (child instanceof Y.XmlElement && holdsHook(child)));

/**
 * A document of its own with what `fragment` holds now: blocks, their attributes, and text with its formatting. The
 * copy then takes another client id, so its content is another client's, as the page's is to the binding (Yjs gives a
 * client a new id when content from elsewhere carries its own): y-tiptap joins neighboring texts the reading client
 * wrote itself (its fix for duplicated characters), which would count as a change on the copy. Copied into a second
 * document instead, a page without history (all content) took longer than the copy of the whole state had.
 * `originals` gets each copied element's original.
 */
function copyContent(fragment: Y.XmlFragment, originals: Map<Y.XmlElement, Y.XmlElement>): Y.Doc {
  const copy = new Y.Doc();
  // `insert` takes hooks as well; Yjs types it for elements and text only.
  copy.getXmlFragment("default").insert(0, fragment.toArray().map((type) => copyType(type, originals)) as (Y.XmlElement | Y.XmlText)[]);
  copy.clientID ^= 1;
  return copy;
}

function copyType(type: XmlContent, originals: Map<Y.XmlElement, Y.XmlElement>): XmlContent {
  if (type instanceof Y.XmlElement) {
    const element = new Y.XmlElement(type.nodeName);
    originals.set(element, type);
    // Any JSON value, as y-tiptap writes them; Yjs types attributes as strings unless told otherwise.
    for (const [key, value] of Object.entries(type.getAttributes())) element.setAttribute(key, copyValue(value) as string);
    element.insert(0, type.toArray().map((child) => copyType(child, originals)) as (Y.XmlElement | Y.XmlText)[]);
    return element;
  }
  if (type instanceof Y.XmlText) {
    const text = new Y.XmlText();
    text.applyDelta(type.toDelta().map((op: { insert?: unknown }) => ({ ...op, insert: copyValue(op.insert) })));
    return text;
  }
  return type.clone();
}

/**
 * A shared type or a subdocument can be in one document only. y-tiptap writes neither into attributes or text, but
 * other clients might; the binding passes them on as they are, so a stand-in with the same guid does.
 */
const copyValue = (value: unknown) =>
  value instanceof Y.AbstractType ? value.clone() : value instanceof Y.Doc ? new Y.Doc({ guid: value.guid }) : value;
