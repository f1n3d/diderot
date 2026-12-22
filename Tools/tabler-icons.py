#!/usr/bin/env python3
"""Copies the editor's icons from the npm package @tabler/icons (MIT) into the asset catalog, and its license.

    Tools/tabler-icons.py <folder of the package>      e.g. node_modules/@tabler/icons after `npm install @tabler/icons@3.40.0`

They are the icons Docmost's web client shows for the same actions, and a few more of the set for what only the app has.
Swift gets a name for each: `trash-x` is `ImageResource.Tabler.trashX`. After a new version also change it below and run
`node Tools/third-party-notices.mjs`.
"""
import json
import pathlib
import shutil
import sys

VERSION = "3.40.0"  # the one Docmost 0.98.2 uses; Tools/third-party-notices.mjs reads it here
# In the web's menus, by where they show: the menus of selected blocks, the callout's and the columns' menu, the table's
# menus, the menu of selected text and the block types, and the slash menu.
OUTLINE = """
    layout-align-left layout-align-center layout-align-right alt external-link zoom-in edit download refresh trash
    paperclip file-type-pdf music link pencil at
    mood-smile notes columns-2 columns-3 layout-sidebar layout-sidebar-right
    row-insert-top row-insert-bottom row-remove column-insert-left column-insert-right column-remove table-row
    table-column trash-x sort-ascending-letters sort-descending-letters palette eraser arrow-up arrow-down arrow-left
    arrow-right square-toggle align-left align-center align-right align-justified
    typography h-1 h-2 h-3 checkbox list list-numbers blockquote quote code braces bold italic underline strikethrough
    message indent-increase indent-decrease arrow-back-up arrow-forward-up
    info-circle table layout-navbar menu-4 page-break superscript photo movie layout-kanban math math-function calendar
    clock tag sitemap rotate-2 app-window plus cursor-text chevron-down
""".split()
# For what the web has no icon of this set for: a logo (Mermaid, Draw.io, Excalidraw and the embeds' services), or no
# button at all (the keyboard, duplicating, merging in a direction, a header cell of its own, the camera …).
# `keyboard-show` has the arrow that points down, as Apple's symbol for hiding the keyboard; `keyboard-hide` points up.
OUTLINE += """
    schema vector scribble player-play player-record forms chalkboard frame folder
    keyboard-show chevron-left copy-plus highlight corner-down-left viewport-narrow viewport-short box-align-top-left
    camera layout-grid ban
""".split()
FILLED = "caret-right info-circle circle-check alert-triangle circle-x".split()

root = pathlib.Path(__file__).resolve().parent.parent
catalog = root / "Diderot/Resources/Assets.xcassets/Tabler"


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    package = pathlib.Path(sys.argv[1])
    version = json.loads((package / "package.json").read_text())["version"]
    if version != VERSION:
        sys.exit(f"@tabler/icons {version}, not {VERSION}")
    shutil.rmtree(catalog, ignore_errors=True)
    catalog.mkdir(parents=True)
    write(catalog, {"properties": {"provides-namespace": True}})
    for style, names in (("outline", OUTLINE), ("filled", FILLED)):
        for name in names:
            asset = name + ("-filled" if style == "filled" else "")
            folder = catalog / f"{asset}.imageset"
            folder.mkdir()
            shutil.copyfile(package / "icons" / style / f"{name}.svg", folder / f"{asset}.svg")
            write(folder, {"images": [{"filename": f"{asset}.svg", "idiom": "universal"}],
                           "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"}})
    shutil.copyfile(package / "LICENSE", root / "Tools/tabler-icons-license.txt")
    print(f"{len(OUTLINE) + len(FILLED)} icons of @tabler/icons {VERSION}")


def write(folder, contents):
    contents = {**contents, "info": {"author": "xcode", "version": 1}}
    (folder / "Contents.json").write_text(json.dumps(contents, indent=2, sort_keys=True) + "\n")


main()
