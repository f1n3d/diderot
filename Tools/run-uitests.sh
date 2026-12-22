#!/usr/bin/env bash
# Runs the UI tests (taps in the native editor) against the dev instance, then checks via the API what reached
# the server. Screenshots of the runs end up in Tools/.cache/uitests-attachments/.
#
#   Tools/run-uitests.sh                        # iPhone 18 Pro simulator
#   DEVICE="iPad Pro 11-inch (M5)" Tools/run-uitests.sh
#   UDID=<device UDID> Tools/run-uitests.sh     # on the connected iPhone (server <mac>.local:$PORT)
#   ONLY=EditorUITests/test16_ExitListKeepsKeyboard,HomeUITests Tools/run-uitests.sh   # selected tests and their checks
#   SHOTS_DIR=Tools/.cache/shots Tools/run-uitests.sh                                 # screenshots as files too
#   AREA=schnell Tools/run-uitests.sh   # one app area: schnell (10 core tests), editor, bloecke, seiten, datenbanken, server
#   PORT=3001 Tools/run-uitests.sh      # against the Docmost 0.97 dev instance (~/Repositories/docmost-dev-097)
#   PORT=3002 Tools/run-uitests.sh      # against the Docmost 0.98 dev instance (~/Repositories/docmost-dev-098)
#   PORT=3003 Tools/run-uitests.sh      # against the Docmost 0.98.1 dev instance (~/Repositories/docmost-dev-0981)
#   PORT=3004 Tools/run-uitests.sh      # against the Docmost 0.98.2 dev instance (~/Repositories/docmost-dev-0982)
#
# Each run makes its test page anew: "Editor-Test" at the root of the space "demo" (DOCMOST_UITEST_PAGE_TITLE,
# DOCMOST_UITEST_SPACE_SLUG). A page of that title there from an earlier run is deleted for good, with its subpages.
set -euo pipefail
cd "$(dirname "$0")/.."
# What a run leaves is this user's only: the result bundle (XCTest writes every typed text into its activities, the
# password test12 signs in with among them), the logs and the screenshots stay after the run. The password isn't
# pasted instead: the Simulator syncs its pasteboard with the Mac's.
umask 077
mkdir -p Tools/.cache && chmod 700 Tools/.cache

# One UI run at a time on this Mac, from any checkout: two share the simulator and the dev instance, and each deletes
# the other's test page. A lock left by a run that was killed goes with the next run.
LOCK="${TMPDIR:-/tmp}/diderot-uitests.lock"
if ! mkdir "$LOCK" 2> /dev/null; then
  HOLDER=$(cat "$LOCK/pid" 2> /dev/null || true)
  if [ -n "$HOLDER" ] && kill -0 "$HOLDER" 2> /dev/null; then
    echo "A UI run is going already (PID $HOLDER): one at a time" >&2
    exit 1
  fi
  rm -rf "$LOCK" && mkdir "$LOCK"
fi
echo $$ > "$LOCK/pid"
# What runs beside the script ends with it, however it ends.
cleanup() {
  # Waited for once ended: bash then doesn't print the job's whole text as "Terminated".
  for job in "${KEYBOARD_KEEPER:-}" "${WATCHDOG:-}"; do [ -z "$job" ] || { kill "$job"; wait "$job"; } 2> /dev/null || true; done
  [ -z "${COLLEAGUE:-}" ] || rm -rf "$COLLEAGUE"
  rm -rf "$LOCK"
}
trap cleanup EXIT
# The whole suite takes over an hour: the Mac doesn't go to sleep meanwhile.
caffeinate -i -w $$ &

[ $# -eq 0 ] || { echo "run-uitests.sh takes no page ID any more: it makes the test page anew (see its head)" >&2; exit 1; }
SPACE_SLUG="${DOCMOST_UITEST_SPACE_SLUG:-demo}"
PAGE_TITLE="${DOCMOST_UITEST_PAGE_TITLE:-Editor-Test}"
DEVICE="${DEVICE:-iPhone 18 Pro}"
DERIVED="Tools/.cache/DerivedData"
RESULTS="Tools/.cache/uitests.xcresult"
ATTACHMENTS="Tools/.cache/uitests-attachments"
STAMP="$(date +%H%M%S)"
PORT="${PORT:-3000}"
# The dev instance the seed tools and the checks below talk to (from the Mac).
export DOCMOST_SEED_URL="http://localhost:$PORT"
rm -rf "$RESULTS" "$ATTACHMENTS"

if [ -n "${UDID:-}" ]; then
  DEFAULT_SERVER="http://$(scutil --get LocalHostName).local:$PORT"
  # Second address of the same dev instance for the server-switch test (the device reaches it via the LAN address).
  ALT_SERVER="http://$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1):$PORT"
else
  DEFAULT_SERVER="$DOCMOST_SEED_URL"
  ALT_SERVER="http://127.0.0.1:$PORT"
  UDID=$(Tools/simulator-udid.py "$DEVICE")
  # The simulator's on-screen keyboard stays up while a test types. With automatic minimization on, as the test
  # simulator had it on November 18, 2026, the keyboard folds away once XCUITest's keys arrive (they count as a
  # hardware keyboard's) and comes back a moment later, or not until the app starts again: a tap on a text field brings
  # none then. What a test expects above the keyboard lies elsewhere meanwhile (test32's match on November 16, 2026).
  # The setting is the simulator's own. It is looked at every few seconds while the script runs and turned off again
  # where it is on: the simulator turned it back on once during a run of the editor area, and not in the next one;
  # what did it wasn't found. Only written when it is on, so the simulator hears of no change while it stays off.
  xcrun simctl bootstatus "$UDID" -b > /dev/null
  # iOS's default, "large", on a new simulator puts what test33 and test67 look for below the screen or under a bar.
  xcrun simctl ui "$UDID" content_size medium
  keyboard_stays_up() {
    [ "$(xcrun simctl spawn "$UDID" defaults read com.apple.keyboard.preferences AutomaticMinimizationEnabled 2> /dev/null)" != 0 ] || return 0
    xcrun simctl spawn "$UDID" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool NO &&
      echo "$(date +%H:%M:%S) The simulator's automatic minimization was on: turned off"
  }
  keyboard_stays_up || echo "Automatic minimization couldn't be turned off: the simulator's keyboard may fold away" >&2
  # Until the script ends, however it ends.
  (while kill -0 $$ 2> /dev/null && perl -e 'sleep 3'; do keyboard_stays_up 2> /dev/null || true; done) &
  KEYBOARD_KEEPER=$!
fi

# The user the tests sign in as: the admin from .env, unless DOCMOST_DEBUG_EMAIL and DOCMOST_DEBUG_PASSWORD say
# otherwise. The API calls below sign in as the same user through Tools/dev_api.py (DOCMOST_API_*), which caches the
# token; neither the password nor the token goes on a command line, where ps would show it.
DEV_ADMIN_EMAIL=$(Tools/dev_api.py setting DEV_ADMIN_EMAIL)
DEV_ADMIN_PASSWORD=$(Tools/dev_api.py setting DEV_ADMIN_PASSWORD)
export DOCMOST_API_EMAIL="${DOCMOST_DEBUG_EMAIL-$DEV_ADMIN_EMAIL}" DOCMOST_API_PASSWORD="${DOCMOST_DEBUG_PASSWORD-$DEV_ADMIN_PASSWORD}"
export PYTHONPATH="$PWD/Tools${PYTHONPATH:+:$PYTHONPATH}"
api() { Tools/dev_api.py call "$@"; } # api <path> [key=value | key:=json … | -] [--field name] → the answer's data
api users/me > /dev/null || { echo "Signing in failed" >&2; exit 1; }

# The server's version and installed integrations: tests of content Docmost 0.97 introduced skip on older servers,
# the paste test without a GitHub integration (a stand-in one will do, see README.md). Docmost 0.98 lists the installed
# ones under integrations/installed and answers integrations, 0.97's path, with all it offers: those have no id, and
# only the installed ones count.
SERVER_VERSION=$(api version --field currentVersion 2>/dev/null || true)
# A step that makes test data and fails fails the run: the tests and checks needing it skip, and the run passed.
SETUP_FAILED=0
[ -n "$SERVER_VERSION" ] || { echo "Could not read the server's version: the tests of Docmost 0.97 and later skip" >&2; SETUP_FAILED=1; }
INTEGRATIONS=$({ api integrations/installed || api integrations; } 2>/dev/null |
  python3 -c 'import json, sys; print(",".join(i["type"] for i in json.load(sys.stdin) if "id" in i))' 2>/dev/null || true)
echo "Docmost ${SERVER_VERSION:-(version unknown)} on port $PORT${INTEGRATIONS:+, integrations: $INTEGRATIONS}"
docmost_097() {
  python3 -c 'import sys; v = sys.argv[1].split("."); sys.exit(0 if len(v) > 1 and (int(v[0]), int(v[1])) >= (0, 97) else 1)' \
    "$SERVER_VERSION" 2>/dev/null
}
docmost_098() {
  python3 -c 'import sys; v = sys.argv[1].split("."); sys.exit(0 if len(v) > 1 and (int(v[0]), int(v[1])) >= (0, 98) else 1)' \
    "$SERVER_VERSION" 2>/dev/null
}
# Patch releases count from 0.98.1, which changed the format.
docmost_0981() {
  python3 -c 'import sys; v = sys.argv[1].split("."); sys.exit(0 if len(v) > 2 and (int(v[0]), int(v[1]), int(v[2])) >= (0, 98, 1) else 1)' \
    "$SERVER_VERSION" 2>/dev/null
}

# no_page <message>: a page some tests need wasn't made; they skip. Fails the run from Docmost 0.98.1 on, whose format has
# every block of these pages: an older server may refuse one it doesn't know.
no_page() {
  echo "$1" >&2
  if docmost_0981; then SETUP_FAILED=1; fi
}

# The test page, new each run. Resetting one page's content instead left every run's content in the page's Yjs state:
# on November 9, 2026 it held 366 KB for 5 KB of content, the app took about 3 s to open it, and once the first open
# after a server start didn't sync within 60 s. The earlier run's page goes for good, with its subpages, comments and
# files; a new page comes last at the root, where the tree's drag test expects it.
# Root pages that earlier runs left behind go too: a run that didn't end skips the clean-up after the checks, and with
# them test11 can't see the test page and the tree's first row together (November 11, 2026). They are those of test6
# ("Neue Seite <stamp>", untitled if it stopped before its title) and test78 ("Vorlage<stamp> Bereich|Global"). An
# untitled one may also be someone's page not named yet: it goes only without subpages, and to the trash.
PAGE=$(python3 - "$SPACE_SLUG" "$PAGE_TITLE" <<'PY'
import re, sys
from dev_api import session
slug, title = sys.argv[1], sys.argv[2]
call = session().call
space = call("spaces/info", {"spaceId": slug})["id"]
left = re.compile(r"Neue Seite \d{6}|Vorlage\d{6} (Bereich|Global|Felder)")
# Every root page, however many: one of that title left behind would be found in its place by the tests that search.
old, cursor = [], None
while True:
    pages = call("pages/sidebar-pages", {"spaceId": space, "limit": 100, **({"cursor": cursor} if cursor else {})})
    old += [page for page in pages["items"] if page.get("title") == title or left.fullmatch(page.get("title") or "")
            or (not page.get("title") and not page.get("hasChildren"))]
    cursor = pages["meta"].get("nextCursor") if pages["meta"].get("hasNextPage") else None
    if not cursor:
        break
for page in old:
    untitled = not page.get("title")
    if page.get("title") != title:
        print(f"Left behind by an earlier run, {'moved to the trash' if untitled else 'deleted'}: \"{page.get('title') or ''}\"",
              file=sys.stderr)
    call("pages/delete", {"pageId": page["id"], "permanentlyDelete": not untitled})
print(call("pages/create", {"spaceId": space, "title": title})["id"])
PY
) && [ -n "$PAGE" ] || { echo "Could not make the test page '$PAGE_TITLE' in the space '$SPACE_SLUG'" >&2; exit 1; }
echo "Test page: $PAGE"
export TEST_RUNNER_DOCMOST_UITEST_SPACE_SLUG="$SPACE_SLUG" TEST_RUNNER_DOCMOST_UITEST_PAGE_TITLE="$PAGE_TITLE"

# Two child pages of the test page for the sub-pages sort test (test70; Docmost offers the order from two pages on),
# created in the order B, A so that sorting by title changes it.
if docmost_097; then
  python3 - "$PAGE" <<'PY' || { echo "Could not create the child pages for the sub-pages test" >&2; SETUP_FAILED=1; }
import sys
from dev_api import session
page = sys.argv[1]
call = session().call
space = call("pages/info", {"pageId": page})["spaceId"]
for title in ["Sortiert B", "Sortiert A"]:
    call("pages/create", {"spaceId": space, "parentPageId": page, "title": title})
PY
fi

# Pages below the test page for the tree's drop zones (EditorUITests test79): "Baum-Ziel<stamp>" with the subpage
# "Baum-Kind<stamp>", then "Baum-Quelle<stamp>".
python3 - "$STAMP" "$PAGE" <<'PY' || { echo "Could not create the pages for the tree drop test" >&2; SETUP_FAILED=1; }
import sys
from dev_api import session
stamp, page = sys.argv[1], sys.argv[2]
call = session().call
space = call("pages/info", {"pageId": page})["spaceId"]
target = call("pages/create", {"spaceId": space, "parentPageId": page, "title": "Baum-Ziel" + stamp})
call("pages/create", {"spaceId": space, "parentPageId": target["id"], "title": "Baum-Kind" + stamp})
call("pages/create", {"spaceId": space, "parentPageId": page, "title": "Baum-Quelle" + stamp})
PY

# The test page's content (through Yjs, so the editor sees it too). JSON, since Docmost's Markdown import adds an empty
# task item after the first paragraph.
python3 -c 'import json, sys; print(json.dumps({"pageId": sys.argv[1], "operation": "replace", "format": "json", "content": json.load(open(sys.argv[2]))}))' \
  "$PAGE" Tools/editor-test-page.json \
  | api pages/update - > /dev/null \
  || { echo "Could not fill the test page" >&2; exit 1; }

# Two mentions of the admin for the bell tests (HomeUITests: test18 opens one, test31 swipes one away),
# posted by "Test-Kollegin" as comments on the test page, and her reply to one of them (EditorUITests test33).
Tools/seed-notifications.py "$PAGE" --count 2 || { echo "Could not create notifications for the bell tests" >&2; SETUP_FAILED=1; }

# A file on the test page for the attachments list (EditorUITests test77), which opens and deletes it.
mkdir -p Tools/.cache
ATTACHMENT="Tools/.cache/Anhang$STAMP.txt"
printf 'Anhang für den UI-Test %s\n' "$STAMP" > "$ATTACHMENT"
Tools/dev_api.py upload "$PAGE" "$ATTACHMENT" text/plain || { echo "Could not upload the file for the attachments test" >&2; SETUP_FAILED=1; }
rm -f "$ATTACHMENT"

# Databases "Kanban-Test", "Datenbank-Test" and "Projekte › Projektplan", and the page "Datenbank-Einbettung", for the BaseUITests.
while IFS='=' read -r key value; do
  case "$key" in DOCMOST_UITEST_BASE|DOCMOST_UITEST_BASE_HOST|DOCMOST_UITEST_BASE_FULL|DOCMOST_UITEST_BASE_NESTED|DOCMOST_UITEST_BASE_IDS) export "TEST_RUNNER_$key=$value" ;; esac
done < <(Tools/seed-bases.py "$PAGE" || echo "Could not create database test data" >&2)
[ -n "${TEST_RUNNER_DOCMOST_UITEST_BASE_IDS:-}" ] || SETUP_FAILED=1

# Templates for EditorUITests test78 (Enterprise feature `templates`): "Vorlage<stamp> Bereich" of the test page's space
# and "Vorlage<stamp> Global"; their IDs for the check and clean-up below. Without the license nothing is made. Those
# an earlier run left behind (it didn't end) go first: with two more pairs, test78's own lay off the screen (November
# 11, 2026). On Docmost 0.98 also "Vorlage<stamp> Felder" for test110, with a text and a choice field.
TEMPLATES=$(python3 - "$STAMP" "$PAGE" "$SERVER_VERSION" <<'PY' || true
import re, sys, uuid
from dev_api import session
stamp, page, version = sys.argv[1], sys.argv[2], sys.argv[3]
call = session().call
space = call("pages/info", {"pageId": page})["spaceId"]
left, cursor = [], None
while True:
    found = call("templates", {"limit": 100, **({"cursor": cursor} if cursor else {})})
    left += [t for t in found["items"] if re.fullmatch(r"Vorlage\d{6} (Bereich|Global|Felder)", t.get("title") or "")]
    cursor = found["meta"].get("nextCursor") if found["meta"].get("hasNextPage") else None
    if not cursor:
        break
for template in left:
    print(f"Template left behind by an earlier run, deleted: \"{template['title']}\"", file=sys.stderr)
    call("templates/delete", {"templateId": template["id"]})
content = {"type": "doc", "content": [
    {"type": "heading", "attrs": {"level": 2}, "content": [{"type": "text", "text": "Agenda" + stamp}]},
    {"type": "paragraph", "content": [{"type": "text", "text": "Aus der Vorlage"}]}]}
made = [call("templates/create", {"title": "Vorlage" + stamp + " Bereich", "spaceId": space, "content": content})["id"],
        call("templates/create", {"title": "Vorlage" + stamp + " Global", "icon": "📝", "content": content})["id"]]
parts = [int(part) for part in version.split(".")[:2] if part.isdigit()]
if len(parts) == 2 and tuple(parts) >= (0, 98):
    def variable(name, kind, options=()):
        return {"type": "templateVariable", "attrs": {"id": str(uuid.uuid4()), "name": name, "fieldType": kind, "options": list(options)}}
    fields = {"type": "doc", "content": [
        {"type": "paragraph", "content": [{"type": "text", "text": "Kunde: "}, variable("Kunde", "text")]},
        {"type": "paragraph", "content": [{"type": "text", "text": "Stand: "}, variable("Stand", "select", ["offen", "fertig"])]}]}
    made.append(call("templates/create", {"title": "Vorlage" + stamp + " Felder", "spaceId": space, "content": fields})["id"])
print(",".join(made))
PY
)
[ -n "$TEMPLATES" ] || echo "No templates for the template test (license?)"
export TEST_RUNNER_DOCMOST_UITEST_TEMPLATES="$TEMPLATES"

# The page of the two-client test (EditorUITests test84), "Fixture: Zwei Clients" under "Fixtures"
# (Tools/seed-fixtures.py): a PDF of two pages between two paragraphs, its content made anew each run.
TWO_CLIENTS_PAGE=$(python3 - "$PAGE" <<'PY' || true
import importlib.util
import sys
from dev_api import session
api = session()
call = api.call
space = call("pages/info", {"pageId": sys.argv[1]})["spaceId"]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
page = child("Fixture: Zwei Clients", root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": "Fixture: Zwei Clients"})
content = call("pages/info", {"pageId": page["id"], "format": "json"}).get("content") or {}
pdf = next((node for node in content.get("content", []) if node.get("type") == "pdf"), None)
if pdf is None:
    spec = importlib.util.spec_from_file_location("seed_fixtures", "Tools/seed-fixtures.py")
    fixtures = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fixtures)
    file = api.upload(page["id"], "Zwei-Seiten.pdf", fixtures.pdf_of(["Seite 1 von 2", "Seite 2 von 2"]), "application/pdf")
    pdf = {"type": "pdf", "attrs": {"src": f"/api/files/{file['id']}/{file['fileName']}", "attachmentId": file["id"],
                                    "name": file["fileName"], "size": file["fileSize"]}}
paragraph = lambda text: {"type": "paragraph", "content": [{"type": "text", "text": text}]}
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": [paragraph("Oben"), pdf, paragraph("Unten")]},
                      "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$TWO_CLIENTS_PAGE" ] || no_page "No page for the two-client test"
export TEST_RUNNER_DOCMOST_UITEST_TWO_CLIENTS_PAGE="$TWO_CLIENTS_PAGE"

# The page of the find tests for a match deep in a long block (EditorUITests test107, test108), "Fixture: Tiefer
# Treffer" under "Fixtures": 150 paragraphs, then one list of 40 items whose last holds the only "Q" of the page. So
# far down that the list isn't built when the page opens: with 30 paragraphs it was, and find needed no jump. Made
# anew where the page doesn't have that many blocks, as after a change here.
python3 - "$PAGE" <<'PY' || no_page "No page for the find tests of a long list"
import sys
from dev_api import session
call = session().call
space = call("pages/info", {"pageId": sys.argv[1]})["spaceId"]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
def paragraph(text):
    return {"type": "paragraph", "content": [{"type": "text", "text": text}]}
items = [{"type": "listItem", "content": [paragraph(f"Punkt {n}" if n < 40 else "Qwertpunkt am Ende")]} for n in range(1, 41)]
blocks = [paragraph(f"Vor der Liste, Absatz {n}.") for n in range(1, 151)] + [{"type": "bulletList", "content": items}]
page = child("Fixture: Tiefer Treffer", root["id"])
if page is not None:
    has = (call("pages/info", {"pageId": page["id"], "format": "json"}).get("content") or {}).get("content") or []
    if len(has) != len(blocks):
        call("pages/delete", {"pageId": page["id"], "permanentlyDelete": True})
        page = None
if page is None:
    call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": "Fixture: Tiefer Treffer",
                          "content": {"type": "doc", "content": blocks}, "format": "json"})
PY
# The pages of "Append Note" (EditorUITests test85, test86) under "Fixtures", their content made anew each run:
# "Fixture: Notiz anhängen" without footnotes, as the test page has them after test35, and "Fixture: Notiz und Fußnote"
# with one, where no note may go (Docmost's append would put it after the footnotes).
NOTE_PAGES=$(python3 - "$PAGE" <<'PY' || true
import sys
from dev_api import session
call = session().call
space = call("pages/info", {"pageId": sys.argv[1]})["spaceId"]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
def made(title, blocks):
    page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
    call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
    return page["id"]
text = lambda value: {"type": "text", "text": value}
paragraph = lambda *nodes: {"type": "paragraph", "content": list(nodes)}
reference = {"type": "footnoteReference", "attrs": {"class": "footnote-ref", "data-id": "uitestfn", "referenceNumber": "1", "href": "#fn:1"}}
footnotes = {"type": "footnotes", "attrs": {"class": "footnotes"}, "content": [
    {"type": "footnote", "attrs": {"id": "fn:1", "data-id": "uitestfn"}, "content": [paragraph(text("Die Fußnote."))]}]}
print(made("Fixture: Notiz anhängen", [paragraph(text("Notizen kommen ans Ende."))]),
      made("Fixture: Notiz und Fußnote", [paragraph(text("Ein Satz mit Fußnote"), reference, text(".")), footnotes]))
PY
)
APPEND_PAGE=${NOTE_PAGES%% *} FOOTNOTES_PAGE=${NOTE_PAGES##* }
[ -n "$NOTE_PAGES" ] || no_page "No pages for the Append Note tests"
export TEST_RUNNER_DOCMOST_UITEST_APPEND_PAGE="$APPEND_PAGE" TEST_RUNNER_DOCMOST_UITEST_FOOTNOTES_PAGE="$FOOTNOTES_PAGE"

# The page of the column order test (EditorUITests test113, Docmost 0.98.1), "Fixture: Spaltenreihenfolge" under
# "Fixtures", its content made anew each run: a table whose columns show in the order 3, 1, 2 and footnotes shown in the
# order of their references (B, then A), as Docmost's block edits leave them, the cells and footnotes where they were.
# The server takes no such order through its API, so Engine/tools/seed-child-order.ts writes it as a collab client.
ORDER_PAGE=""
if docmost_0981; then
  ORDER_PAGE=$(python3 - "$PAGE" <<'PY' || true
import os, subprocess, sys
from dev_api import base_url, session
call = session().call
space = call("pages/info", {"pageId": sys.argv[1]})["spaceId"]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Spaltenreihenfolge"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
text = lambda value: {"type": "text", "text": value}
paragraph = lambda *nodes: {"type": "paragraph", "content": list(nodes)}
cell = lambda kind, value: {"type": kind, "attrs": {"colspan": 1, "rowspan": 1}, "content": [paragraph(text(value))]}
row = lambda kind, *values: {"type": "tableRow", "content": [cell(kind, value) for value in values]}
# Numbered as the footnotes are stored: B's reference comes first, B is the second footnote.
reference = lambda id, number: {"type": "footnoteReference",
                                "attrs": {"class": "footnote-ref", "data-id": id, "referenceNumber": number, "href": "#fn:" + number}}
footnote = lambda id, number, value: {"type": "footnote", "attrs": {"id": "fn:" + number, "data-id": id}, "content": [paragraph(text(value))]}
blocks = [
    paragraph(text("Zuerst B"), reference("uitestfnb", "2"), text(", dann A"), reference("uitestfna", "1"), text(".")),
    {"type": "table", "content": [row("tableHeader", "Spalte 1", "Spalte 2", "Spalte 3"),
                                  row("tableCell", "Zelle eins", "Zelle zwei", "Zelle drei")]},
    {"type": "footnotes", "attrs": {"class": "footnotes"},
     "content": [footnote("uitestfna", "1", "Fußnote A"), footnote("uitestfnb", "2", "Fußnote B")]},
]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
# The token goes to the tool in its environment, not on its command line.
environment = {**os.environ, "SEED_COLLAB_URL": base_url().replace("http", "ws", 1) + "/collab", "SEED_PAGE": page["id"],
               "SEED_TOKEN": call("auth/collab-token")["token"], "COLUMNS": "3,1,2"}
subprocess.run(["node", "tools/run.mjs", "tools/seed-child-order.ts"], cwd="Engine", env=environment, check=True, stdout=sys.stderr)
print(page["id"])
PY
  )
  [ -n "$ORDER_PAGE" ] || no_page "No page for the column order test"
fi
export TEST_RUNNER_DOCMOST_UITEST_ORDER_PAGE="$ORDER_PAGE"

# The page of the image menu test (EditorUITests test118), "Fixture: Bildmenü" under "Fixtures", its content made anew
# each run: the lines "Über den Bildern", "Mitte" and "Unter den Bildern", and between them the images "Erstes<stamp>"
# and "Zweites<stamp>", of the file its image had before (uploaded once, not on every run).
IMAGE_PAGE=$(python3 - "$PAGE" "$STAMP" <<'PY' || true
import importlib.util, sys
from dev_api import session
api = session()
call = api.call
space, stamp = call("pages/info", {"pageId": sys.argv[1]})["spaceId"], sys.argv[2]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Bildmenü"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
before = (call("pages/info", {"pageId": page["id"], "format": "json"}).get("content") or {}).get("content") or []
file = next(({"src": b["attrs"]["src"], "attachmentId": b["attrs"]["attachmentId"], "size": b["attrs"].get("size")} for b in before
             if b.get("type") == "image" and (b.get("attrs") or {}).get("attachmentId")), None)
if file is None:
    spec = importlib.util.spec_from_file_location("seed_fixtures", "Tools/seed-fixtures.py")
    fixtures = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fixtures)
    upload = api.upload(page["id"], "verlauf.png", fixtures.gradient_png(), "image/png")
    file = {"src": f"/api/files/{upload['id']}/{upload['fileName']}", "attachmentId": upload["id"], "size": upload["fileSize"]}
image = lambda alt: {"type": "image", "attrs": {**file, "alt": alt, "align": "center"}}
paragraph = lambda value: {"type": "paragraph", "content": [{"type": "text", "text": value}]}
blocks = [paragraph("Über den Bildern"), image("Erstes" + stamp), paragraph("Mitte"), image("Zweites" + stamp), paragraph("Unter den Bildern")]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$IMAGE_PAGE" ] || no_page "No page for the image menu test"
export TEST_RUNNER_DOCMOST_UITEST_IMAGE_PAGE="$IMAGE_PAGE"

# The page of the video and diagram menu test (EditorUITests test119), "Fixture: Medienmenü" under "Fixtures", its
# content made anew each run: the lines "Über den Medien", "Mitte" and "Unter den Medien", and between them a video and
# the diagram "Diagramm<stamp>", of the files they had before (uploaded once). The video's file is no film: the menu
# doesn't play it.
MEDIA_PAGE=$(python3 - "$PAGE" "$STAMP" <<'PY' || true
import sys
from dev_api import session
api = session()
call = api.call
space, stamp = call("pages/info", {"pageId": sys.argv[1]})["spaceId"], sys.argv[2]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Medienmenü"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
before = (call("pages/info", {"pageId": page["id"], "format": "json"}).get("content") or {}).get("content") or []
def stored(kind, name, data, mime):
    old = next((b["attrs"] for b in before if b.get("type") == kind and (b.get("attrs") or {}).get("attachmentId")), None)
    if old:
        return {"src": old["src"], "attachmentId": old["attachmentId"], "size": old.get("size")}
    upload = api.upload(page["id"], name, data, mime)
    return {"src": f"/api/files/{upload['id']}/{upload['fileName']}", "attachmentId": upload["id"], "size": upload["fileSize"]}
svg = (b'<svg xmlns="http://www.w3.org/2000/svg" width="320" height="120" viewBox="0 0 320 120">'
       b'<rect x="8" y="8" width="304" height="104" rx="12" fill="#d9e8f5" stroke="#4a7fb0" stroke-width="3"/>'
       b'<text x="160" y="68" font-family="sans-serif" font-size="22" text-anchor="middle">Diagramm</text></svg>')
video = stored("video", "film.mp4", b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom" + bytes(64), "video/mp4")
diagram = stored("drawio", "diagramm.drawio.svg", svg, "image/svg+xml")
paragraph = lambda value: {"type": "paragraph", "content": [{"type": "text", "text": value}]}
blocks = [paragraph("Über den Medien"), {"type": "video", "attrs": {**video, "align": "center"}}, paragraph("Mitte"),
          {"type": "drawio", "attrs": {**diagram, "title": "Diagramm" + stamp, "align": "center"}}, paragraph("Unter den Medien")]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$MEDIA_PAGE" ] || no_page "No page for the video and diagram menu test"
export TEST_RUNNER_DOCMOST_UITEST_MEDIA_PAGE="$MEDIA_PAGE"

# The page of the file and embed menu test (EditorUITests test120), "Fixture: Dateimenü" under "Fixtures", its content
# made anew each run: the lines "Über den Dateien", "Mitte" and "Unter den Dateien", and between them the PDF
# "PDF<stamp>.pdf", the attachment "Anhang<stamp>.pdf" (a PDF too), the audio "Ton<stamp>", an embed of
# https://example.com/karte<stamp>, one without a link and the PDF "Haengt<stamp>.pdf" whose upload stalled (its
# placeholder without a file, as a closed uploader's tab leaves it). Their files are found by name on the page, as the test
# converts the PDF and the attachment into each other, and uploaded once. The audio's file is no sound: the menu
# doesn't play it.
FILE_PAGE=$(python3 - "$PAGE" "$STAMP" <<'PY' || true
import importlib.util
import sys
from dev_api import session
api = session()
call = api.call
space, stamp = call("pages/info", {"pageId": sys.argv[1]})["spaceId"], sys.argv[2]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Dateimenü"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
before = (call("pages/info", {"pageId": page["id"], "format": "json"}).get("content") or {}).get("content") or []
files = {}
for block in before:
    attrs = block.get("attrs") or {}
    path = attrs.get("src") or attrs.get("url") or ""
    if attrs.get("attachmentId") and path:
        files.setdefault(path.rsplit("/", 1)[-1], {"path": path, "attachmentId": attrs["attachmentId"], "size": attrs.get("size")})
def stored(name, data, mime):
    if name not in files:
        upload = api.upload(page["id"], name, data, mime)
        files[name] = {"path": f"/api/files/{upload['id']}/{upload['fileName']}", "attachmentId": upload["id"], "size": upload["fileSize"]}
    return files[name]
spec = importlib.util.spec_from_file_location("seed_fixtures", "Tools/seed-fixtures.py")
fixtures = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixtures)
first = stored("erstes.pdf", fixtures.pdf_of(["Erstes"]), "application/pdf")
second = stored("zweites.pdf", fixtures.pdf_of(["Zweites"]), "application/pdf")
sound = stored("ton.mp3", b"ID3" + bytes(64), "audio/mpeg")
file = lambda stored, key: {key: stored["path"], "attachmentId": stored["attachmentId"], "size": stored["size"]}
paragraph = lambda value: {"type": "paragraph", "content": [{"type": "text", "text": value}]}
blocks = [paragraph("Über den Dateien"), {"type": "pdf", "attrs": {**file(first, "src"), "name": "PDF" + stamp + ".pdf"}}, paragraph("Mitte"),
          {"type": "attachment", "attrs": {**file(second, "url"), "name": "Anhang" + stamp + ".pdf", "mime": "application/pdf"}},
          {"type": "audio", "attrs": {**file(sound, "src"), "name": "Ton" + stamp}},
          {"type": "embed", "attrs": {"src": "https://example.com/karte" + stamp, "provider": "iframe"}},
          {"type": "embed", "attrs": {"src": "", "provider": "iframe"}},
          {"type": "pdf", "attrs": {"src": "", "placeholder": {"id": "uitest" + stamp, "name": "Haengt" + stamp + ".pdf"}}},
          paragraph("Unter den Dateien")]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$FILE_PAGE" ] || no_page "No page for the file and embed menu test"
export TEST_RUNNER_DOCMOST_UITEST_FILE_PAGE="$FILE_PAGE"

# The page of the menus of dividers, page breaks, page lists, cards and databases (EditorUITests test121), "Fixture:
# Blockmenü" under "Fixtures", its content made anew each run: the lines "Über den Blöcken", "Mitte" and "Unter den
# Blöcken", and between them a divider, a page break, a link card "Linkkarte<stamp>", an integration card, the subpages
# "Kinder<stamp>", the pages by label "Etiketten<stamp>", the SharePoint folder "Ordner<stamp>", the SharePoint file
# "Datei<stamp>.docx" and the database "Kanban-Test" (Tools/seed-bases.py).
BLOCK_PAGE=$(python3 - "$PAGE" "$STAMP" "${TEST_RUNNER_DOCMOST_UITEST_BASE:-}" <<'PY' || true
import sys
from dev_api import session
call = session().call
space, stamp, base = call("pages/info", {"pageId": sys.argv[1]})["spaceId"], sys.argv[2], sys.argv[3]
if not base:
    sys.exit("No database (Tools/seed-bases.py)")
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Blockmenü"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
sharepoint = "https://contoso.sharepoint.com/sites/uitest/"
paragraph = lambda value: {"type": "paragraph", "content": [{"type": "text", "text": value}]}
blocks = [paragraph("Über den Blöcken"), {"type": "horizontalRule"}, {"type": "pageBreak"}, paragraph("Mitte"),
          {"type": "linkCard", "attrs": {"url": "https://example.com/link" + stamp, "title": "Linkkarte" + stamp}},
          {"type": "integrationCard", "attrs": {"url": "https://github.com/docmost/docmost/issues/" + stamp, "provider": "github"}},
          {"type": "subpages", "attrs": {"heading": "Kinder" + stamp}},
          {"type": "itemsByLabel", "attrs": {"heading": "Etiketten" + stamp}},
          {"type": "microsoftFolder", "attrs": {"name": "Ordner" + stamp, "webUrl": sharepoint + "Ordner" + stamp}},
          {"type": "microsoftFile", "attrs": {"items": [{"name": "Datei" + stamp + ".docx", "webUrl": sharepoint + "Datei" + stamp + ".docx"}]}},
          {"type": "base", "attrs": {"pageId": base}}, paragraph("Unter den Blöcken")]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$BLOCK_PAGE" ] || no_page "No page for the block menu test"
export TEST_RUNNER_DOCMOST_UITEST_BLOCK_PAGE="$BLOCK_PAGE"

# The page of the keyboard bar's block actions (EditorUITests test122), "Fixture: Blockleiste" under "Fixtures", its
# content made anew each run: between the lines "Über der Leiste" and "Unter der Leiste" a list with "Listenpunkt<stamp>"
# and a nested numbered list with "Verschachtelt<stamp>", a quote "Zitat<stamp>", an open toggle "Aufklappen<stamp>"
# holding "Absatz<stamp>" and a list with "Innen<stamp>", and a table with the cell "Zelle<stamp>".
BAR_PAGE=$(python3 - "$PAGE" "$STAMP" <<'PY' || true
import sys
from dev_api import session
call = session().call
space, stamp = call("pages/info", {"pageId": sys.argv[1]})["spaceId"], sys.argv[2]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Blockleiste"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
text = lambda value: {"type": "text", "text": value}
paragraph = lambda value: {"type": "paragraph", "content": [text(value)]}
item = lambda *content: {"type": "listItem", "content": list(content)}
cell = lambda *content: {"type": "tableCell", "attrs": {"colspan": 1, "rowspan": 1}, "content": list(content)}
blocks = [paragraph("Über der Leiste"),
          {"type": "bulletList", "content": [item(paragraph("Listenpunkt" + stamp),
                                                  {"type": "orderedList", "content": [item(paragraph("Verschachtelt" + stamp))]})]},
          {"type": "blockquote", "content": [paragraph("Zitat" + stamp)]},
          {"type": "details", "attrs": {"open": True}, "content": [
              {"type": "detailsSummary", "content": [text("Aufklappen" + stamp)]},
              {"type": "detailsContent", "content": [paragraph("Absatz" + stamp),
                                                     {"type": "bulletList", "content": [item(paragraph("Innen" + stamp))]}]}]},
          {"type": "table", "content": [{"type": "tableRow", "content": [cell(paragraph("Zelle" + stamp)), cell({"type": "paragraph"})]}]},
          paragraph("Unter der Leiste")]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$BAR_PAGE" ] || no_page "No page for the keyboard bar test"
export TEST_RUNNER_DOCMOST_UITEST_BAR_PAGE="$BAR_PAGE"

# The page of the keyboard bar's actions on boxes (EditorUITests test123), "Fixture: Kastenleiste" under "Fixtures", its
# content made anew each run: between the lines "Über den Kästen" and "Unter den Kästen" an info callout "Hinweis<stamp>",
# two columns "Links<stamp>" and "Rechts<stamp>", the tabs "Eins", with a table with the cell "Zelle<stamp>", and "Zwei",
# with the line "Zwei<stamp>", a Mermaid diagram, and two columns with a divider each.
BOX_PAGE=$(python3 - "$PAGE" "$STAMP" <<'PY' || true
import sys
from dev_api import session
call = session().call
space, stamp = call("pages/info", {"pageId": sys.argv[1]})["spaceId"], sys.argv[2]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Kastenleiste"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
text = lambda value: {"type": "text", "text": value}
paragraph = lambda value: {"type": "paragraph", "content": [text(value)]}
column = lambda value: {"type": "column", "content": [paragraph(value)]}
tab = lambda label, block: {"type": "tab", "content": [{"type": "tabLabel", "content": [text(label)]}, {"type": "tabPanel", "content": [block]}]}
cell = {"type": "tableCell", "attrs": {"colspan": 1, "rowspan": 1}, "content": [paragraph("Zelle" + stamp)]}
blocks = [paragraph("Über den Kästen"),
          {"type": "callout", "attrs": {"type": "info"}, "content": [paragraph("Hinweis" + stamp)]},
          {"type": "columns", "attrs": {"layout": "two_equal"}, "content": [column("Links" + stamp), column("Rechts" + stamp)]},
          {"type": "tabs", "content": [tab("Eins", {"type": "table", "content": [{"type": "tableRow", "content": [cell]}]}),
                                       tab("Zwei", paragraph("Zwei" + stamp))]},
          {"type": "codeBlock", "attrs": {"language": "mermaid"}, "content": [text("graph TD\n  A" + stamp + " --> B")]},
          {"type": "columns", "attrs": {"layout": "two_equal"}, "content": [{"type": "column", "content": [{"type": "horizontalRule"}]}] * 2},
          paragraph("Unter den Kästen")]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$BOX_PAGE" ] || no_page "No page for the keyboard bar's box test"
export TEST_RUNNER_DOCMOST_UITEST_BOX_PAGE="$BOX_PAGE"

# The page of the formula's editor and a YouTube block's menu (EditorUITests test124), "Fixture: Formelmenü" under
# "Fixtures", its content made anew each run: between the lines "Über der Formel" and "Unter der Formel" the formula
# "x_{<stamp>}", a block of the type `youtube`, a callout with only the formula "y", and two columns with only an embedded
# synced block each, whose source doesn't exist.
MATH_PAGE=$(python3 - "$PAGE" "$STAMP" <<'PY' || true
import sys
from dev_api import session
call = session().call
space, stamp = call("pages/info", {"pageId": sys.argv[1]})["spaceId"], sys.argv[2]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Formelmenü"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
paragraph = lambda value: {"type": "paragraph", "content": [{"type": "text", "text": value}]}
blocks = [paragraph("Über der Formel"), {"type": "mathBlock", "attrs": {"text": "x_{" + stamp + "}"}},
          {"type": "youtube", "attrs": {"src": "https://www.youtube.com/watch?v=dQw4w9WgXcQ"}},
          {"type": "callout", "attrs": {"type": "info"}, "content": [{"type": "mathBlock", "attrs": {"text": "y"}}]},
          {"type": "columns", "attrs": {"layout": "two_equal"}, "content": [{"type": "column", "content": [
              {"type": "transclusionReference", "attrs": {"sourcePageId": page["id"], "transclusionId": "uitest-missing"}}]}] * 2},
          paragraph("Unter der Formel")]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$MATH_PAGE" ] || no_page "No page for the formula test"
export TEST_RUNNER_DOCMOST_UITEST_MATH_PAGE="$MATH_PAGE"

# The page of the slash menu in a table cell (EditorUITests test125), "Fixture: Zellenmenü" under "Fixtures", its content
# made anew each run: a table with the cells "Zelle<stamp>" and "Liste<stamp>" between two lines.
CELL_PAGE=$(python3 - "$PAGE" "$STAMP" <<'PY' || true
import sys
from dev_api import session
call = session().call
space, stamp = call("pages/info", {"pageId": sys.argv[1]})["spaceId"], sys.argv[2]
def child(title, parent=None):
    pages = call("pages/sidebar-pages", {"spaceId": space, **({"pageId": parent} if parent else {}), "limit": 100})["items"]
    return next((page for page in pages if page["title"] == title), None)
root = child("Fixtures")
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
title = "Fixture: Zellenmenü"
page = child(title, root["id"]) or call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
paragraph = lambda value: {"type": "paragraph", "content": [{"type": "text", "text": value}]}
cell = lambda value: {"type": "tableCell", "attrs": {"colspan": 1, "rowspan": 1}, "content": [paragraph(value)]}
blocks = [paragraph("Über der Tabelle"),
          {"type": "table", "content": [{"type": "tableRow", "content": [cell("Zelle" + stamp), cell("Liste" + stamp)]}]},
          paragraph("Unter der Tabelle")]
call("pages/update", {"pageId": page["id"], "content": {"type": "doc", "content": blocks}, "operation": "replace", "format": "json"})
print(page["id"])
PY
)
[ -n "$CELL_PAGE" ] || no_page "No page for the table cell test"
export TEST_RUNNER_DOCMOST_UITEST_CELL_PAGE="$CELL_PAGE"

# The pages of the rename tests (HomeUITests test47, test48, test51) under "Fixtures", one each, named back each run
# (also after a run that renamed one to "Umbenennen47x<stamp>") and updated now, which keeps them near the top of
# Recently Updated: first in a short run, below the pages the tests before them update in a whole run (the tests scroll
# to their rows); test48's favorite goes. They shared "Datenbank-Einbettung" before: a test that failed before
# restoring its title failed the ones after it as well (November 9, 2026: test47, then test48 and test51).
python3 - "$PAGE" <<'PY' || no_page "No pages for the rename tests"
import sys
from dev_api import ApiError, session
call = session().call
space = call("pages/info", {"pageId": sys.argv[1]})["spaceId"]
def children(parent=None):
    items, cursor = [], None
    while True:
        found = call("pages/sidebar-pages", {"spaceId": space, "limit": 100, **({"pageId": parent} if parent else {}),
                                             **({"cursor": cursor} if cursor else {})})
        items += found["items"]
        cursor = found["meta"].get("nextCursor") if found["meta"].get("hasNextPage") else None
        if not cursor:
            return items
root = next((page for page in children() if page["title"] == "Fixtures"), None)
if root is None:
    sys.exit("No page \"Fixtures\" (Tools/seed-fixtures.py)")
pages = children(root["id"])
content = {"type": "doc", "content": [{"type": "paragraph", "content": [{"type": "text", "text": "Zum Umbenennen."}]}]}
for title in ("Umbenennen47", "Umbenennen48", "Umbenennen51"):
    found = [page for page in pages if (page.get("title") or "").startswith(title)]
    page = found[0] if found else call("pages/create", {"spaceId": space, "parentPageId": root["id"], "title": title})
    for extra in found[1:]:
        call("pages/delete", {"pageId": extra["id"], "permanentlyDelete": True})
    call("pages/update", {"pageId": page["id"], "title": title, "content": content, "operation": "replace", "format": "json"})
    if title == "Umbenennen48":
        try:
            call("favorites/remove", {"type": "page", "pageId": page["id"]})
        except ApiError:
            pass  # not a favorite
PY

# The colleague of two-client tests: a test that writes <name>.json into this folder, the body of a page update, gets
# it sent as another client's change (the server applies it through Yjs, as it does the web editor's), then
# <name>.done. It ends with its folder, which goes when the script ends.
COLLEAGUE="$PWD/Tools/.cache/uitest-colleague-$STAMP"
mkdir -p "$COLLEAGUE"
python3 - "$COLLEAGUE" <<'PY' &
import json, os, sys, time
from dev_api import session
folder, sent = sys.argv[1], set()
call = session().call
while os.path.isdir(folder):
    for name in sorted(os.listdir(folder)):
        if name.endswith(".json") and name not in sent:
            sent.add(name)
            try:
                with open(os.path.join(folder, name)) as request:
                    call("pages/update", json.load(request))
            except Exception as error:
                print(f"The colleague's change {name} failed: {error}", file=sys.stderr)
            open(os.path.join(folder, name[:-5] + ".done"), "w").close()
    time.sleep(0.2)
PY
export TEST_RUNNER_DOCMOST_UITEST_COLLEAGUE="$COLLEAGUE"

export TEST_RUNNER_DOCMOST_DEBUG_SERVER="${DOCMOST_DEBUG_SERVER-$DEFAULT_SERVER}"
export TEST_RUNNER_DOCMOST_DEBUG_EMAIL="${DOCMOST_DEBUG_EMAIL-$DEV_ADMIN_EMAIL}"
export TEST_RUNNER_DOCMOST_DEBUG_PASSWORD="${DOCMOST_DEBUG_PASSWORD-$DEV_ADMIN_PASSWORD}"
export TEST_RUNNER_DOCMOST_DEBUG_PAGE="$PAGE"
export TEST_RUNNER_DOCMOST_STAMP="$STAMP"
export TEST_RUNNER_DOCMOST_SERVER_VERSION="$SERVER_VERSION"
export TEST_RUNNER_DOCMOST_INTEGRATIONS="$INTEGRATIONS"
export TEST_RUNNER_DOCMOST_UITEST_ALT_SERVER="${DOCMOST_UITEST_ALT_SERVER-$ALT_SERVER}"
# SHOTS_DIR=<folder>: also store test screenshots there (simulator only; the folder is on the Mac).
if [ -n "${SHOTS_DIR:-}" ]; then
  mkdir -p "$SHOTS_DIR"
  TEST_RUNNER_DOCMOST_SHOTS_DIR="$(cd "$SHOTS_DIR" && pwd)"
  export TEST_RUNNER_DOCMOST_SHOTS_DIR
fi

# While working, the touched area's tests; before a version or merge, the whole suite (no AREA, no ONLY).
# A new test goes into one area here besides "schnell", or it runs only in the whole suite.
E=EditorUITests
case "${AREA:-}" in
  "") ;;
  schnell) ONLY="$E/test1_TapParagraphTypeAndBold,$E/test5_ReturnAndBackspace,$E/test6_CreatePageFromSpace,$E/test8_TableInsertRow,$E/test9_SlashCommandQuote,$E/test42_EditAfterReturningToPage,HomeUITests/test19_SearchTabShowsHomeThenResults,HomeUITests/test50_TrashConfirmationAtRow,BaseUITests/test22_BasePageFromTree,BaseUITests/test25_BaseKanbanColumnsAndCard" ;;
  editor) ONLY="$E/test1_TapParagraphTypeAndBold,$E/test2_AddParagraphTypeAndBold,$E/test3_TapListItemAndType,$E/test4_NavigateAndEdit,$E/test5_ReturnAndBackspace,$E/test87_ReturnAtLineStartKeepsText,$E/test10_MentionPage,$E/test14_LongTypingKeepsCaretVisible,$E/test15_ToolbarActions,$E/test16_ExitListKeepsKeyboard,$E/test17_BackspaceAfterTableKeepsKeyboard,$E/test59_ReturnKeepsPagePosition,$E/test60_NewItemStartsWithCapital,$E/test61_VoiceOverEditsInTheBlock,$E/test42_EditAfterReturningToPage,$E/test44_BackspaceJoinsListItems,$E/test88_TrashDeletesListItem,$E/test90_BackspaceLeavesCodeAndList,$E/test92_IndentAndOutdentListItems,$E/test93_BackspaceLeavesQuoteCalloutAndToggle,$E/test117_BackspaceRemovesTheBlockBefore,$E/test94_MarkdownMarksTurnLines,$E/test129_TypingGoesOnThroughReturn,$E/test95_FormatMenuOffersOnlyKeptFormats,$E/test96_EmptyLineShowsPlaceholder,$E/test97_AlignAndIndentParagraph,$E/test98_TextAndHighlightColors,$E/test99_HardwareKeysAsOnTheWeb,$E/test100_ArrowsMoveBetweenBlocks,$E/test101_SystemUndoThroughTheHistory,$E/test102_NestedReturnAndBackspaceAfterList,$E/test104_ToggleKeyWrapsTheLine,$E/test52_TapPlacesCaret,$E/test53_TableCellGrows,$E/test68_CalloutGrowsWithItsText,$E/test54_EmptyItemSplitsList,$E/test55_HeadingLeavesList,$E/test56_EmptyLineLeavesQuote,$E/test74_PastePageLink,$E/test83_PasteLines,$E/test75_LongPressWhileEditingBelongsToTheText,$E/test58_NewerServerOpensPagesReadOnly,$E/test106_PageShowsTheEngineAsAVisiblePage" ;;
  bloecke) ONLY="$E/test7_DragBlock,$E/test91_ListItemsMoveAndDuplicateAlone,$E/test8_TableInsertRow,$E/test80_TableToolbar,$E/test9_SlashCommandQuote,$E/test13_TableRowsCentered,$E/test34_InsertMenuListsWebCommands,$E/test35_InlineCommands,$E/test36_BlockCommands,$E/test37_Columns,$E/test38_SyncedBlocks,$E/test39_PlusMenusAndDatabase,$E/test40_CodeBlockLanguage,$E/test63_SwitchBetweenTextAndCode,$E/test89_KeyboardBarDeletesListAndCode,$E/test116_BlocksInACalloutDeleteOnTheirOwn,$E/test118_ImageMenu,$E/test119_VideoAndDiagramMenus,$E/test120_FileAndEmbedMenus,$E/test121_LineListAndCardMenus,$E/test122_ContainerActionsInTheKeyboardBar,$E/test123_BoxActionsInTheKeyboardBar,$E/test124_FormulaEditorAndYouTubeMenu,$E/test125_SlashInATableCell,$E/test126_EmptyToggleAndColumnsGo,$E/test128_EmptyTabsAndTableGo,$E/test127_TheBarAsksWhereItIsEachTime,$E/test41_ToggleContent,$E/test43_ReturnInToggleTitle,$E/test45_CollapseToggle,$E/test46_EditAfterOpeningEmbed,$E/test69_Tabs,$E/test73_TabDrag,$E/test70_SubpagesSort,$E/test72_PasteIntegrationLink,$E/test84_PreviewStaysOpenWhenABlockComesInAbove,$E/test103_CalloutIcon,$E/test109_Dates,$E/test113_ColumnOrderOfDocmost0981" ;;
  seiten) ONLY="$E/test6_CreatePageFromSpace,$E/test11_TreeDragToTop,$E/test79_TreeDropZones,$E/test32_FindOnPage,$E/test107_FindCentersAMatchDeepInALongList,$E/test108_FindAsksAgainForABlockThatWasntBuilt,$E/test33_Comments,$E/test105_ShowOnPageAboveTheKeyboard,$E/test64_LinksLeaveTheAppAsInABrowser,$E/test66_WebLayoutStaysOnThePage,$E/test67_WebEditorStaysOnTheServer,$E/test49_HistoryVersionShowsImage,$E/test81_ImageViewer,$E/test62_PageEditableWhenBackOnline,$E/test71_CommentLink,$E/test76_PresentationMode,$E/test77_PageAttachments,$E/test78_Templates,$E/test110_TemplateFields,$E/test111_PageCover,$E/test85_AppendNoteKeptAcrossLaunches,$E/test86_AppendNoteRefusedOnAPageWithFootnotes,HomeUITests" ;;
  datenbanken) ONLY="BaseUITests" ;;
  server) ONLY="ServerUITests" ;;
  *) echo "Unknown AREA '$AREA': schnell, editor, bloecke, seiten, datenbanken or server" >&2; exit 1 ;;
esac

ONLY_ARGS=()
if [ -n "${ONLY:-}" ]; then
  IFS=',' read -ra SELECTED <<< "$ONLY"
  for test in "${SELECTED[@]}"; do ONLY_ARGS+=("-only-testing:DiderotUITests/$test"); done
fi

TEST_FAILED=0
RUN_START=$(date "+%Y-%m-%d %H:%M:%S")
RUN_OUTPUT="Tools/.cache/uitests-output.log"
# xcodebuild at times hangs once the last test has ended, with the tests' runner gone: after 90 s of that it is ended.
# The runner is a process on the Mac in the simulator only.
(seen=0 gone=0
 while kill -0 $$ 2> /dev/null && perl -e 'sleep 5'; do
   if pgrep -f DiderotUITests-Runner > /dev/null; then seen=1 gone=0
   elif [ "$seen" = 1 ]; then
     gone=$((gone + 5))
     if [ "$gone" -ge 90 ]; then
       echo "$(date +%H:%M:%S) xcodebuild hung after the tests: ended" >&2
       pkill -P $$ -x xcodebuild || true
       seen=0 gone=0
     fi
   fi
 done) &
WATCHDOG=$!
# Besides each test's result, the lines that say a test was ended: at its allowance, or with the app or the runner.
xcodebuild -project Diderot.xcodeproj -scheme DiderotUI -configuration Debug \
  -destination "id=$UDID" -derivedDataPath "$DERIVED" -resultBundlePath "$RESULTS" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 300 -collect-test-diagnostics never \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} test 2>&1 \
  | grep --line-buffered -E "Test Case .* (passed|failed|skipped)|error:|XCTAssert|\*\* TEST|Restarting after|exceeded execution time|crashed" \
  | tee "$RUN_OUTPUT" || TEST_FAILED=1
{ kill "$WATCHDOG"; wait "$WATCHDOG"; } 2> /dev/null || true
# No test at all: ONLY named none, and every check below would be left out of a run that passed.
if ! grep -qE "Test Case .* (passed|failed|skipped)" "$RUN_OUTPUT"; then
  echo "No test ran: ONLY takes EditorUITests/test16_… or a class, without DiderotUITests/" >&2
  TEST_FAILED=1
fi
# The tests that failed, from the result bundle: one ended at its allowance or with the runner may have no line above.
xcrun xcresulttool get test-results tests --path "$RESULTS" 2> /dev/null | python3 -c '
import json, sys
def walk(node):
    if node.get("nodeType") == "Test Case" and node.get("result") == "Failed":
        why = next((c.get("name", "") for c in node.get("children", []) if c.get("nodeType") == "Failure Message"), "")
        print("Failed:", node.get("nodeIdentifier") or node.get("name"), "-", why[:300])
    for child in node.get("children", []):
        walk(child)
for node in json.load(sys.stdin).get("testNodes", []):
    walk(node)
' || true

mkdir -p "$ATTACHMENTS"
xcrun xcresulttool export attachments --path "$RESULTS" --output-path "$ATTACHMENTS" >/dev/null 2>&1 || true
echo "Screenshots: $ATTACHMENTS"
# The app's own log of the run, from the simulator: its notices and errors, which hold none of a page's text. For
# what a test's message doesn't say, as which way a typed mark went when its letters came out of order (test94).
# Nothing on a device, where `simctl` doesn't reach. The subsystem is `AppLog.subsystem`. A run with a failed test
# keeps a copy under its stamp: the next run, of the failed test alone as a rule, writes the file anew.
APP_LOG="Tools/.cache/uitests-app.log"
if xcrun simctl spawn "$UDID" log show --start "$RUN_START" --style compact \
  --predicate 'subsystem == "io.github.f1n3d.diderot"' > "$APP_LOG" 2> /dev/null; then
  echo "The app's log: $APP_LOG"
  [ "$TEST_FAILED" = 0 ] || { cp "$APP_LOG" "Tools/.cache/uitests-app-failed-$STAMP.log"; echo "Kept as: Tools/.cache/uitests-app-failed-$STAMP.log"; }
else
  rm -f "$APP_LOG"
fi

# The server persists `content` ~10 s after the last change; then verify via the API (from the Mac).
echo "Waiting for the server state (stamp $STAMP) …"
perl -e 'sleep 12'
CHECKS_FAILED=0
# Each check names its test; with ONLY (and so with AREA) those of the tests that didn't run are left out
# (Tools/uitest_checks.py).
export ONLY="${ONLY:-}"
api pages/info pageId="$PAGE" format=json | python3 -c '
import json, sys
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
doc = json.load(sys.stdin)["content"]
runs = []
def walk(node):
    if node.get("type") == "text":
        runs.append((node.get("text", ""), [m.get("type") for m in node.get("marks", [])]))
    for child in node.get("content", []) or []:
        walk(child)
walk(doc)
def has(text, mark=None):
    return any(text in t and (mark is None or mark in marks) for t, marks in runs)
def block_text(needle):
    for block in doc.get("content", []):
        parts = []
        def collect(node):
            if node.get("type") == "text":
                parts.append(node.get("text", ""))
            for child in node.get("content", []) or []:
                collect(child)
        collect(block)
        text = "".join(parts)
        if needle in text:
            return text
    return ""
def has_mention(label):
    found = []
    def walk2(node):
        if node.get("type") == "mention" and (node.get("attrs") or {}).get("label") == label:
            found.append(node)
        for child in node.get("content", []) or []:
            walk2(child)
    walk2(doc)
    return bool(found)
def first_index(needle):
    for i, block in enumerate(doc.get("content", [])):
        if needle in block_text_of(block):
            return i
    return 999
def block_text_of(block):
    parts = []
    def collect(node):
        if node.get("type") == "text":
            parts.append(node.get("text", ""))
        for child in node.get("content", []) or []:
            collect(child)
    collect(block)
    return "".join(parts)
def page_mentions(node):
    found = [node] if node.get("type") == "mention" and (node.get("attrs") or {}).get("entityId") == page else []
    for child in node.get("content", []) or []:
        found += page_mentions(child)
    return found
pasted = next((b for b in doc.get("content", []) if ("Verweis" + stamp) in block_text_of(b)), {})
# The items of all top-level bullet lists: bullet lists next to each other join, so a test finds its items, not its list.
bullet_items = [i for b in doc.get("content", []) if b.get("type") == "bulletList" for i in b.get("content", [])]
def top_index(kind, text):
    return next((n for n, b in enumerate(doc.get("content", [])) if b.get("type") == kind and block_text_of(b) == text), -1)
def lines_from(text, count):
    """The first blocks from the paragraph `text` on that are no empty line, each as its type and text."""
    return [(b.get("type"), block_text_of(b)) for b in doc.get("content", [])[max(top_index("paragraph", text), 0):]
            if b.get("type") != "paragraph" or block_text_of(b)][:count]
def block_at(n):
    return doc["content"][n] if 0 <= n < len(doc.get("content", [])) else {}
def marks_of(text):
    """The marks of each text node that is exactly `text`."""
    found = []
    def collect(node):
        if node.get("type") == "text" and node.get("text") == text:
            found.append(node.get("marks", []))
        for child in node.get("content", []) or []:
            collect(child)
    collect(doc)
    return found
E = "EditorUITests/"
checks = [
    (E + "test1_TapParagraphTypeAndBold", "Paragraph: Tipp" + stamp, has("Tipp" + stamp)),
    (E + "test74_PastePageLink", "Paste: the link to the test page became its mention (paragraph with Verweis" + stamp + ")",
     len(page_mentions(pasted)) == 1 and "http" not in block_text_of(pasted)),
    (E + "test1_TapParagraphTypeAndBold", "Paragraph: Fett" + stamp + " bold", has("Fett" + stamp, "bold")),
    (E + "test1_TapParagraphTypeAndBold", "Paragraph: cursor at the end (paragraph ends with Fett" + stamp + ")", block_text("Erster Absatz").endswith("Fett" + stamp)),
    (E + "test2_AddParagraphTypeAndBold", "New paragraph: Neu" + stamp, has("Neu" + stamp)),
    (E + "test87_ReturnAtLineStartKeepsText", "Return at the start of a line: it keeps Vorn" + stamp + ", an empty line above it",
     block_text("Vorn" + stamp) == "Vorn" + stamp and first_index("Vorn" + stamp) not in (0, 999)
     and block_text_of(doc["content"][first_index("Vorn" + stamp) - 1]) == ""),
    (E + "test2_AddParagraphTypeAndBold", "New paragraph: NeuFett" + stamp + " bold", has("NeuFett" + stamp, "bold")),
    (E + "test2_AddParagraphTypeAndBold", "New paragraph: Taste" + stamp + " bold from Cmd-B", has("Taste" + stamp, "bold")),
    (E + "test3_TapListItemAndType", "List item: Liste" + stamp, has("Liste" + stamp)),
    (E + "test4_NavigateAndEdit", "Reader path: Weg" + stamp, has("Weg" + stamp)),
    (E + "test5_ReturnAndBackspace", "Return: separate paragraph Return" + stamp, any(block_text(t).strip() == "Return" + stamp for t in ["Return" + stamp])),
    (E + "test5_ReturnAndBackspace", "Backspace: Merge" + stamp + " at the end of Letzter Absatz", block_text("Letzter Absatz").endswith("Merge" + stamp)),
    (E + "test7_DragBlock", "Drag: Letzter Absatz before Überschrift", first_index("Letzter Absatz") < first_index("Überschrift")),
    (E + "test8_TableInsertRow", "Table: 4 rows with Zelle" + stamp, any(b.get("type") == "table" and len(b.get("content", [])) == 4 for b in doc.get("content", [])) and has("Zelle" + stamp)),
    (E + "test9_SlashCommandQuote", "Slash: quote with Zitat" + stamp, any(b.get("type") == "blockquote" and ("Zitat" + stamp) in block_text_of(b) for b in doc.get("content", []))),
    (E + "test40_CodeBlockLanguage", "Slash: code block keeps language swift with Sprache" + stamp, any(b.get("type") == "codeBlock" and (b.get("attrs") or {}).get("language") == "swift" and ("Sprache" + stamp) in block_text_of(b) for b in doc.get("content", []))),
    (E + "test41_ToggleContent", "Slash: toggle with title Klapp" + stamp + " and Inhalt" + stamp + " weiter in its content", any(b.get("type") == "details" and [block_text_of(c) for c in b.get("content", [])] == ["Klapp" + stamp, "Inhalt" + stamp + " weiter"] for b in doc.get("content", []))),
    (E + "test103_CalloutIcon", "Callout: Symbol" + stamp + " keeps its emoji icon, OhneSymbol" + stamp + " has none after the delete key",
     [(b.get("attrs") or {}).get("icon") for b in doc.get("content", []) if b.get("type") == "callout" and block_text_of(b) == "Symbol" + stamp] == ["\U0001F389"]
     and [(b.get("attrs") or {}).get("icon") for b in doc.get("content", []) if b.get("type") == "callout" and block_text_of(b) == "OhneSymbol" + stamp] == [None]),
    (E + "test68_CalloutGrowsWithItsText", "Callout: long text Hinweis" + stamp + " in a callout", any(b.get("type") == "callout" and ("Hinweis" + stamp) in block_text_of(b) for b in doc.get("content", []))),
    (E + "test43_ReturnInToggleTitle", "Toggle: Return after the title Titel" + stamp + " continues in its content with Zeile" + stamp, [[block_text_of(c) for c in b.get("content", [])] for b in doc.get("content", []) if b.get("type") == "details" and ("Titel" + stamp) in block_text_of(b)] == [["Titel" + stamp, "Zeile" + stamp]]),
    (E + "test45_CollapseToggle", "Toggle: Zu" + stamp + " with Versteckt" + stamp + " collapsed in the app is stored closed (open: false)", [((b.get("attrs") or {}).get("open"), [block_text_of(c) for c in b.get("content", [])]) for b in doc.get("content", []) if b.get("type") == "details" and ("Zu" + stamp) in block_text_of(b)] == [(False, ["Zu" + stamp, "Versteckt" + stamp])]),
    (E + "test44_BackspaceJoinsListItems", "List: Backspace at the start of Unten" + stamp + " joins it into Oben" + stamp + ", one item left", [block_text_of(i) for i in bullet_items if ("Oben" + stamp) in block_text_of(i) or ("Unten" + stamp) in block_text_of(i)] == ["Oben" + stamp + "Unten" + stamp]),
    (E + "test88_TrashDeletesListItem", "Trash in a checklist item: Weg" + stamp + " went with its item, Bleibt" + stamp + " alone in the list",
     [[block_text_of(c) for c in b.get("content", [])] for b in doc.get("content", []) if b.get("type") == "taskList" and ("Bleibt" + stamp) in block_text_of(b)] == [["Bleibt" + stamp]]),
    (E + "test89_KeyboardBarDeletesListAndCode", "Keyboard bar: the checklist with Ganz" + stamp + " and the code block Code" + stamp + " are gone, and Nach89" + stamp + " typed after them is there",
     not has("Ganz" + stamp) and not has("Auch" + stamp) and not has("Code" + stamp) and has("Nach89" + stamp)),
    (E + "test116_BlocksInACalloutDeleteOnTheirOwn", "Blocks in a callout: the callout with Kasten" + stamp + " stays, without the Draw.io block and the divider deleted through their own menus",
     [[c.get("type") for c in b.get("content", []) if c.get("type") != "paragraph"] for b in doc.get("content", []) if b.get("type") == "callout" and ("Kasten" + stamp) in block_text_of(b)] == [[]]),
    (E + "test91_ListItemsMoveAndDuplicateAlone", "Checklist items: Zweiter" + stamp + " dragged above Erster" + stamp + ", which Duplicate copied as an item",
     [[block_text_of(c) for c in b.get("content", [])] for b in doc.get("content", []) if b.get("type") == "taskList" and ("Erster" + stamp) in block_text_of(b)] == [["Zweiter" + stamp, "Erster" + stamp, "Erster" + stamp]]),
    (E + "test91_ListItemsMoveAndDuplicateAlone", "Numbered items: Zwei" + stamp + " dragged above Eins" + stamp + ", one list",
     [[block_text_of(c) for c in b.get("content", [])] for b in doc.get("content", []) if b.get("type") == "orderedList" and ("Eins" + stamp) in block_text_of(b)] == [["Zwei" + stamp, "Eins" + stamp]]),
    (E + "test92_IndentAndOutdentListItems", "Indent: EbeneC" + stamp + "! is the one item of a list nested under EbeneB" + stamp + ", EbeneA" + stamp + " an item of its own",
     [[c.get("type") for c in i.get("content", [])] + [block_text_of(c) for c in i.get("content", [])] for i in bullet_items if ("EbeneB" + stamp) in block_text_of(i)]
     == [["paragraph", "bulletList", "EbeneB" + stamp, "EbeneC" + stamp + "!"]]
     and any(block_text_of(i) == "EbeneA" + stamp for i in bullet_items)),
    (E + "test93_BackspaceLeavesQuoteCalloutAndToggle", "Backspace: Gehoben" + stamp + "! left its quote, and the callout below it is gone",
     top_index("paragraph", "Gehoben" + stamp + "!") >= 0 and not any(b.get("type") == "blockquote" and ("Gehoben" + stamp) in block_text_of(b) for b in doc.get("content", []))
     and block_at(top_index("paragraph", "Gehoben" + stamp + "!") + 1).get("type") != "callout"),
    (E + "test93_BackspaceLeavesQuoteCalloutAndToggle", "Backspace: the toggle of Aufgeloest" + stamp + " dissolved into a paragraph",
     top_index("paragraph", "Aufgeloest" + stamp) >= 0 and not any(b.get("type") == "details" and ("Aufgeloest" + stamp) in block_text_of(b) for b in doc.get("content", []))),
    (E + "test117_BackspaceRemovesTheBlockBefore", "Backspace: Linie" + stamp + " follows Vor" + stamp + " right after it, both dividers before it gone",
     top_index("paragraph", "Linie" + stamp) > 0 and block_text_of(block_at(top_index("paragraph", "Linie" + stamp) - 1)) == "Vor" + stamp),
    (E + "test126_EmptyToggleAndColumnsGo", "Empty blocks: a toggle and columns went by the trash and by Backspace, only the lines Vor… and Statt…" + stamp + " are left",
     lines_from("Vortoggle" + stamp, 4) == [("paragraph", word + kind + stamp) for kind in ("toggle", "columns") for word in ("Vor", "Statt")]),
    (E + "test128_EmptyTabsAndTableGo", "Empty blocks: tabs and a table went by the trash and by Backspace, only the lines Vor… and Statt…" + stamp + " are left",
     lines_from("Vortabs" + stamp, 4) == [("paragraph", word + kind + stamp) for kind in ("tabs", "table") for word in ("Vor", "Statt")]),
    (E + "test129_TypingGoesOnThroughReturn", "Typing through Return: the paragraphs Eins, Zwei and Drei" + stamp + " (Backspace and an x at its end), the items Punkt and Noch" + stamp + ", Bauch" + stamp + " in the toggle Kopf" + stamp,
     lines_from("Eins" + stamp, 3) == [("paragraph", "Eins" + stamp), ("paragraph", "Zwei" + stamp), ("paragraph", "Drei" + stamp[:-1] + "x")]
     and [t for t in map(block_text_of, bullet_items) if t.startswith(("Punkt" + stamp, "Noch" + stamp))] == ["Punkt" + stamp, "Noch" + stamp]
     and [[block_text_of(c) for c in b.get("content", [])] for b in doc.get("content", []) if b.get("type") == "details" and ("Kopf" + stamp) in block_text_of(b)] == [["Kopf" + stamp, "Bauch" + stamp]]),
    (E + "test94_MarkdownMarksTurnLines", "Markdown: a bullet item Mdliste" + stamp + ", typed in one go with its mark",
     any(block_text_of(i) == "Mdliste" + stamp for i in bullet_items)),
    (E + "test94_MarkdownMarksTurnLines", "Markdown: heading 1 Mdkopf" + stamp + ", numbered item Mdzahl" + stamp + ", checklist item Mdhaken" + stamp + ", quote Mdzitat" + stamp,
     any(b.get("type") == "heading" and (b.get("attrs") or {}).get("level") == 1 and block_text_of(b) == "Mdkopf" + stamp for b in doc.get("content", []))
     and any(b.get("type") == "orderedList" and any(block_text_of(i) == "Mdzahl" + stamp for i in b.get("content", [])) for b in doc.get("content", []))
     and any(b.get("type") == "taskList" and any(block_text_of(i) == "Mdhaken" + stamp for i in b.get("content", [])) for b in doc.get("content", []))
     and any(b.get("type") == "blockquote" and block_text_of(b) == "Mdzitat" + stamp for b in doc.get("content", []))),
    (E + "test94_MarkdownMarksTurnLines", "Markdown: a code block Mdcode" + stamp + ", typed in one go with its mark",
     any(b.get("type") == "codeBlock" and block_text_of(b) == "Mdcode" + stamp for b in doc.get("content", []))),
    (E + "test94_MarkdownMarksTurnLines", "Markdown: a divider right before Mdnach" + stamp,
     top_index("paragraph", "Mdnach" + stamp) > 0 and block_at(top_index("paragraph", "Mdnach" + stamp) - 1).get("type") == "horizontalRule"),
    (E + "test97_AlignAndIndentParagraph", "Toolbar: Zentriert" + stamp + " is a paragraph centered and indented two steps",
     [((b.get("attrs") or {}).get("textAlign"), (b.get("attrs") or {}).get("indent")) for b in doc.get("content", [])
      if b.get("type") == "paragraph" and block_text_of(b) == "Zentriert" + stamp] == [("center", 2)]),
    (E + "test98_TextAndHighlightColors", "Toolbar: Blau" + stamp + " in blue (textStyle #2563EB), Gruen" + stamp + " with the green highlight",
     [[(m.get("type"), (m.get("attrs") or {}).get("color"), (m.get("attrs") or {}).get("colorName")) for m in ms] for ms in marks_of("Blau" + stamp)] == [[("textStyle", "#2563EB", None)]]
     and [[(m.get("type"), (m.get("attrs") or {}).get("color"), (m.get("attrs") or {}).get("colorName")) for m in ms] for ms in marks_of("Gruen" + stamp)] == [[("highlight", "#7edb6c", "green")]]),
    (E + "test99_HardwareKeysAsOnTheWeb", "Keys: Taste" + stamp + " is a heading 2 (Cmd-Alt-2)",
     top_index("heading", "Taste" + stamp) >= 0 and (block_at(top_index("heading", "Taste" + stamp)).get("attrs") or {}).get("level") == 2),
    (E + "test101_SystemUndoThroughTheHistory", "Undo: Zurueck" + stamp + " is a paragraph again after Cmd-Z took back Cmd-Alt-2, with the ! typed after it",
     top_index("paragraph", "Zurueck" + stamp + "!") >= 0 and not any(b.get("type") == "heading" and ("Zurueck" + stamp) in block_text_of(b) for b in doc.get("content", []))),
    (E + "test104_ToggleKeyWrapsTheLine", "Keys: Cmd-Alt-D put Gefaltet" + stamp + " into an open toggle titled Faltkopf" + stamp,
     any(b.get("type") == "details" and (b.get("attrs") or {}).get("open") is True
         and [c.get("type") for c in b.get("content", [])] == ["detailsSummary", "detailsContent"]
         and block_text_of(b["content"][0]) == "Faltkopf" + stamp
         and [block_text_of(x) for x in b["content"][1].get("content", [])] == ["Gefaltet" + stamp] for b in doc.get("content", []))),
    (E + "test104_ToggleKeyWrapsTheLine", "Keys: Cmd-Alt-D in the title Aufgeklappt" + stamp + " dissolved its toggle, Entfaltet" + stamp + " right after it",
     top_index("paragraph", "Aufgeklappt" + stamp) >= 0
     and block_at(top_index("paragraph", "Aufgeklappt" + stamp) + 1).get("type") == "paragraph"
     and block_text_of(block_at(top_index("paragraph", "Aufgeklappt" + stamp) + 1)) == "Entfaltet" + stamp),
    (E + "test102_NestedReturnAndBackspaceAfterList", "List: Hoch" + stamp + "Dran" + stamp + " is the item after Aussen" + stamp + ", whose nested list holds Tiefer" + stamp,
     any([c.get("type") for c in i.get("content", [])] == ["paragraph", "bulletList"] and block_text_of(i["content"][0]) == "Aussen" + stamp
         and [block_text_of(x) for x in i["content"][1].get("content", [])] == ["Tiefer" + stamp]
         and n + 1 < len(bullet_items) and [c.get("type") for c in bullet_items[n + 1].get("content", [])] == ["paragraph"]
         and block_text_of(bullet_items[n + 1]) == "Hoch" + stamp + "Dran" + stamp for n, i in enumerate(bullet_items))
     and not any(b.get("type") == "paragraph" and block_text_of(b) == "Dran" + stamp for b in doc.get("content", []))),
    (E + "test100_ArrowsMoveBetweenBlocks", "Keys: three Returns left the code let x = 1 for Nach" + stamp + " right after it",
     any(b.get("type") == "codeBlock" and block_text_of(b) == "let x = 1" and block_at(n + 1).get("type") == "paragraph"
         and block_text_of(block_at(n + 1)) == "Nach" + stamp for n, b in enumerate(doc.get("content", [])))),
    (E + "test99_HardwareKeysAsOnTheWeb", "Keys: Unter" + stamp + " nested under Liste" + stamp + " (Cmd-Shift-8, then Tab)",
     any(i.get("content", [{}])[0].get("type") == "paragraph" and block_text_of(i.get("content", [{}])[0]) == "Liste" + stamp
         and any(c.get("type") == "bulletList" and [block_text_of(x) for x in c.get("content", [])] == ["Unter" + stamp] for c in i.get("content", [])[1:])
         for i in bullet_items)),
    (E + "test90_BackspaceLeavesCodeAndList", "Backspace: the empty code block became the paragraph Text" + stamp,
     any(b.get("type") == "paragraph" and block_text_of(b) == "Text" + stamp for b in doc.get("content", []))),
    (E + "test90_BackspaceLeavesCodeAndList", "Backspace: Raus" + stamp + " left the list as a paragraph, and the list went with it",
     any(b.get("type") == "paragraph" and block_text_of(b) == "Raus" + stamp for b in doc.get("content", []))
     and not any(b.get("type") == "bulletList" and ("Raus" + stamp) in block_text_of(b) for b in doc.get("content", []))),
    (E + "test42_EditAfterReturningToPage", "Back on the page: Erneut" + stamp + " typed after leaving and returning", has("Erneut" + stamp)),
    (E + "test10_MentionPage", "Mention: mention Editor-Test before danach" + stamp, has_mention("Editor-Test") and has("danach" + stamp)),
    (E + "test1_TapParagraphTypeAndBold", "Paragraph: existing formatting kept (fett, kursiv, code)", has("fett", "bold") and has("kursiv", "italic") and has("code", "code")),
    (E + "test52_TapPlacesCaret", "Tap: caret where tapped (Anfang" + stamp + " starts the paragraph after the table)", block_text("Nach der Tabelle").startswith("Anfang" + stamp)),
    (E + "test75_LongPressWhileEditingBelongsToTheText", "Long press: the magnifier moves the caret in the edited text (Lupe" + stamp + " starts Erster Absatz)", block_text("Erster Absatz").startswith("Lupe" + stamp)),
    (E + "test75_LongPressWhileEditingBelongsToTheText", "Long press: holding another paragraph while editing puts the caret there (Halten" + stamp + " starts Letzter Absatz)",
     block_text("Letzter Absatz").startswith("Halten" + stamp)),
    (E + "test75_LongPressWhileEditingBelongsToTheText", "Long press: holding and moving the list while editing leaves it in place (after Überschrift)", first_index("Punkt zwei") > first_index("Überschrift")),
    (E + "test54_EmptyItemSplitsList", "List: Return on an empty middle item splits the list, Mitte" + stamp + " between Punkt eins and Punkt zwei",
     [(b.get("type"), "Punkt eins" in block_text_of(b), "Punkt zwei" in block_text_of(b)) for b in doc.get("content", [])][max(first_index("Mitte" + stamp) - 1, 0):first_index("Mitte" + stamp) + 2]
     == [("bulletList", True, False), ("paragraph", False, False), ("bulletList", False, True)]),
    (E + "test55_HeadingLeavesList", "List: \"/Überschrift\" takes Kopf" + stamp + " out of its list as a heading 2",
     any(b.get("type") == "heading" and (b.get("attrs") or {}).get("level") == 2 and block_text_of(b).strip() == "Kopf" + stamp for b in doc.get("content", []))
     and not any(b.get("type") in ("bulletList", "orderedList", "taskList") and ("Kopf" + stamp) in block_text_of(b) for b in doc.get("content", []))),
    (E + "test56_EmptyLineLeavesQuote", "Quote: Return on its empty line leaves it, Draussen" + stamp + " right after the quote with Innen" + stamp,
     [(b.get("type"), block_text_of(b)) for b in doc.get("content", [])][max(first_index("Draussen" + stamp) - 1, 0):first_index("Draussen" + stamp) + 1]
     == [("blockquote", "Innen" + stamp), ("paragraph", "Draussen" + stamp)]),
    (E + "test53_TableCellGrows", "Table: Return in cell b1 adds the paragraph Zweite" + stamp + " to that cell",
     any(c.get("type") in ("tableCell", "tableHeader") and [block_text_of(p) for p in c.get("content", [])][:2] == ["b1", "Zweite" + stamp]
         for b in doc.get("content", []) if b.get("type") == "table" for r in b.get("content", []) for c in r.get("content", []))),
]
# The table toolbar (test80): the first header cell merged with the next one and blue, a row added below with text.
def table_toolbar(table):
    rows = table.get("content", []) or []
    first = (rows[0].get("content") or [{}])[0] if rows else {}
    below = (rows[1].get("content") or [{}])[0] if len(rows) > 1 else {}
    attrs = first.get("attrs") or {}
    return (("Kopf" + stamp) in block_text_of(first) and first.get("type") == "tableHeader" and attrs.get("colspan") == 2
            and attrs.get("backgroundColorName") == "Blue" and ("Neu" + stamp) in block_text_of(below))
checks += [
    (E + "test80_TableToolbar", "Table toolbar: Kopf" + stamp + " merged over two columns and blue, Neu" + stamp + " in the row added below",
     any(b.get("type") == "table" and table_toolbar(b) for b in doc.get("content", []))),
]
# Pasted lines (test83): three paragraphs in a row, the typing after the paste at the end of the last.
pasted_lines = [block_text_of(b) for b in doc.get("content", []) if b.get("type") == "paragraph" and block_text_of(b).startswith("Zeile") and stamp in block_text_of(b)]
checks += [
    (E + "test83_PasteLines", "Paste: three lines as three paragraphs, typing on after the last (" + " | ".join(pasted_lines) + ")",
     pasted_lines == ["Zeile1" + stamp, "Zeile2" + stamp, "Zeile3" + stamp + " Ende" + stamp]),
]
# Exiting the list (test16) and Backspace after the table (test17).
blocks_all = doc.get("content", [])
def index_of(predicate):
    return next((i for i, b in enumerate(blocks_all) if predicate(b)), -1)
tasks = index_of(lambda b: b.get("type") == "taskList" and "Aufgabe erledigt" in block_text_of(b))
after_tasks = blocks_all[tasks + 1] if 0 <= tasks < len(blocks_all) - 1 else {}
table = index_of(lambda b: b.get("type") == "table" and "ZeileVier" in block_text_of(b))
after_table = blocks_all[table + 1] if 0 <= table < len(blocks_all) - 1 else {}
checks += [
    (E + "test16_ExitListKeepsKeyboard", "Exit list: paragraph Ausstieg" + stamp + " right after the task list with 2 items",
     tasks >= 0 and len(blocks_all[tasks].get("content", [])) == 2
     and after_tasks.get("type") == "paragraph" and block_text_of(after_tasks) == "Ausstieg" + stamp),
    (E + "test17_BackspaceAfterTableKeepsKeyboard", "Backspace after table: Zellende" + stamp + " at the end of b4, no empty paragraph after it",
     has("b4Zellende" + stamp) and "Nach der Tabelle" in block_text_of(after_table)),
]
# Keyboard toolbar (test15): its own paragraph "Leiste<stamp>" with formats, line break, link, undo, block type,
# insert, duplicate/delete.
blocks = doc.get("content", [])
leiste = [b for b in blocks if ("Leiste" + stamp) in block_text_of(b)]
block = leiste[0] if leiste else {}
inline = block.get("content", []) or []
index = blocks.index(block) if block in blocks else -1
def link_to(href):
    return any(any(m.get("type") == "link" and (m.get("attrs") or {}).get("href") == href for m in marks) for _, marks in runs_with_marks)
runs_with_marks = []
def walk_marks(node):
    if node.get("type") == "text":
        runs_with_marks.append((node.get("text", ""), node.get("marks", []) or []))
    for child in node.get("content", []) or []:
        walk_marks(child)
walk_marks(doc)
checks += [
    (E + "test15_ToolbarActions", "Toolbar: italic, underline, strikethrough, code, highlight",
     has("Kursiv" + stamp, "italic") and has("Unter" + stamp, "underline") and has("Durch" + stamp, "strike")
     and has("Kode" + stamp, "code") and has("Mark" + stamp, "highlight")),
    (E + "test15_ToolbarActions", "Toolbar: line break before Umbruch" + stamp,
     any(inline[i].get("type") == "hardBreak" and i + 1 < len(inline) and inline[i + 1].get("text", "").startswith("Umbruch" + stamp) for i in range(len(inline)))),
    (E + "test15_ToolbarActions", "Toolbar: link https://example.com/" + stamp, link_to("https://example.com/" + stamp)),
    (E + "test15_ToolbarActions", "Toolbar: Danach typed after the link is outside it", has("Danach") and not has("Danach", "link")),
    (E + "test15_ToolbarActions", "Toolbar: undo removes Rueck" + stamp, not has("Rueck" + stamp)),
    (E + "test15_ToolbarActions", "Toolbar: heading 2 after undo/redo", block.get("type") == "heading" and (block.get("attrs") or {}).get("level") == 2),
    (E + "test15_ToolbarActions", "Toolbar: Eingefuegt" + stamp + " right after it, code block via the code block button",
     index >= 0 and index + 1 < len(blocks) and ("Eingefuegt" + stamp) in block_text_of(blocks[index + 1]) and blocks[index + 1].get("type") == "codeBlock"),
    (E + "test15_ToolbarActions", "Toolbar: duplicate deleted again", len(leiste) == 1),
]
sys.exit(0 if report(checks) else 1)
' "$STAMP" "$PAGE" || CHECKS_FAILED=1

# Databases (BaseUITests test26–28): created row with its values; card gone after deletion.
if [ -n "${TEST_RUNNER_DOCMOST_UITEST_BASE_FULL:-}" ]; then
  python3 - "$STAMP" "$TEST_RUNNER_DOCMOST_UITEST_BASE_FULL" "$TEST_RUNNER_DOCMOST_UITEST_BASE_IDS" <<'PY' || CHECKS_FAILED=1
import json, sys
from dev_api import session
from uitest_checks import report
stamp, page_id, ids = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
call = session().call
page = call("bases/rows", {"pageId": page_id, "limit": 100})
rows, users = page["items"], (page.get("references") or {}).get("users") or {}
info = call("bases/info", {"pageId": page_id})
tags = next(p for p in info["properties"] if p["id"] == ids["Tags"])
option = next((c["id"] for c in (tags.get("typeOptions") or {}).get("choices", []) if c["name"] == "UITest-Option" + stamp), None)
entry = next((r for r in rows if r["cells"].get(ids["Title"]) == "UITest-Eintrag" + stamp), None)
cells = (entry or {}).get("cells", {})
person = cells.get(ids["Verantwortlich"])
B = "BaseUITests/"
checks = [
    (B + "test26_BaseCreateAndEditEntry", "Database: row UITest-Eintrag" + stamp + " created", entry is not None),
    (B + "test26_BaseCreateAndEditEntry", "Database: status \"In Arbeit\"", cells.get(ids["Status"]) == ids["status:In Arbeit"]),
    (B + "test26_BaseCreateAndEditEntry", "Database: new tag option UITest-Option" + stamp + " created and set", option is not None and option in (cells.get(ids["Tags"]) or [])),
    (B + "test26_BaseCreateAndEditEntry", "Database: Aufwand 4.5 and formula Doppelt 9", cells.get(ids["Aufwand"]) == 4.5 and cells.get(ids["Doppelt"]) == 9),
    (B + "test26_BaseCreateAndEditEntry", "Database: checkbox checked", cells.get(ids["Erledigt"]) is True),
    (B + "test26_BaseCreateAndEditEntry", "Database: person Test-Kollegin", isinstance(person, str) and (users.get(person) or {}).get("name") == "Test-Kollegin"),
    (B + "test26_BaseCreateAndEditEntry", "Database: link without scheme stored as https://docmost.com/uitest-" + stamp, cells.get(ids["Link"]) == "https://docmost.com/uitest-" + stamp),
    (B + "test27_BaseKanbanCreateMoveDelete", "Database: card UITest-Karte" + stamp + " deleted via the menu", not any(r["cells"].get(ids["Title"]) == "UITest-Karte" + stamp for r in rows)),
    (B + "test28_BaseKanbanDragAndDeleteInDetail", "Database: card UITest-Zieh" + stamp + " deleted in the detail view", not any(r["cells"].get(ids["Title"]) == "UITest-Zieh" + stamp for r in rows)),
]
sys.exit(0 if report(checks) else 1)
PY
fi

# Templates (EditorUITests test78): the page from the space's template and the empty page filled from the global one,
# both with the template's content. Then deletes them and the templates.
if [ -n "$TEMPLATES" ]; then
python3 - "$STAMP" "$PAGE" "$TEMPLATES" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page, templates = sys.argv[1], sys.argv[2], sys.argv[3].split(",")
call = session().call
def plain(node):
    if isinstance(node, dict):
        return (node.get("text") or "") + "".join(plain(child) for child in node.get("content") or [])
    return ""
space = call("pages/info", {"pageId": page})["spaceId"]
roots = call("pages/sidebar-pages", {"spaceId": space, "limit": 100})["items"]
made = {title: next((p for p in roots if p.get("title") == title), None)
        for title in ["Vorlage" + stamp + " Bereich", "Vorlage" + stamp + " Global", "Vorlage" + stamp + " Felder"]}
checks = []
for title, found in list(made.items())[:2]:
    content = call("pages/info", {"pageId": found["id"], "format": "json"})["content"] if found else None
    checks.append(("EditorUITests/test78_Templates", "Templates: page " + title + " with Agenda" + stamp, found is not None and ("Agenda" + stamp) in plain(content)))
# test110 (Docmost 0.98): the fields' values as text on the page, no field left.
if len(templates) > 2:
    found = made["Vorlage" + stamp + " Felder"]
    content = call("pages/info", {"pageId": found["id"], "format": "json"})["content"] if found else {}
    text = plain(content)
    checks.append(("EditorUITests/test110_TemplateFields", "Templates: fields filled in as text (Kunde: ACME" + stamp + ", Stand: fertig)",
                   ("Kunde: ACME" + stamp) in text and "Stand: fertig" in text and "templateVariable" not in str(content)))
passed = report(checks)
for found in made.values():
    if found:
        call("pages/delete", {"pageId": found["id"], "permanentlyDelete": True})
for template in templates:
    call("templates/delete", {"templateId": template})
sys.exit(0 if passed else 1)
PY
fi

# Comments (EditorUITests test33): inline comment with its mark in the content; page comment deleted again.
python3 - "$STAMP" "$PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
call = session().call
def plain(node):
    if isinstance(node, dict):
        return (node.get("text") or "") + "".join(plain(child) for child in node.get("content") or [])
    return ""
comments = call("comments", {"pageId": page, "limit": 100})["items"]
inline = next((c for c in comments if plain(c.get("content")) == "Inline" + stamp), None)
deleted_inline = next((c for c in comments if plain(c.get("content")) == "Weg" + stamp), None)
mark_ids = set()
def walk(node):
    for mark in node.get("marks") or []:
        if mark.get("type") == "comment":
            mark_ids.add((mark.get("attrs") or {}).get("commentId"))
    for child in node.get("content") or []:
        walk(child)
walk(call("pages/info", {"pageId": page, "format": "json"})["content"])
E = "EditorUITests/"
checks = [
    (E + "test33_Comments", "Comment: text \"" + str((inline or {}).get("selection")) + "\" as inline comment Inline" + stamp,
     inline is not None and inline.get("type") == "inline" and bool(inline.get("selection"))),
    (E + "test33_Comments", "Comment: mark on the commented text in the page content", inline is not None and inline["id"] in mark_ids),
    (E + "test33_Comments", "Comment: Weg" + stamp + " deleted, and its passage's mark with it (only Inline" + stamp + "'s left)",
     deleted_inline is None and inline is not None and mark_ids == {inline["id"]}),
    (E + "test33_Comments", "Comment: Seitenkommentar" + stamp + " edited and deleted again",
     not any(plain(c.get("content")).startswith("Seitenkommentar" + stamp) for c in comments)),
]
sys.exit(0 if report(checks) else 1)
PY

# Attachments (EditorUITests test77): from 0.97 on the uploaded Anhang<stamp>.txt deleted from the list, and the files
# of earlier runs whose test didn't get that far removed; 0.96 can't delete files, so there they stay.
docmost_097 && DELETES_FILES=1 || DELETES_FILES=0
python3 - "$STAMP" "$PAGE" "$DELETES_FILES" <<'PY' || CHECKS_FAILED=1
import re, sys
from dev_api import session
from uitest_checks import report
stamp, page, deletes = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
if not deletes:
    sys.exit(0)
call = session().call
left = call("pages/attachments", {"pageId": page, "query": "Anhang" + stamp, "limit": 10})["items"]
passed = report([("EditorUITests/test77_PageAttachments", "Attachments: Anhang" + stamp + ".txt deleted from the list", not left)])
for attachment in call("pages/attachments", {"pageId": page, "query": "Anhang", "limit": 100})["items"]:
    if re.fullmatch(r"Anhang\d+\.txt", attachment["fileName"]):
        call("attachments/delete", {"attachmentId": attachment["id"]})
sys.exit(0 if passed else 1)
PY

# Inserting via "/" and "+" (EditorUITests test34–39): expects the nodes the web editor creates.
# Afterwards deletes the databases the tests created.
python3 - "$STAMP" "$PAGE" <<'PY' || CHECKS_FAILED=1
import re, sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
call = session().call
doc = call("pages/info", {"pageId": page, "format": "json"})["content"]
blocks = doc.get("content", []) or []
def text(node):
    return (node.get("text") or "") + "".join(text(child) for child in node.get("content") or [])
def nodes(node, kind):
    found = [node] if node.get("type") == kind else []
    for child in node.get("content") or []:
        found += nodes(child, kind)
    return found
def attrs(node):
    return node.get("attrs") or {}
def after(predicate):
    index = next((i for i, b in enumerate(blocks) if predicate(b)), -1)
    return blocks[index + 1] if 0 <= index < len(blocks) - 1 else {}
year = str(__import__("datetime").date.today().year)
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

E = "EditorUITests/"
checks = [
    (E + "test34_InsertMenuListsWebCommands", "Slash: divider via \"/trenn\" + Return, followed by NachTrenn" + stamp,
     any(b.get("type") == "paragraph" and text(b) == "NachTrenn" + stamp for b in hr_then)),
    (E + "test35_InlineCommands", "Slash: date (" + year + ") and time in the text", dated(inline) and re.search(r"\d{1,2}:\d{2}", text(inline)) is not None),
    (E + "test35_InlineCommands", "Slash: status Offen" + stamp + " (red after the tap)", attrs(status).get("text") == "Offen" + stamp and attrs(status).get("color") == "red"),
    (E + "test35_InlineCommands", "Slash: inline math x^2", attrs(math).get("text") == "x^2"),
    (E + "test35_InlineCommands", "Slash: emoji before Fest" + stamp, ("🎉Fest" + stamp) in text(inline)),
    (E + "test35_InlineCommands", "Slash: footnote reference in the paragraph, footnote text Quelle" + stamp,
     any(n.get("type") == "footnoteReference" for n in items) and ("Quelle" + stamp) in text(footnotes)),
    (E + "test36_BlockCommands", "Slash: subpages, page break, Draw.io", "subpages" in types and "pageBreak" in types and "drawio" in types),
    (E + "test36_BlockCommands", "Slash: math block a^2+b^2=c^2", attrs(math_block).get("text") == "a^2+b^2=c^2"),
    (E + "test36_BlockCommands", "Slash: YouTube embed with link", attrs(embed).get("provider") == "youtube" and "youtube.com/watch?v=dQw4w9WgXcQ" in (attrs(embed).get("src") or "")),
    (E + "test36_BlockCommands", "Slash: Mermaid code block with example", "A --> B" in text(mermaid)),
    (E + "test37_Columns", "Columns: three (three_equal), Links" + stamp + " in the first, Mitte" + stamp + " in the second",
     len(cols) == 3 and attrs(columns).get("layout") == "three_equal" and ("Links" + stamp) in text(cols[0]) and ("Mitte" + stamp) in text(cols[1])),
    (E + "test38_SyncedBlocks", "Synced: original with Sync" + stamp + ", an embed (Paste) and an unsynced one (/)", bool(attrs(sync).get("id")) and len(references) >= 1),
    (E + "test38_SyncedBlocks", "Synced: the unsynced copy has Sync" + stamp + " Kopie with an id of its own, the original Sync" + stamp,
     bool(copy) and text(sync) == "Sync" + stamp and attrs(copy).get("id") not in copied_ids),
    (E + "test38_SyncedBlocks", "Synced: \"Text ▾\" turns Wrap" + stamp + " into a synced block", bool(wrapped)),
    (E + "test39_PlusMenusAndDatabase", "Plus: heading 2 PlusH2" + stamp + " right after Plus" + stamp,
     plus_next.get("type") == "heading" and attrs(plus_next).get("level") == 2 and text(plus_next) == "PlusH2" + stamp),
    (E + "test39_PlusMenusAndDatabase", "Plus: date from the floating \"+\" (FabDatum" + stamp + ")", dated(fab_date)),
    (E + "test39_PlusMenusAndDatabase", "Plus: FabDatum" + stamp + " right after PlusH2" + stamp + " (no empty paragraph between)",
     ("FabDatum" + stamp) in text(after(lambda b: text(b) == "PlusH2" + stamp))),
    (E + "test39_PlusMenusAndDatabase", "Plus: database (inline) embedded", len(bases) >= 1),
]
passed = report(checks)
# Delete the created databases again (they are subpages of the test page).
for base in bases:
    try:
        call("pages/delete", {"pageId": attrs(base)["pageId"], "permanentlyDelete": True})
    except Exception as error:
        print("Could not delete database " + attrs(base)["pageId"] + ": " + str(error))
sys.exit(0 if passed else 1)
PY

# Content Docmost 0.97 introduced (EditorUITests test69, test70, test72, test73), on 0.97 and newer only.
if docmost_097; then
  python3 - "$STAMP" "$PAGE" "$INTEGRATIONS" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page, integrations = sys.argv[1], sys.argv[2], sys.argv[3].split(",")
call = session().call
doc = call("pages/info", {"pageId": page, "format": "json"})["content"]
def text(node):
    return (node.get("text") or "") + "".join(text(child) for child in node.get("content") or [])
def nodes(node, kind):
    found = [node] if node.get("type") == kind else []
    for child in node.get("content") or []:
        found += nodes(child, kind)
    return found
def attrs(node):
    return node.get("attrs") or {}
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
links = []
def walk(node):
    for mark in node.get("marks") or []:
        if mark.get("type") == "link" and attrs(mark).get("href") == link:
            links.append(attrs(mark))
    for child in node.get("content") or []:
        walk(child)
walk(doc)
mentions = [m for m in nodes(doc, "integrationMention") if attrs(m).get("url") == link]

E = "EditorUITests/"
checks = [
    (E + "test69_Tabs", "Tabs: Tab 1, Dritter" + stamp + ", Tab 2 (" + ", ".join(labels) + ")", labels == ["Tab 1", "Dritter" + stamp, "Tab 2"]),
    (E + "test69_Tabs", "Tabs: Reiter" + stamp + " in the first tab", bool(items) and ("Reiter" + stamp) in text(part(items[0], "tabPanel"))),
    (E + "test69_Tabs", "Tabs: every tab has an id of its own", bool(ids) and all(ids) and len(set(ids)) == len(ids)),
    (E + "test73_TabDrag", "Tabs: Tab 2 dragged before Tab 1 (" + ", ".join(dragged_labels) + "), Zieh" + stamp + " still in Tab 1",
     dragged_labels == ["Tab 2", "Tab 1"] and ("Zieh" + stamp) in text(part(dragged_items[1], "tabPanel"))),
    (E + "test70_SubpagesSort", "Subpages: sorted by title (sortBy title-asc)", len(sorted_subpages) >= 1),
]
if "github" in integrations:
    checks += [
        (E + "test72_PasteIntegrationLink", "Integration: card for " + link + " with provider github", len(cards) == 1 and attrs(cards[0]).get("provider") == "github"),
        (E + "test72_PasteIntegrationLink", "Integration: mention shown as a link with integrationProvider github",
         not mentions and any(l.get("integrationProvider") == "github" for l in links)),
    ]
sys.exit(0 if report(checks) else 1)
PY
fi

# Content Docmost 0.98 introduced (EditorUITests test109), on 0.98 and newer only.
if docmost_098; then
  python3 - "$STAMP" "$PAGE" "${RUN_START%% *}" <<'PY' || CHECKS_FAILED=1
import datetime, sys
from dev_api import session
from uitest_checks import report
stamp, page, started = sys.argv[1], sys.argv[2], sys.argv[3]
doc = session().call("pages/info", {"pageId": page, "format": "json"})["content"]
def text(node):
    return (node.get("text") or "") + "".join(text(child) for child in node.get("content") or [])
def nodes(node, kind):
    found = [node] if node.get("type") == kind else []
    for child in node.get("content") or []:
        found += nodes(child, kind)
    return found
# test109: two dates inserted, the second removed through its sheet: one left, today's (the device's day, as the web's).
# A run that went past midnight may have inserted the day it started.
termin = next((b for b in nodes(doc, "paragraph") if ("Termin" + stamp) in text(b)), {})
dates = [(n.get("attrs") or {}).get("date") for n in nodes(termin, "date")]
today = datetime.date.today().isoformat()
checks = [
    ("EditorUITests/test109_Dates", "Date: one date node, " + today + ", in Termin" + stamp + " (" + str(dates) + ")",
     len(dates) == 1 and dates[0] in (started, today)),
]
sys.exit(0 if report(checks) else 1)
PY
fi

# Docmost 0.98.1's order of columns and footnotes (EditorUITests test113), as the server reads the page: still 3, 1, 2
# and B before A, the text typed at the end of "Zelle eins" there, and the new row's under "Spalte 1".
if [ -n "$ORDER_PAGE" ]; then
  python3 - "$STAMP" "$ORDER_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
blocks = (session().call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}).get("content") or []
def text(node):
    return (node.get("text") or "") + "".join(text(child) for child in node.get("content") or [])
table = next((block for block in blocks if block.get("type") == "table"), {})
rows = [[text(cell) for cell in row.get("content") or []] for row in table.get("content") or []]
notes = [text(note) for block in blocks if block.get("type") == "footnotes" for note in block.get("content") or []]
expected = [["Spalte 3", "Spalte 1", "Spalte 2"], ["Zelle drei", "Zelle eins neu" + stamp, "Zelle zwei"], ["", "Neu" + stamp, ""]]
checks = [
    ("EditorUITests/test113_ColumnOrderOfDocmost0981", "Column order: the table reads " + str(rows), rows == expected),
    ("EditorUITests/test113_ColumnOrderOfDocmost0981", "Column order: the footnotes read " + str(notes), notes == ["Fußnote B", "Fußnote A"]),
]
sys.exit(0 if report(checks) else 1)
PY
fi

# Append Note (EditorUITests test85, test86): the note on the page without footnotes; none on the page with them, which
# still ends with its footnotes. Without their pages the two tests skip, and so do their checks.
python3 - "$STAMP" "$APPEND_PAGE" "$FOOTNOTES_PAGE" <<'PY' || CHECKS_FAILED=1
import json, sys
from dev_api import session
from uitest_checks import report
stamp, append_page, footnotes_page = sys.argv[1:4]
call = session().call
def content(page):
    return call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}
checks = []
if append_page:
    checks.append(("EditorUITests/test85_AppendNoteKeptAcrossLaunches", "Append Note: Angehängt" + stamp + " on its page",
                   ("Angehängt" + stamp) in json.dumps(content(append_page), ensure_ascii=False)))
if footnotes_page:
    refused = content(footnotes_page)
    blocks = refused.get("content") or []
    last = blocks[-1].get("type") if blocks else None
    checks.append(("EditorUITests/test86_AppendNoteRefusedOnAPageWithFootnotes",
                   "Append Note: no Abgewiesen" + stamp + " on the page with footnotes, which ends with them (" + str(last) + ")",
                   ("Abgewiesen" + stamp) not in json.dumps(refused, ensure_ascii=False) and last == "footnotes"))
sys.exit(0 if report(checks) else 1)
PY

# Tree drop zones (EditorUITests test79): "Baum-Quelle<stamp>" ended up in "Baum-Ziel<stamp>", after "Baum-Kind<stamp>".
# Then deletes both pages with their subpages.
python3 - "$STAMP" "$PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
call = session().call
made = [p for p in call("pages/sidebar-pages", {"pageId": page, "limit": 100})["items"]
        if p.get("title") in ("Baum-Ziel" + stamp, "Baum-Quelle" + stamp)]
target = next((p for p in made if p.get("title") == "Baum-Ziel" + stamp), None)
children = [p.get("title") for p in call("pages/sidebar-pages", {"pageId": target["id"], "limit": 100})["items"]] if target else []
passed = report([("EditorUITests/test79_TreeDropZones",
                  "Tree: Baum-Quelle" + stamp + " in Baum-Ziel" + stamp + " after Baum-Kind" + stamp + " (subpages: " + ", ".join(map(str, children)) + ")",
                  children == ["Baum-Kind" + stamp, "Baum-Quelle" + stamp])])
for p in made:
    call("pages/delete", {"pageId": p["id"], "permanentlyDelete": True})
sys.exit(0 if passed else 1)
PY

# Image menu (EditorUITests test118): "Fixture: Bildmenü" holds two images, "Erstes<stamp> mit Licht" aligned left and
# its copy, and "Unter den Bildern" right after "Mitte".
if [ -n "$IMAGE_PAGE" ]; then
  python3 - "$STAMP" "$IMAGE_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
blocks = (session().call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}).get("content") or []
images = [{key: value for key, value in (b.get("attrs") or {}).items() if key in ("alt", "align")} for b in blocks if b.get("type") == "image"]
lines = ["".join(t.get("text", "") for t in b.get("content") or []) if b.get("type") == "paragraph" else b.get("type") for b in blocks]
after = lines[lines.index("Mitte") + 1:lines.index("Mitte") + 2] if "Mitte" in lines else []
sys.exit(0 if report([
    ("EditorUITests/test118_ImageMenu", "Image menu: the image and its copy, aligned left, with the alt text Erstes" + stamp + " mit Licht " + str(images),
     images == [{"alt": "Erstes" + stamp + " mit Licht", "align": "left"}] * 2),
    ("EditorUITests/test118_ImageMenu", "Image menu: Zweites" + stamp + " deleted, \"Unter den Bildern\" right after \"Mitte\" (" + ", ".join(map(str, lines)) + ")",
     after == ["Unter den Bildern"]),
]) else 1)
PY
fi

# Video and diagram menus (EditorUITests test119): "Fixture: Medienmenü" holds the video, aligned left with the alt text
# "Film<stamp> eins", and one diagram "Diagramm<stamp>", aligned right (its copy deleted), in the order seeded.
if [ -n "$MEDIA_PAGE" ]; then
  python3 - "$STAMP" "$MEDIA_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
blocks = (session().call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}).get("content") or []
attrs = lambda kind: [{key: value for key, value in (b.get("attrs") or {}).items() if key in ("alt", "align", "title") and value is not None}
                      for b in blocks if b.get("type") == kind]
lines = ["".join(t.get("text", "") for t in b.get("content") or []) if b.get("type") == "paragraph" else b.get("type") for b in blocks]
while lines and lines[-1] == "":
    lines.pop()
sys.exit(0 if report([
    ("EditorUITests/test119_VideoAndDiagramMenus", "Video menu: the video aligned left, with the alt text Film" + stamp + " eins " + str(attrs("video")),
     attrs("video") == [{"alt": "Film" + stamp + " eins", "align": "left"}]),
    ("EditorUITests/test119_VideoAndDiagramMenus", "Diagram menu: Diagramm" + stamp + " aligned right, its copy deleted " + str(attrs("drawio")) + " (" + ", ".join(map(str, lines)) + ")",
     attrs("drawio") == [{"title": "Diagramm" + stamp, "align": "right"}] and lines == ["Über den Medien", "video", "Mitte", "drawio", "Unter den Medien"]),
]) else 1)
PY
fi

# File and embed menus (EditorUITests test120): on "Fixture: Dateimenü" the PDF became an attachment and the attachment a
# PDF, each with its file and name; one audio is left of it and its copy, and the embed with its link, the one without
# a link and the stalled upload deleted; in the order seeded.
if [ -n "$FILE_PAGE" ]; then
  python3 - "$STAMP" "$FILE_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
blocks = (session().call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}).get("content") or []
lines = ["".join(t.get("text", "") for t in b.get("content") or []) if b.get("type") == "paragraph" else b.get("type") for b in blocks]
while lines and lines[-1] == "":
    lines.pop()
def files(kind):
    found = [b.get("attrs") or {} for b in blocks if b.get("type") == kind]
    return [((a.get("src") or a.get("url") or "").rsplit("/", 1)[-1], a.get("name"), a.get("mime")) for a in found]
embeds = [(b.get("attrs") or {}).get("src") for b in blocks if b.get("type") == "embed"]
test = "EditorUITests/test120_FileAndEmbedMenus"
sys.exit(0 if report([
    (test, "File menus: the PDF is an attachment, the attachment a PDF, with their files " + str(files("attachment") + files("pdf")),
     files("attachment") == [("erstes.pdf", "PDF" + stamp + ".pdf", "application/pdf")] and [f[:2] for f in files("pdf")] == [("zweites.pdf", "Anhang" + stamp + ".pdf")]),
    (test, "File menus: one audio Ton" + stamp + " left, its copy deleted " + str(files("audio")), [f[1] for f in files("audio")] == ["Ton" + stamp]),
    (test, "Embed menu: the embed with its link, the one without and the stalled upload deleted " + str(embeds) + " (" + ", ".join(map(str, lines)) + ")",
     embeds == ["https://example.com/karte" + stamp] and lines == ["Über den Dateien", "attachment", "Mitte", "pdf", "audio", "embed", "Unter den Dateien"]),
]) else 1)
PY
fi

# Menus of dividers, page breaks, page lists, cards and databases (EditorUITests test121): on "Fixture: Blockmenü" one
# divider is left of it and its copy, the SharePoint folder and its copy and the database are there, the integration card
# is its link, and the page break, the link card, the page lists and the SharePoint file are deleted; in the order seeded.
if [ -n "$BLOCK_PAGE" ]; then
  python3 - "$STAMP" "$BLOCK_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
blocks = (session().call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}).get("content") or []
lines = ["".join(t.get("text", "") for t in b.get("content") or []) if b.get("type") == "paragraph" else b.get("type") for b in blocks]
while lines and lines[-1] == "":
    lines.pop()
url = "https://github.com/docmost/docmost/issues/" + stamp
links = [m.get("attrs") or {} for b in blocks if b.get("type") == "paragraph" for t in b.get("content") or [] for m in t.get("marks") or []
         if m.get("type") == "link"]
test = "EditorUITests/test121_LineListAndCardMenus"
sys.exit(0 if report([
    (test, "Block menus: one divider, the folder and its copy, the database and the card as its link left, the rest deleted (" + ", ".join(map(str, lines)) + ")",
     lines == ["Über den Blöcken", "horizontalRule", "Mitte", url, "microsoftFolder", "microsoftFolder", "base", "Unter den Blöcken"]),
    (test, "Block menus: the integration card's link keeps its address and service " + str(links),
     [(a.get("href"), a.get("integrationProvider")) for a in links] == [(url, "github")]),
]) else 1)
PY
fi

# The keyboard bar's block actions (EditorUITests test122): on "Fixture: Blockleiste" the list with its copy joined to it
# (bullet lists next to each other become one), each item with its nested list, the toggle and its copy, one of them
# without its list, and the table and its copy are left, the quote is deleted.
if [ -n "$BAR_PAGE" ]; then
  python3 - "$STAMP" "$BAR_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
blocks = (session().call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}).get("content") or []
lines = ["".join(t.get("text", "") for t in b.get("content") or []) if b.get("type") == "paragraph" else b.get("type") for b in blocks]
while lines and lines[-1] == "":
    lines.pop()
kinds = lambda nodes: [n.get("type") for n in nodes or []]
lists = [[kinds(item.get("content")) for item in b.get("content") or []] for b in blocks if b.get("type") == "bulletList"]
toggles = sorted(kinds(b["content"][1].get("content")) for b in blocks if b.get("type") == "details" and len(b.get("content") or []) > 1)
test = "EditorUITests/test122_ContainerActionsInTheKeyboardBar"
sys.exit(0 if report([
    (test, "Keyboard bar: the toggle and the table duplicated, the list's copy joined to it, the quote deleted (" + ", ".join(map(str, lines)) + ")",
     lines == ["Über der Leiste", "bulletList", "details", "details", "table", "table", "Unter der Leiste"]),
    (test, "Keyboard bar: the list's items, the copy's included, keep their nested list " + str(lists), lists == [[["paragraph", "orderedList"]] * 2]),
    (test, "Keyboard bar: the list in one toggle deleted, the toggle left " + str(toggles),
     toggles == [["paragraph"], ["paragraph", "bulletList"]]),
]) else 1)
PY
fi

# The keyboard bar's actions on boxes (EditorUITests test123): on "Fixture: Kastenleiste" the callout is a warning now and
# has a copy, one of the columns, of the tabs and of the columns with dividers are left of each and its copy, with their
# content, and the Mermaid diagram is deleted.
if [ -n "$BOX_PAGE" ]; then
  python3 - "$STAMP" "$BOX_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
blocks = (session().call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}).get("content") or []
def text(node):
    return node.get("text", "") or "".join(text(child) for child in node.get("content") or [])
lines = [text(b) if b.get("type") == "paragraph" else b.get("type") for b in blocks]
while lines and lines[-1] == "":
    lines.pop()
of = lambda kind: [b for b in blocks if b.get("type") == kind]
callouts = [((b.get("attrs") or {}).get("type"), text(b)) for b in of("callout")]
columns = [[text(c) for c in b.get("content") or []] for b in of("columns")]
tabs = [[[text(part) for part in tab.get("content") or []] for tab in b.get("content") or []] for b in of("tabs")]
test = "EditorUITests/test123_BoxActionsInTheKeyboardBar"
sys.exit(0 if report([
    (test, "Keyboard bar: the callout duplicated, a copy of the columns and of the tabs deleted again, the Mermaid diagram deleted (" + ", ".join(map(str, lines)) + ")",
     lines == ["Über den Kästen", "callout", "callout", "columns", "tabs", "columns", "Unter den Kästen"]),
    (test, "Keyboard bar: the callout and its copy are warnings " + str(callouts), callouts == [("warning", "Hinweis" + stamp)] * 2),
    (test, "Keyboard bar: the columns and the tabs left keep their content " + str(columns + tabs),
     columns == [["Links" + stamp, "Rechts" + stamp], ["", ""]] and tabs == [[["Eins", "Zelle" + stamp], ["Zwei", "Zwei" + stamp]]]),
]) else 1)
PY
fi

# The formula's editor and a YouTube block's menu (EditorUITests test124): on "Fixture: Formelmenü" the formula's copy is
# left, with what was typed into it, the YouTube block with its copy and the columns with theirs; the callout is deleted.
if [ -n "$MATH_PAGE" ]; then
  python3 - "$STAMP" "$MATH_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
stamp, page = sys.argv[1], sys.argv[2]
blocks = (session().call("pages/info", {"pageId": page, "format": "json"}).get("content") or {}).get("content") or []
attr = {"mathBlock": "text", "youtube": "src"}
found = [(b.get("type"), (b.get("attrs") or {}).get(attr[b.get("type")])) for b in blocks if b.get("type") in attr]
video = ("youtube", "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
boxes = [b.get("type") for b in blocks if b.get("type") in ("callout", "columns")]
sys.exit(0 if report([
    ("EditorUITests/test124_FormulaEditorAndYouTubeMenu", "Formula: the callout with only a formula deleted, the columns with synced blocks duplicated " + str(boxes),
     boxes == ["columns", "columns"]),
    ("EditorUITests/test124_FormulaEditorAndYouTubeMenu", "Formula: the copy left, changed, the YouTube block duplicated " + str(found),
     found == [("mathBlock", "x_{" + stamp + "}+1"), video, video]),
]) else 1)
PY
fi

# The slash menu in a table cell (EditorUITests test125): on "Fixture: Zellenmenü" the formula is in the first cell after
# its text, the subpages and the copy their menu made in the second, and the divider below the table.
if [ -n "$CELL_PAGE" ]; then
  python3 - "$CELL_PAGE" <<'PY' || CHECKS_FAILED=1
import sys
from dev_api import session
from uitest_checks import report
blocks = (session().call("pages/info", {"pageId": sys.argv[1], "format": "json"}).get("content") or {}).get("content") or []
def filled(nodes):
    return [n.get("type") for n in nodes or [] if n.get("type") != "paragraph" or n.get("content")]
table = next((b for b in blocks if b.get("type") == "table"), {})
cells = [filled(c.get("content")) for row in table.get("content") or [] for c in row.get("content") or []]
test = "EditorUITests/test125_SlashInATableCell"
sys.exit(0 if report([
    (test, "Table cell: the formula and the subpages are in their cells " + str(cells), cells == [["paragraph", "mathBlock"], ["paragraph", "subpages", "subpages"]]),
    (test, "Table cell: the divider is below the table " + str(filled(blocks)), filled(blocks) == ["paragraph", "table", "horizontalRule", "paragraph"]),
]) else 1)
PY
fi

# Page tree: after the drag test, the test page must be the first root page of its space.
SPACE_ID=$(api pages/info pageId="$PAGE" --field spaceId)
api pages/sidebar-pages spaceId="$SPACE_ID" limit:=5 | python3 -c '
import json, sys
from uitest_checks import report
items = json.load(sys.stdin)["items"]
first = items[0] if items else {}
sys.exit(0 if report([("EditorUITests/test11_TreeDragToTop", "Tree: test page is the first root page (" + str(first.get("title")) + ")",
                       first.get("id") == sys.argv[1])]) else 1)
' "$PAGE" || CHECKS_FAILED=1

# A skip says why in its line above; a run whose test data failed counts as failed.
SKIPPED=$(grep -c "' skipped (" "$RUN_OUTPUT" || true)
[ "$SKIPPED" = 0 ] || echo "$SKIPPED test(s) skipped: see their lines above"
[ "$SETUP_FAILED" = 0 ] || echo "Test data failed (\"Could not …\" or \"No page …\" above): the tests and checks that need it didn't run" >&2
exit $(( TEST_FAILED || CHECKS_FAILED || SETUP_FAILED ))
