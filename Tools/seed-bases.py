#!/usr/bin/env python3
"""Creates the database test data in the dev instance (dev only):

- "Kanban-Test": database with the Kanban template and three cards, one always in its first column, in the test page's space,
- "Datenbank-Einbettung": page with a paragraph and the embedded "Kanban-Test" database,
- "Datenbank-Test": all property types, 30 rows, table and board,
- "Projekte" › "Projektplan": Kanban template with an emoji icon and a second view, under another page,
- "Kalender-Test" (Docmost 0.98): calendar template, an entry today and one over three days from tomorrow.

Prints the IDs as `KEY=value` (for Tools/run-uitests.sh); the calendar's goes in DOCMOST_UITEST_BASE_IDS. Signs in as
the admin from .env (Tools/dev_api.py).

    Tools/seed-bases.py <pageId of the editor test page>
"""
import datetime
import hashlib
import json
import sys

import dev_api


def main():
    test_page_id = sys.argv[1]
    api = dev_api.session(*dev_api.admin())
    space_id = api.call("pages/info", {"pageId": test_page_id})["spaceId"]

    bases = api.call("bases", {"spaceId": space_id, "limit": 100})["items"]
    base = next((b for b in bases if b.get("title") == "Kanban-Test"), None)
    if base is None:
        base = api.call("bases/create", {"spaceId": space_id, "name": "Kanban-Test", "template": "kanban"})
    info = api.call("bases/info", {"pageId": base["id"]})
    title = next(p for p in info["properties"] if p.get("isPrimary"))
    status = next(p for p in info["properties"] if p["type"] == "status")
    choices = status["typeOptions"]["choices"]
    # More columns than the board keeps in memory beside the one in sight (test144).
    if missing := [name for name in ("Spalte 3", "Spalte 4", "Spalte 5", "Spalte 6") if name not in [c["name"] for c in choices]]:
        choices[-1:-1] = [dict(id=choice_id(name), name=name, color="gray", category="inProgress") for name in missing]
        api.call("bases/properties/update", {"pageId": base["id"], "propertyId": status["id"], "typeOptions": {
            **status["typeOptions"], "choices": choices, "choiceOrder": [c["id"] for c in choices]}})
    rows = api.call("bases/rows", {"pageId": base["id"], "limit": 100})["items"]
    if not rows:
        for index, choice in enumerate([choices[0], choices[0], choices[1]]):
            api.call("bases/rows/create", {"pageId": base["id"], "cells": {title["id"]: f"Karte {index + 1}", status["id"]: choice["id"]}})
    elif not any(row["cells"].get(status["id"]) == choices[0]["id"] for row in rows):
        # test144 drags a card of the first column: one moved away by hand on the board is missing there.
        api.call("bases/rows/create", {"pageId": base["id"], "cells": {title["id"]: "Karte 1", status["id"]: choices[0]["id"]}})

    sidebar = api.call("pages/sidebar-pages", {"spaceId": space_id, "limit": 100})["items"]
    # Prefix: a title or favorite test (HomeUITests) that stopped halfway leaves the page renamed and a favorite.
    host = next((p for p in sidebar if (p.get("title") or "").startswith("Datenbank-Einbettung")), None)
    if host is None:
        host = api.call("pages/create", {"spaceId": space_id, "title": "Datenbank-Einbettung"})
    content = {"type": "doc", "content": [
        {"type": "paragraph", "content": [{"type": "text", "text": "Eine eingebettete Datenbank:"}]},
        {"type": "base", "attrs": {"pageId": base["id"]}},
    ]}
    api.call("pages/update", {"pageId": host["id"], "title": "Datenbank-Einbettung", "content": content, "format": "json",
                              "operation": "replace"})
    try:
        api.call("favorites/remove", {"type": "page", "pageId": host["id"]})
    except dev_api.ApiError:
        pass  # not a favorite
    full, ids = ensure_full_base(api, space_id, test_page_id, bases)
    nested = ensure_nested_base(api, space_id, sidebar)
    # On its own: should the calendar fail, the other databases' tests still get their data.
    try:
        calendar = ensure_calendar_base(api, space_id, bases)
    except dev_api.ApiError as error:
        print(f"Could not create the calendar test data: {error}", file=sys.stderr)
        calendar = None
    if calendar:
        ids["base:Kalender-Test"] = calendar
    print(f"DOCMOST_UITEST_BASE={base['id']}")
    print(f"DOCMOST_UITEST_BASE_HOST={host['id']}")
    print(f"DOCMOST_UITEST_BASE_FULL={full}")
    print(f"DOCMOST_UITEST_BASE_NESTED={nested}")
    print(f"DOCMOST_UITEST_BASE_IDS={json.dumps(ids, ensure_ascii=False, separators=(',', ':'))}")


def ensure_nested_base(api, space_id, sidebar):
    """\"Projektplan\" like a database created on the web: Kanban template (Kanban first), emoji icon, second view
    "Tabelle", and under the page "Projekte" (from seed-dev.sh, otherwise new), so it has breadcrumbs above the title."""
    parent = next((p for p in sidebar if p.get("title") == "Projekte"), None)
    if parent is None:
        parent = api.call("pages/create", {"spaceId": space_id, "title": "Projekte"})
        api.call("pages/update", {"pageId": parent["id"], "icon": "📁"})
    children = api.call("pages/sidebar-pages", {"spaceId": space_id, "pageId": parent["id"], "limit": 100})["items"]
    base = next((p for p in children if p.get("title") == "Projektplan"), None)
    if base is None:
        base = api.call("bases/create", {"parentPageId": parent["id"], "name": "Projektplan", "template": "kanban"})
        api.call("pages/update", {"pageId": base["id"], "icon": "📱"})
        info = api.call("bases/info", {"pageId": base["id"]})
        title = next(p for p in info["properties"] if p.get("isPrimary"))
        status = next(p for p in info["properties"] if p["type"] == "status")
        for index, choice in enumerate(status["typeOptions"]["choices"][1:]):
            api.call("bases/rows/create", {"pageId": base["id"], "cells": {title["id"]: f"Aufgabe {index + 1}", status["id"]: choice["id"]}})
        api.call("bases/views/create", {"pageId": base["id"], "name": "Tabelle", "type": "table"})
    return base["id"]


def ensure_calendar_base(api, space_id, bases):
    """\"Kalender-Test\" (Docmost 0.98; None on older servers, which have no calendars): the calendar template with
    "Termin heute" today and "Drei Tage" over three days from tomorrow, set anew each run as the days go by (the
    Mac's day, which the simulator shares). Rows an aborted UI test made go."""
    version = api.call("version").get("currentVersion") or "0.0"
    if tuple(int(part) for part in version.lstrip("v").split(".")[:2]) < (0, 98):
        return None
    base = next((b for b in bases if b.get("title") == "Kalender-Test"), None)
    if base is None:
        base = api.call("bases/create", {"spaceId": space_id, "name": "Kalender-Test", "template": "calendar"})
    info = api.call("bases/info", {"pageId": base["id"]})
    title = next(p for p in info["properties"] if p.get("isPrimary"))
    view = next(v for v in info["views"] if v["type"] == "calendar")
    date_id = view["config"]["calendar"]["datePropertyId"]
    rows = api.call("bases/rows", {"pageId": base["id"], "limit": 100})["items"]
    for row in rows:
        if str(row["cells"].get(title["id"]) or "").startswith("UITest"):
            api.call("bases/rows/delete", {"pageId": base["id"], "rowId": row["id"]})
    today = datetime.date.today()
    wanted = {
        "Termin heute": {"start": today.isoformat()},
        "Drei Tage": {"start": (today + datetime.timedelta(days=1)).isoformat(),
                      "end": (today + datetime.timedelta(days=3)).isoformat()},
    }
    for name, value in wanted.items():
        row = next((r for r in rows if r["cells"].get(title["id"]) == name), None)
        if row is None:
            api.call("bases/rows/create", {"pageId": base["id"], "cells": {title["id"]: name, date_id: value}})
        elif row["cells"].get(date_id) != value:
            api.call("bases/rows/update", {"pageId": base["id"], "rowId": row["id"], "cells": {date_id: value}})
    return base["id"]


def choice_id(name):
    """Stable choice ID ("opt" + 9 characters [0-9a-z]); the client assigns it, the server only checks the format."""
    digest = hashlib.sha1(name.encode()).hexdigest()
    return "opt" + "".join("0123456789abcdefghijklmnopqrstuvwxyz"[int(digest[i:i + 2], 16) % 36] for i in range(0, 18, 2))


def choices(*items):
    return {"choices": [dict(id=choice_id(name), name=name, color=color, **({"category": cat} if cat else {}))
                        for name, color, cat in items],
            "choiceOrder": [choice_id(name) for name, _, _ in items]}


# Every property type once (name, type, options).
FULL_PROPERTIES = [
    ("Status", "status", choices(("Offen", "gray", "todo"), ("In Arbeit", "blue", "inProgress"), ("Erledigt", "green", "complete"))),
    ("Priorität", "select", choices(("Hoch", "red", None), ("Mittel", "yellow", None), ("Niedrig", "gray", None))),
    ("Tags", "multiSelect", choices(("iOS", "blue", None), ("Web", "violet", None), ("Design", "pink", None), ("Backend", "teal", None))),
    ("Fällig", "date", {"includeTime": False}),
    ("Aufwand", "number", {"format": "plain", "precision": 1}),
    ("Budget", "number", {"format": "currency", "currencyCode": "EUR", "precision": 2}),
    ("Fortschritt", "number", {"format": "progress"}),
    ("Erledigt", "checkbox", None),
    ("Verantwortlich", "person", {"allowMultiple": False}),
    ("Seite", "page", None),
    ("Link", "url", None),
    ("E-Mail", "email", None),
    ("Notizen", "longText", None),
    ("Doppelt", "formula", {"source": 'prop("Aufwand") * 2'}),
    ("Anhang", "file", None),
    ("Erstellt", "createdAt", None),
    ("Bearbeitet", "lastEditedAt", None),
    ("Bearbeitet von", "lastEditedBy", None),
]


def ensure_full_base(api, space_id, test_page_id, bases):
    """\"Datenbank-Test\": all property types, 30 rows, views "Tabelle" and "Board" (Kanban by status, "Erledigt" hidden)."""
    base = next((b for b in bases if b.get("title") == "Datenbank-Test"), None)
    if base is None:
        base = api.call("bases/create", {"spaceId": space_id, "name": "Datenbank-Test"})
    page_id = base["id"]
    info = api.call("bases/info", {"pageId": page_id})
    existing = {p["name"]: p for p in info["properties"]}
    for name, kind, options in FULL_PROPERTIES:
        if name not in existing:
            body = {"pageId": page_id, "name": name, "type": kind}
            if options is not None:
                body["typeOptions"] = options
            api.call("bases/properties/create", body)
    info = api.call("bases/info", {"pageId": page_id})
    props = {p["name"]: p for p in info["properties"]}
    title = next(p for p in info["properties"] if p.get("isPrimary"))

    views = {v["name"]: v for v in info["views"]}
    table = next((v for v in info["views"] if v["type"] == "table"), None)
    if table and table["name"] != "Tabelle":
        api.call("bases/views/update", {"pageId": page_id, "viewId": table["id"], "name": "Tabelle"})
    # Boards often hide done cards; a card set to "Erledigt" leaves the board.
    hidden = [choice_id("Erledigt")]
    if "Board" not in views:
        api.call("bases/views/create", {"pageId": page_id, "name": "Board", "type": "kanban", "config": {
            "groupByPropertyId": props["Status"]["id"],
            "visiblePropertyIds": [props["Priorität"]["id"], props["Fällig"]["id"], props["Verantwortlich"]["id"]],
            "hiddenChoiceIds": hidden,
        }})
    elif views["Board"]["config"].get("hiddenChoiceIds") != hidden:
        api.call("bases/views/update", {"pageId": page_id, "viewId": views["Board"]["id"],
                                        "config": {**views["Board"]["config"], "hiddenChoiceIds": hidden}})

    # Leftovers of aborted UI test runs: remove the rows and new tag options they created.
    rows = api.call("bases/rows", {"pageId": page_id, "limit": 100})["items"]
    stale = [r for r in rows if str(r["cells"].get(title["id"]) or "").startswith("UITest")]
    for row in stale:
        api.call("bases/rows/delete", {"pageId": page_id, "rowId": row["id"]})
    rows = [r for r in rows if r not in stale]
    tags_options = props["Tags"].get("typeOptions") or {}
    kept = [c for c in tags_options.get("choices", []) if not c["name"].startswith("UITest")]
    if len(kept) != len(tags_options.get("choices", [])):
        api.call("bases/properties/update", {"pageId": page_id, "propertyId": props["Tags"]["id"], "typeOptions": {
            **tags_options, "choices": kept, "choiceOrder": [c["id"] for c in kept]}})
    if len(rows) < 30:
        me = api.call("users/me")["user"]["id"]
        status = [choice_id(n) for n in ("Offen", "In Arbeit", "Erledigt")]
        priority = [choice_id(n) for n in ("Hoch", "Mittel", "Niedrig")]
        tags = [choice_id(n) for n in ("iOS", "Web", "Design", "Backend")]
        for index in range(len(rows), 30):
            cells = {
                title["id"]: f"Aufgabe {index + 1:02d}",
                props["Status"]["id"]: status[index % 3] if index % 7 else None,
                props["Priorität"]["id"]: priority[index % 3],
                props["Tags"]["id"]: [tags[index % 4]] + ([tags[(index + 1) % 4]] if index % 2 else []),
                props["Fällig"]["id"]: f"2026-{10 + index % 3:02d}-{1 + index % 27:02d}T00:00:00.000Z",
                props["Aufwand"]["id"]: round(0.5 + index * 0.75, 1),
                props["Budget"]["id"]: 120 + index * 37.5,
                props["Fortschritt"]["id"]: (index * 13) % 101,
                props["Erledigt"]["id"]: index % 3 == 2,
                props["Verantwortlich"]["id"]: me,
                props["Seite"]["id"]: test_page_id if index % 4 == 0 else None,
                props["Link"]["id"]: f"https://example.com/aufgabe/{index + 1}" if index % 5 == 0 else None,
                props["E-Mail"]["id"]: "team@example.com" if index % 6 == 0 else None,
                props["Notizen"]["id"]: "Eine längere Notiz, die in der Tabelle gekürzt und im Detail ganz angezeigt wird." if index % 3 == 0 else None,
            }
            api.call("bases/rows/create", {"pageId": page_id, "cells": {k: v for k, v in cells.items() if v is not None}})
    # IDs for the UI tests: properties and status values, keyed by name, and the row "Aufgabe 27" (done, so the board
    # hides it) for the entry link test.
    ids = {name: prop["id"] for name, prop in props.items()}
    ids.update({f"status:{name}": choice_id(name) for name in ("Offen", "In Arbeit", "Erledigt")})
    rows = api.call("bases/rows", {"pageId": page_id, "limit": 100})["items"]
    ids.update({"row:Aufgabe 27": r["id"] for r in rows if r["cells"].get(title["id"]) == "Aufgabe 27"})
    return page_id, ids


if __name__ == "__main__":
    dev_api.run(main)
