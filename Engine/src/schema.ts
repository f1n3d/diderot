// The engine's extensions, in the order and with the options of the Docmost server's list (`tiptapExtensions` in
// apps/server/src/collaboration/collaboration.util.ts, see tools/docmost-reference.ts), so the schema matches the
// page's Yjs document. Docmost's own types come from extensions.ts (FORMAT.md), the rest from TipTap.
import { Extension, extensions as coreExtensions, type AnyExtension } from "@tiptap/core";
import { StarterKit } from "@tiptap/starter-kit";
import { Document } from "@tiptap/extension-document";
import { Heading } from "@tiptap/extension-heading";
import { TextAlign } from "@tiptap/extension-text-align";
import { Superscript } from "@tiptap/extension-superscript";
import { Subscript } from "@tiptap/extension-subscript";
import { Typography } from "@tiptap/extension-typography";
import { TextStyle } from "@tiptap/extension-text-style";
import { Color } from "@tiptap/extension-color";
import { Youtube } from "@tiptap/extension-youtube";
import { TaskList, TaskItem } from "@tiptap/extension-list";
import { Table as TiptapTable, TableRow } from "@tiptap/extension-table";
import { UniqueID } from "@tiptap/extension-unique-id";
import {
  Attachment, Audio, BaseEmbed, Callout, CloudFile, CloudFolder, CodeBlock, Column, Columns, Comment, DateNode, Details, DetailsContent,
  DetailsSummary, Drawio, Embed, Excalidraw, Footnote, FootnoteReference, Footnotes, Highlight, HtmlBlock, Image, Indent,
  IntegrationCard, IntegrationMention, Link, LinkCard, LinkMention, MathBlock, MathInline, Mention, MicrosoftFile, MicrosoftFolder, PageBreak,
  Pdf, ItemsByLabel, RecentlyUpdated, SectionAnchor, Status, Subpages, Tab, TabLabel, TabPanel, Tabs, Table, TableCell, TableHeader, TemplatePlaceholder, TrailingNode,
  TransclusionReference, TransclusionSource, Video, newBlockId, olderUniqueIdTypes, uniqueIdTypes,
} from "./extensions";

/**
 * For every `new Editor`: TipTap adds a `textDirection` of its own (without a direction) beside the one the list below
 * has for the format, and warns about the duplicate name.
 */
export const editorOptions = { enableCoreExtensions: { textDirection: false } } as const;

export const schemaExtensions: AnyExtension[] = [
  coreExtensions.TextDirection.configure({ direction: "auto" }),
  StarterKit.configure({
    document: false,
    codeBlock: false,
    link: false,
    trailingNode: false,
    heading: false,
    // Undo/redo comes from the Collaboration extension (Yjs UndoManager).
    undoRedo: false,
  }),
  Document.extend({
    content: "block+ footnotes?",
  }),
  Heading,
  SectionAnchor,
  UniqueID.configure({
    types: uniqueIdTypes,
    generateID: () => newBlockId(),
  }),
  Comment,
  TextAlign.configure({ types: ["heading", "paragraph"] }),
  Indent,
  TaskList,
  TaskItem.configure({
    nested: true,
  }),
  Link,
  Superscript,
  Subscript,
  Highlight,
  Typography,
  TrailingNode,
  TextStyle,
  Color,
  MathInline,
  MathBlock,
  Details,
  DetailsContent,
  DetailsSummary,
  Tabs,
  Tab,
  TabLabel,
  TabPanel,
  Table,
  TableCell,
  TableRow,
  TableHeader,
  Youtube,
  Image,
  Video,
  Audio,
  Pdf,
  PageBreak,
  Callout,
  Attachment,
  CodeBlock,
  Drawio,
  Excalidraw,
  Embed,
  Mention,
  Subpages,
  RecentlyUpdated,
  ItemsByLabel,
  Columns,
  Column,
  Status,
  DateNode,
  TemplatePlaceholder,
  TransclusionSource,
  TransclusionReference,
  BaseEmbed,
  HtmlBlock,
  Footnotes,
  Footnote,
  FootnoteReference,
  IntegrationCard,
  IntegrationMention,
  LinkCard,
  LinkMention,
  MicrosoftFile,
  MicrosoftFolder,
  CloudFile,
  CloudFolder,
];

/** The `id` of diagrams and section anchors without UniqueID giving them one, so the schema stays 0.98.1's. */
const diagramIds = Extension.create({
  name: "diagramIds",
  // UniqueID's, so the attribute comes first, as there.
  priority: UniqueID.config.priority,
  addGlobalAttributes: () => [{ types: ["sectionAnchor", "drawio", "excalidraw"], attributes: { id: { default: null } } }],
});

/**
 * The extensions for a page on a server of Docmost 0.98.1 or newer (`docmost0981`) or an older one: the same schema, with
 * the web editor's automatic changes of that version. Up to 0.98.0 it wrote an empty paragraph after a last block that
 * isn't one and gave ids to paragraphs, headings and synced blocks only (FORMAT.md, "Block ids", "A paragraph at the
 * end"); from 0.98.1 bound to a page it writes no such paragraph, and diagrams and section anchors get ids too. Only
 * from 0.99 (`docmost099`) does it cut back cells wider than their table ("Tables").
 */
export function pageExtensions(docmost0981: boolean, docmost099: boolean): AnyExtension[] {
  return schemaExtensions.flatMap((extension) => {
    if (extension.name === "table" && !docmost099) return [TiptapTable];
    if (extension.name === "trailingNode") return docmost0981 ? [] : [extension];
    if (extension.name === "uniqueID" && !docmost0981) {
      return [UniqueID.configure({ types: olderUniqueIdTypes, generateID: () => newBlockId() }), diagramIds];
    }
    return [extension];
  });
}
