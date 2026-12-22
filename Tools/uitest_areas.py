#!/usr/bin/env python3
"""The areas of the UI tests: Tools/uitest_areas.py <area> prints its tests as ONLY takes them (Tools/run-uitests.sh).

--check fails unless every test is in one area besides "schnell", and every name here and in the server checks is a
test: a test in none ran only with the whole suite, before a release (test82, November to December 2026)."""
import re, sys
from pathlib import Path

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


def tests():
    """Every UI test in DiderotUITests, as Class/test, but the App Store's screenshots (Tools/screenshots.sh)."""
    found = []
    for file in sorted(Path(__file__).parent.parent.glob("DiderotUITests/*.swift")):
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
        sys.exit("\n".join(["Tools/uitest_areas.py:"] + wrong) if wrong else 0)
    if len(sys.argv) != 2 or sys.argv[1] not in AREAS:
        sys.exit(f"Unknown AREA {' '.join(sys.argv[1:])!r}: {', '.join(AREAS)}")
    print(",".join(AREAS[sys.argv[1]]))
