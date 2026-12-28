#!/usr/bin/env python3
"""The areas of the UI tests: Tools/uitest_areas.py <area> prints its tests as ONLY takes them (Tools/run-uitests.sh).

The area "auto" is the classes for the files changed since origin/main, committed or not (TOUCHES).
--check fails unless every test is in one area besides "schnell", and every name here and in the server checks is a
test: a test in none ran only with the whole suite, before a release (test82, November to December 2026)."""
import re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).parent.parent

# A class (all its tests) or a test of one, as Class/test.
AREAS = {
    # The ten core tests, each in its own area too.
    "schnell": [
        "TypingUITests/test1_TapParagraphTypeAndBold",
        "TypingUITests/test5_ReturnAndBackspace",
        "PageUITests/test6_CreatePageFromSpace",
        "TableUITests/test8_TableInsertRow",
        "SlashMenuUITests/test9_SlashCommandQuote",
        "TypingUITests/test42_EditAfterReturningToPage",
        "HomeUITests/test19_SearchTabShowsHomeThenResults",
        "HomeUITests/test50_TrashConfirmationAtRow",
        "BaseUITests/test22_BasePageFromTree",
        "BaseUITests/test25_BaseKanbanColumnsAndCard",
    ],
    "editor": ["TypingUITests", "FormatUITests"],
    "bloecke": ["BlockMenuUITests", "SlashMenuUITests", "TableUITests"],
    "seiten": ["PageUITests", "HomeUITests"],
    "datenbanken": ["BaseUITests"],
    "server": ["ServerUITests"],
}

EDITOR = AREAS["editor"] + AREAS["bloecke"] + ["PageUITests"]
# The classes a changed file calls for: the first entry its path begins with counts. A file in none calls for every test,
# as what many parts share does (Diderot/App, Diderot/Support, DocmostKit, project.yml).
TOUCHES = [
    ("Diderot/Features/Bases/", ["BaseUITests"]),
    ("Diderot/Features/Comments/", ["PageUITests"]),
    ("Diderot/Features/Editor/", EDITOR),
    ("Diderot/Features/Favorites/", ["HomeUITests"]),
    ("Diderot/Features/Home/", ["HomeUITests"]),
    ("Diderot/Features/Login/", ["ServerUITests"]),
    ("Diderot/Features/Notifications/", ["HomeUITests"]),
    ("Diderot/Features/Page/EditorFormatting", ["FormatUITests", "TypingUITests"]),
    ("Diderot/Features/Page/PageAttachments", ["PageUITests"]),
    ("Diderot/Features/Page/PageCover", ["PageUITests"]),
    ("Diderot/Features/Page/PageFind", ["PageUITests"]),
    ("Diderot/Features/Page/SyncedBlocks", ["SlashMenuUITests", "BlockMenuUITests"]),
    ("Diderot/Features/Page/TableEditing", ["TableUITests", "BlockMenuUITests"]),
    ("Diderot/Features/Page/TabsBlocks", ["BlockMenuUITests"]),
    ("Diderot/Features/Page/VerifiedPageBanner", ["PageUITests"]),
    ("Diderot/Features/Page/", EDITOR),
    ("Diderot/Features/PageTree/", ["PageUITests", "HomeUITests", "BaseUITests"]),
    ("Diderot/Features/Presentation/", ["PageUITests"]),
    ("Diderot/Features/Reader/", ["PageUITests"]),
    ("Diderot/Features/Search/", ["HomeUITests"]),
    ("Diderot/Features/Settings/", ["HomeUITests", "ServerUITests"]),
    ("Diderot/Features/Spaces/", ["PageUITests", "HomeUITests", "BaseUITests"]),
    ("Diderot/Features/Templates/", ["PageUITests"]),
    # ContentChanges reloads the lists on the home screen.
    ("Diderot/Features/Workspace/", ["HomeUITests"]),
    ("Diderot/Features/Writing/", ["PageUITests", "HomeUITests"]),
    ("Diderot/Rendering/", EDITOR),
    ("Diderot/Resources/Engine/", EDITOR),
    ("Diderot/Resources/Islands/", ["BlockMenuUITests", "SlashMenuUITests", "PageUITests"]),
    # A text comes with the view that shows it.
    ("Diderot/Resources/Localizable.xcstrings", []),
    ("Engine/", EDITOR),
    ("Packages/DocmostKit/Tests/", []),
    ("DiderotTests/", []),
    # The core tests show that a run still works.
    ("Tools/", AREAS["schnell"]),
    ("Docs/", []),
    (".github/", []),
    (".gitignore", []),
    ("DiderotUITests/ScreenshotUITests", []),
]


def called_for(paths):
    """The classes and tests for the changed files `paths`, None for all of them, and why: a line for each file."""
    chosen, why = [], []
    for path in paths:
        if path.startswith("DiderotUITests/") and (name := Path(path).stem) in {t.split("/")[0] for t in tests()}:
            names = [name]
        elif path.endswith(".md") and not path.startswith("Diderot/"):
            names = []
        else:
            names = next((names for start, names in TOUCHES if path.startswith(start)), None)
        said = "every test" if names is None else "the core tests" if names == AREAS["schnell"] else ", ".join(names) or "none"
        why.append(f"{path}: {said}")
        chosen.append(names)
    if None in chosen:
        return None, why
    found = list(dict.fromkeys(name for names in chosen for name in names))
    return [name for name in found if name.split("/")[0] not in found or "/" not in name], why


def changed():
    """The files changed since the branch left origin/main, committed or not."""
    def git(*words):
        return subprocess.check_output(["git", "-C", ROOT, *words], text=True).splitlines()
    base = git("merge-base", "origin/main", "HEAD")[0]
    # A renamed file counts at both places.
    return sorted(set(git("diff", "--name-only", "--no-renames", base) + git("ls-files", "--others", "--exclude-standard")))


def tests():
    """Every UI test in DiderotUITests, as Class/test, but the App Store's screenshots (Tools/screenshots.sh)."""
    found = []
    for file in sorted(ROOT.glob("DiderotUITests/*.swift")):
        name = None
        for line in file.read_text().splitlines():
            if match := re.search(r"\bclass (\w+): (XC|Editor)TestCase", line):
                name = match[1]
            elif match := re.match(r"\s*func (test\w+)\(", line):
                found.append(f"{name}/{match[1]}")
    return [test for test in found if not test.startswith("ScreenshotUITests/")]


def problems(areas, tests):
    """What is wrong with `areas`, a line each."""
    said = []
    for area, names in areas.items():
        said += [f"{area}: there is no {name}" for name in names if name not in tests and not any(t.startswith(name + "/") for t in tests)]
    for test in tests:
        holding = [area for area, names in areas.items() if area != "schnell" and (test in names or test.split("/")[0] in names)]
        if len(holding) != 1:
            said.append(f"{test} is in {' and '.join(holding) or 'no area'}: one besides schnell")
    return said


def checked():
    """The tests the server checks name, in any of the tools: one that is no test was never checked in a run of an area."""
    return {name for file in Path(__file__).parent.glob("*") if file.suffix in (".sh", ".py")
            for name in re.findall(r"\b\w+UITests/test\d+_\w+", file.read_text())}


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        known = tests()
        wrong = problems(AREAS, known) + [f"the server checks name {name}: there is no such test" for name in sorted(checked() - set(known))]
        files = subprocess.check_output(["git", "-C", ROOT, "ls-files"], text=True).splitlines()
        wrong += [f"TOUCHES: no file begins with {start}" for start, _ in TOUCHES if not any(f.startswith(start) for f in files)]
        sys.exit("\n".join(["Tools/uitest_areas.py:"] + wrong) if wrong else 0)
    if sys.argv[1:] == ["auto"]:
        names, why = called_for(changed())
        print("\n".join(why), file=sys.stderr)
        print(",".join(AREAS["editor"] + AREAS["bloecke"] + AREAS["seiten"] + AREAS["datenbanken"] + AREAS["server"] if names is None else names))
        sys.exit()
    if len(sys.argv) != 2 or sys.argv[1] not in AREAS:
        sys.exit(f"Unknown AREA {' '.join(sys.argv[1:])!r}: {', '.join(AREAS)} or auto")
    print(",".join(AREAS[sys.argv[1]]))
