#!/usr/bin/env python3
"""The test data of Tools/run-uitests.sh on the dev instance (Tools/dev_api.py signs in).

    Tools/uitest_pages.py test-page <space slug> <title>     # makes the test page anew and prints its ID
    Tools/uitest_pages.py data <page> <stamp> <version>      # makes what the run's tests need, prints KEY=value lines
    Tools/uitest_pages.py colleague <folder>                 # sends the changes a test asks for, until the folder goes

`data` makes only what a test of the run needs (ONLY, Tools/uitest_checks.py): each part names its tests. The KEY=value
lines go into the tests' environment. It ends with 1 if a part failed that fails the run.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
import traceback
import uuid
from pathlib import Path

from dev_api import ApiError, base_url, session
from uitest_checks import at_least, ran

TOOLS = Path(__file__).resolve().parent
FIXTURES = "Fixtures"


# Content

def text(value):
    return {"type": "text", "text": value}


def paragraph(*parts):
    """A paragraph of nodes, a string as text."""
    return {"type": "paragraph", **({"content": [text(p) if isinstance(p, str) else p for p in parts]} if parts else {})}


def block(kind, *content, **attrs):
    return {"type": kind, **({"attrs": attrs} if attrs else {}), **({"content": list(content)} if content else {})}


def cell(*content, kind="tableCell"):
    return block(kind, *content, colspan=1, rowspan=1)


def table(*rows):
    return block("table", *(block("tableRow", *row) for row in rows))


def doc(*blocks):
    return {"type": "doc", "content": list(blocks)}


def seed_fixtures():
    """Tools/seed-fixtures.py, for the files it makes."""
    spec = importlib.util.spec_from_file_location("seed_fixtures", TOOLS / "seed-fixtures.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Data:
    """One run's test data: the test page, and the pages under "Fixtures" that a test has to itself."""

    def __init__(self, page, stamp, version):
        self.page, self.stamp, self.version = page, stamp, version
        self.api = session()
        self.call = self.api.call
        self.space = self.call("pages/info", {"pageId": page})["spaceId"]
        # What the tests get in their environment, as DOCMOST_UITEST_<key>.
        self.environment = {}
        self.fixtures = None

    def children(self, parent=None):
        """Every page below `parent`, or every root page."""
        return children(self.call, self.space, parent)

    def under_fixtures(self):
        """The ID of the page "Fixtures" and the pages below it."""
        if self.fixtures is None:
            root = next((page for page in self.children() if page["title"] == FIXTURES), None)
            if root is None:
                raise LookupError(f'No page "{FIXTURES}" (Tools/seed-fixtures.py)')
            self.fixtures = (root["id"], self.children(root["id"]))
        return self.fixtures

    def fixture(self, title):
        """The ID of the page `title` under "Fixtures", made if it isn't there."""
        root, pages = self.under_fixtures()
        page = next((page for page in pages if page["title"] == title), None)
        if page is None:
            page = self.call("pages/create", {"spaceId": self.space, "parentPageId": root, "title": title})
            pages.append(page)
        return page["id"]

    def blocks(self, page):
        content = self.call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}
        return content.get("content") or []

    def fill(self, page, *blocks, **more):
        self.call("pages/update", {"pageId": page, "content": doc(*blocks), "operation": "replace", "format": "json", **more})

    def stored(self, page, name, make, mime, address="src"):
        """The attributes of a file on `page`, uploaded once: those of the block that holds the file of that name."""
        for found in self.blocks(page):
            attrs = found.get("attrs") or {}
            path = attrs.get("src") or attrs.get("url") or ""
            if attrs.get("attachmentId") and path.rsplit("/", 1)[-1] == name:
                return {address: path, "attachmentId": attrs["attachmentId"], "size": attrs.get("size")}
        upload = self.api.upload(page, name, make(), mime)
        return {address: f"/api/files/{upload['id']}/{upload['fileName']}", "attachmentId": upload["id"], "size": upload["fileSize"]}


def children(call, space, parent=None):
    items, cursor = [], None
    while True:
        found = call("pages/sidebar-pages", {"spaceId": space, "limit": 100, **({"pageId": parent} if parent else {}),
                                             **({"cursor": cursor} if cursor else {})})
        items += found["items"]
        cursor = found["meta"].get("nextCursor") if found["meta"].get("hasNextPage") else None
        if not cursor:
            return items


# The parts, in the order they are made: (function, its tests, whether its failure always fails the run). The others fail
# it from Docmost 0.98.1 on, whose format has every block of these pages: an older server may refuse one it doesn't know.
PARTS = []


def part(*tests, always=False):
    def register(make):
        PARTS.append((make, tests, always))
        return make
    return register


@part("BlockMenuUITests/test70_SubpagesSort", always=True)
def sorted_subpages(data):
    """Two child pages of the test page (Docmost offers the order from two on), made in the order B, A, so that sorting by
    title changes it. Docmost 0.97 has the order."""
    if at_least(data.version, 0, 97):
        for title in ["Sortiert B", "Sortiert A"]:
            data.call("pages/create", {"spaceId": data.space, "parentPageId": data.page, "title": title})


@part("PageUITests/test79_TreeDropZones", always=True)
def tree_drop_zones(data):
    """Below the test page "Baum-Ziel<stamp>" with the subpage "Baum-Kind<stamp>", then "Baum-Quelle<stamp>"."""
    def make(title, parent):
        return data.call("pages/create", {"spaceId": data.space, "parentPageId": parent, "title": title + data.stamp})["id"]
    make("Baum-Kind", make("Baum-Ziel", data.page))
    make("Baum-Quelle", data.page)


@part("HomeUITests/test135_SharedPages", always=True)
def shared_page(data):
    """Below the test page "Geteilt<stamp>", public on the web, for the list of shared pages; the test ends its share."""
    page = data.call("pages/create", {"spaceId": data.space, "parentPageId": data.page, "title": "Geteilt" + data.stamp})["id"]
    data.call("shares/create", {"pageId": page, "includeSubPages": False, "searchIndexing": False})


@part("PageUITests/test77_PageAttachments", always=True)
def attachment(data):
    """A file on the test page for the attachments list; the test opens and deletes it."""
    data.api.upload(data.page, f"Anhang{data.stamp}.txt", f"Anhang für den UI-Test {data.stamp}\n".encode(), "text/plain")


@part("HomeUITests", "BaseUITests/test26_BaseCreateAndEditEntry", "PageUITests/test33_Comments",
      "PageUITests/test64_LinksLeaveTheAppAsInABrowser", "PageUITests/test71_CommentLink", always=True)
def mentions(data):
    """Two mentions of the admin for the bell (test18 opens one, test31 swipes one away), posted by "Test-Kollegin" as
    comments on the test page, and her reply to one of them (test33). test26 picks her as a person."""
    subprocess.run([TOOLS / "seed-notifications.py", data.page, "--count", "2"], check=True, stdout=sys.stderr)


@part("BaseUITests", "BlockMenuUITests/test121_LineListAndCardMenus", always=True)
def databases(data):
    """The databases "Kanban-Test", "Datenbank-Test" and "Projekte › Projektplan" and the page "Datenbank-Einbettung"."""
    made = subprocess.run([TOOLS / "seed-bases.py", data.page], check=True, stdout=subprocess.PIPE, text=True).stdout
    prefix = "DOCMOST_UITEST_"
    for line in made.splitlines():
        key, _, value = line.partition("=")
        if key.removeprefix(prefix) in ("BASE", "BASE_HOST", "BASE_FULL", "BASE_NESTED", "BASE_IDS"):
            data.environment[key.removeprefix(prefix)] = value
    if not data.environment.get("BASE_IDS"):
        raise LookupError("Tools/seed-bases.py named no database")


@part("PageUITests/test78_Templates", "PageUITests/test110_TemplateFields")
def templates(data):
    """"Vorlage<stamp> Bereich" of the test page's space and "Vorlage<stamp> Global" (Enterprise feature `templates`), from
    Docmost 0.98 on also "Vorlage<stamp> Felder" with a text and a choice field (test110). Those an earlier run left behind
    (it didn't end) go first: with two more pairs, test78's own lay off the screen (November 11, 2026). Without the license
    nothing is made, and that fails no run."""
    call, stamp = data.call, data.stamp
    try:
        left, cursor = [], None
        while True:
            found = call("templates", {"limit": 100, **({"cursor": cursor} if cursor else {})})
            left += [t for t in found["items"] if re.fullmatch(r"Vorlage\d{6} (Bereich|Global|Felder)", t.get("title") or "")]
            cursor = found["meta"].get("nextCursor") if found["meta"].get("hasNextPage") else None
            if not cursor:
                break
        for template in left:
            say(f"Template left behind by an earlier run, deleted: \"{template['title']}\"")
            call("templates/delete", {"templateId": template["id"]})
        content = doc(block("heading", text("Agenda" + stamp), level=2), paragraph("Aus der Vorlage"))
        made = [call("templates/create", {"title": f"Vorlage{stamp} Bereich", "spaceId": data.space, "content": content})["id"],
                call("templates/create", {"title": f"Vorlage{stamp} Global", "icon": "📝", "content": content})["id"]]
        if at_least(data.version, 0, 98):
            def field(name, kind, *options):
                return block("templateVariable", id=str(uuid.uuid4()), name=name, fieldType=kind, options=list(options))
            fields = doc(paragraph("Kunde: ", field("Kunde", "text")), paragraph("Stand: ", field("Stand", "select", "offen", "fertig")))
            made.append(call("templates/create", {"title": f"Vorlage{stamp} Felder", "spaceId": data.space, "content": fields})["id"])
        data.environment["TEMPLATES"] = ",".join(made)
    except ApiError as error:
        say(f"No templates for the template tests (license?): {error}")


@part("BlockMenuUITests/test84_PreviewStaysOpenWhenABlockComesInAbove")
def two_clients(data):
    """A PDF of two pages between two paragraphs."""
    page = data.fixture("Fixture: Zwei Clients")
    pdf = data.stored(page, "Zwei-Seiten.pdf", lambda: seed_fixtures().pdf_of(["Seite 1 von 2", "Seite 2 von 2"]), "application/pdf")
    data.fill(page, paragraph("Oben"), block("pdf", **pdf, name="Zwei-Seiten.pdf"), paragraph("Unten"))
    data.environment["TWO_CLIENTS_PAGE"] = page


@part("PageUITests/test107_FindCentersAMatchDeepInALongList", "PageUITests/test108_FindAsksAgainForABlockThatWasntBuilt")
def deep_match(data):
    """150 paragraphs, then one list of 40 items whose last holds the only "Q" of the page: so far down that the list isn't
    built when the page opens (with 30 paragraphs it was, and find needed no jump). Filled anew only where the page doesn't
    have that many blocks, as after a change here."""
    page = data.fixture("Fixture: Tiefer Treffer")
    items = [block("listItem", paragraph(f"Punkt {n}" if n < 40 else "Qwertpunkt am Ende")) for n in range(1, 41)]
    blocks = [paragraph(f"Vor der Liste, Absatz {n}.") for n in range(1, 151)] + [block("bulletList", *items)]
    if len(data.blocks(page)) != len(blocks):
        data.fill(page, *blocks)


@part("PageUITests/test85_AppendNoteKeptAcrossLaunches", "PageUITests/test86_AppendNoteRefusedOnAPageWithFootnotes")
def append_note(data):
    """A page without footnotes, as the test page has them after test35, and one with a footnote, where no note may go
    (Docmost's append would put it after the footnotes)."""
    page = data.fixture("Fixture: Notiz anhängen")
    data.fill(page, paragraph("Notizen kommen ans Ende."))
    data.environment["APPEND_PAGE"] = page
    page = data.fixture("Fixture: Notiz und Fußnote")
    data.fill(page, paragraph("Ein Satz mit Fußnote", footnote_reference("uitestfn", "1"), "."),
              footnotes(footnote("uitestfn", "1", "Die Fußnote.")))
    data.environment["FOOTNOTES_PAGE"] = page


def footnote_reference(id, number):
    return {"type": "footnoteReference", "attrs": {"class": "footnote-ref", "data-id": id, "referenceNumber": number, "href": "#fn:" + number}}


def footnote(id, number, value):
    return {"type": "footnote", "attrs": {"id": "fn:" + number, "data-id": id}, "content": [paragraph(value)]}


def footnotes(*notes):
    return {"type": "footnotes", "attrs": {"class": "footnotes"}, "content": list(notes)}


@part("TableUITests/test113_ColumnOrderOfDocmost0981")
def column_order(data):
    """A table whose columns show in the order 3, 1, 2 and footnotes shown in the order of their references (B, then A), as
    Docmost 0.98.1's block edits leave them, the cells and footnotes where they were. The server takes no such order
    through its API, so Engine/tools/seed-child-order.ts writes it as a collab client."""
    if not at_least(data.version, 0, 98, 1):
        return
    page = data.fixture("Fixture: Spaltenreihenfolge")
    def row(kind, *values):
        return [cell(paragraph(value), kind=kind) for value in values]
    # Numbered as the footnotes are stored: B's reference comes first, B is the second footnote.
    data.fill(page, paragraph("Zuerst B", footnote_reference("uitestfnb", "2"), ", dann A", footnote_reference("uitestfna", "1"), "."),
              table(row("tableHeader", "Spalte 1", "Spalte 2", "Spalte 3"), row("tableCell", "Zelle eins", "Zelle zwei", "Zelle drei")),
              footnotes(footnote("uitestfna", "1", "Fußnote A"), footnote("uitestfnb", "2", "Fußnote B")))
    # The token goes to the tool in its environment, not on its command line.
    environment = {**os.environ, "SEED_COLLAB_URL": base_url().replace("http", "ws", 1) + "/collab", "SEED_PAGE": page,
                   "SEED_TOKEN": data.call("auth/collab-token")["token"], "COLUMNS": "3,1,2"}
    subprocess.run(["node", "tools/run.mjs", "tools/seed-child-order.ts"], cwd=TOOLS.parent / "Engine", env=environment, check=True,
                   stdout=sys.stderr)
    data.environment["ORDER_PAGE"] = page


@part("BlockMenuUITests/test118_ImageMenu")
def image_menu(data):
    """The images "Erstes<stamp>" and "Zweites<stamp>" between three lines."""
    page = data.fixture("Fixture: Bildmenü")
    file = data.stored(page, "verlauf.png", lambda: seed_fixtures().gradient_png(), "image/png")
    def image(alt):
        return block("image", **file, alt=alt + data.stamp, align="center")
    data.fill(page, paragraph("Über den Bildern"), image("Erstes"), paragraph("Mitte"), image("Zweites"), paragraph("Unter den Bildern"))
    data.environment["IMAGE_PAGE"] = page


@part("BlockMenuUITests/test119_VideoAndDiagramMenus")
def media_menu(data):
    """A video and the diagram "Diagramm<stamp>" between three lines. The video's file is no film: the menu doesn't play it."""
    page = data.fixture("Fixture: Medienmenü")
    svg = (b'<svg xmlns="http://www.w3.org/2000/svg" width="320" height="120" viewBox="0 0 320 120">'
           b'<rect x="8" y="8" width="304" height="104" rx="12" fill="#d9e8f5" stroke="#4a7fb0" stroke-width="3"/>'
           b'<text x="160" y="68" font-family="sans-serif" font-size="22" text-anchor="middle">Diagramm</text></svg>')
    video = data.stored(page, "film.mp4", lambda: b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom" + bytes(64), "video/mp4")
    diagram = data.stored(page, "diagramm.drawio.svg", lambda: svg, "image/svg+xml")
    data.fill(page, paragraph("Über den Medien"), block("video", **video, align="center"), paragraph("Mitte"),
              block("drawio", **diagram, title="Diagramm" + data.stamp, align="center"), paragraph("Unter den Medien"))
    data.environment["MEDIA_PAGE"] = page


@part("BlockMenuUITests/test120_FileAndEmbedMenus")
def file_menu(data):
    """The PDF "PDF<stamp>.pdf", the attachment "Anhang<stamp>.pdf" (a PDF too; the test turns each into the other), the
    audio "Ton<stamp>" (no sound: the menu doesn't play it), an embed of https://example.com/karte<stamp>, one without a
    link and the PDF "Haengt<stamp>.pdf" whose upload stalled: its placeholder without a file, as a closed uploader's tab
    leaves it."""
    page, stamp = data.fixture("Fixture: Dateimenü"), data.stamp
    first = data.stored(page, "erstes.pdf", lambda: seed_fixtures().pdf_of(["Erstes"]), "application/pdf")
    second = data.stored(page, "zweites.pdf", lambda: seed_fixtures().pdf_of(["Zweites"]), "application/pdf", address="url")
    sound = data.stored(page, "ton.mp3", lambda: b"ID3" + bytes(64), "audio/mpeg")
    data.fill(page, paragraph("Über den Dateien"), block("pdf", **first, name=f"PDF{stamp}.pdf"), paragraph("Mitte"),
              block("attachment", **second, name=f"Anhang{stamp}.pdf", mime="application/pdf"),
              block("audio", **sound, name="Ton" + stamp),
              block("embed", src="https://example.com/karte" + stamp, provider="iframe"),
              block("embed", src="", provider="iframe"),
              block("pdf", src="", placeholder={"id": "uitest" + stamp, "name": f"Haengt{stamp}.pdf"}),
              paragraph("Unter den Dateien"))
    data.environment["FILE_PAGE"] = page


@part("BlockMenuUITests/test121_LineListAndCardMenus")
def block_menu(data):
    """A divider, a page break, the link card "Linkkarte<stamp>", an integration card, the subpages "Kinder<stamp>", the
    pages by label "Etiketten<stamp>", the SharePoint folder "Ordner<stamp>" and file "Datei<stamp>.docx", and the database
    "Kanban-Test"."""
    stamp, base = data.stamp, data.environment.get("BASE")
    if not base:
        raise LookupError("No database (Tools/seed-bases.py)")
    page = data.fixture("Fixture: Blockmenü")
    sharepoint = "https://contoso.sharepoint.com/sites/uitest/"
    data.fill(page, paragraph("Über den Blöcken"), block("horizontalRule"), block("pageBreak"), paragraph("Mitte"),
              block("linkCard", url="https://example.com/link" + stamp, title="Linkkarte" + stamp),
              block("integrationCard", url="https://github.com/docmost/docmost/issues/" + stamp, provider="github"),
              block("subpages", heading="Kinder" + stamp), block("itemsByLabel", heading="Etiketten" + stamp),
              block("microsoftFolder", name="Ordner" + stamp, webUrl=sharepoint + "Ordner" + stamp),
              block("microsoftFile", items=[{"name": f"Datei{stamp}.docx", "webUrl": f"{sharepoint}Datei{stamp}.docx"}]),
              block("base", pageId=base), paragraph("Unter den Blöcken"))
    data.environment["BLOCK_PAGE"] = page


@part("BlockMenuUITests/test143_BlocksOfDocmost099")
def docmost_099(data):
    """Docmost 0.99's blocks between two paragraphs: HTML, the Box file "Datei<stamp>.docx", the Dropbox folder
    "Ordner<stamp>" and a SharePoint folder, both shown as pictures on the web."""
    if not at_least(data.version, 0, 99):
        return
    page, stamp = data.fixture("Fixture: Docmost 0.99"), data.stamp
    data.fill(page, paragraph("Über den Blöcken"),
              block("htmlBlock", htmlBlockId="019b7000-0000-7000-8000-000000000001", revision=3, height=240),
              block("cloudFile", provider="box", align="center",
                    items=[{"itemId": "123", "name": f"Datei{stamp}.docx", "webUrl": "https://app.box.com/file/123"}]),
              block("cloudFolder", provider="dropbox", itemId="id:abc", name="Ordner" + stamp, view="gallery",
                    webUrl="https://www.dropbox.com/home/Ordner" + stamp),
              block("microsoftFolder", driveId="d", itemId="i", name="SharePoint" + stamp, view="gallery",
                    webUrl="https://contoso.sharepoint.com/sites/uitest/" + stamp),
              paragraph("Unter den Blöcken"))
    data.environment["DOCMOST099_PAGE"] = page


@part("BlockMenuUITests/test122_ContainerActionsInTheKeyboardBar")
def keyboard_bar(data):
    """A list with "Listenpunkt<stamp>" and a nested numbered list with "Verschachtelt<stamp>", the quote "Zitat<stamp>", an
    open toggle "Aufklappen<stamp>" holding "Absatz<stamp>" and a list with "Innen<stamp>", and a table with the cell
    "Zelle<stamp>"."""
    page, stamp = data.fixture("Fixture: Blockleiste"), data.stamp
    def item(*content):
        return block("listItem", *content)
    data.fill(page, paragraph("Über der Leiste"),
              block("bulletList", item(paragraph("Listenpunkt" + stamp), block("orderedList", item(paragraph("Verschachtelt" + stamp))))),
              block("blockquote", paragraph("Zitat" + stamp)),
              block("details", block("detailsSummary", text("Aufklappen" + stamp)),
                    block("detailsContent", paragraph("Absatz" + stamp), block("bulletList", item(paragraph("Innen" + stamp)))), open=True),
              table([cell(paragraph("Zelle" + stamp)), cell(paragraph())]), paragraph("Unter der Leiste"))
    data.environment["BAR_PAGE"] = page


@part("BlockMenuUITests/test123_BoxActionsInTheKeyboardBar")
def boxes(data):
    """The info callout "Hinweis<stamp>", two columns "Links<stamp>" and "Rechts<stamp>", the tabs "Eins", with a table with
    the cell "Zelle<stamp>", and "Zwei", with the line "Zwei<stamp>", a Mermaid diagram, and two columns with a divider
    each."""
    page, stamp = data.fixture("Fixture: Kastenleiste"), data.stamp
    def tab(label, content):
        return block("tab", block("tabLabel", text(label)), block("tabPanel", content))
    data.fill(page, paragraph("Über den Kästen"), block("callout", paragraph("Hinweis" + stamp), type="info"),
              block("columns", block("column", paragraph("Links" + stamp)), block("column", paragraph("Rechts" + stamp)), layout="two_equal"),
              block("tabs", tab("Eins", table([cell(paragraph("Zelle" + stamp))])), tab("Zwei", paragraph("Zwei" + stamp))),
              block("codeBlock", text(f"graph TD\n  A{stamp} --> B"), language="mermaid"),
              block("columns", *[block("column", block("horizontalRule"))] * 2, layout="two_equal"), paragraph("Unter den Kästen"))
    data.environment["BOX_PAGE"] = page


@part("BlockMenuUITests/test124_FormulaEditorAndYouTubeMenu")
def formula(data):
    """The formula "x_{<stamp>}", a block of the type `youtube`, a callout with only the formula "y", and two columns with
    only an embedded synced block each, whose source doesn't exist."""
    page = data.fixture("Fixture: Formelmenü")
    missing = block("column", block("transclusionReference", sourcePageId=page, transclusionId="uitest-missing"))
    data.fill(page, paragraph("Über der Formel"), block("mathBlock", text="x_{" + data.stamp + "}"),
              block("youtube", src="https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
              block("callout", block("mathBlock", text="y"), type="info"),
              block("columns", missing, missing, layout="two_equal"), paragraph("Unter der Formel"))
    data.environment["MATH_PAGE"] = page


@part("TableUITests/test125_SlashInATableCell")
def table_cells(data):
    """A table with the cells "Zelle<stamp>" and "Liste<stamp>"."""
    page = data.fixture("Fixture: Zellenmenü")
    data.fill(page, paragraph("Über der Tabelle"), table([cell(paragraph("Zelle" + data.stamp)), cell(paragraph("Liste" + data.stamp))]),
              paragraph("Unter der Tabelle"))
    data.environment["CELL_PAGE"] = page


@part("HomeUITests/test47_BackSavesTitle", "HomeUITests/test48_FavoritesShowRename", "HomeUITests/test51_RecentlyUpdatedShowsRename")
def renamed(data):
    """A page for each rename test, named back each run (also after a run that renamed one to "Umbenennen47x<stamp>") and
    updated last, which keeps them near the top of Recently Updated: first in a short run, below the pages the tests before
    them update in a whole run (the tests scroll to their rows). test48's favorite goes. They shared "Datenbank-Einbettung"
    before: a test that failed before restoring its title failed the ones after it as well (November 9, 2026)."""
    for title in ("Umbenennen47", "Umbenennen48", "Umbenennen51"):
        found = [page for page in data.under_fixtures()[1] if (page.get("title") or "").startswith(title)]
        page = found[0]["id"] if found else data.fixture(title)
        for extra in found[1:]:
            data.call("pages/delete", {"pageId": extra["id"], "permanentlyDelete": True})
        data.fill(page, paragraph("Zum Umbenennen."), title=title)
        if title == "Umbenennen48":
            try:
                data.call("favorites/remove", {"type": "page", "pageId": page})
            except ApiError:
                pass  # not a favorite


def say(message):
    print(message, file=sys.stderr)


def test_page(slug, title):
    """The test page, new each run. Resetting one page's content instead left every run's content in the page's Yjs state:
    on November 9, 2026 it held 366 KB for 5 KB of content, the app took about 3 s to open it, and once the first open
    after a server start didn't sync within 60 s. The earlier run's page goes for good, with its subpages, comments and
    files; a new page comes last at the root, where the tree's drag test expects it.

    Root pages that earlier runs left behind go too: a run that didn't end skips the clean-up after the checks, and with
    them test11 can't see the test page and the tree's first row together (November 11, 2026). They are those of test6
    ("Neue Seite <stamp>", untitled if it stopped before its title) and test78 ("Vorlage<stamp> Bereich|Global"). An
    untitled one may also be someone's page not named yet: it goes only without subpages, and to the trash."""
    call = session().call
    space = call("spaces/info", {"spaceId": slug})["id"]
    left = re.compile(r"Neue Seite \d{6}|Vorlage\d{6} (Bereich|Global|Felder)")
    # Every root page, however many: one of that title left behind would be found in its place by the tests that search.
    for page in children(call, space):
        name = page.get("title") or ""
        if name != title and not left.fullmatch(name) and (name or page.get("hasChildren")):
            continue
        if name != title:
            say(f"Left behind by an earlier run, {'deleted' if name else 'moved to the trash'}: \"{name}\"")
        call("pages/delete", {"pageId": page["id"], "permanentlyDelete": bool(name)})
    page = call("pages/create", {"spaceId": space, "title": title})["id"]
    # Through Yjs, so the editor sees it too. JSON, since Docmost's Markdown import adds an empty task item after the first
    # paragraph.
    call("pages/update", {"pageId": page, "operation": "replace", "format": "json",
                          "content": json.loads((TOOLS / "editor-test-page.json").read_text())})
    print(page)


def make(page, stamp, version):
    data, failed = Data(page, stamp, version), False
    for make_part, tests, always in PARTS:
        if not any(ran(test) for test in tests):
            continue
        try:
            make_part(data)
        except (ApiError, LookupError, OSError, subprocess.CalledProcessError) as error:
            say(f"No test data for {', '.join(tests)}: {error}")
            failed = failed or always or at_least(version, 0, 98, 1)
        except Exception:
            say(f"No test data for {', '.join(tests)}:")
            traceback.print_exc()
            failed = True
    for key, value in data.environment.items():
        print(f"DOCMOST_UITEST_{key}={value}")
    sys.exit(1 if failed else 0)


def colleague(folder):
    """The colleague of two-client tests: a test that writes <name>.json into this folder, the body of a page update, gets
    it sent as another client's change (the server applies it through Yjs, as it does the web editor's), then <name>.done."""
    call, sent = session().call, set()
    while os.path.isdir(folder):
        for name in sorted(os.listdir(folder)):
            if name.endswith(".json") and name not in sent:
                sent.add(name)
                try:
                    with open(os.path.join(folder, name)) as request:
                        call("pages/update", json.load(request))
                except Exception as error:
                    say(f"The colleague's change {name} failed: {error}")
                open(os.path.join(folder, name[:-5] + ".done"), "w").close()
        time.sleep(0.2)


if __name__ == "__main__":
    command, *words = sys.argv[1:] or [""]
    if (command, len(words)) not in (("test-page", 2), ("data", 3), ("colleague", 1)):
        sys.exit(__doc__)
    {"test-page": test_page, "data": make, "colleague": colleague}[command](*words)
