#!/usr/bin/env python3
"""The server checks of Tools/run-uitests.sh: what of the tests' typing and tapping reached the dev instance, read through
the API (Tools/dev_api.py signs in).

    Tools/uitest_checks.py <page> <stamp> <version> <integrations> <day the run started>

Each check names its test; those of tests that didn't run are left out (ONLY). The pages Tools/uitest_pages.py made come in
the tests' environment (TEST_RUNNER_DOCMOST_UITEST_…); without its page a test skips, and so do its checks. A check
function yields (test, label, passed) and cleans up after its last one. It ends with 1 if a check failed, with 2 if one
broke: which tests it would have found is unknown then.
"""
import datetime
import json
import os
import re
import sys
import traceback

from dev_api import Api, ApiError, session

# The tests the run selected (ONLY, also set by AREA): a class ("HomeUITests") or one of its tests
# ("TypingUITests/test16_ExitListKeepsKeyboard"). None selected: the whole suite ran.
SELECTED = [test for test in os.environ.get("ONLY", "").split(",") if test]


def ran(name, selected=None):
    """Whether the test `name` ("TypingUITests/test1_TapParagraphTypeAndBold"), or a test of the class `name`, was part of
    the run."""
    selected = SELECTED if selected is None else selected
    return not selected or any(name == s or name.startswith(s + "/") or s.startswith(name + "/") for s in selected)


def at_least(version, *parts):
    """Whether the server's `version` ("0.98.1", empty if unknown) is `parts` or newer. A patch release counts only against
    a version that names its patch."""
    found = [int(part) for part in version.split(".") if part.isdigit()]
    return len(found) >= len(parts) and tuple(found[:len(parts)]) >= parts


# A document's nodes

def text(node):
    """All text in the node."""
    node = node or {}
    return (node.get("text") or "") + "".join(text(child) for child in node.get("content") or [])


def nodes(node, kind):
    """The node and those in it, however deep, of the type `kind`."""
    found = [node] if node.get("type") == kind else []
    for child in node.get("content") or []:
        found += nodes(child, kind)
    return found


def attrs(node):
    return node.get("attrs") or {}


def lines_of(blocks):
    """The page at a glance: a paragraph's text, another block's type, without the empty lines at the end."""
    lines = [text(b) if b.get("type") == "paragraph" else b.get("type") for b in blocks]
    while lines and lines[-1] == "":
        lines.pop()
    return lines


class Run:
    def __init__(self, page, stamp, version, integrations, started):
        self.page, self.stamp, self.version, self.started = page, stamp, version, started
        self.integrations = integrations.split(",")
        self.call = session().call
        self.contents = {}

    def fixture(self, key):
        """What Tools/uitest_pages.py made as `key`, empty if nothing."""
        return os.environ.get("TEST_RUNNER_DOCMOST_UITEST_" + key, "")

    def content(self, page):
        """The page's document, read once."""
        if page not in self.contents:
            self.contents[page] = self.call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}
        return self.contents[page]

    def blocks(self, page):
        return self.content(page).get("content") or []


CHECKS = []


def check(function):
    CHECKS.append(function)
    return function


@check
def typed_text(run):
    """What was typed and tapped into the test page itself."""
    stamp, doc, blocks = run.stamp, run.content(run.page), run.blocks(run.page)
    runs = [(n.get("text", ""), n.get("marks") or []) for n in nodes(doc, "text")]
    def has(value, mark=None):
        return any(value in t and (mark is None or any(m.get("type") == mark for m in marks)) for t, marks in runs)
    def block_text(needle):
        """The text of the first block that holds `needle`."""
        return next((text(b) for b in blocks if needle in text(b)), "")
    def first_index(needle):
        return next((n for n, b in enumerate(blocks) if needle in text(b)), 999)
    def top_index(kind, value):
        return next((n for n, b in enumerate(blocks) if b.get("type") == kind and text(b) == value), -1)
    def lines_from(value, count):
        """The first blocks from the paragraph `value` on that are no empty line, each as its type and text."""
        return [(b.get("type"), text(b)) for b in blocks[max(top_index("paragraph", value), 0):] if b.get("type") != "paragraph" or text(b)][:count]
    def block_at(n):
        return blocks[n] if 0 <= n < len(blocks) else {}
    def marks_of(value):
        """The marks of each text node that is exactly `value`."""
        return [marks for t, marks in runs if t == value]
    def has_mention(label):
        return any(attrs(n).get("label") == label for n in nodes(doc, "mention"))
    def link_to(href):
        return any(m.get("type") == "link" and attrs(m).get("href") == href for _, marks in runs for m in marks)
    pasted = next((b for b in blocks if ("Verweis" + stamp) in text(b)), {})
    page_mentions = [n for n in nodes(pasted, "mention") if attrs(n).get("entityId") == run.page]
    # The items of all top-level bullet lists: bullet lists next to each other join, so a test finds its items, not its list.
    bullet_items = [i for b in blocks if b.get("type") == "bulletList" for i in b.get("content", [])]
    checks = [
        ("TypingUITests/test1_TapParagraphTypeAndBold", "Paragraph: Tipp" + stamp, has("Tipp" + stamp)),
        ("TypingUITests/test74_PastePageLink", "Paste: the link to the test page became its mention (paragraph with Verweis" + stamp + ")",
         len(page_mentions) == 1 and "http" not in text(pasted)),
        ("TypingUITests/test1_TapParagraphTypeAndBold", "Paragraph: Fett" + stamp + " bold", has("Fett" + stamp, "bold")),
        ("TypingUITests/test1_TapParagraphTypeAndBold", "Paragraph: cursor at the end (paragraph ends with Fett" + stamp + ")", block_text("Erster Absatz").endswith("Fett" + stamp)),
        ("TypingUITests/test2_AddParagraphTypeAndBold", "New paragraph: Neu" + stamp, has("Neu" + stamp)),
        ("TypingUITests/test87_ReturnAtLineStartKeepsText", "Return at the start of a line: it keeps Vorn" + stamp + ", an empty line above it",
         block_text("Vorn" + stamp) == "Vorn" + stamp and first_index("Vorn" + stamp) not in (0, 999)
         and text(blocks[first_index("Vorn" + stamp) - 1]) == ""),
        ("TypingUITests/test2_AddParagraphTypeAndBold", "New paragraph: NeuFett" + stamp + " bold", has("NeuFett" + stamp, "bold")),
        ("TypingUITests/test2_AddParagraphTypeAndBold", "New paragraph: Taste" + stamp + " bold from Cmd-B", has("Taste" + stamp, "bold")),
        ("TypingUITests/test3_TapListItemAndType", "List item: Liste" + stamp, has("Liste" + stamp)),
        ("TypingUITests/test4_NavigateAndEdit", "Reader path: Weg" + stamp, has("Weg" + stamp)),
        ("TypingUITests/test5_ReturnAndBackspace", "Return: separate paragraph Return" + stamp, any(block_text(t).strip() == "Return" + stamp for t in ["Return" + stamp])),
        ("TypingUITests/test5_ReturnAndBackspace", "Backspace: Merge" + stamp + " at the end of Letzter Absatz", block_text("Letzter Absatz").endswith("Merge" + stamp)),
        ("BlockMenuUITests/test7_DragBlock", "Drag: Letzter Absatz before Überschrift", first_index("Letzter Absatz") < first_index("Überschrift")),
        ("TableUITests/test8_TableInsertRow", "Table: 4 rows with Zelle" + stamp, any(b.get("type") == "table" and len(b.get("content", [])) == 4 for b in blocks) and has("Zelle" + stamp)),
        ("SlashMenuUITests/test9_SlashCommandQuote", "Slash: quote with Zitat" + stamp, any(b.get("type") == "blockquote" and ("Zitat" + stamp) in text(b) for b in blocks)),
        ("SlashMenuUITests/test40_CodeBlockLanguage", "Slash: code block keeps language swift with Sprache" + stamp, any(b.get("type") == "codeBlock" and attrs(b).get("language") == "swift" and ("Sprache" + stamp) in text(b) for b in blocks)),
        ("BlockMenuUITests/test41_ToggleContent", "Slash: toggle with title Klapp" + stamp + " and Inhalt" + stamp + " weiter in its content", any(b.get("type") == "details" and [text(c) for c in b.get("content", [])] == ["Klapp" + stamp, "Inhalt" + stamp + " weiter"] for b in blocks)),
        ("BlockMenuUITests/test103_CalloutIcon", "Callout: Symbol" + stamp + " keeps its emoji icon, OhneSymbol" + stamp + " has none after the delete key",
         [attrs(b).get("icon") for b in blocks if b.get("type") == "callout" and text(b) == "Symbol" + stamp] == ["\U0001F389"]
         and [attrs(b).get("icon") for b in blocks if b.get("type") == "callout" and text(b) == "OhneSymbol" + stamp] == [None]),
        ("BlockMenuUITests/test68_CalloutGrowsWithItsText", "Callout: long text Hinweis" + stamp + " in a callout", any(b.get("type") == "callout" and ("Hinweis" + stamp) in text(b) for b in blocks)),
        ("BlockMenuUITests/test43_ReturnInToggleTitle", "Toggle: Return after the title Titel" + stamp + " continues in its content with Zeile" + stamp, [[text(c) for c in b.get("content", [])] for b in blocks if b.get("type") == "details" and ("Titel" + stamp) in text(b)] == [["Titel" + stamp, "Zeile" + stamp]]),
        ("BlockMenuUITests/test45_CollapseToggle", "Toggle: Zu" + stamp + " with Versteckt" + stamp + " collapsed in the app is stored closed (open: false)", [(attrs(b).get("open"), [text(c) for c in b.get("content", [])]) for b in blocks if b.get("type") == "details" and ("Zu" + stamp) in text(b)] == [(False, ["Zu" + stamp, "Versteckt" + stamp])]),
        ("TypingUITests/test44_BackspaceJoinsListItems", "List: Backspace at the start of Unten" + stamp + " joins it into Oben" + stamp + ", one item left", [text(i) for i in bullet_items if ("Oben" + stamp) in text(i) or ("Unten" + stamp) in text(i)] == ["Oben" + stamp + "Unten" + stamp]),
        ("TypingUITests/test88_TrashDeletesListItem", "Trash in a checklist item: Weg" + stamp + " went with its item, Bleibt" + stamp + " alone in the list",
         [[text(c) for c in b.get("content", [])] for b in blocks if b.get("type") == "taskList" and ("Bleibt" + stamp) in text(b)] == [["Bleibt" + stamp]]),
        ("BlockMenuUITests/test89_KeyboardBarDeletesListAndCode", "Keyboard bar: the checklist with Ganz" + stamp + " and the code block Code" + stamp + " are gone, and Nach89" + stamp + " typed after them is there",
         not has("Ganz" + stamp) and not has("Auch" + stamp) and not has("Code" + stamp) and has("Nach89" + stamp)),
        ("BlockMenuUITests/test116_BlocksInACalloutDeleteOnTheirOwn", "Blocks in a callout: the callout with Kasten" + stamp + " stays, without the Draw.io block and the divider deleted through their own menus",
         [[c.get("type") for c in b.get("content", []) if c.get("type") != "paragraph"] for b in blocks if b.get("type") == "callout" and ("Kasten" + stamp) in text(b)] == [[]]),
        ("BlockMenuUITests/test91_ListItemsMoveAndDuplicateAlone", "Checklist items: Zweiter" + stamp + " dragged above Erster" + stamp + ", which Duplicate copied as an item",
         [[text(c) for c in b.get("content", [])] for b in blocks if b.get("type") == "taskList" and ("Erster" + stamp) in text(b)] == [["Zweiter" + stamp, "Erster" + stamp, "Erster" + stamp]]),
        ("BlockMenuUITests/test91_ListItemsMoveAndDuplicateAlone", "Numbered items: Zwei" + stamp + " dragged above Eins" + stamp + ", one list",
         [[text(c) for c in b.get("content", [])] for b in blocks if b.get("type") == "orderedList" and ("Eins" + stamp) in text(b)] == [["Zwei" + stamp, "Eins" + stamp]]),
        ("FormatUITests/test92_IndentAndOutdentListItems", "Indent: EbeneC" + stamp + "! is the one item of a list nested under EbeneB" + stamp + ", EbeneA" + stamp + " an item of its own",
         [[c.get("type") for c in i.get("content", [])] + [text(c) for c in i.get("content", [])] for i in bullet_items if ("EbeneB" + stamp) in text(i)]
         == [["paragraph", "bulletList", "EbeneB" + stamp, "EbeneC" + stamp + "!"]]
         and any(text(i) == "EbeneA" + stamp for i in bullet_items)),
        ("FormatUITests/test130_SelectAndCopySeveralItems", "Several items: Kopie1" + stamp + " to Kopie3" + stamp + " copied and pasted as items, each three times",
         [text(i) for i in bullet_items if text(i) in ["Kopie%d%s" % (n, stamp) for n in (1, 2, 3)]] == ["Kopie%d%s" % (n, stamp) for n in (1, 2, 3)] * 3),
        ("FormatUITests/test131_SelectionAcrossLinesIsTypedOverAndCut", "Several lines: cut from Anfang to Rest and pasted at the end, Ende" + stamp + " is left where they were",
         any(text(b) == " Ende" + stamp for b in blocks) and [text(b) for b in blocks].count("Mitte" + stamp) == 1
         and top_index("paragraph", " Ende" + stamp) < top_index("paragraph", "Mitte" + stamp)),
        ("FormatUITests/test132_FormatsAcrossLines", "Several lines: Fett1 to Fett3" + stamp + " are items in bold and red, linked and with one comment",
         all(any(text(i) == line for i in bullet_items) and [sorted(m.get("type") for m in marks) for marks in marks_of(line)] == [["bold", "comment", "link", "textStyle"]]
             for line in ["Fett%d%s" % (n, stamp) for n in (1, 2, 3)])),
        ("TypingUITests/test93_BackspaceLeavesQuoteCalloutAndToggle", "Backspace: Gehoben" + stamp + "! left its quote, and the callout below it is gone",
         top_index("paragraph", "Gehoben" + stamp + "!") >= 0 and not any(b.get("type") == "blockquote" and ("Gehoben" + stamp) in text(b) for b in blocks)
         and block_at(top_index("paragraph", "Gehoben" + stamp + "!") + 1).get("type") != "callout"),
        ("TypingUITests/test93_BackspaceLeavesQuoteCalloutAndToggle", "Backspace: the toggle of Aufgeloest" + stamp + " dissolved into a paragraph",
         top_index("paragraph", "Aufgeloest" + stamp) >= 0 and not any(b.get("type") == "details" and ("Aufgeloest" + stamp) in text(b) for b in blocks)),
        ("TypingUITests/test117_BackspaceRemovesTheBlockBefore", "Backspace: Linie" + stamp + " follows Vor" + stamp + " right after it, both dividers before it gone",
         top_index("paragraph", "Linie" + stamp) > 0 and text(block_at(top_index("paragraph", "Linie" + stamp) - 1)) == "Vor" + stamp),
        ("BlockMenuUITests/test126_EmptyToggleAndColumnsGo", "Empty blocks: a toggle and columns went by the trash and by Backspace, only the lines Vor… and Statt…" + stamp + " are left",
         lines_from("Vortoggle" + stamp, 4) == [("paragraph", word + kind + stamp) for kind in ("toggle", "columns") for word in ("Vor", "Statt")]),
        ("BlockMenuUITests/test128_EmptyTabsAndTableGo", "Empty blocks: tabs and a table went by the trash and by Backspace, only the lines Vor… and Statt…" + stamp + " are left",
         lines_from("Vortabs" + stamp, 4) == [("paragraph", word + kind + stamp) for kind in ("tabs", "table") for word in ("Vor", "Statt")]),
        ("TypingUITests/test129_TypingGoesOnThroughReturn", "Typing through Return: the paragraphs Eins, Zwei and Drei" + stamp + " (Backspace and an x at its end), the items Punkt and Noch" + stamp + ", Bauch" + stamp + " in the toggle Kopf" + stamp,
         lines_from("Eins" + stamp, 3) == [("paragraph", "Eins" + stamp), ("paragraph", "Zwei" + stamp), ("paragraph", "Drei" + stamp[:-1] + "x")]
         and [t for t in map(text, bullet_items) if t.startswith(("Punkt" + stamp, "Noch" + stamp))] == ["Punkt" + stamp, "Noch" + stamp]
         and [[text(c) for c in b.get("content", [])] for b in blocks if b.get("type") == "details" and ("Kopf" + stamp) in text(b)] == [["Kopf" + stamp, "Bauch" + stamp]]),
        ("FormatUITests/test94_MarkdownMarksTurnLines", "Markdown: a bullet item Mdliste" + stamp + ", typed in one go with its mark",
         any(text(i) == "Mdliste" + stamp for i in bullet_items)),
        ("FormatUITests/test94_MarkdownMarksTurnLines", "Markdown: heading 1 Mdkopf" + stamp + ", numbered item Mdzahl" + stamp + ", checklist item Mdhaken" + stamp + ", quote Mdzitat" + stamp,
         any(b.get("type") == "heading" and attrs(b).get("level") == 1 and text(b) == "Mdkopf" + stamp for b in blocks)
         and any(b.get("type") == "orderedList" and any(text(i) == "Mdzahl" + stamp for i in b.get("content", [])) for b in blocks)
         and any(b.get("type") == "taskList" and any(text(i) == "Mdhaken" + stamp for i in b.get("content", [])) for b in blocks)
         and any(b.get("type") == "blockquote" and text(b) == "Mdzitat" + stamp for b in blocks)),
        ("FormatUITests/test94_MarkdownMarksTurnLines", "Markdown: a code block Mdcode" + stamp + ", typed in one go with its mark",
         any(b.get("type") == "codeBlock" and text(b) == "Mdcode" + stamp for b in blocks)),
        ("FormatUITests/test94_MarkdownMarksTurnLines", "Markdown: a divider right before Mdnach" + stamp,
         top_index("paragraph", "Mdnach" + stamp) > 0 and block_at(top_index("paragraph", "Mdnach" + stamp) - 1).get("type") == "horizontalRule"),
        ("FormatUITests/test97_AlignAndIndentParagraph", "Toolbar: Zentriert" + stamp + " is a paragraph centered and indented two steps",
         [(attrs(b).get("textAlign"), attrs(b).get("indent")) for b in blocks
          if b.get("type") == "paragraph" and text(b) == "Zentriert" + stamp] == [("center", 2)]),
        ("FormatUITests/test98_TextAndHighlightColors", "Toolbar: Blau" + stamp + " in blue (textStyle #2563EB), Gruen" + stamp + " with the green highlight",
         [[(m.get("type"), attrs(m).get("color"), attrs(m).get("colorName")) for m in ms] for ms in marks_of("Blau" + stamp)] == [[("textStyle", "#2563EB", None)]]
         and [[(m.get("type"), attrs(m).get("color"), attrs(m).get("colorName")) for m in ms] for ms in marks_of("Gruen" + stamp)] == [[("highlight", "#7edb6c", "green")]]),
        ("TypingUITests/test99_HardwareKeysAsOnTheWeb", "Keys: Taste" + stamp + " is a heading 2 (Cmd-Alt-2)",
         top_index("heading", "Taste" + stamp) >= 0 and attrs(block_at(top_index("heading", "Taste" + stamp))).get("level") == 2),
        ("TypingUITests/test101_SystemUndoThroughTheHistory", "Undo: Zurueck" + stamp + " is a paragraph again after Cmd-Z took back Cmd-Alt-2, with the ! typed after it",
         top_index("paragraph", "Zurueck" + stamp + "!") >= 0 and not any(b.get("type") == "heading" and ("Zurueck" + stamp) in text(b) for b in blocks)),
        ("FormatUITests/test104_ToggleKeyWrapsTheLine", "Keys: Cmd-Alt-D put Gefaltet" + stamp + " into an open toggle titled Faltkopf" + stamp,
         any(b.get("type") == "details" and attrs(b).get("open") is True
             and [c.get("type") for c in b.get("content", [])] == ["detailsSummary", "detailsContent"]
             and text(b["content"][0]) == "Faltkopf" + stamp
             and [text(x) for x in b["content"][1].get("content", [])] == ["Gefaltet" + stamp] for b in blocks)),
        ("FormatUITests/test104_ToggleKeyWrapsTheLine", "Keys: Cmd-Alt-D in the title Aufgeklappt" + stamp + " dissolved its toggle, Entfaltet" + stamp + " right after it",
         top_index("paragraph", "Aufgeklappt" + stamp) >= 0
         and block_at(top_index("paragraph", "Aufgeklappt" + stamp) + 1).get("type") == "paragraph"
         and text(block_at(top_index("paragraph", "Aufgeklappt" + stamp) + 1)) == "Entfaltet" + stamp),
        ("TypingUITests/test102_NestedReturnAndBackspaceAfterList", "List: Hoch" + stamp + "Dran" + stamp + " is the item after Aussen" + stamp + ", whose nested list holds Tiefer" + stamp,
         any([c.get("type") for c in i.get("content", [])] == ["paragraph", "bulletList"] and text(i["content"][0]) == "Aussen" + stamp
             and [text(x) for x in i["content"][1].get("content", [])] == ["Tiefer" + stamp]
             and n + 1 < len(bullet_items) and [c.get("type") for c in bullet_items[n + 1].get("content", [])] == ["paragraph"]
             and text(bullet_items[n + 1]) == "Hoch" + stamp + "Dran" + stamp for n, i in enumerate(bullet_items))
         and not any(b.get("type") == "paragraph" and text(b) == "Dran" + stamp for b in blocks)),
        ("TypingUITests/test100_ArrowsMoveBetweenBlocks", "Keys: three Returns left the code let x = 1 for Nach" + stamp + " right after it",
         any(b.get("type") == "codeBlock" and text(b) == "let x = 1" and block_at(n + 1).get("type") == "paragraph"
             and text(block_at(n + 1)) == "Nach" + stamp for n, b in enumerate(blocks))),
        ("TypingUITests/test99_HardwareKeysAsOnTheWeb", "Keys: Unter" + stamp + " nested under Liste" + stamp + " (Cmd-Shift-8, then Tab)",
         any(i.get("content", [{}])[0].get("type") == "paragraph" and text(i.get("content", [{}])[0]) == "Liste" + stamp
             and any(c.get("type") == "bulletList" and [text(x) for x in c.get("content", [])] == ["Unter" + stamp] for c in i.get("content", [])[1:])
             for i in bullet_items)),
        ("TypingUITests/test90_BackspaceLeavesCodeAndList", "Backspace: the empty code block became the paragraph Text" + stamp,
         any(b.get("type") == "paragraph" and text(b) == "Text" + stamp for b in blocks)),
        ("TypingUITests/test90_BackspaceLeavesCodeAndList", "Backspace: Raus" + stamp + " left the list as a paragraph, and the list went with it",
         any(b.get("type") == "paragraph" and text(b) == "Raus" + stamp for b in blocks)
         and not any(b.get("type") == "bulletList" and ("Raus" + stamp) in text(b) for b in blocks)),
        ("TypingUITests/test42_EditAfterReturningToPage", "Back on the page: Erneut" + stamp + " typed after leaving and returning", has("Erneut" + stamp)),
        ("FormatUITests/test10_MentionPage", "Mention: mention Editor-Test before danach" + stamp, has_mention("Editor-Test") and has("danach" + stamp)),
        ("TypingUITests/test1_TapParagraphTypeAndBold", "Paragraph: existing formatting kept (fett, kursiv, code)", has("fett", "bold") and has("kursiv", "italic") and has("code", "code")),
        ("TypingUITests/test52_TapPlacesCaret", "Tap: caret where tapped (Anfang" + stamp + " starts the paragraph after the table)", block_text("Nach der Tabelle").startswith("Anfang" + stamp)),
        ("TypingUITests/test75_LongPressWhileEditingBelongsToTheText", "Long press: the magnifier moves the caret in the edited text (Lupe" + stamp + " starts Erster Absatz)", block_text("Erster Absatz").startswith("Lupe" + stamp)),
        ("TypingUITests/test75_LongPressWhileEditingBelongsToTheText", "Long press: holding another paragraph while editing puts the caret there (Halten" + stamp + " starts Letzter Absatz)",
         block_text("Letzter Absatz").startswith("Halten" + stamp)),
        ("TypingUITests/test75_LongPressWhileEditingBelongsToTheText", "Long press: holding and moving the list while editing leaves it in place (after Überschrift)", first_index("Punkt zwei") > first_index("Überschrift")),
        ("TypingUITests/test54_EmptyItemSplitsList", "List: Return on an empty middle item splits the list, Mitte" + stamp + " between Punkt eins and Punkt zwei",
         [(b.get("type"), "Punkt eins" in text(b), "Punkt zwei" in text(b)) for b in blocks][max(first_index("Mitte" + stamp) - 1, 0):first_index("Mitte" + stamp) + 2]
         == [("bulletList", True, False), ("paragraph", False, False), ("bulletList", False, True)]),
        ("TypingUITests/test55_HeadingLeavesList", "List: \"/Überschrift\" takes Kopf" + stamp + " out of its list as a heading 2",
         any(b.get("type") == "heading" and attrs(b).get("level") == 2 and text(b).strip() == "Kopf" + stamp for b in blocks)
         and not any(b.get("type") in ("bulletList", "orderedList", "taskList") and ("Kopf" + stamp) in text(b) for b in blocks)),
        ("TypingUITests/test56_EmptyLineLeavesQuote", "Quote: Return on its empty line leaves it, Draussen" + stamp + " right after the quote with Innen" + stamp,
         [(b.get("type"), text(b)) for b in blocks][max(first_index("Draussen" + stamp) - 1, 0):first_index("Draussen" + stamp) + 1]
         == [("blockquote", "Innen" + stamp), ("paragraph", "Draussen" + stamp)]),
        ("TableUITests/test53_TableCellGrows", "Table: Return in cell b1 adds the paragraph Zweite" + stamp + " to that cell",
         any(c.get("type") in ("tableCell", "tableHeader") and [text(p) for p in c.get("content", [])][:2] == ["b1", "Zweite" + stamp]
             for b in blocks if b.get("type") == "table" for r in b.get("content", []) for c in r.get("content", []))),
    ]
    # The table toolbar (test80): the first header cell merged with the next one and blue, a row added below with text.
    def table_toolbar(table):
        rows = table.get("content", []) or []
        first = (rows[0].get("content") or [{}])[0] if rows else {}
        below = (rows[1].get("content") or [{}])[0] if len(rows) > 1 else {}
        return (("Kopf" + stamp) in text(first) and first.get("type") == "tableHeader" and attrs(first).get("colspan") == 2
                and attrs(first).get("backgroundColorName") == "Blue" and ("Neu" + stamp) in text(below))
    checks += [
        ("TableUITests/test80_TableToolbar", "Table toolbar: Kopf" + stamp + " merged over two columns and blue, Neu" + stamp + " in the row added below",
         any(b.get("type") == "table" and table_toolbar(b) for b in blocks)),
    ]
    # Pasted lines (test83): three paragraphs in a row, the typing after the paste at the end of the last.
    pasted_lines = [text(b) for b in blocks if b.get("type") == "paragraph" and text(b).startswith("Zeile") and stamp in text(b)]
    checks += [
        ("TypingUITests/test83_PasteLines", "Paste: three lines as three paragraphs, typing on after the last (" + " | ".join(pasted_lines) + ")",
         pasted_lines == ["Zeile1" + stamp, "Zeile2" + stamp, "Zeile3" + stamp + " Ende" + stamp]),
    ]
    # Exiting the list (test16) and Backspace after the table (test17).
    def index_of(predicate):
        return next((i for i, b in enumerate(blocks) if predicate(b)), -1)
    tasks = index_of(lambda b: b.get("type") == "taskList" and "Aufgabe erledigt" in text(b))
    after_tasks = blocks[tasks + 1] if 0 <= tasks < len(blocks) - 1 else {}
    table = index_of(lambda b: b.get("type") == "table" and "ZeileVier" in text(b))
    after_table = blocks[table + 1] if 0 <= table < len(blocks) - 1 else {}
    checks += [
        ("TypingUITests/test16_ExitListKeepsKeyboard", "Exit list: paragraph Ausstieg" + stamp + " right after the task list with 2 items",
         tasks >= 0 and len(blocks[tasks].get("content", [])) == 2
         and after_tasks.get("type") == "paragraph" and text(after_tasks) == "Ausstieg" + stamp),
        ("TypingUITests/test17_BackspaceAfterTableKeepsKeyboard", "Backspace after table: Zellende" + stamp + " at the end of b4, no empty paragraph after it",
         has("b4Zellende" + stamp) and "Nach der Tabelle" in text(after_table)),
    ]
    # Keyboard toolbar (test15): its own paragraph "Leiste<stamp>" with formats, line break, link, undo, block type,
    # insert, duplicate/delete.
    leiste = [b for b in blocks if ("Leiste" + stamp) in text(b)]
    block = leiste[0] if leiste else {}
    inline = block.get("content", []) or []
    index = blocks.index(block) if block in blocks else -1
    checks += [
        ("FormatUITests/test15_ToolbarActions", "Toolbar: italic, underline, strikethrough, code, highlight",
         has("Kursiv" + stamp, "italic") and has("Unter" + stamp, "underline") and has("Durch" + stamp, "strike")
         and has("Kode" + stamp, "code") and has("Mark" + stamp, "highlight")),
        ("FormatUITests/test15_ToolbarActions", "Toolbar: line break before Umbruch" + stamp,
         any(inline[i].get("type") == "hardBreak" and i + 1 < len(inline) and inline[i + 1].get("text", "").startswith("Umbruch" + stamp) for i in range(len(inline)))),
        ("FormatUITests/test15_ToolbarActions", "Toolbar: link https://example.com/" + stamp, link_to("https://example.com/" + stamp)),
        ("FormatUITests/test15_ToolbarActions", "Toolbar: Danach typed after the link is outside it", has("Danach") and not has("Danach", "link")),
        ("FormatUITests/test15_ToolbarActions", "Toolbar: undo removes Rueck" + stamp, not has("Rueck" + stamp)),
        ("FormatUITests/test15_ToolbarActions", "Toolbar: heading 2 after undo/redo", block.get("type") == "heading" and attrs(block).get("level") == 2),
        ("FormatUITests/test15_ToolbarActions", "Toolbar: Eingefuegt" + stamp + " right after it, code block via the code block button",
         index >= 0 and index + 1 < len(blocks) and ("Eingefuegt" + stamp) in text(blocks[index + 1]) and blocks[index + 1].get("type") == "codeBlock"),
        ("FormatUITests/test15_ToolbarActions", "Toolbar: duplicate deleted again", len(leiste) == 1),
    ]
    yield from checks


@check
def databases(run):
    """Databases (BaseUITests test26–28): created row with its values; card gone after deletion."""
    stamp, page_id = run.stamp, run.fixture("BASE_FULL")
    if not page_id:
        return
    ids = json.loads(run.fixture("BASE_IDS"))
    page = run.call("bases/rows", {"pageId": page_id, "limit": 100})
    rows, users = page["items"], (page.get("references") or {}).get("users") or {}
    info = run.call("bases/info", {"pageId": page_id})
    tags = next(p for p in info["properties"] if p["id"] == ids["Tags"])
    option = next((c["id"] for c in (tags.get("typeOptions") or {}).get("choices", []) if c["name"] == "UITest-Option" + stamp), None)
    entry = next((r for r in rows if r["cells"].get(ids["Title"]) == "UITest-Eintrag" + stamp), None)
    cells = (entry or {}).get("cells", {})
    person = cells.get(ids["Verantwortlich"])
    checks = [
        ("BaseUITests/test26_BaseCreateAndEditEntry", "Database: row UITest-Eintrag" + stamp + " created", entry is not None),
        ("BaseUITests/test26_BaseCreateAndEditEntry", "Database: status \"In Arbeit\"", cells.get(ids["Status"]) == ids["status:In Arbeit"]),
        ("BaseUITests/test26_BaseCreateAndEditEntry", "Database: new tag option UITest-Option" + stamp + " created and set", option is not None and option in (cells.get(ids["Tags"]) or [])),
        ("BaseUITests/test26_BaseCreateAndEditEntry", "Database: Aufwand 4.5 and formula Doppelt 9", cells.get(ids["Aufwand"]) == 4.5 and cells.get(ids["Doppelt"]) == 9),
        ("BaseUITests/test26_BaseCreateAndEditEntry", "Database: checkbox checked", cells.get(ids["Erledigt"]) is True),
        ("BaseUITests/test26_BaseCreateAndEditEntry", "Database: person Test-Kollegin", isinstance(person, str) and (users.get(person) or {}).get("name") == "Test-Kollegin"),
        ("BaseUITests/test26_BaseCreateAndEditEntry", "Database: link without scheme stored as https://docmost.com/uitest-" + stamp, cells.get(ids["Link"]) == "https://docmost.com/uitest-" + stamp),
        ("BaseUITests/test27_BaseKanbanCreateMoveDelete", "Database: card UITest-Karte" + stamp + " deleted via the menu", not any(r["cells"].get(ids["Title"]) == "UITest-Karte" + stamp for r in rows)),
        ("BaseUITests/test28_BaseKanbanDragAndDeleteInDetail", "Database: card UITest-Zieh" + stamp + " deleted in the detail view", not any(r["cells"].get(ids["Title"]) == "UITest-Zieh" + stamp for r in rows)),
    ]
    yield from checks


@check
def templates(run):
    """Templates (PageUITests test78): the page from the space's template and the empty page filled from the global one, both
    with the template's content. test110 (Docmost 0.98): the fields' values as text on the page, no field left. Then
    deletes them and the templates."""
    stamp, templates = run.stamp, [t for t in run.fixture("TEMPLATES").split(",") if t]
    if not templates:
        return
    space = run.call("pages/info", {"pageId": run.page})["spaceId"]
    roots = run.call("pages/sidebar-pages", {"spaceId": space, "limit": 100})["items"]
    made = {name: next((p for p in roots if p.get("title") == f"Vorlage{stamp} {name}"), None) for name in ("Bereich", "Global", "Felder")}
    for name in ("Bereich", "Global"):
        found = made[name]
        yield ("PageUITests/test78_Templates", f"Templates: page Vorlage{stamp} {name} with Agenda{stamp}",
               found is not None and ("Agenda" + stamp) in text(run.content(found["id"])))
    if len(templates) > 2:
        content = run.content(made["Felder"]["id"]) if made["Felder"] else {}
        yield ("PageUITests/test110_TemplateFields", f"Templates: fields filled in as text (Kunde: ACME{stamp}, Stand: fertig)",
               ("Kunde: ACME" + stamp) in text(content) and "Stand: fertig" in text(content) and not nodes(content, "templateVariable"))
    for found in made.values():
        if found:
            run.call("pages/delete", {"pageId": found["id"], "permanentlyDelete": True})
    for template in templates:
        run.call("templates/delete", {"templateId": template})


@check
def comments(run):
    """Comments (PageUITests test33): inline comment with its mark in the content; page comment deleted again."""
    stamp, page = run.stamp, run.page
    comments = run.call("comments", {"pageId": page, "limit": 100})["items"]
    inline = next((c for c in comments if text(c.get("content")) == "Inline" + stamp), None)
    deleted_inline = next((c for c in comments if text(c.get("content")) == "Weg" + stamp), None)
    mark_ids = {attrs(mark).get("commentId") for node in nodes(run.content(page), "text") for mark in node.get("marks") or []
                if mark.get("type") == "comment"}
    checks = [
        ("PageUITests/test33_Comments", "Comment: text \"" + str((inline or {}).get("selection")) + "\" as inline comment Inline" + stamp,
         inline is not None and inline.get("type") == "inline" and bool(inline.get("selection"))),
        ("PageUITests/test33_Comments", "Comment: mark on the commented text in the page content", inline is not None and inline["id"] in mark_ids),
        ("PageUITests/test33_Comments", "Comment: Weg" + stamp + " deleted, and its passage's mark with it (only Inline" + stamp + "'s left)",
         deleted_inline is None and inline is not None and mark_ids == {inline["id"]}),
        ("PageUITests/test33_Comments", "Comment: Seitenkommentar" + stamp + " edited and deleted again",
         not any(text(c.get("content")).startswith("Seitenkommentar" + stamp) for c in comments)),
    ]
    yield from checks


@check
def attachments(run):
    """Attachments (PageUITests test77): from 0.97 on the uploaded Anhang<stamp>.txt deleted from the list; 0.96 can't delete
    files."""
    if at_least(run.version, 0, 97):
        left = run.call("pages/attachments", {"pageId": run.page, "query": "Anhang" + run.stamp, "limit": 10})["items"]
        yield "PageUITests/test77_PageAttachments", f"Attachments: Anhang{run.stamp}.txt deleted from the list", not left


@check
def shared(run):
    """Public sharing (PageUITests test134): the test page's share, with subpages and not for search engines, and the page read
    signed out. Ends the share."""
    test = "PageUITests/test134_SharePublicly"
    if not ran(test):
        return
    share = run.call("shares/for-page", {"pageId": run.page}) or {}
    yield (test, "Sharing: the test page is public with its subpages, not for search engines",
           share.get("pageId") == run.page and share.get("includeSubPages") is True and share.get("searchIndexing") is False)
    try:
        public = Api().call("shares/page-info", {"pageId": run.page})["page"]["id"] == run.page
    except ApiError:
        public = False
    yield test, "Sharing: the page opens signed out", public
    if share.get("id"):
        run.call("shares/delete", {"shareId": share["id"]})


@check
def share_ended(run):
    """The list of shared pages (HomeUITests test135): the share of "Geteilt<stamp>" ended there."""
    test = "HomeUITests/test135_SharedPages"
    if ran(test):
        left = [share["page"]["title"] for share in run.call("shares", {"limit": 100})["items"]]
        yield test, f"Sharing: Geteilt{run.stamp} isn't public any more", "Geteilt" + run.stamp not in left


@check
def account(run):
    """The person's account (HomeUITests test136): the email turned off there, on again afterwards."""
    test = "HomeUITests/test136_EditAccount"
    if ran(test):
        settings = run.call("users/me", {})["user"].get("settings") or {}
        yield test, "Account: the email for resolved comments is off", (settings.get("notifications") or {}).get("comment.resolved") is False
        run.call("users/update", {"notificationCommentResolved": True})


@check
def member_group(run):
    """The group made in the app (HomeUITests test137) with its member; deleted afterwards."""
    test = "HomeUITests/test137_GroupsAndInvitations"
    if ran(test):
        group = next((g for g in run.call("groups", {"limit": 100})["items"] if g["name"] == "Gruppe" + run.stamp), {})
        yield test, f"Groups: Gruppe{run.stamp} has one member", group.get("memberCount") == 1
        if group:
            run.call("groups/delete", {"groupId": group["id"]})


@check
def admin_leftovers(run):
    """What HomeUITests test140 and test141 made and deleted in the app is gone. An announcement left by a failed test
    would show an hour later: archived and deleted here, as is the key."""
    test = "HomeUITests/test140_AnnouncementFromStartToEnd"
    if ran(test) and "announcements" in run.call("workspace/entitlements").get("features", []):
        left = [a for a in run.call("announcements", {"limit": 100, "status": "all"})["items"] if a["title"] == "Wartung" + run.stamp]
        yield test, "Announcements: the deleted one is gone", not left
        for announcement in left:
            if not announcement["archivedAt"]:
                run.call("announcements/archive", {"announcementId": announcement["id"]})
            run.call("announcements/delete", {"announcementId": announcement["id"]})
    test = "HomeUITests/test141_APIKeyAndActivityLog"
    if ran(test) and "api:keys" in run.call("workspace/entitlements").get("features", []):
        left = [k for k in run.call("api-keys", {"limit": 100})["items"] if k["name"] == "Test" + run.stamp]
        yield test, "API keys: the revoked one is gone", not left
        for key in left:
            run.call("api-keys/revoke", {"apiKeyId": key["id"]})


@check
def inserted(run):
    """Inserting via "/" and "+" (SlashMenuUITests test34–39): expects the nodes the web editor creates. Afterwards
    deletes the databases the tests created."""
    stamp, page = run.stamp, run.page
    doc = run.content(page)
    blocks = doc.get("content", []) or []
    def after(predicate):
        index = next((i for i, b in enumerate(blocks) if predicate(b)), -1)
        return blocks[index + 1] if 0 <= index < len(blocks) - 1 else {}
    year = str(datetime.date.today().year)
    def dated(block):
        """The block holds this year's date: as text, or from Docmost 0.98 on as a date node (`YYYY-MM-DD`)."""
        return year in text(block) or any((attrs(n).get("date") or "").startswith(year + "-") for n in nodes(block, "date"))

    # test34: divider, typing continued after it.
    hr_then = [blocks[i + 1] for i, b in enumerate(blocks[:-1]) if b.get("type") == "horizontalRule"]
    # test35: inline items in the paragraph "Inline<stamp>", footnote text at the end.
    inline = next((b for b in blocks if b.get("type") == "paragraph" and ("Inline" + stamp) in text(b)), {})
    items = inline.get("content") or []
    status = next((n for n in items if n.get("type") == "status"), {})
    math = next((n for n in items if n.get("type") == "mathInline"), {})
    footnotes = next((b for b in blocks if b.get("type") == "footnotes"), {})
    # test36: blocks at the end.
    types = [b.get("type") for b in blocks]
    math_block = next((b for b in blocks if b.get("type") == "mathBlock"), {})
    # The YouTube one: test46 also inserts an embed, and the test order decides which comes first.
    embed = next((b for b in blocks if b.get("type") == "embed" and attrs(b).get("provider") == "youtube"), {})
    mermaid = next((b for b in blocks if b.get("type") == "codeBlock" and attrs(b).get("language") == "mermaid"), {})
    # test37: columns.
    columns = next((b for b in blocks if b.get("type") == "columns" and ("Links" + stamp) in text(b)), {})
    cols = columns.get("content") or []
    # test38: synced blocks.
    sources = [b for b in blocks if b.get("type") == "transclusionSource"]
    sync = next((b for b in sources if ("Sync" + stamp) in text(b)), {})
    references = [b for b in blocks if b.get("type") == "transclusionReference"
                  and attrs(b).get("transclusionId") == attrs(sync).get("id") and attrs(b).get("sourcePageId") == page]
    wrapped = next((b for b in sources if ("Wrap" + stamp + " weiter") in text(b)), {})
    # The second embed, unsynced and edited: a paragraph of the page's own, with an id of its own.
    copy = next((b for b in blocks if b.get("type") == "paragraph" and text(b) == "Sync" + stamp + " Kopie"), {})
    copied_ids = [attrs(n).get("id") for n in nodes(sync, "paragraph")]
    # test39: "+" insert menus and database.
    plus_next = after(lambda b: b.get("type") == "paragraph" and text(b) == "Plus" + stamp)
    fab_date = next((b for b in blocks if b.get("type") == "paragraph" and ("FabDatum" + stamp) in text(b)), {})
    bases = [b for b in blocks if b.get("type") == "base" and attrs(b).get("pageId")]

    checks = [
        ("SlashMenuUITests/test34_InsertMenuListsWebCommands", "Slash: divider via \"/trenn\" + Return, followed by NachTrenn" + stamp,
         any(b.get("type") == "paragraph" and text(b) == "NachTrenn" + stamp for b in hr_then)),
        ("SlashMenuUITests/test35_InlineCommands", "Slash: date (" + year + ") and time in the text", dated(inline) and re.search(r"\d{1,2}:\d{2}", text(inline)) is not None),
        ("SlashMenuUITests/test35_InlineCommands", "Slash: status Offen" + stamp + " (red after the tap)", attrs(status).get("text") == "Offen" + stamp and attrs(status).get("color") == "red"),
        ("SlashMenuUITests/test35_InlineCommands", "Slash: inline math x^2", attrs(math).get("text") == "x^2"),
        ("SlashMenuUITests/test35_InlineCommands", "Slash: emoji before Fest" + stamp, ("🎉Fest" + stamp) in text(inline)),
        ("SlashMenuUITests/test35_InlineCommands", "Slash: footnote reference in the paragraph, footnote text Quelle" + stamp,
         any(n.get("type") == "footnoteReference" for n in items) and ("Quelle" + stamp) in text(footnotes)),
        ("SlashMenuUITests/test36_BlockCommands", "Slash: subpages, page break, Draw.io", "subpages" in types and "pageBreak" in types and "drawio" in types),
        ("SlashMenuUITests/test36_BlockCommands", "Slash: math block a^2+b^2=c^2", attrs(math_block).get("text") == "a^2+b^2=c^2"),
        ("SlashMenuUITests/test36_BlockCommands", "Slash: YouTube embed with link", attrs(embed).get("provider") == "youtube" and "youtube.com/watch?v=dQw4w9WgXcQ" in (attrs(embed).get("src") or "")),
        ("SlashMenuUITests/test36_BlockCommands", "Slash: Mermaid code block with example", "A --> B" in text(mermaid)),
        ("SlashMenuUITests/test37_Columns", "Columns: three (three_equal), Links" + stamp + " in the first, Mitte" + stamp + " in the second",
         len(cols) == 3 and attrs(columns).get("layout") == "three_equal" and ("Links" + stamp) in text(cols[0]) and ("Mitte" + stamp) in text(cols[1])),
        ("SlashMenuUITests/test38_SyncedBlocks", "Synced: original with Sync" + stamp + ", an embed (Paste) and an unsynced one (/)", bool(attrs(sync).get("id")) and len(references) >= 1),
        ("SlashMenuUITests/test38_SyncedBlocks", "Synced: the unsynced copy has Sync" + stamp + " Kopie with an id of its own, the original Sync" + stamp,
         bool(copy) and text(sync) == "Sync" + stamp and attrs(copy).get("id") not in copied_ids),
        ("SlashMenuUITests/test38_SyncedBlocks", "Synced: \"Text ▾\" turns Wrap" + stamp + " into a synced block", bool(wrapped)),
        ("SlashMenuUITests/test39_PlusMenusAndDatabase", "Plus: heading 2 PlusH2" + stamp + " right after Plus" + stamp,
         plus_next.get("type") == "heading" and attrs(plus_next).get("level") == 2 and text(plus_next) == "PlusH2" + stamp),
        ("SlashMenuUITests/test39_PlusMenusAndDatabase", "Plus: date from the floating \"+\" (FabDatum" + stamp + ")", dated(fab_date)),
        ("SlashMenuUITests/test39_PlusMenusAndDatabase", "Plus: FabDatum" + stamp + " right after PlusH2" + stamp + " (no empty paragraph between)",
         ("FabDatum" + stamp) in text(after(lambda b: text(b) == "PlusH2" + stamp))),
        ("SlashMenuUITests/test39_PlusMenusAndDatabase", "Plus: database (inline) embedded", len(bases) >= 1),
    ]
    yield from checks
    # Delete the created databases again (they are subpages of the test page).
    for base in bases:
        try:
            run.call("pages/delete", {"pageId": attrs(base)["pageId"], "permanentlyDelete": True})
        except Exception as error:
            print("Could not delete database " + attrs(base)["pageId"] + ": " + str(error))


@check
def docmost_097(run):
    """Content Docmost 0.97 introduced (BlockMenuUITests test69, test70, test73, SlashMenuUITests test72), on 0.97
    and newer only."""
    if not at_least(run.version, 0, 97):
        return
    stamp, page = run.stamp, run.page
    doc = run.content(page)
    def part(tab, kind):
        return next((c for c in tab.get("content") or [] if c.get("type") == kind), {})

    # test69: tabs "Tab 1" (with the typed text), "Dritter<stamp>" (renamed, moved left), "Tab 2"; "Tab 4" deleted again.
    tabs = next((t for t in nodes(doc, "tabs") if ("Reiter" + stamp) in text(t)), {})
    items = [c for c in tabs.get("content") or [] if c.get("type") == "tab"]
    labels = [text(part(t, "tabLabel")) for t in items]
    ids = [attrs(t).get("id") for t in items]
    # test73: "Tab 2" dragged before "Tab 1", the text staying in "Tab 1".
    dragged = next((t for t in nodes(doc, "tabs") if ("Zieh" + stamp) in text(t)), {})
    dragged_items = [c for c in dragged.get("content") or [] if c.get("type") == "tab"]
    dragged_labels = [text(part(t, "tabLabel")) for t in dragged_items]
    # test70: sub-pages sorted by title.
    sorted_subpages = [b for b in nodes(doc, "subpages") if attrs(b).get("sortBy") == "title-asc"]
    # test72: the pasted GitHub link as a card, and the mention shown as a link.
    link = "https://github.com/docmost/docmost/pull/" + stamp
    cards = [c for c in nodes(doc, "integrationCard") if attrs(c).get("url") == link]
    links = [attrs(mark) for node in nodes(doc, "text") for mark in node.get("marks") or []
             if mark.get("type") == "link" and attrs(mark).get("href") == link]
    mentions = [m for m in nodes(doc, "integrationMention") if attrs(m).get("url") == link]

    checks = [
        ("BlockMenuUITests/test69_Tabs", "Tabs: Tab 1, Dritter" + stamp + ", Tab 2 (" + ", ".join(labels) + ")", labels == ["Tab 1", "Dritter" + stamp, "Tab 2"]),
        ("BlockMenuUITests/test69_Tabs", "Tabs: Reiter" + stamp + " in the first tab", bool(items) and ("Reiter" + stamp) in text(part(items[0], "tabPanel"))),
        ("BlockMenuUITests/test69_Tabs", "Tabs: every tab has an id of its own", bool(ids) and all(ids) and len(set(ids)) == len(ids)),
        ("BlockMenuUITests/test73_TabDrag", "Tabs: Tab 2 dragged before Tab 1 (" + ", ".join(dragged_labels) + "), Zieh" + stamp + " still in Tab 1",
         dragged_labels == ["Tab 2", "Tab 1"] and ("Zieh" + stamp) in text(part(dragged_items[1], "tabPanel"))),
        ("BlockMenuUITests/test70_SubpagesSort", "Subpages: sorted by title (sortBy title-asc)", len(sorted_subpages) >= 1),
    ]
    if "github" in run.integrations:
        checks += [
            ("SlashMenuUITests/test72_PasteIntegrationLink", "Integration: card for " + link + " with provider github", len(cards) == 1 and attrs(cards[0]).get("provider") == "github"),
            ("SlashMenuUITests/test72_PasteIntegrationLink", "Integration: mention shown as a link with integrationProvider github",
             not mentions and any(l.get("integrationProvider") == "github" for l in links)),
        ]
    yield from checks


@check
def docmost_098(run):
    """Content Docmost 0.98 introduced (SlashMenuUITests test109), on 0.98 and newer only."""
    if not at_least(run.version, 0, 98):
        return
    stamp, page = run.stamp, run.page
    doc = run.content(page)
    # test109: two dates inserted, the second removed through its sheet: one left, today's (the device's day, as the web's).
    # A run that went past midnight may have inserted the day it started.
    termin = next((b for b in nodes(doc, "paragraph") if ("Termin" + stamp) in text(b)), {})
    dates = [attrs(n).get("date") for n in nodes(termin, "date")]
    today = datetime.date.today().isoformat()
    checks = [
        ("SlashMenuUITests/test109_Dates", "Date: one date node, " + today + ", in Termin" + stamp + " (" + str(dates) + ")",
         len(dates) == 1 and dates[0] in (run.started, today)),
    ]
    yield from checks


@check
def column_order(run):
    """Docmost 0.98.1's order of columns and footnotes (TableUITests test113), as the server reads the page: still 3,
    1, 2 and B before A, the text typed at the end of "Zelle eins" there, and the new row's under "Spalte 1"."""
    stamp, page = run.stamp, run.fixture("ORDER_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    table = next((block for block in blocks if block.get("type") == "table"), {})
    rows = [[text(cell) for cell in row.get("content") or []] for row in table.get("content") or []]
    notes = [text(note) for block in blocks if block.get("type") == "footnotes" for note in block.get("content") or []]
    expected = [["Spalte 3", "Spalte 1", "Spalte 2"], ["Zelle drei", "Zelle eins neu" + stamp, "Zelle zwei"], ["", "Neu" + stamp, ""]]
    checks = [
        ("TableUITests/test113_ColumnOrderOfDocmost0981", "Column order: the table reads " + str(rows), rows == expected),
        ("TableUITests/test113_ColumnOrderOfDocmost0981", "Column order: the footnotes read " + str(notes), notes == ["Fußnote B", "Fußnote A"]),
    ]
    yield from checks


@check
def append_note(run):
    """Append Note (PageUITests test85, test86): the note on the page without footnotes; none on the page with them,
    which still ends with its footnotes. Without their pages the two tests skip, and so do their checks."""
    stamp, page, footnotes_page = run.stamp, run.fixture("APPEND_PAGE"), run.fixture("FOOTNOTES_PAGE")
    if page:
        yield ("PageUITests/test85_AppendNoteKeptAcrossLaunches", f"Append Note: Angehängt{stamp} on its page",
               ("Angehängt" + stamp) in json.dumps(run.content(page), ensure_ascii=False))
    if footnotes_page:
        blocks = run.blocks(footnotes_page)
        last = blocks[-1].get("type") if blocks else None
        yield ("PageUITests/test86_AppendNoteRefusedOnAPageWithFootnotes",
               f"Append Note: no Abgewiesen{stamp} on the page with footnotes, which ends with them ({last})",
               ("Abgewiesen" + stamp) not in json.dumps(blocks, ensure_ascii=False) and last == "footnotes")


@check
def tree_drop_zones(run):
    """Tree drop zones (PageUITests test79): "Baum-Quelle<stamp>" ended up in "Baum-Ziel<stamp>", after "Baum-
    Kind<stamp>". Then deletes both pages with their subpages."""
    stamp, page = run.stamp, run.page
    made = [p for p in run.call("pages/sidebar-pages", {"pageId": page, "limit": 100})["items"]
            if p.get("title") in ("Baum-Ziel" + stamp, "Baum-Quelle" + stamp)]
    target = next((p for p in made if p.get("title") == "Baum-Ziel" + stamp), None)
    children = [p.get("title") for p in run.call("pages/sidebar-pages", {"pageId": target["id"], "limit": 100})["items"]] if target else []
    yield ("PageUITests/test79_TreeDropZones",
                      "Tree: Baum-Quelle" + stamp + " in Baum-Ziel" + stamp + " after Baum-Kind" + stamp + " (subpages: " + ", ".join(map(str, children)) + ")",
                      children == ["Baum-Kind" + stamp, "Baum-Quelle" + stamp])
    for p in made:
        run.call("pages/delete", {"pageId": p["id"], "permanentlyDelete": True})


@check
def image_menu(run):
    """Image menu (BlockMenuUITests test118): "Fixture: Bildmenü" holds two images, "Erstes<stamp> mit Licht" aligned
    left and its copy, and "Unter den Bildern" right after "Mitte"."""
    stamp, page = run.stamp, run.fixture("IMAGE_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    images = [{key: value for key, value in attrs(b).items() if key in ("alt", "align")} for b in blocks if b.get("type") == "image"]
    lines = lines_of(blocks)
    after = lines[lines.index("Mitte") + 1:lines.index("Mitte") + 2] if "Mitte" in lines else []
    yield from [
        ("BlockMenuUITests/test118_ImageMenu", "Image menu: the image and its copy, aligned left, with the alt text Erstes" + stamp + " mit Licht " + str(images),
         images == [{"alt": "Erstes" + stamp + " mit Licht", "align": "left"}] * 2),
        ("BlockMenuUITests/test118_ImageMenu", "Image menu: Zweites" + stamp + " deleted, \"Unter den Bildern\" right after \"Mitte\" (" + ", ".join(map(str, lines)) + ")",
         after == ["Unter den Bildern"]),
    ]


@check
def media_menu(run):
    """Video and diagram menus (BlockMenuUITests test119): "Fixture: Medienmenü" holds the video, aligned left with
    the alt text "Film<stamp> eins", and one diagram "Diagramm<stamp>", aligned right (its copy deleted), in the
    order seeded."""
    stamp, page = run.stamp, run.fixture("MEDIA_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    def shown(kind):
        return [{key: value for key, value in attrs(b).items() if key in ("alt", "align", "title") and value is not None}
                for b in blocks if b.get("type") == kind]
    lines = lines_of(blocks)
    yield from [
        ("BlockMenuUITests/test119_VideoAndDiagramMenus", "Video menu: the video aligned left, with the alt text Film" + stamp + " eins " + str(shown("video")),
         shown("video") == [{"alt": "Film" + stamp + " eins", "align": "left"}]),
        ("BlockMenuUITests/test119_VideoAndDiagramMenus", "Diagram menu: Diagramm" + stamp + " aligned right, its copy deleted " + str(shown("drawio")) + " (" + ", ".join(map(str, lines)) + ")",
         shown("drawio") == [{"title": "Diagramm" + stamp, "align": "right"}] and lines == ["Über den Medien", "video", "Mitte", "drawio", "Unter den Medien"]),
    ]


@check
def file_menu(run):
    """File and embed menus (BlockMenuUITests test120): on "Fixture: Dateimenü" the PDF became an attachment and the
    attachment a PDF, each with its file and name; one audio is left of it and its copy, and the embed with its link,
    the one without a link and the stalled upload deleted; in the order seeded."""
    stamp, page = run.stamp, run.fixture("FILE_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    lines = lines_of(blocks)
    def files(kind):
        found = [attrs(b) for b in blocks if b.get("type") == kind]
        return [((a.get("src") or a.get("url") or "").rsplit("/", 1)[-1], a.get("name"), a.get("mime")) for a in found]
    embeds = [attrs(b).get("src") for b in blocks if b.get("type") == "embed"]
    test = "BlockMenuUITests/test120_FileAndEmbedMenus"
    yield from [
        (test, "File menus: the PDF is an attachment, the attachment a PDF, with their files " + str(files("attachment") + files("pdf")),
         files("attachment") == [("erstes.pdf", "PDF" + stamp + ".pdf", "application/pdf")] and [f[:2] for f in files("pdf")] == [("zweites.pdf", "Anhang" + stamp + ".pdf")]),
        (test, "File menus: one audio Ton" + stamp + " left, its copy deleted " + str(files("audio")), [f[1] for f in files("audio")] == ["Ton" + stamp]),
        (test, "Embed menu: the embed with its link, the one without and the stalled upload deleted " + str(embeds) + " (" + ", ".join(map(str, lines)) + ")",
         embeds == ["https://example.com/karte" + stamp] and lines == ["Über den Dateien", "attachment", "Mitte", "pdf", "audio", "embed", "Unter den Dateien"]),
    ]


@check
def block_menu(run):
    """Menus of dividers, page breaks, page lists, cards and databases (BlockMenuUITests test121): on "Fixture:
    Blockmenü" one divider is left of it and its copy, the SharePoint folder and its copy and the database are there,
    the integration card is its link, and the page break, the link card, the page lists and the SharePoint file are
    deleted; in the order seeded."""
    stamp, page = run.stamp, run.fixture("BLOCK_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    lines = lines_of(blocks)
    url = "https://github.com/docmost/docmost/issues/" + stamp
    links = [attrs(m) for b in blocks if b.get("type") == "paragraph" for t in b.get("content") or [] for m in t.get("marks") or []
             if m.get("type") == "link"]
    test = "BlockMenuUITests/test121_LineListAndCardMenus"
    yield from [
        (test, "Block menus: one divider, the folder and its copy, the database and the card as its link left, the rest deleted (" + ", ".join(map(str, lines)) + ")",
         lines == ["Über den Blöcken", "horizontalRule", "Mitte", url, "microsoftFolder", "microsoftFolder", "base", "Unter den Blöcken"]),
        (test, "Block menus: the integration card's link keeps its address and service " + str(links),
         [(a.get("href"), a.get("integrationProvider")) for a in links] == [(url, "github")]),
    ]


@check
def docmost_099(run):
    """Docmost 0.99's blocks (BlockMenuUITests test143) after the app edited their page: each with the attributes seeded,
    the Dropbox folder twice, the Box file gone, and the typed text in the first paragraph."""
    stamp, page = run.stamp, run.fixture("DOCMOST099_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    def seen(kind, *keys):
        return [tuple(attrs(b).get(key) for key in keys) for b in blocks if b.get("type") == kind]
    test = "BlockMenuUITests/test143_BlocksOfDocmost099"
    folder = ("dropbox", "id:abc", "Ordner" + stamp, "https://www.dropbox.com/home/Ordner" + stamp, "gallery")
    lines = lines_of(blocks)
    yield from [
        (test, "Docmost 0.99: the blocks and their order (" + ", ".join(map(str, lines)) + ")",
         lines == ["Über den Blöcken" + stamp, "htmlBlock", "cloudFolder", "cloudFolder", "microsoftFolder", "Unter den Blöcken"]),
        (test, "Docmost 0.99: the HTML block keeps its attributes " + str(seen("htmlBlock", "htmlBlockId", "revision", "height")),
         seen("htmlBlock", "htmlBlockId", "revision", "height") == [("019b7000-0000-7000-8000-000000000001", 3, 240)]),
        (test, "Docmost 0.99: the folders keep theirs", seen("cloudFolder", "provider", "itemId", "name", "webUrl", "view") == [folder, folder]
         and seen("microsoftFolder", "driveId", "itemId", "view") == [("d", "i", "gallery")]),
    ]


@check
def keyboard_bar(run):
    """The keyboard bar's block actions (BlockMenuUITests test122): on "Fixture: Blockleiste" the list with its copy
    joined to it (bullet lists next to each other become one), each item with its nested list, the toggle and its
    copy, one of them without its list, and the table and its copy are left, the quote is deleted."""
    stamp, page = run.stamp, run.fixture("BAR_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    lines = lines_of(blocks)
    kinds = lambda nodes: [n.get("type") for n in nodes or []]
    lists = [[kinds(item.get("content")) for item in b.get("content") or []] for b in blocks if b.get("type") == "bulletList"]
    toggles = sorted(kinds(b["content"][1].get("content")) for b in blocks if b.get("type") == "details" and len(b.get("content") or []) > 1)
    test = "BlockMenuUITests/test122_ContainerActionsInTheKeyboardBar"
    yield from [
        (test, "Keyboard bar: the toggle and the table duplicated, the list's copy joined to it, the quote deleted (" + ", ".join(map(str, lines)) + ")",
         lines == ["Über der Leiste", "bulletList", "details", "details", "table", "table", "Unter der Leiste"]),
        (test, "Keyboard bar: the list's items, the copy's included, keep their nested list " + str(lists), lists == [[["paragraph", "orderedList"]] * 2]),
        (test, "Keyboard bar: the list in one toggle deleted, the toggle left " + str(toggles),
         toggles == [["paragraph"], ["paragraph", "bulletList"]]),
    ]


@check
def boxes(run):
    """The keyboard bar's actions on boxes (BlockMenuUITests test123): on "Fixture: Kastenleiste" the callout is a
    warning now and has a copy, one of the columns, of the tabs and of the columns with dividers are left of each and
    its copy, with their content, and the Mermaid diagram is deleted."""
    stamp, page = run.stamp, run.fixture("BOX_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    lines = lines_of(blocks)
    of = lambda kind: [b for b in blocks if b.get("type") == kind]
    callouts = [(attrs(b).get("type"), text(b)) for b in of("callout")]
    columns = [[text(c) for c in b.get("content") or []] for b in of("columns")]
    tabs = [[[text(part) for part in tab.get("content") or []] for tab in b.get("content") or []] for b in of("tabs")]
    test = "BlockMenuUITests/test123_BoxActionsInTheKeyboardBar"
    yield from [
        (test, "Keyboard bar: the callout duplicated, a copy of the columns and of the tabs deleted again, the Mermaid diagram deleted (" + ", ".join(map(str, lines)) + ")",
         lines == ["Über den Kästen", "callout", "callout", "columns", "tabs", "columns", "Unter den Kästen"]),
        (test, "Keyboard bar: the callout and its copy are warnings " + str(callouts), callouts == [("warning", "Hinweis" + stamp)] * 2),
        (test, "Keyboard bar: the columns and the tabs left keep their content " + str(columns + tabs),
         columns == [["Links" + stamp, "Rechts" + stamp], ["", ""]] and tabs == [[["Eins", "Zelle" + stamp], ["Zwei", "Zwei" + stamp]]]),
    ]


@check
def formula(run):
    """The formula's editor and a YouTube block's menu (BlockMenuUITests test124): on "Fixture: Formelmenü" the
    formula's copy is left, with what was typed into it, the YouTube block with its copy and the columns with theirs;
    the callout is deleted."""
    stamp, page = run.stamp, run.fixture("MATH_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    attr = {"mathBlock": "text", "youtube": "src"}
    found = [(b.get("type"), attrs(b).get(attr[b.get("type")])) for b in blocks if b.get("type") in attr]
    video = ("youtube", "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
    boxes = [b.get("type") for b in blocks if b.get("type") in ("callout", "columns")]
    yield from [
        ("BlockMenuUITests/test124_FormulaEditorAndYouTubeMenu", "Formula: the callout with only a formula deleted, the columns with synced blocks duplicated " + str(boxes),
         boxes == ["columns", "columns"]),
        ("BlockMenuUITests/test124_FormulaEditorAndYouTubeMenu", "Formula: the copy left, changed, the YouTube block duplicated " + str(found),
         found == [("mathBlock", "x_{" + stamp + "}+1"), video, video]),
    ]


@check
def table_cells(run):
    """The slash menu in a table cell (TableUITests test125): on "Fixture: Zellenmenü" the formula is in the first
    cell after its text, the subpages and the copy their menu made in the second, and the divider below the table."""
    stamp, page = run.stamp, run.fixture("CELL_PAGE")
    if not page:
        return
    blocks = run.blocks(page)
    def filled(nodes):
        return [n.get("type") for n in nodes or [] if n.get("type") != "paragraph" or n.get("content")]
    table = next((b for b in blocks if b.get("type") == "table"), {})
    cells = [filled(c.get("content")) for row in table.get("content") or [] for c in row.get("content") or []]
    test = "TableUITests/test125_SlashInATableCell"
    yield from [
        (test, "Table cell: the formula and the subpages are in their cells " + str(cells), cells == [["paragraph", "mathBlock"], ["paragraph", "subpages", "subpages"]]),
        (test, "Table cell: the divider is below the table " + str(filled(blocks)), filled(blocks) == ["paragraph", "table", "horizontalRule", "paragraph"]),
    ]


@check
def tree_order(run):
    """Page tree (PageUITests test11): after the drag test, the test page must be the first root page of its space."""
    space = run.call("pages/info", {"pageId": run.page})["spaceId"]
    first = (run.call("pages/sidebar-pages", {"spaceId": space, "limit": 5})["items"] or [{}])[0]
    yield "PageUITests/test11_TreeDragToTop", f"Tree: test page is the first root page ({first.get('title')})", first.get("id") == run.page


def main(*words):
    """The exit code."""
    run, result, left_out = Run(*words), 0, 0
    # The tests with a missing check, for the second run of what failed (Tools/run-uitests.sh).
    missing = os.environ.get("FAILED_TESTS") or os.devnull
    for function in CHECKS:
        try:
            for test, label, ok in function(run):
                if not ran(test):
                    left_out += 1
                    continue
                print(("OK     " if ok else "MISSING") + " " + label)
                if not ok:
                    result = result or 1
                    with open(missing, "a") as names:
                        print(test, file=names)
        except Exception:
            # The other checks still say what they found.
            print(f"MISSING {function.__name__}: the check itself failed", flush=True)
            traceback.print_exc()
            result = 2
    if left_out:
        print(f"Checks of tests that didn't run, left out: {left_out}")
    return result


if __name__ == "__main__":
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    sys.exit(main(*sys.argv[1:]))
