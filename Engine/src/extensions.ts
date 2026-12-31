// Docmost's own node and mark types and the changes its web editor makes to documents on its own, as TipTap
// extensions. Written from FORMAT.md and spec/, on TipTap's MIT extensions; `pnpm run check` compares them with
// Docmost's editor. The engine's editor is never shown, so nodes render as plain elements.
import { Extension, Mark, Node, mergeAttributes, type Attribute, type Attributes, type JSONContent, type NodeConfig } from "@tiptap/core";
import { Plugin, PluginKey, type EditorState, type Transaction } from "@tiptap/pm/state";
import { Fragment, type Node as PMNode, type Slice } from "@tiptap/pm/model";
import { ReplaceAroundStep, ReplaceStep, canJoin } from "@tiptap/pm/transform";
import { TableMap } from "@tiptap/pm/tables";
import { isChangeOrigin } from "@tiptap/extension-collaboration";
import { CodeBlock as TiptapCodeBlock } from "@tiptap/extension-code-block";
import { Highlight as TiptapHighlight } from "@tiptap/extension-highlight";
import { Link as TiptapLink } from "@tiptap/extension-link";
import { Table as TiptapTable, TableCell as TiptapTableCell, TableHeader as TiptapTableHeader } from "@tiptap/extension-table";
import { customAlphabet } from "nanoid";

/** New block ids: 12 random lowercase letters. */
export const newBlockId = customAlphabet("abcdefghijklmnopqrstuvwxyz", 12);

/**
 * The nodes UniqueID gives an id (`attrs.id`), as Docmost's editor does since 0.98.1, which added section anchors and
 * the diagrams.
 */
export const uniqueIdTypes = ["heading", "paragraph", "transclusionSource", "sectionAnchor", "drawio", "excalidraw"];
/** Up to Docmost 0.98.0: an id on a diagram would be a change to the page of the engine's own, on every open. */
export const olderUniqueIdTypes = ["heading", "paragraph", "transclusionSource"];

/** Attributes given as a whole spec rather than as a default value (`required`, `string`). */
const attributeSpecs = new WeakSet<Partial<Attribute>>();
function attributeSpec(spec: Partial<Attribute>) {
  attributeSpecs.add(spec);
  return spec;
}

const required = attributeSpec({ isRequired: true });
/** A string attribute with its default; ProseMirror refuses other values (the attribute's `validate`). */
const string = (value: string) => attributeSpec({ default: value, validate: "string" });
/** A string attribute without a value by default; ProseMirror refuses others. */
const optionalString = attributeSpec({ default: null, validate: "string|null" });
/** A boolean attribute with its default; ProseMirror refuses other values. */
const boolean = (value: boolean) => attributeSpec({ default: value, validate: "boolean" });

/**
 * A node type with its schema fields and attributes, in the order they appear in the JSON: a default value each
 * (`undefined`: none, so the attribute stays out of the JSON until set), `required` or `string(…)`.
 */
function docmostNode(name: string, fields: Partial<NodeConfig>, attributes: Record<string, unknown> = {}) {
  return Node.create({
    name,
    ...fields,
    addAttributes: () =>
      Object.fromEntries(Object.entries(attributes).map(([key, value]) => [
        key,
        typeof value === "object" && value !== null && attributeSpecs.has(value) ? value : { default: value },
      ])),
    renderHTML: ({ HTMLAttributes }) => [
      fields.inline ? "span" : "div",
      mergeAttributes({ "data-type": name }, HTMLAttributes),
      ...(fields.content ? [0] : []),
    ] as never,
  });
}

// MARK: Blocks

export const Callout = docmostNode("callout", { group: "block", content: "block+", defining: true, isolating: true }, { type: "info", icon: null });
export const Details = docmostNode("details", { group: "block", content: "detailsSummary detailsContent", defining: true, isolating: true }, { open: false }).extend({
  // Docmost's (from 0.99) only moves the selection out of a closed toggle: a stand-in, as for the tabs below.
  addProseMirrorPlugins: () => [new Plugin({ key: new PluginKey("detailsSelection"), appendTransaction: () => null })],
});
export const DetailsSummary = docmostNode("detailsSummary", { group: "block", content: "inline*", selectable: false, defining: true, isolating: true });
export const DetailsContent = docmostNode("detailsContent", { group: "block", content: "block*", selectable: false, defining: true });
export const MathBlock = docmostNode("mathBlock", { group: "block", atom: true, isolating: true }, { text: "" });
export const PageBreak = docmostNode("pageBreak", { group: "block", atom: true, selectable: true });
/** `heading` and `hideHeading`: Docmost 0.98.1's title above the list ("" shows the web's default title). */
export const Subpages = docmostNode("subpages", { group: "block", atom: true, draggable: true, isolating: true }, { sortBy: "default", heading: string(""), hideHeading: boolean(false) });

const pageList = { group: "block", atom: true, draggable: true, isolating: true };
/**
 * The pages changed last (Docmost 0.98.1), from the page's space (`scope` "current"), chosen spaces or the workspace,
 * filtered by space ids and labels. As text it is its title, "Recently updated", unless the title is hidden.
 */
export const RecentlyUpdated = docmostNode("recentlyUpdated", pageList, {
  limit: 15, scope: "current", spaceIds: [], excludeSpaceIds: [], labels: [], excludeLabels: [], match: "any", hideHeading: boolean(false),
}).extend({
  extendNodeSchema: (extension) =>
    extension.name === "recentlyUpdated" ? { leafText: (node: PMNode) => (node.attrs.hideHeading ? "" : "Recently updated") } : {},
});
/** The pages with chosen labels (Docmost 0.98.1), with its settings in its attributes. */
export const ItemsByLabel = docmostNode("itemsByLabel", pageList, {
  labels: [], match: "any", excludeLabels: [], scope: "current", spaceIds: [], sortBy: "title", sortDirection: "asc", limit: 15,
  heading: "", showLabels: false, showSpace: false, excludeCurrentPage: false,
});
export const Columns = docmostNode("columns", { group: "block", content: "column+", defining: true, isolating: true }, { layout: "two_equal", widthMode: "normal" });
export const Column = docmostNode("column", { group: "block", content: "block+", selectable: false, defining: true, isolating: true }, { width: null });
export const TransclusionSource = docmostNode("transclusionSource", {
  group: "block",
  content: "(paragraph | heading | blockquote | codeBlock | horizontalRule | bulletList | orderedList | taskList | image | video | audio | attachment | callout | details | embed | mathBlock | table | drawio | excalidraw | pdf | subpages | recentlyUpdated | itemsByLabel | columns | youtube | htmlBlock)+",
  defining: true,
  isolating: true,
});
export const TransclusionReference = docmostNode("transclusionReference", { group: "block", atom: true, selectable: true, draggable: false }, { sourcePageId: null, transclusionId: null });
export const BaseEmbed = docmostNode("base", { group: "block", atom: true, selectable: true, draggable: true }, { pageId: null, pendingKey: null });
/** HTML the server keeps apart from the page (Docmost 0.99): `htmlBlockId` in its `revision`. */
export const HtmlBlock = docmostNode("htmlBlock", { group: "block", inline: false, atom: true, selectable: true, draggable: true, defining: true, isolating: true }, {
  htmlBlockId: null, revision: 1, copyToken: null, width: null, height: null,
});

// MARK: Tabs

/** Tabs, each with a label and a panel; tab ids follow the rules in FORMAT.md. */
export const Tabs = docmostNode("tabs", { group: "block", content: "tab+", defining: true, isolating: true }).extend({
  addProseMirrorPlugins: () => [
    // Docmost's view plugin only moves the selection into the tab that is shown; the engine has no view and edits by
    // position, so its stand-in leaves transactions alone.
    new Plugin({ key: new PluginKey("tabsView"), appendTransaction: () => null }),
    new Plugin({ key: new PluginKey("tabIds"), appendTransaction: (transactions, oldState, newState) => followTabIds(transactions, oldState, newState) }),
  ],
  onCreate() {
    // Once the editor shows the document, as Docmost's does: tabs without an id or with a taken one get new ids. Bound
    // to a page, the tab id rule has done that already; headless (the tools) there is nothing to show.
    setTimeout(() => {
      if (this.editor.isDestroyed || !this.editor.view.dom.isConnected) return;
      const tr = withUniqueTabIds(this.editor.state);
      if (tr) this.editor.view.dispatch(tr);
    });
  },
});
export const Tab = docmostNode("tab", { content: "tabLabel tabPanel", defining: true, isolating: true }, { id: "" });
export const TabLabel = docmostNode("tabLabel", { content: "inline*", selectable: false, defining: true });
export const TabPanel = docmostNode("tabPanel", { content: "block+" }).extend({
  extendNodeSchema: (extension) => (extension.name === "tabPanel" ? { definingAsContext: true } : {}),
});

/** The ids of the document's tabs, in document order. */
function tabIdsOf(doc: PMNode) {
  const ids: unknown[] = [];
  doc.descendants((node) => {
    if (node.type.name === "tab") ids.push(node.attrs.id);
  });
  return ids;
}

const sameIds = (a: unknown[], b: unknown[]) => a.length === b.length && a.every((id, index) => id === b[index]);

/** Whether content holds a tabs block or a tab, also as an open part of one (a split). */
function containsTabs(fragment: Fragment) {
  let found = false;
  fragment.descendants((node) => {
    found ||= node.type.name === "tab" || node.type.name === "tabs";
    return !found;
  });
  return found;
}

/**
 * Whether a step may have added, removed or moved tabs: a step that rebuilds a node around its content (any node),
 * one that inserts or removes content holding a tabs block or a tab (also splitting or joining tabs blocks), or one
 * that replaces the whole document (a page loading or another user's change) and so changes the order of the tab ids.
 * Attribute and mark steps don't count.
 */
function touchesTabs(tr: Transaction) {
  return tr.steps.some((step, index) => {
    if (step instanceof ReplaceAroundStep) return true;
    if (!(step instanceof ReplaceStep)) return false;
    const before = tr.docs[index];
    if (step.from === 0 && step.to === before.content.size) {
      return !sameIds(tabIdsOf(before), tabIdsOf(tr.docs[index + 1] ?? tr.doc));
    }
    return containsTabs(step.slice.content) || containsTabs(before.slice(step.from, step.to).content);
  });
}

/** After a change that may have touched tabs, every tab without an id or with a taken one gets a new id. */
function followTabIds(transactions: readonly Transaction[], _oldState: EditorState, newState: EditorState): Transaction | null {
  return transactions.some(touchesTabs) ? withUniqueTabIds(newState) : null;
}

/**
 * `json` with a new id for each tab in it that has none (empty or not a string), none of them taken (`taken`, asked only
 * when a tab needs one, gets them): the steps give them as they insert or replace, as the web gives a new tab one, so the
 * rule above appends nothing to the app's own changes.
 */
export function withTabIds(json: JSONContent, taken: () => Set<unknown>): JSONContent {
  const content = json.content?.map((child) => withTabIds(child, taken));
  const id = json.attrs?.id;
  if (json.type !== "tab" || (typeof id === "string" && id !== "")) return content ? { ...json, content } : json;
  const ids = taken();
  let fresh = newBlockId();
  while (ids.has(fresh)) fresh = newBlockId();
  ids.add(fresh);
  return { ...json, attrs: { ...json.attrs, id: fresh }, ...(content ? { content } : {}) };
}

/** The ids of the tabs in `doc`. */
export function tabIds(doc: PMNode): Set<unknown> {
  return new Set(tabIdsOf(doc));
}

/** New ids for tabs without one (empty or not a string) or with one an earlier tab has; null if all are fine. */
export function withUniqueTabIds(state: EditorState): Transaction | null {
  const { tr } = state;
  const taken = new Set(tabIdsOf(state.doc));
  const seen = new Set<unknown>();
  state.doc.descendants((node, pos) => {
    if (node.type.name !== "tab") return;
    const id = node.attrs.id;
    if (typeof id === "string" && id !== "" && !seen.has(id)) {
      seen.add(id);
      return;
    }
    let fresh = newBlockId();
    while (taken.has(fresh)) fresh = newBlockId();
    taken.add(fresh);
    seen.add(fresh);
    tr.setNodeAttribute(pos, "id", fresh);
  });
  // Like the web editor's: the new ids aren't an edit of their own to undo.
  return tr.docChanged ? tr.setMeta("addToHistory", false) : null;
}

/** Second in the schema, after the paragraph. */
export const CodeBlock = TiptapCodeBlock.extend({ priority: 101, selectable: true, isolating: true });

// MARK: Tables

const cellContent = "(paragraph | heading | bulletList | orderedList | taskList | blockquote | callout | image | video | audio | subpages | recentlyUpdated | itemsByLabel | attachment | mathBlock | details | codeBlock)+";
const cellAttributes = { align: { default: null }, backgroundColor: { default: null }, backgroundColorName: { default: null } };
/**
 * TipTap's attributes without its check of `colwidth`: older web editors store lists with a gap or NaN, and a page with
 * one has to open (FORMAT.md).
 */
const uncheckedWidths = (attributes: Attributes) => ({ ...attributes, colwidth: { ...attributes.colwidth, validate: undefined } });

export const TableCell = TiptapTableCell.extend({
  content: cellContent,
  addAttributes() {
    return { ...uncheckedWidths(this.parent!()), ...cellAttributes };
  },
});
export const TableHeader = TiptapTableHeader.extend({
  content: cellContent,
  addAttributes() {
    return { ...uncheckedWidths(this.parent!()), ...cellAttributes };
  },
});

/** TipTap's table, with cells that span more columns than it has cut back (from Docmost 0.99); see FORMAT.md. */
export const Table = TiptapTable.extend({
  addProseMirrorPlugins() {
    // In front of prosemirror-tables' repair, which would give every other row a cell for each of those columns.
    return [new Plugin({ appendTransaction: (_, oldState, newState) => cutWideCells(oldState.doc, newState) }), ...(this.parent?.() ?? [])];
  },
});

/** Cuts back the wide cells of the tables from the first to the last difference to the document `before`; null for none. */
function cutWideCells(before: PMNode, state: EditorState): Transaction | null {
  const { doc, tr } = state;
  const from = before.content.findDiffStart(doc.content);
  if (from === null) return null;
  // Content put next to its like can differ from the end earlier than from the start.
  const to = Math.max(from, before.content.findDiffEnd(doc.content)!.b);
  // Into the cells too: one can hold another table, in a callout for example.
  doc.nodesBetween(from, to, (table, pos) => {
    if (table.type.name !== "table") return;
    const grid = TableMap.get(table);
    if (!grid.problems?.some(({ type }) => type === "missing")) return;
    const { width, height, map } = grid;
    /**
     * Whether a cell starts in the column (not the first) or every row has something there, as the grid shows it: a cell
     * that goes on behind one overlapping it counts as starting there.
     */
    const needed = (column: number) => {
      const places = Array.from({ length: height }, (_, row) => row * width + column);
      return places.every((at) => map[at] !== 0) || places.some((at) => map[at] !== 0 && map[at] !== map[at - 1]);
    };
    let columns = width;
    while (columns > 1 && !needed(columns - 1)) columns--;
    for (const cell of new Set(map.filter((at, index) => at !== 0 && index % width === columns))) {
      const { attrs } = table.nodeAt(cell)!;
      // Counted from where it starts: where cells overlap, the grid shows less of one than its colspan.
      const colspan = columns - (map.indexOf(cell) % width);
      const widths = Array.isArray(attrs.colwidth) ? Array.from(attrs.colwidth, (value) => (Number.isFinite(value) ? (value as number) : 0)) : null;
      const share = widths ? Math.round(widths.slice(colspan).reduce((sum, cut) => sum + cut, 0) / colspan) : 0;
      tr.setNodeMarkup(pos + 1 + cell, undefined, { ...attrs, colspan, colwidth: widths && widths.slice(0, colspan).map((kept) => kept + share) });
    }
  });
  return tr.docChanged ? tr : null;
}

// MARK: Files and embeds

const media = { group: "block", atom: true, defining: true, draggable: true, isolating: true };
/** `draftId` (Docmost 0.98.1): the web editor's unsaved drawing, until it becomes the attachment. */
const diagram = { src: "", title: undefined, alt: undefined, width: null, height: null, size: null, aspectRatio: null, align: "center", draftId: null, attachmentId: undefined };

/** `href` (Docmost 0.98.1): where the image links to. */
export const Image = docmostNode("image", { ...media, inline: false }, {
  src: "", width: null, height: null, align: "center", alt: undefined, href: null, attachmentId: undefined, size: null, aspectRatio: null, placeholder: null,
});
export const Video = docmostNode("video", media, {
  src: "", alt: undefined, attachmentId: undefined, width: null, height: null, size: null, align: "center", aspectRatio: null, placeholder: null,
});
/** `name`: the file's name (Docmost 0.98; older audio blocks have none, the web then shows the name in `src`). */
export const Audio = docmostNode("audio", media, { src: "", name: undefined, attachmentId: undefined, size: null, placeholder: null });
export const Pdf = docmostNode("pdf", media, { src: "", name: undefined, attachmentId: undefined, size: null, width: 800, height: 600, placeholder: null });
export const Attachment = docmostNode("attachment", { ...media, inline: false }, { url: "", name: undefined, mime: undefined, size: null, attachmentId: undefined, placeholder: null });
export const Drawio = docmostNode("drawio", { ...media, inline: false }, diagram);
export const Excalidraw = docmostNode("excalidraw", { ...media, inline: false }, diagram);
/** `widthPercent` (Docmost 0.98.1): the width as a share of the page, over `width`. */
export const Embed = docmostNode("embed", { ...media, inline: false }, { src: "", provider: "", align: "center", width: 800, widthPercent: null, height: 600 });

// MARK: Inline nodes and marks

const inline = { group: "inline", inline: true, atom: true };

/** Third in the schema, after the code block. */
export const Mention = docmostNode("mention", { ...inline, priority: 101, selectable: true, draggable: true }, {
  id: null, label: null, entityType: null, entityId: null, slugId: null, creatorId: null, anchorId: null,
});
export const MathInline = docmostNode("mathInline", inline, { text: "" });
/** A place in the text that a link can point to (Docmost 0.98.1), named by `id`; it shows nothing. */
export const SectionAnchor = docmostNode("sectionAnchor", { ...inline, selectable: false }, { id: null });
export const Status = docmostNode("status", { ...inline, selectable: true, draggable: true }, { text: string(""), color: "gray" });

/**
 * A calendar date (Docmost 0.98): `date` as `YYYY-MM-DD`. As text it is the date the way Docmost's server writes it
 * (US English, "Nov 20, 2026"), nothing for anything else.
 */
export const DateNode = docmostNode("date", inline, { date: null }).extend({
  extendNodeSchema: (extension) => (extension.name === "date" ? { leafText: (node: PMNode) => dateLabel(node.attrs.date) } : {}),
});

/** A day as `YYYY-MM-DD`, in the US English short form; "" for anything else (as Docmost's `formatDateLabel`). */
export function dateLabel(value: unknown): string {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return "";
  const day = new Date(value);
  if (!Number.isFinite(day.getTime()) || day.getUTCFullYear() <= 0 || day.toISOString().slice(0, 10) !== value) return "";
  return day.toLocaleDateString("en-US", { year: "numeric", month: "short", day: "numeric", timeZone: "UTC" });
}

/**
 * A template's hint (Docmost 0.98), such as "Describe the goal": the web shows `hint` in its place until one types
 * there. It has no text of its own.
 */
export const TemplatePlaceholder = docmostNode("templatePlaceholder", inline, { hint: string("") });

export const Link = TiptapLink.extend({
  inclusive: false,
  addAttributes() {
    return { ...this.parent?.(), internal: { default: false }, integrationProvider: { default: null } };
  },
});
export const Highlight = TiptapHighlight.extend({
  addAttributes: () => ({ color: { default: null }, colorName: { default: null } }),
});
export const Comment = Mark.create({
  name: "comment",
  inclusive: false,
  addAttributes: () => ({ commentId: { default: null }, resolved: { default: false } }),
  renderHTML: ({ HTMLAttributes }) => ["span", HTMLAttributes, 0],
});

// MARK: Integrations

/** A link to an issue, pull request, design, … shown as a card or, inline, as a chip; `provider` names the service. */
export const IntegrationCard = docmostNode("integrationCard", { group: "block", inline: false, atom: true, draggable: true, defining: true, isolating: true }, { url: "", provider: "" });
export const IntegrationMention = docmostNode("integrationMention", { group: "inline", inline: true, atom: true, selectable: true, draggable: false }, { url: "", provider: "" });

/** A web page's preview (Docmost 0.98.1) as a card or, inline, as a chip: its address, title, description and images. */
const preview = { url: "", title: optionalString, description: optionalString, image: null, icon: null };
export const LinkCard = docmostNode("linkCard", { group: "block", inline: false, atom: true, draggable: true, defining: true, isolating: true }, preview);
export const LinkMention = docmostNode("linkMention", { group: "inline", inline: true, atom: true, selectable: true, draggable: false }, preview);

const microsoftBlock = { group: "block", inline: false, atom: true, draggable: true, defining: true, isolating: true };
/**
 * Files in SharePoint or OneDrive (Docmost 0.98, Microsoft 365 integration): `items` holds `driveId`, `itemId`, `webUrl`
 * and `name` of each.
 */
export const MicrosoftFile = docmostNode("microsoftFile", microsoftBlock, { items: [], width: 800, height: 600, align: "center", pendingKey: null });
/** A folder in SharePoint or OneDrive (Docmost 0.98); `view` (0.99): "list" or "gallery". */
export const MicrosoftFolder = docmostNode("microsoftFolder", microsoftBlock, { view: "list", driveId: "", itemId: "", webUrl: "", name: "" });

/** Files in Box or Dropbox (Docmost 0.99), the `provider`; `items` as a `microsoftFile`'s. */
export const CloudFile = docmostNode("cloudFile", media, { provider: "box", items: [], width: 800, height: 600, align: "left", pendingKey: null });
/** A folder in Box or Dropbox (Docmost 0.99). */
export const CloudFolder = docmostNode("cloudFolder", media, { provider: "box", itemId: "", name: "", webUrl: "", view: "list" });

// MARK: Footnotes

export const FootnoteReference = docmostNode("footnoteReference", { ...inline, draggable: true, content: "text*" }, {
  class: "footnote-ref", "data-id": null, referenceNumber: optionalString, href: null,
});
export const Footnote = docmostNode("footnote", { content: "paragraph+", defining: true, isolating: true, draggable: false }, { id: required, "data-id": required });

/** The footnotes section follows the references; see FORMAT.md. */
const FootnoteRules = Extension.create({
  name: "footnoteRules",
  priority: 1000,
  addProseMirrorPlugins: () => [
    new Plugin({
      key: new PluginKey("footnoteRules"),
      appendTransaction: (transactions, _, state) => (transactions.some(movesReferences) ? followReferences(state) : null),
    }),
  ],
});

export const Footnotes = docmostNode("footnotes", { group: "", content: "footnote*", defining: true, isolating: true, draggable: false }, { class: "footnotes" })
  .extend({ addExtensions: () => [FootnoteRules] });

/**
 * Whether a transaction inserts or removes a footnote reference: one in inserted content, or one whose start or end
 * lies in a replaced range (a deletion across two references joins them). Typing inside a reference doesn't count.
 */
function movesReferences(tr: Transaction) {
  return tr.steps.some((step, index) => {
    let found = false;
    step.getMap().forEach((from, to) => {
      tr.docs[index].nodesBetween(from, to, (node, pos) => {
        const end = pos + node.nodeSize - 1;
        found ||= node.type.name === "footnoteReference" && ((pos >= from && pos < to) || (end >= from && end < to));
        return !found;
      });
    });
    (step as { slice?: Slice }).slice?.content.descendants((node) => {
      found ||= node.type.name === "footnoteReference";
      return !found;
    });
    return found;
  });
}

/** Numbers the references in document order and rebuilds the footnotes section to match; null if nothing changes. */
function followReferences(state: EditorState): Transaction | null {
  const { tr, schema } = state;
  const references: { node: PMNode; pos: number }[] = [];
  state.doc.descendants((node, pos) => {
    if (node.type.name === "footnoteReference") references.push({ node, pos });
  });
  // Attribute steps, which leave the blocks around them unchanged.
  references.forEach(({ node, pos }, index) => {
    if (node.attrs.referenceNumber !== String(index + 1)) tr.setNodeAttribute(pos, "referenceNumber", String(index + 1));
  });

  const doc = tr.doc;
  const section = doc.lastChild?.type.name === "footnotes" ? doc.lastChild : null;
  const start = doc.content.size - (section?.nodeSize ?? 0);
  if (references.length === 0) {
    if (section) tr.delete(start, doc.content.size);
  } else {
    // By `data-id`; the last footnote wins if several have it.
    const texts = new Map<unknown, Fragment>();
    section?.forEach((footnote) => texts.set(footnote.attrs["data-id"], footnote.content));
    const footnotes = Fragment.from(references.map(({ node }, index) =>
      schema.nodes.footnote.create(
        { id: `fn:${index + 1}`, "data-id": node.attrs["data-id"] },
        texts.get(node.attrs["data-id"]) ?? schema.nodes.paragraph.create(),
      ),
    ));
    // The section's content, not the section: a paragraph inserted before it isn't part of the change.
    if (!section) tr.insert(start, schema.nodes.footnotes.create(null, footnotes));
    else if (!section.content.eq(footnotes)) tr.replaceWith(start + 1, doc.content.size - 1, footnotes);
  }
  return tr.docChanged ? tr : null;
}

// MARK: Indentation and the trailing paragraph

const unindented = new Set(["listItem", "taskItem", "tableCell", "tableHeader"]);

/** Indentation steps on paragraphs and headings, none inside lists and tables; see FORMAT.md. */
export const Indent = Extension.create({
  name: "indent",
  priority: 1000,
  addGlobalAttributes: () => [{ types: ["paragraph", "heading"], attributes: { indent: { default: 0 } } }],
  addProseMirrorPlugins: () => [
    new Plugin({
      key: new PluginKey("indentNormalizer"),
      appendTransaction: (transactions, _, state) => {
        if (!transactions.some((tr) => tr.docChanged)) return null;
        const { tr } = state;
        state.doc.descendants((node, pos) => {
          if (!(node.attrs.indent > 0) || (node.type.name !== "paragraph" && node.type.name !== "heading")) return;
          const $pos = state.doc.resolve(pos);
          for (let depth = $pos.depth; depth > 0; depth--) {
            if (unindented.has($pos.node(depth).type.name)) {
              tr.setNodeMarkup(pos, undefined, { ...node.attrs, indent: 0 });
              return;
            }
          }
        });
        return tr.docChanged ? tr : null;
      },
    }),
  ],
});

const joiningLists = new Set(["bulletList", "orderedList"]);

/**
 * Joins the bullet lists, and the numbered lists, that the changes of `transactions` left next to each other, in `tr`,
 * a transaction on the document after them: where a changed range ends up, each boundary between two blocks of the same
 * of these kinds goes. The rule of ProseMirror's `autoJoin` (prosemirror-commands), which Docmost's client runs after
 * every change; see FORMAT.md. True when any joined.
 */
export function joinLists(transactions: readonly Transaction[], tr: Transaction): boolean {
  // The changed ranges, each as it lies in the document after all the changes.
  const ranges: number[] = [];
  for (const made of transactions) {
    for (const map of made.mapping.maps) {
      for (let i = 0; i < ranges.length; i++) ranges[i] = map.map(ranges[i]);
      map.forEach((_from, _to, from, to) => ranges.push(from, to));
    }
  }
  const joints = new Set<number>();
  for (let i = 0; i < ranges.length; i += 2) {
    const from = ranges[i], to = ranges[i + 1];
    const $from = tr.doc.resolve(from), depth = $from.sharedDepth(to), parent = $from.node(depth);
    for (let index = $from.indexAfter(depth), pos = $from.after(depth + 1); pos <= to; index++) {
      const after = parent.maybeChild(index);
      if (!after) break;
      if (index > 0 && parent.child(index - 1).type === after.type && joiningLists.has(after.type.name)) joints.add(pos);
      pos += after.nodeSize;
    }
  }
  let joined = false;
  // From the end, so the positions before a join stay as they are.
  for (const pos of [...joints].sort((a, b) => b - a)) {
    if (!canJoin(tr.doc, pos)) continue;
    tr.join(pos);
    joined = true;
  }
  return joined;
}

/** The plugin that joins lists after the engine's own changes (`joinLists`), not after a collaborator's. */
export function listJoiner() {
  return new Plugin({
    key: new PluginKey("autoJoiner"),
    appendTransaction: (transactions, _, state) => {
      if (!transactions.some((tr) => tr.docChanged) || transactions.some(isChangeOrigin)) return null;
      const tr = state.tr;
      return joinLists(transactions, tr) ? tr : null;
    },
  });
}

/** Bullet and numbered lists that come to lie next to each other become one, as on the web; see FORMAT.md. */
export const ListJoiner = Extension.create({
  name: "autoJoiner",
  addProseMirrorPlugins: () => [listJoiner()],
});

/** Where the blocks end: before the footnotes section, if there is one. */
function endOfBlocks(doc: PMNode) {
  return doc.lastChild?.type.name === "footnotes" ? doc.content.size - doc.lastChild.nodeSize : doc.content.size;
}

const needsParagraph = (doc: PMNode) => doc.resolve(endOfBlocks(doc)).nodeBefore?.type.name !== "paragraph";

/** An empty paragraph after the last block when that isn't a paragraph; see FORMAT.md. */
export const TrailingNode = Extension.create({
  name: "trailingNode",
  addProseMirrorPlugins() {
    const key = new PluginKey<boolean>("trailingNode");
    return [
      new Plugin({
        key,
        state: {
          init: (_, state) => needsParagraph(state.doc),
          apply: (tr, needed) => (tr.docChanged ? needsParagraph(tr.doc) : needed),
        },
        appendTransaction: (_, __, state) =>
          key.getState(state) ? state.tr.insert(endOfBlocks(state.doc), state.schema.nodes.paragraph.create()) : null,
      }),
    ];
  },
});
