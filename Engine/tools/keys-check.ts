// Checks Return and Backspace (src/keys.ts) on the cases the app's editor had rules for: where the lines go, what leaves
// a list, quote, callout or toggle, and where the cursor goes. Exits with 1 on any difference.
//
// Pages are written as their blocks: a text block as its text ("∅" when empty, a heading with "#", a toggle's title with
// ">", a code block with "`"), a list item as its blocks, another container as its type with its children in brackets.
// The cursor follows as "@path:offset".
import { getSchema, type JSONContent } from "@tiptap/core";
import { Node as PMNode } from "@tiptap/pm/model";
import { EditorState } from "@tiptap/pm/state";
import { backspaceEdit, backspacePlan, enterEdit, enterLinesEdit, liftLineEdit, type Cursor } from "../src/keys";
import { schemaExtensions } from "../src/schema";
import { applySteps, type Step, type Target } from "../src/steps";

const schema = getSchema(schemaExtensions);
let differences = 0;

function expect(name: string, want: unknown, have: unknown) {
  if (JSON.stringify(want) === JSON.stringify(have)) return;
  differences++;
  console.log(`✗ ${name}\n  want: ${JSON.stringify(want)}\n  have: ${JSON.stringify(have)}`);
}

const text = (value: string): JSONContent[] => (value ? [{ type: "text", text: value }] : []);
const paragraph = (id: string, value = ""): JSONContent => ({ type: "paragraph", attrs: { id }, ...(value ? { content: text(value) } : {}) });
const heading = (id: string, value: string): JSONContent => ({ type: "heading", attrs: { id, level: 2 }, content: text(value) });
const item = (...content: JSONContent[]): JSONContent => ({ type: "listItem", content });
const task = (...content: JSONContent[]): JSONContent => ({ type: "taskItem", attrs: { checked: true }, content });
const list = (...items: JSONContent[]): JSONContent => ({ type: "bulletList", content: items });
const quote = (...content: JSONContent[]): JSONContent => ({ type: "blockquote", content });
const callout = (...content: JSONContent[]): JSONContent => ({ type: "callout", content });
const toggle = (open: boolean, title: string, ...content: JSONContent[]): JSONContent => ({
  type: "details",
  attrs: open ? { open: true } : {},
  content: [{ type: "detailsSummary", content: text(title) }, { type: "detailsContent", content }],
});
const code = (value = ""): JSONContent => ({ type: "codeBlock", ...(value ? { content: text(value) } : {}) });
const columns = (...each: JSONContent[][]): JSONContent => ({ type: "columns", content: each.map((content) => ({ type: "column", content })) });
const tabs = (...each: [string, ...JSONContent[]][]): JSONContent => ({ type: "tabs", content: each.map(([label, ...content], index) => ({
  type: "tab", attrs: { id: `t${index}` }, content: [{ type: "tabLabel", content: text(label) }, { type: "tabPanel", content }],
})) });
const table = (...cells: JSONContent[]): JSONContent => ({ type: "table", content: [{ type: "tableRow", content: cells.map((cell) => ({ type: "tableCell", content: [cell] })) }] });
const image: JSONContent = { type: "image", attrs: { src: "/a.png" } };
const divider: JSONContent = { type: "horizontalRule" };
const page = (...content: JSONContent[]) => PMNode.fromJSON(schema, { type: "doc", content });

function describe(node: PMNode): string {
  if (node.isTextblock) {
    const prefix = node.type.name === "heading" ? "#" : node.type.name === "detailsSummary" ? ">" : node.type.name === "codeBlock" ? "`" : "";
    return prefix + (node.textContent || "∅");
  }
  if (node.isAtom) return node.type.name;
  const children: string[] = [];
  node.forEach((child) => children.push(describe(child)));
  if (node.type.name === "listItem" || node.type.name === "taskItem") return children.join("/");
  return node.type.name === "doc" ? children.join(" ") : `${node.type.name}(${children.join(", ")})`;
}

/** The page after the edit and the cursor, as the engine dispatches it; "refused" when there is none or a step refuses. */
function run(before: PMNode, edit: { steps: Step[]; cursor: Cursor | null } | null | undefined): string {
  if (edit === null) return "nothing";
  if (!edit) return "refused";
  const tr = EditorState.create({ schema, doc: before }).tr;
  if (!applySteps(tr, edit.steps)) return "refused";
  return describe(tr.doc) + (edit.cursor ? ` @${edit.cursor.path.join(".")}:${edit.cursor.offset}` : "");
}

/** Return with the cursor after `before` characters of the text block at `path` (its id if it has one). */
function enter(doc: PMNode, path: number[], before: number): string {
  let node: PMNode = doc;
  for (const index of path) node = node.child(index);
  const json = node.toJSON() as JSONContent;
  const inlines = (json.content ?? []) as JSONContent[];
  const all = inlines.map((inline) => inline.text ?? "").join("");
  const target: Target = node.attrs.id ? { id: node.attrs.id } : { path, type: node.type.name };
  const head: JSONContent = { ...json, content: text(all.slice(0, before)) };
  if (!head.content?.length) delete head.content;
  return run(doc, enterEdit(schema, doc, target, head, text(all.slice(before)), json));
}

/** The block at `path`, its target as the app gives it, its JSON and its text. */
function block(doc: PMNode, path: number[]) {
  let node: PMNode = doc;
  for (const index of path) node = node.child(index);
  const json = node.toJSON() as JSONContent;
  const all = ((json.content ?? []) as JSONContent[]).map((inline) => inline.text ?? "").join("");
  const target: Target = node.attrs.id ? { id: node.attrs.id } : { path, type: node.type.name };
  return { node, json, all, target };
}

/** `lines` pasted after `before` characters of the text block at `path`, as the app sends them (`enterLinesEdit`): the
 * block keeps its text up to the first break, the other lines follow, the last with the block's rest. */
function paste(doc: PMNode, path: number[], before: number, pasted: string): string {
  const { json, all, target } = block(doc, path);
  const lines = (all.slice(0, before) + pasted + all.slice(before)).split("\n");
  const head: JSONContent = { ...json, content: text(lines[0]) };
  if (!head.content?.length) delete head.content;
  return run(doc, enterLinesEdit(schema, doc, target, head, lines.slice(1).map(text), json));
}

/** The same paste key by key, as the app sent it before: Return at each break, the rest of the text going on in the
 * new line, each from the page the one before left. */
function keyed(doc: PMNode, path: number[], before: number, pasted: string): string {
  let { json, all, target } = block(doc, path);
  let lines = (all.slice(0, before) + pasted + all.slice(before)).split("\n");
  let page = doc, cursor: Cursor | undefined;
  while (lines.length > 1) {
    const head: JSONContent = { ...json, content: text(lines[0]) };
    if (!head.content?.length) delete head.content;
    const edit = enterEdit(schema, page, target, head, text(lines.slice(1).join("\n")), json);
    if (!edit) return "refused";
    const tr = EditorState.create({ schema, doc: page }).tr;
    if (!applySteps(tr, edit.steps)) return "refused";
    page = tr.doc;
    cursor = edit.cursor;
    ({ json, target } = block(page, cursor.path));
    target = { path: cursor.path, type: json.type };
    lines = lines.slice(1);
  }
  return describe(page) + (cursor ? ` @${cursor.path.join(".")}:${cursor.offset}` : "");
}

function backspace(doc: PMNode, path: number[], marked?: number[]): string {
  let node: PMNode = doc;
  for (const index of path) node = node.child(index);
  const result = backspaceEdit(schema, doc, { path, type: node.type.name }, node.toJSON(), undefined, marked);
  return run(doc, result === null ? null : result?.edit);
}

// Return: the line continues in a new paragraph, a heading's in a paragraph too, a table cell's in the cell.
expect("splitting a paragraph", "Eins Zwei Drei @1:0", enter(page(paragraph("a", "EinsZwei"), paragraph("c", "Drei")), [0], 4));
expect("at a paragraph's end", "Eins ∅ @1:0", enter(page(paragraph("a", "Eins")), [0], 4));
expect("splitting a heading", "#Ein s @1:0", enter(page(heading("h", "Eins")), [0], 3));
expect("in a table cell", "table(tableRow(tableCell(A, B))) @0.0.0.1:0", enter(page({
  type: "table", content: [{ type: "tableRow", content: [{ type: "tableCell", content: [paragraph("a", "AB")] }] }],
}), [0, 0, 0, 0], 1));

// A toggle's title stays whole: the new line starts an open toggle's content, follows a closed one.
expect("in an open toggle's title", "details(>TiTel, detailsContent(∅, Inhalt)) @0.1.0:0",
  enter(page(toggle(true, "TiTel", paragraph("i", "Inhalt"))), [0, 0], 2));
expect("in an open toggle's title, its content empty", "details(>Titel, detailsContent(∅)) @0.1.0:0",
  enter(page(toggle(true, "Titel")), [0, 0], 5));
expect("in a closed toggle's title", "details(>Titel, detailsContent(Inhalt)) ∅ @1:0",
  enter(page(toggle(false, "Titel", paragraph("i", "Inhalt"))), [0, 0], 5));

// An empty line leaves a quote or callout (split there), a toggle as its last line, an item as its last line below the
// first; elsewhere it's a line like any other.
expect("an empty last line in a quote", "blockquote(Zitat) ∅ @1:0", enter(page(quote(paragraph("a", "Zitat"), paragraph("b"))), [0, 1], 0));
expect("an empty middle line in a quote", "blockquote(A) ∅ blockquote(B) @1:0",
  enter(page(quote(paragraph("a", "A"), paragraph("b"), paragraph("c", "B"))), [0, 1], 0));
expect("an empty first line in a quote", "∅ blockquote(B) @0:0", enter(page(quote(paragraph("b"), paragraph("c", "B"))), [0, 0], 0));
expect("a quote's only line", "∅ @0:0", enter(page(quote(paragraph("b"))), [0, 0], 0));
expect("an empty line in a callout", "callout(Hinweis) ∅ @1:0", enter(page(callout(paragraph("a", "Hinweis"), paragraph("b"))), [0, 1], 0));
expect("a toggle's empty last line", "details(>Titel, detailsContent(Inhalt)) ∅ @1:0",
  enter(page(toggle(false, "Titel", paragraph("a", "Inhalt"), paragraph("b"))), [0, 1, 1], 0));
expect("a toggle's only line", "details(>Titel, detailsContent(∅, ∅)) @0.1.1:0", enter(page(toggle(true, "Titel", paragraph("b"))), [0, 1, 0], 0));
expect("an item's empty last line below its first", "bulletList(Eins) ∅ bulletList(Zwei) @1:0",
  enter(page(list(item(paragraph("a", "Eins"), paragraph("b")), item(paragraph("c", "Zwei")))), [0, 0, 1], 0));
expect("an empty line in a toggle in an item", "bulletList(x/details(>Titel, detailsContent(∅, ∅))) @0.0.1.1.1:0",
  enter(page(list(item(paragraph("a", "x"), toggle(true, "Titel", paragraph("b"))))), [0, 0, 1, 1, 0], 0));

// An empty item leaves the list, before it, between its halves or after it; one holding more adds an item.
expect("an empty first item", "∅ bulletList(Zwei) @0:0", enter(page(list(item(paragraph("a")), item(paragraph("b", "Zwei")))), [0, 0, 0], 0));
expect("an empty middle item", "bulletList(Eins) ∅ bulletList(Drei) @1:0",
  enter(page(list(item(paragraph("a", "Eins")), item(paragraph("b")), item(paragraph("c", "Drei")))), [0, 1, 0], 0));
expect("an empty last item", "bulletList(Eins) ∅ @1:0", enter(page(list(item(paragraph("a", "Eins")), item(paragraph("b")))), [0, 1, 0], 0));
expect("a list's only item, empty", "∅ @0:0", enter(page(list(item(paragraph("a")))), [0, 0, 0], 0));
// In a nested list, an empty last line of the last item goes a level up, as an item after the one holding the list, as
// on the web; the item and the list it leaves empty go. A list in an item of another kind, blocks after the list in its
// item: the line lifts into that item as before.
const nested = (...inner: JSONContent[]) => page(list(item(paragraph("a", "A"), list(...inner))), paragraph("e", "Ende"));
expect("an empty last nested item", "bulletList(A/bulletList(B), ∅) Ende @0.1.0:0", enter(nested(item(paragraph("b", "B")), item(paragraph("c"))), [0, 0, 1, 1, 0], 0));
expect("a nested list's only item, empty: the nested list goes", "bulletList(A, ∅) Ende @0.1.0:0", enter(nested(item(paragraph("c"))), [0, 0, 1, 0, 0], 0));
expect("an empty middle nested item: a line of the item around it, as before", "bulletList(A/bulletList(B)/∅/bulletList(C)) Ende @0.0.2:0",
  enter(nested(item(paragraph("b", "B")), item(paragraph("c")), item(paragraph("d", "C"))), [0, 0, 1, 1, 0], 0));
expect("an empty last line below the last nested item's first: its item stays", "bulletList(A/bulletList(B), ∅) Ende @0.1.0:0",
  enter(nested(item(paragraph("b", "B"), paragraph("c"))), [0, 0, 1, 0, 1], 0));
expect("…before the next item of the list around it", "bulletList(A/bulletList(B), ∅, Z) Ende @0.1.0:0",
  enter(page(list(item(paragraph("a", "A"), list(item(paragraph("b", "B")), item(paragraph("c")))), item(paragraph("z", "Z"))), paragraph("e", "Ende")), [0, 0, 1, 1, 0], 0));
const third = list(item(paragraph("c", "C")), item(paragraph("d")));
expect("…three levels deep: one level up", "bulletList(A/bulletList(B/bulletList(C), ∅)) Ende @0.0.1.1.0:0",
  enter(nested(item(paragraph("b", "B"), third)), [0, 0, 1, 0, 1, 1, 0], 0));
const nestedTasks = page({ type: "taskList", content: [task(paragraph("a", "A"), { type: "taskList", content: [task(paragraph("b", "B")), task(paragraph("c"))] })] });
const upTask = enterEdit(schema, nestedTasks, { id: "c" }, paragraph("c"), [], null);
expect("an empty last nested task", "taskList(A/taskList(B), ∅) @0.1.0:0", run(nestedTasks, upTask));
expect("…is open", { checked: false }, (upTask?.steps[0] as { json: JSONContent[] }).json[0].attrs);
expect("a task list in a bullet item: a line of the item, as on the web", "bulletList(A/∅) Ende @0.0.1:0",
  enter(page(list(item(paragraph("a", "A"), { type: "taskList", content: [task(paragraph("c"))] })), paragraph("e", "Ende")), [0, 0, 1, 0, 0], 0));
expect("blocks after the nested list in its item: a line of the item, as before", "bulletList(A/bulletList(B)/∅/C) Ende @0.0.2:0",
  enter(page(list(item(paragraph("a", "A"), list(item(paragraph("b", "B")), item(paragraph("c"))), paragraph("d", "C"))), paragraph("e", "Ende")), [0, 0, 1, 1, 0], 0));
expect("an empty first line before a nested list", "bulletList(∅/bulletList(y), ∅) @0.1.0:0",
  enter(page(list(item(paragraph("a"), list(item(paragraph("y", "y")))))), [0, 0, 0], 0));
expect("an item's line", "bulletList(Eins, Zwei) @0.1.0:0", enter(page(list(item(paragraph("a", "EinsZwei")))), [0, 0, 0], 4));
const tasks = page({ type: "taskList", content: [task(paragraph("a", "Erledigt"))] });
const afterTask = enterEdit(schema, tasks, { id: "a" }, paragraph("a", "Erledigt"), [], null);
expect("a task's line", "taskList(Erledigt, ∅) @0.1.0:0", run(tasks, afterTask));
expect("a new task is open", { checked: false }, (afterTask?.steps[1] as { json: JSONContent[] }).json[0].attrs);

// The line keeps what was typed, saved on its base: a collaborator's edit since stays.
expect("saving the line", "Eins! Neu @1:0", run(page(paragraph("a", "Eins")),
  enterEdit(schema, page(paragraph("a", "Eins")), { id: "a" }, paragraph("a", "Eins!"), text("Neu"), paragraph("a", "Eins"))));
expect("a line that's gone", "refused", run(page(paragraph("a", "Eins")),
  enterEdit(schema, page(paragraph("a", "Eins")), { id: "x" }, paragraph("x", "Eins"), [], null)));
expect("a line that's another type by now", "refused", run(page(heading("a", "Eins")),
  enterEdit(schema, page(heading("a", "Eins")), { id: "a" }, paragraph("a", "Eins"), [], null)));

// Backspace at a block's start joins it with the text block before, an item's only line with the previous item's last.
expect("joining paragraphs", "EinsZwei @0:4", backspace(page(paragraph("a", "Eins"), paragraph("b", "Zwei")), [1]));
expect("joining a heading", "#EinsZwei @0:4", backspace(page(heading("a", "Eins"), paragraph("b", "Zwei")), [1]));
expect("a toggle's first line", "nothing", backspace(page(toggle(true, "Titel", paragraph("a", "Eins"))), [0, 1, 0]));
expect("joining items", "bulletList(EinsZwei) @0.0.0:4",
  backspace(page(list(item(paragraph("a", "Eins")), item(paragraph("b", "Zwei")))), [0, 1, 0]));
expect("joining an item's second line", "bulletList(EinsZwei) @0.0.0:4", backspace(page(list(item(paragraph("a", "Eins"), paragraph("b", "Zwei")))), [0, 0, 1]));
const holdingMore = page(list(item(paragraph("a", "Eins")), item(paragraph("b", "Zwei"), list(item(paragraph("y", "y"))))));
expect("an item holding more", "nothing", backspace(holdingMore, [0, 1, 0]));
expect("the first block", "nothing", backspace(page(paragraph("a", "Eins")), [0]));
const two = page(paragraph("a", "Eins"), paragraph("b", "Zwei"));
expect("joining what was typed", "EinsZwei! @0:4", run(two, backspaceEdit(schema, two, { id: "b" }, paragraph("b", "Zwei!"))?.edit));

// A first item leaves the list, empty or with its text, as on the web; an empty line after an image, a table or a closed
// toggle goes, and with text it stays.
expect("an empty first item", "∅ bulletList(Zwei) @0:0", backspace(page(list(item(paragraph("a")), item(paragraph("b", "Zwei")))), [0, 0, 0]));
expect("a first item with text", "Eins bulletList(Zwei) @0:0", backspace(page(list(item(paragraph("a", "Eins")), item(paragraph("b", "Zwei")))), [0, 0, 0]));
expect("a list's only item with text: the list goes", "Eins @0:0", backspace(page(list(item(paragraph("a", "Eins")))), [0, 0, 0]));
const checklist = page(paragraph("v", "Vor"), { type: "taskList", content: [task(paragraph("a", "Eins")), task(paragraph("b", "Zwei"))] });
expect("a checklist's first item with text", "Vor Eins taskList(Zwei) @1:0", backspace(checklist, [1, 0, 0]));
expect("…as the line it was, with its id", "a",
  (backspaceEdit(schema, checklist, { path: [1, 0, 0], type: "paragraph" }, paragraph("a", "Eins"))?.edit.steps.find((step) => step.op === "insert")?.json[0].attrs?.id));
expect("a nested list's first item with text: a line of the item around it", "bulletList(Eins/Unter/bulletList(Zwei)) @0.0.1:0",
  backspace(page(list(item(paragraph("a", "Eins"), list(item(paragraph("u", "Unter")), item(paragraph("z", "Zwei")))))), [0, 0, 1, 0, 0]));
expect("a first item holding more", "nothing", backspace(page(list(item(paragraph("a", "Eins"), paragraph("m", "mehr")))), [0, 0, 0]));
// An image, a divider or another block without content right before the line goes, as on the web, and the line stays
// with the cursor at its start. From an empty line it is marked first (the web selects it and takes the line away), and
// the next Backspace, naming it, removes it.
expect("an empty line after an image: marked first", "nothing", backspace(page(image, paragraph("a")), [1]));
expect("…and removed by the next", "∅ @0:0", backspace(page(image, paragraph("a")), [1], [0]));
expect("…unless another block is there by now", "nothing", backspace(page(paragraph("v", "Vor"), image, paragraph("a")), [2], [0]));
expect("the plans after an image", [{ kind: "select", path: [0] }, { kind: "removeBefore", path: [0] }],
  [true, false].map((empty) => backspacePlan(page(image, paragraph("a")), { path: [1] }, empty)));
expect("a line after an image", "Eins @0:0", backspace(page(image, paragraph("a", "Eins")), [1]));
expect("a line after a divider", "Vor Eins @1:0", backspace(page(paragraph("v", "Vor"), divider, paragraph("a", "Eins")), [2]));
expect("a line after an image in a callout", "callout(A, Nach) @0.1:0", backspace(page(callout(paragraph("h", "A"), image, paragraph("n", "Nach"))), [0, 2]));
const typedAfterImage = page(image, paragraph("a", "Eins"));
expect("…with what was typed", "Eins! @0:0",
  run(typedAfterImage, backspaceEdit(schema, typedAfterImage, { id: "a" }, paragraph("a", "Eins!"), paragraph("a", "Eins"))?.edit));
expect("an empty line after a closed toggle", "details(>Titel, detailsContent(Inhalt))",
  backspace(page(toggle(false, "Titel", paragraph("i", "Inhalt")), paragraph("a")), [1]));
expect("an empty item after a nested list", "bulletList(Eins/bulletList(y))",
  backspace(page(list(item(paragraph("a", "Eins"), list(item(paragraph("y", "y")))), item(paragraph("b")))), [0, 1, 0]));
// A line right after a list, quote or callout joins their last line, as on the web: a list's through nested lists, a
// callout's on the page's top level only. Where that last block is no text line, or the line is in an item of the list's
// kind (or in a quote, after a quote), the key does as before.
const after = (...blocks: JSONContent[]) => page(...blocks, paragraph("n", "Nach"), paragraph("e", "Ende"));
expect("a line after a list", "bulletList(A, BNach) Ende @0.1.0:1", backspace(after(list(item(paragraph("a", "A")), item(paragraph("b", "B")))), [1]));
expect("…a nested list: its last line", "bulletList(A/bulletList(BNach)) Ende @0.0.1.0.0:1",
  backspace(after(list(item(paragraph("a", "A"), list(item(paragraph("b", "B")))))), [1]));
expect("…a list whose last item has a line after its nested list: that line", "bulletList(A/bulletList(B)/CNach) Ende @0.0.2:1",
  backspace(after(list(item(paragraph("a", "A"), list(item(paragraph("b", "B"))), paragraph("c", "C")))), [1]));
expect("…a checklist", "taskList(ANach) Ende @0.0.0:1", backspace(after({ type: "taskList", content: [task(paragraph("a", "A"))] }), [1]));
expect("an empty line after a list: joined, the cursor at the item's end", "bulletList(A) Ende @0.0.0:1",
  backspace(page(list(item(paragraph("a", "A"))), paragraph("n"), paragraph("e", "Ende")), [1]));
expect("a heading after a list: its text into the item's line", "bulletList(ANach) Ende @0.0.0:1",
  backspace(page(list(item(paragraph("a", "A"))), heading("n", "Nach"), paragraph("e", "Ende")), [1]));
expect("a line after one with a footnote: its number counts 1 for the app, 2 for ProseMirror", "ABNach @0:3",
  backspace(page({ type: "paragraph", content: [...text("A"), { type: "footnoteReference", attrs: { "data-id": "f" } }, ...text("B")] }, paragraph("n", "Nach")), [1]));
expect("a line after a list in a callout", "callout(bulletList(ANach)) Ende @0.0.0.0:1",
  backspace(page(callout(list(item(paragraph("a", "A"))), paragraph("n", "Nach")), paragraph("e", "Ende")), [0, 1]));
expect("a line after a quote", "blockquote(ZitatNach) Ende @0.0:5", backspace(after(quote(paragraph("z", "Zitat"))), [1]));
expect("a line after a quote in an item", "bulletList(A/blockquote(ZNach)) Ende @0.0.1.0:1",
  backspace(page(list(item(paragraph("a", "A"), quote(paragraph("z", "Z")), paragraph("n", "Nach"))), paragraph("e", "Ende")), [0, 0, 2]));
expect("a line after a callout", "callout(HinweisNach) Ende @0.0:7", backspace(after(callout(paragraph("h", "Hinweis"))), [1]));
expect("…ending in a heading", "callout(#KopfNach) Ende @0.0:4", backspace(after(callout(heading("k", "Kopf"))), [1]));
expect("a line after a callout in a toggle: nothing, as on the web", "nothing",
  backspace(page(toggle(true, "T", callout(paragraph("h", "H")), paragraph("n", "Nach")), paragraph("e", "Ende")), [0, 1, 1]));
expect("a line after a callout ending in a list: nothing", "nothing", backspace(after(callout(paragraph("h", "Hinweis"), list(item(paragraph("x", "x"))))), [1]));
expect("a line after a list ending in an image: nothing", "nothing", backspace(after(list(item(paragraph("a", "A"), image))), [1]));
expect("a line after a quote ending in a list: nothing", "nothing", backspace(after(quote(paragraph("z", "Z"), list(item(paragraph("a", "A"))))), [1]));
expect("a line in an item after its nested list: nothing", "nothing",
  backspace(page(list(item(paragraph("a", "A"), list(item(paragraph("b", "B"))), paragraph("n", "Nach"))), paragraph("e", "Ende")), [0, 0, 2]));
expect("a quote's line after a quote in it: as before, nothing", "nothing",
  backspace(page(quote(quote(paragraph("z", "Z")), paragraph("n", "Nach")), paragraph("e", "Ende")), [0, 1]));
const typedAfterList = page(list(item(paragraph("a", "A"))), paragraph("n", "Nach"));
expect("…with what was typed", "bulletList(ANach!)", run(typedAfterList, backspaceEdit(schema, typedAfterList, { id: "n" }, paragraph("n", "Nach!"))?.edit).replace(/ @.*/, ""));
expect("a block that's gone", "refused", run(page(paragraph("a", "Eins")), backspaceEdit(schema, page(paragraph("a", "Eins")), { id: "x" }, paragraph("x"))?.edit));

// A quote's first line leaves the quote, as on the web; an empty callout goes whole; a toggle's title dissolves the toggle.
expect("a quote's first line with text", "Vor Eins blockquote(Zwei) @1:0", backspace(page(paragraph("v", "Vor"), quote(paragraph("a", "Eins"), paragraph("b", "Zwei"))), [1, 0]));
expect("a quote's only line: the quote goes", "Vor Eins Nach @1:0", backspace(page(paragraph("v", "Vor"), quote(paragraph("a", "Eins")), paragraph("n", "Nach")), [1, 0]));
expect("a quote's only line, empty", "Vor ∅ Nach @1:0", backspace(page(paragraph("v", "Vor"), quote(paragraph("a")), paragraph("n", "Nach")), [1, 0]));
expect("a quote's second line joins the first", "Vor blockquote(EinsZwei) @1.0:4", backspace(page(paragraph("v", "Vor"), quote(paragraph("a", "Eins"), paragraph("b", "Zwei"))), [1, 1]));
expect("an empty callout goes", "Vor Nach", backspace(page(paragraph("v", "Vor"), callout(paragraph("a")), paragraph("n", "Nach")), [1, 0]));
expect("a callout's first line with text", "nothing", backspace(page(paragraph("v", "Vor"), callout(paragraph("a", "Eins"))), [1, 0]));
expect("a callout's empty first line with more below", "nothing", backspace(page(paragraph("v", "Vor"), callout(paragraph("a"), paragraph("b", "Zwei"))), [1, 0]));
expect("a toggle's title dissolves the toggle", "Vor Titel Eins Zwei Nach @1:0",
  backspace(page(paragraph("v", "Vor"), toggle(true, "Titel", paragraph("a", "Eins"), paragraph("b", "Zwei")), paragraph("n", "Nach")), [1, 0]));
expect("…an empty title too", "∅ Eins @0:0", backspace(page(toggle(false, "", paragraph("a", "Eins"))), [0, 0]));
// A toggle's empty first line goes, as on the web (the app puts the cursor into the title), and then the toggle from its
// title: of one that holds nothing, only the line with the cursor is left.
const betweenLines = (content: JSONContent) => page(paragraph("v", "Vor"), content, paragraph("n", "Nach"));
expect("a toggle's only line, empty", "Vor details(>Titel, detailsContent()) Nach", backspace(betweenLines(toggle(true, "Titel", paragraph("a"))), [1, 1, 0]));
expect("a toggle's empty first line above another", "Vor details(>Titel, detailsContent(Zwei)) Nach",
  backspace(betweenLines(toggle(true, "Titel", paragraph("a"), paragraph("b", "Zwei"))), [1, 1, 0]));
expect("the empty title of a toggle without content", "Vor ∅ Nach @1:0", backspace(betweenLines(toggle(true, "")), [1, 0]));
expect("the empty title of a toggle that holds nothing", "Vor ∅ Nach @1:0", backspace(betweenLines(toggle(true, "", paragraph("a"))), [1, 0]));
expect("…of one that holds an image", "Vor ∅ image Nach @1:0", backspace(betweenLines(toggle(true, "", image)), [1, 0]));

// Columns, tabs and a table that hold nothing go from any of their lines, an empty line in their place: no key got rid of
// them. With text, an image or a renamed tab, the key does nothing there, as on the web.
const empty = (id: string) => paragraph(id);
expect("columns that hold nothing", "Vor ∅ Nach @1:0", backspace(betweenLines(columns([empty("a")], [empty("b")])), [1, 0, 0]));
expect("…from the second", "Vor ∅ Nach @1:0", backspace(betweenLines(columns([empty("a")], [empty("b")])), [1, 1, 0]));
expect("…with empty lines, a list and a toggle", "Vor ∅ Nach @1:0",
  backspace(betweenLines(columns([empty("a"), empty("b")], [list(item(empty("c"))), toggle(true, "", empty("d"))])), [1, 0, 0]));
expect("an empty column beside one with text", "nothing", backspace(betweenLines(columns([empty("a")], [paragraph("b", "B")])), [1, 0, 0]));
expect("an empty column beside one with an image", "nothing", backspace(betweenLines(columns([empty("a")], [image])), [1, 0, 0]));
expect("a column's line with text", "nothing", backspace(betweenLines(columns([paragraph("a", "A")], [empty("b")])), [1, 0, 0]));
expect("an empty list in columns: the line leaves the list first", "Vor columns(column(∅), column(∅)) Nach @1.0.0:0",
  backspace(betweenLines(columns([list(item(empty("a")))], [empty("b")])), [1, 0, 0, 0, 0]));
expect("tabs that hold nothing", "Vor ∅ Nach @1:0", backspace(betweenLines(tabs(["Tab 1", empty("a")], ["Tab 2", empty("b")])), [1, 0, 1, 0]));
expect("…from the second", "Vor ∅ Nach @1:0", backspace(betweenLines(tabs(["Tab 1", empty("a")], ["Tab 2", empty("b")])), [1, 1, 1, 0]));
expect("an empty tab before one with text", "nothing", backspace(betweenLines(tabs(["Tab 1", empty("a")], ["Tab 2", paragraph("b", "B")])), [1, 0, 1, 0]));
expect("empty tabs, one renamed", "nothing", backspace(betweenLines(tabs(["Tab 1", empty("a")], ["Notizen", empty("b")])), [1, 0, 1, 0]));
expect("a table that holds nothing", "Vor ∅ Nach @1:0", backspace(betweenLines(table(empty("a"), empty("b"))), [1, 0, 1, 0]));
expect("…in a callout", "Vor callout(∅) Nach @1.0:0", backspace(betweenLines(callout(table(empty("a"), empty("b")))), [1, 0, 0, 0, 0]));
expect("an empty cell beside one with text", "nothing", backspace(betweenLines(table(empty("a"), paragraph("b", "B"))), [1, 0, 0, 0]));
const synced: JSONContent = { type: "transclusionSource", attrs: { id: "s" }, content: [empty("s1")] };
expect("a synced block that holds nothing stays: other pages may show it", "nothing", backspace(betweenLines(synced), [1, 0]));
expect("…and so do columns with one", "nothing", backspace(betweenLines(columns([empty("a")], [synced])), [1, 0, 0]));
expect("…and the one in a toggle that goes", "Vor ∅ transclusionSource(∅) Nach @1:0", backspace(betweenLines(toggle(true, "", synced)), [1, 0]));
// Asked ahead for a line emptied since: the engine still holds its text, which doesn't count, unlike another column's.
expect("what Backspace does, asked ahead", [{ kind: "plain" }, { kind: "none" }],
  [true, false].map((emptied) => backspacePlan(betweenLines(columns([paragraph("a", "A")], [empty("b")])), { id: "a" }, emptied)));
expect("…beside a column with text", { kind: "none" }, backspacePlan(betweenLines(columns([paragraph("a", "A")], [paragraph("b", "B")])), { id: "a" }, true));

// An empty code block becomes a paragraph where it is, as on the web; with code, the key is the text view's.
expect("an empty code block", "Vor ∅ Nach @1:0", backspace(page(paragraph("v", "Vor"), code(), paragraph("n", "Nach")), [1]));
expect("the page's only block, an empty code block", "∅ @0:0", backspace(page(code()), [0]));
expect("an empty code block in an item", "bulletList(Eins/∅) @0.0.1:0", backspace(page(list(item(paragraph("a", "Eins"), code()))), [0, 0, 1]));
expect("a code block with code", "nothing", backspace(page(paragraph("v", "Vor"), code("let a = 1")), [1]));

// A collaborator's words in the line since the app's input began (`base`): Backspace and Return decide with them, as the
// engine holds the line, not with the app's copy, which lags behind their typing.
const backspaced = (doc: PMNode, json: JSONContent, base: JSONContent) => {
  const result = backspaceEdit(schema, doc, { id: json.attrs!.id as string }, json, base);
  return run(doc, result === null ? null : result?.edit);
};
expect("Backspace joins a collaborator's words too", "EinsZwei und mehr @0:4",
  backspaced(page(paragraph("a", "Eins"), paragraph("b", "Zwei und mehr")), paragraph("b", "Zwei"), paragraph("b", "Zwei")));
expect("…with the app's own input", "EinsZwei! und mehr @0:4",
  backspaced(page(paragraph("a", "Eins"), paragraph("b", "Zwei und mehr")), paragraph("b", "Zwei!"), paragraph("b", "Zwei")));
expect("a line a collaborator typed into joins, not as empty", "Einsneu @0:4",
  backspaced(page(paragraph("a", "Eins"), paragraph("b", "neu")), paragraph("b"), paragraph("b")));
expect("…and stays after an image, which goes", "neu @0:0", backspaced(page(image, paragraph("b", "neu")), paragraph("b"), paragraph("b")));
expect("…and leaves the list with their words, as a first item with text does", "neu bulletList(Zwei) @0:0",
  backspaced(page(list(item(paragraph("b", "neu")), item(paragraph("c", "Zwei")))), paragraph("b"), paragraph("b")));
const typedCode = page(paragraph("a", "Eins"), code("neu"));
expect("a code block the app has empty and a collaborator typed into stays code", "nothing",
  run(typedCode, ((result) => (result === null ? null : result?.edit))(backspaceEdit(schema, typedCode, { path: [1], type: "codeBlock" }, code(), code()))));
expect("both typed at the same place: both stay", "EinsZwei?! @0:4",
  backspaced(page(paragraph("a", "Eins"), paragraph("b", "Zwei!")), paragraph("b", "Zwei?"), paragraph("b", "Zwei")));
expect("both changed the same letter: refused", "refused",
  backspaced(page(paragraph("a", "Eins"), paragraph("b", "Zwex")), paragraph("b", "Zwea"), paragraph("b", "Zwei")));
expect("Return on an empty item a collaborator typed into: refused, their words stay (it didn't leave the list)", "refused",
  run(page(list(item(paragraph("a", "Eins")), item(paragraph("b", "neu")))),
    enterEdit(schema, page(list(item(paragraph("a", "Eins")), item(paragraph("b", "neu")))), { id: "b" }, paragraph("b"), [], paragraph("b"))));
expect("Return with a collaborator's change after the cursor: refused, the new line would go on without it", "refused",
  run(page(paragraph("a", "EinsZwei und mehr")),
    enterEdit(schema, page(paragraph("a", "EinsZwei und mehr")), { id: "a" }, paragraph("a", "Eins"), text("Zwei"), paragraph("a", "EinsZwei"))));
expect("Return in a toggle's title with their change after the cursor: it stays in the title, which keeps its text",
  "details(>TiTel und mehr, detailsContent(∅, Inhalt)) @0.1.0:0",
  run(page(toggle(true, "TiTel und mehr", paragraph("i", "Inhalt"))), enterEdit(schema, page(toggle(true, "TiTel und mehr", paragraph("i", "Inhalt"))),
    { path: [0, 0], type: "detailsSummary" }, { type: "detailsSummary", content: text("Ti") }, text("Tel"), { type: "detailsSummary", content: text("TiTel") })));
expect("…before the cursor: their change stays in the line", "Vorher Eins Zwei @1:0",
  run(page(paragraph("a", "Vorher EinsZwei")),
    enterEdit(schema, page(paragraph("a", "Vorher EinsZwei")), { id: "a" }, paragraph("a", "Eins"), text("Zwei"), paragraph("a", "EinsZwei"))));

// What the app shows at once, before the engine has done it.
const plans = page(paragraph("a", "Eins"), paragraph("e", "Zwei"), list(item(paragraph("b")), item(paragraph("c", "Drei"))), image, paragraph("d"), code());
expect("plans", [["join", [0]], ["leave", "leave"], ["join", [2, 0, 0]], ["select", "removeBefore"], ["plain", "none"]], [[1], [2, 0, 0], [2, 1, 0], [4], [5]].map((path) => {
  const empty = backspacePlan(plans, { path }, true)!, typed = backspacePlan(plans, { path }, false)!;
  return empty.kind === "join" ? [empty.kind, empty.path] : [empty.kind, typed.kind];
}));

const afterList = page(list(item(paragraph("a", "Eins"))), paragraph("b"));
expect("plans after a list", [{ kind: "join", path: [0, 0, 0] }, { kind: "join", path: [0, 0, 0] }],
  [true, false].map((empty) => backspacePlan(afterList, { path: [1] }, empty)));

// "/Heading" in an item's only line: the line leaves the list as the heading, the cursor at its end.
const items = page(list(item(paragraph("a", "Eins")), item(paragraph("b", "Zwei"))));
expect("a heading out of a list", "bulletList(Eins) #Zwei @1:4", run(items, liftLineEdit(schema, items, { id: "b" }, heading("b", "Zwei"))));
const lines = page(list(item(paragraph("a", "Eins"), paragraph("b", "Zwei"))));
expect("a heading for an item holding more", "refused", run(lines, liftLineEdit(schema, lines, { id: "b" }, heading("b", "Zwei"))));

// Several lines pasted at once (`enterLinesEdit`): each goes where Return puts it, as key by key before, in one edit.
// The cursor goes to the last line's start; the app puts it where the paste ends.
const middle = page(paragraph("a", "xyz"), paragraph("n", "Danach"));
expect("lines into a paragraph's middle", "xyA B Cz Danach @2:0", paste(middle, [0], 2, "A\nB\nC"));
expect("lines into an item", "bulletList(Eins, Zwei, Drei) @0.2.0:0", paste(page(list(item(paragraph("a", "Eins")))), [0, 0, 0], 4, "\nZwei\nDrei"));
expect("lines into a task", "taskList(Eins, Zwei, Drei) @0.2.0:0",
  paste(page({ type: "taskList", content: [task(paragraph("a", "Eins"))] }), [0, 0, 0], 4, "\nZwei\nDrei"));
expect("lines into a quote", "blockquote(Eins, Zwei, Drei) @0.2:0", paste(page(quote(paragraph("a", "Eins"))), [0, 0], 4, "\nZwei\nDrei"));
expect("lines after a heading", "#Eins Zwei Drei @2:0", paste(page(heading("h", "Eins")), [0], 4, "\nZwei\nDrei"));
// The same pages key by key: every rule of Return holds, also for empty lines, which leave a list as two Returns do.
const cases: [string, PMNode, number[], number, string][] = [
  ["a paragraph's middle", middle, [0], 2, "A\nB\nC"],
  ["an item, with an empty line", page(list(item(paragraph("a", "Eins")))), [0, 0, 0], 4, "\n\nZwei"],
  ["an item, with two empty lines", page(list(item(paragraph("a", "Eins")), item(paragraph("b", "Zwei")))), [0, 0, 0], 4, "\n\n\nDrei"],
  ["an item, ending with two empty lines", page(list(item(paragraph("a", "Eins")))), [0, 0, 0], 4, "\n\n"],
  ["a callout", page(callout(paragraph("a", "Eins"))), [0, 0], 4, "\nZwei\n\nDrei"],
  ["a table cell", page({ type: "table", content: [{ type: "tableRow", content: [{ type: "tableCell", content: [paragraph("a", "AB")] }] }] }),
    [0, 0, 0, 0], 1, "1\n2\n3"],
];
for (const [name, doc, path, before, pasted] of cases) expect(`lines into ${name}, as key by key`, keyed(doc, path, before, pasted), paste(doc, path, before, pasted));
// A toggle's title keeps its first line (the app puts what was after the cursor there too, as Return keeps the title
// whole); the others go into its content, open, or after it, closed. Key by key they all ran together in the title.
expect("lines into an open toggle's title", "details(>Titel, detailsContent(Eins, Zwei, Inhalt)) @0.1.1:0",
  paste(page(toggle(true, "Titel", paragraph("i", "Inhalt"))), [0, 0], 5, "\nEins\nZwei"));
expect("one line into an open toggle's title", "details(>Titel, detailsContent(Eins, Inhalt)) @0.1.0:0",
  paste(page(toggle(true, "Titel", paragraph("i", "Inhalt"))), [0, 0], 5, "\nEins"));
const titled = page(toggle(true, "Titel", paragraph("i", "Inhalt")));
expect("lines into a toggle's title, its rest kept in it", "details(>TiAtel, detailsContent(B, Inhalt)) @0.1.0:0",
  run(titled, enterLinesEdit(schema, titled, { path: [0, 0], type: "detailsSummary" }, { type: "detailsSummary", content: text("TiAtel") },
    [text("B")], block(titled, [0, 0]).json)));
expect("lines into a closed toggle's title", "details(>Titel, detailsContent(Inhalt)) Eins Zwei @2:0",
  paste(page(toggle(false, "Titel", paragraph("i", "Inhalt"))), [0, 0], 5, "\nEins\nZwei"));
// Many lines: one edit, every line in its place.
const many = Array.from({ length: 200 }, (_, index) => `Zeile ${index + 1}`);
const pasted = paste(page(paragraph("a")), [0], 0, many.join("\n"));
expect("200 lines in one edit", [many.join(" "), "@199:0"], [pasted.slice(0, pasted.lastIndexOf(" @")), pasted.slice(pasted.lastIndexOf(" @") + 1)]);

// A line with inline code made bold: the app's text has both on the code until the engine's version is back, which has the
// code alone (`settleMarks`). The key goes through all the same, as no collaborator changed anything.
const styled = (...parts: [string, ...string[]][]): JSONContent[] =>
  parts.map(([value, ...marks]) => ({ type: "text", text: value, ...(marks.length ? { marks: marks.map((type) => ({ type })) } : {}) }));
const styledLine = (...parts: [string, ...string[]][]): JSONContent => ({ type: "paragraph", attrs: { id: "s" }, content: styled(...parts) });
const inApp = styledLine(["run ", "bold"], ["npm", "code", "bold"], [" now", "bold"]);
const inEngine = page(paragraph("a", "Eins"), styledLine(["run ", "bold"], ["npm", "code"], [" now", "bold"]));
expect("Return before code made bold", "Eins ru n npm now @2:0", run(inEngine,
  enterEdit(schema, inEngine, { id: "s" }, styledLine(["ru", "bold"]), styled(["n ", "bold"], ["npm", "code", "bold"], [" now", "bold"]), inApp)));
expect("Return in code made bold, with a letter typed", "Eins run nxp m now @2:0", run(inEngine,
  enterEdit(schema, inEngine, { id: "s" }, styledLine(["run ", "bold"], ["nxp", "code", "bold"]), styled(["m", "code", "bold"], [" now", "bold"]), inApp)));
expect("Backspace before code made bold", "Einsrunnpm now @0:4", run(inEngine,
  backspaceEdit(schema, inEngine, { id: "s" }, styledLine(["run", "bold"], ["npm", "code", "bold"], [" now", "bold"]), inApp)?.edit));
// The same where the page itself holds both (written by something else).
const stored = page(paragraph("a", "Eins"), inApp);
expect("Return in a stored line with bold code", "Eins ru n npm now! @2:0", run(stored,
  enterEdit(schema, stored, { id: "s" }, styledLine(["ru", "bold"]), styled(["n ", "bold"], ["npm", "code", "bold"], [" now!", "bold"]), inApp)));
expect("Backspace in a stored line with bold code", "Einsrun npm now! @0:4", run(stored,
  backspaceEdit(schema, stored, { id: "s" }, styledLine(["run ", "bold"], ["npm", "code", "bold"], [" now!", "bold"]), inApp)?.edit));

if (differences) {
  console.log(`${differences} difference(s)`);
  process.exit(1);
}
console.log("Return and Backspace go where the app's editor puts them.");
