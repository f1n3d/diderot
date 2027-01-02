// Checks the edits of a selection over several blocks (src/ranges.ts) against what Docmost 0.98.2's web editor made of
// the same page and selection on 2026-12-23. Exits with 1 on any difference.
//
// Pages are written as their blocks: a text block as its text ("∅" when empty, a heading with "#" per level, code in
// backticks, a toggle's title with ">"; bold in asterisks, a footnote's number as "¹"), a list item as its blocks joined by "/", another block as its
// type with its children in brackets. The selected text follows in quotes, a line per block; a cursor as "@path:offset".
import { Editor, type JSONContent } from "@tiptap/core";
import type { Node as PMNode } from "@tiptap/pm/model";
import type { Kind } from "../src/conversions";
import { editRange, rangeState, selectionEnds, type RangeEdit, type RangeEnd } from "../src/ranges";
import { editorOptions, schemaExtensions } from "../src/schema";
import { locate, positionOf } from "../src/steps";

let differences = 0;
function expect(name: string, want: unknown, have: unknown) {
  if (JSON.stringify(want) === JSON.stringify(have)) return;
  differences++;
  console.log(`✗ ${name}\n  want: ${JSON.stringify(want)}\n  have: ${JSON.stringify(have)}`);
}

const text = (value: string, ...marks: string[]): JSONContent => ({ type: "text", text: value, ...(marks.length ? { marks: marks.map((type) => ({ type })) } : {}) });
const p = (...content: (JSONContent | string)[]): JSONContent => ({ type: "paragraph", content: content.map((part) => (typeof part === "string" ? text(part) : part)) });
const h = (value: string): JSONContent => ({ type: "heading", attrs: { level: 1 }, content: [text(value)] });
const li = (...content: JSONContent[]): JSONContent => ({ type: "listItem", content });
const ul = (...content: JSONContent[]): JSONContent => ({ type: "bulletList", content });
const quote = (...content: JSONContent[]): JSONContent => ({ type: "blockquote", content });
const rule: JSONContent = { type: "horizontalRule" };
const table: JSONContent = { type: "table", content: [{ type: "tableRow", content: [{ type: "tableCell", content: [p("Zelle")] }] }] };

function describe(node: PMNode): string {
  if (node.isTextblock) {
    let content = "";
    node.forEach((child) => { const shown = child.type.name === "footnoteReference" ? "¹" : child.text; content += child.marks.some((mark) => mark.type.name === "bold") ? `*${shown}*` : shown; });
    const line = content || "∅";
    return node.type.name === "heading" ? "#".repeat(node.attrs.level) + line : node.type.name === "codeBlock" ? `\`${line}\`` : node.type.name === "detailsSummary" ? `>${line}` : line;
  }
  if (node.isAtom) return node.type.name;
  const children: string[] = [];
  node.forEach((child) => children.push(describe(child)));
  if (node.type.name === "listItem") return children.join("/");
  if (node.type.name === "taskItem") return (node.attrs.checked ? "☑" : "☐") + children.join("/");
  return node.type.name === "doc" ? children.join(" ") : `${node.type.name}(${children.join(", ")})`;
}

const open = (content: JSONContent[]) => new Editor({ ...editorOptions, element: null, extensions: schemaExtensions, content: { type: "doc", content } });
type End = [path: number[], offset?: number];
const end = ([path, offset]: End): RangeEnd => ({ target: { path }, offset });

/** The page after the edits, each on the selection the one before left, and that selection. */
function run(content: JSONContent[], from: End, to: End, ...edits: RangeEdit[]): string {
  const editor = open(content);
  let start = end(from), stop = end(to), shown = "";
  for (const edit of edits) {
    const tr = editor.state.tr;
    if (!editRange(editor, tr, start, stop, edit)) return "refused";
    tr.doc.check();
    const ends = selectionEnds(tr.doc, tr.selection, (pos) => pos);
    if (!ends) shown = "nothing";
    else if (JSON.stringify(ends.from) === JSON.stringify(ends.to)) shown = `@${ends.from.path.join(".")}:${ends.from.offset}`;
    else {
      const at = ({ path, offset }: { path: number[]; offset: number }) => {
        const { node, pos } = locate(tr.doc, { path })!;
        return pos + 1 + positionOf(node.content, offset)!;
      };
      shown = JSON.stringify(tr.doc.textBetween(at(ends.from), at(ends.to), "|"));
      [start, stop] = [{ target: { path: ends.from.path }, offset: ends.from.offset }, { target: { path: ends.to.path }, offset: ends.to.offset }];
    }
    editor.view.dispatch(tr);
  }
  return `${describe(editor.state.doc)} ${shown}`;
}
const convert = (kind: Kind): RangeEdit => ({ op: "convert", kind });
const bold: RangeEdit = { op: "toggleMark", type: "bold" };

// "Erster |Absatz mit Text." to "Punkt| zwei": a line and half a list.
const mixed = [p("Erster Absatz mit Text."), ul(li(p("Punkt eins")), li(p("Punkt zwei")), li(p("Punkt drei"))), p("Letzter Absatz mit Text.")];
const inMixed: [End, End] = [[[0], 7], [[1, 1, 0], 5]];
const sameMixed = "\"Absatz mit Text.|Punkt eins|Punkt\"";
const wrapped = "Erster Absatz mit Text., bulletList(Punkt eins, Punkt zwei, Punkt drei)";
for (const [kind, want] of [
  ["heading1", `#Erster Absatz mit Text. bulletList(Punkt eins, Punkt zwei, Punkt drei) Letzter Absatz mit Text. ${sameMixed}`],
  ["bulletList", `bulletList(Erster Absatz mit Text./bulletList(Punkt eins, Punkt zwei, Punkt drei)) Letzter Absatz mit Text. ${sameMixed}`],
  ["orderedList", `orderedList(Erster Absatz mit Text./bulletList(Punkt eins, Punkt zwei, Punkt drei)) Letzter Absatz mit Text. ${sameMixed}`],
  ["taskList", `taskList(☐Erster Absatz mit Text./bulletList(Punkt eins, Punkt zwei, Punkt drei)) Letzter Absatz mit Text. ${sameMixed}`],
  ["quote", `blockquote(${wrapped}) Letzter Absatz mit Text. ${sameMixed}`],
  ["callout", `callout(${wrapped}) Letzter Absatz mit Text. ${sameMixed}`],
  ["syncedBlock", `transclusionSource(${wrapped}) Letzter Absatz mit Text. ${sameMixed}`],
  ["toggle", `details(>∅, detailsContent(${wrapped})) Letzter Absatz mit Text. @0.0:0`],
  ["codeBlock", `\`Erster Absatz mit Text.\` bulletList(Punkt eins, Punkt zwei, Punkt drei) Letzter Absatz mit Text. ${sameMixed}`],
] as [Kind, string][]) expect(`a line and half a list into ${kind}`, want, run(mixed, ...inMixed, convert(kind)));
expect("a line and half a list deleted", "Erster  zwei bulletList(Punkt drei) Letzter Absatz mit Text. @0:7", run(mixed, ...inMixed, { op: "delete" }));

// "Ein|s eins." to "Drei| drei.": a heading and two lines, one with bold text.
const lines = [h("Eins eins."), p("Zwei ", text("zwei", "bold"), "."), p("Drei drei."), p("Vier vier.")];
const inLines: [End, End] = [[[0], 3], [[2], 4]];
const sameLines = "\"s eins.|Zwei zwei.|Drei\"";
for (const [kind, want] of [
  ["paragraph", `Eins eins. Zwei *zwei*. Drei drei. Vier vier. ${sameLines}`],
  ["heading1", `#Eins eins. #Zwei *zwei*. #Drei drei. Vier vier. ${sameLines}`],
  ["codeBlock", `\`Eins eins.\` \`Zwei zwei.\` \`Drei drei.\` Vier vier. ${sameLines}`],
  ["bulletList", `bulletList(Eins eins., Zwei *zwei*., Drei drei.) Vier vier. ${sameLines}`],
  ["orderedList", `orderedList(Eins eins., Zwei *zwei*., Drei drei.) Vier vier. ${sameLines}`],
  ["quote", `blockquote(Eins eins., Zwei *zwei*., Drei drei.) Vier vier. ${sameLines}`],
  ["callout", `callout(#Eins eins., Zwei *zwei*., Drei drei.) Vier vier. ${sameLines}`],
  ["syncedBlock", `transclusionSource(#Eins eins., Zwei *zwei*., Drei drei.) Vier vier. ${sameLines}`],
  ["toggle", "details(>∅, detailsContent(#Eins eins., Zwei *zwei*., Drei drei.)) Vier vier. @0.0:0"],
] as [Kind, string][]) expect(`a heading and two lines into ${kind}`, want, run(lines, ...inLines, convert(kind)));
expect("a heading and two lines deleted", "#Ein drei. Vier vier. @0:3", run(lines, ...inLines, { op: "delete" }));

// "Pun|kt eins" to "Punk|t drei": a list with one in it.
const nested = [p("Vorher."), ul(li(p("Punkt eins")), li(p("Punkt zwei"), ul(li(p("Innen eins")))), li(p("Punkt drei"))), p("Nachher.")];
const inNested: [End, End] = [[[1, 0, 0], 3], [[1, 2, 0], 4]];
const sameNested = "\"kt eins|Punkt zwei|Innen eins|Punk\"";
const list = "Vorher. bulletList(Punkt eins, Punkt zwei/bulletList(Innen eins), Punkt drei) Nachher.";
for (const [kind, want] of [
  ["paragraph", `${list} ${sameNested}`],
  ["heading1", `Vorher. #Punkt eins #Punkt zwei #Innen eins #Punkt drei Nachher. ${sameNested}`],
  ["taskList", `Vorher. taskList(☐Punkt eins, ☐Punkt zwei/taskList(☐Innen eins), ☐Punkt drei) Nachher. ${sameNested}`],
  ["orderedList", `Vorher. orderedList(Punkt eins, Punkt zwei/bulletList(Innen eins), Punkt drei) Nachher. ${sameNested}`],
  ["bulletList", `Vorher. Punkt eins Punkt zwei bulletList(Innen eins) Punkt drei Nachher. ${sameNested}`],
  ["codeBlock", `Vorher. \`Punkt eins\` \`Punkt zwei\` \`Innen eins\` \`Punkt drei\` Nachher. ${sameNested}`],
  ["quote", `${list} ${sameNested}`], ["callout", "refused"], ["toggle", "refused"], ["syncedBlock", "refused"],
] as [Kind, string][]) expect(`a list into ${kind}`, want, run(nested, ...inNested, convert(kind)));

const headings = [h("Eins eins."), h("Zwei zwei."), h("Drei drei."), p("Vier vier.")];
expect("headings into heading1", `Eins eins. Zwei zwei. Drei drei. Vier vier. ${sameLines}`, run(headings, ...inLines, convert("heading1")));
expect("headings into heading2", `##Eins eins. ##Zwei zwei. ##Drei drei. Vier vier. ${sameLines}`, run(headings, ...inLines, convert("heading2")));

// Half a quote, a line, a divider and half a line.
const around = [quote(p("Eins eins."), p("Zwei zwei.")), p("Drei drei."), rule, p("Vier vier."), p("Letzter.")];
const inAround: [End, End] = [[[0, 1], 3], [[3], 4]];
const sameAround = "\"i zwei.|Drei drei.|Vier\"";
const inside = "blockquote(Eins eins., Zwei zwei.), Drei drei., horizontalRule, Vier vier.";
for (const [kind, want] of [
  ["heading1", `blockquote(Eins eins., #Zwei zwei.) #Drei drei. horizontalRule #Vier vier. Letzter. ${sameAround}`],
  ["taskList", `blockquote(Eins eins.) taskList(☐Zwei zwei., ☐Drei drei./horizontalRule, ☐Vier vier.) Letzter. ${sameAround}`],
  ["bulletList", `blockquote(Eins eins.) bulletList(Zwei zwei., Drei drei./horizontalRule, Vier vier.) Letzter. ${sameAround}`],
  ["quote", `blockquote(${inside}) Letzter. ${sameAround}`],
  ["callout", `callout(${inside}) Letzter. ${sameAround}`],
  ["syncedBlock", `transclusionSource(${inside}) Letzter. ${sameAround}`],
  ["toggle", `details(>∅, detailsContent(${inside})) Letzter. @0.0:0`],
  ["codeBlock", `blockquote(Eins eins., \`Zwei zwei.\`) \`Drei drei.\` horizontalRule \`Vier vier.\` Letzter. ${sameAround}`],
] as [Kind, string][]) expect(`half a quote, a divider and lines into ${kind}`, want, run(around, ...inAround, convert(kind)));

expect("all items deleted", "Erster Absatz mit Text. Letzter Absatz mit Text. @1:0", run(mixed, [[1, 0, 0], 0], [[1, 2, 0], 10], { op: "delete" }));
expect("from an item into the line below deleted", "Erster Absatz mit Text. bulletList(Punkt eins, Punzter Absatz mit Text.) @1.1.0:3",
  run(mixed, [[1, 1, 0], 3], [[2], 3], { op: "delete" }));
const code = [p("Eins ", text("eins", "bold"), "."), { type: "codeBlock", content: [text("let x")] }, p(text("Drei drei.", "bold")), p("Vier vier.")];
expect("over a code block deleted", "Ei* drei.* Vier vier. @0:2", run(code, [[0], 2], [[2], 4], { op: "delete" }));

// Bold: on where some isn't, off where all is; code takes none.
expect("some bold", `#Ein*s eins.* *Zwei zwei.* *Drei* drei. Vier vier. ${sameLines}`, run(lines, ...inLines, bold));
expect("bold twice", `#Eins eins. Zwei zwei. Drei drei. Vier vier. ${sameLines}`, run(lines, ...inLines, bold, bold));
expect("a color set and taken away", describe(open(lines).state.doc) + " " + sameLines,
  run(lines, ...inLines, { op: "setMark", type: "textStyle", attrs: { color: "#ff0000" } }, { op: "setMark", type: "textStyle" }));

// Blocks taken whole: a table, a divider, all there is.
expect("into a table deleted", "Ein Nach @0:3", run([p("Eins"), table, p("Nach")], [[0], 3], [[1]], { op: "delete" }));
expect("a divider and half a line deleted", "Eins rei @1:0", run([p("Eins"), rule, p("Drei")], [[1]], [[2], 1], { op: "delete" }));
expect("everything deleted", "∅ @0:0", run([table, rule], [[0]], [[1]], { op: "delete" }));
expect("a line and a table into a callout", "callout(Eins, table(tableRow(tableCell(Zelle)))) \"ns|Zelle\"", run([p("Eins"), table], [[0], 2], [[1]], convert("callout")));

// What the toolbar shows, and what is refused.
const shown = (content: JSONContent[], from: End, to: End) => rangeState(open(content), end(from), end(to));
expect("a list's kinds", ["heading1", "heading2", "heading3", "bulletList", "orderedList", "taskList", "codeBlock"], shown(nested, ...inNested)?.kinds);
expect("marks all have", ["bold"], shown([p(text("Eins", "bold")), p(text("Zwei", "bold", "italic"))], [[0], 1], [[1], 2])?.marks.map((mark) => mark.type));
expect("alignment", ["left", null], [shown(lines, ...inLines)?.align, shown([{ ...p("Eins"), attrs: { textAlign: "center" } }, p("Zwei")], [[0], 1], [[1], 2])?.align]);
expect("a wrong alignment", "thrown", (() => { try { return run(lines, ...inLines, { op: "align", align: "x" }); } catch { return "thrown"; } })());
expect("changed since", undefined, rangeState(open(lines), { ...end(inLines[0]), expected: h("Eins neu.") }, end(inLines[1])));
expect("past the text", "refused", run(lines, [[0], 3], [[2], 40], { op: "delete" }));
expect("the end first", "refused", run(lines, [[2], 4], [[0], 3], { op: "delete" }));

// The app counts a footnote's number 1, as every inline node, ProseMirror 2 and more with text in it: a cut behind one took
// a letter more than was selected, and one that ended there left a letter. Each number here stands for two of them.
const number = (id: string, ...content: JSONContent[]): JSONContent => ({ type: "footnoteReference", attrs: { "data-id": id }, content });
const numbered = [p("ab", number("a"), number("b", text("2")), "cdef"), p("gh", number("c"), "ij")];
expect("deleted from behind footnotes to behind one", "ab¹¹cdj @0:6", run(numbered, [[0], 6], [[1], 4], { op: "delete" }));
expect("deleted from between footnotes to before one", "ab¹¹ij @0:3", run(numbered, [[0], 3], [[1], 2], { op: "delete" }));
expect("bold from behind footnotes to the next line's end, twice", "ab¹¹cdef gh¹ij \"ef|ghij\"", run(numbered, [[0], 6], [[1], 5], bold, bold));
expect("bold from behind footnotes", "ab¹¹cd*ef* *gh*¹ij \"ef|gh\"", run(numbered, [[0], 6], [[1], 2], bold));
expect("an end past the line's text", "refused", run(numbered, [[0], 6], [[1], 6], { op: "delete" }));

if (differences) process.exit(1);
console.log("Edits of several blocks do what the web editor does.");
